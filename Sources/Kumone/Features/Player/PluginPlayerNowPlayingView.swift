#if os(iOS)
import SwiftUI

/// 插件注册的声明式播放器视图（支持 vinyl 黑胶唱盘、minimal 极简、poster 海报模板）。
/// 音频引擎、进度拖动、歌词同步与锁屏控制均复用 Antunes 原生 PlayerService。
struct PluginPlayerNowPlayingView: View {
    let style: AntunesPluginPlayerStyle
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @EnvironmentObject private var settings: SettingsManager
    @Environment(\.dismissNowPlayingAction) private var dismissNowPlayingAction

    @State private var showsLyrics = false
    @State private var showSoundEffects = false
    @State private var showAddToPlaylist = false
    @State private var draggingProgress: Double?
    @State private var spinAngle: Double = 0
    @State private var spinTimer = Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()

    private var accentColor: Color {
        Color.antunesHex(style.accent) ?? Theme.accent
    }

    private var bgStart: Color {
        Color.antunesHex(style.backgroundStart) ?? Color(red: 0.09, green: 0.09, blue: 0.12)
    }

    private var bgEnd: Color {
        Color.antunesHex(style.backgroundEnd) ?? Color(red: 0.03, green: 0.03, blue: 0.05)
    }

    private var currentTrack: Track? { player.currentTrack }
    private var displayTime: Double { draggingProgress ?? player.progress }
    private var totalDuration: Double { max(player.duration, Double(currentTrack?.durationMS ?? 0) / 1000.0, 1) }

    var body: some View {
        ZStack {
            LinearGradient(colors: [bgStart, bgEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                // Top grabber & style badge
                HStack {
                    Button {
                        dismissNowPlayingAction?()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 40, height: 40)
                    }
                    Spacer()
                    Text(style.name)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.12), in: Capsule())
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { showsLyrics.toggle() }
                    } label: {
                        Image(systemName: showsLyrics ? "quote.bubble.fill" : "quote.bubble")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(showsLyrics ? accentColor : .white.opacity(0.85))
                            .frame(width: 40, height: 40)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer(minLength: 8)

                // Center stage
                if showsLyrics {
                    lyricsStage
                } else {
                    artworkStage
                }

                Spacer(minLength: 8)

                // Track title & like
                HStack(spacing: 12) {
                    VStack(alignment: style.template == "minimal" ? .center : .leading, spacing: 4) {
                        Text(currentTrack?.name ?? "未在播放")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(currentTrack?.artistNames ?? "")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: style.template == "minimal" ? .center : .leading)

                    if let track = currentTrack {
                        let liked = account.isLiked(track)
                        Button {
                            Task { await account.toggleLike(track: track) }
                        } label: {
                            Image(systemName: liked ? "heart.fill" : "heart")
                                .font(.system(size: 22))
                                .foregroundStyle(liked ? accentColor : .white.opacity(0.8))
                                .frame(width: 44, height: 44)
                        }
                    }
                }
                .padding(.horizontal, 24)

                // Progress bar
                VStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { min(max(displayTime, 0), totalDuration) },
                            set: { draggingProgress = $0 }
                        ),
                        in: 0...totalDuration,
                        onEditingChanged: { editing in
                            if !editing, let target = draggingProgress {
                                player.seek(to: target)
                                draggingProgress = nil
                            }
                        }
                    )
                    .tint(accentColor)

                    HStack {
                        Text(formatClock(displayTime))
                        Spacer()
                        Text(formatClock(totalDuration))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 24)

                // Transport controls
                HStack(spacing: 38) {
                    Button { player.previous() } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.white)
                    }
                    Button { player.togglePlayPause() } label: {
                        ZStack {
                            Circle()
                                .fill(accentColor)
                                .frame(width: 68, height: 68)
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.white)
                                .offset(x: player.isPlaying ? 0 : 2)
                        }
                    }
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.white)
                    }
                }
                .padding(.bottom, 6)

                // Style-isolated bottom quick actions bar
                HStack {
                    ForEach(settings.bottomActions(forStyleID: style.id)) { action in
                        Spacer(minLength: 0)
                        pluginBottomButton(for: action)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
            }
        }
        .sheet(isPresented: $showSoundEffects) {
            NavigationStack {
                SoundEffectsPage(initialSection: .effects)
                    .environmentObject(settings)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") { showSoundEffects = false }
                                .tint(Color.primary)
                        }
                    }
            }
        }
        .sheet(isPresented: $showAddToPlaylist) {
            if let track = currentTrack {
                AddToPlaylistSheet(track: track).environmentObject(account)
            }
        }
        .onReceive(spinTimer) { _ in
            guard style.template == "vinyl", player.isPlaying, !showsLyrics else { return }
            let period = max(4.0, style.spinSeconds ?? 18.0)
            spinAngle = (spinAngle + (360.0 / period) / 30.0).truncatingRemainder(dividingBy: 360.0)
        }
    }

    @ViewBuilder
    private var artworkStage: some View {
        let coverURL = currentTrack?.album.picUrl.flatMap(URL.init(string:))
        if style.template == "vinyl" {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    // Outer vinyl disc with subtle grooves
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [Color(white: 0.16), Color(white: 0.05), Color(white: 0.12), Color(white: 0.04)],
                                center: .center,
                                startRadius: 40,
                                endRadius: 140
                            )
                        )
                        .frame(width: 272, height: 272)
                        .overlay(Circle().stroke(.white.opacity(0.12), lineWidth: 1.5))
                        .shadow(color: .black.opacity(0.55), radius: 24, y: 12)

                    Circle()
                        .stroke(.white.opacity(0.06), lineWidth: 1)
                        .frame(width: 230, height: 230)
                    Circle()
                        .stroke(.white.opacity(0.06), lineWidth: 1)
                        .frame(width: 196, height: 196)

                    // Center album label
                    Group {
                        if let coverURL {
                            CachedAsyncImage(url: coverURL, animated: false)
                        } else {
                            Color.white.opacity(0.12)
                        }
                    }
                    .frame(width: 162, height: 162)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(.black.opacity(0.65), lineWidth: 4))

                    // Spindle hole
                    Circle()
                        .fill(bgEnd)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1.5))
                }
                .rotationEffect(.degrees(spinAngle))

                if style.showTonearm != false {
                    // Animated tonearm
                    VStack(spacing: 0) {
                        Circle()
                            .fill(.white.opacity(0.85))
                            .frame(width: 16, height: 16)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(.white.opacity(0.78))
                            .frame(width: 4, height: 86)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(accentColor)
                            .frame(width: 12, height: 18)
                    }
                    .rotationEffect(.degrees(player.isPlaying ? 24 : 4), anchor: .top)
                    .animation(.spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
                    .offset(x: -14, y: -18)
                }
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.25)) { showsLyrics = true }
            }
        } else {
            let corner: CGFloat = style.template == "poster" ? 26 : 16
            let side: CGFloat = style.template == "poster" ? 310 : 256
            Group {
                if let coverURL {
                    CachedAsyncImage(url: coverURL, animated: false)
                } else {
                    RoundedRectangle(cornerRadius: corner, style: .continuous).fill(.white.opacity(0.12))
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.25)) { showsLyrics = true }
            }
        }
    }

    @ViewBuilder
    private var lyricsStage: some View {
        let lines = player.lyrics?.lines ?? []
        if lines.isEmpty {
            Text("暂无歌词")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity, maxHeight: 300)
                .onTapGesture { withAnimation { showsLyrics = false } }
        } else {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 14) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                            let active = isCurrentLine(index: idx, lines: lines)
                            Text(line.text)
                                .font(active ? .title3.weight(.bold) : .body)
                                .foregroundStyle(active ? accentColor : .white.opacity(0.45))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                                .id(idx)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 32)
                }
                .frame(maxHeight: 320)
                .onChange(of: activeLineIndex(lines: lines)) { idx in
                    if let idx {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(idx, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func activeLineIndex(lines: [LyricLine]) -> Int? {
        let t = player.progress
        var hit: Int?
        for (i, line) in lines.enumerated() {
            if line.time <= t + 0.15 { hit = i } else { break }
        }
        return hit
    }

    private func isCurrentLine(index: Int, lines: [LyricLine]) -> Bool {
        activeLineIndex(lines: lines) == index
    }

    private func formatClock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    @ViewBuilder
    private func pluginBottomButton(for action: PlayerBottomAction) -> some View {
        switch action {
        case .lyrics:
            Button { withAnimation(.easeInOut(duration: 0.25)) { showsLyrics.toggle() } } label: {
                Image(systemName: showsLyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(showsLyrics ? accentColor : .white.opacity(0.82))
                    .frame(width: 42, height: 42)
            }
        case .playMode:
            Menu {
                Button { player.applyPlaybackMode(.shuffle) } label: { Label("随机播放", systemImage: "shuffle") }
                Button { player.applyPlaybackMode(.loopAll) } label: { Label("列表循环", systemImage: "repeat") }
                Button { player.applyPlaybackMode(.loopOne) } label: { Label("单曲循环", systemImage: "repeat.1") }
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : (player.shuffleEnabled ? "shuffle" : "repeat"))
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 42, height: 42)
            }
        case .soundEffects:
            Button { showSoundEffects = true } label: {
                Image(systemName: "waveform")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 42, height: 42)
            }
        case .addToPlaylist:
            Button { if currentTrack != nil { showAddToPlaylist = true } } label: {
                Image(systemName: "music.note.list")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 42, height: 42)
            }
            .disabled(currentTrack == nil)
        case .playNext:
            Button { if let t = currentTrack { player.addToPlayNext(t); ToastCenter.shared.show("已添加到下一首播放") } } label: {
                Image(systemName: "text.line.first.and.arrowtriangle.forward")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 42, height: 42)
            }
            .disabled(currentTrack == nil)
        case .source:
            PlaybackSourceMenu()
                .foregroundStyle(.white.opacity(0.82))
                .frame(width: 42, height: 42)
        case .sleep:
            SleepTimerMenu(player: player)
                .foregroundStyle(.white.opacity(0.82))
                .frame(width: 42, height: 42)
        case .download:
            if let track = currentTrack {
                Menu {
                    TrackDownloadActions(track: track, showsIcons: true)
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 42, height: 42)
                }
            } else {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(width: 42, height: 42)
            }
        case .comments:
            Button { ToastCenter.shared.show("请切回默认或 Apple Music 风格查看评论") } label: {
                Image(systemName: "text.bubble")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 42, height: 42)
            }
        case .queue:
            Button { ToastCenter.shared.show("当前播放队列共 \(player.queue.count) 首") } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(width: 42, height: 42)
            }
        }
    }
}
#endif
