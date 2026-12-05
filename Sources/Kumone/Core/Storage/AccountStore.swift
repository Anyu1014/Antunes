import Combine
import Foundation
import Security

/// Login state and the user's library: profile, liked track IDs, playlists.
@MainActor
final class AccountStore: ObservableObject {
    static let shared = AccountStore()

    @Published var profile: UserProfile?
    @Published var likedTrackIDs: Set<Int> = []
    @Published var userPlaylists: [PlaylistSummary] = []
    @Published var likedAlbums: [AlbumSummary] = []
    @Published var likedArtists: [ArtistSummary] = []
    @Published var isBootstrapped = false
    @Published private(set) var savedAccounts: [SavedAccountSummary] = []

    struct SavedAccountSummary: Identifiable {
        let id: Int
        let nickname: String
        let avatarUrl: String?
    }

    var isLoggedIn: Bool { (MusicClient.shared.isLoggedIn || ExtraPlatformAuthStore.shared.isLoggedIn) && profile != nil }
    var canDownload: Bool { isLoggedIn || QQMusicAuth.shared.isLoggedIn }
    var hasAuthCookie: Bool { MusicClient.shared.isLoggedIn }
    var activePlatform: MusicPlatform {
        if hasAuthCookie { return .netease }
        if QQMusicAuth.shared.isLoggedIn { return .qq }
        if let extra = ExtraPlatformAuthStore.shared.activePlatform { return extra }
        return .netease
    }
    var authenticatedAccountID: Int? {
        if ExtraPlatformAuthStore.shared.isLoggedIn {
            return profile?.userId
        }
        guard isLoggedIn, profileBinding == MusicClient.shared.authenticationFingerprint else { return nil }
        return profile?.userId
    }
    var vipType: Int { profile?.vipType ?? 0 }
    var offlineScope: String? {
        if !hasAuthCookie {
            if QQMusicAuth.shared.isLoggedIn, !QQMusicAuth.shared.uin.isEmpty {
                return "qq:\(QQMusicAuth.shared.uin)"
            }
            if let extraScope = ExtraPlatformAuthStore.shared.activeOfflineScope {
                return extraScope
            }
            return "guest"
        }
        guard profileBinding == MusicClient.shared.authenticationFingerprint else { return nil }
        return profile.map { Upstream.accountScope(userID: $0.userId) }
    }
    private var profileBinding: String?
    private var bootstrapGeneration = 0
    private var playlistSyncTask: Task<Void, Never>?
    private var playlistSyncID = UUID()
    private var networkObserver: AnyCancellable?

    var likedSongsPlaylist: PlaylistSummary? {
        userPlaylists.first(where: \.isLikedSongsList) ?? userPlaylists.first
    }

    var createdPlaylists: [PlaylistSummary] {
        guard let uid = profile?.userId else { return [] }
        // 「我喜欢的音乐」的 creator 就是自己；默认不把它算进「创建的歌单」，
        // 设置里打开开关后才并入（与安卓端同语义）。
        let includeLiked = SettingsManager.shared.showLikedInCreated
        return userPlaylists.filter { $0.creator?.userId == uid && (includeLiked || !$0.isLikedSongsList) }
    }

    var subscribedPlaylists: [PlaylistSummary] {
        guard let uid = profile?.userId else { return [] }
        return userPlaylists.filter { $0.creator?.userId != uid }
    }

    private init() {
        #if os(iOS)
        if let records = try? SavedMusicAccounts.load() { publishSavedAccounts(records) }
        #endif
        if let snapshot = AccountSnapshotStorage.shared.load(fingerprint: MusicClient.shared.authenticationFingerprint) {
            profile = snapshot.profile
            likedTrackIDs = snapshot.likedTrackIDs
            userPlaylists = snapshot.playlists
            profileBinding = snapshot.authenticationFingerprint
        } else if ExtraPlatformAuthStore.shared.isLoggedIn {
            let activeID = ExtraPlatformAuthStore.shared.activeAccountID
            if !activeID.isEmpty,
               let snapshot = AccountSnapshotStorage.forExtraAccount(activeID).load(fingerprint: "extra:\(activeID)") {
                profile = snapshot.profile
                likedTrackIDs = snapshot.likedTrackIDs
                userPlaylists = snapshot.playlists
                profileBinding = nil
            }
        }
    }

    /// Called at launch and after login succeeds.
    func bootstrap() async {
        observeLibraryNetwork()
        bootstrapGeneration += 1
        let generation = bootstrapGeneration
        defer { if generation == bootstrapGeneration { isBootstrapped = true } }
        if (QQMusicAuth.shared.isLoggedIn || ExtraPlatformAuthStore.shared.isLoggedIn) && hasAuthCookie {
            deactivateForSwitch()
            if ExtraPlatformAuthStore.shared.isLoggedIn {
                await activateExtraPlatformProfile(ExtraPlatformAuthStore.shared.syntheticProfile)
            }
            return
        }
        if ExtraPlatformAuthStore.shared.isLoggedIn {
            await activateExtraPlatformProfile(ExtraPlatformAuthStore.shared.syntheticProfile)
            return
        }
        guard hasAuthCookie else { applyProfile(nil, binding: nil); return }
        if profileBinding != MusicClient.shared.authenticationFingerprint { applyProfile(nil, binding: nil) }
        await refreshCookieIfNeeded()
        guard generation == bootstrapGeneration, let binding = MusicClient.shared.authenticationFingerprint else { return }
        if profileBinding != binding { applyProfile(nil, binding: nil) }
        do {
            let fetched = try await MusicAPI.userAccount()
            guard generation == bootstrapGeneration, binding == MusicClient.shared.authenticationFingerprint else { return }
            applyProfile(fetched, binding: binding)
            #if os(iOS)
            if let fetched {
                try? saveActiveAccount(fetched)
            }
            #endif
            saveSnapshot()
        } catch {
            return
        }
        await refreshLibrary()
    }

    func refreshActiveNickname() async {
        switch activePlatform {
        case .qq:
            await QQMusicAuth.shared.refreshActiveNickname()
        case .kugou, .qishui, .bodian:
            await ExtraPlatformAuthStore.shared.refreshActiveProfile()
        case .netease:
            guard let old = profile, let binding = MusicClient.shared.authenticationFingerprint,
                  binding == profileBinding, let fresh = try? await MusicAPI.userAccount(),
                  fresh.userId == old.userId, !Task.isCancelled,
                  MusicClient.shared.authenticationFingerprint == binding, profileBinding == binding,
                  var current = profile, current.userId == old.userId else { return }
            let name = fresh.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != current.nickname else { return }
            current.nickname = name
            #if os(iOS)
            do { try saveActiveAccount(current) } catch { return }
            #endif
            profile = current
            saveSnapshot()
        }
    }

    func refreshLibrary() async {
        guard let uid = authenticatedAccountID else { return }
        let generation = bootstrapGeneration
        async let playlists = try? MusicAPI.userPlaylists(uid: uid)
        async let liked = try? MusicAPI.likedTrackIDs(uid: uid)
        let (fetchedPlaylists, fetchedLiked) = await (playlists, liked)
        guard generation == bootstrapGeneration, authenticatedAccountID == uid else { return }
        userPlaylists = fetchedPlaylists ?? userPlaylists
        if let ids = fetchedLiked { likedTrackIDs = Set(ids) }
        saveSnapshot()
        syncPlaylistContents()
    }

    private func observeLibraryNetwork() {
        guard networkObserver == nil else { return }
        networkObserver = DownloadManager.shared.$network.map(\.connected).removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] connected in
                guard let self else { return }
                if connected { Task { await self.refreshLibrary() } }
                else { self.cancelPlaylistSync() }
            }
    }

    private func cancelPlaylistSync() {
        playlistSyncID = UUID()
        playlistSyncTask?.cancel()
        playlistSyncTask = nil
    }

    private func syncPlaylistContents() {
        guard playlistSyncTask == nil, let scope = offlineScope, profile != nil else { return }
        let ticket = UUID()
        playlistSyncID = ticket
        let playlists = userPlaylists.sorted { $0.isLikedSongsList && !$1.isLikedSongsList }
        playlistSyncTask = Task(priority: .utility) { [weak self] in
            defer { if self?.playlistSyncID == ticket { self?.playlistSyncTask = nil } }
            for playlist in playlists {
                guard !Task.isCancelled, self?.offlineScope == scope else { return }
                let network = DownloadManager.shared.network
                guard !network.isKnown || network.connected else { return }
                let model = PlaylistContent(playlistID: playlist.id)
                await model.load(summary: playlist, background: true)
            }
        }
    }

    func refreshSublists() async {
        let scope = offlineScope
        async let albums = try? MusicAPI.likedAlbums()
        async let artists = try? MusicAPI.likedArtists()
        let (fetchedAlbums, fetchedArtists) = await (albums, artists)
        guard scope == offlineScope else { return }
        likedAlbums = fetchedAlbums ?? likedAlbums
        likedArtists = fetchedArtists ?? likedArtists
    }

    func isLiked(_ trackID: Int) -> Bool {
        if !hasAuthCookie && QQMusicAuth.shared.isLoggedIn {
            return QQMusicAuth.shared.likedTrackIDs.contains(trackID)
        }
        return likedTrackIDs.contains(trackID)
    }

    func toggleLike(trackID: Int) async {
        if !hasAuthCookie && QQMusicAuth.shared.isLoggedIn {
            do {
                try await QQMusicAuth.shared.toggleLike(trackID: trackID)
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
            return
        }
        guard isLoggedIn else {
            ToastCenter.shared.show(String(localized: "登录后即可收藏歌曲"))
            return
        }
        let like = !likedTrackIDs.contains(trackID)
        let scope = offlineScope
        // Optimistic update
        if like { likedTrackIDs.insert(trackID) } else { likedTrackIDs.remove(trackID) }
        do {
            try await MusicAPI.likeTrack(id: trackID, like: like)
        } catch {
            guard scope == offlineScope else { return }
            if like { likedTrackIDs.remove(trackID) } else { likedTrackIDs.insert(trackID) }
            ToastCenter.shared.show(error.localizedDescription)
        }
        guard scope == offlineScope else { return }
        saveSnapshot()
        NowPlayingManager.shared.refreshLikeState()
    }

    /// Revoke by default. A login another device still offers is kept alive
    /// for it; sync still withdraws this device's record after sign-out.
    func logout() async throws {
        if ExtraPlatformAuthStore.shared.isLoggedIn {
            ExtraPlatformAuthStore.shared.logout()
            return
        }
        let cookies = MusicClient.shared.authenticationCookies()
        let id = authenticatedAccountID
        let revokeSession = SyncService.shared.shouldRevokeLoginSession(accountID: id)
        #if os(iOS)
        let previous = try SavedMusicAccounts.load()
        let records = previous.filter { $0.id != id }
        if records.count != previous.count { try SavedMusicAccounts.save(records) }
        #endif
        do { try MusicClient.shared.clearAuthCookies() }
        catch {
            #if os(iOS)
            if records.count != previous.count { try? SavedMusicAccounts.save(previous) }
            #endif
            throw error
        }
        #if os(iOS)
        publishSavedAccounts(records)
        #endif
        bootstrapGeneration += 1
        AccountSnapshotStorage.shared.clear()
        applyProfile(nil, binding: nil)
        if revokeSession { try await MusicAPI.logout(detachedCookies: cookies) }
    }

    /// Verify a received session in isolation. A failed or superseded import must
    /// leave the current device's cookies, profile and library intact.
    func importLogin(accountID: Int, cookies: [String: String], authorization: () -> Bool) async throws {
        guard accountID > 0, cookies["MUSIC_U"]?.isEmpty == false else { throw SyncError.invalidRecord }
        try Task.checkCancellation()
        guard authorization() else { throw CancellationError() }
        let generation = bootstrapGeneration
        let binding = MusicClient.shared.authenticationFingerprint
        let candidate = MusicClient(configuration: .ephemeral, persistsCookies: false)
        candidate.setCookies(cookies)
        guard let verified = try await MusicAPI.userAccount(using: candidate),
              verified.userId == accountID else { throw MusicAPIError.needLogin }
        try installLogin(.init(profile: verified, cookies: candidate.authenticationCookies()),
                         generation: generation, binding: binding, authorization: authorization)
    }

    func importCookieLogin(_ header: String, authorization: () -> Bool) async throws {
        try Task.checkCancellation()
        guard authorization() else { throw CancellationError() }
        let generation = bootstrapGeneration
        let binding = MusicClient.shared.authenticationFingerprint
        let verified = try await MusicAPI.loginWithCookie(header)
        try installLogin(verified, generation: generation, binding: binding, authorization: authorization)
    }

    func signIn(using candidate: MusicClient, authorization: () -> Bool) async throws {
        guard authorization(), candidate.isLoggedIn else { throw MusicAPIError.needLogin }
        let generation = bootstrapGeneration
        let binding = MusicClient.shared.authenticationFingerprint
        guard let fetched = try await MusicAPI.userAccount(using: candidate), fetched.userId > 0 else {
            throw MusicAPIError.needLogin
        }
        try installLogin(.init(profile: fetched, cookies: candidate.authenticationCookies()),
                         generation: generation, binding: binding, authorization: authorization)
    }

    #if os(iOS)
    func switchSavedAccount(_ id: Int) async throws {
        guard !(hasAuthCookie && id == authenticatedAccountID) else { return }
        guard let record = try SavedMusicAccounts.load().first(where: { $0.id == id }) else {
            throw MusicAPIError.needLogin
        }
        try await importLogin(accountID: id, cookies: record.cookies) { true }
        await refreshLibrary()
    }

    func removeSavedAccount(_ id: Int) throws {
        guard !(hasAuthCookie && id == authenticatedAccountID) else { return }
        let records = try SavedMusicAccounts.load().filter { $0.id != id }
        try SavedMusicAccounts.save(records)
        publishSavedAccounts(records)
    }
    #endif

    private func publishSavedAccounts(_ records: [SavedMusicAccounts.Record]) {
        savedAccounts = records.map { .init(id: $0.id, nickname: $0.nickname, avatarUrl: $0.avatarUrl) }
    }

    #if os(iOS)
    func savedPlaybackAccounts() -> [SavedPlaybackAccount] {
        ((try? SavedMusicAccounts.load()) ?? []).compactMap { record in
            guard record.cookies["MUSIC_U"]?.isEmpty == false else { return nil }
            return SavedPlaybackAccount(platform: .netease, id: String(record.id),
                                        isMember: record.vipType.map { $0 > 0 }, credentials: record.cookies)
        }
    }
    #endif

    private func saveActiveAccount(_ profile: UserProfile) throws {
        let previous = try SavedMusicAccounts.load()
        let records = try SavedMusicAccounts.updating(previous, profile: profile, cookies: MusicClient.shared.authenticationCookies())
        if records != previous { try SavedMusicAccounts.save(records) }
        publishSavedAccounts(records)
    }

    /// Deactivates the active NetEase session when switching to a QQ Music account,
    /// preserving the NetEase account in SavedMusicAccounts without revoking its server session.
    func deactivateForSwitch() {
        #if os(iOS)
        if hasAuthCookie, let current = profile, authenticatedAccountID == current.userId {
            try? saveActiveAccount(current)
        }
        #endif
        guard hasAuthCookie || profile != nil else { return }
        try? MusicClient.shared.clearAuthCookies()
        bootstrapGeneration += 1
        PlayerService.shared.suspendForAccountChange()
        AccountSnapshotStorage.shared.clear()
        applyProfile(nil, binding: nil)
    }

    private func installLogin(_ verified: MusicAPI.VerifiedLogin, generation: Int, binding: String?,
                              authorization: () -> Bool) throws {
        try Task.checkCancellation()
        guard authorization(), generation == bootstrapGeneration,
              binding == MusicClient.shared.authenticationFingerprint else { throw CancellationError() }
        #if os(iOS)
        let previous = try SavedMusicAccounts.load()
        var records = previous
        if hasAuthCookie, let current = profile, authenticatedAccountID == current.userId {
            records = try SavedMusicAccounts.updating(records, profile: current,
                                                       cookies: MusicClient.shared.authenticationCookies(),
                                                       otherPlatformCount: QQMusicAuth.shared.savedAccounts.count + ExtraPlatformAuthStore.shared.savedAccounts.count)
        }
        records = try SavedMusicAccounts.updating(records, profile: verified.profile, cookies: verified.cookies,
                                                   otherPlatformCount: QQMusicAuth.shared.savedAccounts.count + ExtraPlatformAuthStore.shared.savedAccounts.count)
        try SavedMusicAccounts.save(records)
        #endif
        do { try MusicClient.shared.replaceAuthentication(with: verified.cookies) }
        catch {
            #if os(iOS)
            try? SavedMusicAccounts.save(previous)
            #endif
            throw error
        }
        #if os(iOS)
        publishSavedAccounts(records)
        #endif
        QQMusicAuth.shared.deactivateForSwitch()
        ExtraPlatformAuthStore.shared.deactivateForSwitch()
        Theme.activePlatform = .netease
        MusicProviderContext.shared.bump()
        bootstrapGeneration += 1
        PlayerService.shared.suspendForAccountChange()
        UserDefaults.standard.removeObject(forKey: "auth.lastCookieRefresh")
        applyProfile(verified.profile, binding: MusicClient.shared.authenticationFingerprint)
        saveSnapshot()
    }

    /// 酷狗 / 汽水 / 波点账号激活或退出时，同步合成 `UserProfile` 并优先还原本地缓存曲库，再后台刷新。
    func activateExtraPlatformProfile(_ value: UserProfile?, refreshRemoteLibrary: Bool = true) async {
        bootstrapGeneration += 1
        applyProfile(value, binding: nil)
        if value != nil {
            let activeID = ExtraPlatformAuthStore.shared.activeAccountID
            if !activeID.isEmpty,
               let snapshot = AccountSnapshotStorage.forExtraAccount(activeID).load(fingerprint: "extra:\(activeID)") {
                userPlaylists = snapshot.playlists
                likedTrackIDs = snapshot.likedTrackIDs
            }
            if refreshRemoteLibrary {
                await refreshLibrary()
            }
        }
    }

    private func applyProfile(_ value: UserProfile?, binding: String?) {
        let oldID = profile?.userId
        profile = value
        profileBinding = binding
        if oldID != value?.userId {
            cancelPlaylistSync()
            likedTrackIDs = []
            userPlaylists = []
            likedAlbums = []
            likedArtists = []
            PlayerService.shared.activateAccount(scope: offlineScope)
        }
        DownloadManager.shared.activate(accountScope: offlineScope)
        #if os(iOS)
        SettingsManager.shared.syncSectionSettings(forAccountKey: offlineScope)
        #endif
    }

    private func saveSnapshot() {
        guard let profile else { return }
        if ExtraPlatformAuthStore.shared.isLoggedIn {
            let activeID = ExtraPlatformAuthStore.shared.activeAccountID
            guard !activeID.isEmpty else { return }
            try? AccountSnapshotStorage.forExtraAccount(activeID).save(
                .init(authenticationFingerprint: "extra:\(activeID)", profile: profile,
                      likedTrackIDs: likedTrackIDs, playlists: userPlaylists, savedAt: Date())
            )
            return
        }
        guard let binding = profileBinding, binding == MusicClient.shared.authenticationFingerprint else { return }
        try? AccountSnapshotStorage.shared.save(.init(authenticationFingerprint: binding, profile: profile,
                                                      likedTrackIDs: likedTrackIDs, playlists: userPlaylists, savedAt: Date()))
    }

    /// Refresh the login cookie at most once per calendar day.
    private func refreshCookieIfNeeded() async {
        let key = "auth.lastCookieRefresh"
        let today = Calendar.current.startOfDay(for: .now).timeIntervalSince1970
        guard UserDefaults.standard.double(forKey: key) < today else { return }
        UserDefaults.standard.set(today, forKey: key)
        await MusicAPI.refreshLogin()
    }
}

private enum SavedMusicAccounts {
    struct Record: Codable, Equatable {
        let id: Int
        let nickname: String
        let avatarUrl: String?
        let vipType: Int?
        let cookies: [String: String]
    }

    static func updating(_ records: [Record], profile: UserProfile, cookies: [String: String], otherPlatformCount: Int = 0) throws -> [Record] {
        guard profile.userId > 0, let token = cookies["MUSIC_U"], !token.isEmpty else {
            throw MusicAPIError.needLogin
        }
        var next = records
        let existingAvatar = next.first(where: { $0.id == profile.userId })?.avatarUrl
        let resolvedAvatar = (profile.avatarUrl?.isEmpty == false) ? profile.avatarUrl : existingAvatar
        let record = Record(id: profile.userId, nickname: profile.nickname, avatarUrl: resolvedAvatar, vipType: profile.vipType, cookies: cookies)
        if let index = next.firstIndex(where: { $0.id == record.id }) {
            next[index] = record
        } else {
            guard next.count + otherPlatformCount < AccountSlotPolicy.maxAccounts else {
                throw MusicAPIError.business(code: -1, message: AccountSlotPolicy.limitReachedMessage)
            }
            next.append(record)
        }
        return next
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.antunes.app.saved-music-accounts",
            kSecAttrAccount as String: "local",
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func load() throws -> [Record] {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, new in new } as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else {
            throw MusicAPIError.business(code: -1, message: String(localized: "读取本机账号失败，请解锁设备后重试"))
        }
        return try JSONDecoder().decode([Record].self, from: data)
    }

    static func save(_ records: [Record]) throws {
        let data = try JSONEncoder().encode(records)
        let values = [kSecValueData as String: data]
        let updated = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if updated == errSecSuccess { return }
        if updated == errSecItemNotFound {
            let item = query.merging(values) { _, new in new }.merging(
                [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            ) { _, new in new }
            if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return }
        }
        throw MusicAPIError.business(code: -1, message: String(localized: "保存本机账号失败，请重试"))
    }
}

// MARK: - Toasts

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
}

@MainActor
final class ToastCenter: ObservableObject {
    static let shared = ToastCenter()

    @Published var current: Toast?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ message: String) {
        current = Toast(message: message)
        dismissTask?.cancel()
        dismissTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            current = nil
        }
    }
}
