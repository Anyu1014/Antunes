import Combine
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Antunes 独立插件管理器（与自定义音源完全独立）。
/// 负责插件持久化安装、启用/禁用、沙箱生命周期管理、汇总声明式主题与 UI 插槽（关于页硬编码锁定）。
@MainActor
final class AntunesPluginManager: ObservableObject {
    static let shared = AntunesPluginManager()

    @Published private(set) var plugins: [InstalledAntunesPlugin] = []
    @Published private(set) var activeTheme: AntunesPluginThemeSpec?
    @Published private(set) var slotCards: [AntunesPluginSlotCard] = []
    @Published private(set) var libraryRows: [AntunesPluginLibraryRow] = []
    @Published private(set) var topActions: [AntunesPluginTopAction] = []
    @Published private(set) var navItems: [AntunesPluginNavItem] = []
    @Published private(set) var menuActions: [AntunesPluginMenuAction] = []
    @Published private(set) var playerActions: [AntunesPluginPlayerAction] = []
    @Published private(set) var playerStyles: [AntunesPluginPlayerStyle] = []
    @Published private(set) var libraryStyles: [AntunesPluginLibraryStyle] = []
    @Published private(set) var mediaProviders: [AntunesPluginMediaProvider] = []
    @Published var activeModal: AntunesPluginModalSpec?
    @Published private(set) var logsByPlugin: [String: [AntunesPluginLogEntry]] = [:]

    private var runtimes: [String: AntunesPluginRuntime] = [:]
    private var themeByPlugin: [String: AntunesPluginThemeSpec] = [:]
    private var cardsByPlugin: [String: [AntunesPluginSlotCard]] = [:]
    private var libraryRowsByPlugin: [String: [AntunesPluginLibraryRow]] = [:]
    private var topActionsByPlugin: [String: [AntunesPluginTopAction]] = [:]
    private var navItemsByPlugin: [String: [AntunesPluginNavItem]] = [:]
    private var menuActionsByPlugin: [String: [AntunesPluginMenuAction]] = [:]
    private var playerActionsByPlugin: [String: [AntunesPluginPlayerAction]] = [:]
    private var playerStylesByPlugin: [String: [AntunesPluginPlayerStyle]] = [:]
    private var libraryStylesByPlugin: [String: [AntunesPluginLibraryStyle]] = [:]
    private var providersByPlugin: [String: [AntunesPluginMediaProvider]] = [:]
    private var eventCancellables: Set<AnyCancellable> = []

    private static let readableSettingsKeys: Set<String> = [
        "appLanguage", "appearance", "libraryLayoutStyle", "homeFeedGrouping",
        "tabBarShowsLabels", "startTab", "audioQualityWifi", "audioQualityCellular",
        "downloadQuality", "lyricsScale", "lyricsAlignment", "collectionCoverStyle"
    ]
    private static let writableSettingsKeys: Set<String> = [
        "libraryLayoutStyle", "homeFeedGrouping", "tabBarShowsLabels",
        "startTab", "collectionCoverStyle", "collectionCoverStyleLandscape"
    ]

    private let rootDir: URL
    private let registryURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        rootDir = base.appendingPathComponent("AntunesPlugins", isDirectory: true)
        registryURL = rootDir.appendingPathComponent("registry.json")
        try? FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        loadRegistry()
        observeHostEvents()
        Task { await bootEnabledPlugins() }
    }

    private func observeHostEvents() {
        PlayerService.shared.$currentTrack
            .removeDuplicates(by: { $0?.id == $1?.id })
            .sink { [weak self] track in
                guard let self else { return }
                let payload: [String: Any] = [
                    "id": track.map { String($0.id) } ?? "",
                    "name": track?.name ?? "",
                    "artist": track?.artistNames ?? "",
                    "album": track?.album.name ?? "",
                    "durationMs": track?.durationMS ?? 0,
                ]
                self.broadcastEvent("trackChange", payload: payload)
            }
            .store(in: &eventCancellables)

        PlayerService.shared.$isPlaying
            .removeDuplicates()
            .sink { [weak self] playing in
                self?.broadcastEvent("playStateChange", payload: ["playing": playing])
            }
            .store(in: &eventCancellables)
    }

    func broadcastEvent(_ name: String, payload: [String: Any]) {
        guard !runtimes.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        for rt in runtimes.values {
            rt.emitEvent(name: name, payloadJSON: json)
        }
    }

    func playerStyle(for id: String) -> AntunesPluginPlayerStyle? {
        playerStyles.first(where: { $0.id == id })
    }

    func libraryStyle(for id: String) -> AntunesPluginLibraryStyle? {
        libraryStyles.first(where: { $0.id == id })
    }

    func cards(for slot: AntunesPluginSlotTarget) -> [AntunesPluginSlotCard] {
        slotCards.filter { $0.slot == slot }
    }

    func logs(for pluginId: String) -> [AntunesPluginLogEntry] {
        logsByPlugin[pluginId] ?? []
    }

    func clearLogs(for pluginId: String) {
        logsByPlugin[pluginId] = []
    }

    // MARK: - Install / Remove / Toggle

    @discardableResult
    func install(packageData: Data, sourceURL: String? = nil, enableImmediately: Bool = true) async throws -> InstalledAntunesPlugin {
        let unpacked = try AntunesPluginPackageReader.unpack(data: packageData)
        let id = unpacked.manifest.id
        let dir = pluginDirectory(for: id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scriptURL = dir.appendingPathComponent("index.js")
        try unpacked.script.write(to: scriptURL, atomically: true, encoding: .utf8)

        stopRuntime(for: id)
        let record = InstalledAntunesPlugin(
            manifest: unpacked.manifest,
            sha256: unpacked.sha256,
            enabled: enableImmediately,
            installedAt: Date(),
            sourceURL: sourceURL,
            lastError: nil
        )
        if let idx = plugins.firstIndex(where: { $0.id == id }) {
            plugins[idx] = record
        } else {
            plugins.append(record)
        }
        saveRegistry()

        if enableImmediately {
            await startRuntime(for: id)
        }
        return plugins.first(where: { $0.id == id }) ?? record
    }

    @discardableResult
    func install(fromURLString raw: String) async throws -> InstalledAntunesPlugin {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            throw AntunesPluginError.invalidPackage("请输入有效的 http / https 插件链接")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw AntunesPluginError.invalidPackage("下载插件失败（HTTP \(status)）")
        }
        return try await install(packageData: data, sourceURL: trimmed, enableImmediately: true)
    }

    func setEnabled(_ enabled: Bool, for pluginId: String) async {
        guard let idx = plugins.firstIndex(where: { $0.id == pluginId }) else { return }
        plugins[idx].enabled = enabled
        plugins[idx].lastError = nil
        saveRegistry()
        if enabled {
            await startRuntime(for: pluginId)
        } else {
            stopRuntime(for: pluginId)
        }
    }

    func uninstall(_ pluginId: String) {
        stopRuntime(for: pluginId)
        plugins.removeAll { $0.id == pluginId }
        logsByPlugin.removeValue(forKey: pluginId)
        try? FileManager.default.removeItem(at: pluginDirectory(for: pluginId))
        saveRegistry()
    }

    func triggerAction(pluginId: String, actionId: String) async {
        guard let runtime = runtimes[pluginId] else {
            ToastCenter.shared.show("插件未运行")
            return
        }
        do {
            if let reply = try await runtime.invokeAction(actionId: actionId), !reply.isEmpty {
                ToastCenter.shared.show(reply)
            }
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }

    // MARK: - Runtime Lifecycle

    private func bootEnabledPlugins() async {
        for plugin in plugins where plugin.enabled {
            await startRuntime(for: plugin.id)
        }
    }

    private func startRuntime(for pluginId: String) async {
        guard let idx = plugins.firstIndex(where: { $0.id == pluginId }) else { return }
        let plugin = plugins[idx]
        let dir = pluginDirectory(for: pluginId)
        let scriptURL = dir.appendingPathComponent("index.js")
        guard let script = try? String(contentsOf: scriptURL, encoding: .utf8) else {
            plugins[idx].lastError = "缺少插件脚本 index.js"
            saveRegistry()
            return
        }
        stopRuntime(for: pluginId)
        let runtime = AntunesPluginRuntime(manifest: plugin.manifest, pluginDir: dir)
        runtime.onLog = { [weak self] entry in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.logsByPlugin[pluginId] ?? []
                list.append(entry)
                if list.count > 100 { list.removeFirst(list.count - 100) }
                self.logsByPlugin[pluginId] = list
            }
        }
        runtime.onToast = { message in
            Task { @MainActor in
                ToastCenter.shared.show(message)
            }
        }
        runtime.onThemeRegistered = { [weak self] spec in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.themeByPlugin[pluginId] = spec
                self.recomputeActiveExtensions()
            }
        }
        runtime.onSlotRegistered = { [weak self] card in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.cardsByPlugin[pluginId] ?? []
                if let existing = list.firstIndex(where: { $0.id == card.id }) {
                    list[existing] = card
                } else {
                    list.append(card)
                }
                self.cardsByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onLibraryRowRegistered = { [weak self] row in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.libraryRowsByPlugin[pluginId] ?? []
                if let existing = list.firstIndex(where: { $0.id == row.id }) {
                    list[existing] = row
                } else {
                    list.append(row)
                }
                self.libraryRowsByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onTopActionRegistered = { [weak self] act in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.topActionsByPlugin[pluginId] ?? []
                if let existing = list.firstIndex(where: { $0.id == act.id }) {
                    list[existing] = act
                } else {
                    list.append(act)
                }
                self.topActionsByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onNavItemRegistered = { [weak self] item in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.navItemsByPlugin[pluginId] ?? []
                if let existing = list.firstIndex(where: { $0.id == item.id }) {
                    list[existing] = item
                } else {
                    list.append(item)
                }
                self.navItemsByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onLayoutPresetApplied = { [weak self] preset in
            Task { @MainActor [weak self] in
                self?.applyLayoutPreset(preset)
            }
        }
        runtime.onMenuActionRegistered = { [weak self] act in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.menuActionsByPlugin[pluginId] ?? []
                if let i = list.firstIndex(where: { $0.id == act.id }) { list[i] = act } else { list.append(act) }
                self.menuActionsByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onPlayerActionRegistered = { [weak self] act in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.playerActionsByPlugin[pluginId] ?? []
                if let i = list.firstIndex(where: { $0.id == act.id }) { list[i] = act } else { list.append(act) }
                self.playerActionsByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onPlayerStyleRegistered = { [weak self] style in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.playerStylesByPlugin[pluginId] ?? []
                if let i = list.firstIndex(where: { $0.id == style.id }) { list[i] = style } else { list.append(style) }
                self.playerStylesByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onLibraryStyleRegistered = { [weak self] style in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.libraryStylesByPlugin[pluginId] ?? []
                if let i = list.firstIndex(where: { $0.id == style.id }) { list[i] = style } else { list.append(style) }
                self.libraryStylesByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onShowModal = { [weak self] modal in
            Task { @MainActor [weak self] in
                self?.activeModal = modal
            }
        }
        runtime.onMediaProviderRegistered = { [weak self] provider in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var list = self.providersByPlugin[pluginId] ?? []
                if let i = list.firstIndex(where: { $0.id == provider.id }) { list[i] = provider } else { list.append(provider) }
                self.providersByPlugin[pluginId] = list
                self.recomputeActiveExtensions()
            }
        }
        runtime.onPlayerStateRequest = {
            Self.syncOnMain {
                let p = PlayerService.shared
                let t = p.currentTrack
                let dict: [String: Any] = [
                    "playing": p.isPlaying,
                    "positionMs": Int(p.progress * 1000),
                    "durationMs": Int(p.duration * 1000),
                    "queueCount": p.queue.count,
                    "track": t == nil ? NSNull() : [
                        "id": String(t!.id),
                        "name": t!.name,
                        "artist": t!.artistNames,
                        "album": t!.album.name,
                        "coverUrl": t!.album.picUrl ?? "",
                    ]
                ]
                guard let d = try? JSONSerialization.data(withJSONObject: dict),
                      let s = String(data: d, encoding: .utf8) else { return "{}" }
                return s
            }
        }
        runtime.onPlayerControlRequest = { action, value in
            Task { @MainActor in
                let p = PlayerService.shared
                switch action {
                case "play": if !p.isPlaying { p.togglePlayPause() }
                case "pause": if p.isPlaying { p.togglePlayPause() }
                case "toggle": p.togglePlayPause()
                case "next": p.next()
                case "previous": p.previous()
                case "seek": p.seek(to: max(0, value / 1000.0))
                default: break
                }
            }
            return ""
        }
        runtime.onLibrarySummaryRequest = {
            Self.syncOnMain {
                let acc = AccountStore.shared
                let dict: [String: Any] = [
                    "platform": acc.activePlatform.rawValue,
                    "loggedIn": acc.hasAuthCookie || QQMusicAuth.shared.isLoggedIn || ExtraPlatformAuthStore.shared.isLoggedIn,
                    "createdPlaylistCount": acc.createdPlaylists.count,
                    "collectedPlaylistCount": acc.subscribedPlaylists.count,
                    "localPlaylistCount": LocalPlaylistStore.shared.playlists.count,
                ]
                guard let d = try? JSONSerialization.data(withJSONObject: dict),
                      let s = String(data: d, encoding: .utf8) else { return "{}" }
                return s
            }
        }
        runtime.onLibraryWriteRequest = { op, arg in
            Task { @MainActor in
                if op == "toggleLikeCurrent", let t = PlayerService.shared.currentTrack {
                    await AccountStore.shared.toggleLike(track: t)
                } else if op == "createPlaylist", !arg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    _ = LocalPlaylistStore.shared.createPlaylist(name: arg.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            return ""
        }
        runtime.onSettingsGet = { key in
            guard Self.readableSettingsKeys.contains(key) else { return "__NULL__" }
            guard let v = UserDefaults.standard.object(forKey: key) else { return "__NULL__" }
            return String(describing: v)
        }
        runtime.onSettingsSet = { key, val in
            guard Self.writableSettingsKeys.contains(key) else { return "setting-not-writable:\(key)" }
            if key == "tabBarShowsLabels" {
                UserDefaults.standard.set(val == "true" || val == "1", forKey: key)
            } else {
                UserDefaults.standard.set(val, forKey: key)
            }
            return ""
        }
        runtime.onClipboardRead = {
            Self.syncOnMain {
                #if canImport(UIKit)
                return UIPasteboard.general.string ?? ""
                #elseif canImport(AppKit)
                return NSPasteboard.general.string(forType: .string) ?? ""
                #else
                return ""
                #endif
            }
        }
        runtime.onClipboardWrite = { text in
            Task { @MainActor in
                #if canImport(UIKit)
                UIPasteboard.general.string = text
                #elseif canImport(AppKit)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                #endif
            }
        }
        runtimes[pluginId] = runtime
        do {
            try await runtime.activate(script: script)
            if let i = plugins.firstIndex(where: { $0.id == pluginId }) {
                plugins[i].lastError = nil
                saveRegistry()
            }
        } catch {
            if let i = plugins.firstIndex(where: { $0.id == pluginId }) {
                plugins[i].lastError = error.localizedDescription
                saveRegistry()
            }
        }
    }

    private func stopRuntime(for pluginId: String) {
        runtimes.removeValue(forKey: pluginId)?.deactivate()
        themeByPlugin.removeValue(forKey: pluginId)
        cardsByPlugin.removeValue(forKey: pluginId)
        libraryRowsByPlugin.removeValue(forKey: pluginId)
        topActionsByPlugin.removeValue(forKey: pluginId)
        navItemsByPlugin.removeValue(forKey: pluginId)
        menuActionsByPlugin.removeValue(forKey: pluginId)
        playerActionsByPlugin.removeValue(forKey: pluginId)
        playerStylesByPlugin.removeValue(forKey: pluginId)
        libraryStylesByPlugin.removeValue(forKey: pluginId)
        providersByPlugin.removeValue(forKey: pluginId)
        recomputeActiveExtensions()
    }

    private nonisolated static func syncOnMain<T: Sendable>(_ work: @MainActor @Sendable () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(work)
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated(work)
        }
    }

    private func applyLayoutPreset(_ preset: AntunesPluginLayoutPreset) {
        let defaults = UserDefaults.standard
        if let style = preset.libraryLayoutStyle,
           ["list", "bigCover"].contains(style) || libraryStyles.contains(where: { $0.id == style }) {
            defaults.set(style, forKey: "libraryLayoutStyle")
        }
        if let grouping = preset.homeFeedGrouping, ["horizontal", "fullScreen", "inline"].contains(grouping) {
            defaults.set(grouping, forKey: HomeFeedGrouping.storageKey)
        }
        if let labels = preset.tabBarShowsLabels {
            defaults.set(labels, forKey: "tabBarShowsLabels")
        }
        if let start = preset.startTab, ["auto", "home", "explore", "fm", "search", "library"].contains(start) {
            defaults.set(start, forKey: "startTab")
        }
    }

    private func recomputeActiveExtensions() {
        // 按插件启用列表顺序取最后一个注册主题的插件作为当前激活主题。
        var resolvedTheme: AntunesPluginThemeSpec?
        var resolvedCards: [AntunesPluginSlotCard] = []
        var resolvedLibRows: [AntunesPluginLibraryRow] = []
        var resolvedTopActions: [AntunesPluginTopAction] = []
        var resolvedNavItems: [AntunesPluginNavItem] = []
        var resolvedMenuActions: [AntunesPluginMenuAction] = []
        var resolvedPlayerActions: [AntunesPluginPlayerAction] = []
        var resolvedPlayerStyles: [AntunesPluginPlayerStyle] = []
        var resolvedLibraryStyles: [AntunesPluginLibraryStyle] = []
        var resolvedProviders: [AntunesPluginMediaProvider] = []
        for plugin in plugins where plugin.enabled {
            if let t = themeByPlugin[plugin.id] { resolvedTheme = t }
            if let c = cardsByPlugin[plugin.id] { resolvedCards.append(contentsOf: c) }
            if let r = libraryRowsByPlugin[plugin.id] { resolvedLibRows.append(contentsOf: r) }
            if let a = topActionsByPlugin[plugin.id] { resolvedTopActions.append(contentsOf: a) }
            if let n = navItemsByPlugin[plugin.id] { resolvedNavItems.append(contentsOf: n) }
            if let m = menuActionsByPlugin[plugin.id] { resolvedMenuActions.append(contentsOf: m) }
            if let p = playerActionsByPlugin[plugin.id] { resolvedPlayerActions.append(contentsOf: p) }
            if let ps = playerStylesByPlugin[plugin.id] { resolvedPlayerStyles.append(contentsOf: ps) }
            if let ls = libraryStylesByPlugin[plugin.id] { resolvedLibraryStyles.append(contentsOf: ls) }
            if let pr = providersByPlugin[plugin.id] { resolvedProviders.append(contentsOf: pr) }
        }
        activeTheme = resolvedTheme
        slotCards = resolvedCards
        libraryRows = resolvedLibRows
        topActions = resolvedTopActions
        navItems = resolvedNavItems
        menuActions = resolvedMenuActions
        playerActions = resolvedPlayerActions
        playerStyles = resolvedPlayerStyles
        libraryStyles = resolvedLibraryStyles
        mediaProviders = resolvedProviders
        Theme.pluginThemeOverride = resolvedTheme
        // 若当前选中的是某个插件播放器且该插件已停用/卸载，自动安全回退到默认风格。
        let currentStyle = SettingsManager.shared.playerStyleID
        if currentStyle.hasPrefix("plugin.") && !resolvedPlayerStyles.contains(where: { $0.id == currentStyle }) {
            SettingsManager.shared.playerStyleID = "default"
        }
        // 若当前选中的是某个插件主页风格且该插件已停用/卸载，自动安全回退到默认列表主页。
        let currentLibraryStyle = UserDefaults.standard.string(forKey: "libraryLayoutStyle") ?? "list"
        if currentLibraryStyle.hasPrefix("plugin.") && !resolvedLibraryStyles.contains(where: { $0.id == currentLibraryStyle }) {
            UserDefaults.standard.set("list", forKey: "libraryLayoutStyle")
        }
    }

    private func pluginDirectory(for id: String) -> URL {
        rootDir.appendingPathComponent(id, isDirectory: true)
    }

    private func loadRegistry() {
        guard let data = try? Data(contentsOf: registryURL),
              let list = try? JSONDecoder().decode([InstalledAntunesPlugin].self, from: data) else {
            plugins = []
            return
        }
        plugins = list
    }

    private func saveRegistry() {
        if let data = try? JSONEncoder().encode(plugins) {
            try? data.write(to: registryURL, options: .atomic)
        }
    }
}
