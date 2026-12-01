import AVFoundation
import AudioToolbox
import Foundation

private let flacStreamPropertyProc: AudioFileStream_PropertyListenerProc = { clientData, streamID, propertyID, _ in
    Unmanaged<FLACStreamSession>.fromOpaque(clientData).takeUnretainedValue()
        .handleProperty(streamID: streamID, propertyID: propertyID)
}

private let flacStreamPacketsProc: AudioFileStream_PacketsProc = { clientData, byteCount, packetCount, inputData, descriptions in
    Unmanaged<FLACStreamSession>.fromOpaque(clientData).takeUnretainedValue()
        .handlePackets(byteCount: byteCount, packetCount: packetCount, data: inputData, descriptions: descriptions)
}

/// 负责单曲 FLAC 的网络流式接收、边下边写盘、AudioFileStream + C AudioConverter 解码，
/// 以及基于 `SEEKTABLE` + 帧头 CRC-8 精确采样号的流式跳转。
final class FLACStreamSession: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    var onFormat: ((AVAudioFormat, TimeInterval, AVAudioFramePosition) -> Void)?
    var onSeekAnchor: ((AVAudioFramePosition) -> Void)?
    var onBuffer: ((AVAudioPCMBuffer, Int) -> Void)?
    var onDecodingFinished: ((Int) -> Void)?
    var onCacheCommitted: ((URL) -> Void)?
    var onError: ((Error) -> Void)?

    private let remoteURL: URL
    private let cacheURL: URL
    private let partURL: URL
    private var initialSeekSeconds: TimeInterval

    private let workQueue = DispatchQueue(label: "com.antunes.flac.stream", qos: .userInitiated)
    private let tokenLock = NSLock()
    private var _activeToken = 1
    var activeToken: Int {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        return _activeToken
    }

    private var urlSession: URLSession?
    private var dataTask: URLSessionDataTask?
    private var contentLength: Int64 = 0
    private var cancelled = false

    // 顺序写盘镜像（仅当从字节 0 开始完整顺序下载时启用）
    private var partWriter: FileHandle?
    private var partReader: FileHandle?
    private var mirrorBytesWritten: UInt64 = 0
    private var mirrorReadOffset: UInt64 = 0
    private var mirrorActive = false
    private var mirrorDownloadDone = false

    // 解码缓冲与背压
    private var decodingSuspended = false
    private var drainScheduled = false
    private var networkEndedForCurrentGeneration = false
    private var finishedCurrentGeneration = false
    private var rangePendingBytes = Data()
    private var rangeReadingFromPart = false

    // FLAC 元数据与流式跳转状态
    private static let maxHeaderProbeBytes = 4 * 1024 * 1024
    private var headerProbeBuffer = Data()
    private var metadata: FLACMetadata?
    private var awaitingFrameSync = false
    private var syncSearchBuffer = Data()
    private var seekTargetSample: UInt64 = 0
    private var framesToTrim: Int = 0
    private var hasNotifiedFormat = false
    private var currentAnchorFrame: AVAudioFramePosition = 0

    // CoreAudio 流式解析与解码器
    private var streamID: AudioFileStreamID?
    private var asbd = AudioStreamBasicDescription()
    private var converter: AudioConverterRef?
    private var outFormat: AVAudioFormat?
    private var accum: AVAudioPCMBuffer?
    private var accumCapacity: AVAudioFrameCount = 0

    private var pendingPacketBytes: [UInt8] = []
    private var pendingPacketDescs: [AudioStreamPacketDescription] = []
    private var scratchPacketBytes: [UInt8] = []
    private var scratchPacketDescs: [AudioStreamPacketDescription] = []
    private let feed = ConverterFeed()

    private static let noDataNowStatus: OSStatus = 0x6B756D6F // 'kumo'

    private final class ConverterFeed {
        var bytes: UnsafeRawPointer?
        var byteCount = 0
        var descs: UnsafeMutablePointer<AudioStreamPacketDescription>?
        var packetCount: UInt32 = 0
        var channels: UInt32 = 1
        var consumed = false
        var atEOF = false
    }

    private static let converterInputProc: AudioConverterComplexInputDataProc = { _, ioNumPackets, ioData, outDescs, userData in
        let feed = Unmanaged<ConverterFeed>.fromOpaque(userData!).takeUnretainedValue()
        if feed.consumed || feed.packetCount == 0 {
            ioNumPackets.pointee = 0
            return feed.atEOF ? noErr : FLACStreamSession.noDataNowStatus
        }
        feed.consumed = true
        ioNumPackets.pointee = feed.packetCount
        ioData.pointee.mNumberBuffers = 1
        ioData.pointee.mBuffers.mNumberChannels = feed.channels
        ioData.pointee.mBuffers.mDataByteSize = UInt32(feed.byteCount)
        ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(mutating: feed.bytes)
        outDescs?.pointee = feed.descs
        return noErr
    }

    init(remoteURL: URL, cacheURL: URL, initialSeekSeconds: TimeInterval) {
        self.remoteURL = remoteURL
        self.cacheURL = cacheURL
        self.partURL = FLACFileStore.partURL(for: cacheURL)
        self.initialSeekSeconds = max(0, initialSeekSeconds)
        super.init()
    }

    func start() {
        workQueue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func cancel() {
        workQueue.async { [weak self] in
            self?.cancelOnQueue()
        }
    }

    func setDecodingSuspended(_ suspended: Bool) {
        workQueue.async { [weak self] in
            guard let self, !self.cancelled else { return }
            self.decodingSuspended = suspended
            if !suspended {
                self.scheduleDrainIfNeeded()
            }
        }
    }

    func seek(to seconds: TimeInterval) {
        workQueue.async { [weak self] in
            self?.seekOnQueue(to: seconds)
        }
    }

    // MARK: - workQueue Lifecycle

    private func startOnQueue() {
        guard !cancelled else { return }
        setupPartMirror()
        openAudioFileStream()
        startRequest(rangeOffset: nil)
    }

    private func cancelOnQueue() {
        guard !cancelled else { return }
        cancelled = true
        dataTask?.cancel()
        dataTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        closeDecoder()
        closePartMirror(removeFile: !mirrorDownloadDone)
    }

    private func setupPartMirror() {
        let fm = FileManager.default
        if fm.createFile(atPath: partURL.path, contents: nil),
           let writer = try? FileHandle(forWritingTo: partURL),
           let reader = try? FileHandle(forReadingFrom: partURL) {
            partWriter = writer
            partReader = reader
            mirrorActive = true
            mirrorBytesWritten = 0
            mirrorReadOffset = 0
            mirrorDownloadDone = false
        }
    }

    private func closePartMirror(removeFile: Bool) {
        try? partWriter?.close()
        try? partReader?.close()
        partWriter = nil
        partReader = nil
        mirrorActive = false
        if removeFile {
            try? FileManager.default.removeItem(at: partURL)
        }
    }

    private func openAudioFileStream() {
        closeDecoder()
        let clientData = Unmanaged.passUnretained(self).toOpaque()
        var sid: AudioFileStreamID?
        let status = AudioFileStreamOpen(clientData, flacStreamPropertyProc, flacStreamPacketsProc, kAudioFileFLACType, &sid)
        if status == noErr, let sid {
            streamID = sid
        } else {
            reportError(NSError(domain: "FLACStreamSession", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "FLAC 流初始化失败"]))
        }
    }

    private func closeDecoder() {
        if let streamID {
            AudioFileStreamClose(streamID)
            self.streamID = nil
        }
        if let converter {
            AudioConverterDispose(converter)
            self.converter = nil
        }
        pendingPacketBytes.removeAll(keepingCapacity: false)
        pendingPacketDescs.removeAll(keepingCapacity: false)
        accum = nil
    }

    private func bumpToken() -> Int {
        tokenLock.lock()
        _activeToken += 1
        let t = _activeToken
        tokenLock.unlock()
        return t
    }

    private func startRequest(rangeOffset: Int64?) {
        dataTask?.cancel()
        if urlSession == nil {
            let delegateQueue = OperationQueue()
            delegateQueue.maxConcurrentOperationCount = 1
            delegateQueue.underlyingQueue = workQueue
            urlSession = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: delegateQueue)
        }
        var request = URLRequest(url: remoteURL)
        if remoteURL.host?.lowercased().contains("qqmusic.qq.com") == true {
            request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        }
        if let rangeOffset {
            request.setValue("bytes=\(rangeOffset)-", forHTTPHeaderField: "Range")
        }
        let task = urlSession!.dataTask(with: request)
        dataTask = task
        task.resume()
    }

    // MARK: - Seeking

    private func seekOnQueue(to seconds: TimeInterval) {
        guard !cancelled else { return }
        guard let meta = metadata else {
            initialSeekSeconds = max(0, seconds)
            return
        }

        let targetSample = UInt64(max(0, seconds) * Double(meta.info.sampleRate))
        let byteOffset = estimatedByteOffset(for: targetSample, meta: meta)

        _ = bumpToken()
        decodingSuspended = false
        networkEndedForCurrentGeneration = false
        finishedCurrentGeneration = false
        seekTargetSample = targetSample
        framesToTrim = 0
        syncSearchBuffer.removeAll(keepingCapacity: true)
        rangePendingBytes.removeAll(keepingCapacity: true)
        openAudioFileStream()

        // 如果顺序下载已经覆盖了目标位置（且至少多出 16KB），直接复用 .part 里的字节，不中断后台整曲缓存！
        if mirrorActive && (mirrorDownloadDone || mirrorBytesWritten >= UInt64(byteOffset) + 16_384) {
            rangeReadingFromPart = true
            mirrorReadOffset = UInt64(byteOffset)
            awaitingFrameSync = (byteOffset > meta.audioDataOffset)
            if !awaitingFrameSync {
                mirrorReadOffset = 0
                currentAnchorFrame = 0
                onSeekAnchor?(0)
            }
            scheduleDrainIfNeeded()
            return
        }

        // 否则发起 HTTP Range 请求，同时保留已完成部分不再写盘。
        rangeReadingFromPart = false
        closePartMirror(removeFile: !mirrorDownloadDone)
        awaitingFrameSync = (byteOffset > meta.audioDataOffset)
        if !awaitingFrameSync {
            currentAnchorFrame = 0
            onSeekAnchor?(0)
            startRequest(rangeOffset: 0)
        } else {
            startRequest(rangeOffset: Int64(byteOffset))
        }
    }

    private func estimatedByteOffset(for targetSample: UInt64, meta: FLACMetadata) -> Int {
        if targetSample == 0 { return meta.audioDataOffset }
        var best: FLACSeekPoint?
        for sp in meta.seekTable {
            if sp.sampleNumber <= targetSample {
                best = sp
            } else {
                break
            }
        }
        if let best {
            return meta.audioDataOffset + Int(best.streamOffset)
        }
        let audioBytes = max(1, Int(contentLength) - meta.audioDataOffset)
        if meta.info.totalSamples > 0 && contentLength > Int64(meta.audioDataOffset) {
            let ratio = min(0.995, max(0.0, Double(targetSample) / Double(meta.info.totalSamples)))
            let est = meta.audioDataOffset + Int(Double(audioBytes) * ratio) - 16_384
            return max(meta.audioDataOffset, est)
        }
        return meta.audioDataOffset
    }

    // MARK: - URLSessionDataDelegate (workQueue)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard dataTask === self.dataTask, !cancelled else {
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse {
            if !(200 ..< 300).contains(http.statusCode) {
                completionHandler(.cancel)
                reportError(URLError(.badServerResponse))
                return
            }
            if contentLength == 0 {
                if let rangeHeader = http.value(forHTTPHeaderField: "Content-Range"),
                   let slash = rangeHeader.lastIndex(of: "/"),
                   let total = Int64(rangeHeader[rangeHeader.index(after: slash)...]) {
                    contentLength = total
                } else if response.expectedContentLength > 0 {
                    contentLength = response.expectedContentLength
                }
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard dataTask === self.dataTask, !cancelled, !data.isEmpty else { return }

        if metadata == nil && headerProbeBuffer.count < Self.maxHeaderProbeBytes {
            headerProbeBuffer.append(data)
            if let parsed = FLACParser.parseMetadata(from: headerProbeBuffer) {
                metadata = parsed
                headerProbeBuffer.removeAll(keepingCapacity: false)
                if initialSeekSeconds > 0.5 {
                    let target = initialSeekSeconds
                    initialSeekSeconds = 0
                    if mirrorActive, let writer = partWriter {
                        try? writer.write(contentsOf: data)
                        mirrorBytesWritten += UInt64(data.count)
                    }
                    seekOnQueue(to: target)
                    return
                }
            } else if headerProbeBuffer.count >= Self.maxHeaderProbeBytes {
                headerProbeBuffer.removeAll(keepingCapacity: false)
            }
        }

        if mirrorActive, let writer = partWriter {
            do {
                try writer.write(contentsOf: data)
                mirrorBytesWritten += UInt64(data.count)
            } catch {
                closePartMirror(removeFile: true)
            }
            scheduleDrainIfNeeded()
        } else {
            rangePendingBytes.append(data)
            scheduleDrainIfNeeded()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.dataTask, !cancelled else { return }
        if let error {
            if (error as NSError).code == NSURLErrorCancelled { return }
            reportError(error)
            return
        }
        if mirrorActive {
            mirrorDownloadDone = true
            try? partWriter?.close()
            partWriter = nil
            FLACFileStore.commitPart(partURL, to: cacheURL)
            onCacheCommitted?(cacheURL)
        }
        networkEndedForCurrentGeneration = true
        scheduleDrainIfNeeded()
    }

    // MARK: - Drain & Decode Loop (workQueue)

    private func scheduleDrainIfNeeded() {
        guard !drainScheduled, !cancelled else { return }
        drainScheduled = true
        workQueue.async { [weak self] in
            self?.drainStep()
        }
    }

    private func drainStep() {
        drainScheduled = false
        guard !cancelled, !decodingSuspended else { return }

        let chunkSize = 32 * 1024
        let chunk: Data
        if mirrorActive || rangeReadingFromPart {
            guard mirrorReadOffset < mirrorBytesWritten, let reader = partReader else {
                if mirrorDownloadDone || networkEndedForCurrentGeneration {
                    finishCurrentDecodeStream()
                }
                return
            }
            let avail = Int(min(UInt64(chunkSize), mirrorBytesWritten - mirrorReadOffset))
            do {
                try reader.seek(toOffset: mirrorReadOffset)
                guard let readData = try reader.read(upToCount: avail), !readData.isEmpty else { return }
                mirrorReadOffset += UInt64(readData.count)
                chunk = readData
            } catch {
                reportError(error)
                return
            }
        } else {
            guard !rangePendingBytes.isEmpty else {
                if networkEndedForCurrentGeneration {
                    finishCurrentDecodeStream()
                }
                return
            }
            let count = min(chunkSize, rangePendingBytes.count)
            chunk = rangePendingBytes.prefix(count)
            rangePendingBytes.removeFirst(count)
        }

        feedBytesToParser(chunk)

        let hasMore = (mirrorActive || rangeReadingFromPart)
            ? (mirrorReadOffset < mirrorBytesWritten || (mirrorDownloadDone && !finishedCurrentGeneration))
            : (!rangePendingBytes.isEmpty || (networkEndedForCurrentGeneration && !finishedCurrentGeneration))
        if !decodingSuspended && hasMore {
            scheduleDrainIfNeeded()
        }
    }

    private func feedBytesToParser(_ data: Data) {
        guard !cancelled else { return }

        if awaitingFrameSync {
            guard let meta = metadata else { return }
            syncSearchBuffer.append(data)
            guard let found = FLACParser.findFirstValidFrame(in: syncSearchBuffer, info: meta.info) else {
                if syncSearchBuffer.count > 256 * 1024 {
                    syncSearchBuffer.removeFirst(syncSearchBuffer.count - 32 * 1024)
                }
                return
            }
            awaitingFrameSync = false
            let alignedSlice = syncSearchBuffer.subdata(in: found.offset ..< syncSearchBuffer.count)
            syncSearchBuffer.removeAll(keepingCapacity: true)

            let maxTrim = UInt64(meta.info.sampleRate * 4)
            if found.firstSample <= seekTargetSample && (seekTargetSample - found.firstSample) <= maxTrim {
                framesToTrim = Int(seekTargetSample - found.firstSample)
                currentAnchorFrame = AVAudioFramePosition(seekTargetSample)
            } else {
                framesToTrim = 0
                currentAnchorFrame = AVAudioFramePosition(found.firstSample)
            }
            onSeekAnchor?(currentAnchorFrame)

            var bootstrap = meta.info.standaloneHeader
            bootstrap.append(alignedSlice)
            parseBytes(bootstrap)
            return
        }

        parseBytes(data)
    }

    private func parseBytes(_ data: Data) {
        guard let streamID, !data.isEmpty else { return }
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return noErr }
            return AudioFileStreamParseBytes(streamID, UInt32(raw.count), base, [])
        }
        if status != noErr {
            reportError(NSError(domain: "FLACStreamSession", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "FLAC 解封装失败 (\(status))"]))
            return
        }
        decodePendingPackets()
    }

    private func finishCurrentDecodeStream() {
        guard !cancelled, !finishedCurrentGeneration else { return }
        finishedCurrentGeneration = true
        if let converter {
            feed.packetCount = 0
            feed.consumed = true
            feed.atEOF = true
            pullDecodedFrames(converter)
            feed.atEOF = false
        }
        flushAccum()
        onDecodingFinished?(activeToken)
    }

    // MARK: - AudioFileStream Callbacks (workQueue)

    fileprivate func handleProperty(streamID: AudioFileStreamID, propertyID: AudioFileStreamPropertyID) {
        switch propertyID {
        case kAudioFileStreamProperty_DataFormat:
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            AudioFileStreamGetProperty(streamID, propertyID, &size, &asbd)
        case kAudioFileStreamProperty_ReadyToProducePackets:
            setUpConverter()
        default:
            break
        }
    }

    private func setUpConverter() {
        guard converter == nil, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else { return }
        guard let output = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: asbd.mSampleRate,
            channels: asbd.mChannelsPerFrame,
            interleaved: false
        ) else { return }

        var inDesc = asbd
        var outDesc = output.streamDescription.pointee
        var conv: AudioConverterRef?
        guard AudioConverterNew(&inDesc, &outDesc, &conv) == noErr, let conv else {
            reportError(NSError(domain: "FLACStreamSession", code: -1, userInfo: [NSLocalizedDescriptionKey: "FLAC 解码器创建失败"]))
            return
        }

        outFormat = output
        converter = conv
        accumCapacity = AVAudioFrameCount(max(4096, output.sampleRate * 0.25))
        accum = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: accumCapacity)

        if !hasNotifiedFormat {
            hasNotifiedFormat = true
            let dur = metadata?.info.duration ?? 0
            onFormat?(output, dur, currentAnchorFrame)
        }
    }

    fileprivate func handlePackets(byteCount: UInt32, packetCount: UInt32,
                                   data: UnsafeRawPointer,
                                   descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
        guard !cancelled, converter != nil, packetCount > 0 else { return }
        let rebase = Int64(pendingPacketBytes.count)
        pendingPacketBytes.append(contentsOf: UnsafeRawBufferPointer(start: data, count: Int(byteCount)))
        if let descriptions {
            for i in 0 ..< Int(packetCount) {
                var desc = descriptions[i]
                desc.mStartOffset += rebase
                pendingPacketDescs.append(desc)
            }
        } else if asbd.mBytesPerPacket > 0 {
            let size = asbd.mBytesPerPacket
            for i in 0 ..< Int(packetCount) {
                pendingPacketDescs.append(AudioStreamPacketDescription(
                    mStartOffset: rebase + Int64(i) * Int64(size),
                    mVariableFramesInPacket: 0,
                    mDataByteSize: size
                ))
            }
        }
    }

    private func decodePendingPackets() {
        guard let converter, !cancelled, !pendingPacketDescs.isEmpty else { return }
        swap(&pendingPacketBytes, &scratchPacketBytes)
        swap(&pendingPacketDescs, &scratchPacketDescs)
        pendingPacketBytes.removeAll(keepingCapacity: true)
        pendingPacketDescs.removeAll(keepingCapacity: true)

        scratchPacketBytes.withUnsafeBytes { raw in
            scratchPacketDescs.withUnsafeMutableBufferPointer { descPtr in
                feed.bytes = raw.baseAddress
                feed.byteCount = raw.count
                feed.descs = descPtr.baseAddress
                feed.packetCount = UInt32(descPtr.count)
                feed.channels = asbd.mChannelsPerFrame
                feed.consumed = false
                feed.atEOF = false
                pullDecodedFrames(converter)
                feed.bytes = nil
                feed.descs = nil
                feed.packetCount = 0
            }
        }
    }

    private func pullDecodedFrames(_ converter: AudioConverterRef) {
        guard let outFormat else { return }
        let chunkFrames: AVAudioFrameCount = 8192
        let bytesPerFrame = UInt32(MemoryLayout<Float>.size)

        while !cancelled {
            guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: chunkFrames) else { return }
            let ablPtr = out.mutableAudioBufferList
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            for i in 0 ..< abl.count {
                abl[i].mDataByteSize = chunkFrames * bytesPerFrame
            }
            var frames: UInt32 = chunkFrames
            let status = AudioConverterFillComplexBuffer(
                converter,
                Self.converterInputProc,
                Unmanaged.passUnretained(feed).toOpaque(),
                &frames,
                ablPtr,
                nil
            )
            if frames > 0 {
                out.frameLength = AVAudioFrameCount(frames)
                deliver(out)
            }
            if status == Self.noDataNowStatus { return }
            if status != noErr {
                reportError(NSError(domain: "FLACStreamSession", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "FLAC 解码失败 (\(status))"]))
                return
            }
            if frames == 0 { return }
        }
    }

    private func deliver(_ buffer: AVAudioPCMBuffer) {
        var offset: AVAudioFrameCount = 0
        if framesToTrim > 0 {
            let drop = min(framesToTrim, Int(buffer.frameLength))
            framesToTrim -= drop
            offset += AVAudioFrameCount(drop)
            if offset >= buffer.frameLength { return }
        }

        while offset < buffer.frameLength {
            guard let accum = self.accum else { break }
            let space = accum.frameCapacity - accum.frameLength
            let count = min(space, buffer.frameLength - offset)
            copyFrames(from: buffer, at: offset, into: accum, count: count)
            offset += count
            if accum.frameLength == accum.frameCapacity {
                flushAccum()
            }
        }
    }

    private func copyFrames(from src: AVAudioPCMBuffer, at srcOffset: AVAudioFrameCount,
                            into dst: AVAudioPCMBuffer, count: AVAudioFrameCount) {
        guard count > 0,
              let srcData = src.floatChannelData,
              let dstData = dst.floatChannelData else { return }
        let channels = Int(min(src.format.channelCount, dst.format.channelCount))
        for ch in 0 ..< channels {
            (dstData[ch] + Int(dst.frameLength))
                .update(from: srcData[ch] + Int(srcOffset), count: Int(count))
        }
        dst.frameLength += count
    }

    private func flushAccum() {
        guard let full = accum, full.frameLength > 0, let outFormat else { return }
        accum = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: accumCapacity)
        onBuffer?(full, activeToken)
    }

    private func reportError(_ error: Error) {
        guard !cancelled else { return }
        cancelOnQueue()
        onError?(error)
    }
}
