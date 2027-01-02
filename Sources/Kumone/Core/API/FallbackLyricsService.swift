import Foundation

/// 单曲手动歌词来源偏好（按歌曲持久化）。
enum LyricsSourcePreference: String, CaseIterable, Identifiable {
    case auto
    case netease
    case qq
    case kugou
    case bodian
    case spotify
    case appleMusic = "applemusic"
    case lrclib

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return String(localized: "自动（默认）", bundle: AppLanguage.bundle)
        case .netease: return String(localized: "网易云音乐", bundle: AppLanguage.bundle)
        case .qq: return String(localized: "QQ 音乐", bundle: AppLanguage.bundle)
        case .kugou: return String(localized: "酷狗音乐", bundle: AppLanguage.bundle)
        case .bodian: return String(localized: "波点音乐", bundle: AppLanguage.bundle)
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        case .lrclib: return "LRCLIB"
        }
    }

    /// 参与自动配对的可选歌词来源（按顺序尝试）。
    static let matchableSources: [LyricsSourcePreference] = [.netease, .qq, .kugou, .bodian, .appleMusic, .spotify, .lrclib]
}

/// 五平台统一免登录兜底歌词服务 & 单曲手动指定歌词来源。
enum FallbackLyricsService {
    /// v2：按「平台 + 唯一曲目标识」隔离单曲歌词来源，避免跨平台同 ID 或 id==0 串歌污染。
    private static let trackSourcesKey = "lyrics.trackSources.v2"

    @MainActor
    static func storageKey(for track: Track) -> String? {
        if let ps = track.platformSong {
            let key = ps.identityKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && key != "0" {
                return "\(ps.source.rawValue):\(key)"
            }
        }
        if let qqMid = QQMusicAuth.shared.trackMeta(for: track.id)?.mid, !qqMid.isEmpty {
            return "qq:\(qqMid)"
        }
        if track.id > 0 {
            return "netease:\(track.id)"
        }
        return nil
    }

    @MainActor
    static func source(for track: Track) -> LyricsSourcePreference {
        guard let key = storageKey(for: track) else { return .auto }
        let map = UserDefaults.standard.dictionary(forKey: trackSourcesKey) as? [String: String] ?? [:]
        guard let raw = map[key], let pref = LyricsSourcePreference(rawValue: raw) else {
            return .auto
        }
        return pref
    }

    @MainActor
    static func setSource(_ source: LyricsSourcePreference, for track: Track) {
        guard let key = storageKey(for: track) else { return }
        var map = UserDefaults.standard.dictionary(forKey: trackSourcesKey) as? [String: String] ?? [:]
        if source == .auto {
            map.removeValue(forKey: key)
        } else {
            map[key] = source.rawValue
        }
        UserDefaults.standard.set(map, forKey: trackSourcesKey)
    }

    static func hasUsableLyrics(_ response: LyricResponse?) -> Bool {
        guard let response, response.nolyric != true else { return false }
        let parsed = LyricsParser.parse(response)
        let lines = parsed.lines.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return false }
        if lines.count == 1 {
            let only = lines[0]
            if only.contains("暂无歌词") || only.contains("纯音乐") || only.contains("没有填词") || only.contains("无歌词") {
                return false
            }
        }
        return true
    }

    static func resolve(for track: Track, source: LyricsSourcePreference) async -> LyricResponse? {
        let matchTrack = await PlaybackTrackMatch.resolveMatchingTrack(track)
        let cleaned = cleanMeta(title: matchTrack.name, artist: matchTrack.artistNames)
        guard !cleaned.title.isEmpty || source == .qq else { return nil }
        let durationSec = track.duration > 0 ? track.duration : 0
        switch source {
        case .auto:
            return await resolveWithSource(for: track)?.response
        case .netease:
            return await matchNetease(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec, excludeID: -1)
        case .qq:
            return await manualQQ(track, title: cleaned.title, artist: cleaned.artist)
        case .kugou:
            return await matchKugou(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
        case .bodian:
            return await matchBodian(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
        case .spotify:
            return await matchSpotify(track: track, title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
        case .appleMusic:
            return await matchAppleMusic(track: track, title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
        case .lrclib:
            return await matchLRCLIB(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
        }
    }

    /// 自动在可选歌词来源中分别配对；命中后返回歌词与命中的来源，供调用方自动切换并记忆；
    /// 若均无结果则返回 nil（保持默认 auto 不动）。
    static func resolveWithSource(for track: Track) async -> (response: LyricResponse, source: LyricsSourcePreference)? {
        let matchTrack = await PlaybackTrackMatch.resolveMatchingTrack(track)
        let cleaned = cleanMeta(title: matchTrack.name, artist: matchTrack.artistNames)
        guard !cleaned.title.isEmpty else { return nil }
        let durationSec = track.duration > 0 ? track.duration : 0

        for candidate in LyricsSourcePreference.matchableSources {
            let res: LyricResponse?
            switch candidate {
            case .netease:
                res = await matchNetease(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec, excludeID: track.id)
            case .qq:
                res = await matchQQ(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
            case .kugou:
                res = await matchKugou(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
            case .bodian:
                res = await matchBodian(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
            case .spotify:
                res = await matchSpotify(track: track, title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
            case .appleMusic:
                res = await matchAppleMusic(track: track, title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
            case .lrclib:
                res = await matchLRCLIB(title: cleaned.title, artist: cleaned.artist, durationSec: durationSec)
            case .auto:
                res = nil
            }
            if let res, hasUsableLyrics(res) {
                return (res, candidate)
            }
        }
        return nil
    }

    // MARK: - Unified Cross-Language Lyric Matching

    private static func lyricSearchQueries(title: String, artist: String) -> [String] {
        let stripped = PlaybackTrackMatch.strippedTitle(title)
        let cleanTitle = PlaybackTrackMatch.toSimplified(stripped.isEmpty ? title : stripped)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryArtist = artist.components(separatedBy: CharacterSet(charactersIn: "、/,，;；&")).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var raw: [String] = []
        let targetArtist = PlaybackTrackMatch.preferredChineseAlias(for: primaryArtist)
            ?? PlaybackTrackMatch.toSimplified(primaryArtist)
        if let cnAlias = PlaybackTrackMatch.preferredChineseAlias(for: primaryArtist) {
            raw.append("\(cleanTitle) \(cnAlias)")
        }
        if !PlaybackTrackMatch.hasCJK(cleanTitle), cleanTitle.contains("-") || cleanTitle.contains("_") {
            let compact = PlaybackTrackMatch.pinyinKey(cleanTitle)
            if compact.count >= 4 {
                raw.append(targetArtist.isEmpty ? compact : "\(compact) \(targetArtist)")
            }
            let spaced = cleanTitle.replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !spaced.isEmpty {
                raw.append(targetArtist.isEmpty ? spaced : "\(spaced) \(targetArtist)")
            }
        }
        if !primaryArtist.isEmpty {
            raw.append("\(cleanTitle) \(PlaybackTrackMatch.toSimplified(primaryArtist))")
            raw.append("\(title) \(primaryArtist)")
        }
        raw.append(cleanTitle)
        var seen = Set<String>()
        var out: [String] = []
        for q in raw {
            let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted { out.append(trimmed) }
        }
        return out
    }

    /// 统一歌词候选打分（与借源匹配同规则：繁简归一 + 拼音 ↔ 汉字 + 歌手中英文别名；歌名必须命中，绝不凭时长误配别的歌）。
    private static func scoreCandidate(
        targetTitle: String,
        targetArtist: String,
        targetDurSec: TimeInterval,
        candTitle: String,
        candArtist: String,
        candDurSec: TimeInterval
    ) -> Int {
        guard !candTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return -1 }
        if targetDurSec > 5 && candDurSec > 5 && abs(candDurSec - targetDurSec) > 10 { return -1 }
        guard PlaybackTrackMatch.sameTitle(targetTitle, candTitle) else { return -1 }
        let artistMatched = targetArtist.isEmpty || candArtist.isEmpty
            ? false
            : PlaybackTrackMatch.artistMatches(targetArtist, candArtist)
        let k1 = PlaybackTrackMatch.key(targetTitle), k2 = PlaybackTrackMatch.key(candTitle)
        var score = (k1 == k2) ? 50 : 40
        if artistMatched { score += 30 }
        if targetDurSec > 5 && candDurSec > 5 {
            let diff = abs(candDurSec - targetDurSec)
            if diff <= 2.5 { score += 20 }
            else if diff <= 5 { score += 10 }
        }
        return score
    }

    // MARK: - Spotify Lyrics

    private static func matchSpotify(track: Track, title: String, artist: String, durationSec: TimeInterval) async -> LyricResponse? {
        let creds = await MainActor.run {
            ProviderPlatformOverride.homeCredentials(for: .spotify)
                ?? ExtraPlatformAuthStore.shared.savedHomeAccount(for: .spotify)?.credentials
        }
        guard let creds, !creds.isEmpty else { return nil }
        try? SpotifyMusicAPI.shared.restore(creds)

        var targetID = track.platformSong?.spotify?.trackID ?? ""
        if targetID.isEmpty {
            var bestID = ""
            var bestScore = -1
            for q in lyricSearchQueries(title: title, artist: artist).prefix(2) {
                guard let candidates = try? await SpotifyMusicAPI.shared.searchSongs(keyword: q, limit: 8, offset: 0),
                      !candidates.isEmpty else { continue }
                for s in candidates {
                    guard let tid = s.spotify?.trackID, !tid.isEmpty else { continue }
                    let sc = scoreCandidate(targetTitle: title, targetArtist: artist, targetDurSec: durationSec,
                                            candTitle: s.name, candArtist: s.artists, candDurSec: s.duration)
                    if sc > bestScore { bestScore = sc; bestID = tid }
                }
                if bestScore >= 70 { break }
            }
            targetID = bestID
        }
        guard !targetID.isEmpty,
              let raw = try? await SpotifyMusicAPI.shared.getLyrics(trackID: targetID),
              !raw.isEmpty else { return nil }
        return try? PlatformMusicAPI.decode(LyricResponse.self, ["lrc": ["lyric": raw], "nolyric": false])
    }

    // MARK: - Apple Music Lyrics (TTML / Word-by-Word)

    private static func matchAppleMusic(track: Track, title: String, artist: String, durationSec: TimeInterval) async -> LyricResponse? {
        let creds = await MainActor.run {
            ProviderPlatformOverride.homeCredentials(for: .appleMusic)
                ?? ExtraPlatformAuthStore.shared.savedHomeAccount(for: .appleMusic)?.credentials
        }
        guard let creds, !creds.isEmpty else { return nil }

        var rawID = track.platformSong?.appleMusic?.rawID ?? ""
        var catalogID = track.platformSong?.appleMusic?.catalogID ?? ""
        if rawID.isEmpty && catalogID.isEmpty {
            var bestRaw = ""
            var bestCat = ""
            var bestScore = -1
            for q in lyricSearchQueries(title: title, artist: artist).prefix(2) {
                guard let bundle = try? await AppleMusicAPI.shared.search(keyword: q, limit: 8, offset: 0, credentials: creds),
                      !bundle.songs.isEmpty else { continue }
                for s in bundle.songs {
                    let rid = s.appleMusic?.rawID ?? ""
                    let cid = s.appleMusic?.catalogID ?? ""
                    guard !rid.isEmpty || !cid.isEmpty else { continue }
                    let sc = scoreCandidate(targetTitle: title, targetArtist: artist, targetDurSec: durationSec,
                                            candTitle: s.name, candArtist: s.artists, candDurSec: s.duration)
                    if sc > bestScore { bestScore = sc; bestRaw = rid; bestCat = cid }
                }
                if bestScore >= 70 { break }
            }
            rawID = bestRaw
            catalogID = bestCat
        }
        guard !rawID.isEmpty || !catalogID.isEmpty,
              let parsed = try? await AppleMusicAPI.shared.getLyrics(rawID: rawID, catalogID: catalogID, credentials: creds),
              !parsed.lrc.isEmpty else { return nil }
        var payload: [String: Any] = ["lrc": ["lyric": parsed.lrc], "nolyric": false]
        if !parsed.yrc.isEmpty { payload["yrc"] = ["lyric": parsed.yrc] }
        return try? PlatformMusicAPI.decode(LyricResponse.self, payload)
    }

    static func resolve(for track: Track) async -> LyricResponse? {
        await resolveWithSource(for: track)?.response
    }

    // MARK: - Bodian (Kuwo) Public Lyrics

    private static func matchBodian(title: String, artist: String, durationSec: TimeInterval) async -> LyricResponse? {
        let api = await BodianMusicAPI.lyricsClient
        var bestID: String?
        var bestScore = -1
        for keyword in lyricSearchQueries(title: title, artist: artist).prefix(2) {
            guard let result = try? await api.searchSongs(keyword: keyword, limit: 8, offset: 0) else { continue }
            for song in result.songs {
                guard let mid = song.bodian?.musicID, !mid.isEmpty else { continue }
                let score = scoreCandidate(targetTitle: title, targetArtist: artist, targetDurSec: durationSec,
                                           candTitle: song.name, candArtist: song.artists, candDurSec: song.duration)
                if score > bestScore {
                    bestScore = score
                    bestID = mid
                }
            }
            if bestScore >= 70 { break }
        }
        guard let mid = bestID, let resp = try? await api.lyric(musicID: mid), hasUsableLyrics(resp) else { return nil }
        return resp
    }

    // MARK: - 1.5. QQ Music Public Lyrics

    // Manual QQ selection uses the same catalog and lyric reader as QQ playback.
    // Keep the automatic fallback order and source preferences independent.
    @MainActor
    private static func manualQQ(_ track: Track, title: String, artist: String) async -> LyricResponse? {
        let qq = QQMusicAuth.shared
        var tried = Set<String>()
        let knownMID = track.platformSong?.qqMid ?? (track.platformSong == nil ? qq.trackMeta(for: track.id)?.mid : nil)
        if let mid = knownMID, !mid.isEmpty {
            tried.insert(mid)
            if let result = await qq.fetchLyrics(songmid: mid), hasUsableLyrics(result) { return result }
        }
        guard !title.isEmpty else { return nil }
        for query in lyricSearchQueries(title: title, artist: artist).prefix(3) {
            guard !Task.isCancelled else { return nil }
            let hits = await qq.lyricCandidates(query: query)
            var matches: [(mid: String, score: Int)] = []
            for hit in hits {
                let song = hit.track
                let sc = scoreCandidate(targetTitle: title, targetArtist: artist, targetDurSec: track.duration,
                                        candTitle: song.name, candArtist: song.artistNames, candDurSec: song.duration)
                if sc >= 0 { matches.append((hit.mid, sc)) }
            }
            for hit in matches.sorted(by: { $0.score > $1.score }) {
                guard !Task.isCancelled, tried.count < 4 else { return nil }
                guard tried.insert(hit.mid).inserted else { continue }
                if let result = await qq.fetchLyrics(songmid: hit.mid), hasUsableLyrics(result) { return result }
            }
        }
        return nil
    }

    private static func matchQQ(title: String, artist: String, durationSec: TimeInterval) async -> LyricResponse? {
        var bestMid: String?
        var bestScore = -1
        for keyword in lyricSearchQueries(title: title, artist: artist).prefix(2) {
            guard var comps = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp") else { continue }
            comps.queryItems = [
                URLQueryItem(name: "w", value: keyword),
                URLQueryItem(name: "p", value: "1"),
                URLQueryItem(name: "n", value: "8"),
                URLQueryItem(name: "format", value: "json"),
            ]
            guard let url = comps.url else { continue }
            var req = URLRequest(url: url, timeoutInterval: 5)
            req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let d = root["data"] as? [String: Any],
                  let song = d["song"] as? [String: Any],
                  let list = song["list"] as? [[String: Any]] else { continue }
            for item in list {
                guard let mid = item["songmid"] as? String, !mid.isEmpty else { continue }
                let name = item["songname"] as? String ?? ""
                let dur = item["interval"] as? Double ?? 0
                let singers = (item["singer"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: " / ")
                let score = scoreCandidate(targetTitle: title, targetArtist: artist, targetDurSec: durationSec,
                                           candTitle: name, candArtist: singers, candDurSec: dur)
                if score > bestScore {
                    bestScore = score
                    bestMid = mid
                }
            }
            if bestScore >= 70 { break }
        }
        guard let mid = bestMid else { return nil }
        return await QQMusicAuth.fetchPlayLyrics(songmid: mid)
    }

    // MARK: - 1. NetEase Catalog Match

    static func wordTimingForQQ(_ track: Track) async -> String? {
        let meta = cleanMeta(title: track.name, artist: track.artistNames)
        guard !meta.title.isEmpty, !meta.artist.isEmpty else { return nil }
        let query = meta.title + " " + meta.artist
        guard let hits = try? await MusicAPI.search(query, type: .songs, limit: 8, useActivePlatform: false).songs else { return nil }
        let edition = #"(?i)live|现场|伴奏|纯音乐|remix|dj|翻唱|cover"#
        func version(_ name: String) -> String {
            guard let range = name.range(of: edition, options: .regularExpression) else { return "" }
            return name[range].lowercased()
        }
        let artist = normalize(meta.artist)
        let title = normalize(meta.title)
        let variant = version(meta.title)
        let matches = hits.filter { hit in
            let name = normalize(hit.artistNames)
            return hit.id > 0 && !artist.isEmpty && !name.isEmpty && !title.isEmpty &&
                normalize(hit.name) == title && version(hit.name) == variant &&
                (artist.contains(name) || name.contains(artist)) &&
                (track.duration <= 5 || hit.duration <= 5 || abs(hit.duration - track.duration) <= 3)
        }
        guard let hit = matches.min(by: { abs($0.duration - track.duration) < abs($1.duration - track.duration) }) else { return nil }
        return try? await MusicAPI.lyric(id: hit.id).yrc?.lyric
    }

    private static func matchNetease(title: String, artist: String, durationSec: TimeInterval, excludeID: Int) async -> LyricResponse? {
        var bestID: Int?
        var bestScore = -1
        for keyword in lyricSearchQueries(title: title, artist: artist).prefix(2) {
            guard var comps = URLComponents(string: "https://music.163.com/api/search/get/web") else { continue }
            comps.queryItems = [
                URLQueryItem(name: "s", value: keyword),
                URLQueryItem(name: "type", value: "1"),
                URLQueryItem(name: "limit", value: "8"),
                URLQueryItem(name: "offset", value: "0"),
            ]
            guard let url = comps.url else { continue }
            var req = URLRequest(url: url, timeoutInterval: 5)
            req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = root["result"] as? [String: Any],
                  let songs = result["songs"] as? [[String: Any]] else { continue }
            for song in songs {
                guard let sid = song["id"] as? Int, sid > 0, sid != excludeID else { continue }
                let name = song["name"] as? String ?? ""
                let dur = (song["duration"] as? Double ?? 0) / 1000.0
                let artists = (song["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: " / ")
                let score = scoreCandidate(targetTitle: title, targetArtist: artist, targetDurSec: durationSec,
                                           candTitle: name, candArtist: artists, candDurSec: dur)
                if score > bestScore {
                    bestScore = score
                    bestID = sid
                }
            }
            if bestScore >= 70 { break }
        }

        guard let matchedID = bestID else { return nil }
        // 直接走无账号依赖的公开歌词接口，不干扰当前登录态
        guard var lrcComps = URLComponents(string: "https://music.163.com/api/song/lyric") else { return nil }
        lrcComps.queryItems = [
            URLQueryItem(name: "id", value: String(matchedID)),
            URLQueryItem(name: "lv", value: "-1"),
            URLQueryItem(name: "tv", value: "-1"),
            URLQueryItem(name: "rv", value: "-1"),
            URLQueryItem(name: "yv", value: "-1"),
        ]
        guard let lrcURL = lrcComps.url else { return nil }
        var lrcReq = URLRequest(url: lrcURL, timeoutInterval: 5)
        lrcReq.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        guard let (lrcData, _) = try? await URLSession.shared.data(for: lrcReq),
              let decoded = try? JSONDecoder().decode(LyricResponse.self, from: lrcData) else { return nil }
        return decoded
    }

    // MARK: - 2. Kugou Public Lyrics

    private static func matchKugou(title: String, artist: String, durationSec: TimeInterval) async -> LyricResponse? {
        for keyword in lyricSearchQueries(title: title, artist: artist).prefix(2) {
            guard var comps = URLComponents(string: "https://lyrics.kugou.com/search") else { continue }
            var items = [
                URLQueryItem(name: "ver", value: "1"),
                URLQueryItem(name: "man", value: "yes"),
                URLQueryItem(name: "client", value: "pc"),
                URLQueryItem(name: "keyword", value: keyword),
            ]
            if durationSec > 5 {
                items.append(URLQueryItem(name: "duration", value: String(Int(durationSec * 1000))))
            }
            comps.queryItems = items
            guard let url = comps.url,
                  let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 5)),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = root["candidates"] as? [[String: Any]],
                  let first = candidates.first,
                  let cid = first["id"] as? String, !cid.isEmpty,
                  let accesskey = first["accesskey"] as? String, !accesskey.isEmpty else { continue }

            guard var dlComps = URLComponents(string: "https://lyrics.kugou.com/download") else { continue }
            dlComps.queryItems = [
                URLQueryItem(name: "ver", value: "1"),
                URLQueryItem(name: "client", value: "pc"),
                URLQueryItem(name: "id", value: cid),
                URLQueryItem(name: "accesskey", value: accesskey),
                URLQueryItem(name: "fmt", value: "lrc"),
                URLQueryItem(name: "charset", value: "utf8"),
            ]
            guard let dlURL = dlComps.url,
                  let (dlData, _) = try? await URLSession.shared.data(for: URLRequest(url: dlURL, timeoutInterval: 5)),
                  let dlRoot = try? JSONSerialization.jsonObject(with: dlData) as? [String: Any],
                  let contentB64 = dlRoot["content"] as? String,
                  let rawBytes = Data(base64Encoded: contentB64),
                  let lrc = String(data: rawBytes, encoding: .utf8),
                  !lrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            return decodeLRC(lrc)
        }
        return nil
    }

    // MARK: - 3. LRCLIB Public Lyrics

    private static func matchLRCLIB(title: String, artist: String, durationSec: TimeInterval) async -> LyricResponse? {
        guard var comps = URLComponents(string: "https://lrclib.net/api/search") else { return nil }
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: artist)) }
        comps.queryItems = items
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.setValue("Antunes/2.5", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }

        for row in rows {
            guard let synced = row["syncedLyrics"] as? String,
                  !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let dur = row["duration"] as? Double ?? 0
            if durationSec > 5 && dur > 5 && abs(dur - durationSec) > 10 { continue }
            return decodeLRC(synced)
        }
        return nil
    }

    // MARK: - Helpers

    private static func decodeLRC(_ lrc: String) -> LyricResponse? {
        let payload: [String: Any] = ["lrc": ["lyric": lrc], "nolyric": false]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        return try? JSONDecoder().decode(LyricResponse.self, from: data)
    }

    private static func cleanMeta(title: String, artist: String) -> (title: String, artist: String) {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        for ext in [".mp3", ".flac", ".m4a", ".wav", ".aac", ".ogg", ".ape", ".wma"] {
            if t.lowercased().hasSuffix(ext) {
                t = String(t.dropLast(ext.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        var a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["未知歌手", "未知", "unknown", "云盘音乐", "本地音乐"].contains(a.lowercased()) {
            a = ""
        }
        if a.isEmpty, let range = t.range(of: " - ") {
            let left = String(t[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(t[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty && !right.isEmpty {
                a = left
                t = right
            }
        }
        return (t, a)
    }

    private static func normalize(_ text: String) -> String {
        let lower = text.lowercased()
        let stripped = lower.replacingOccurrences(of: #"\([^)]*\)|（[^）]*）|\[[^\]]*\]"#, with: "", options: .regularExpression)
        return stripped.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
}
