import Foundation

/// 「多平台推荐」把别的平台的首页整块搬到当前页面时，需要以**那个平台**的身份拉数据。
/// 用 `@TaskLocal` 而不是全局变量：几个平台块并发加载时互不干扰，任务结束自动失效，
/// 也不会改动用户实际选中的激活平台（侧栏、播放回退链都还是原平台）。
enum ProviderPlatformOverride {
    @TaskLocal static var platform: MusicPlatform?

    /// 当前生效的平台身份：覆盖值优先，否则取用户选中的激活平台。
    @MainActor static var effectiveActive: MusicPlatform? {
        platform ?? ExtraPlatformAuthStore.shared.activePlatform
    }

    static func run<T>(as platform: MusicPlatform?, _ body: () async throws -> T) async rethrows -> T {
        guard let platform else { return try await body() }
        return try await $platform.withValue(platform, operation: body)
    }
}
