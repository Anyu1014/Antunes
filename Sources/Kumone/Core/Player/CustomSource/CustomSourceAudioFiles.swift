import Foundation

/// A completed, read-only file; cache eviction cannot remove it while either consumer holds it.
actor CustomSourceAudioFiles {
    struct Key: Hashable, Sendable {
        let scope: String
        let platform: String
        let trackID: Int
        let quality: AudioQuality
        let scripts: [String]
    }

    final class Clip: Sendable {
        let url: URL
        let descriptor: OfflineAudioDescriptor
        let script: String
        let platform: String

        init(url: URL, descriptor: OfflineAudioDescriptor, script: String, platform: String) {
            self.url = url
            self.descriptor = descriptor
            self.script = script
            self.platform = platform
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    static let shared = CustomSourceAudioFiles(directory: (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("AnTunes-SharedCustomAudio-v1", isDirectory: true))
    private final class Reference {
        weak var clip: Clip?
        init(_ clip: Clip) { self.clip = clip }
    }
    private let directory: URL
    private var living: [Key: Reference] = [:]
    private var recent: [Key: Clip] = [:]
    private var order: [Key] = []
    private var pending: [Key: (UUID, Task<Clip, Error>)] = [:]

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.removeItem(at: directory)
    }

    func acquire(_ key: Key, replace: Bool = false,
                 fetch: (@Sendable (URL) async throws -> Clip)?) async throws -> Clip? {
        if !replace {
            if let (id, task) = pending[key] { return try await complete(key, id: id, task: task) }
            if let clip = living[key]?.clip, FileManager.default.fileExists(atPath: clip.url.path) {
                if recent[key] != nil { touch(key) }
                return clip
            }
        }
        guard let fetch else { return nil }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let folder = directory
        let id = UUID()
        let task = Task { try await fetch(folder) }
        pending[key] = (id, task)
        return try await complete(key, id: id, task: task)
    }

    private func complete(_ key: Key, id: UUID, task: Task<Clip, Error>) async throws -> Clip {
        let result = await task.result
        if pending[key]?.0 == id {
            pending[key] = nil
            if case .success(let clip) = result {
                living = living.filter { $0.value.clip != nil }
                living[key] = Reference(clip)
                recent[key] = clip
                touch(key)
                while order.count > 1 && (order.count > 6 || recent.values.reduce(Int64(0), { $0 + $1.descriptor.byteCount }) > 600 * 1024 * 1024) {
                    recent[order.removeFirst()] = nil
                }
            }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    private func touch(_ key: Key) {
        order.removeAll { $0 == key }
        order.append(key)
    }
}
