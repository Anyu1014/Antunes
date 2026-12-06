import Foundation

struct CacheUsage: Equatable, Sendable {
    let bytes: Int64

    static let zero = CacheUsage(bytes: 0)

    var formatted: String {
        Self.formatted(bytes)
    }

    static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
