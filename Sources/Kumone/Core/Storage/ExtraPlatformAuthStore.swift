import Combine
import Foundation
import Security

/// 酷狗音乐 / 汽水音乐 / 波点音乐 的统一多账号存储与激活管理器。
/// 与 `AccountStore`（网易云）和 `QQMusicAuth`（QQ 音乐）共享全局 5 槽位池（允许单平台多账号），
/// 并严格保持任意时刻仅 1 个账号处于激活态、按账号独立隔离板块配置与离线下载目录。
@MainActor
final class ExtraPlatformAuthStore: ObservableObject {
    static let shared = ExtraPlatformAuthStore()

    struct SavedAccountSummary: Identifiable, Equatable {
        let id: String              // "<prefix>:<userID>", e.g. "kg:12345"
        let platform: MusicPlatform // .kugou | .qishui | .bodian
        let userID: String
        let nickname: String
        let vipBadge: String
        let avatarURL: String
    }

    private struct SavedRecord: Codable, Equatable {
        let id: String
        let platform: MusicPlatform
        let userID: String
        var nickname: String
        var vipBadge: String
        var avatarURL: String
        var credentials: [String: String]
    }

    enum AuthError: LocalizedError {
        case unsupportedPlatform
        case missingIdentity
        case accountLimitReached
        case accountNotFound
        case cannotRemoveActive
        case saveFailed

        var errorDescription: String? {
            switch self {
            case .unsupportedPlatform: return "不支持的平台类型"
            case .missingIdentity: return "未读取到有效的账号标识，请重新登录"
            case .accountLimitReached: return AccountSlotPolicy.limitReachedMessage
            case .accountNotFound: return "未找到已保存的账号"
            case .cannotRemoveActive: return "请先切换或退出当前账号"
            case .saveFailed: return "账号登录状态保存失败"
            }
        }
    }

    private static let keychainService = "com.antunes.extraplatforms"
    private static let savedAccountsAccount = "saved-extra-accounts.v1"
    private static let activeIDKey = "antunes.extraplatforms.activeID.v1"

    @Published private(set) var activePlatform: MusicPlatform? = nil
    @Published private(set) var activeAccountID: String = ""
    @Published private(set) var userID: String = ""
    @Published private(set) var nickname: String = ""
    @Published private(set) var vipBadge: String = ""
    @Published private(set) var avatarURL: String = ""
    @Published private(set) var savedAccounts: [SavedAccountSummary] = []

    var isLoggedIn: Bool { activePlatform != nil && !activeAccountID.isEmpty }

    var activeOfflineScope: String? {
        guard isLoggedIn else { return nil }
        return activeAccountID
    }

    /// 供 `AccountStore` 展示与曲库隔离使用的合成 `UserProfile`（稳定正整数 userId）。
    var syntheticProfile: UserProfile? {
        guard let platform = activePlatform, !userID.isEmpty else { return nil }
        let uid = PlatformMusicAPI.identifier(provider: platform, kind: "user", value: userID)
        let vip = (!vipBadge.isEmpty && vipBadge != "非会员" && vipBadge != "普通会员") ? 11 : 0
        let payload: [String: Any] = [
            "userId": uid,
            "nickname": nickname.isEmpty ? "\(platform.displayName)用户" : nickname,
            "avatarUrl": avatarURL,
            "signature": vipBadge,
            "vipType": vip,
        ]
        return try? PlatformMusicAPI.decode(UserProfile.self, payload)
    }

    private var records: [SavedRecord] = []
    private let defaults = UserDefaults.standard

    private init() {
        records = Self.loadRecordsFromKeychain()
        let savedActive = defaults.string(forKey: Self.activeIDKey) ?? ""
        if !savedActive.isEmpty, let rec = records.first(where: { $0.id == savedActive }) {
            restorePlatformClient(rec)
            activeAccountID = rec.id
            activePlatform = rec.platform
            Theme.activePlatform = rec.platform
        } else {
            activeAccountID = ""
            activePlatform = nil
        }
        publishState()
        if isLoggedIn {
            Task { @MainActor in
                let scope = AccountStore.shared.offlineScope
                DownloadManager.shared.activate(accountScope: scope)
                #if os(iOS)
                SettingsManager.shared.syncSectionSettings(forAccountKey: scope)
                #endif
                await AccountStore.shared.activateExtraPlatformProfile(self.syntheticProfile)
            }
        }
    }

    /// 全局已保存账号总数（五大平台共享 5 个槽位）。
    var totalSavedAccountsCount: Int {
        AccountStore.shared.savedAccounts.count + QQMusicAuth.shared.savedAccounts.count + records.count
    }

    func savedAccounts(for platform: MusicPlatform) -> [SavedAccountSummary] {
        savedAccounts.filter { $0.platform == platform }
    }

    func saveAndActivate(
        platform: MusicPlatform,
        credentials: [String: String],
        nickname incomingNickname: String? = nil,
        avatarURL incomingAvatar: String? = nil,
        vipBadge incomingVip: String? = nil
    ) async throws {
        guard platform.isExtraPlatform else { throw AuthError.unsupportedPlatform }
        let uid = Self.extractUserID(platform: platform, credentials: credentials)
        guard !uid.isEmpty else { throw AuthError.missingIdentity }

        let accountID = "\(platform.scopePrefix):\(uid)"
        let resolvedName = (incomingNickname?.isEmpty == false ? incomingNickname : credentials["nickname"])
            ?? "\(platform.displayName)用户"
        let resolvedAvatar = (incomingAvatar?.isEmpty == false ? incomingAvatar : credentials["avatar"]) ?? ""
        let resolvedVip = (incomingVip?.isEmpty == false ? incomingVip : Self.extractVipBadge(platform: platform, credentials: credentials)) ?? ""

        let record = SavedRecord(
            id: accountID,
            platform: platform,
            userID: uid,
            nickname: resolvedName,
            vipBadge: resolvedVip,
            avatarURL: resolvedAvatar,
            credentials: credentials
        )

        var next = records
        if let idx = next.firstIndex(where: { $0.id == accountID }) {
            next[idx] = record
        } else {
            let otherCount = AccountStore.shared.savedAccounts.count + QQMusicAuth.shared.savedAccounts.count
            guard next.count + otherCount < AccountSlotPolicy.maxAccounts else {
                throw AuthError.accountLimitReached
            }
            next.append(record)
        }

        guard Self.saveRecordsToKeychain(next) else { throw AuthError.saveFailed }

        // 互斥停用网易云和 QQ 音乐（不注销服务端会话，保留其槽位）
        AccountStore.shared.deactivateForSwitch()
        QQMusicAuth.shared.deactivateForSwitch()
        PlayerService.shared.suspendForAccountChange()
        MusicProviderContext.shared.bump()

        records = next
        activeAccountID = accountID
        activePlatform = platform
        defaults.set(accountID, forKey: Self.activeIDKey)
        restorePlatformClient(record)
        Theme.activePlatform = platform
        publishState()

        let scope = AccountStore.shared.offlineScope
        DownloadManager.shared.activate(accountScope: scope)
        #if os(iOS)
        SettingsManager.shared.syncSectionSettings(forAccountKey: scope)
        #endif
        await AccountStore.shared.activateExtraPlatformProfile(syntheticProfile)
        NotificationCenter.default.post(name: .extraPlatformDidUpdate, object: platform)

        // 后台异步刷新会员状态
        Task { await self.refreshMembership(for: accountID) }
    }

    func switchAccount(_ id: String) async throws {
        guard id != activeAccountID else { return }
        guard let record = records.first(where: { $0.id == id }) else {
            throw AuthError.accountNotFound
        }
        AccountStore.shared.deactivateForSwitch()
        QQMusicAuth.shared.deactivateForSwitch()
        PlayerService.shared.suspendForAccountChange()
        MusicProviderContext.shared.bump()

        activeAccountID = record.id
        activePlatform = record.platform
        defaults.set(record.id, forKey: Self.activeIDKey)
        restorePlatformClient(record)
        Theme.activePlatform = record.platform
        publishState()

        let scope = AccountStore.shared.offlineScope
        DownloadManager.shared.activate(accountScope: scope)
        #if os(iOS)
        SettingsManager.shared.syncSectionSettings(forAccountKey: scope)
        #endif
        await AccountStore.shared.activateExtraPlatformProfile(syntheticProfile)
        NotificationCenter.default.post(name: .extraPlatformDidUpdate, object: record.platform)

        Task { await self.refreshMembership(for: record.id) }
    }

    func removeSavedAccount(_ id: String) throws {
        guard id != activeAccountID else { throw AuthError.cannotRemoveActive }
        let next = records.filter { $0.id != id }
        guard Self.saveRecordsToKeychain(next) else { throw AuthError.saveFailed }
        records = next
        publishState()
    }

    func deactivateForSwitch() {
        guard isLoggedIn else { return }
        let prevPlatform = activePlatform
        activeAccountID = ""
        activePlatform = nil
        defaults.set("", forKey: Self.activeIDKey)
        if let prevPlatform, Theme.activePlatform == prevPlatform {
            Theme.activePlatform = .netease
        }
        MusicProviderContext.shared.bump()
        publishState()
    }

    func logout() {
        let currentID = activeAccountID
        let currentPlatform = activePlatform
        let next = records.filter { $0.id != currentID }
        _ = Self.saveRecordsToKeychain(next)
        records = next
        activeAccountID = ""
        activePlatform = nil
        defaults.set("", forKey: Self.activeIDKey)

        if let currentPlatform {
            switch currentPlatform {
            case .kugou: KugouMusicAuth.shared.logout()
            case .qishui: try? QishuiMusicAPI.shared.logout()
            case .bodian: try? BodianMusicAPI.shared.logout()
            case .netease, .qq: break
            }
            if Theme.activePlatform == currentPlatform {
                Theme.activePlatform = .netease
            }
        }
        MusicProviderContext.shared.bump()
        PlayerService.shared.suspendForAccountChange()
        publishState()

        Task { @MainActor in
            await AccountStore.shared.activateExtraPlatformProfile(nil)
            let scope = AccountStore.shared.offlineScope
            DownloadManager.shared.activate(accountScope: scope)
            #if os(iOS)
            SettingsManager.shared.syncSectionSettings(forAccountKey: scope)
            #endif
        }
        NotificationCenter.default.post(name: .extraPlatformDidUpdate, object: nil)
    }

    private func restorePlatformClient(_ record: SavedRecord) {
        switch record.platform {
        case .kugou:
            KugouMusicAuth.shared.restore(record.credentials)
        case .qishui:
            try? QishuiMusicAPI.shared.restore(record.credentials)
        case .bodian:
            try? BodianMusicAPI.shared.restore(record.credentials)
        case .netease, .qq:
            break
        }
    }

    private func refreshMembership(for id: String) async {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let rec = records[idx]
        let membership: MusicMembership
        do {
            switch rec.platform {
            case .kugou:
                membership = try await KugouMusicAPI.shared.membershipStatus(credentials: rec.credentials)
            case .qishui:
                membership = try await QishuiMusicAPI.shared.membership(credentials: rec.credentials)
            case .bodian:
                membership = try await BodianMusicAPI.shared.membership(credentials: rec.credentials)
            case .netease, .qq:
                return
            }
        } catch {
            return
        }
        guard let currentIdx = records.firstIndex(where: { $0.id == id }) else { return }
        let badge = membership.isMember ? membership.rawValue : ""
        if records[currentIdx].vipBadge != badge {
            records[currentIdx].vipBadge = badge
            _ = Self.saveRecordsToKeychain(records)
            publishState()
            if id == activeAccountID {
                await AccountStore.shared.activateExtraPlatformProfile(syntheticProfile, refreshRemoteLibrary: false)
            }
        }
    }

    private func publishState() {
        savedAccounts = records.map {
            SavedAccountSummary(
                id: $0.id,
                platform: $0.platform,
                userID: $0.userID,
                nickname: $0.nickname,
                vipBadge: $0.vipBadge,
                avatarURL: $0.avatarURL
            )
        }
        if let active = records.first(where: { $0.id == activeAccountID }) {
            activePlatform = active.platform
            userID = active.userID
            nickname = active.nickname
            vipBadge = active.vipBadge
            avatarURL = active.avatarURL
        } else {
            activePlatform = nil
            userID = ""
            nickname = ""
            vipBadge = ""
            avatarURL = ""
        }
    }

    private static func extractUserID(platform: MusicPlatform, credentials: [String: String]) -> String {
        switch platform {
        case .kugou:
            return (credentials["userid"] ?? credentials["user_id"] ?? "").filter(\.isNumber)
        case .qishui:
            return (credentials["user_id"] ?? credentials["userid"] ?? credentials["uid"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        case .bodian:
            return (credentials["userid"] ?? credentials["uid"] ?? "").filter(\.isNumber)
        case .netease, .qq:
            return ""
        }
    }

    private static func extractVipBadge(platform: MusicPlatform, credentials: [String: String]) -> String {
        switch platform {
        case .kugou:
            let vip = Int(credentials["vipType"] ?? credentials["vip_type"] ?? "0") ?? 0
            return vip > 0 ? "VIP" : ""
        case .qishui, .bodian, .netease, .qq:
            return ""
        }
    }

    // MARK: - Keychain Persistence

    private static func keychainQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: savedAccountsAccount,
        ]
    }

    private static func loadRecordsFromKeychain() -> [SavedRecord] {
        var q = keychainQuery()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let decoded = try? JSONDecoder().decode([SavedRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveRecordsToKeychain(_ list: [SavedRecord]) -> Bool {
        guard let data = try? JSONEncoder().encode(list) else { return false }
        let q = keychainQuery()
        let attrs = [kSecValueData as String: data]
        var status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = q
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        return status == errSecSuccess
    }
}
