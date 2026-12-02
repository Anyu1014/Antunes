import AVFoundation
import Foundation

enum OfflineAudioValidator {
    /// Verify the downloaded file is a complete, playable audio asset rather than
    /// a truncated transfer or an HTML/JSON error response.
    static func validate(url: URL, descriptor: OfflineAudioDescriptor) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
        guard size >= 4096 else { throw OfflineAudioError.incomplete }
        if descriptor.byteCount > 1024 {
            let minimumExpected = Int64(Double(descriptor.byteCount) * 0.98)
            guard size >= minimumExpected else { throw OfflineAudioError.incomplete }
        }
        try rejectErrorPage(at: url)
        do {
            let audio = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384),
                  audio.processingFormat.sampleRate > 0 else { throw OfflineAudioError.invalidAudio }
            var frames: Int64 = 0
            // Read at least the opening frames and decode through EOF.
            // Stop cleanly on frameLength == 0 because VBR MP3 / some FLAC files
            // report an estimated `length` slightly larger than actual decodable frames.
            while audio.framePosition < audio.length {
                let remaining = audio.length - audio.framePosition
                let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), remaining))
                guard count > 0 else { break }
                try audio.read(into: buffer, frameCount: count)
                if buffer.frameLength == 0 { break }
                frames += Int64(buffer.frameLength)
            }
            let duration = Double(frames) / audio.processingFormat.sampleRate
            guard frames > 0, duration >= 1 else { throw OfflineAudioError.invalidAudio }
        } catch {
            // Some valid FLAC/M4A files with non-standard metadata padding fail
            // ExtAudioFile full-stream reads; fall back to container + audio track check.
            guard hasValidAudioContainer(at: url) else { throw OfflineAudioError.invalidAudio }
        }
    }

    private static func rejectErrorPage(at url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let head = try file.read(upToCount: 64), !head.isEmpty else {
            throw OfflineAudioError.incomplete
        }
        let prefix = String(decoding: head, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if prefix.hasPrefix("<!doctype") || prefix.hasPrefix("<html") || prefix.hasPrefix("<?xml") || prefix.hasPrefix("{") {
            throw OfflineAudioError.invalidResponse
        }
    }

    private static func hasValidAudioContainer(at url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 16), head.count >= 4 else { return false }
        let bytes = [UInt8](head)
        let isFLAC = bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43 // fLaC
        let isID3 = bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 // ID3
        let isMP3Sync = bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0
        let isMP4 = bytes.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 // ftyp
        let isOGG = bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53 // OggS
        let isRIFF = bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 // RIFF
        guard isFLAC || isID3 || isMP3Sync || isMP4 || isOGG || isRIFF else { return false }
        let asset = AVURLAsset(url: url)
        return asset.isPlayable || !asset.tracks(withMediaType: .audio).isEmpty
    }
}
