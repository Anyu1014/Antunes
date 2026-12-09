import Foundation
import Testing
@testable import KumoneCore

@Suite("Custom source quality menu cache")
@MainActor
struct CustomSourceQualityMenuCacheTests {
    @Test func persistedRowsAppearBeforeARefreshAndSurviveAnEmptyScan() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }

        let old = CustomSourceResolver.MenuOption(sourceID: "fixture", sourceName: "Source",
                                                  platform: "wy", token: "master", quality: .hires)
        let cache = CustomSourceQualityMenuCache(fileURL: file)
        #expect(cache.needsRefresh("song"))
        _ = await cache.refresh("song") { [old] }
        let reopened = CustomSourceQualityMenuCache(fileURL: file)
        #expect(reopened.rows(for: "song").map(\.token) == ["master"])
        #expect(reopened.rows(for: "another song").isEmpty)
        #expect(!reopened.needsRefresh("song"))
        #expect(reopened.needsRefresh("song", now: Date(timeIntervalSinceNow: 60)))

        var stale = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [String: Any]])
        stale["song"]?["updatedAt"] = 0.0
        try JSONSerialization.data(withJSONObject: stale).write(to: file)
        let expired = CustomSourceQualityMenuCache(fileURL: file)
        #expect(expired.needsRefresh("song"))
        let failed = await expired.refresh("song") { [] }
        #expect(failed.isEmpty)
        #expect(expired.rows(for: "song").map(\.token) == ["master"])
    }
}
