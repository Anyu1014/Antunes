import Foundation

/// 用「保存的网易云账号」的 cookie 建一个隔离的 `MusicClient`。
///
/// 存在的原因：切到别的平台时 `AccountStore.deactivateForSwitch()` 会清掉网易云会话，
/// 于是搜索里点播网易云的 VIP 歌时请求是**匿名**的，服务端只回 30 秒试听
/// （`SongURLData.freeTrialInfo != nil` → 「VIP 歌曲，当前为试听片段」）。
/// 播放链路用这里的 client 取直链，效果等同于「切回网易云再播」。
@MainActor
final class SavedNeteaseSession {
    static let shared = SavedNeteaseSession()

    private var cached: (token: String, client: MusicClient)?
    let guestClient = MusicClient(configuration: .ephemeral, persistsCookies: false)

    private var savedAccount: SavedPlaybackAccount? {
        AccountStore.shared.savedPlaybackAccounts().first
    }

    var homeAccountID: Int? { savedAccount.flatMap { Int($0.id) } }

    /// 网易云不是当前激活平台时返回带 cookie 的 client；否则返回 nil（调用方沿用默认共享 client）。
    func client() -> MusicClient? {
        guard AccountStore.shared.activePlatform != .netease else { return nil }
        guard let account = savedAccount,
              let token = account.credentials["MUSIC_U"], !token.isEmpty else { return nil }
        if let cached, cached.token == token { return cached.client }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        let client = MusicClient(configuration: configuration, persistsCookies: false)
        client.setCookies(account.credentials)
        cached = (token, client)
        return client
    }

    /// 切账号/退出登录后丢掉缓存的 client，避免拿着旧 cookie 继续请求。
    func invalidate() {
        cached = nil
    }
}
