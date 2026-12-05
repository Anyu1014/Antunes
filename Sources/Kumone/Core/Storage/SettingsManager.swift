import SwiftUI

/// 音质档位。
enum AudioQuality: String, CaseIterable, Identifiable {
    case standard
    /// 历史值：旧版本存下的「较高」，现在归到极高。
    case higher
    case exhigh
    case lossless
    case hires
    case jyeffect
    case sky
    case jymaster

    var id: String { rawValue }

    /// 设置里可选的档位。`higher` 只作为旧存储值存在，不再出现在列表里。
    /// 各平台按官方实际可用音质展示：
    /// - 网易云：7 档（标准 ~ 超清母带）
    /// - QQ 音乐：6 档（标准 ~ 臻品母带 2.0）
    /// - 酷狗音乐：4 档（标准 / 极高 / 无损 / Hi-Res）
    /// - 汽水音乐：4 档（标准 / 极高 / 无损 / Hi-Res）
    /// - 波点音乐：3 档（标准 128k / 极高 320k / 无损 FLAC）
    static var selectable: [AudioQuality] {
        switch Theme.activePlatform {
        case .netease:
            return [.standard, .exhigh, .lossless, .hires, .jyeffect, .sky, .jymaster]
        case .qq:
            return [.standard, .exhigh, .lossless, .hires, .sky, .jymaster]
        case .kugou, .qishui:
            return [.standard, .exhigh, .lossless, .hires]
        case .bodian:
            return [.standard, .exhigh, .lossless]
        }
    }

    /// 旧值与跨平台档位收敛到当前平台实际支持的档位。
    var normalized: AudioQuality {
        let base = self == .higher ? .exhigh : self
        switch Theme.activePlatform {
        case .netease:
            return base
        case .qq:
            return base == .jyeffect ? .sky : base
        case .kugou, .qishui:
            return [.jyeffect, .sky, .jymaster].contains(base) ? .hires : base
        case .bodian:
            return [.hires, .jyeffect, .sky, .jymaster].contains(base) ? .lossless : base
        }
    }

    /// 请求接口时填的 `level`，与网易云 `/song/enhance/player/url/v1` 的取值一致。
    var apiLevel: String { normalized.rawValue }

    /// 只有沉浸环绕声需要额外的 `immerseType`。
    var requiresImmersiveType: Bool { normalized == .sky }

    /// 音质高低序（用于判断实际返回档位是否发生降档，以及收敛服务端码率推断上限）。
    var tierRank: Int {
        switch normalized {
        case .standard: return 0
        case .higher: return 1
        case .exhigh: return 2
        case .lossless: return 3
        case .hires: return 4
        case .jyeffect, .sky: return 5
        case .jymaster: return 6
        }
    }

    var displayName: String {
        if Theme.isQQActive {
            switch self {
            case .standard: return String(localized: "标准")
            case .higher, .exhigh: return String(localized: "HQ 高品质")
            case .lossless: return String(localized: "SQ 无损")
            case .hires: return "Hi-Res"
            case .jyeffect, .sky: return String(localized: "臻品全景声")
            case .jymaster: return String(localized: "臻品母带 2.0")
            }
        }
        switch self {
        case .standard: return String(localized: "标准")
        case .higher, .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return "Hi-Res"
        case .jyeffect: return String(localized: "高清环绕声")
        case .sky: return String(localized: "沉浸环绕声")
        case .jymaster: return String(localized: "超清母带")
        }
    }

    var badge: String {
        if Theme.isQQActive {
            switch self {
            case .standard: return String(localized: "标准")
            case .higher, .exhigh: return "HQ"
            case .lossless: return "SQ"
            case .hires: return "Hi-Res"
            case .jyeffect, .sky: return String(localized: "全景声")
            case .jymaster: return String(localized: "母带")
            }
        }
        switch self {
        case .standard: return String(localized: "标准")
        case .higher, .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return String(localized: "高解析")
        case .jyeffect: return String(localized: "环绕")
        case .sky: return String(localized: "沉浸")
        case .jymaster: return String(localized: "母带")
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case auto, light, dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// What to show above Japanese lyrics.
enum LyricsAnnotation: String, CaseIterable, Identifiable {
    case off
    case romaji
    case furigana

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return String(localized: "关闭")
        case .romaji: return String(localized: "罗马音")
        case .furigana: return String(localized: "汉字读音")
        }
    }
}

public enum NowPlayingMode: String, CaseIterable, Identifiable {
    case vinyl
    case classic
    case immersive
    case minimal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .vinyl: return String(localized: "黑胶模式")
        case .classic: return String(localized: "经典模式")
        case .immersive: return String(localized: "沉浸模式")
        case .minimal: return String(localized: "简洁模式")
        }
    }
}

/// Layout used by the full-width now-playing page — iPhone landscape and
/// iPad — where `NowPlayingMode`'s compact layouts no longer apply. Kept
/// separate so a phone in portrait can stay on 黑胶 while landscape opens on
/// a lyrics-first page.
public enum LandscapeNowPlayingStyle: String, CaseIterable, Identifiable {
    /// Artwork and transport on the left, lyrics on the right (the original
    /// full-width page).
    case classic
    /// Lyrics fill the page, with a small header and a floating transport
    /// capsule at the bottom.
    case immersive

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return String(localized: "经典双栏")
        case .immersive: return String(localized: "沉浸歌词")
        }
    }
}

@MainActor
final class SettingsManager: ObservableObject {
    static let shared = SettingsManager()

    /// Internal rather than private: `AudioCache` reads its own limit straight
    /// from `UserDefaults` before any settings object exists, and must spell
    /// the key the same way.
    enum Keys {
        static let quality = "settings.audioQuality"
        static let downloadQuality = "settings.downloadQuality"
        /// One-time marker: 1.1 split play/download quality and defaults both to
        /// lossless, so the old untouched `exhigh` default is not carried over.
        static let qualitySplit = "settings.qualitySplitToLossless"
        static let appearance = "settings.appearance"
        static let showHome = "settings.showHome"
        static let showFM = "settings.showFM"
        static let showLibrary = "settings.showLibrary"
        static let showExplore = "settings.showExplore"
        static let sectionLayoutMigrated = "settings.sectionLayoutMigrated"
        /// One-time migration: user requested default order for 我的音乐板块
        /// (liked,daily,recents,collections,downloads,cloud,rank) and 主页板块
        /// (home,explore,fm,search,library). Rollback: remove this key or reorder in Settings.
        static let sectionOrderV2Migrated = "settings.sectionOrderV2Migrated"
        static let showSearch = "settings.showSearch"
        static let showLikedInCreated = "settings.showLikedInCreatedPlaylists"
        static let searchOffMigrated = "settings.searchOffMigrated"
        static let showLikedInCreatedMigrated = "settings.showLikedInCreatedMigrated"
        static let nowPlayingMode = "settings.nowPlayingMode"
        static let landscapeNowPlayingStyle = "settings.landscapeNowPlayingStyle"
        static let openAlbumOnArtworkClick = "settings.openAlbumOnArtworkClick"
        static let showTranslation = "settings.showLyricsTranslation"
        static let showRomaji = "settings.showLyricsRomaji"  // migrated to `annotation`
        static let annotation = "settings.lyricsAnnotation"
        static let verbatimLyrics = "settings.verbatimLyrics"
        static let volume = "settings.volume"
        static let fmMode = "settings.fmMode"
        static let desktopLyrics = "settings.showDesktopLyrics"
        #if os(macOS)
        static let unblock = "settings.enableUnblock"
        static let unblockSources = "settings.enabledUnblockSources"
        static let menuBarPlayer = "settings.showMenuBarPlayer"
        static let automix = "settings.automixEnabled"
        static let automixTransitions = "settings.automixTransitions"
        static let automixOrder = "settings.automixOrder"
        static let automixStems = "settings.automixStems"
        static let loudnessCompensation = "settings.loudnessCompensation"
        static let audioCacheLimit = "settings.audioCacheLimit"
        static let outputDevice = "settings.outputDeviceUID"
        #endif
        static let desktopLyricsCentered = "settings.desktopLyricsCentered"
        static let mainWindowAmbientBackground = "settings.showMainWindowAmbientBackground"
        static let mainWindowAmbientBackgroundOffMigrated = "settings.mainWindowAmbientBackgroundOffMigrated"
        static let coverStyleGradientMigrated = "settings.coverStyleGradientMigrated"
        static let mainWindowAmbientBackgroundIntensity = "settings.mainWindowAmbientBackgroundIntensity"
        static let enableAudioCache = "settings.enableAudioCache"
        static let audioCacheSizeMB = "settings.audioCacheSizeMB"
        static let audioCacheAutomatic = "settings.audioCacheAutomatic"
        #if os(iOS)
        static let customProfileBios = "settings.customProfileBios"
        static let soundEffectPreset = "settings.soundEffectPreset"
        static let customEqualizerGains = "settings.customEqualizerGains"
        #endif
    }

    /// Quality used when streaming.
    @Published var audioQuality: AudioQuality {
        didSet { UserDefaults.standard.set(audioQuality.rawValue, forKey: Keys.quality) }
    }

    /// Quality used when saving a track. Independent of playback: a lossless
    /// archive is worth the space even when streaming at a lower level.
    @Published var downloadQuality: AudioQuality {
        didSet { UserDefaults.standard.set(downloadQuality.rawValue, forKey: Keys.downloadQuality) }
    }

    static let audioCacheSizeRangeMB = 100...10_000
    static let audioCacheSizeStepMB = 100

    /// Use locally stored audio files before resolving a remote source and
    /// retain completed remote playback for future requests.
    @Published var enableAudioCache: Bool {
        didSet { UserDefaults.standard.set(enableAudioCache, forKey: Keys.enableAudioCache) }
    }

    /// Size the song cache from the device's free space instead of
    /// `audioCacheSizeMB`; see `AutomaticCacheLimit`.
    @Published var audioCacheAutomatic: Bool {
        didSet { UserDefaults.standard.set(audioCacheAutomatic, forKey: Keys.audioCacheAutomatic) }
    }

    static func normalizedAudioCacheSizeMB(_ value: Int) -> Int {
        let boundedValue = min(
            max(value, audioCacheSizeRangeMB.lowerBound),
            audioCacheSizeRangeMB.upperBound
        )
        let distanceFromLowerBound = boundedValue - audioCacheSizeRangeMB.lowerBound
        return audioCacheSizeRangeMB.lowerBound
            + Int((Double(distanceFromLowerBound) / Double(audioCacheSizeStepMB)).rounded())
                * audioCacheSizeStepMB
    }

    @Published var audioCacheSizeMB: Int {
        didSet {
            let normalizedValue = Self.normalizedAudioCacheSizeMB(audioCacheSizeMB)
            guard normalizedValue == audioCacheSizeMB else {
                audioCacheSizeMB = normalizedValue
                return
            }
            UserDefaults.standard.set(audioCacheSizeMB, forKey: Keys.audioCacheSizeMB)
        }
    }

    @Published var showHome: Bool {
        didSet { UserDefaults.standard.set(showHome, forKey: Keys.showHome) }
    }

    @Published var showExplore: Bool {
        didSet { UserDefaults.standard.set(showExplore, forKey: Keys.showExplore) }
    }

    @Published var showSearch: Bool {
        didSet { UserDefaults.standard.set(showSearch, forKey: Keys.showSearch) }
    }

    /// 漫游板块。和其他板块一样可以在设置里关掉；全关时底栏退回「我的」。
    @Published var showFM: Bool {
        didSet { UserDefaults.standard.set(showFM, forKey: Keys.showFM) }
    }

    @Published var showLibrary: Bool {
        didSet { UserDefaults.standard.set(showLibrary, forKey: Keys.showLibrary) }
    }

    /// 「我喜欢的音乐」是否也算进「创建的歌单」（默认不算，与安卓端一致）。
    @Published var showLikedInCreated: Bool {
        didSet { UserDefaults.standard.set(showLikedInCreated, forKey: Keys.showLikedInCreated) }
    }

    var homeSectionVisibility: [Bool] { [showHome, showExplore, showFM, showSearch, showLibrary] }
    var onlyLibrarySection: Bool { !homeSectionVisibility.contains(true) }
    /// 其它四个板块是否全关。「我的」只有在它们全关时才允许关闭。
    var otherSectionsAllOff: Bool { !showHome && !showExplore && !showFM && !showSearch }
    var anySectionEnabled: Bool { showHome || showExplore || showFM || showSearch || showLibrary }

    @Published var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    #if os(iOS)
    // iOS 只保留沉浸布局，旧模式键会在启动时清除。
    let nowPlayingMode: NowPlayingMode = .immersive
    let landscapeNowPlayingStyle: LandscapeNowPlayingStyle = .immersive
    #else
    @Published var nowPlayingMode: NowPlayingMode {
        didSet { UserDefaults.standard.set(nowPlayingMode.rawValue, forKey: Keys.nowPlayingMode) }
    }

    @Published var landscapeNowPlayingStyle: LandscapeNowPlayingStyle {
        didSet {
            UserDefaults.standard.set(
                landscapeNowPlayingStyle.rawValue, forKey: Keys.landscapeNowPlayingStyle
            )
        }
    }

    #endif

    @Published var openAlbumOnArtworkClick: Bool {
        didSet { UserDefaults.standard.set(openAlbumOnArtworkClick, forKey: Keys.openAlbumOnArtworkClick) }
    }

    @Published var showLyricsTranslation: Bool {
        didSet { UserDefaults.standard.set(showLyricsTranslation, forKey: Keys.showTranslation) }
    }

    /// Check for updates on launch. When off, no update sheet appears
    /// automatically; the user can still check manually (#42).
    /// Reading shown for Japanese lyrics: a romaji line above, furigana over
    /// the kanji, or nothing.
    @Published var lyricsAnnotation: LyricsAnnotation {
        didSet { UserDefaults.standard.set(lyricsAnnotation.rawValue, forKey: Keys.annotation) }
    }

    /// Karaoke-style word-by-word highlighting: the service's own timing when the
    /// song has verbatim (yrc) lyrics, else the line's time spread across its
    /// characters.
    @Published var verbatimLyrics: Bool {
        didSet { UserDefaults.standard.set(verbatimLyrics, forKey: Keys.verbatimLyrics) }
    }

    #if os(macOS)
    /// Resolve gray tracks from third-party sources (unblock-style).
    @Published var enableUnblock: Bool {
        didSet { UserDefaults.standard.set(enableUnblock, forKey: Keys.unblock) }
    }

    /// Built-in third-party sources eligible for gray-track resolution.
    @Published var enabledAudioSourceIDs: Set<AudioSourceID> {
        didSet {
            UserDefaults.standard.set(
                enabledAudioSourceIDs.map(\.rawValue).sorted(),
                forKey: Keys.unblockSources
            )
        }
    }

    var canResolveUnblockedTracks: Bool {
        enableUnblock && !enabledAudioSourceIDs.isEmpty
    }
    #else
    var canResolveUnblockedTracks: Bool { false }
    #endif

    /// Floating desktop lyrics window (LyricsX-style).
    @Published var showDesktopLyrics: Bool {
        didSet { UserDefaults.standard.set(showDesktopLyrics, forKey: Keys.desktopLyrics) }
    }
    #if os(macOS)

    /// The AutoMix master switch. Off means no per-track analysis at all, and
    /// every sub-setting below is inert. Opt-in: AutoMix costs CPU (analysis),
    /// sometimes network (the order's candidates) and sometimes GPU (stems),
    /// so it does not turn itself on. macOS-only for now (spec §7).
    @Published var automixEnabled: Bool {
        didSet { UserDefaults.standard.set(automixEnabled, forKey: Keys.automix) }
    }

    /// Beat-matched / crossfaded hand-overs between queue tracks. Off still
    /// gives gapless playback, and off is *only* a statement about the seam:
    /// analysis still runs when another sub-setting below wants it.
    @Published var automixTransitionsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(automixTransitionsEnabled,
                                      forKey: Keys.automixTransitions)
        }
    }

    /// The `.autoMix` queue order — reorder the queue by how well the seams
    /// come out. It scores candidates, which means downloading tracks the
    /// listener has not asked for yet, so it is off by default even under an
    /// AutoMix that is on.
    @Published var automixOrderEnabled: Bool {
        didSet { UserDefaults.standard.set(automixOrderEnabled, forKey: Keys.automixOrder) }
    }

    /// Let a hand-over separate stems on the GPU. Real money in heat and
    /// battery, and it needs a model on disk, so it is opt-in on top of
    /// opt-in; without it every gesture plays its whole-mix form.
    @Published var automixStemsEnabled: Bool {
        didSet { UserDefaults.standard.set(automixStemsEnabled, forKey: Keys.automixStems) }
    }

    /// Even out mastering loudness differences between songs, so the next
    /// track does not arrive several dB louder. Needs AutoMix's per-track
    /// analysis, so it is inert while AutoMix is off.
    @Published var loudnessCompensationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(loudnessCompensationEnabled,
                                      forKey: Keys.loudnessCompensation)
        }
    }

    /// Audio cache LRU limit in bytes; 0 = unlimited. AudioCache reads the
    /// same defaults key at startup and receives changes from here.
    @Published var audioCacheLimit: Int64 {
        didSet {
            UserDefaults.standard.set(audioCacheLimit, forKey: Keys.audioCacheLimit)
            Task { await EngineAudioCache.shared.setLimitBytes(audioCacheLimit) }
        }
    }

    /// CoreAudio UID of the chosen output device; "" follows the system
    /// default. UID rather than the numeric AudioDeviceID, which is not
    /// stable across launches. Written by `AudioOutputController`.
    @Published var outputDeviceUID: String {
        didSet { UserDefaults.standard.set(outputDeviceUID, forKey: Keys.outputDevice) }
    }
    #endif

    /// Lock the desktop-lyrics capsule to the horizontal centre of the screen
    /// instead of the free-drag position (#48).
    @Published var desktopLyricsCentered: Bool {
        didSet { UserDefaults.standard.set(desktopLyricsCentered, forKey: Keys.desktopLyricsCentered) }
    }

    static let mainWindowAmbientBackgroundIntensityRange = 0.5...1.5

    #if os(macOS)
    /// Default song-cache ceiling, shared with `AudioCache` so the two cannot
    /// disagree about what "unset" means.
    nonisolated static let defaultAudioCacheLimit: Int64 = 2_147_483_648  // 2 GB
    #endif

    /// Artwork-tinted overlay on the main app interface.
    @Published var showMainWindowAmbientBackground: Bool {
        didSet {
            UserDefaults.standard.set(
                showMainWindowAmbientBackground,
                forKey: Keys.mainWindowAmbientBackground
            )
        }
    }

    /// Multiplier applied to the main interface's artwork tint.
    @Published var mainWindowAmbientBackgroundIntensity: Double {
        didSet {
            UserDefaults.standard.set(
                mainWindowAmbientBackgroundIntensity,
                forKey: Keys.mainWindowAmbientBackgroundIntensity
            )
        }
    }

    #if os(iOS)
    @Published private var customProfileBios: [String: String] {
        didSet { UserDefaults.standard.set(customProfileBios, forKey: Keys.customProfileBios) }
    }

    func customProfileBio(for userID: Int) -> String {
        customProfileBio(forKey: String(userID))
    }

    func customProfileBio(forKey key: String) -> String {
        customProfileBios[key] ?? ""
    }

    func setCustomProfileBio(_ bio: String, for userID: Int) {
        setCustomProfileBio(bio, forKey: String(userID))
    }

    func setCustomProfileBio(_ bio: String, forKey key: String) {
        let custom = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        if custom.isEmpty {
            customProfileBios.removeValue(forKey: key)
        } else {
            customProfileBios[key] = custom
        }
    }

    func displayedProfileBio(for profile: UserProfile) -> String? {
        let custom = customProfileBio(for: profile.userId)
        return custom.isEmpty ? profile.signature : custom
    }

    func displayedMembershipProfileBio(forKey key: String, vipBadge: String) -> String {
        let custom = customProfileBio(forKey: key)
        return custom.isEmpty ? vipBadge : custom
    }

    func displayedQQProfileBio(uin: String, vipBadge: String) -> String {
        let fallback = vipBadge.isEmpty ? "普通会员" : vipBadge
        return uin.isEmpty ? fallback : displayedMembershipProfileBio(forKey: "qq:\(uin)", vipBadge: fallback)
    }

    // MARK: - Per-Account Section Management Persistence
    private var activeSectionAccountKey: String = ""
    private var isApplyingSectionSnapshot = false
    private var sectionDefaultsObserver: NSObjectProtocol?
    private static let accountSectionsKey = "settings.accountSections.v1"
    private static let lastActiveSectionAccountKey = "settings.lastActiveSectionAccountKey.v1"
    private static let sectionUserDefaultsKeys: [String] = [
        "tabOrder", "startTab", "bottomBarLyrics", "lyricBarAlignment",
        "tabBarShowsLabels", "librarySearchButton",
        "libraryOrder", "libraryShowsCreatedPlaylists", "libraryShowsCollectedPlaylists",
        "libraryShowsLiked", "libraryShowsDaily", "libraryShowsRecents", "libraryShowsRank",
        "libraryShowsCollections", "libraryShowsDownloads", "libraryShowsCloud",
        "collectionCoverStyle", "collectionCoverStyleLandscape",
        HomeFeed.hiddenSectionsKey,
    ]

    private func startObservingSectionDefaults() {
        guard sectionDefaultsObserver == nil else { return }
        sectionDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.persistActiveSectionSnapshot()
            }
        }
    }

    /// 每次用户在设置里改动任意板块配置（含 `@AppStorage("startTab")`）时，
    /// 实时同步回当前账号快照，避免不切账号直接杀 App 重启后被旧快照覆盖。
    func persistActiveSectionSnapshot() {
        guard !isApplyingSectionSnapshot, !activeSectionAccountKey.isEmpty else { return }
        let defaults = UserDefaults.standard
        var all = defaults.dictionary(forKey: Self.accountSectionsKey) as? [String: [String: Any]] ?? [:]
        let snap = currentSectionSnapshot()
        if let existing = all[activeSectionAccountKey],
           NSDictionary(dictionary: existing).isEqual(to: snap) {
            return
        }
        isApplyingSectionSnapshot = true
        defer { isApplyingSectionSnapshot = false }
        all[activeSectionAccountKey] = snap
        defaults.set(all, forKey: Self.accountSectionsKey)
    }

    private func currentSectionSnapshot() -> [String: Any] {
        let defaults = UserDefaults.standard
        var snap: [String: Any] = [
            "showHome": showHome,
            "showExplore": showExplore,
            "showFM": showFM,
            "showSearch": showSearch,
            "showLibrary": showLibrary,
            "showLikedInCreated": showLikedInCreated,
            "audioQuality": audioQuality.rawValue,
            "downloadQuality": downloadQuality.rawValue,
            "appearance": appearance.rawValue,
            "openAlbumOnArtworkClick": openAlbumOnArtworkClick,
            "showLyricsTranslation": showLyricsTranslation,
            "lyricsAnnotation": lyricsAnnotation.rawValue,
            "verbatimLyrics": verbatimLyrics,
            "showMainWindowAmbientBackground": showMainWindowAmbientBackground,
            "mainWindowAmbientBackgroundIntensity": mainWindowAmbientBackgroundIntensity,
            "soundEffectPreset": soundEffectPreset.rawValue,
        ]
        for key in Self.sectionUserDefaultsKeys {
            if let value = defaults.object(forKey: key) {
                snap[key] = value
            }
        }
        return snap
    }

    private func applySectionSnapshot(_ snap: [String: Any]) {
        isApplyingSectionSnapshot = true
        defer { isApplyingSectionSnapshot = false }
        let defaults = UserDefaults.standard
        if let v = snap["showHome"] as? Bool { showHome = v }
        if let v = snap["showExplore"] as? Bool { showExplore = v }
        if let v = snap["showFM"] as? Bool { showFM = v }
        if let v = snap["showSearch"] as? Bool { showSearch = v }
        if let v = snap["showLibrary"] as? Bool { showLibrary = v }
        if let v = snap["showLikedInCreated"] as? Bool { showLikedInCreated = v }
        if let raw = snap["audioQuality"] as? String, let v = AudioQuality(rawValue: raw) { audioQuality = v.normalized }
        if let raw = snap["downloadQuality"] as? String, let v = AudioQuality(rawValue: raw) { downloadQuality = v.normalized }
        if let raw = snap["appearance"] as? String, let v = AppAppearance(rawValue: raw) { appearance = v }
        if let v = snap["openAlbumOnArtworkClick"] as? Bool { openAlbumOnArtworkClick = v }
        if let v = snap["showLyricsTranslation"] as? Bool { showLyricsTranslation = v }
        if let raw = snap["lyricsAnnotation"] as? String, let v = LyricsAnnotation(rawValue: raw) { lyricsAnnotation = v }
        if let v = snap["verbatimLyrics"] as? Bool { verbatimLyrics = v }
        if let v = snap["showMainWindowAmbientBackground"] as? Bool { showMainWindowAmbientBackground = v }
        if let v = snap["mainWindowAmbientBackgroundIntensity"] as? Double { mainWindowAmbientBackgroundIntensity = v }
        if let raw = snap["soundEffectPreset"] as? String, let v = SoundEffectPreset(rawValue: raw) { soundEffectPreset = v }
        for key in Self.sectionUserDefaultsKeys {
            if let value = snap[key] {
                defaults.set(value, forKey: key)
            }
        }
    }

    private func defaultSectionSnapshot() -> [String: Any] {
        [
            "showHome": true,
            "showExplore": true,
            "showFM": true,
            "showSearch": false,
            "showLibrary": true,
            "showLikedInCreated": false,
            "tabOrder": "home,explore,fm,search,library",
            "startTab": "library",
            "libraryOrder": "liked,daily,recents,collections,downloads,cloud,rank",
            "libraryShowsCreatedPlaylists": true,
            "libraryShowsCollectedPlaylists": true,
            "libraryShowsLiked": true,
            "libraryShowsDaily": true,
            "libraryShowsRecents": true,
            "libraryShowsRank": true,
            "libraryShowsCollections": true,
            "libraryShowsDownloads": true,
            "libraryShowsCloud": true,
            HomeFeed.hiddenSectionsKey: "",
        ]
    }

    func syncSectionSettings(forAccountKey nextKey: String?) {
        let target = nextKey ?? ""
        guard target != activeSectionAccountKey else { return }
        let defaults = UserDefaults.standard
        var all = defaults.dictionary(forKey: Self.accountSectionsKey) as? [String: [String: Any]] ?? [:]
        let previous = activeSectionAccountKey
        let lastPersisted = defaults.string(forKey: Self.lastActiveSectionAccountKey) ?? ""
        if !previous.isEmpty {
            all[previous] = currentSectionSnapshot()
        }
        activeSectionAccountKey = target
        if !target.isEmpty {
            // 同一账号冷启动（或首次升级记录前）：当前 UserDefaults 本身就是该账号的最新设置，
            // 不能拿旧快照反向覆盖回去，而是把当前状态同步进快照。
            let isColdStartSameAccount = previous.isEmpty && (lastPersisted.isEmpty || lastPersisted == target)
            if isColdStartSameAccount {
                all[target] = currentSectionSnapshot()
            } else if let saved = all[target] {
                applySectionSnapshot(saved)
            } else {
                let crossPlatform = !previous.isEmpty && previous.prefix(3) != target.prefix(3)
                let initial = crossPlatform ? defaultSectionSnapshot() : currentSectionSnapshot()
                if crossPlatform { applySectionSnapshot(initial) }
                all[target] = initial
            }
        }
        isApplyingSectionSnapshot = true
        defer { isApplyingSectionSnapshot = false }
        defaults.set(all, forKey: Self.accountSectionsKey)
        if !target.isEmpty {
            defaults.set(target, forKey: Self.lastActiveSectionAccountKey)
        }
    }

    @Published var soundEffectPreset: SoundEffectPreset {
        didSet {
            UserDefaults.standard.set(soundEffectPreset.rawValue, forKey: Keys.soundEffectPreset)
            publishSoundEffectParameters()
        }
    }

    @Published private(set) var customEqualizerGains: [Float] {
        didSet {
            let normalized = EqualizerConfiguration(gains: customEqualizerGains).gains
            guard normalized == customEqualizerGains else {
                customEqualizerGains = normalized
                return
            }
            UserDefaults.standard.set(
                normalized.map(Double.init), forKey: Keys.customEqualizerGains)
            if soundEffectPreset == .custom { publishSoundEffectParameters() }
        }
    }

    var customEqualizerConfiguration: EqualizerConfiguration {
        EqualizerConfiguration(gains: customEqualizerGains)
    }

    var isCustomEqualizerEnabled: Bool {
        soundEffectPreset == .custom
    }

    func selectSoundEffect(_ preset: SoundEffectPreset) {
        soundEffectPreset = preset
    }

    func setCustomEqualizerEnabled(_ isEnabled: Bool) {
        if isEnabled {
            soundEffectPreset = .custom
        } else if soundEffectPreset == .custom {
            soundEffectPreset = .original
        }
    }

    func updateCustomEqualizerGain(at index: Int, to value: Float) {
        guard customEqualizerGains.indices.contains(index) else { return }
        var gains = customEqualizerGains
        gains[index] = min(
            max(value, EqualizerConfiguration.gainRange.lowerBound),
            EqualizerConfiguration.gainRange.upperBound)
        customEqualizerGains = gains
        if soundEffectPreset != .custom { soundEffectPreset = .custom }
    }

    func resetCustomEqualizer() {
        customEqualizerGains = EqualizerConfiguration.flat.gains
        if soundEffectPreset != .custom { soundEffectPreset = .custom }
    }

    private func publishSoundEffectParameters() {
        SoundEffectParameterStore.publish(SoundEffectParameters(
            preset: soundEffectPreset,
            custom: customEqualizerConfiguration))
    }
    #endif

    private init() {
        let defaults = UserDefaults.standard
        // 音质可选（七档）；旧键里存的 higher 归到极高。
        audioQuality = AudioQuality(rawValue: defaults.string(forKey: Keys.quality) ?? "")?.normalized ?? .exhigh
        downloadQuality = AudioQuality(rawValue: defaults.string(forKey: Keys.downloadQuality) ?? "")?.normalized ?? .exhigh
        enableAudioCache = defaults.object(forKey: Keys.enableAudioCache) as? Bool ?? true
        // A size somebody chose stays chosen; the untouched default becomes automatic.
        audioCacheAutomatic = defaults.object(forKey: Keys.audioCacheAutomatic) as? Bool
            ?? (defaults.object(forKey: Keys.audioCacheSizeMB) as? Int).map { $0 == AudioCache.defaultMaximumSizeMB } ?? true
        let storedAudioCacheSizeMB = defaults.object(forKey: Keys.audioCacheSizeMB) as? Int
            ?? AudioCache.defaultMaximumSizeMB
        let normalizedAudioCacheSizeMB = Self.normalizedAudioCacheSizeMB(storedAudioCacheSizeMB)
        audioCacheSizeMB = normalizedAudioCacheSizeMB
        defaults.set(normalizedAudioCacheSizeMB, forKey: Keys.audioCacheSizeMB)
        // 先读到局部变量再赋值：`init` 里所有存储属性初始化完成之前不能读 self。
        let vHome = defaults.object(forKey: Keys.showHome) as? Bool ?? true
        let vFM = defaults.object(forKey: Keys.showFM) as? Bool ?? true
        let vLibrary = defaults.object(forKey: Keys.showLibrary) as? Bool ?? true
        let vExplore = defaults.object(forKey: Keys.showExplore) as? Bool ?? true
        showHome = vHome
        showFM = vFM
        showLibrary = vLibrary
        showExplore = vExplore
        // 搜索板块默认关闭：老版本默认是开且从未写过这个键，迁移一次；
        // 用户此前手动开过的（键已存在）保持不动。
        if defaults.object(forKey: Keys.searchOffMigrated) == nil {
            defaults.set(false, forKey: Keys.showSearch)
            defaults.set(true, forKey: Keys.searchOffMigrated)
        }
        let vSearch = defaults.object(forKey: Keys.showSearch) as? Bool ?? false
        showSearch = vSearch
        // 新默认：竖屏「渐变封面柔和」、横屏「渐变封面流光」。
        // 老安装这两个键已有值（多为 classic），只改默认值不会生效，这里一次性摆正；
        // 各账号的板块快照里也存着这两项，一并改写，否则切账号会被旧快照覆盖回去。
        // 回滚：删掉 settings.coverStyleGradientMigrated 再在设置里手动选回经典封面。
        if defaults.object(forKey: Keys.coverStyleGradientMigrated) == nil {
            defaults.set("gradient", forKey: "collectionCoverStyle")
            defaults.set("gradientFlow", forKey: "collectionCoverStyleLandscape")
            if var all = defaults.dictionary(forKey: Self.accountSectionsKey) as? [String: [String: Any]] {
                var changed = false
                for (key, var snap) in all {
                    if snap["collectionCoverStyle"] != nil || snap["collectionCoverStyleLandscape"] != nil {
                        snap["collectionCoverStyle"] = "gradient"
                        snap["collectionCoverStyleLandscape"] = "gradientFlow"
                        all[key] = snap
                        changed = true
                    }
                }
                if changed { defaults.set(all, forKey: Self.accountSectionsKey) }
            }
            defaults.set(true, forKey: Keys.coverStyleGradientMigrated)
        }
        // 新默认排布：推荐 · 精选 · 漫游 · 搜索 · 我的。老安装的键已经写过，
        // 只改默认值不会生效，所以这里一次性把顺序和「精选」摆正。
        if defaults.object(forKey: Keys.sectionLayoutMigrated) == nil {
            defaults.set("home,explore,fm,search,library", forKey: "tabOrder")
            defaults.set(true, forKey: Keys.showExplore)
            showExplore = true
            defaults.set(true, forKey: Keys.sectionLayoutMigrated)
        }
        // 一次性迁移默认板块顺序（仅替换未改动的旧默认值，不动用户自定义排序；
        // 回滚只需删除 sectionOrderV2Migrated 或在设置中手动调整）。
        if defaults.object(forKey: Keys.sectionOrderV2Migrated) == nil {
            let newTabOrder = "home,explore,fm,search,library"
            let oldTabOrder = "home,explore,library,search"
            let newLibraryOrder = "liked,daily,recents,collections,downloads,cloud,rank"
            let oldLibraryOrder = "liked,daily,recents,rank,collections,downloads,cloud"
            if let curTab = defaults.string(forKey: "tabOrder"), curTab == oldTabOrder {
                defaults.set(newTabOrder, forKey: "tabOrder")
            } else if defaults.object(forKey: "tabOrder") == nil {
                defaults.set(newTabOrder, forKey: "tabOrder")
            }
            if let curLib = defaults.string(forKey: "libraryOrder"), curLib == oldLibraryOrder {
                defaults.set(newLibraryOrder, forKey: "libraryOrder")
            } else if defaults.object(forKey: "libraryOrder") == nil {
                defaults.set(newLibraryOrder, forKey: "libraryOrder")
            }
            if var all = defaults.dictionary(forKey: Self.accountSectionsKey) as? [String: [String: Any]] {
                var changed = false
                for (k, var snap) in all {
                    if (snap["tabOrder"] as? String) == oldTabOrder {
                        snap["tabOrder"] = newTabOrder
                        changed = true
                    }
                    if (snap["libraryOrder"] as? String) == oldLibraryOrder {
                        snap["libraryOrder"] = newLibraryOrder
                        changed = true
                    }
                    all[k] = snap
                }
                if changed { defaults.set(all, forKey: Self.accountSectionsKey) }
            }
            defaults.set(true, forKey: Keys.sectionOrderV2Migrated)
        }
        // 「我的」是兜底板块：只要还有别的板块开着，它就必须是开的（老数据里可能存成非法组合）。
        if !vLibrary && (vHome || vExplore || vFM || vSearch) { showLibrary = true }
        if defaults.object(forKey: Keys.showLikedInCreatedMigrated) == nil {
            defaults.set(false, forKey: Keys.showLikedInCreated)
            defaults.set(true, forKey: Keys.showLikedInCreatedMigrated)
        }
        showLikedInCreated = defaults.object(forKey: Keys.showLikedInCreated) as? Bool ?? false
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init) ?? .auto
        #if os(macOS)
        nowPlayingMode = defaults.string(forKey: Keys.nowPlayingMode).flatMap(NowPlayingMode.init) ?? .immersive
        landscapeNowPlayingStyle = defaults.string(forKey: Keys.landscapeNowPlayingStyle)
            .flatMap(LandscapeNowPlayingStyle.init) ?? .classic
        #else
        // 删除旧键本身就是一次性迁移：不存在时不写入。
        for key in [Keys.nowPlayingMode, Keys.landscapeNowPlayingStyle] where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
        #endif
        openAlbumOnArtworkClick = defaults.object(forKey: Keys.openAlbumOnArtworkClick) as? Bool ?? true
        showLyricsTranslation = defaults.object(forKey: Keys.showTranslation) as? Bool ?? true
        // Carry over the old on/off romaji toggle for anyone who had it on.
        lyricsAnnotation = defaults.string(forKey: Keys.annotation).flatMap(LyricsAnnotation.init)
            ?? (defaults.bool(forKey: Keys.showRomaji) ? .romaji : .off)
        verbatimLyrics = defaults.object(forKey: Keys.verbatimLyrics) as? Bool ?? true
        #if os(macOS)
        enableUnblock = defaults.object(forKey: Keys.unblock) as? Bool ?? true
        if let rawSourceIDs = defaults.stringArray(forKey: Keys.unblockSources) {
            enabledAudioSourceIDs = Set(rawSourceIDs.compactMap(AudioSourceID.init))
        } else {
            enabledAudioSourceIDs = Set(AudioSourceID.allCases)
        }
        #endif
        showDesktopLyrics = defaults.object(forKey: Keys.desktopLyrics) as? Bool ?? false
        #if os(macOS)
        automixEnabled = defaults.object(forKey: Keys.automix) as? Bool ?? false
        automixTransitionsEnabled =
            defaults.object(forKey: Keys.automixTransitions) as? Bool ?? true
        automixOrderEnabled = defaults.object(forKey: Keys.automixOrder) as? Bool ?? false
        automixStemsEnabled = defaults.object(forKey: Keys.automixStems) as? Bool ?? false
        loudnessCompensationEnabled =
            defaults.object(forKey: Keys.loudnessCompensation) as? Bool ?? true
        audioCacheLimit = (defaults.object(forKey: Keys.audioCacheLimit) as? Int64)
            ?? Self.defaultAudioCacheLimit
        outputDeviceUID = defaults.string(forKey: Keys.outputDevice) ?? ""
        #endif
        desktopLyricsCentered = defaults.object(forKey: Keys.desktopLyricsCentered) as? Bool ?? false
        // 主界面环境色默认关闭；老版本默认开启，这里做一次迁移把它关掉。
        if defaults.object(forKey: Keys.mainWindowAmbientBackgroundOffMigrated) == nil {
            defaults.set(false, forKey: Keys.mainWindowAmbientBackground)
            defaults.set(true, forKey: Keys.mainWindowAmbientBackgroundOffMigrated)
        }
        showMainWindowAmbientBackground = defaults.object(
            forKey: Keys.mainWindowAmbientBackground
        ) as? Bool ?? false
        let storedAmbientBackgroundIntensity = defaults.object(
            forKey: Keys.mainWindowAmbientBackgroundIntensity
        ) as? Double ?? 1
        mainWindowAmbientBackgroundIntensity = min(
            max(storedAmbientBackgroundIntensity, Self.mainWindowAmbientBackgroundIntensityRange.lowerBound),
            Self.mainWindowAmbientBackgroundIntensityRange.upperBound
        )
        #if os(iOS)
        customProfileBios = defaults.dictionary(forKey: Keys.customProfileBios) as? [String: String] ?? [:]
        soundEffectPreset = SoundEffectPreferences.preset(
            from: defaults, key: Keys.soundEffectPreset)
        customEqualizerGains = SoundEffectPreferences.customConfiguration(
            from: defaults, key: Keys.customEqualizerGains).gains
        publishSoundEffectParameters()
        startObservingSectionDefaults()
        #endif
    }
}


#if os(iOS)
struct SavedPlaybackAccount {
    let platform: ProviderSongSource
    let id: String
    var isMember: Bool?
    let credentials: [String: String]
    var key: String { platform.rawValue + ":" + id }

    static func memberBadge(_ value: String) -> Bool {
        let badge = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !badge.isEmpty && !["非会员", "普通会员", "会员状态未知"].contains(badge)
    }
}

@MainActor
final class PlaybackSources: ObservableObject {
    enum Mode: String, CaseIterable {
        case automatic, official, accounts, imported

        var title: String {
            switch self {
            case .automatic: "自动"
            case .official: "官方"
            case .accounts: "其他已登录平台"
            case .imported: "第三方音源"
            }
        }
        var allowsOfficial: Bool { self == .automatic || self == .official }
        var allowsAccounts: Bool { self == .automatic || self == .accounts }
        var allowsImported: Bool { self == .automatic || self == .imported }
    }
    static let shared = PlaybackSources()
    struct Song: Codable {
        let title: String
        let artist: String
        let url: String
    }
    struct Manifest: Codable {
        let name: String
        let tracks: [Song]
    }
    struct Entry: Codable, Identifiable {
        var id = UUID()
        var enabled = true
        let manifest: Manifest
    }

    static let modeKey = "playbackSourceSelection.v2"
    private let storageKey = "playbackSourceManifests"
    @Published private(set) var entries: [Entry] = []
    var mode: Mode { Mode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .automatic }

    func savedAccounts(excluding platform: ProviderSongSource) -> [SavedPlaybackAccount] {
        (AccountStore.shared.savedPlaybackAccounts() + QQMusicAuth.shared.savedPlaybackAccounts() +
            ExtraPlatformAuthStore.shared.savedPlaybackAccounts())
            .filter { $0.platform != platform }
    }

    func rankedAccounts(excluding platform: ProviderSongSource) async -> [SavedPlaybackAccount] {
        var accounts = savedAccounts(excluding: platform)
        for index in accounts.indices where accounts[index].platform == .netease && accounts[index].isMember == nil {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 6
            let client = MusicClient(configuration: configuration, persistsCookies: false)
            client.setCookies(accounts[index].credentials)
            if let fresh = try? await MusicAPI.userAccount(using: client), String(fresh.userId) == accounts[index].id {
                accounts[index].isMember = fresh.vipType > 0
            }
        }
        return accounts.sorted { $0.isMember == true && $1.isMember != true }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) { entries = saved }
    }

    func add(_ data: Data) throws {
        guard data.count <= 128 * 1024, entries.count < 20,
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              Self.validText(manifest.name, limit: 80), (1...200).contains(manifest.tracks.count),
              manifest.tracks.allSatisfy({ Self.validText($0.title, limit: 250) &&
                  Self.validText($0.artist, limit: 250) && Self.mediaURL($0.url) != nil }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        entries.append(Entry(manifest: manifest))
        save()
    }

    func toggle(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].enabled.toggle()
        save()
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: storageKey) }
    }

    private static func validText(_ value: String, limit: Int) -> Bool {
        value.utf8.count <= limit * 4 && value.count <= limit && !key(value).isEmpty
    }

    static func key(_ str: String) -> String {
        str.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ").lowercased()
    }

    static func mediaURL(_ value: String) -> URL? {
        guard value.utf8.count <= 2048, let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, parts.fragment == nil,
              let host = parts.host?.lowercased(), host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$"#, options: .regularExpression) != nil,
              !host.hasSuffix(".local"), !host.hasSuffix(".internal"), !host.hasSuffix(".localhost") else { return nil }
        return parts.url
    }

    func importedURL(for track: Track, excluding tried: Set<String>) -> URL? {
        guard !track.artistNames.isEmpty else { return nil }
        return entries.lazy.filter(\.enabled).flatMap { $0.manifest.tracks }
            .filter { Self.key($0.title) == Self.key(track.name) && Self.key($0.artist) == Self.key(track.artistNames) }
            .compactMap { Self.mediaURL($0.url) }.first { !tried.contains($0.absoluteString) }
    }

    static func matches(_ original: Track, _ candidate: Track) -> Bool {
        !candidate.noCopyright && matches(original, title: candidate.name, artist: candidate.artistNames,
                                          durationMS: Double(candidate.durationMS))
    }

    static func matches(_ original: Track, title: String, artist: String, durationMS: Double) -> Bool {
        !original.isCloud && !key(original.artistNames).isEmpty &&
            key(original.name) == key(title) && key(original.artistNames) == key(artist) &&
            original.durationMS > 0 && durationMS > 0 && abs(Double(original.durationMS) - durationMS) <= 3_000
    }
}
#endif
