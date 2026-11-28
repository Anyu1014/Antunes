import SwiftUI

struct QQHomeView: View {
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @AppStorage(HomeFeed.hiddenSectionsKey) private var hiddenHomeSections = ""
    private let player = PlayerService.shared

    @State private var playlists: [QQMusicAuth.PlaylistSummary]
    @State private var charts: [QQMusicAuth.PlaylistSummary]
    @State private var newSongs: [Track]
    @State private var newAlbums: [QQMusicAuth.AlbumSummary]
    @State private var topArtists: [QQMusicAuth.ArtistSummary]
    @State private var isLoading: Bool

    @MainActor
    init() {
        let cached = QQMusicAuth.shared.cachedHomeData()
        _playlists = State(initialValue: cached?.playlists ?? [])
        _charts = State(initialValue: cached?.charts ?? [])
        _newSongs = State(initialValue: cached?.newSongs ?? [])
        _newAlbums = State(initialValue: cached?.newAlbums ?? [])
        _topArtists = State(initialValue: cached?.topArtists ?? [])
        _isLoading = State(initialValue: cached == nil)
    }

    private func showsHomeSection(_ key: String) -> Bool {
        !hiddenHomeSections.split(separator: ",").contains(Substring(key))
    }

    private enum QQHomeColumn { case all, left, right }

    var body: some View {
        GeometryReader { geometry in
            #if os(iOS)
            if HomeView.splitsLandscape(geometry.size) {
                let half = geometry.size.width / 2
                let inset = max(8, Theme.Layout.contentInset * 0.5)
                let gap: CGFloat = 10
                let featureWidth = max(96, (half - 2 * inset - 2 * gap) / 3)
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        homeBody(featureCardWidth: featureWidth, featureGap: gap, columns: .left)
                    }
                    .frame(width: half)
                    .compatSymmetricTopEdgeEffect()

                    ScrollView {
                        homeBody(featureCardWidth: featureWidth, featureGap: gap, columns: .right)
                    }
                    .frame(width: half)
                    .compatSymmetricTopEdgeEffect()
                }
            } else {
                ScrollView {
                    homeBody(featureCardWidth: FeatureCard.designWidth, featureGap: 16, columns: .all)
                }
            }
            #else
            ScrollView {
                homeBody(featureCardWidth: FeatureCard.designWidth, featureGap: 16, columns: .all)
            }
            #endif
        }
        .navigationTitle("推荐")
        .task(id: qqAuth.uin) {
            if let cached = qqAuth.cachedHomeData(), playlists.isEmpty && charts.isEmpty {
                playlists = cached.playlists
                charts = cached.charts
                newSongs = cached.newSongs
                newAlbums = cached.newAlbums
                topArtists = cached.topArtists
                isLoading = false
            } else if playlists.isEmpty && charts.isEmpty {
                isLoading = true
            }
            let data = await qqAuth.fetchHomeData()
            if !data.playlists.isEmpty || !data.charts.isEmpty || !data.newSongs.isEmpty {
                playlists = data.playlists
                charts = data.charts
                newSongs = data.newSongs
                newAlbums = data.newAlbums
                topArtists = data.topArtists
            }
            isLoading = false
        }
    }

    private func homeBody(featureCardWidth: CGFloat, featureGap: CGFloat, columns: QQHomeColumn) -> some View {
        LazyVStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
            if columns != .right, HomeSupplement.shortcuts.contains(where: { showsHomeSection($0.rawValue) }) {
                featureCards(width: featureCardWidth, gap: featureGap)
                    .padding(.top, 8)
            }

            if isLoading && playlists.isEmpty {
                VStack(alignment: .leading, spacing: Theme.Layout.sectionSpacing) {
                    SkeletonShelf()
                    SkeletonShelf()
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            } else {
                if columns != .right, showsHomeSection(HomeFeedSlot.recommendedPlaylists.rawValue), !playlists.isEmpty {
                    Shelf(title: "推荐歌单", rowHeight: Theme.Layout.coverShelfHeight) {
                        ForEach(playlists) { item in
                            NavigationLink {
                                QQPlaylistDetailView(playlist: item)
                            } label: {
                                CoverCardBody(
                                    coverURL: URL(string: item.coverURL),
                                    title: item.name,
                                    titleLineLimit: Theme.Layout.shelfTitleLineLimit
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if columns != .right, showsHomeSection(HomeFeedSlot.regionalHits.rawValue), !newSongs.isEmpty {
                    Shelf(title: "新歌首发", rowHeight: Theme.Layout.coverShelfHeight) {
                        ForEach(newSongs.prefix(16)) { track in
                            Button {
                                player.play(tracks: newSongs, source: .none, startAt: track)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CachedAsyncImage(url: URL(string: track.album.picUrl ?? ""), animated: false)
                                        .frame(width: Theme.Layout.cardSize, height: Theme.Layout.cardSize)
                                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                                    Text(track.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(track.artistNames)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(width: Theme.Layout.cardSize, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if columns != .left, showsHomeSection(HomeFeedSlot.charts.rawValue), !charts.isEmpty {
                    Shelf(title: "排行榜", rowHeight: Theme.Layout.coverShelfHeight) {
                        ForEach(charts) { item in
                            NavigationLink {
                                QQPlaylistDetailView(playlist: item)
                            } label: {
                                CoverCardBody(
                                    coverURL: URL(string: item.coverURL),
                                    title: item.name,
                                    titleLineLimit: Theme.Layout.shelfTitleLineLimit
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if columns != .left, showsHomeSection(HomeSupplement.newAlbums.rawValue), !newAlbums.isEmpty {
                    Shelf(title: "新碟上架", rowHeight: Theme.Layout.coverShelfHeight) {
                        ForEach(newAlbums) { album in
                            NavigationLink {
                                QQAlbumDetailView(album: album)
                            } label: {
                                CoverCardBody(
                                    coverURL: URL(string: album.coverURL),
                                    title: album.name,
                                    subtitle: album.artistName,
                                    titleLineLimit: Theme.Layout.shelfTitleLineLimit
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if columns != .left, showsHomeSection(HomeSupplement.topArtists.rawValue), !topArtists.isEmpty {
                    Shelf(title: "推荐歌手", rowHeight: Theme.Layout.artistShelfHeight) {
                        ForEach(topArtists) { artist in
                            NavigationLink {
                                QQArtistDetailView(artist: artist)
                            } label: {
                                VStack(spacing: 8) {
                                    CachedAsyncImage(url: URL(string: artist.coverURL), animated: false)
                                        .frame(width: 112, height: 112)
                                        .clipShape(Circle())
                                    Text(artist.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                }
                                .frame(width: 116)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            PlayerClearanceSpacer()
        }
        .padding(.bottom, 12)
    }

    private func featureCards(width: CGFloat, gap: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: gap) {
                Color.clear.frame(width: max(0, Theme.Layout.contentInset - 16), height: 1)
                if showsHomeSection(HomeSupplement.daily.rawValue) {
                    NavigationLink(value: Destination.daily) {
                        FeatureCard(
                            title: "每日推荐",
                            subtitle: "每天 30 首，发现好音乐",
                            icon: "calendar",
                            coverURL: URL(string: newSongs.first?.album.picUrl ?? ""),
                            showsDate: true,
                            width: width
                        )
                    }
                    .buttonStyle(.plain)
                }

                if showsHomeSection(HomeSupplement.privateFM.rawValue) {
                    Button {
                        Task {
                            let tracks = await qqAuth.fetchFMTracks()
                            if !tracks.isEmpty {
                                player.play(tracks: tracks, source: .none)
                            }
                        }
                    } label: {
                        FeatureCard(
                            title: "私人漫游",
                            subtitle: "根据你的口味漫游好音乐",
                            icon: "wave.3.right.circle.fill",
                            gradient: [Color(red: 0.16, green: 0.20, blue: 0.42),
                                       Color(red: 0.36, green: 0.24, blue: 0.62)],
                            width: width
                        )
                    }
                    .buttonStyle(.interactiveCard)
                }

                if showsHomeSection(HomeSupplement.heartbeat.rawValue) {
                    Button {
                        Task {
                            let tracks = await qqAuth.fetchFMTracks()
                            if !tracks.isEmpty {
                                player.play(tracks: tracks, source: .none)
                            } else {
                                ToastCenter.shared.show("暂无心动推荐歌曲")
                            }
                        }
                    } label: {
                        FeatureCard(
                            title: "心动模式",
                            subtitle: "从喜欢的歌开始",
                            icon: "heart.circle.fill",
                            gradient: [Color(red: 0.85, green: 0.19, blue: 0.41),
                                       Color(red: 0.98, green: 0.42, blue: 0.34)],
                            width: width
                        )
                    }
                    .buttonStyle(.interactiveCard)
                }
                Color.clear.frame(width: max(0, Theme.Layout.contentInset - 16), height: 1)
            }
            .padding(.vertical, 6)
        }
        .compatScrollClipDisabled()
        .shelfEdgeClip()
    }
}

struct QQExploreView: View {
    private static let categories = ["推荐歌单", "精品歌单", "排行榜", "华语", "流行", "摇滚", "民谣", "电子", "轻音乐", "影视原声", "ACG", "欧美", "日语", "韩语", "说唱", "古风", "爵士", "古典"]

    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @State private var selected = "推荐歌单"
    @State private var playlists: [QQMusicAuth.PlaylistSummary]
    @State private var hasMore: Bool
    @State private var isLoading = false

    @MainActor
    init() {
        let cached = QQMusicAuth.shared.cachedExplore(category: "推荐歌单") ?? []
        _playlists = State(initialValue: cached)
        _hasMore = State(initialValue: cached.count >= 30)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Spacer().frame(width: Theme.Layout.contentInset - 8)
                        ForEach(Self.categories, id: \.self) { cat in
                            Button {
                                selected = cat
                            } label: {
                                Text(cat)
                            }
                            .buttonStyle(.chip(isSelected: selected == cat))
                        }
                        Spacer().frame(width: Theme.Layout.contentInset - 8)
                    }
                    .padding(.vertical, 2)
                }
                .shelfEdgeClip()
                .padding(.top, 8)

                if isLoading && playlists.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    CardGrid {
                        ForEach(playlists) { item in
                            NavigationLink {
                                QQPlaylistDetailView(playlist: item)
                            } label: {
                                CoverCardBody(
                                    coverURL: URL(string: item.coverURL),
                                    title: item.name
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)

                    if hasMore {
                        HStack {
                            Spacer()
                            Button(isLoading ? "加载中…" : "加载更多") {
                                Task { await load(append: true) }
                            }
                            .buttonStyle(.bordered)
                            .disabled(isLoading)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                }
                PlayerClearanceSpacer()
            }
        }
        .navigationTitle("精选")
        .task(id: selected) {
            if let cached = qqAuth.cachedExplore(category: selected), !cached.isEmpty {
                playlists = cached
                hasMore = selected != "排行榜" && cached.count >= 30
            }
            await load(append: false)
        }
    }

    private func load(append: Bool) async {
        guard !isLoading else { return }
        isLoading = true
        let offset = append ? playlists.count : 0
        let res = await qqAuth.fetchExplore(category: selected, offset: offset)
        if append {
            let existing = Set(playlists.map(\.id))
            playlists += res.playlists.filter { !existing.contains($0.id) }
        } else {
            playlists = res.playlists
        }
        hasMore = res.more
        isLoading = false
    }
}

struct QQSearchView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case all = "综合"
        case songs = "单曲"
        case artists = "歌手"
        case albums = "专辑"
        case playlists = "歌单"
        var id: String { rawValue }
    }

    @ObservedObject private var qqAuth = QQMusicAuth.shared
    @Environment(\.closeSearch) private var closeSearch

    @State var query: String
    @State private var tab: Tab = .all
    @State private var songs: [Track] = []
    @State private var artists: [QQMusicAuth.ArtistSummary] = []
    @State private var albums: [QQMusicAuth.AlbumSummary] = []
    @State private var playlists: [QQMusicAuth.PlaylistSummary] = []
    @State private var isLoading = false
    @State private var hasLoaded = false
    @State private var searchGeneration = 0

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentEmpty: Bool {
        switch tab {
        case .all: return songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty
        case .songs: return songs.isEmpty
        case .artists: return artists.isEmpty
        case .albums: return albums.isEmpty
        case .playlists: return playlists.isEmpty
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !trimmedQuery.isEmpty {
                    Picker("", selection: $tab) {
                        ForEach(Tab.allCases) { item in
                            Text(LocalizedStringKey(item.rawValue)).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.horizontal, Theme.Layout.contentInset)
                    .padding(.top, 12)

                    if !currentEmpty {
                        tabContent
                    }
                    if currentEmpty {
                        if isLoading {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
                        } else if hasLoaded {
                            EmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                                .frame(minHeight: 300)
                        }
                    }
                } else {
                    emptySearchPrompt
                }
                PlayerClearanceSpacer()
            }
        }
        #if os(iOS)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "搜索歌曲、歌手、专辑、歌单"
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    closeSearch()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                }
                .accessibilityLabel("关闭搜索")
            }
        }
        #else
        .searchable(text: $query, prompt: "搜索歌曲、歌手、专辑、歌单")
        #endif
        .navigationTitle(query.isEmpty ? "搜索" : String(localized: "搜索：\(query)"))
        .onSubmit(of: .search) {
            Task { await runSearch(for: trimmedQuery) }
        }
        .onChange(of: query) { newValue in
            let next = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if next.isEmpty {
                searchGeneration &+= 1
                songs = []
                artists = []
                albums = []
                playlists = []
                hasLoaded = false
                isLoading = false
                return
            }
            Task {
                try? await Task.sleep(nanoseconds: 350_000_000)
                if query.trimmingCharacters(in: .whitespacesAndNewlines) == next {
                    await runSearch(for: next)
                }
            }
        }
        .task {
            if !trimmedQuery.isEmpty && !hasLoaded {
                await runSearch(for: trimmedQuery)
            }
        }
    }

    private var emptySearchPrompt: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.tertiary)
                .padding(.top, 60)
            Text("探索海量华语流行与经典音乐")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("输入歌曲名称、歌手名或歌单关键字开始搜索")
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .all:
            if !songs.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "单曲") {
                        tab = .songs
                    }
                    .padding(.horizontal, Theme.Layout.contentInset)
                    TrackListView(tracks: Array(songs.prefix(6)))
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
            }
            if !artists.isEmpty {
                Shelf(title: "歌手", seeAll: { tab = .artists }) {
                    artistCards(artists.prefix(8))
                }
            }
            if !albums.isEmpty {
                Shelf(title: "专辑", seeAll: { tab = .albums }) {
                    albumCards(albums.prefix(8))
                }
            }
            if !playlists.isEmpty {
                Shelf(title: "歌单", seeAll: { tab = .playlists }) {
                    playlistCards(playlists.prefix(8))
                }
            }
        case .songs:
            TrackListView(tracks: songs)
                .padding(.horizontal, Theme.Layout.contentInset - 10)
        case .artists:
            CardGrid(minWidth: 140) {
                artistCards(artists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .albums:
            CardGrid {
                albumCards(albums)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        case .playlists:
            CardGrid {
                playlistCards(playlists)
            }
            .padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    private func artistCards(_ items: some Collection<QQMusicAuth.ArtistSummary>) -> some View {
        ForEach(Array(items)) { artist in
            NavigationLink {
                QQArtistDetailView(artist: artist)
            } label: {
                VStack(spacing: 10) {
                    CachedAsyncImage(url: URL(string: artist.coverURL))
                        .frame(width: 128, height: 128)
                        .clipShape(Circle())
                    Text(artist.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .frame(width: 140)
            }
            .buttonStyle(.plain)
        }
    }

    private func albumCards(_ items: some Collection<QQMusicAuth.AlbumSummary>) -> some View {
        ForEach(Array(items)) { album in
            NavigationLink {
                QQAlbumDetailView(album: album)
            } label: {
                CoverCardBody(
                    coverURL: URL(string: album.coverURL),
                    title: album.name,
                    subtitle: album.artistName
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func playlistCards(_ items: some Collection<QQMusicAuth.PlaylistSummary>) -> some View {
        ForEach(Array(items)) { item in
            NavigationLink {
                QQPlaylistDetailView(playlist: item)
            } label: {
                CoverCardBody(
                    coverURL: URL(string: item.coverURL),
                    title: item.name
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func runSearch(for term: String) async {
        guard !term.isEmpty else { return }
        searchGeneration &+= 1
        let gen = searchGeneration
        isLoading = true
        async let s = qqAuth.searchSongs(query: term, limit: 50)
        async let ar = qqAuth.searchArtists(query: term, limit: 30)
        async let al = qqAuth.searchAlbums(query: term, limit: 30)
        async let p = qqAuth.searchPlaylists(query: term, limit: 30)
        let (sRes, arRes, alRes, pRes) = await (s, ar, al, p)
        guard gen == searchGeneration else { return }
        songs = sRes
        artists = arRes
        albums = alRes
        playlists = pRes
        hasLoaded = true
        isLoading = false
    }
}

struct QQAlbumDetailView: View {
    let album: QQMusicAuth.AlbumSummary
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    private let player = PlayerService.shared
    @State private var detail: QQMusicAuth.AlbumDetail?
    @State private var isLoading = true
    @State private var containerSize: CGSize = .zero
    #if os(iOS)
    private var coverPreference = CollectionCoverPreference()
    #endif

    private var isLandscape: Bool {
        containerSize.width > containerSize.height && containerSize.width >= 540
    }

    private var heroWidth: CGFloat {
        guard isLandscape else { return 0 }
        return 12 + min(336, max(218, (containerSize.width - 24) * 0.38))
    }

    var body: some View {
        GeometryReader { geo in
            albumContent(size: geo.size)
                .onAppear { containerSize = geo.size }
                .onChange(of: geo.size) { containerSize = $0 }
        }
        .navigationTitle("专辑")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: album.mid) {
            isLoading = true
            detail = await qqAuth.fetchAlbumDetail(albumMid: album.mid)
            isLoading = false
        }
    }

    @ViewBuilder
    private func albumContent(size: CGSize) -> some View {
        let songs = isLoading ? [] : (detail?.songs ?? [])
        #if os(iOS)
        let styleKey = coverPreference.style(landscape: isLandscape)
        if let gradientStyle = CollectionGradientStyle(rawValue: styleKey) {
            GradientCollectionPage(
                width: size.width,
                landscapeLeftWidth: isLandscape ? heroWidth : nil,
                coverURL: URL(string: album.coverURL),
                style: gradientStyle,
                portraitSquareCover: false,
                title: detail?.album.name ?? album.name,
                author: detail?.album.artistName ?? album.artistName,
                description: detail?.description.isEmpty == false ? detail?.description : nil,
                canPlay: !songs.isEmpty,
                play: { player.play(tracks: songs, source: .none) }
            ) {
                EmptyView()
            } rows: {
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    TrackListView(tracks: songs, source: .none, layout: .stack)
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
            }
        } else if isLandscape {
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    albumClassicHero(songs: songs)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                    PlayerClearanceSpacer()
                }
                .frame(width: heroWidth)
                .compatSymmetricTopEdgeEffect()

                ScrollView {
                    if isLoading {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                    } else {
                        TrackListView(tracks: songs, source: .none, layout: .stack)
                            .padding(.horizontal, Theme.Layout.contentInset - 10)
                    }
                    PlayerClearanceSpacer()
                }
                .compatSymmetricTopEdgeEffect()
            }
        } else {
            albumClassicPortrait(songs: songs)
        }
        #else
        albumClassicPortrait(songs: songs)
        #endif
    }

    private func albumClassicPortrait(songs: [Track]) -> some View {
        TrackListScrollView(trackIDs: songs.map(\.id)) {
            VStack(alignment: .leading, spacing: 16) {
                albumClassicHero(songs: songs)
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(.horizontal, Theme.Layout.contentInset)
            .padding(.top, 14)
        } rows: { layout in
            TrackListView(tracks: songs, source: .none, layout: layout)
                .padding(.horizontal, Theme.Layout.contentInset - 10)
        } footer: {
            PlayerClearanceSpacer()
        }
    }

    private func albumClassicHero(songs: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CachedAsyncImage(url: URL(string: album.coverURL), animated: false)
                    .frame(width: 112, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 4)
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail?.album.name ?? album.name)
                        .font(.system(size: 20, weight: .bold))
                        .lineLimit(2)
                    let artist = detail?.album.artistName ?? album.artistName
                    if !artist.isEmpty {
                        Text(artist)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                    if let desc = detail?.description, !desc.isEmpty {
                        Text(desc)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            if !songs.isEmpty {
                Button {
                    player.play(tracks: songs, source: .none)
                } label: {
                    Label("播放全部 (\(songs.count))", systemImage: "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Theme.accentGradient, in: Capsule())
                }
                .buttonStyle(.pressable)
            }
        }
    }
}

struct QQArtistDetailView: View {
    let artist: QQMusicAuth.ArtistSummary
    @ObservedObject private var qqAuth = QQMusicAuth.shared
    private let player = PlayerService.shared
    @State private var tab = 0
    @State private var detail: QQMusicAuth.ArtistDetail?
    @State private var isLoading = true

    var body: some View {
        GeometryReader { geo in
            let songs = (isLoading || tab != 0) ? [] : (detail?.hotSongs ?? [])
            #if os(iOS)
            if HomeView.splitsLandscape(geo.size) {
                let leftW = 12 + min(336, max(218, (geo.size.width - 24) * 0.38))
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        artistHero
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                        PlayerClearanceSpacer()
                    }
                    .frame(width: leftW)
                    .compatSymmetricTopEdgeEffect()

                    ScrollView {
                        artistRightContent(songs: songs)
                            .padding(.top, 12)
                        PlayerClearanceSpacer()
                    }
                    .compatSymmetricTopEdgeEffect()
                }
            } else {
                artistPortrait(songs: songs)
            }
            #else
            artistPortrait(songs: songs)
            #endif
        }
        .navigationTitle("歌手")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: artist.mid) {
            isLoading = true
            detail = await qqAuth.fetchArtistDetail(singerMid: artist.mid)
            isLoading = false
        }
    }

    private var artistHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                CachedAsyncImage(url: URL(string: artist.coverURL), animated: false)
                    .frame(width: 84, height: 84)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 8) {
                    Text(detail?.artist.name ?? artist.name)
                        .font(.system(size: 22, weight: .bold))
                    if let hot = detail?.hotSongs, !hot.isEmpty {
                        Button {
                            player.play(tracks: hot, source: .none)
                        } label: {
                            Label("播放热门", systemImage: "play.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(Theme.accentGradient, in: Capsule())
                        }
                        .buttonStyle(.pressable)
                    }
                }
                Spacer()
            }
            Picker("", selection: $tab) {
                Text("热门歌曲").tag(0)
                Text("专辑").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 220)
        }
    }

    @ViewBuilder
    private func artistRightContent(songs: [Track]) -> some View {
        if isLoading {
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        } else if tab == 0 {
            TrackListView(tracks: songs, source: .none, layout: .stack)
                .padding(.horizontal, Theme.Layout.contentInset - 10)
        } else {
            let albums = detail?.albums ?? []
            if albums.isEmpty {
                EmptyStateView(icon: "square.stack", title: "暂无专辑")
                    .frame(minHeight: 200)
            } else {
                CardGrid {
                    ForEach(albums) { alb in
                        NavigationLink {
                            QQAlbumDetailView(album: alb)
                        } label: {
                            CoverCardBody(coverURL: URL(string: alb.coverURL), title: alb.name)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Theme.Layout.contentInset)
            }
        }
    }

    private func artistPortrait(songs: [Track]) -> some View {
        TrackListScrollView(trackIDs: songs.map(\.id)) {
            VStack(alignment: .leading, spacing: 16) {
                artistHero
                if isLoading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                } else if tab == 1 {
                    let albums = detail?.albums ?? []
                    if albums.isEmpty {
                        EmptyStateView(icon: "square.stack", title: "暂无专辑")
                            .frame(minHeight: 200)
                    } else {
                        CardGrid {
                            ForEach(albums) { alb in
                                NavigationLink {
                                    QQAlbumDetailView(album: alb)
                                } label: {
                                    CoverCardBody(coverURL: URL(string: alb.coverURL), title: alb.name)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Layout.contentInset)
            .padding(.top, 14)
        } rows: { layout in
            if tab == 0 {
                TrackListView(tracks: songs, source: .none, layout: layout)
                    .padding(.horizontal, Theme.Layout.contentInset - 10)
            }
        } footer: {
            PlayerClearanceSpacer()
        }
    }
}
