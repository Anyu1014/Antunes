import Foundation

typealias NeteaseAPI = MusicAPI
typealias NeteaseAPIError = MusicAPIError

enum SongCommentSort: String, Sendable {
    case hot
    case latest
}

enum CodaPaths {
    static var applicationSupport: URL { applicationSupportDirectory }

    static var applicationSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Antunes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var cachesDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Antunes", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func diagnosticFile(named name: String) -> URL {
        cachesDirectory.appendingPathComponent(name)
    }
}

/// 与 Coda 对齐的音质选项结构体（供 KugouMusicAPI / QishuiPlayback 使用）。
struct AudioQualityOption: Identifiable, Equatable {
    let quality: AudioQuality
    let title: String
    var id: String { quality.rawValue }

    static func qishuiLocal(url: URL, level: String?, duration: TimeInterval) -> Self? {
        guard let level, let quality = AudioQuality(rawValue: level),
              let measured = localBitrate(url: url, duration: duration) else { return nil }
        return .init(quality: quality, title: titled(quality.displayName, bitrate: measured.value, estimated: measured.estimated))
    }

    static func qishui(quality: AudioQuality, bitrate: Int?, byteCount: Int, durationMS: Int) -> Self {
        let measured = Self.bitrate(reported: bitrate.map(Double.init), byteCount: Double(byteCount),
                                    durationSeconds: Double(durationMS) / 1000)
        return .init(quality: quality, title: titled(quality.displayName, bitrate: measured?.value,
                                                     estimated: measured?.estimated ?? false))
    }

    static func unifiedLocal(url: URL, quality: AudioQuality, duration: TimeInterval) -> Self {
        let measured = localBitrate(url: url, duration: duration)
        return .init(quality: quality, title: unifiedTitle(quality: quality, bitrate: measured?.value,
                                                           estimated: measured?.estimated ?? false))
    }

    private static func localBitrate(url: URL, duration: TimeInterval) -> (value: Double, estimated: Bool)? {
        guard url.isFileURL else { return nil }
        if let bitrate = AudioQualityCheck.localBitrate(url: url) { return (Double(bitrate), false) }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Double.init)
        return bitrate(reported: nil, byteCount: bytes, durationSeconds: duration)
    }

    static func bitrate(reported: Double?, byteCount: Double?, durationSeconds: Double?) -> (value: Double, estimated: Bool)? {
        if let reported, reported.isFinite, reported > 0 { return (reported, false) }
        return estimatedBitrate(byteCount: byteCount, durationSeconds: durationSeconds).map { ($0, true) }
    }

    static func estimatedBitrate(byteCount: Double?, durationSeconds: Double?) -> Double? {
        guard let byteCount, let durationSeconds, byteCount.isFinite, durationSeconds.isFinite,
              byteCount > 0, durationSeconds > 0 else { return nil }
        let bitrate = byteCount * 8 / durationSeconds
        return bitrate.isFinite && bitrate > 0 ? bitrate : nil
    }

    static func unifiedTitle(quality: AudioQuality, reportedBitrate: Double?,
                             byteCount: Double?, durationSeconds: Double?) -> String {
        let measured = bitrate(reported: reportedBitrate, byteCount: byteCount, durationSeconds: durationSeconds)
        return unifiedTitle(quality: quality, bitrate: measured?.value, estimated: measured?.estimated ?? false)
    }

    static func unifiedTitle(quality: AudioQuality, bitrate: Double? = nil, estimated: Bool = false) -> String {
        let name: String
        switch quality {
        case .standard: name = "标准"
        case .higher, .exhigh: name = "高品质"
        case .lossless: name = "无损"
        case .hires: name = "Hi-Res"
        case .jyeffect: name = "高清环绕声"
        case .sky: name = "沉浸环绕声"
        case .jymaster: name = "超清母带"
        }
        return titled(name, bitrate: bitrate, estimated: estimated)
    }

    static func titled(_ name: String, bitrate: Double?, estimated: Bool) -> String {
        guard let bitrate, bitrate.isFinite, bitrate > 0 else { return name }
        let kbps = bitrate / 1000
        let rounded = String(format: "%.1f", kbps)
        let text = rounded.hasSuffix(".0") ? String(rounded.dropLast(2)) : rounded
        return "\(name) · \(estimated ? "约" : "")\(text) kbps"
    }

    static func unified(_ options: [AudioQualityOption]) -> [AudioQualityOption] {
        var result: [AudioQualityOption] = []
        for option in options.sorted(by: { (AudioQuality.allCases.firstIndex(of: $0.quality) ?? 0) < (AudioQuality.allCases.firstIndex(of: $1.quality) ?? 0) }) {
            guard [.standard, .higher, .exhigh, .lossless, .hires].contains(option.quality) else { continue }
            if option.quality == .exhigh { result.removeAll { $0.quality == .higher } }
            if !result.contains(where: { $0.quality == option.quality }) { result.append(option) }
        }
        return result
    }

    static func responseTitle(name: String?, format: String? = nil, bitrate: Int? = nil, fallback: String) -> String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        var parts: [String] = []
        if let format, !format.isEmpty { parts.append(format) }
        if let bitrate, bitrate > 0 { parts.append("\(bitrate >= 1000 ? bitrate / 1000 : bitrate) kbps") }
        return parts.isEmpty ? fallback : parts.joined(separator: " · ")
    }
}

/// 供 QishuiPlayback 解析歌词使用的最小兼容层。
enum AlternativeLyricsAPI {
    enum Failure: Error {
        case noMatch
        case invalidResponse
    }

    static func instrumentalResponse() -> LyricResponse {
        let payload: [String: Any] = ["lrc": ["lyric": "[00:00.00]纯音乐，请欣赏"], "nolyric": false]
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        return (try? JSONDecoder().decode(LyricResponse.self, from: data))
            ?? (try! JSONDecoder().decode(LyricResponse.self, from: Data("{}".utf8)))
    }

    static func response(lrc: String, translation: String? = nil) throws -> LyricResponse {
        guard !lrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.noMatch }
        var payload: [String: Any] = ["lrc": ["lyric": lrc], "nolyric": false]
        if let translation, !translation.isEmpty {
            payload["tlyric"] = ["lyric": translation]
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(LyricResponse.self, from: data)
    }

    static func parseKRC(_ content: String) throws -> LyricResponse {
        // 将 KRC 行级/字级时间转换为标准 LRC 行，保证与 LyricsParser 兼容。
        var lrcLines: [String] = []
        for raw in content.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") else { continue }
            let header = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let parts = header.split(separator: ",")
            guard parts.count == 2, let startMS = Int(parts[0]) else { continue }
            let body = String(trimmed[trimmed.index(after: close)...])
                .replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { continue }
            let totalSec = Double(startMS) / 1000.0
            let mm = Int(totalSec) / 60
            let ss = totalSec - Double(mm * 60)
            lrcLines.append(String(format: "[%02d:%05.2f]%@", mm, ss, body))
        }
        guard !lrcLines.isEmpty else { throw Failure.noMatch }
        return try response(lrc: lrcLines.joined(separator: "\n"))
    }
}
