import Foundation

/// 无损及以上（flac）缓存存储：
/// - 缓存键按 `平台_歌曲ID_音质.flac` 稳定命名，签名链接过期刷新后仍可直接复用；
/// - 边下边播时先写入 `.part` 临时文件，整首完整落盘后再原子转正；
/// - 超过容量上限（512 MB）时按最近修改时间自动清理最旧缓存。
enum FLACFileStore {
    private static let maxCacheBytes: Int64 = 512 * 1024 * 1024

    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FLAC", isDirectory: true)
    }

    static func cacheURL(platform: String, trackID: Int, quality: String) -> URL {
        let dir = directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safePlatform = platform.isEmpty ? "ne" : platform
        let safeQuality = quality.isEmpty ? "lossless" : quality
        return dir.appendingPathComponent("\(safePlatform)_\(trackID)_\(safeQuality).flac")
    }

    static func existingCache(platform: String, trackID: Int, quality: String) -> URL? {
        let url = cacheURL(platform: platform, trackID: trackID, quality: quality)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 65_536 {
            return url
        }
        return nil
    }

    static func partURL(for destination: URL) -> URL {
        destination.appendingPathExtension("part.\(UUID().uuidString)")
    }

    static func commitPart(_ part: URL, to destination: URL) {
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destination.path) {
                try? fm.removeItem(at: part)
            } else {
                try fm.moveItem(at: part, to: destination)
            }
            trimIfNeeded(preserving: destination)
        } catch {
            try? fm.removeItem(at: part)
        }
    }

    /// 返回某首歌曲在 `Caches/FLAC` 下已存在的全部完整缓存文件（用于下载直接复用或去重清理）。
    static func cachedFiles(forTrackID trackID: Int) -> [URL] {
        let fm = FileManager.default
        let dir = directory
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles) else {
            return []
        }
        let needle = "_\(trackID)_"
        return urls.filter { url in
            guard url.pathExtension == "flac", url.lastPathComponent.contains(needle) else { return false }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return size > 65_536
        }
    }

    /// 歌曲已进入「我的下载」后移除其在线播放缓存副本，避免双重占用空间。
    static func removeCachedCopies(forTrackID trackID: Int) {
        let fm = FileManager.default
        for url in cachedFiles(forTrackID: trackID) {
            try? fm.removeItem(at: url)
        }
    }

    /// 清空全部 FLAC 在线播放缓存（供设置 → 存储空间一键清缓存调用）。
    static func clearAll() {
        let fm = FileManager.default
        let dir = directory
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else {
            return
        }
        for url in urls {
            try? fm.removeItem(at: url)
        }
    }

    private static func trimIfNeeded(preserving keep: URL) {
        let fm = FileManager.default
        let dir = directory
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in urls where url.pathExtension == "flac" {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let date = values?.contentModificationDate ?? .distantPast
            total += size
            entries.append((url, size, date))
        }
        guard total > maxCacheBytes else { return }

        entries.sort { $0.date < $1.date }
        for entry in entries {
            guard total > maxCacheBytes else { break }
            if entry.url.standardizedFileURL == keep.standardizedFileURL { continue }
            if (try? fm.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }
}
