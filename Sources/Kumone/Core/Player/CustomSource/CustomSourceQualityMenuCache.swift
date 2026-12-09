import Foundation

/// Caches only picker rows. Selecting one always resolves a fresh stream.
@MainActor
final class CustomSourceQualityMenuCache {
    typealias Option = CustomSourceResolver.MenuOption

    static let shared = CustomSourceQualityMenuCache(
        fileURL: KumoneDirectories.caches("CustomSources").appendingPathComponent("quality-menu-v1.json"))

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

    func needsRefresh(_ key: String, now: Date = Date()) -> Bool {
        guard let entry = entries[key] else { return true }
        let age = now.timeIntervalSince(entry.updatedAt)
        return age < 0 || age >= 30
    }

    func refresh(_ key: String, load: @escaping @MainActor () async -> [Option]) async -> [Option] {
        if let task = inFlight[key] { return await task.value }
        if !needsRefresh(key) { return rows(for: key) }
        let task = Task { @MainActor in
            defer { inFlight[key] = nil }
            let rows = await load()
            // An empty scan can also be a network failure; keep the last good list.
            guard !rows.isEmpty else { return rows }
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
