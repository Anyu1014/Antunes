import Foundation
import JavaScriptCore
import Security

/// 单个 Antunes 插件的独立 JavaScriptCore 沙箱运行时。
/// 负责权限校验、域名白名单、冻结 `antunes.*` 宿主 API、声明式主题/插槽收集与动作回调执行。
final class AntunesPluginRuntime: @unchecked Sendable {
    let manifest: AntunesPluginManifest
    private let queue: DispatchQueue
    private var context: JSContext?
    private let permissions: Set<AntunesPluginPermission>
    private let storageFileURL: URL
    private var actionSeq: Int = 0
    private var pendingActions: [String: (Result<String?, Error>) -> Void] = [:]

    var onLog: ((AntunesPluginLogEntry) -> Void)?
    var onToast: ((String) -> Void)?
    var onThemeRegistered: ((AntunesPluginThemeSpec) -> Void)?
    var onSlotRegistered: ((AntunesPluginSlotCard) -> Void)?
    var onLibraryRowRegistered: ((AntunesPluginLibraryRow) -> Void)?
    var onTopActionRegistered: ((AntunesPluginTopAction) -> Void)?
    var onNavItemRegistered: ((AntunesPluginNavItem) -> Void)?
    var onLayoutPresetApplied: ((AntunesPluginLayoutPreset) -> Void)?
    var onMenuActionRegistered: ((AntunesPluginMenuAction) -> Void)?
    var onPlayerActionRegistered: ((AntunesPluginPlayerAction) -> Void)?
    var onPlayerStyleRegistered: ((AntunesPluginPlayerStyle) -> Void)?
    var onLibraryStyleRegistered: ((AntunesPluginLibraryStyle) -> Void)?
    var onShowModal: ((AntunesPluginModalSpec) -> Void)?
    var onMediaProviderRegistered: ((AntunesPluginMediaProvider) -> Void)?
    var onPlayerStateRequest: (() -> String)?
    var onPlayerControlRequest: ((String, Double) -> String)?
    var onLibrarySummaryRequest: (() -> String)?
    var onLibraryWriteRequest: ((String, String) -> String)?
    var onSettingsGet: ((String) -> String)?
    var onSettingsSet: ((String, String) -> String)?
    var onClipboardRead: (() -> String)?
    var onClipboardWrite: ((String) -> Void)?

    init(manifest: AntunesPluginManifest, pluginDir: URL) {
        self.manifest = manifest
        self.permissions = manifest.parsedPermissions
        self.queue = DispatchQueue(label: "com.antunes.plugin.\(manifest.id)", qos: .userInitiated)
        self.storageFileURL = pluginDir.appendingPathComponent("storage.json")
    }

    func activate(script: String) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async { [weak self] in
                guard let self else {
                    cont.resume(throwing: AntunesPluginError.runtime("运行时已释放"))
                    return
                }
                do {
                    try self.setupAndRunLocked(script: script)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func invokeAction(actionId: String, payload: [String: Any] = [:]) async throws -> String? {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String?, Error>) in
            queue.async { [weak self] in
                guard let self, let ctx = self.context else {
                    cont.resume(throwing: AntunesPluginError.runtime("插件未运行"))
                    return
                }
                let payloadJSON: String
                if let data = try? JSONSerialization.data(withJSONObject: payload),
                   let str = String(data: data, encoding: .utf8) {
                    payloadJSON = str
                } else {
                    payloadJSON = "{}"
                }
                self.actionSeq += 1
                let callId = "act_\(self.actionSeq)"
                self.pendingActions[callId] = { res in
                    cont.resume(with: res)
                }
                let escapedCallId = Self.jsStringLiteral(callId)
                let escapedAction = Self.jsStringLiteral(actionId)
                let escapedPayload = Self.jsStringLiteral(payloadJSON)
                let callJS = """
                (function() {
                  try {
                    var fn = globalThis.__antunesActions && globalThis.__antunesActions[\(escapedAction)];
                    if (typeof fn !== 'function') {
                      __antunesActionFinish(\(escapedCallId), false, '未找到插件动作：' + \(escapedAction));
                      return;
                    }
                    var p = fn(JSON.parse(\(escapedPayload)));
                    Promise.resolve(p).then(function(r) {
                      __antunesActionFinish(\(escapedCallId), true, r == null ? '' : (typeof r === 'string' ? r : JSON.stringify(r)));
                    }, function(e) {
                      __antunesActionFinish(\(escapedCallId), false, e && e.message ? e.message : String(e));
                    });
                  } catch (e) {
                    __antunesActionFinish(\(escapedCallId), false, e && e.message ? e.message : String(e));
                  }
                })();
                """
                ctx.evaluateScript(callJS)
                self.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                    guard let self, let cb = self.pendingActions.removeValue(forKey: callId) else { return }
                    cb(.failure(AntunesPluginError.timeout))
                }
            }
        }
    }

    func emitEvent(name: String, payloadJSON: String) {
        guard permissions.contains(.playerEvents) else { return }
        queue.async { [weak self] in
            guard let self, let ctx = self.context else { return }
            let js = """
            (function(){
              try {
                var list = globalThis.__antunesEventListeners && globalThis.__antunesEventListeners[\(Self.jsStringLiteral(name))];
                if (!Array.isArray(list) || !list.length) return;
                var data = JSON.parse(\(Self.jsStringLiteral(payloadJSON)));
                for (var i = 0; i < list.length; i++) {
                  try { list[i](data); } catch (e) { __antunesLog('error', String(e && e.message || e)); }
                }
              } catch (_) {}
            })();
            """
            ctx.evaluateScript(js)
        }
    }

    func deactivate() {
        queue.async { [weak self] in
            guard let self else { return }
            let pending = self.pendingActions
            self.pendingActions.removeAll()
            for cb in pending.values {
                cb(.failure(AntunesPluginError.runtime("插件已停用")))
            }
            self.context?.evaluateScript("if (globalThis.__antunesExports && typeof globalThis.__antunesExports.deactivate === 'function') { try { globalThis.__antunesExports.deactivate(); } catch (_) {} }")
            self.context = nil
        }
    }

    // MARK: - Private Setup (runs on self.queue)

    private func setupAndRunLocked(script: String) throws {
        guard let vm = JSVirtualMachine(), let ctx = JSContext(virtualMachine: vm) else {
            throw AntunesPluginError.runtime("无法初始化 JavaScriptCore 沙箱")
        }
        var lastException: String?
        ctx.exceptionHandler = { [weak self] _, ex in
            let msg = ex?.toString() ?? "JS 异常"
            lastException = msg
            self?.emitLog("error", msg)
        }

        // Native bridge functions
        let nativeLog: @convention(block) (String, String) -> Void = { [weak self] level, msg in
            self?.emitLog(level, msg)
        }
        let nativeToast: @convention(block) (String) -> Void = { [weak self] msg in
            guard !msg.isEmpty else { return }
            self?.onToast?(msg)
        }
        let nativeStorageOp: @convention(block) (String, String, String) -> String = { [weak self] op, key, val in
            guard let self else { return "" }
            guard self.permissions.contains(.storage) else {
                self.emitLog("error", "permission-denied: storage")
                return "__ERR__:permission-denied:storage"
            }
            return self.kvOp(file: self.storageFileURL, op: op, key: key, value: val)
        }
        let nativeSecretsOp: @convention(block) (String, String, String) -> String = { [weak self] op, key, val in
            guard let self else { return "" }
            guard self.permissions.contains(.secrets) else {
                self.emitLog("error", "permission-denied: secrets")
                return "__ERR__:permission-denied:secrets"
            }
            return self.keychainOp(op: op, key: key, value: val)
        }
        let nativeActionFinish: @convention(block) (String, Bool, String) -> Void = { [weak self] callId, ok, text in
            guard let self, let cb = self.pendingActions.removeValue(forKey: callId) else { return }
            if ok {
                cb(.success(text.isEmpty ? nil : text))
            } else {
                let msg = text.isEmpty ? "动作执行失败" : text
                self.emitLog("error", msg)
                cb(.failure(AntunesPluginError.runtime(msg)))
            }
        }
        let nativeRegisterTheme: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiTheme) else {
                self.emitLog("error", "permission-denied: ui.theme")
                return "permission-denied:ui.theme"
            }
            guard let data = rawJson.data(using: .utf8),
                  var spec = try? JSONDecoder().decode(AntunesPluginThemeSpec.self, from: data) else {
                return "invalid-theme-spec"
            }
            if spec.id.isEmpty { spec.id = self.manifest.id }
            self.onThemeRegistered?(spec)
            return ""
        }
        let nativeRegisterSlot: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiSlot) else {
                self.emitLog("error", "permission-denied: ui.slot")
                return "permission-denied:ui.slot"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-slot-spec"
            }
            let rawSlot = (obj["slot"] as? String ?? "").lowercased()
            if rawSlot.contains("about") {
                self.emitLog("error", "安全限制：禁止向关于页注册插槽 (\(rawSlot))")
                return "forbidden-about"
            }
            guard let target = AntunesPluginSlotTarget(rawValue: rawSlot) else {
                return "unsupported-slot:\(rawSlot)"
            }
            let cardID = (obj["id"] as? String)?.isEmpty == false ? (obj["id"] as! String) : "\(self.manifest.id).\(rawSlot)"
            let title = (obj["title"] as? String) ?? self.manifest.name.localized
            let subtitle = obj["subtitle"] as? String
            let body = obj["body"] as? String
            let badge = obj["badge"] as? String
            let accentHex = obj["accent"] as? String
            var buttons: [AntunesPluginSlotButton] = []
            if let rawBtns = obj["buttons"] as? [[String: Any]] {
                for (idx, b) in rawBtns.enumerated() {
                    let bTitle = (b["title"] as? String) ?? ""
                    let bAction = (b["actionId"] as? String) ?? ""
                    guard !bTitle.isEmpty, !bAction.isEmpty else { continue }
                    buttons.append(AntunesPluginSlotButton(
                        id: (b["id"] as? String) ?? "\(cardID).btn.\(idx)",
                        title: bTitle,
                        style: b["style"] as? String,
                        actionId: bAction
                    ))
                }
            }
            let card = AntunesPluginSlotCard(
                id: cardID,
                pluginId: self.manifest.id,
                slot: target,
                title: title,
                subtitle: subtitle,
                body: body,
                badge: badge,
                accentHex: accentHex,
                buttons: buttons
            )
            self.onSlotRegistered?(card)
            return ""
        }
        let nativeFetch: @convention(block) (String, String, JSValue) -> Void = { [weak self] urlStr, optsJson, callback in
            guard let self else { return }
            guard self.permissions.contains(.net) else {
                self.emitLog("error", "permission-denied: net")
                callback.call(withArguments: [["error": "permission-denied: net"]])
                return
            }
            guard let url = URL(string: urlStr),
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host else {
                callback.call(withArguments: [["error": "invalid-or-disallowed-url"]])
                return
            }
            guard self.manifest.allowsHost(host) else {
                self.emitLog("error", "host-not-allowed: \(host)")
                callback.call(withArguments: [["error": "host-not-allowed: \(host)"]])
                return
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            if let data = optsJson.data(using: .utf8),
               let opts = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let m = opts["method"] as? String, !m.isEmpty { req.httpMethod = m.uppercased() }
                if let headers = opts["headers"] as? [String: String] {
                    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                }
                if let bodyStr = opts["body"] as? String {
                    req.httpBody = bodyStr.data(using: .utf8)
                }
            }
            URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
                guard let self else { return }
                self.queue.async {
                    if let err {
                        callback.call(withArguments: [["error": err.localizedDescription]])
                        return
                    }
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    callback.call(withArguments: [[
                        "status": status,
                        "ok": (200..<300).contains(status),
                        "text": text,
                    ]])
                }
            }.resume()
        }

        let nativeRegisterLibraryRow: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiLayout) else {
                self.emitLog("error", "permission-denied: ui.layout")
                return "permission-denied:ui.layout"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-library-row"
            }
            let rawID = (obj["id"] as? String) ?? ""
            if rawID.lowercased().contains("about") {
                self.emitLog("error", "安全限制：禁止向关于页注册入口")
                return "forbidden-about"
            }
            let title = (obj["title"] as? String) ?? ""
            let actionId = (obj["actionId"] as? String) ?? ""
            guard !title.isEmpty, !actionId.isEmpty else { return "missing-title-or-actionId" }
            let row = AntunesPluginLibraryRow(
                id: rawID.isEmpty ? "\(self.manifest.id).lib.\(actionId)" : rawID,
                pluginId: self.manifest.id,
                title: title,
                subtitle: obj["subtitle"] as? String,
                icon: (obj["icon"] as? String)?.isEmpty == false ? (obj["icon"] as! String) : "sparkles",
                badge: obj["badge"] as? String,
                actionId: actionId
            )
            self.onLibraryRowRegistered?(row)
            return ""
        }
        let nativeRegisterTopAction: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiLayout) else {
                self.emitLog("error", "permission-denied: ui.layout")
                return "permission-denied:ui.layout"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-top-action"
            }
            let rawID = (obj["id"] as? String) ?? ""
            if rawID.lowercased().contains("about") {
                self.emitLog("error", "安全限制：禁止向关于页注册按钮")
                return "forbidden-about"
            }
            let title = (obj["title"] as? String) ?? ""
            let actionId = (obj["actionId"] as? String) ?? ""
            guard !title.isEmpty, !actionId.isEmpty else { return "missing-title-or-actionId" }
            let act = AntunesPluginTopAction(
                id: rawID.isEmpty ? "\(self.manifest.id).top.\(actionId)" : rawID,
                pluginId: self.manifest.id,
                title: title,
                icon: (obj["icon"] as? String)?.isEmpty == false ? (obj["icon"] as! String) : "puzzlepiece.extension",
                actionId: actionId
            )
            self.onTopActionRegistered?(act)
            return ""
        }
        let nativeRegisterNavItem: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiLayout) else {
                self.emitLog("error", "permission-denied: ui.layout")
                return "permission-denied:ui.layout"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-nav-item"
            }
            let rawID = (obj["id"] as? String) ?? ""
            if rawID.lowercased().contains("about") {
                self.emitLog("error", "安全限制：禁止注册关于页导航项")
                return "forbidden-about"
            }
            let title = (obj["title"] as? String) ?? ""
            let actionId = (obj["actionId"] as? String) ?? ""
            guard !title.isEmpty, !actionId.isEmpty else { return "missing-title-or-actionId" }
            let item = AntunesPluginNavItem(
                id: rawID.isEmpty ? "\(self.manifest.id).nav.\(actionId)" : rawID,
                pluginId: self.manifest.id,
                title: title,
                icon: (obj["icon"] as? String)?.isEmpty == false ? (obj["icon"] as! String) : "sparkle",
                badge: obj["badge"] as? String,
                actionId: actionId
            )
            self.onNavItemRegistered?(item)
            return ""
        }
        let nativeApplyLayoutPreset: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiLayout) else {
                self.emitLog("error", "permission-denied: ui.layout")
                return "permission-denied:ui.layout"
            }
            guard let data = rawJson.data(using: .utf8),
                  let preset = try? JSONDecoder().decode(AntunesPluginLayoutPreset.self, from: data) else {
                return "invalid-layout-preset"
            }
            self.onLayoutPresetApplied?(preset)
            return ""
        }
        let nativeRegisterMenuAction: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiMenu) else {
                self.emitLog("error", "permission-denied: ui.menu")
                return "permission-denied:ui.menu"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-menu-action"
            }
            let scope = (obj["scope"] as? String ?? "track").lowercased()
            if scope.contains("about") { return "forbidden-about" }
            guard ["track", "playlist", "album", "artist"].contains(scope) else { return "unsupported-scope:\(scope)" }
            let title = (obj["title"] as? String) ?? ""
            let actionId = (obj["actionId"] as? String) ?? ""
            guard !title.isEmpty, !actionId.isEmpty else { return "missing-title-or-actionId" }
            let rawID = (obj["id"] as? String) ?? ""
            self.onMenuActionRegistered?(AntunesPluginMenuAction(
                id: rawID.isEmpty ? "\(self.manifest.id).menu.\(scope).\(actionId)" : rawID,
                pluginId: self.manifest.id,
                scope: scope,
                title: title,
                icon: (obj["icon"] as? String)?.isEmpty == false ? (obj["icon"] as! String) : "ellipsis.circle",
                actionId: actionId
            ))
            return ""
        }
        let nativeRegisterPlayerAction: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiPlayer) else {
                self.emitLog("error", "permission-denied: ui.player")
                return "permission-denied:ui.player"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-player-action"
            }
            let title = (obj["title"] as? String) ?? ""
            let actionId = (obj["actionId"] as? String) ?? ""
            guard !title.isEmpty, !actionId.isEmpty else { return "missing-title-or-actionId" }
            let rawID = (obj["id"] as? String) ?? ""
            self.onPlayerActionRegistered?(AntunesPluginPlayerAction(
                id: rawID.isEmpty ? "\(self.manifest.id).player.\(actionId)" : rawID,
                pluginId: self.manifest.id,
                title: title,
                icon: (obj["icon"] as? String)?.isEmpty == false ? (obj["icon"] as! String) : "music.note",
                actionId: actionId
            ))
            return ""
        }
        let nativeShowModal: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiModal) else {
                self.emitLog("error", "permission-denied: ui.modal")
                return "permission-denied:ui.modal"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-modal-spec"
            }
            let title = (obj["title"] as? String) ?? self.manifest.name.localized
            let message = obj["message"] as? String
            var items: [AntunesPluginModalItem] = []
            if let arr = obj["items"] as? [[String: Any]] {
                for (i, it) in arr.enumerated() {
                    let lbl = (it["label"] as? String) ?? ""
                    let val = (it["value"] as? String) ?? ""
                    if !lbl.isEmpty || !val.isEmpty {
                        items.append(AntunesPluginModalItem(id: "item_\(i)", label: lbl, value: val))
                    }
                }
            }
            var btns: [AntunesPluginSlotButton] = []
            if let arr = obj["buttons"] as? [[String: Any]] {
                for (i, b) in arr.enumerated() {
                    let t = (b["title"] as? String) ?? ""
                    let a = (b["actionId"] as? String) ?? ""
                    if !t.isEmpty, !a.isEmpty {
                        btns.append(AntunesPluginSlotButton(id: "mbtn_\(i)", title: t, style: b["style"] as? String, actionId: a))
                    }
                }
            }
            self.onShowModal?(AntunesPluginModalSpec(
                id: UUID().uuidString,
                pluginId: self.manifest.id,
                title: title,
                message: message,
                items: items,
                buttons: btns
            ))
            return ""
        }
        let nativeRegisterProvider: @convention(block) (String, String) -> String = { [weak self] kind, rawJson in
            guard let self else { return "runtime-disposed" }
            let needed: AntunesPluginPermission
            switch kind {
            case "lyrics": needed = .lyricsProvider
            case "cover": needed = .coverProvider
            case "platform": needed = .platformProvider
            default: return "unsupported-provider:\(kind)"
            }
            guard self.permissions.contains(needed) else {
                self.emitLog("error", "permission-denied: \(needed.rawValue)")
                return "permission-denied:\(needed.rawValue)"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-provider-spec"
            }
            let name = (obj["name"] as? String) ?? self.manifest.name.localized
            let actionId = (obj["actionId"] as? String) ?? ""
            let rawID = (obj["id"] as? String) ?? ""
            self.onMediaProviderRegistered?(AntunesPluginMediaProvider(
                id: rawID.isEmpty ? "\(self.manifest.id).\(kind)" : rawID,
                pluginId: self.manifest.id,
                kind: kind,
                name: name,
                actionId: actionId
            ))
            return ""
        }
        let nativePlayerState: @convention(block) () -> String = { [weak self] in
            guard let self else { return "__ERR__:runtime-disposed" }
            guard self.permissions.contains(.playerRead) else {
                self.emitLog("error", "permission-denied: player.read")
                return "__ERR__:permission-denied:player.read"
            }
            return self.onPlayerStateRequest?() ?? "{}"
        }
        let nativePlayerControl: @convention(block) (String, Double) -> String = { [weak self] action, value in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.playerControl) else {
                self.emitLog("error", "permission-denied: player.control")
                return "permission-denied:player.control"
            }
            return self.onPlayerControlRequest?(action, value) ?? ""
        }
        let nativeLibrarySummary: @convention(block) () -> String = { [weak self] in
            guard let self else { return "__ERR__:runtime-disposed" }
            guard self.permissions.contains(.libraryRead) else {
                self.emitLog("error", "permission-denied: library.read")
                return "__ERR__:permission-denied:library.read"
            }
            return self.onLibrarySummaryRequest?() ?? "{}"
        }
        let nativeLibraryWrite: @convention(block) (String, String) -> String = { [weak self] op, arg in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.libraryWrite) else {
                self.emitLog("error", "permission-denied: library.write")
                return "permission-denied:library.write"
            }
            return self.onLibraryWriteRequest?(op, arg) ?? ""
        }
        let nativeSettingsGet: @convention(block) (String) -> String = { [weak self] key in
            guard let self else { return "__ERR__:runtime-disposed" }
            guard self.permissions.contains(.settingsRead) else {
                self.emitLog("error", "permission-denied: settings.read")
                return "__ERR__:permission-denied:settings.read"
            }
            return self.onSettingsGet?(key) ?? "__NULL__"
        }
        let nativeSettingsSet: @convention(block) (String, String) -> String = { [weak self] key, val in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.settingsWrite) else {
                self.emitLog("error", "permission-denied: settings.write")
                return "permission-denied:settings.write"
            }
            if key.lowercased().contains("about") { return "forbidden-about" }
            return self.onSettingsSet?(key, val) ?? ""
        }
        let nativeClipboardRead: @convention(block) () -> String = { [weak self] in
            guard let self else { return "__ERR__:runtime-disposed" }
            guard self.permissions.contains(.clipboard) else {
                self.emitLog("error", "permission-denied: clipboard")
                return "__ERR__:permission-denied:clipboard"
            }
            return self.onClipboardRead?() ?? ""
        }
        let nativeClipboardWrite: @convention(block) (String) -> String = { [weak self] text in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.clipboard) else {
                self.emitLog("error", "permission-denied: clipboard")
                return "permission-denied:clipboard"
            }
            self.onClipboardWrite?(text)
            return ""
        }
        let nativeEventsPermCheck: @convention(block) () -> String = { [weak self] in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.playerEvents) else {
                self.emitLog("error", "permission-denied: player.events")
                return "permission-denied:player.events"
            }
            return ""
        }

        ctx.setObject(nativeLog, forKeyedSubscript: "__antunesLog" as NSString)
        ctx.setObject(nativeToast, forKeyedSubscript: "__antunesToast" as NSString)
        ctx.setObject(nativeStorageOp, forKeyedSubscript: "__antunesStorageOp" as NSString)
        ctx.setObject(nativeSecretsOp, forKeyedSubscript: "__antunesSecretsOp" as NSString)
        ctx.setObject(nativeActionFinish, forKeyedSubscript: "__antunesActionFinish" as NSString)
        ctx.setObject(nativeRegisterTheme, forKeyedSubscript: "__antunesRegisterTheme" as NSString)
        ctx.setObject(nativeRegisterSlot, forKeyedSubscript: "__antunesRegisterSlot" as NSString)
        ctx.setObject(nativeRegisterLibraryRow, forKeyedSubscript: "__antunesRegisterLibraryRow" as NSString)
        ctx.setObject(nativeRegisterTopAction, forKeyedSubscript: "__antunesRegisterTopAction" as NSString)
        ctx.setObject(nativeRegisterNavItem, forKeyedSubscript: "__antunesRegisterNavItem" as NSString)
        ctx.setObject(nativeApplyLayoutPreset, forKeyedSubscript: "__antunesApplyLayoutPreset" as NSString)
        ctx.setObject(nativeRegisterMenuAction, forKeyedSubscript: "__antunesRegisterMenuAction" as NSString)
        let nativeRegisterPlayerStyle: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiPlayer) else {
                self.emitLog("error", "permission-denied: ui.player")
                return "permission-denied:ui.player"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-player-style"
            }
            let rawID = (obj["id"] as? String) ?? ""
            if rawID.lowercased().contains("about") { return "forbidden-about" }
            let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return "missing-style-name" }
            let styleID = rawID.isEmpty ? "plugin.\(self.manifest.id)" : "plugin.\(self.manifest.id).\(rawID)"
            let rawTemplate = (obj["template"] as? String ?? "vinyl").lowercased()
            let template = ["vinyl", "minimal", "poster"].contains(rawTemplate) ? rawTemplate : "vinyl"
            self.onPlayerStyleRegistered?(AntunesPluginPlayerStyle(
                id: styleID,
                pluginId: self.manifest.id,
                name: name,
                subtitle: obj["subtitle"] as? String,
                template: template,
                accent: obj["accent"] as? String,
                backgroundStart: obj["backgroundStart"] as? String,
                backgroundEnd: obj["backgroundEnd"] as? String,
                spinSeconds: obj["spinSeconds"] as? Double,
                showTonearm: obj["showTonearm"] as? Bool
            ))
            return ""
        }

        let nativeRegisterLibraryStyle: @convention(block) (String) -> String = { [weak self] rawJson in
            guard let self else { return "runtime-disposed" }
            guard self.permissions.contains(.uiLayout) else {
                self.emitLog("error", "permission-denied: ui.layout")
                return "permission-denied:ui.layout"
            }
            guard let data = rawJson.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return "invalid-library-style"
            }
            let rawID = (obj["id"] as? String) ?? ""
            if rawID.lowercased().contains("about") { return "forbidden-about" }
            let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return "missing-style-name" }
            let styleID = rawID.isEmpty ? "plugin.\(self.manifest.id)" : "plugin.\(self.manifest.id).\(rawID)"
            let rawTemplate = (obj["template"] as? String ?? "coda").lowercased()
            let template = ["coda"].contains(rawTemplate) ? rawTemplate : "coda"
            let rawDefaultLayout = (obj["defaultLayout"] as? String)?.lowercased()
            let defaultLayout = (rawDefaultLayout == "byplatform") ? "byPlatform" : "merged"
            self.onLibraryStyleRegistered?(AntunesPluginLibraryStyle(
                id: styleID,
                pluginId: self.manifest.id,
                name: name,
                subtitle: obj["subtitle"] as? String,
                template: template,
                defaultLayout: defaultLayout,
                accent: obj["accent"] as? String,
                showAllPlatforms: obj["showAllPlatforms"] as? Bool
            ))
            return ""
        }

        ctx.setObject(nativeRegisterPlayerAction, forKeyedSubscript: "__antunesRegisterPlayerAction" as NSString)
        ctx.setObject(nativeRegisterPlayerStyle, forKeyedSubscript: "__antunesRegisterPlayerStyle" as NSString)
        ctx.setObject(nativeRegisterLibraryStyle, forKeyedSubscript: "__antunesRegisterLibraryStyle" as NSString)
        ctx.setObject(nativeShowModal, forKeyedSubscript: "__antunesShowModal" as NSString)
        ctx.setObject(nativeRegisterProvider, forKeyedSubscript: "__antunesRegisterProvider" as NSString)
        ctx.setObject(nativePlayerState, forKeyedSubscript: "__antunesPlayerState" as NSString)
        ctx.setObject(nativePlayerControl, forKeyedSubscript: "__antunesPlayerControl" as NSString)
        ctx.setObject(nativeLibrarySummary, forKeyedSubscript: "__antunesLibrarySummary" as NSString)
        ctx.setObject(nativeLibraryWrite, forKeyedSubscript: "__antunesLibraryWrite" as NSString)
        ctx.setObject(nativeSettingsGet, forKeyedSubscript: "__antunesSettingsGet" as NSString)
        ctx.setObject(nativeSettingsSet, forKeyedSubscript: "__antunesSettingsSet" as NSString)
        ctx.setObject(nativeClipboardRead, forKeyedSubscript: "__antunesClipboardRead" as NSString)
        ctx.setObject(nativeClipboardWrite, forKeyedSubscript: "__antunesClipboardWrite" as NSString)
        ctx.setObject(nativeEventsPermCheck, forKeyedSubscript: "__antunesEventsPermCheck" as NSString)
        ctx.setObject(nativeFetch, forKeyedSubscript: "__antunesFetch" as NSString)

        let hostVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "5.9"
        let preload = """
        (function() {
          globalThis.__antunesActions = Object.create(null);
          globalThis.__antunesEventListeners = Object.create(null);
          globalThis.console = {
            log: function() { __antunesLog('info', Array.prototype.slice.call(arguments).join(' ')); },
            warn: function() { __antunesLog('warn', Array.prototype.slice.call(arguments).join(' ')); },
            error: function() { __antunesLog('error', Array.prototype.slice.call(arguments).join(' ')); }
          };
          function makeStore(opFn) {
            return Object.freeze({
              get: function(k) {
                var r = opFn('get', String(k), '');
                if (r.indexOf('__ERR__:') === 0) throw new Error(r.slice(8));
                return r === '__NULL__' ? null : r;
              },
              set: function(k, v) {
                var r = opFn('set', String(k), v == null ? '' : String(v));
                if (r.indexOf('__ERR__:') === 0) throw new Error(r.slice(8));
              },
              remove: function(k) {
                var r = opFn('remove', String(k), '');
                if (r.indexOf('__ERR__:') === 0) throw new Error(r.slice(8));
              }
            });
          }
          var antunes = Object.freeze({
            plugin: Object.freeze({
              id: \(Self.jsStringLiteral(manifest.id)),
              version: \(Self.jsStringLiteral(manifest.version)),
              hostVersion: \(Self.jsStringLiteral(hostVersion)),
              platform: 'ios'
            }),
            log: Object.freeze({
              info: function(m) { __antunesLog('info', String(m)); },
              warn: function(m) { __antunesLog('warn', String(m)); },
              error: function(m) { __antunesLog('error', String(m)); }
            }),
            net: Object.freeze({
              fetch: function(url, options) {
                return new Promise(function(resolve, reject) {
                  __antunesFetch(String(url), JSON.stringify(options || {}), function(res) {
                    if (res && res.error) { reject(new Error(res.error)); return; }
                    var txt = (res && res.text) ? String(res.text) : '';
                    resolve({
                      status: res ? res.status : 0,
                      ok: !!(res && res.ok),
                      text: txt,
                      json: function() { return JSON.parse(txt); }
                    });
                  });
                });
              }
            }),
            storage: makeStore(__antunesStorageOp),
            secrets: makeStore(__antunesSecretsOp),
            ui: Object.freeze({
              toast: function(msg) { __antunesToast(String(msg)); },
              registerTheme: function(spec) {
                var err = __antunesRegisterTheme(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerSlot: function(spec) {
                var err = __antunesRegisterSlot(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerLibraryRow: function(spec) {
                var err = __antunesRegisterLibraryRow(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerTopAction: function(spec) {
                var err = __antunesRegisterTopAction(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerNavItem: function(spec) {
                var err = __antunesRegisterNavItem(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              applyLayoutPreset: function(preset) {
                var err = __antunesApplyLayoutPreset(JSON.stringify(preset || {}));
                if (err) throw new Error(err);
              },
              registerMenuAction: function(spec) {
                var err = __antunesRegisterMenuAction(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerPlayerAction: function(spec) {
                var err = __antunesRegisterPlayerAction(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerPlayerStyle: function(spec) {
                var err = __antunesRegisterPlayerStyle(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerLibraryStyle: function(spec) {
                var err = __antunesRegisterLibraryStyle(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              showModal: function(spec) {
                var err = __antunesShowModal(JSON.stringify(spec || {}));
                if (err) throw new Error(err);
              },
              registerAction: function(actionId, fn) {
                if (typeof fn !== 'function') throw new Error('action handler must be a function');
                globalThis.__antunesActions[String(actionId)] = fn;
              }
            }),
            player: Object.freeze({
              getState: function() {
                var r = __antunesPlayerState();
                if (r.indexOf('__ERR__:') === 0) throw new Error(r.slice(8));
                return JSON.parse(r || '{}');
              },
              play: function() { var e = __antunesPlayerControl('play', 0); if (e) throw new Error(e); },
              pause: function() { var e = __antunesPlayerControl('pause', 0); if (e) throw new Error(e); },
              toggle: function() { var e = __antunesPlayerControl('toggle', 0); if (e) throw new Error(e); },
              next: function() { var e = __antunesPlayerControl('next', 0); if (e) throw new Error(e); },
              previous: function() { var e = __antunesPlayerControl('previous', 0); if (e) throw new Error(e); },
              seek: function(ms) { var e = __antunesPlayerControl('seek', Number(ms) || 0); if (e) throw new Error(e); }
            }),
            events: Object.freeze({
              on: function(name, fn) {
                var e = __antunesEventsPermCheck();
                if (e) throw new Error(e);
                if (typeof fn !== 'function') throw new Error('listener must be a function');
                var key = String(name);
                if (!globalThis.__antunesEventListeners[key]) globalThis.__antunesEventListeners[key] = [];
                globalThis.__antunesEventListeners[key].push(fn);
              }
            }),
            library: Object.freeze({
              getSummary: function() {
                var r = __antunesLibrarySummary();
                if (r.indexOf('__ERR__:') === 0) throw new Error(r.slice(8));
                return JSON.parse(r || '{}');
              },
              toggleLikeCurrent: function() { var e = __antunesLibraryWrite('toggleLikeCurrent', ''); if (e) throw new Error(e); },
              createPlaylist: function(name) { var e = __antunesLibraryWrite('createPlaylist', String(name || '')); if (e) throw new Error(e); }
            }),
            providers: Object.freeze({
              registerLyrics: function(spec) { var e = __antunesRegisterProvider('lyrics', JSON.stringify(spec || {})); if (e) throw new Error(e); },
              registerCover: function(spec) { var e = __antunesRegisterProvider('cover', JSON.stringify(spec || {})); if (e) throw new Error(e); },
              registerPlatform: function(spec) { var e = __antunesRegisterProvider('platform', JSON.stringify(spec || {})); if (e) throw new Error(e); }
            }),
            settings: Object.freeze({
              get: function(key) {
                var r = __antunesSettingsGet(String(key));
                if (r.indexOf('__ERR__:') === 0) throw new Error(r.slice(8));
                return r === '__NULL__' ? null : r;
              },
              set: function(key, val) {
                var e = __antunesSettingsSet(String(key), val == null ? '' : String(val));
                if (e) throw new Error(e);
              }
            }),
            clipboard: Object.freeze({
              read: function() {
                var r = __antunesClipboardRead();
                if (r.indexOf('__ERR__:') === 0) throw new Error(r.slice(8));
                return r;
              },
              write: function(text) {
                var e = __antunesClipboardWrite(String(text || ''));
                if (e) throw new Error(e);
              }
            })
          });
          globalThis.antunes = antunes;
          globalThis.module = { exports: {} };
          globalThis.exports = globalThis.module.exports;
        })();
        """
        ctx.evaluateScript(preload)
        ctx.evaluateScript(script)
        if let ex = lastException {
            throw AntunesPluginError.runtime(ex)
        }
        ctx.evaluateScript("""
        (function() {
          var exp = (globalThis.module && globalThis.module.exports) || globalThis.exports || {};
          globalThis.__antunesExports = exp;
          if (typeof exp.activate === 'function') {
            exp.activate(globalThis.antunes);
          }
        })();
        """)
        if let ex = lastException {
            throw AntunesPluginError.runtime(ex)
        }
        self.context = ctx
    }

    private func emitLog(_ level: String, _ message: String) {
        onLog?(AntunesPluginLogEntry(level: level, message: message))
    }

    private func kvOp(file: URL, op: String, key: String, value: String) -> String {
        var map: [String: String] = [:]
        if let data = try? Data(contentsOf: file),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            map = decoded
        }
        switch op {
        case "get":
            return map[key] ?? "__NULL__"
        case "set":
            map[key] = value
            if let data = try? JSONEncoder().encode(map) {
                try? data.write(to: file, options: .atomic)
            }
            return "ok"
        case "remove":
            map.removeValue(forKey: key)
            if let data = try? JSONEncoder().encode(map) {
                try? data.write(to: file, options: .atomic)
            }
            return "ok"
        default:
            return ""
        }
    }

    private func keychainOp(op: String, key: String, value: String) -> String {
        let service = "com.antunes.plugin.secrets.\(manifest.id)"
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        switch op {
        case "get":
            var q = baseQuery
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &item)
            if status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "__NULL__"
        case "set":
            let data = Data(value.utf8)
            var attrs: [String: Any] = baseQuery
            attrs[kSecValueData as String] = data
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(attrs as CFDictionary, nil)
            if status == errSecDuplicateItem {
                SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            }
            return "ok"
        case "remove":
            SecItemDelete(baseQuery as CFDictionary)
            return "ok"
        default:
            return ""
        }
    }

    private static func jsStringLiteral(_ s: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [s]),
           let arr = String(data: data, encoding: .utf8),
           arr.count >= 2 {
            return String(arr.dropFirst().dropLast())
        }
        return "\"\""
    }
}
