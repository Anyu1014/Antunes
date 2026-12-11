import Foundation

/// 「多平台推荐」把别的平台的首页整块搬到当前页面时，需要以**那个平台**的身份拉数据。
/// 用 `@TaskLocal` 而不是全局变量：几个平台块并发加载时互不干扰，任务结束自动失效，
/// 也不会改动用户实际选中的激活平台（侧栏、播放回退链都还是原平台）。
enum ProviderPlatformOverride {
    @TaskLocal static var platform: MusicPlatform?
    @TaskLocal private static var recommendationCredentials: [String: String]?

    static func homeCredentials(for target: MusicPlatform) -> [String: String]? {
        platform == target ? recommendationCredentials : nil
    }

    @MainActor static func homeScope(for target: MusicPlatform) -> String {
        if AccountStore.shared.activePlatform == target {
            return AccountStore.shared.offlineScope ?? "active:\(target.rawValue)"
        }
        return "home:\(target.rawValue):\(homeAccount(for: target)?.id ?? "guest")"
    }

    @MainActor private static func homeAccount(for target: MusicPlatform) -> SavedPlaybackAccount? {
        ExtraPlatformAuthStore.shared.savedPlaybackAccounts().first {
            $0.platform == target.source && !AccountSessionHealth.isExpired(platform: target, id: $0.id)
        }
    }

    @MainActor static func hasHomeAccount(for target: MusicPlatform) -> Bool {
        AccountStore.shared.activePlatform == target || homeAccount(for: target) != nil
    }

    @MainActor static func isCurrentHomeAccount(for target: MusicPlatform, credentials: [String: String]) -> Bool {
        (homeAccount(for: target)?.credentials ?? [:]) == credentials
    }

    @MainActor static func runHome<T>(as target: MusicPlatform?, _ body: () async throws -> T) async rethrows -> T {
        guard let target, AccountStore.shared.activePlatform != target else { return try await body() }
        let credentials = homeAccount(for: target)?.credentials ?? [:]
        return try await run(as: target) {
            try await $recommendationCredentials.withValue(credentials, operation: body)
        }
    }

    /// 当前生效的平台身份：覆盖值优先，否则取用户选中的激活平台。
    @MainActor static var effectiveActive: MusicPlatform? {
        platform ?? ExtraPlatformAuthStore.shared.activePlatform
    }

    static func run<T>(as platform: MusicPlatform?, _ body: () async throws -> T) async rethrows -> T {
        guard let platform else { return try await body() }
        return try await $platform.withValue(platform, operation: body)
    }
}
