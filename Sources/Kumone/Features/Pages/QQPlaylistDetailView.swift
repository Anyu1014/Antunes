import PhotosUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct QQPlaylistDetailView: View {
    let playlist: QQMusicAuth.PlaylistSummary
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var qqAuth = QQMusicAuth.shared

    @State private var tracks: [Track] = []
    @State private var playCount = 0
    @State private var descriptionText = ""
    @State private var coverURLOverride: String?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showEditSheet = false
    @State private var editDesc = ""
    @State private var selectedCoverPhoto: PhotosPickerItem?
    @State private var pendingCoverData: Data?
    @State private var isSaving = false
    @State private var editError = ""
    @State private var showDeleteConfirm = false
    @State private var isSubscribed = false
    @State private var filterText = ""
    @State private var showSearch = false
    @State private var searchFocused = false
    @State private var containerSize: CGSize = .zero

    #if os(iOS)
    private var coverPreference = CollectionCoverPreference()
    #endif
    private let player = PlayerService.shared

    private var cacheKey: String {
        playlist.isToplist ? "top-\(playlist.id)" : playlist.id
    }

    private var effectiveDirID: Int {
        if playlist.dirid > 0 { return playlist.dirid }
        if qqAuth.likedPlaylist?.id == playlist.id { return 201 }
        return qqAuth.createdPlaylists.first(where: { $0.id == playlist.id })?.dirid ?? 0
    }

    private var isLikedPlaylist: Bool {
        effectiveDirID == 201 || qqAuth.likedPlaylist?.id == playlist.id
    }

    private var isOwnPlaylist: Bool {
        effectiveDirID > 0
    }

    private var effectiveCoverURL: String {
        if let coverURLOverride, !coverURLOverride.isEmpty { return coverURLOverride }
        if isLikedPlaylist {
            return qqAuth.resolvePlaylistCoverURL(playlistID: playlist.id, remoteURL: "", isLiked: true)
        }
        if let c = qqAuth.createdPlaylists.first(where: { $0.id == playlist.id })?.coverURL, !c.isEmpty { return c }
        return qqAuth.resolvePlaylistCoverURL(playlistID: playlist.id, remoteURL: playlist.coverURL)
    }

    @MainActor
    init(playlist: QQMusicAuth.PlaylistSummary) {
        self.playlist = playlist
        let key = playlist.isToplist ? "top-\(playlist.id)" : playlist.id
        let auth = QQMusicAuth.shared
        let liked = playlist.dirid == 201 || auth.likedPlaylist?.id == playlist.id
        let cached = auth.cachedPlaylistDetail(id: key)
        _tracks = State(initialValue: cached?.tracks ?? [])
        _playCount = State(initialValue: cached?.playCount ?? 0)
        _descriptionText = State(initialValue: liked ? auth.localPlaylistDescription(playlistID: playlist.id) : (cached?.description ?? ""))
        _isSubscribed = State(initialValue: auth.collectedPlaylists.contains { $0.id == playlist.id })
    }

    private var isLandscape: Bool {
        containerSize.width > containerSize.height && containerSize.width >= 540
    }

    private var heroWidth: CGFloat {
        guard isLandscape else { return 0 }
        return 12 + min(336, max(218, (containerSize.width - 24) * 0.38))
    }

    private var filteredTracks: [Track] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return tracks }
        return tracks.filter {
            $0.name.lowercased().contains(q)
                || $0.artistNames.lowercased().contains(q)
                || $0.album.name.lowercased().contains(q)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let wide = HomeView.splitsLandscape(geo.size)
            #if os(iOS)
            let showsGradient = CollectionGradientStyle(rawValue: coverPreference.style(landscape: wide)) != nil
            #else
            let showsGradient = false
            #endif
            content(size: geo.size)
                .onAppear { containerSize = geo.size }
                .onChange(of: geo.size) { containerSize = $0 }
                .toolbar {
                    #if os(iOS)
                    if !wide || !showsGradient {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                withAnimation(AppAnimation.standard) {
                                    showSearch.toggle()
                                    if !showSearch { filterText = "" }
                                }
                                searchFocused = showSearch
                            } label: {
                                Image(systemName: "magnifyingglass")
                            }
                            .accessibilityLabel("在歌单内查找")
                        }
                    }
                    #endif
                }
        }
        .navigationTitle("")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .progressiveTopBarInLandscape()
        #endif
        .sheet(isPresented: $showEditSheet) {
            editSheetContent
        }
        .task(id: playlist.id) {
            isSubscribed = qqAuth.collectedPlaylists.contains { $0.id == playlist.id }
            if let cached = qqAuth.cachedPlaylistDetail(id: cacheKey) {
                tracks = cached.tracks
                playCount = cached.playCount
                descriptionText = isLikedPlaylist
                    ? qqAuth.localPlaylistDescription(playlistID: playlist.id)
                    : cached.description
                isLoading = false
            } else if isLikedPlaylist {
                descriptionText = qqAuth.localPlaylistDescription(playlistID: playlist.id)
            }
            await load()
        }
    }

    private func openEditor() {
        editDesc = descriptionText
        pendingCoverData = nil
        selectedCoverPhoto = nil
        editError = ""
        showEditSheet = true
    }

    @ViewBuilder
    private func content(size: CGSize) -> some View {
        let displayed = (isLoading && tracks.isEmpty) || errorMessage != nil ? [] : filteredTracks
        #if os(iOS)
        let styleKey = coverPreference.style(landscape: isLandscape)
        if let gradientStyle = CollectionGradientStyle(rawValue: styleKey) {
            GradientCollectionPage(
                width: size.width,
                landscapeLeftWidth: isLandscape ? heroWidth : nil,
                coverURL: URL(string: effectiveCoverURL),
                style: gradientStyle,
                portraitSquareCover: true,
                title: playlist.name,
                author: isOwnPlaylist ? (qqAuth.nickname.isEmpty ? "QQ 音乐" : qqAuth.nickname) : "QQ 音乐",
                description: descriptionText.isEmpty ? nil : descriptionText,
                editDescription: isOwnPlaylist ? { openEditor() } : nil,
                isFavorite: isSubscribed,
                canPlay: !tracks.isEmpty,
                play: { player.play(tracks: tracks, source: .none) },
                favorite: (!isOwnPlaylist && !playlist.isToplist) ? { toggleFavorite() } : nil,
                search: {
                    withAnimation(AppAnimation.standard) { showSearch.toggle() }
                    searchFocused = showSearch
                }
            ) {
                if showSearch {
                    PlaylistSearchField(text: $filterText, isFocused: $searchFocused, placeholder: "搜索歌单内歌曲")
                        .padding(.horizontal, Theme.Layout.contentInset)
                        .padding(.bottom, 8)
                }
            } rows: {
                if isLoading && tracks.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if let errorMessage, tracks.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(minHeight: 200)
                } else if displayed.isEmpty {
                    EmptyStateView(icon: "music.note.list", title: filterText.isEmpty ? "暂无歌曲" : "没有匹配的歌曲")
                        .frame(minHeight: 200)
                } else {
                    TrackListView(tracks: displayed, source: .none, layout: .stack)
                        .padding(.horizontal, Theme.Layout.contentInset - 10)
                }
            }
        } else if isLandscape {
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    classicHeader
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                    PlayerClearanceSpacer()
                }
                .frame(width: heroWidth)
                .compatSymmetricTopEdgeEffect()

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if showSearch {
                            PlaylistSearchField(text: $filterText, isFocused: $searchFocused, placeholder: "搜索歌单内歌曲")
                                .padding(.horizontal, Theme.Layout.contentInset)
                                .padding(.top, 10)
                        }
                        if isLoading && tracks.isEmpty {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 240)
                        } else if let errorMessage, tracks.isEmpty {
                            ErrorStateView(message: errorMessage) { Task { await load() } }.frame(minHeight: 240)
                        } else if displayed.isEmpty {
                            EmptyStateView(icon: "music.note.list", title: filterText.isEmpty ? "暂无歌曲" : "没有匹配的歌曲").frame(minHeight: 240)
                        } else {
                            TrackListView(tracks: displayed, source: .none, layout: .stack)
                                .padding(.horizontal, Theme.Layout.contentInset - 10)
                        }
                        PlayerClearanceSpacer()
                    }
                }
                .compatSymmetricTopEdgeEffect()
            }
        } else {
            classicPortrait(displayed: displayed)
        }
        #else
        classicPortrait(displayed: displayed)
        #endif
    }

    private func classicPortrait(displayed: [Track]) -> some View {
        TrackListScrollView(trackIDs: displayed.map(\.id)) {
            VStack(alignment: .leading, spacing: 16) {
                classicHeader
                    .padding(.horizontal, Theme.Layout.contentInset)
                    .padding(.top, 14)
                #if os(iOS)
                if showSearch {
                    PlaylistSearchField(text: $filterText, isFocused: $searchFocused, placeholder: "搜索歌单内歌曲")
                        .padding(.horizontal, Theme.Layout.contentInset)
                }
                #endif
                if isLoading && tracks.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else if let errorMessage, tracks.isEmpty {
                    ErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(minHeight: 240)
                } else if displayed.isEmpty {
                    EmptyStateView(icon: "music.note.list", title: filterText.isEmpty ? "暂无歌曲" : "没有匹配的歌曲")
                        .frame(minHeight: 240)
                }
            }
        } rows: { layout in
            TrackListView(
                tracks: displayed,
                source: .none,
                layout: layout
            )
            .padding(.horizontal, Theme.Layout.contentInset - 10)
        } footer: {
            PlayerClearanceSpacer()
        }
    }

    private func toggleFavorite() {
        let next = !isSubscribed
        Task {
            do {
                try await qqAuth.subscribePlaylist(dissid: playlist.id, subscribe: next)
                isSubscribed = next
                ToastCenter.shared.show(next ? "收藏成功" : "已取消收藏")
            } catch {
                ToastCenter.shared.show("操作失败，请重试")
            }
        }
    }

    private var editSheetContent: some View {
        NavigationStack {
            Group {
                if isOwnPlaylist {
                    Form {
                        Section("歌单封面") {
                            HStack(spacing: 12) {
                                Group {
                                    #if canImport(UIKit)
                                    if let pendingCoverData, let image = UIImage(data: pendingCoverData) {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    } else {
                                        CachedAsyncImage(url: URL(string: effectiveCoverURL), animated: false)
                                    }
                                    #else
                                    CachedAsyncImage(url: URL(string: effectiveCoverURL), animated: false)
                                    #endif
                                }
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                PhotosPicker(selection: $selectedCoverPhoto, matching: .images) {
                                    Text("更换封面")
                                        .foregroundStyle(Theme.accent)
                                }
                                .disabled(isSaving)
                            }
                        }
                        Section {
                            TextEditor(text: $editDesc)
                                .frame(minHeight: 112)
                                .accessibilityLabel("歌单简介")
                                .disabled(isSaving)
                        } header: {
                            Text("歌单简介")
                        } footer: {
                            if isLikedPlaylist {
                                Text(QQMusicAuth.likedLocalNotice)
                            }
                        }
                        if isSaving { ProgressView() }
                        if !editError.isEmpty {
                            Text(editError).font(.footnote).foregroundStyle(.red)
                        }
                        if effectiveDirID != 201 {
                            Section {
                                Button("删除歌单", role: .destructive) { showDeleteConfirm = true }
                                    .disabled(isSaving)
                            }
                        }
                    }
                } else {
                    ScrollView {
                        Text(descriptionText.isEmpty ? "暂无简介" : descriptionText)
                            .padding(20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .navigationTitle(isOwnPlaylist ? "歌单编辑" : "歌单简介")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .confirmationDialog("确认删除歌单？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("确认删除", role: .destructive) { deleteCurrentPlaylist() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这会删除 QQ 音乐上的歌单，无法撤销。")
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("完成") {
                        if isOwnPlaylist { saveEdits() } else { showEditSheet = false }
                    }
                    .disabled(isSaving)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
        .task(id: selectedCoverPhoto) {
            guard let selectedCoverPhoto else { return }
            isSaving = true
            defer { isSaving = false }
            do {
                guard let data = try await selectedCoverPhoto.loadTransferable(type: Data.self) else {
                    editError = "读取图片失败，请换一张照片"
                    return
                }
                pendingCoverData = data
                editError = ""
            } catch {
                editError = "读取图片失败，请换一张照片"
            }
        }
    }

    private func deleteCurrentPlaylist() {
        guard !isSaving else { return }
        isSaving = true
        editError = ""
        let dirid = effectiveDirID
        Task {
            defer { isSaving = false }
            do {
                try await qqAuth.deletePlaylist(dirid: dirid)
                showEditSheet = false
                ToastCenter.shared.show("歌单已删除")
                dismiss()
            } catch {
                editError = error.localizedDescription
            }
        }
    }

    private func saveEdits() {
        guard !isSaving else { return }
        let descChanged = editDesc != descriptionText
        let coverData = pendingCoverData
        if !descChanged && coverData == nil {
            showEditSheet = false
            return
        }
        isSaving = true
        editError = ""
        let dirid = effectiveDirID
        let pid = playlist.id
        let name = playlist.name
        let nextDesc = editDesc
        let localOnly = isLikedPlaylist
        Task {
            defer { isSaving = false }
            do {
                if let coverData {
                    let savedURL = try qqAuth.saveCustomPlaylistCover(playlistID: pid, imageData: coverData)
                    coverURLOverride = savedURL.absoluteString
                    pendingCoverData = nil
                }
                if descChanged {
                    if localOnly {
                        qqAuth.saveLocalPlaylistDescription(playlistID: pid, description: nextDesc)
                    } else {
                        try await qqAuth.updatePlaylistInfo(dirid: dirid, name: name, desc: nextDesc)
                    }
                    descriptionText = nextDesc
                }
                showEditSheet = false
                ToastCenter.shared.show(localOnly ? "已保存到本地" : "已保存")
            } catch {
                editError = error.localizedDescription
            }
        }
    }

    private var classicHeader: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CachedAsyncImage(url: URL(string: effectiveCoverURL), animated: false)
                    .frame(width: 112, height: 112)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 4)

                VStack(alignment: .leading, spacing: 6) {
                    Text(playlist.name)
                        .font(.system(size: 20, weight: .bold))
                        .lineLimit(2)
                    Text("\(tracks.isEmpty ? playlist.trackCount : tracks.count) 首" + (playCount > 0 ? " · \(Formatters.playCount(playCount)) 次播放" : ""))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    if isOwnPlaylist || !descriptionText.isEmpty {
                        Button { openEditor() } label: {
                            HStack(spacing: 4) {
                                Text(descriptionText.isEmpty ? "添加歌单简介" : descriptionText)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("打开歌单编辑")
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 12) {
                Button {
                    player.play(tracks: tracks, source: .none)
                } label: {
                    Label("播放全部 (\(tracks.count))", systemImage: "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Theme.accentGradient, in: Capsule())
                        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                }
                .buttonStyle(.pressable)
                .disabled(tracks.isEmpty)

                if !isOwnPlaylist && !playlist.isToplist {
                    Button { toggleFavorite() } label: {
                        Image(systemName: isSubscribed ? "heart.fill" : "heart")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(isSubscribed ? Theme.heartColor : Color.primary)
                            .frame(width: 40, height: 40)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.pressable)
                    .accessibilityLabel(isSubscribed ? "取消收藏歌单" : "收藏歌单")
                }

                Spacer()
            }
        }
    }

    private func load() async {
        if tracks.isEmpty { isLoading = true }
        errorMessage = nil
        do {
            let detail = playlist.isToplist
                ? try await qqAuth.fetchToplistDetail(topId: playlist.id)
                : try await qqAuth.fetchPlaylistDetail(dissid: playlist.id)
            tracks = detail.tracks
            playCount = detail.playCount
            if !isLikedPlaylist {
                descriptionText = detail.description
            }
            isLoading = false
        } catch {
            if tracks.isEmpty { errorMessage = error.localizedDescription }
            isLoading = false
        }
    }
}
