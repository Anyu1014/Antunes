#if os(iOS)
import SwiftUI

/// Coda 音乐库风格的 Antunes「我的」页插件兼容视图。
/// 完整复刻 Coda LibraryView + LibraryAccountHeader + AggregateLibrarySections 的布局与交互逻辑，
/// 并直接桥接到 Antunes 原生账号体系、多平台歌单、本地歌单、下载/云盘/收藏路由与插件扩展点。
struct PluginCodaLibraryView: View {
    let style: AntunesPluginLibraryStyle
    @Binding var showLogin: Bool
    let isLandscape: Bool
    let containerWidth: CGFloat
    let otherAccountPlaylists: [OtherAccountPlaylist]
    let otherQQRows: [OtherAccountPlaylistsModel.QqRow]
    let onRefreshOtherAccounts: () -> Void

    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.openDestination) private var openDestination
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @ObservedObject private var extraAuth = ExtraPlatformAuthStore.shared
    @ObservedObject private var localPlaylists = LocalPlaylistStore.shared
    @ObservedObject private var pluginManager = AntunesPluginManager.shared

    @AppStorage("codaPluginPlaylistLayout") private var storedLayout = ""
    @AppStorage("codaPluginPlaylistOrder") private var storedOrder = ""
    @AppStorage("libraryGlass") private var libraryGlassOn = false

    @State private var showReorderSheet = false
    @State private var renamingEntry: CodaLibraryEntry?
    @State private var renameText = ""
    @State private var removingEntry: CodaLibraryEntry?
    @State private var creatingTarget: CodaCreateTarget?
    @State private var newPlaylistName = ""

    private var accentColor: Color {
        Color.antunesHex(style.accent) ?? Theme.accent
    }

    private var activeLayoutMode: String {
        if storedLayout == "merged" || storedLayout == "byPlatform" { return storedLayout }
        return style.defaultLayout == "byPlatform" ? "byPlatform" : "merged"
    }

    private var effectiveWidth: CGFloat {
        containerWidth > 0 ? containerWidth : UIScreen.main.bounds.width
    }

    private var isLoggedInAny: Bool {
        account.hasAuthCookie || qqAuth.isLoggedIn || extraAuth.isLoggedIn
    }

    private var hasCloud: Bool {
        account.hasAuthCookie && (account.activePlatform == .netease || account.activePlatform == .kugou)
    }

    // MARK: - Accounts

    private var accountEntries: [CodaAccountEntry] {
        var list: [CodaAccountEntry] = []
        var seen = Set<String>()

        func appendIfNew(platform: MusicPlatform, nickname: String, avatarURL: String?, accountID: String? = nil) {
            let key = "\(platform.rawValue):\(accountID ?? nickname)"
            guard !seen.contains(key) else { return }
            seen.insert(key)
            list.append(CodaAccountEntry(id: key, platform: platform, nickname: nickname, avatarURL: avatarURL))
        }

        if let profile = extraAuth.syntheticProfile ?? account.profile {
            appendIfNew(platform: account.activePlatform, nickname: profile.nickname, avatarURL: profile.avatarUrl)
        } else if qqAuth.isLoggedIn {
            appendIfNew(platform: .qq, nickname: qqAuth.nickname.isEmpty ? "QQ音乐用户" : qqAuth.nickname,
                        avatarURL: qqAuth.avatarURL.isEmpty ? nil : qqAuth.avatarURL)
        }

        if style.showAllPlatforms ?? true {
            for saved in PlaybackSources.shared.savedAccounts() {
                let platform = saved.platform.platform
                appendIfNew(platform: platform,
                            nickname: savedAccountName(platform: platform, accountID: saved.id),
                            avatarURL: nil, accountID: saved.id)
            }
        }
        return list
    }

    private func savedAccountName(platform: MusicPlatform, accountID: String) -> String {
        let name: String
        switch platform {
        case .netease:
            name = account.savedAccounts.first { String($0.id) == accountID }?.nickname ?? ""
        case .qq:
            name = QQMusicAuth.shared.savedAccounts.first { $0.id == accountID }?.nickname ?? ""
        case .kugou, .qishui, .bodian, .spotify, .appleMusic:
            name = extraAuth.savedAccounts.first {
                $0.platform == platform && $0.userID == accountID
            }?.nickname ?? ""
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? platform.displayName : trimmed
    }

    // MARK: - Shortcuts

    private var extraShortcuts: [CodaShortcutItem] {
        var items: [CodaShortcutItem] = []
        items.append(CodaShortcutItem(id: "local", title: "本地聚合", icon: "square.stack.3d.up") {
            openDestination(.localPlaylists)
        })
        if isLoggedInAny {
            items.append(CodaShortcutItem(id: "collections", title: "我的收藏", icon: "star") {
                openDestination(.collections)
            })
            items.append(CodaShortcutItem(id: "rank", title: "播放排行", icon: "chart.bar") {
                openDestination(.listeningRank)
            })
            if account.activePlatform != .qishui {
                items.append(CodaShortcutItem(id: "daily", title: "每日推荐", icon: "calendar") {
                    openDestination(.daily)
                })
            }
        }
        return items
    }

    // MARK: - Entries Aggregation

    private var allEntries: [CodaLibraryEntry] {
        var raw: [CodaLibraryEntry] = []
        var seen = Set<String>()

        func push(_ entry: CodaLibraryEntry) {
            guard !seen.contains(entry.id) else { return }
            seen.insert(entry.id)
            raw.append(entry)
        }

        // 1. 当前激活平台
        if account.hasAuthCookie || extraAuth.isLoggedIn {
            let platform = account.activePlatform
            if let liked = account.likedSongsPlaylist {
                push(CodaLibraryEntry(
                    id: "\(platform.rawValue):\(liked.id)",
                    title: liked.name,
                    trackCount: liked.trackCount,
                    coverURL: liked.coverURL?.resizedImageURL(360),
                    platform: platform,
                    platformName: platform.displayName,
                    isLiked: true,
                    isOwn: true,
                    isLocal: false,
                    numericPlaylistID: liked.id,
                    localPlaylistID: nil,
                    qqDirID: nil,
                    destination: .playlist(liked.id)
                ))
            }
            for pl in account.createdPlaylists {
                push(CodaLibraryEntry(
                    id: "\(platform.rawValue):\(pl.id)",
                    title: pl.name,
                    trackCount: pl.trackCount,
                    coverURL: pl.coverURL?.resizedImageURL(360),
                    platform: platform,
                    platformName: platform.displayName,
                    isLiked: false,
                    isOwn: true,
                    isLocal: false,
                    numericPlaylistID: pl.id,
                    localPlaylistID: nil,
                    qqDirID: nil,
                    destination: .createdPlaylist(pl.id)
                ))
            }
            for pl in account.subscribedPlaylists {
                push(CodaLibraryEntry(
                    id: "\(platform.rawValue):\(pl.id)",
                    title: pl.name,
                    trackCount: pl.trackCount,
                    coverURL: pl.coverURL?.resizedImageURL(360),
                    platform: platform,
                    platformName: platform.displayName,
                    isLiked: false,
                    isOwn: false,
                    isLocal: false,
                    numericPlaylistID: pl.id,
                    localPlaylistID: nil,
                    qqDirID: nil,
                    destination: .playlist(pl.id)
                ))
            }
        } else if qqAuth.isLoggedIn {
            if let liked = qqAuth.likedPlaylist {
                push(CodaLibraryEntry(
                    id: "qq:\(liked.id)",
                    title: liked.name,
                    trackCount: liked.trackCount,
                    coverURL: URL(string: liked.coverURL),
                    platform: .qq,
                    platformName: MusicPlatform.qq.displayName,
                    isLiked: true,
                    isOwn: true,
                    isLocal: false,
                    numericPlaylistID: nil,
                    localPlaylistID: nil,
                    qqDirID: liked.dirid,
                    destination: .createdQQPlaylist(liked)
                ))
            }
            for pl in qqAuth.createdPlaylists {
                push(CodaLibraryEntry(
                    id: "qq:\(pl.id)",
                    title: pl.name,
                    trackCount: pl.trackCount,
                    coverURL: URL(string: pl.coverURL),
                    platform: .qq,
                    platformName: MusicPlatform.qq.displayName,
                    isLiked: false,
                    isOwn: true,
                    isLocal: false,
                    numericPlaylistID: nil,
                    localPlaylistID: nil,
                    qqDirID: pl.dirid,
                    destination: .createdQQPlaylist(pl)
                ))
            }
            for pl in qqAuth.collectedPlaylists {
                push(CodaLibraryEntry(
                    id: "qq:\(pl.id)",
                    title: pl.name,
                    trackCount: pl.trackCount,
                    coverURL: URL(string: pl.coverURL),
                    platform: .qq,
                    platformName: MusicPlatform.qq.displayName,
                    isLiked: false,
                    isOwn: false,
                    isLocal: false,
                    numericPlaylistID: nil,
                    localPlaylistID: nil,
                    qqDirID: nil,
                    destination: .createdQQPlaylist(pl)
                ))
            }
        }

        // 2. 其他已保存账号歌单
        for other in otherAccountPlaylists {
            push(CodaLibraryEntry(
                id: other.playlistKey,
                title: other.playlist.name,
                trackCount: other.playlist.trackCount,
                coverURL: other.playlist.coverURL?.resizedImageURL(360),
                platform: other.platform,
                platformName: other.platform.displayName,
                isLiked: false,
                isOwn: true,
                isLocal: false,
                numericPlaylistID: nil,
                localPlaylistID: nil,
                qqDirID: nil,
                destination: .otherCreatedPlaylist(other)
            ))
        }
        for qrow in otherQQRows {
            push(CodaLibraryEntry(
                id: "qq:\(qrow.playlist.id)",
                title: qrow.playlist.name,
                trackCount: qrow.playlist.trackCount,
                coverURL: URL(string: qrow.playlist.coverURL),
                platform: .qq,
                platformName: MusicPlatform.qq.displayName,
                isLiked: false,
                isOwn: true,
                isLocal: false,
                numericPlaylistID: nil,
                localPlaylistID: nil,
                qqDirID: nil,
                destination: .createdQQSavedPlaylist(qrow)
            ))
        }

        // 3. 本地聚合歌单
        for local in localPlaylists.playlists {
            push(CodaLibraryEntry(
                id: "local:\(local.id)",
                title: local.name,
                trackCount: local.activeTracks.count,
                coverURL: local.coverURL,
                platform: nil,
                platformName: "本地",
                isLiked: false,
                isOwn: true,
                isLocal: true,
                numericPlaylistID: nil,
                localPlaylistID: local.id,
                qqDirID: nil,
                destination: .localPlaylist(local.id)
            ))
        }

        // 默认排序：我喜欢 → 自建 → 本地 → 收藏，再叠加用户拖拽顺序
        let defaultSorted = raw.sorted { a, b in
            let ra = a.defaultRank
            let rb = b.defaultRank
            return ra < rb
        }
        return Self.applyStoredOrder(storedOrder, to: defaultSorted)
    }

    private var groupedPlatformKeys: [(key: String, title: String, entries: [CodaLibraryEntry])] {
        var order: [String] = []
        var map: [String: (title: String, entries: [CodaLibraryEntry])] = [:]
        for entry in allEntries {
            let key = entry.platform?.rawValue ?? "local"
            if map[key] == nil {
                order.append(key)
                map[key] = (entry.platformName, [])
            }
            map[key]?.entries.append(entry)
        }
        return order.compactMap { k in
            guard let v = map[k] else { return nil }
            return (k, v.title, v.entries)
        }
    }

    private var creatableTargets: [CodaCreateTarget] {
        var targets: [CodaCreateTarget] = []
        if account.hasAuthCookie || extraAuth.isLoggedIn {
            targets.append(.activePlatform(account.activePlatform.displayName))
        } else if qqAuth.isLoggedIn {
            targets.append(.qq)
        }
        targets.append(.local)
        return targets
    }

    // MARK: - Body

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                // 1. Coda 多平台账号头与自适应快捷按钮行
                CodaAccountHeaderView(
                    entries: accountEntries,
                    hasCloud: hasCloud,
                    accentColor: accentColor,
                    onLogin: { showLogin = true },
                    onCloud: { openDestination(.cloud) },
                    onRecents: { openDestination(.recents) },
                    onDownloads: { openDestination(.downloaded) },
                    extras: extraShortcuts
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // 2. 兼容 library.top 插件插槽卡片
                let topCards = pluginManager.cards(for: .libraryTop)
                if !topCards.isEmpty {
                    VStack(spacing: 12) {
                        ForEach(topCards) { card in
                            codaPluginSlotCard(card)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // 3. 歌单控制栏（排序与显示方式 / 数量 / 新建）
                controlsBar(count: allEntries.count)
                    .padding(.horizontal, 16)

                // 4. 歌单内容（合并网格 / 按平台分组横滑书架）
                if allEntries.isEmpty {
                    emptyStateView
                        .padding(.horizontal, 16)
                } else if activeLayoutMode == "byPlatform" {
                    platformShelvesView
                } else {
                    mergedGridView
                        .padding(.horizontal, 16)
                }

                // 5. 兼容其他插件注册的「我的音乐」自定义入口行
                if !pluginManager.libraryRows.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("插件扩展")
                            .font(.system(size: 17, weight: .bold))
                            .padding(.horizontal, 16)
                        VStack(spacing: 8) {
                            ForEach(pluginManager.libraryRows) { row in
                                Button {
                                    Task { await pluginManager.triggerAction(pluginId: row.pluginId, actionId: row.actionId) }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: row.icon)
                                            .foregroundStyle(accentColor)
                                            .frame(width: 24)
                                        Text(row.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        if let badge = row.badge, !badge.isEmpty {
                                            Text(badge)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }

                PlayerClearanceSpacer()
            }
        }
        .refreshable {
            await refreshAll()
        }
        .alert("重命名歌单", isPresented: Binding(get: { renamingEntry != nil }, set: { if !$0 { renamingEntry = nil } })) {
            TextField("歌单名称", text: $renameText)
            Button("保存") {
                if let entry = renamingEntry { performRename(entry) }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog(
            removingEntry.map { $0.isOwn ? "删除歌单？" : "取消收藏歌单？" } ?? "",
            isPresented: Binding(get: { removingEntry != nil }, set: { if !$0 { removingEntry = nil } }),
            titleVisibility: .visible,
            presenting: removingEntry
        ) { entry in
            Button(entry.isOwn ? "删除歌单" : "取消收藏", role: .destructive) {
                performRemove(entry)
            }
            Button("取消", role: .cancel) {}
        } message: { entry in
            Text(entry.isOwn ? "「\(entry.title)」将被永久删除。" : "「\(entry.title)」将从收藏中移除。")
        }
        .alert("新建歌单", isPresented: Binding(get: { creatingTarget != nil }, set: { if !$0 { creatingTarget = nil } })) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") {
                if let target = creatingTarget { performCreate(target: target) }
            }
            Button("取消", role: .cancel) { newPlaylistName = "" }
        } message: {
            Text(creatingTarget?.label ?? "")
        }
        .sheet(isPresented: $showReorderSheet) {
            CodaPlaylistOrderSheet(entries: allEntries) { reordered in
                storedOrder = reordered.map(\.id).joined(separator: "\n")
            } onReset: {
                storedOrder = ""
            }
        }
    }

    // MARK: - Subviews

    private func controlsBar(count: Int) -> some View {
        HStack(spacing: 10) {
            Menu {
                Picker("显示方式", selection: Binding(
                    get: { activeLayoutMode },
                    set: { storedLayout = $0 }
                )) {
                    Label("合并显示", systemImage: "square.grid.2x2").tag("merged")
                    Label("按平台分组", systemImage: "rectangle.grid.1x2").tag("byPlatform")
                }
                .pickerStyle(.inline)
                Divider()
                Button { showReorderSheet = true } label: {
                    Label("调整歌单顺序…", systemImage: "arrow.up.arrow.down")
                }
                .disabled(count < 2)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 13, weight: .semibold))
                    Text("排序")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            }

            Text("\(count) 个歌单")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer(minLength: 0)

            Menu {
                Section("新建歌单") {
                    ForEach(creatableTargets) { target in
                        Button(target.label) {
                            newPlaylistName = ""
                            creatingTarget = target
                        }
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            }
            .accessibilityLabel("新建歌单")
        }
    }

    private var mergedGridView: some View {
        let columnCount = isLandscape ? max(4, Int(effectiveWidth / 170)) : max(2, Int(effectiveWidth / 170))
        let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
        return LazyVGrid(columns: columns, spacing: 18) {
            ForEach(allEntries) { entry in
                codaPlaylistCard(entry, fixedWidth: nil)
            }
        }
    }

    private var platformShelvesView: some View {
        let shelfCardWidth: CGFloat = isLandscape ? 158 : max(132, floor((effectiveWidth - 32 - 24) / 2.4))
        return VStack(alignment: .leading, spacing: 24) {
            ForEach(groupedPlatformKeys, id: \.key) { group in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(group.title)
                            .font(.system(size: 19, weight: .bold))
                        Text("\(group.entries.count)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(group.entries) { entry in
                                codaPlaylistCard(entry, fixedWidth: shelfCardWidth)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
    }

    private func codaPlaylistCard(_ entry: CodaLibraryEntry, fixedWidth: CGFloat?) -> some View {
        Button {
            openDestination(entry.destination)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                ZStack(alignment: .bottomLeading) {
                    Group {
                        if let url = entry.coverURL {
                            CachedAsyncImage(url: url)
                        } else if entry.isLiked {
                            LinearGradient(
                                colors: [Color.pink.opacity(0.82), Color.red.opacity(0.62)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            .overlay {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 38))
                                    .foregroundStyle(.white.opacity(0.92))
                            }
                        } else {
                            Color.secondary.opacity(0.16)
                                .overlay {
                                    Image(systemName: "music.note.list")
                                        .font(.system(size: 30))
                                        .foregroundStyle(.secondary)
                                }
                        }
                    }
                    .aspectRatio(1, contentMode: .fill)
                    .frame(maxWidth: .infinity)
                    .clipped()

                    // Coda 风格封面左下角平台+曲目角标
                    HStack(spacing: 4) {
                        Circle()
                            .fill(entry.badgeColor)
                            .frame(width: 7, height: 7)
                        Text("\(entry.platformName) · \(entry.trackCount) 首")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )

                Text(entry.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(width: fixedWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            playlistContextMenu(entry)
        }
    }

    @ViewBuilder
    private func playlistContextMenu(_ entry: CodaLibraryEntry) -> some View {
        Button {
            openDestination(entry.destination)
        } label: {
            Label("打开歌单", systemImage: "music.note.list")
        }

        if entry.canRename {
            Button {
                renameText = entry.title
                renamingEntry = entry
            } label: {
                Label("重命名", systemImage: "pencil")
            }
        }

        if entry.canDelete {
            Button(role: .destructive) {
                removingEntry = entry
            } label: {
                Label("删除歌单", systemImage: "trash")
            }
        } else if entry.canUnsubscribe {
            Button(role: .destructive) {
                removingEntry = entry
            } label: {
                Label("取消收藏", systemImage: "star.slash")
            }
        }

        let menuActs = pluginManager.menuActions.filter { $0.scope == "playlist" }
        if !menuActs.isEmpty {
            Divider()
            ForEach(menuActs) { act in
                Button {
                    Task { await pluginManager.triggerAction(pluginId: act.pluginId, actionId: act.actionId) }
                } label: {
                    Label(act.title, systemImage: act.icon)
                }
            }
        }
    }

    private func codaPluginSlotCard(_ card: AntunesPluginSlotCard) -> some View {
        let tint = Color.antunesHex(card.accentHex) ?? accentColor
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(card.title).font(.headline)
                Spacer()
                if let badge = card.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(tint.opacity(0.16), in: Capsule())
                        .foregroundStyle(tint)
                }
            }
            if let subtitle = card.subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            if let body = card.body, !body.isEmpty {
                Text(body).font(.footnote).foregroundStyle(.secondary)
            }
            if !card.buttons.isEmpty {
                HStack(spacing: 10) {
                    ForEach(card.buttons) { btn in
                        Button(btn.title) {
                            Task { await pluginManager.triggerAction(pluginId: card.pluginId, actionId: btn.actionId) }
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(btn.style == "primary" ? tint : Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(btn.style == "primary" ? .white : .primary)
                    }
                }
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(isLoggedInAny ? "暂无歌单" : "登录后同步多平台音乐库")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !isLoggedInAny {
                Button("登录账号") { showLogin = true }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    // MARK: - Actions

    private func refreshAll() async {
        if account.hasAuthCookie || extraAuth.isLoggedIn {
            await account.refreshLibrary()
        } else if qqAuth.isLoggedIn {
            await qqAuth.refreshLibrary()
        }
        onRefreshOtherAccounts()
    }

    private func performRename(_ entry: CodaLibraryEntry) {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != entry.title else { return }
        if entry.isLocal, let localID = entry.localPlaylistID {
            localPlaylists.renamePlaylist(id: localID, name: name)
            ToastCenter.shared.show("歌单已重命名")
            return
        }
        guard let pid = entry.numericPlaylistID else { return }
        Task {
            do {
                if account.activePlatform.isExtraPlatform {
                    _ = try await ExtraPlatformRouter.shared.renamePlaylist(id: pid, name: name)
                } else {
                    _ = try await MusicAPI.renamePlaylist(id: pid, name: name)
                }
                ToastCenter.shared.show("歌单已重命名")
                await account.refreshLibrary()
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func performRemove(_ entry: CodaLibraryEntry) {
        if entry.isLocal, let localID = entry.localPlaylistID {
            _ = localPlaylists.deletePlaylist(id: localID)
            ToastCenter.shared.show("歌单已删除")
            return
        }
        if let dirid = entry.qqDirID {
            Task {
                do {
                    try await qqAuth.deletePlaylist(dirid: dirid)
                    ToastCenter.shared.show("歌单已删除")
                    await qqAuth.refreshLibrary()
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
            return
        }
        guard let pid = entry.numericPlaylistID else { return }
        Task {
            do {
                if entry.isOwn {
                    if account.activePlatform.isExtraPlatform {
                        try await ExtraPlatformRouter.shared.deletePlaylist(id: pid)
                    } else {
                        try await MusicAPI.deletePlaylist(id: pid)
                    }
                    ToastCenter.shared.show("歌单已删除")
                } else {
                    try await MusicAPI.subscribePlaylist(id: pid, subscribe: false)
                    ToastCenter.shared.show("已取消收藏")
                }
                await account.refreshLibrary()
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func performCreate(target: CodaCreateTarget) {
        let name = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        newPlaylistName = ""
        guard !name.isEmpty else { return }
        switch target {
        case .local:
            _ = localPlaylists.createPlaylist(name: name)
            ToastCenter.shared.show("已创建本地歌单「\(name)」")
        case .qq:
            Task {
                let created = try? await qqAuth.createPlaylist(name: name)
                ToastCenter.shared.show(created != nil ? "已创建歌单「\(name)」" : "创建歌单失败")
            }
        case .activePlatform:
            Task {
                do {
                    if account.activePlatform.isExtraPlatform {
                        _ = try await ExtraPlatformRouter.shared.createPlaylist(name: name, isPrivate: false)
                    } else {
                        _ = try await MusicAPI.createPlaylist(name: name, isPrivate: false)
                    }
                    ToastCenter.shared.show("已创建歌单「\(name)」")
                    await account.refreshLibrary()
                } catch {
                    ToastCenter.shared.show(error.localizedDescription)
                }
            }
        }
    }

    private static func applyStoredOrder(_ stored: String, to entries: [CodaLibraryEntry]) -> [CodaLibraryEntry] {
        let ids = stored.split(separator: "\n").map(String.init)
        guard !ids.isEmpty else { return entries }
        let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let unplaced = entries.filter { rank[$0.id] == nil }
        let placed = entries.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
        return unplaced + placed
    }
}

// MARK: - Supporting Models

private struct CodaAccountEntry: Identifiable, Equatable {
    let id: String
    let platform: MusicPlatform
    let nickname: String
    let avatarURL: String?
}

private struct CodaShortcutItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    let action: () -> Void
}

private enum CodaCreateTarget: Identifiable {
    case activePlatform(String)
    case qq
    case local

    var id: String {
        switch self {
        case .activePlatform(let n): return "active:\(n)"
        case .qq: return "qq"
        case .local: return "local"
        }
    }

    var label: String {
        switch self {
        case .activePlatform(let n): return n
        case .qq: return "QQ 音乐"
        case .local: return "本地聚合歌单"
        }
    }
}

private struct CodaLibraryEntry: Identifiable {
    let id: String
    let title: String
    let trackCount: Int
    let coverURL: URL?
    let platform: MusicPlatform?
    let platformName: String
    let isLiked: Bool
    let isOwn: Bool
    let isLocal: Bool
    let numericPlaylistID: Int?
    let localPlaylistID: String?
    let qqDirID: Int?
    let destination: Destination

    var defaultRank: Int {
        if isLiked { return 0 }
        if isOwn && !isLocal { return 1 }
        if isLocal { return 2 }
        return 3
    }

    var canRename: Bool {
        if isLocal { return true }
        return isOwn && !isLiked && numericPlaylistID != nil
    }

    var canDelete: Bool {
        if isLocal { return true }
        return isOwn && !isLiked && (numericPlaylistID != nil || qqDirID != nil)
    }

    var canUnsubscribe: Bool {
        !isOwn && !isLocal && numericPlaylistID != nil && platform == .netease
    }

    var badgeColor: Color {
        switch platform {
        case .netease: return Color(red: 0.90, green: 0.22, blue: 0.27)
        case .qq: return Color(red: 0.16, green: 0.78, blue: 0.45)
        case .qishui: return Color(red: 0.14, green: 0.76, blue: 0.78)
        case .kugou: return Color(red: 0.18, green: 0.56, blue: 0.96)
        case .bodian: return Color(red: 0.96, green: 0.62, blue: 0.14)
        case .spotify: return Color(red: 0.11, green: 0.73, blue: 0.33)
        case .appleMusic: return Color(red: 0.98, green: 0.24, blue: 0.38)
        case nil: return Color.purple
        }
    }
}

// MARK: - Coda Account Header (with 3-tier responsive shortcuts)

private struct CodaAccountHeaderView: View {
    let entries: [CodaAccountEntry]
    let hasCloud: Bool
    let accentColor: Color
    let onLogin: () -> Void
    let onCloud: () -> Void
    let onRecents: () -> Void
    let onDownloads: () -> Void
    let extras: [CodaShortcutItem]

    @State private var width: CGFloat = 0
    @State private var shortcutsWidth: CGFloat = 0
    @State private var fullRowWidth: CGFloat = .infinity
    @State private var mainRowWidth: CGFloat = .infinity

    private static let avatarHeight: CGFloat = 96
    private var isWide: Bool { width >= 600 }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            avatarStack
            VStack(alignment: .leading, spacing: 0) {
                platformLine
                Spacer(minLength: 2)
                nameLine
                Spacer(minLength: 2)
                shortcutsRow
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .frame(height: Self.avatarHeight)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { width = geo.size.width }
                    .onChange(of: geo.size.width) { width = $0 }
            }
        )
    }

    private var avatarStack: some View {
        let behind = min(max(entries.count - 1, 0), isWide ? entries.count : 2)
        let step: CGFloat = isWide ? Self.avatarHeight * 0.42 : 14
        return ZStack(alignment: .leading) {
            if entries.isEmpty {
                avatarPlaceholder
                    .frame(width: Self.avatarHeight, height: Self.avatarHeight)
                    .clipShape(Circle())
            }
            ForEach(Array(entries.prefix(behind + 1).enumerated()), id: \.element.id) { depth, entry in
                Group {
                    if let raw = entry.avatarURL, let url = URL(string: raw) {
                        CachedAsyncImage(url: url)
                    } else {
                        avatarPlaceholder
                    }
                }
                .frame(width: Self.avatarHeight, height: Self.avatarHeight)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: depth == 0 ? 0 : 2))
                .scaleEffect(isWide ? 1 : 1 - CGFloat(depth) * 0.12, anchor: .trailing)
                .offset(x: CGFloat(depth) * step)
                .opacity(isWide || depth == 0 ? 1 : 0.75 - Double(depth) * 0.15)
                .zIndex(Double(entries.count - depth))
            }
        }
        .frame(width: Self.avatarHeight + CGFloat(behind) * step, height: Self.avatarHeight, alignment: .leading)
        .animation(.spring(response: 0.36, dampingFraction: 0.82), value: isWide)
    }

    private var avatarPlaceholder: some View {
        ZStack {
            Color.secondary.opacity(0.18)
            Image(systemName: "person.fill")
                .font(.system(size: Self.avatarHeight * 0.38))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var platformLine: some View {
        if entries.count > 1 {
            HStack(spacing: 6) {
                ForEach(entries.prefix(4)) { item in
                    Text(item.platform.displayName)
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
        } else if let first = entries.first {
            Text(first.platform.displayName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text("Antunes · Coda 音乐库")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var nameLine: some View {
        if let first = entries.first {
            Text(first.nickname)
                .font(.system(size: 22, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        } else {
            Button(action: onLogin) {
                Text("登录账号")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        }
    }

    private var shortcutsRow: some View {
        Group {
            if fullRowWidth <= shortcutsWidth {
                labeledRow(includeExtras: true)
            } else if mainRowWidth <= shortcutsWidth {
                labeledRow(includeExtras: false)
            } else {
                circleRow
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { shortcutsWidth = geo.size.width }
                    .onChange(of: geo.size.width) { shortcutsWidth = $0 }
            }
        )
        .background {
            ZStack {
                rulerRow(includeExtras: true)
                    .background(GeometryReader { g in
                        Color.clear.onAppear { fullRowWidth = g.size.width }.onChange(of: g.size.width) { fullRowWidth = $0 }
                    })
                rulerRow(includeExtras: false)
                    .background(GeometryReader { g in
                        Color.clear.onAppear { mainRowWidth = g.size.width }.onChange(of: g.size.width) { mainRowWidth = $0 }
                    })
            }
            .hidden()
            .allowsHitTesting(false)
        }
    }

    private func rulerRow(includeExtras: Bool) -> some View {
        HStack(spacing: 8) {
            capsuleLabel("云盘", icon: "icloud")
            capsuleLabel("最近", icon: "clock")
            capsuleLabel("下载", icon: "arrow.down")
            if includeExtras {
                ForEach(extras) { capsuleLabel($0.title, icon: $0.icon) }
            } else if !extras.isEmpty {
                Color.clear.frame(width: 40, height: 40)
            }
        }
        .fixedSize()
    }

    private func labeledRow(includeExtras: Bool) -> some View {
        HStack(spacing: 8) {
            Button(action: onCloud) { capsuleButton("云盘", icon: "icloud") }
                .disabled(!hasCloud)
                .opacity(hasCloud ? 1 : 0.4)
            Button(action: onRecents) { capsuleButton("最近", icon: "clock") }
            Button(action: onDownloads) { capsuleButton("下载", icon: "arrow.down") }
            if includeExtras {
                ForEach(extras) { extra in
                    Button(action: extra.action) { capsuleButton(extra.title, icon: extra.icon) }
                }
            } else if !extras.isEmpty {
                moreMenu(side: 40)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var circleRow: some View {
        HStack(spacing: 0) {
            Button(action: onCloud) { circleButton(icon: "icloud", side: 44) }
                .disabled(!hasCloud)
                .opacity(hasCloud ? 1 : 0.4)
            Spacer(minLength: 8)
            Button(action: onRecents) { circleButton(icon: "clock", side: 44) }
            Spacer(minLength: 8)
            Button(action: onDownloads) { circleButton(icon: "arrow.down", side: 44) }
            if !extras.isEmpty {
                Spacer(minLength: 8)
                moreMenu(side: 44)
            }
        }
        .buttonStyle(.plain)
    }

    private func moreMenu(side: CGFloat) -> some View {
        Menu {
            ForEach(extras) { extra in
                Button(action: extra.action) {
                    Label(extra.title, systemImage: extra.icon)
                }
            }
        } label: {
            circleButton(icon: "ellipsis", side: side)
        }
    }

    private func capsuleLabel(_ title: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
            Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
    }

    private func capsuleButton(_ title: String, icon: String) -> some View {
        capsuleLabel(title, icon: icon)
            .foregroundStyle(.primary)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }

    private func circleButton(icon: String, side: CGFloat) -> some View {
        Image(systemName: icon)
            .font(.system(size: side * 0.42, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: side, height: side)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

// MARK: - Reorder Sheet

private struct CodaPlaylistOrderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var items: [CodaLibraryEntry]
    let onSave: ([CodaLibraryEntry]) -> Void
    let onReset: () -> Void

    init(entries: [CodaLibraryEntry], onSave: @escaping ([CodaLibraryEntry]) -> Void, onReset: @escaping () -> Void) {
        _items = State(initialValue: entries)
        self.onSave = onSave
        self.onReset = onReset
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        Group {
                            if let url = item.coverURL {
                                CachedAsyncImage(url: url)
                            } else {
                                Color.secondary.opacity(0.16)
                                    .overlay(Image(systemName: "music.note.list").foregroundStyle(.secondary))
                            }
                        }
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text("\(item.platformName) · \(item.trackCount) 首")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onMove { from, to in
                    items.move(fromOffsets: from, toOffset: to)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("调整歌单顺序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("恢复默认") {
                        onReset()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onSave(items)
                        dismiss()
                    }
                }
            }
        }
    }
}
#endif
