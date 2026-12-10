import Foundation

/// Caches only picker rows. Selecting one always resolves a fresh stream.
@MainActor
final class CustomSourceQualityMenuCache {
    typealias Option = CustomSourceResolver.MenuOption

    static let shared = CustomSourceQualityMenuCache(
        fileURL: KumoneDirectories.caches("CustomSources").appendingPathComponent("quality-menu-v2.json"))

    private struct Entry: Codable {
        let rows: [Option]
        let updatedAt: Date
    }

    private let fileURL: URL
    private var entries: [String: Entry]
    private var inFlight: [String: Task<[Option], Never>] = [:]

    init(fileURL: URL) {
        self.fileURL = fileURL
        entries = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func rows(for key: String) -> [Option] { entries[key]?.rows ?? [] }

    /// 面板只在没有记录时扫一次：扫一次就是一次全平台全档位的脚本请求，重复扫会打满音源的分钟配额。
    /// 换歌 / 换账号 / 换音源都会换 key，所以旧记录不会串到别的曲目上。
    /// 上次扫到空结果时留 60 秒冷却，失败后连点面板不会连环重试。
    func needsRefresh(_ key: String, now: Date = Date()) -> Bool {
        guard let entry = entries[key] else { return true }
        guard entry.rows.isEmpty else { return false }
        let age = now.timeIntervalSince(entry.updatedAt)
        return age < 0 || age >= 60
    }

    func refresh(_ key: String, load: @escaping @MainActor () async -> [Option]) async -> [Option] {
        if let task = inFlight[key] { return await task.value }
        if !needsRefresh(key) { return rows(for: key) }
        let task = Task { @MainActor in
            defer { inFlight[key] = nil }
            let rows = await load()
            entries[key] = Entry(rows: rows, updatedAt: Date())
            if entries.count > 200, let oldest = entries.min(by: { $0.value.updatedAt < $1.value.updatedAt })?.key {
                entries[oldest] = nil
            }
            if let data = try? JSONEncoder().encode(entries) { try? data.write(to: fileURL, options: .atomic) }
            return rows
        }
        inFlight[key] = task
        return await task.value
    }
}
