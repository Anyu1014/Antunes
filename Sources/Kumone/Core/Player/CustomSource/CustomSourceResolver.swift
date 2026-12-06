import Foundation

/// 通过用户启用的自定义音源脚本解析音频直链与测量延迟。
enum CustomSourceResolver {
    static let searchablePlatforms = ["wy", "tx", "kg"]
    static let tokenOrder = ["128k", "320k", "flac", "flac24bit"]
    static let minimumBitrate: Double = 96_000
    static let preferenceWindow: TimeInterval = 8

    struct ResolvedStream: Sendable {
        let url: URL
        let quality: String
        let scriptName: String
        let isFLAC: Bool
    }

    enum ResolveError: LocalizedError {
        case noStream(String)
        case noMatch

        var errorDescription: String? {
            switch self {
            case .noStream(let msg): return msg
            case .noMatch: return String(localized: "未匹配到歌曲")
            }
        }
    }

    private static let probeSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 6
        return URLSession(configuration: configuration)
    }()

    /// 并行询问所有已启用的脚本，列表靠前的优先胜出。
    static func resolve(track: Track, quality: AudioQuality) async -> ResolvedStream? {
        let scripts = await MainActor.run {
            CustomSourceStore.shared.enabledSources.map { (id: $0.id, name: $0.name) }
        }
        guard !scripts.isEmpty else { return nil }

        enum Outcome: Sendable { case found(ResolvedStream), failed }
        enum Event: Sendable { case finished(Int, Outcome), windowEnded }

        return await withTaskGroup(of: Event.self) { group in
            for (index, script) in scripts.enumerated() {
                group.addTask {
                    do {
                        let (runtime, capabilities) = try await CustomSourceStore.shared.runtime(for: script.id)
                        let stream = try await resolveSingle(track: track, quality: quality, scriptName: script.name,
                                                             runtime: runtime, capabilities: capabilities)
                        return .finished(index, .found(stream))
                    } catch {
                        return .finished(index, .failed)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(preferenceWindow * 1_000_000_000))
                return .windowEnded
            }
            defer { group.cancelAll() }

            var outcomes: [Outcome?] = Array(repeating: nil, count: scripts.count)
            var takesAny = false
            for await event in group {
                switch event {
                case .finished(let idx, let outcome): outcomes[idx] = outcome
                case .windowEnded: takesAny = true
                }
                for outcome in outcomes {
                    if case .found(let stream)? = outcome { return stream }
                    if outcome == nil, !takesAny { break }
                }
                if !outcomes.contains(where: { $0 == nil }) { break }
            }
            return nil
        }
    }

    private static func resolveSingle(track: Track, quality: AudioQuality, scriptName: String,
                                      runtime: LXScriptRuntime, capabilities: LXScriptRuntime.Capabilities) async throws -> ResolvedStream {
        let origin: MusicPlatform = await MainActor.run {
            if let src = track.platformSong?.source { return MusicPlatform(rawValue: src.rawValue) ?? .netease }
            if QQMusicAuth.shared.trackMeta(for: track.id) != nil { return .qq }
            return .netease
        }
        let platforms = candidatePlatforms(for: origin, declared: capabilities)
        guard !platforms.isEmpty else { throw ResolveError.noStream("脚本不支持可匹配的平台") }

        var firstError: Error?
        for platform in platforms {
            guard let info = try? await musicInfo(platform: platform, track: track, origin: origin) else { continue }
            for token in tokens(for: quality, declared: capabilities[platform] ?? []) {
                try Task.checkCancellation()
                do {
                    let address = try await runtime.musicURL(platform: platform, quality: token, musicInfo: info)
                    return try await verifyStream(address, durationMS: max(0, Int(track.duration * 1000)),
                                                  requestedToken: token, scriptName: scriptName)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    firstError = firstError ?? error
                    if case LXScriptRuntime.RuntimeError.requestTimedOut = error { break }
                }
            }
        }
        throw firstError ?? ResolveError.noMatch
    }

    static func candidatePlatforms(for origin: MusicPlatform, declared: LXScriptRuntime.Capabilities) -> [String] {
        let own: String? = switch origin {
        case .netease: "wy"
        case .qq: "tx"
        case .kugou: "kg"
        case .bodian: "kw"
        case .qishui: nil
        }
        let order = (own.map { [$0] } ?? []) + searchablePlatforms.filter { $0 != own }
        return order.filter { declared[$0] != nil }
    }

    static func token(for quality: AudioQuality, declared: [String]) -> String {
        let wanted: String
        switch quality {
        case .standard: wanted = "128k"
        case .higher, .exhigh: wanted = "320k"
        case .lossless: wanted = "flac"
        case .hires, .jyeffect, .sky, .jymaster: wanted = "flac24bit"
        }
        let known = tokenOrder.filter(declared.contains)
        guard !known.isEmpty, let limit = tokenOrder.firstIndex(of: wanted) else { return wanted }
        return known.last { tokenOrder.firstIndex(of: $0)! <= limit } ?? known[0]
    }

    static func tokens(for quality: AudioQuality, declared: [String]) -> [String] {
        let first = token(for: quality, declared: declared)
        let available = tokenOrder.filter { declared.isEmpty || declared.contains($0) }
        guard let limit = tokenOrder.firstIndex(of: first) else { return [first] }
        return [first] + available.filter { tokenOrder.firstIndex(of: $0)! < limit }.reversed()
    }

    private static func interval(_ durationMS: Int) -> String {
        let seconds = max(0, durationMS / 1000)
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private static func baseInfo(name: String, artists: String, album: String, durationMS: Int, platform: String) -> [String: Any] {
        [
            "name": name,
            "singer": artists,
            "albumName": album,
            "interval": interval(durationMS),
            "source": platform,
            "img": "",
            "albumId": "",
            "types": [] as [Any],
            "_types": [:] as [String: Any],
            "typeUrl": [:] as [String: Any],
        ]
    }

    private static func musicInfo(platform: String, track: Track, origin: MusicPlatform) async throws -> [String: Any]? {
        let durationMS = max(0, Int(track.duration * 1000))
        let keyword = track.name + " " + (track.artists.first?.name ?? track.artistNames)
        var info = baseInfo(name: track.name, artists: track.artistNames, album: track.album.name,
                            durationMS: durationMS, platform: platform)
        switch platform {
        case "wy":
            if origin == .netease, track.id > 0 {
                info["songmid"] = String(track.id)
                return info
            }
            let res = try? await MusicAPI.search(keyword, type: .songs, limit: 10, useActivePlatform: false)
            guard let found = res?.songs?.first(where: { PlaybackSources.matches(track, $0) }) else { return nil }
            info["songmid"] = String(found.id)
            return info
        case "tx":
            if origin == .qq, let meta = await MainActor.run(body: { QQMusicAuth.shared.trackMeta(for: track.id) }) {
                info["songmid"] = meta.mid
                info["strMediaMid"] = meta.mediaMid.isEmpty ? meta.mid : meta.mediaMid
                info["songId"] = track.id
                return info
            }
            let songs = await QQMusicAuth.shared.searchSongs(query: keyword, limit: 10)
            guard let found = songs.first(where: { PlaybackSources.matches(track, $0) }),
                  let meta = await MainActor.run(body: { QQMusicAuth.shared.trackMeta(for: found.id) }) else { return nil }
            info["songmid"] = meta.mid
            info["strMediaMid"] = meta.mediaMid.isEmpty ? meta.mid : meta.mediaMid
            info["songId"] = found.id
            return info
        case "kg":
            if origin == .kugou, let hash = track.platformSong?.kugouHash, !hash.isEmpty {
                let aa = track.platformSong?.kugouAlbumAudioId ?? ""
                info["hash"] = hash.uppercased()
                info["songmid"] = aa.isEmpty ? hash.uppercased() : aa
                info["albumAudioId"] = aa
                return info
            }
            let songs = (try? await KugouMusicAPI.shared.searchSongs(keyword: keyword, limit: 10)) ?? []
            guard let found = songs.first(where: {
                PlaybackSources.matches(track, title: $0.name, artist: $0.artists, durationMS: $0.duration * 1000)
            }), let hash = found.kugouHash, !hash.isEmpty else { return nil }
            let aa = found.kugouAlbumAudioId ?? ""
            info["hash"] = hash.uppercased()
            info["songmid"] = aa.isEmpty ? hash.uppercased() : aa
            info["albumAudioId"] = aa
            return info
        case "kw":
            guard origin == .bodian, let rid = track.platformSong?.bodian?.musicID, !rid.isEmpty else { return nil }
            info["songmid"] = rid
            return info
        default:
            return nil
        }
    }

    // MARK: - Probe & Latency

    private enum ProbeResult { case file(Probe), refused(Int), notAudio, unknown }

    private struct Probe {
        let header: Data
        let byteCount: Double?
        var isMP4: Bool { header.count >= 8 && header.dropFirst(4).prefix(4).elementsEqual(Data("ftyp".utf8)) }
        var isFLAC: Bool { header.count >= 4 && header.prefix(4).elementsEqual(Data("fLaC".utf8)) }
    }

    private static func verifyStream(_ address: String, durationMS: Int, requestedToken: String, scriptName: String) async throws -> ResolvedStream {
        guard let url = LXScriptRuntime.url(address), url.host != nil else {
            throw ResolveError.noStream("返回的播放地址无效")
        }
        let fallbackQuality: String = switch requestedToken {
        case "128k": AudioQuality.standard.apiLevel
        case "320k": AudioQuality.exhigh.apiLevel
        case "flac": AudioQuality.lossless.apiLevel
        case "flac24bit": AudioQuality.hires.apiLevel
        default: AudioQuality.exhigh.apiLevel
        }
        guard let (file, bitrate) = try await audioFile(at: url, durationMS: durationMS) else {
            let isFlac = url.pathExtension.lowercased() == "flac" || requestedToken.hasPrefix("flac")
            return ResolvedStream(url: url, quality: fallbackQuality, scriptName: scriptName, isFLAC: isFlac)
        }
        let served = AudioQualityCheck.flacTier(header: file.header)
            ?? AudioQualityCheck.lossyTier(bitrate: bitrate.map { $0 * 0.95 })
        let level = served?.apiLevel ?? fallbackQuality
        let isFlac = file.isFLAC || level == AudioQuality.lossless.apiLevel || level == AudioQuality.hires.apiLevel
        return ResolvedStream(url: url, quality: level, scriptName: scriptName, isFLAC: isFlac)
    }

    private static func audioFile(at url: URL, durationMS: Int) async throws -> (file: Probe, bitrate: Double?)? {
        var result = await probe(url, ranged: true)
        if case .refused = result { result = await probe(url, ranged: false) }
        let file: Probe
        switch result {
        case .file(let found): file = found
        case .refused(let status): throw ResolveError.noStream("播放地址已失效（HTTP \(status)）")
        case .notAudio: throw ResolveError.noStream("返回的不是音频文件")
        case .unknown: return nil
        }
        let seconds = Double(durationMS) / 1000
        let bitrate: Double? = (file.byteCount != nil && seconds > 10) ? (file.byteCount! * 8 / seconds) : nil
        let minimum = file.isMP4 ? minimumBitrate / 2 : minimumBitrate
        if let bitrate, bitrate < minimum { throw ResolveError.noStream("仅提供试听片段") }
        return (file, bitrate)
    }

    static func measureLatency(runtime: LXScriptRuntime, capabilities: LXScriptRuntime.Capabilities) async throws -> Int {
        let platforms = (searchablePlatforms + ["kw"]).filter { capabilities[$0] != nil }
        guard !platforms.isEmpty else { throw ResolveError.noStream("脚本不支持可匹配的平台") }

        var firstError: Error?
        for platform in platforms {
            try Task.checkCancellation()
            do {
                var info = baseInfo(name: "海阔天空", artists: "Beyond", album: "海阔天空", durationMS: 326_000, platform: platform)
                switch platform {
                case "wy": info["songmid"] = "347230"
                case "kw": info["songmid"] = "5886682"
                case "tx":
                    info["songmid"] = "0003ZpE43y0mph"
                    info["strMediaMid"] = "0003ZpE43y0mph"
                    info["songId"] = 102_065_756
                case "kg":
                    let songs = (try? await KugouMusicAPI.shared.searchSongs(keyword: "海阔天空 Beyond", limit: 5)) ?? []
                    guard let hash = songs.first?.kugouHash, !hash.isEmpty else { throw ResolveError.noMatch }
                    let aa = songs.first?.kugouAlbumAudioId ?? ""
                    info["hash"] = hash.uppercased()
                    info["songmid"] = aa.isEmpty ? hash.uppercased() : aa
                    info["albumAudioId"] = aa
                default: continue
                }
                let tok = token(for: .standard, declared: capabilities[platform] ?? [])
                let clock = ContinuousClock()
                let start = clock.now
                let address = try await runtime.musicURL(platform: platform, quality: tok, musicInfo: info)
                guard let url = LXScriptRuntime.url(address), url.host != nil else {
                    throw ResolveError.noStream("返回的播放地址无效")
                }
                guard try await audioFile(at: url, durationMS: 326_000) != nil else {
                    throw ResolveError.noStream("音频服务器没有返回数据")
                }
                let elapsed = (clock.now - start).components
                return max(1, Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                firstError = firstError ?? error
                if case LXScriptRuntime.RuntimeError.requestTimedOut = error { break }
            }
        }
        throw firstError ?? ResolveError.noMatch
    }

    private static func probe(_ url: URL, ranged: Bool) async -> ProbeResult {
        var request = URLRequest(url: url, timeoutInterval: 4)
        if ranged { request.setValue("bytes=0-41", forHTTPHeaderField: "Range") }
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (bytes, response) = try? await probeSession.bytes(for: request),
              let http = response as? HTTPURLResponse else { return .unknown }
        guard (200...299).contains(http.statusCode) else {
            return (400...499).contains(http.statusCode) ? .refused(http.statusCode) : .unknown
        }
        let type = http.mimeType?.lowercased() ?? ""
        if type == "text/html" || type == "application/json" { return .notAudio }
        var header = Data()
        do {
            for try await byte in bytes {
                header.append(byte)
                if header.count == 42 { break }
            }
        } catch { return .unknown }
        let total: Double?
        if http.statusCode == 206,
           let range = http.value(forHTTPHeaderField: "Content-Range"),
           let size = range.split(separator: "/").last.flatMap({ Double($0) }) {
            total = size
        } else if http.statusCode == 200, http.expectedContentLength > 0 {
            total = Double(http.expectedContentLength)
        } else {
            total = nil
        }
        return .file(Probe(header: header, byteCount: total))
    }
}
