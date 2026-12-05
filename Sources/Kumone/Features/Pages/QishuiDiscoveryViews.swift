import SwiftUI

// MARK: - Shared Helpers & Section Keys

enum ExtraHomeSectionKey {
    // Qishui
    static let qishuiListeningModes = "qishuiListeningModes"
    static let qishuiRadios = "qishuiRadios"
    // Kugou
    static let kugouTrending = "kugouTrending"
    static let kugouForYou = "kugouForYou"
    static let kugouNewSongs = "kugouNewSongs"
    static let kugouHiddenGems = "kugouHiddenGems"
    // Bodian
    static let bodianEncounterSongs = "bodianEncounterSongs"
    static let bodianSimilarSongs = "bodianSimilarSongs"
    static let bodianPersonalPlaylists = "bodianPersonalPlaylists"
    static let bodianTreasurePlaylists = "bodianTreasurePlaylists"
    static let bodianThemePlaylists = "bodianThemePlaylists"
}

private func isSectionVisible(_ key: String, hiddenRaw: String) -> Bool {
    !hiddenRaw.split(separator: ",").contains(Substring(key))
}

/// 探索页各分类货架的内存缓存（按账号 scope + 平台 + 分类隔离）。
/// 避免 `LazyVStack` 滚出视口回收子视图后，滑回来重复触发 `.task` 重新拉取导致闪烁/刷新。
@MainActor
final class ExtraExploreCache: ObservableObject {
    static let shared = ExtraExploreCache()

    struct Entry {
        var playlists: [PlaylistSummary]
        var exposureIDs: [UInt64] = []
        var hasMore: Bool = false
        var fetchedAt: Date
    }

    @Published private(set) var entries: [String: Entry] = [:]
    private var activeScope: String?
    private var inFlight: Set<String> = []

    func syncScope(_ scope: String?) {
        if scope != activeScope {
            activeScope = scope
            entries = [:]
            inFlight = []
        }
    }

    func key(platform: MusicPlatform, category: String) -> String {
        "\(platform.rawValue):\(category)"
    }

    func entry(platform: MusicPlatform, category: String) -> Entry? {
        entries[key(platform: platform, category: category)]
    }

    func isFresh(platform: MusicPlatform, category: String, ttl: TimeInterval = 900) -> Bool {
        guard let e = entry(platform: platform, category: category), !e.playlists.isEmpty else { return false }
        return Date().timeIntervalSince(e.fetchedAt) < ttl
    }

    func begin(_ key: String) -> Bool {
        inFlight.insert(key).inserted
    }

    func end(_ key: String) {
        inFlight.remove(key)
    }

    func store(platform: MusicPlatform, category: String, playlists: [PlaylistSummary],
               exposureIDs: [UInt64] = [], hasMore: Bool = false) {
        entries[key(platform: platform, category: category)] = Entry(
            playlists: playlists,
            exposureIDs: exposureIDs,
            hasMore: hasMore,
            fetchedAt: Date()
        )
    }

    func clear(platform: MusicPlatform) {
        let prefix = "\(platform.rawValue):"
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
    }
}

// MARK: - 汽水音乐（推荐页 + 探索页）

@MainActor
final class QishuiHomeViewModel: ObservableObject {
    static let shared = QishuiHomeViewModel()

    @Published var scenes: [QishuiListeningScene] = QishuiListeningScene.preferences
    @Published var scenesError: String?
    @Published var isLoadingScenes = false

    @Published var toplists: [ToplistItem] = []
    @Published var toplistsError: String?
    @Published var isLoadingToplists = false

    @Published var radios: [PlaylistSummary] = []
    @Published var radiosError: String?
    @Published var isLoadingRadios = false

    @Published var activeSceneMode: String? = QishuiListeningScene.defaultRecommendation.mode
    @Published var pendingSceneMode: String?

    private var loadedScope: String?
    private var fetchedAt: Date?

    func load(scope: String?, force: Bool = false) async {
        if scope != loadedScope {
            loadedScope = scope
            scenes = QishuiListeningScene.preferences
            toplists = []
            radios = []
            scenesError = nil
            toplistsError = nil
            radiosError = nil
            fetchedAt = nil
        }
        if !force, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 900,
           !toplists.isEmpty || !radios.isEmpty {
            return
        }
        async let s: Void = loadScenes()
        async let t: Void = loadToplists()
        async let r: Void = loadRadios()
        _ = await (s, t, r)
        fetchedAt = Date()
    }

    func loadScenes() async {
        guard ExtraPlatformAuthStore.shared.activePlatform == .qishui else { return }
        isLoadingScenes = true
        scenesError = nil
        defer { isLoadingScenes = false }
        do {
            let list = try await ExtraPlatformRouter.shared.qishuiListeningScenes()
            if !list.isEmpty { scenes = list }
        } catch {
            if !(error is CancellationError) { scenesError = error.localizedDescription }
        }
    }

    func loadToplists() async {
        guard ExtraPlatformAuthStore.shared.activePlatform == .qishui else { return }
        isLoadingToplists = true
        toplistsError = nil
        defer { isLoadingToplists = false }
        do {
            toplists = try await ExtraPlatformRouter.shared.toplists()
        } catch {
            if !(error is CancellationError) { toplistsError = error.localizedDescription }
        }
    }

    func loadRadios() async {
        guard ExtraPlatformAuthStore.shared.activePlatform == .qishui else { return }
        isLoadingRadios = true
        radiosError = nil
        defer { isLoadingRadios = false }
        do {
            radios = try await ExtraPlatformRouter.shared.qishuiDiscoveryRadios()
        } catch {
            if !(error is CancellationError) { radiosError = error.localizedDescription }
        }
    }

    func playScene(_ scene: QishuiListeningScene) {
        guard pendingSceneMode == nil else { return }
        pendingSceneMode = scene.mode
        Task {
            defer { if pendingSceneMode == scene.mode { pendingSceneMode = nil } }
            do {
                let songs = try await ExtraPlatformRouter.shared.qishuiSceneTracks(scene)
                guard !songs.isEmpty else { return }
                activeSceneMode = scene.mode
                PlayerService.shared.play(
                    tracks: songs,
                    source: .none,
                    context: PlayContext(kind: .fm, id: 0, name: scene.title)
                )
            } catch {
                if !(error is CancellationError) { scenesError = error.localizedDescription }
            }
        }
    }
}

struct QishuiHomeView: View {
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService
    @StateObject private var model = QishuiHomeViewModel.shared
    @AppStorage(HomeFeed.hiddenSectionsKey) private var hiddenHomeSections = ""

    private func shows(_ key: String) -> Bool {
        isSectionVisible(key, hiddenRaw: hiddenHomeSections)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                if shows(ExtraHomeSectionKey.qishuiListeningModes) {
                    listeningModesSection
                }
                if shows(HomeFeedSlot.charts.rawValue) {
                    toplistsSection
                }
                if shows(ExtraHomeSectionKey.qishuiRadios) {
                    radiosSection
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle("推荐")
        .task(id: account.offlineScope ?? "") {
            await model.load(scope: account.offlineScope)
        }
        .refreshable {
            await model.load(scope: account.offlineScope, force: true)
        }
    }

    private var listeningModesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "听歌模式")
                .padding(.horizontal, Theme.Layout.contentInset)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 84, maximum: 120), spacing: 10)],
                spacing: 10
            ) {
                ForEach(model.scenes) { scene in
                    QishuiListeningModeTile(
                        title: scene.title,
                        systemImage: Self.modeSymbol(for: scene.mode),
                        isSelected: model.activeSceneMode == scene.mode,
                        isPending: model.pendingSceneMode == scene.mode
                    ) {
                        model.playScene(scene)
                    }
                }
            }
            .padding(.horizontal, Theme.Layout.contentInset)

            if let error = model.scenesError, model.scenes.count <= QishuiListeningScene.preferences.count {
                HStack(spacing: 10) {
                    Text(error).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Button("重试") { Task { await model.loadScenes() } }
                        .font(.footnote.weight(.medium))
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
    }

    private var toplistsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "排行榜")
                .padding(.horizontal, Theme.Layout.contentInset)

            if model.isLoadingToplists && model.toplists.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if let error = model.toplistsError, model.toplists.isEmpty {
                ErrorStateView(message: error) { Task { await model.loadToplists() } }
                    .padding(.horizontal, Theme.Layout.contentInset)
            } else if !model.toplists.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(model.toplists) { item in
                            NavigationLink(value: Destination.chartPlaylist(item.id)) {
                                ExtraCoverCard(
                                    coverURL: item.coverImgUrl?.resizedImageURL(640),
                                    title: item.name,
                                    subtitle: item.updateFrequency
                                ) {
                                    ExtraDiscoveryPlayback.playPlaylist(item.id, player: player)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
            }
        }
    }

    private var radiosSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "精选电台")
                .padding(.horizontal, Theme.Layout.contentInset)

            if model.isLoadingRadios && model.radios.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if let error = model.radiosError, model.radios.isEmpty {
                ErrorStateView(message: error) { Task { await model.loadRadios() } }
                    .padding(.horizontal, Theme.Layout.contentInset)
            } else if model.radios.isEmpty {
                Text("暂无精选电台")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(model.radios) { radio in
                            NavigationLink(value: Destination.playlist(radio.id)) {
                                ExtraCoverCard(
                                    coverURL: radio.coverURL?.resizedImageURL(640),
                                    title: radio.name,
                                    subtitle: radio.creator?.nickname
                                ) {
                                    ExtraDiscoveryPlayback.playPlaylist(radio.id, player: player)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
            }
        }
    }

    private static func modeSymbol(for mode: String) -> String {
        switch mode {
        case "default": return "sparkles"
        case "familiar": return "heart.fill"
        case "fresh": return "leaf.fill"
        case "bedtime", "sleep": return "moon.stars.fill"
        case "focus", "library": return "book.fill"
        case "sport": return "figure.run"
        case "car_mode", "commute": return "car.fill"
        case "emo", "breakup": return "cloud.rain.fill"
        case "dj", "electronic": return "waveform.path.ecg"
        case "rock": return "guitars.fill"
        case "rap": return "mic.fill"
        case "folk", "chinese_style", "cantonese": return "music.quarternote.3"
        case "chill", "calm", "heal", "lying_flat": return "wind"
        case "happy", "lucky", "ktv": return "sun.max.fill"
        case "night_time": return "moon.fill"
        case "rain": return "cloud.drizzle.fill"
        case "travel", "beach": return "airplane"
        case "game": return "gamecontroller.fill"
        case "non_vocal": return "pianokeys"
        case "douyin_roam": return "flame.fill"
        default: return "music.note"
        }
    }
}

// MARK: - 酷狗音乐（推荐页 + 探索页，对齐 Coda）

@MainActor
final class KugouHomeViewModel: ObservableObject {
    static let shared = KugouHomeViewModel()

    @Published var data = ExtraPlatformRouter.KugouHomeData()
    @Published var dailyFirstCover: String?
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var loadedScope: String?
    private var fetchedAt: Date?

    func load(scope: String?, force: Bool = false) async {
        if scope != loadedScope {
            loadedScope = scope
            data = .init()
            dailyFirstCover = nil
            errorMessage = nil
            fetchedAt = nil
        }
        if !force, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 900,
           !data.playlists.isEmpty || !data.toplists.isEmpty {
            return
        }
        guard ExtraPlatformAuthStore.shared.activePlatform == .kugou else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let discoveryTask = ExtraPlatformRouter.shared.kugouHomeDiscovery()
            async let dailyTask: String? = (try? await MusicAPI.dailyRecommendSongs())?.first?.album.picUrl
            let (fresh, cover) = try await (discoveryTask, dailyTask)
            data = fresh
            dailyFirstCover = cover
            fetchedAt = Date()
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }
}

struct KugouHomeView: View {
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService
    @StateObject private var model = KugouHomeViewModel.shared
    @AppStorage(HomeFeed.hiddenSectionsKey) private var hiddenHomeSections = ""

    private func shows(_ key: String) -> Bool {
        isSectionVisible(key, hiddenRaw: hiddenHomeSections)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                if shows(HomeSupplement.daily.rawValue) || shows(HomeSupplement.privateFM.rawValue) {
                    ExtraFeatureShortcutsRow(
                        showsDaily: shows(HomeSupplement.daily.rawValue),
                        showsFM: shows(HomeSupplement.privateFM.rawValue),
                        dailyCoverURL: model.dailyFirstCover
                    )
                }

                if model.isLoading && model.data.playlists.isEmpty && model.data.toplists.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else if let error = model.errorMessage, model.data.playlists.isEmpty && model.data.toplists.isEmpty {
                    ErrorStateView(message: error) {
                        Task { await model.load(scope: account.offlineScope, force: true) }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                } else {
                    if shows(ExtraHomeSectionKey.kugouTrending), !model.data.trending.isEmpty {
                        ExtraSongShelf(title: "近期热播", tracks: model.data.trending)
                    }
                    if shows(ExtraHomeSectionKey.kugouForYou), !model.data.forYou.isEmpty {
                        ExtraSongShelf(title: "专属好歌", tracks: model.data.forYou)
                    }
                    if shows(ExtraHomeSectionKey.kugouNewSongs), !model.data.newSongs.isEmpty {
                        ExtraSongShelf(title: "新歌速递", tracks: model.data.newSongs)
                    }
                    if shows(ExtraHomeSectionKey.kugouHiddenGems), !model.data.hiddenGems.isEmpty {
                        ExtraSongShelf(title: "小众宝藏", tracks: model.data.hiddenGems)
                    }
                    if shows(HomeFeedSlot.charts.rawValue), !model.data.toplists.isEmpty {
                        ExtraToplistShelf(title: "排行榜", toplists: model.data.toplists)
                    }
                    if shows(HomeFeedSlot.recommendedPlaylists.rawValue), !model.data.playlists.isEmpty {
                        ExtraPlaylistShelf(title: "推荐歌单", playlists: model.data.playlists)
                    }
                    if shows(HomeSupplement.newAlbums.rawValue), !model.data.newAlbums.isEmpty {
                        ExtraAlbumShelf(title: "新碟上架", albums: model.data.newAlbums)
                    }
                    if shows(HomeSupplement.topArtists.rawValue), !model.data.topArtists.isEmpty {
                        ExtraArtistShelf(title: "推荐歌手", artists: model.data.topArtists)
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle("推荐")
        .task(id: account.offlineScope ?? "") {
            await model.load(scope: account.offlineScope)
        }
        .refreshable {
            await model.load(scope: account.offlineScope, force: true)
        }
    }
}

struct KugouExploreView: View {
    @State private var selectedSort: KugouMusicAPI.PlaylistSort?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                ForEach(KugouMusicAPI.PlaylistSort.allCases, id: \.rawValue) { sort in
                    KugouExploreShelf(sort: sort) {
                        selectedSort = sort
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle("探索")
        .navigationDestination(isPresented: Binding(
            get: { selectedSort != nil },
            set: { if !$0 { selectedSort = nil } }
        )) {
            if let sort = selectedSort {
                KugouExploreCategoryView(sort: sort)
            }
        }
    }
}

private struct KugouExploreShelf: View {
    let sort: KugouMusicAPI.PlaylistSort
    let onOpenAll: () -> Void
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var cache = ExtraExploreCache.shared
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var playlists: [PlaylistSummary] {
        cache.entry(platform: .kugou, category: sort.title)?.playlists ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: LocalizedStringKey(sort.title), action: onOpenAll)
                .padding(.horizontal, Theme.Layout.contentInset)

            if playlists.isEmpty, let error = errorMessage {
                ErrorStateView(message: error) { Task { await load(force: true) } }
                    .padding(.horizontal, Theme.Layout.contentInset)
            } else if playlists.isEmpty && isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if !playlists.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(playlists) { playlist in
                            NavigationLink(value: Destination.playlist(playlist.id)) {
                                ExtraCoverCard(
                                    coverURL: playlist.coverURL?.resizedImageURL(640),
                                    title: playlist.name
                                ) {
                                    ExtraDiscoveryPlayback.playPlaylist(playlist.id, player: player)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
            }
        }
        .task(id: account.offlineScope ?? "") {
            cache.syncScope(account.offlineScope)
            await load(force: false)
        }
    }

    private func load(force: Bool) async {
        if !force, cache.isFresh(platform: .kugou, category: sort.title) { return }
        let k = cache.key(platform: .kugou, category: sort.title)
        guard cache.begin(k) else { return }
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            cache.end(k)
        }
        do {
            let fresh = try await ExtraPlatformRouter.shared.kugouExplorePlaylists(sort: sort)
            cache.store(platform: .kugou, category: sort.title, playlists: fresh)
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }
}

private struct KugouExploreCategoryView: View {
    let sort: KugouMusicAPI.PlaylistSort
    @EnvironmentObject private var player: PlayerService
    @State private var playlists: [PlaylistSummary] = []
    @State private var isLoading = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                CardGrid {
                    ForEach(playlists) { playlist in
                        NavigationLink(value: Destination.playlist(playlist.id)) {
                            ExtraCoverCard(
                                coverURL: playlist.coverURL?.resizedImageURL(640),
                                title: playlist.name
                            ) {
                                ExtraDiscoveryPlayback.playPlaylist(playlist.id, player: player)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle(sort.title)
        .task {
            if playlists.isEmpty {
                isLoading = true
                playlists = (try? await ExtraPlatformRouter.shared.kugouExplorePlaylists(sort: sort)) ?? []
                isLoading = false
            }
        }
    }
}

// MARK: - 波点音乐（推荐页 + 探索页，对齐 Coda）

@MainActor
final class BodianHomeViewModel: ObservableObject {
    static let shared = BodianHomeViewModel()

    @Published var data = ExtraPlatformRouter.BodianHomeData()
    @Published var dailyFirstCover: String?
    @Published var isLoading = false
    @Published var errorMessage: String?

    private var loadedScope: String?
    private var fetchedAt: Date?

    func load(scope: String?, force: Bool = false) async {
        if scope != loadedScope {
            loadedScope = scope
            data = .init()
            dailyFirstCover = nil
            errorMessage = nil
            fetchedAt = nil
        }
        if !force, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 900,
           !data.toplists.isEmpty || !data.personalPlaylists.isEmpty || !data.encounterSongs.isEmpty {
            return
        }
        guard ExtraPlatformAuthStore.shared.activePlatform == .bodian else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let discoveryTask = ExtraPlatformRouter.shared.bodianHomeDiscovery()
            async let dailyTask: String? = (try? await MusicAPI.dailyRecommendSongs())?.first?.album.picUrl
            let (fresh, cover) = try await (discoveryTask, dailyTask)
            data = fresh
            dailyFirstCover = cover
            fetchedAt = Date()
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }
}

struct BodianHomeView: View {
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService
    @StateObject private var model = BodianHomeViewModel.shared
    @AppStorage(HomeFeed.hiddenSectionsKey) private var hiddenHomeSections = ""

    private func shows(_ key: String) -> Bool {
        isSectionVisible(key, hiddenRaw: hiddenHomeSections)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                if shows(HomeSupplement.daily.rawValue) || shows(HomeSupplement.privateFM.rawValue) {
                    ExtraFeatureShortcutsRow(
                        showsDaily: shows(HomeSupplement.daily.rawValue),
                        showsFM: shows(HomeSupplement.privateFM.rawValue),
                        dailyCoverURL: model.dailyFirstCover
                    )
                }

                if model.isLoading && model.data.toplists.isEmpty && model.data.encounterSongs.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else if let error = model.errorMessage, model.data.toplists.isEmpty && model.data.encounterSongs.isEmpty {
                    ErrorStateView(message: error) {
                        Task { await model.load(scope: account.offlineScope, force: true) }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                } else {
                    if shows(ExtraHomeSectionKey.bodianEncounterSongs), !model.data.encounterSongs.isEmpty {
                        ExtraSongShelf(title: "偶遇心动单曲", tracks: model.data.encounterSongs)
                    }
                    if shows(ExtraHomeSectionKey.bodianSimilarSongs), !model.data.similarSongs.isEmpty {
                        ExtraSongShelf(title: "心动收藏相似推荐", tracks: model.data.similarSongs)
                    }
                    if shows(HomeFeedSlot.charts.rawValue), !model.data.toplists.isEmpty {
                        ExtraToplistShelf(title: "排行榜", toplists: model.data.toplists)
                    }
                    if shows(ExtraHomeSectionKey.bodianPersonalPlaylists), !model.data.personalPlaylists.isEmpty {
                        ExtraPlaylistShelf(title: "个性化歌单", playlists: model.data.personalPlaylists)
                    }
                    if shows(ExtraHomeSectionKey.bodianTreasurePlaylists), !model.data.treasurePlaylists.isEmpty {
                        ExtraPlaylistShelf(title: "宝藏歌单库", playlists: model.data.treasurePlaylists)
                    }
                    if shows(ExtraHomeSectionKey.bodianThemePlaylists), !model.data.themePlaylists.isEmpty {
                        ExtraPlaylistShelf(title: "你的主题歌单", playlists: model.data.themePlaylists)
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle("推荐")
        .task(id: account.offlineScope ?? "") {
            await model.load(scope: account.offlineScope)
        }
        .refreshable {
            await model.load(scope: account.offlineScope, force: true)
        }
    }
}

struct BodianExploreView: View {
    @State private var selectedCategory: String?

    private var categories: [String] {
        ["全部", "推荐歌单"] + BodianMusicAPI.playlistCategories.map(\.name)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                ForEach(categories, id: \.self) { category in
                    BodianExploreShelf(category: category) {
                        selectedCategory = category
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle("探索")
        .navigationDestination(isPresented: Binding(
            get: { selectedCategory != nil },
            set: { if !$0 { selectedCategory = nil } }
        )) {
            if let category = selectedCategory {
                BodianExploreCategoryView(category: category)
            }
        }
    }
}

private struct BodianExploreShelf: View {
    let category: String
    let onOpenAll: () -> Void
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var cache = ExtraExploreCache.shared
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var playlists: [PlaylistSummary] {
        cache.entry(platform: .bodian, category: category)?.playlists ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: LocalizedStringKey(category), action: onOpenAll)
                .padding(.horizontal, Theme.Layout.contentInset)

            if playlists.isEmpty, let error = errorMessage {
                ErrorStateView(message: error) { Task { await load(force: true) } }
                    .padding(.horizontal, Theme.Layout.contentInset)
            } else if playlists.isEmpty && isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if !playlists.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(playlists) { playlist in
                            NavigationLink(value: Destination.playlist(playlist.id)) {
                                ExtraCoverCard(
                                    coverURL: playlist.coverURL?.resizedImageURL(640),
                                    title: playlist.name
                                ) {
                                    ExtraDiscoveryPlayback.playPlaylist(playlist.id, player: player)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
            }
        }
        .task(id: account.offlineScope ?? "") {
            cache.syncScope(account.offlineScope)
            await load(force: false)
        }
    }

    private func load(force: Bool) async {
        if !force, cache.isFresh(platform: .bodian, category: category) { return }
        let k = cache.key(platform: .bodian, category: category)
        guard cache.begin(k) else { return }
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            cache.end(k)
        }
        do {
            let page = try await ExtraPlatformRouter.shared.bodianExplorePlaylists(category: category, limit: 30, offset: 0)
            cache.store(platform: .bodian, category: category, playlists: page.playlists, hasMore: page.hasMore)
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }
}

private struct BodianExploreCategoryView: View {
    let category: String
    @EnvironmentObject private var player: PlayerService
    @State private var playlists: [PlaylistSummary] = []
    @State private var isLoading = false
    @State private var hasMore = true
    @State private var offset = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                CardGrid {
                    ForEach(playlists) { playlist in
                        NavigationLink(value: Destination.playlist(playlist.id)) {
                            ExtraCoverCard(
                                coverURL: playlist.coverURL?.resizedImageURL(640),
                                title: playlist.name
                            ) {
                                ExtraDiscoveryPlayback.playPlaylist(playlist.id, player: player)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)

                if isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                } else if hasMore {
                    Color.clear.frame(height: 1)
                        .onAppear { Task { await loadMore() } }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle(LocalizedStringKey(category))
        .task {
            if playlists.isEmpty { await loadMore() }
        }
    }

    private func loadMore() async {
        guard !isLoading, hasMore else { return }
        isLoading = true
        defer { isLoading = false }
        if let page = try? await ExtraPlatformRouter.shared.bodianExplorePlaylists(category: category, limit: 30, offset: offset) {
            let existing = Set(playlists.map(\.id))
            let additions = page.playlists.filter { !existing.contains($0.id) }
            playlists += additions
            offset += 30
            hasMore = page.hasMore && !additions.isEmpty
        } else {
            hasMore = false
        }
    }
}

// MARK: - 汽水音乐「探索」页

@MainActor
final class QishuiExploreShelfModel: ObservableObject {
    @Published var playlists: [PlaylistSummary] = []
    @Published var isLoading = false
    @Published var hasMore = true
    @Published var errorMessage: String?

    private var exposureIDs: [UInt64] = []
    private var fetchedAt: Date?

    func refresh(force: Bool = false) async {
        if !force, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 900, !playlists.isEmpty { return }
        exposureIDs = []
        hasMore = true
        await loadMore(reset: true)
    }

    func loadMore(reset: Bool = false) async {
        guard reset || (!isLoading && hasMore) else { return }
        guard ExtraPlatformAuthStore.shared.activePlatform == .qishui else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let requestedExposure = reset ? [] : exposureIDs
        do {
            let page = try await ExtraPlatformRouter.shared.qishuiDiscoveryPlaylists(excluding: requestedExposure)
            let existing = reset ? Set<Int>() : Set(playlists.map(\.id))
            let additions = page.playlists.filter { !existing.contains($0.id) }
            playlists = (reset ? [] : playlists) + additions
            var seen = Set(requestedExposure)
            exposureIDs = requestedExposure + page.exposureIDs.filter { seen.insert($0).inserted }
            hasMore = page.hasMore && exposureIDs.count > requestedExposure.count && !additions.isEmpty
            fetchedAt = Date()
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }
}

struct QishuiExploreView: View {
    @State private var selectedFullCategory: String?
    private let categories = ["全部", "推荐歌单"]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                ForEach(categories, id: \.self) { category in
                    QishuiExploreShelf(category: category) {
                        selectedFullCategory = category
                    }
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle("探索")
        .navigationDestination(isPresented: Binding(
            get: { selectedFullCategory != nil },
            set: { if !$0 { selectedFullCategory = nil } }
        )) {
            if let category = selectedFullCategory {
                QishuiExploreCategoryView(category: category)
            }
        }
    }
}

private struct QishuiExploreShelf: View {
    let category: String
    let onOpenAll: () -> Void
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var player: PlayerService
    @ObservedObject private var cache = ExtraExploreCache.shared
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var entry: ExtraExploreCache.Entry? {
        cache.entry(platform: .qishui, category: category)
    }

    private var playlists: [PlaylistSummary] { entry?.playlists ?? [] }
    private var hasMore: Bool { entry?.hasMore ?? true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: LocalizedStringKey(category), action: onOpenAll)
                .padding(.horizontal, Theme.Layout.contentInset)

            if playlists.isEmpty, let error = errorMessage {
                ErrorStateView(message: error) { Task { await load(reset: true) } }
                    .padding(.horizontal, Theme.Layout.contentInset)
            } else if playlists.isEmpty && isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if playlists.isEmpty {
                Text("暂无歌单")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(playlists) { playlist in
                            NavigationLink(value: Destination.playlist(playlist.id)) {
                                ExtraCoverCard(
                                    coverURL: playlist.coverURL?.resizedImageURL(640),
                                    title: playlist.name
                                ) {
                                    ExtraDiscoveryPlayback.playPlaylist(playlist.id, player: player)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        if hasMore {
                            Button {
                                Task { await load(reset: false) }
                            } label: {
                                VStack(spacing: 8) {
                                    if isLoading { ProgressView() }
                                    else {
                                        Image(systemName: "arrow.right.circle").font(.title2)
                                        Text("加载更多").font(.caption)
                                    }
                                }
                                .foregroundStyle(.secondary)
                                .frame(width: 96, height: Theme.Layout.cardSize)
                                .background(.primary.opacity(0.05),
                                            in: RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                }
            }
        }
        .task(id: account.offlineScope ?? "") {
            cache.syncScope(account.offlineScope)
            if !cache.isFresh(platform: .qishui, category: category) {
                await load(reset: true)
            }
        }
    }

    private func load(reset: Bool) async {
        guard reset || (!isLoading && hasMore) else { return }
        let k = cache.key(platform: .qishui, category: category)
        guard cache.begin(k) else { return }
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            cache.end(k)
        }
        let requestedExposure = reset ? [] : (entry?.exposureIDs ?? [])
        do {
            let page = try await ExtraPlatformRouter.shared.qishuiDiscoveryPlaylists(excluding: requestedExposure)
            let prev = reset ? [] : playlists
            let existing = Set(prev.map(\.id))
            let additions = page.playlists.filter { !existing.contains($0.id) }
            var seen = Set(requestedExposure)
            let nextExposure = requestedExposure + page.exposureIDs.filter { seen.insert($0).inserted }
            let nextMore = page.hasMore && nextExposure.count > requestedExposure.count && !additions.isEmpty
            cache.store(platform: .qishui, category: category, playlists: prev + additions,
                        exposureIDs: nextExposure, hasMore: nextMore)
        } catch {
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
        }
    }
}

private struct QishuiExploreCategoryView: View {
    let category: String
    @EnvironmentObject private var player: PlayerService
    @StateObject private var model = QishuiExploreShelfModel()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if let error = model.errorMessage, model.playlists.isEmpty {
                    ErrorStateView(message: error) { Task { await model.refresh(force: true) } }
                }
                CardGrid {
                    ForEach(model.playlists) { playlist in
                        NavigationLink(value: Destination.playlist(playlist.id)) {
                            ExtraCoverCard(
                                coverURL: playlist.coverURL?.resizedImageURL(640),
                                title: playlist.name
                            ) {
                                ExtraDiscoveryPlayback.playPlaylist(playlist.id, player: player)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)

                if model.isLoading {
                    ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
                } else if model.hasMore && model.errorMessage == nil {
                    Color.clear.frame(height: 1)
                        .onAppear { Task { await model.loadMore() } }
                } else if model.playlists.isEmpty && model.errorMessage == nil {
                    EmptyStateView(icon: "music.note.list", title: "暂无歌单").padding(.vertical, 40)
                }
                PlayerClearanceSpacer()
            }
            .padding(.top, 12)
        }
        .navigationTitle(LocalizedStringKey(category))
        .task { await model.refresh() }
    }
}

// MARK: - Shared Shelf & Card Components

private enum ExtraDiscoveryPlayback {
    @MainActor
    static func playPlaylist(_ id: Int, player: PlayerService) {
        Task {
            guard let detail = try? await MusicAPI.playlistDetail(id: id) else { return }
            let tracks = detail.playlist.tracks
            guard !tracks.isEmpty else { return }
            player.play(tracks: tracks, source: .playlist(id),
                        context: .playlist(id: id, name: detail.playlist.name))
        }
    }
}

private struct ExtraFeatureShortcutsRow: View {
    let showsDaily: Bool
    let showsFM: Bool
    let dailyCoverURL: String?
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                if showsDaily {
                    NavigationLink(value: Destination.daily) {
                        FeatureCard(
                            title: "每日推荐",
                            subtitle: "符合你口味的新鲜好歌",
                            icon: "calendar.circle.fill",
                            coverURL: dailyCoverURL.flatMap(URL.init(string:)),
                            gradient: [Theme.accent, Theme.accentDeep]
                        )
                    }
                    .buttonStyle(.interactiveCard)
                }
                if showsFM {
                    Button {
                        Task {
                            if let tracks = try? await MusicAPI.personalFM(), !tracks.isEmpty {
                                player.play(tracks: tracks, source: .none,
                                            context: PlayContext(kind: .fm, id: 0, name: "私人漫游"))
                            }
                        }
                    } label: {
                        FeatureCard(
                            title: "私人漫游",
                            subtitle: "根据你的口味漫游好音乐",
                            icon: "wave.3.right.circle.fill",
                            gradient: [Color(red: 0.16, green: 0.20, blue: 0.42),
                                       Color(red: 0.36, green: 0.24, blue: 0.62)]
                        )
                    }
                    .buttonStyle(.interactiveCard)
                }
            }
            .padding(.horizontal, Theme.Layout.contentInset)
            .padding(.vertical, 4)
        }
    }
}

private struct ExtraSongShelf: View {
    let title: LocalizedStringKey
    let tracks: [Track]
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        let columns = stride(from: 0, to: min(tracks.count, 18), by: 3).map {
            Array(tracks[$0..<min($0 + 3, min(tracks.count, 18))])
        }
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title)
                .padding(.horizontal, Theme.Layout.contentInset)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(group) { track in
                                Button {
                                    player.play(tracks: tracks, source: .none, startAt: track)
                                } label: {
                                    HStack(spacing: 12) {
                                        CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(240))
                                            .frame(width: 52, height: 52)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(track.name)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(track.artistNames)
                                                .font(.system(size: 12))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .frame(width: 268, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
    }
}

private struct ExtraToplistShelf: View {
    let title: LocalizedStringKey
    let toplists: [ToplistItem]
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title)
                .padding(.horizontal, Theme.Layout.contentInset)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(toplists) { item in
                        NavigationLink(value: Destination.chartPlaylist(item.id)) {
                            ExtraCoverCard(
                                coverURL: item.coverImgUrl?.resizedImageURL(640),
                                title: item.name
                            ) {
                                ExtraDiscoveryPlayback.playPlaylist(item.id, player: player)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
    }
}

private struct ExtraPlaylistShelf: View {
    let title: LocalizedStringKey
    let playlists: [PlaylistSummary]
    @EnvironmentObject private var player: PlayerService

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title)
                .padding(.horizontal, Theme.Layout.contentInset)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(playlists) { item in
                        NavigationLink(value: Destination.playlist(item.id)) {
                            ExtraCoverCard(
                                coverURL: item.coverURL?.resizedImageURL(640),
                                title: item.name
                            ) {
                                ExtraDiscoveryPlayback.playPlaylist(item.id, player: player)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
    }
}

private struct ExtraAlbumShelf: View {
    let title: LocalizedStringKey
    let albums: [AlbumSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title)
                .padding(.horizontal, Theme.Layout.contentInset)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(albums) { album in
                        NavigationLink(value: Destination.album(album.id)) {
                            ExtraCoverCard(
                                coverURL: album.picUrl?.resizedImageURL(640),
                                title: album.name,
                                subtitle: album.artistName
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
    }
}

private struct ExtraArtistShelf: View {
    let title: LocalizedStringKey
    let artists: [ArtistSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title)
                .padding(.horizontal, Theme.Layout.contentInset)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(artists) { artist in
                        NavigationLink(value: Destination.artist(artist.id)) {
                            VStack(spacing: 8) {
                                CachedAsyncImage(url: artist.picUrl?.resizedImageURL(384))
                                    .frame(width: 108, height: 108)
                                    .clipShape(Circle())
                                Text(artist.name)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .frame(width: 108)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
    }
}

private struct QishuiListeningModeTile: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let isPending: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
        let iconTint: Color = isSelected ? .white : Theme.accent

        Button(action: action) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    VStack(spacing: 8) {
                        Group {
                            if isPending {
                                ProgressView().controlSize(.small).tint(iconTint)
                            } else {
                                Image(systemName: systemImage)
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundStyle(iconTint)
                            }
                        }
                        .frame(width: 28, height: 28)

                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.white : .primary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                    .padding(8)
                }
                .background {
                    #if os(iOS)
                    shape.fill(isSelected ? Theme.accent : Color(uiColor: .secondarySystemBackground))
                    #else
                    shape.fill(isSelected ? Theme.accent : Color.primary.opacity(0.06))
                    #endif
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
    }
}

private struct ExtraCoverCard: View {
    let coverURL: URL?
    let title: String
    var subtitle: String?
    var size: CGFloat = Theme.Layout.cardSize
    var onPlay: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                CachedAsyncImage(url: coverURL)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                            .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                    )
                if let onPlay {
                    Button(action: onPlay) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                }
            }
            .frame(width: size, height: size)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
    }
}
