import Compression
import CryptoKit
import Foundation
import SwiftUI

/// Antunes 独立插件系统模型、权限清单、声明式主题/插槽协议与包解包器（.antunesplugin）。
enum AntunesPluginPermission: String, Codable, CaseIterable, Hashable, Sendable {
    case net = "net"
    case storage = "storage"
    case secrets = "secrets"
    case uiWeb = "ui.web"
    case filesPick = "files.pick"
    case uiTheme = "ui.theme"
    case uiSlot = "ui.slot"
    case uiLayout = "ui.layout"
    case playerRead = "player.read"
    case playerControl = "player.control"
    case playerEvents = "player.events"
    case libraryRead = "library.read"
    case libraryWrite = "library.write"
    case uiMenu = "ui.menu"
    case uiModal = "ui.modal"
    case uiPlayer = "ui.player"
    case lyricsProvider = "lyrics.provider"
    case coverProvider = "cover.provider"
    case platformProvider = "platform.provider"
    case settingsRead = "settings.read"
    case settingsWrite = "settings.write"
    case clipboard = "clipboard"

    var displayName: String {
        switch self {
        case .net: return String(localized: "网络请求（按域名白名单）", bundle: AppLanguage.bundle)
        case .storage: return String(localized: "插件独立存储", bundle: AppLanguage.bundle)
        case .secrets: return String(localized: "敏感凭证存储", bundle: AppLanguage.bundle)
        case .uiWeb: return String(localized: "内置登录网页弹窗", bundle: AppLanguage.bundle)
        case .filesPick: return String(localized: "选择本地文件", bundle: AppLanguage.bundle)
        case .uiTheme: return String(localized: "修改外观与主题配色（不含关于页）", bundle: AppLanguage.bundle)
        case .uiSlot: return String(localized: "扩展界面卡片与操作（不含关于页）", bundle: AppLanguage.bundle)
        case .uiLayout: return String(localized: "扩展底栏与板块管理（不含关于页）", bundle: AppLanguage.bundle)
        case .playerRead: return String(localized: "读取播放器状态与队列", bundle: AppLanguage.bundle)
        case .playerControl: return String(localized: "控制播放、切歌与进度", bundle: AppLanguage.bundle)
        case .playerEvents: return String(localized: "订阅播放与切歌事件", bundle: AppLanguage.bundle)
        case .libraryRead: return String(localized: "读取歌单与曲库信息", bundle: AppLanguage.bundle)
        case .libraryWrite: return String(localized: "编辑歌单与收藏状态", bundle: AppLanguage.bundle)
        case .uiMenu: return String(localized: "扩展歌曲/歌单更多菜单", bundle: AppLanguage.bundle)
        case .uiModal: return String(localized: "展示插件自定义弹窗", bundle: AppLanguage.bundle)
        case .uiPlayer: return String(localized: "扩展播放器页面快捷入口", bundle: AppLanguage.bundle)
        case .lyricsProvider: return String(localized: "注册自定义歌词源", bundle: AppLanguage.bundle)
        case .coverProvider: return String(localized: "注册自定义封面源", bundle: AppLanguage.bundle)
        case .platformProvider: return String(localized: "注册第三方音乐平台", bundle: AppLanguage.bundle)
        case .settingsRead: return String(localized: "读取应用全局设置", bundle: AppLanguage.bundle)
        case .settingsWrite: return String(localized: "修改白名单内的全局设置", bundle: AppLanguage.bundle)
        case .clipboard: return String(localized: "读写系统剪贴板", bundle: AppLanguage.bundle)
        }
    }
}

struct AntunesPluginLocalizedText: Codable, Hashable, Sendable {
    var values: [String: String]

    init(_ text: String) {
        self.values = ["": text]
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) {
            values = ["": s]
        } else {
            values = try c.decode([String: String].self)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if values.count == 1, let s = values[""] {
            try c.encode(s)
        } else {
            try c.encode(values)
        }
    }

    var localized: String {
        if AppLanguage.isChinese {
            return values["zh-Hans"] ?? values["zh"] ?? values[""] ?? values["en"] ?? values.values.first ?? ""
        }
        return values["en"] ?? values[""] ?? values["zh-Hans"] ?? values.values.first ?? ""
    }
}

struct AntunesPluginManifest: Codable, Hashable, Sendable {
    static let currentProtocolVersion = 1

    var antunes: Int
    var id: String
    var name: AntunesPluginLocalizedText
    var version: String
    var author: String?
    var description: AntunesPluginLocalizedText?
    var main: String?
    var permissions: [String]?
    var hosts: [String]?
    var updateURL: String?

    var parsedPermissions: Set<AntunesPluginPermission> {
        Set((permissions ?? []).compactMap(AntunesPluginPermission.init(rawValue:)))
    }

    func validate() throws {
        guard antunes == Self.currentProtocolVersion else {
            throw AntunesPluginError.invalidPackage("不支持的插件协议版本：v\(antunes)")
        }
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.count <= 80,
              cleanID.range(of: #"^[a-z0-9][a-z0-9._-]*$"#, options: .regularExpression) != nil else {
            throw AntunesPluginError.invalidPackage("插件 ID 无效：\(id)")
        }
        guard !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AntunesPluginError.invalidPackage("插件版本号不能为空")
        }
        for raw in permissions ?? [] {
            guard AntunesPluginPermission(rawValue: raw) != nil else {
                throw AntunesPluginError.invalidPackage("不支持的权限声明：\(raw)")
            }
        }
    }

    func allowsHost(_ host: String) -> Bool {
        let target = host.lowercased()
        for raw in hosts ?? [] {
            let pattern = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if pattern == "*" { return true }
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(1)) // .example.com
                if target == String(pattern.dropFirst(2)) || target.hasSuffix(suffix) {
                    return true
                }
            } else if target == pattern {
                return true
            }
        }
        return false
    }
}

/// 声明式主题 Token（仅作用于主界面/歌词等，关于页硬编码锁定不应用）。
struct AntunesPluginThemeSpec: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var accent: String?
    var accentDeep: String?
    var accentLight: String?
    var lyricsColor: String?
    var lyricsFlowFrom: String?
    var lyricsFlowTo: String?
    var cardRadius: Double?
}

/// 声明式 UI 插槽位置（硬编码禁止任何 about.* 插槽）。
enum AntunesPluginSlotTarget: String, Codable, CaseIterable, Sendable {
    case homeTop = "home.top"
    case libraryTop = "library.top"
    case settingsActions = "settings.actions"
    case settingsPlayback = "settings.playback"
    case settingsAppearance = "settings.appearance"
    case settingsSections = "settings.sections"
    case settingsPlayer = "settings.player"
    case settingsGeneral = "settings.general"
}

struct AntunesPluginSlotButton: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var style: String? // "primary" | "secondary"
    var actionId: String
}

struct AntunesPluginSlotCard: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var slot: AntunesPluginSlotTarget
    var title: String
    var subtitle: String?
    var body: String?
    var badge: String?
    var accentHex: String?
    var buttons: [AntunesPluginSlotButton]
}

/// 插件向「我的音乐」板块注册的自定义入口行（需 ui.layout 权限，不含关于页）。
struct AntunesPluginLibraryRow: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var title: String
    var subtitle: String?
    var icon: String // SF Symbol 名，默认 "sparkles"
    var badge: String?
    var actionId: String
}

/// 插件向「我的」页右上角工具栏注册的快捷按钮（需 ui.layout 权限）。
struct AntunesPluginTopAction: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var title: String
    var icon: String // SF Symbol 名，默认 "puzzlepiece.extension"
    var actionId: String
}

/// 插件向底栏/导航扩展注册的入口项（需 ui.layout 权限，不含关于页）。
struct AntunesPluginNavItem: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var title: String
    var icon: String
    var badge: String?
    var actionId: String
}

/// 插件声明的板块排布预设（仅限安全白名单键，不含关于页）。
struct AntunesPluginLayoutPreset: Codable, Equatable, Sendable {
    var libraryLayoutStyle: String? // "list" | "bigCover"
    var homeFeedGrouping: String?   // "horizontal" | "fullScreen" | "inline"
    var tabBarShowsLabels: Bool?
    var startTab: String?           // "auto" | "home" | "explore" | "fm" | "search" | "library"
}

/// 插件向歌曲/歌单/专辑/歌手「更多」菜单注册的动作（需 ui.menu 权限）。
struct AntunesPluginMenuAction: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var scope: String // "track" | "playlist" | "album" | "artist"
    var title: String
    var icon: String
    var actionId: String
}

/// 插件向播放器页注册的快捷入口（需 ui.player 权限）。
struct AntunesPluginPlayerAction: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var title: String
    var icon: String
    var actionId: String
}

/// 插件弹出的声明式详情/表单弹窗（需 ui.modal 权限）。
struct AntunesPluginModalItem: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var value: String
}

struct AntunesPluginModalSpec: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var title: String
    var message: String?
    var items: [AntunesPluginModalItem]
    var buttons: [AntunesPluginSlotButton]
}

/// 插件注册的媒体内容提供者（歌词源 / 封面源 / 第三方平台）。
struct AntunesPluginMediaProvider: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var kind: String // "lyrics" | "cover" | "platform"
    var name: String
    var actionId: String
}

/// 插件注册的自定义播放器风格（需 ui.player 权限），自动出现在设置 → 「播放器风格」选择栏。
struct AntunesPluginPlayerStyle: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var name: String
    var subtitle: String?
    var template: String // "vinyl" | "minimal" | "poster"
    var accent: String?
    var backgroundStart: String?
    var backgroundEnd: String?
    var spinSeconds: Double?
    var showTonearm: Bool?
}

/// 插件注册的自定义「我的」页（主页）风格（需 ui.layout 权限），自动出现在设置 → 外观 → 「主页风格」选择栏。
struct AntunesPluginLibraryStyle: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var pluginId: String
    var name: String
    var subtitle: String?
    var template: String // "coda"
    var defaultLayout: String? // "merged" | "byPlatform"
    var accent: String?
    var showAllPlatforms: Bool?
}

struct AntunesPluginLogEntry: Identifiable, Codable, Sendable {
    var id = UUID()
    var timestamp: Date = Date()
    var level: String // "info" | "warn" | "error"
    var message: String
}

struct InstalledAntunesPlugin: Identifiable, Codable, Sendable {
    var id: String { manifest.id }
    var manifest: AntunesPluginManifest
    var sha256: String
    var enabled: Bool
    var installedAt: Date
    var sourceURL: String?
    var lastError: String?
}

enum AntunesPluginError: LocalizedError {
    case invalidPackage(String)
    case permissionDenied(String)
    case forbiddenAbout
    case hostNotAllowed(String)
    case runtime(String)
    case timeout

    var errorDescription: String? {
        switch self {
        case .invalidPackage(let msg): return msg
        case .permissionDenied(let perm): return "插件未声明权限：\(perm)"
        case .forbiddenAbout: return "安全限制：插件不允许修改关于页"
        case .hostNotAllowed(let host): return "域名不在插件白名单中：\(host)"
        case .runtime(let msg): return msg
        case .timeout: return "插件执行超时"
        }
    }
}

/// 解析 `.antunesplugin`：同时支持单文件 JSON 封装包和标准 ZIP 归档（含 manifest.json + index.js）。
enum AntunesPluginPackageReader {
    struct UnpackedPackage {
        let manifest: AntunesPluginManifest
        let script: String
        let sha256: String
    }

    private struct JsonBundleEnvelope: Decodable {
        let antunes: Int
        let id: String
        let name: AntunesPluginLocalizedText
        let version: String
        let author: String?
        let description: AntunesPluginLocalizedText?
        let main: String?
        let permissions: [String]?
        let hosts: [String]?
        let updateURL: String?
        let code: String
    }

    static func unpack(data: Data) throws -> UnpackedPackage {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        // 1. ZIP magic bytes: PK\x03\x04
        if data.count >= 4, data[0] == 0x50, data[1] == 0x4B, data[2] == 0x03, data[3] == 0x04 {
            let entries = try readZipEntries(data)
            guard let manifestData = entries["manifest.json"]
                ?? entries.first(where: { $0.key.hasSuffix("/manifest.json") })?.value else {
                throw AntunesPluginError.invalidPackage("ZIP 插件包中缺少 manifest.json")
            }
            let manifest = try JSONDecoder().decode(AntunesPluginManifest.self, from: manifestData)
            try manifest.validate()
            let mainPath = (manifest.main?.isEmpty == false ? manifest.main! : "index.js")
            guard let scriptData = entries[mainPath]
                ?? entries.first(where: { $0.key.hasSuffix("/" + mainPath) })?.value,
                  let script = String(data: scriptData, encoding: .utf8) else {
                throw AntunesPluginError.invalidPackage("ZIP 插件包中缺少入口脚本：\(mainPath)")
            }
            return UnpackedPackage(manifest: manifest, script: script, sha256: digest)
        }

        // 2. Single-file JSON .antunesplugin bundle
        let env: JsonBundleEnvelope
        do {
            env = try JSONDecoder().decode(JsonBundleEnvelope.self, from: data)
        } catch {
            throw AntunesPluginError.invalidPackage("插件包格式无效，请选择有效的 .antunesplugin 文件")
        }
        let manifest = AntunesPluginManifest(
            antunes: env.antunes,
            id: env.id,
            name: env.name,
            version: env.version,
            author: env.author,
            description: env.description,
            main: env.main ?? "index.js",
            permissions: env.permissions,
            hosts: env.hosts,
            updateURL: env.updateURL
        )
        try manifest.validate()
        guard !env.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AntunesPluginError.invalidPackage("插件脚本内容为空")
        }
        return UnpackedPackage(manifest: manifest, script: env.code, sha256: digest)
    }

    private static func readZipEntries(_ data: Data) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let bytes = [UInt8](data)
        let count = bytes.count

        func u16(_ o: Int) -> Int {
            Int(bytes[o]) | (Int(bytes[o + 1]) << 8)
        }
        func u32(_ o: Int) -> Int {
            Int(bytes[o]) | (Int(bytes[o + 1]) << 8) | (Int(bytes[o + 2]) << 16) | (Int(bytes[o + 3]) << 24)
        }

        // Locate End of Central Directory (PK\x05\x06)
        var eocd = -1
        let minPos = max(0, count - 65557)
        if count >= 22 {
            for i in stride(from: count - 22, through: minPos, by: -1) {
                if bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                    eocd = i
                    break
                }
            }
        }
        guard eocd >= 0 else {
            throw AntunesPluginError.invalidPackage("无效的 ZIP 归档结构")
        }
        let cdSize = u32(eocd + 12)
        let cdOffset = u32(eocd + 16)
        guard cdOffset >= 0, cdOffset + cdSize <= count else {
            throw AntunesPluginError.invalidPackage("ZIP 中央目录损坏")
        }

        var pos = cdOffset
        let end = cdOffset + cdSize
        while pos + 46 <= end {
            guard bytes[pos] == 0x50 && bytes[pos + 1] == 0x4B && bytes[pos + 2] == 0x01 && bytes[pos + 3] == 0x02 else {
                break
            }
            let method = u16(pos + 10)
            let compSize = u32(pos + 20)
            let uncompSize = u32(pos + 24)
            let nameLen = u16(pos + 28)
            let extraLen = u16(pos + 30)
            let commentLen = u16(pos + 32)
            let localOffset = u32(pos + 42)
            guard pos + 46 + nameLen <= end else { break }
            let name = String(bytes: bytes[(pos + 46)..<(pos + 46 + nameLen)], encoding: .utf8) ?? ""
            pos += 46 + nameLen + extraLen + commentLen

            if name.isEmpty || name.hasSuffix("/") || name.contains("..") { continue }
            guard localOffset + 30 <= count,
                  bytes[localOffset] == 0x50 && bytes[localOffset + 1] == 0x4B else { continue }
            let localNameLen = u16(localOffset + 26)
            let localExtraLen = u16(localOffset + 28)
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compSize <= count else { continue }
            let rawSlice = Data(bytes[dataStart..<(dataStart + compSize)])

            if method == 0 {
                out[name] = rawSlice
            } else if method == 8 {
                if let inflated = inflateRawDeflate(rawSlice, expectedSize: max(uncompSize, compSize * 4)) {
                    out[name] = inflated
                }
            }
        }
        return out
    }

    private static func inflateRawDeflate(_ compressed: Data, expectedSize: Int) -> Data? {
        guard !compressed.isEmpty else { return Data() }
        var dstCapacity = max(expectedSize + 64, 4096)
        for _ in 0..<4 {
            var dst = Data(count: dstCapacity)
            let decodedCount: Int = dst.withUnsafeMutableBytes { dstPtr in
                compressed.withUnsafeBytes { srcPtr in
                    guard let d = dstPtr.bindMemory(to: UInt8.self).baseAddress,
                          let s = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, dstCapacity, s, compressed.count, nil, COMPRESSION_ZLIB)
                }
            }
            if decodedCount > 0 && decodedCount < dstCapacity {
                dst.count = decodedCount
                return dst
            }
            dstCapacity *= 4
            if dstCapacity > 32 * 1024 * 1024 { break }
        }
        return nil
    }
}

extension Color {
    static func antunesHex(_ hex: String?) -> Color? {
        guard let hex else { return nil }
        let clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard clean.count == 6, let val = UInt64(clean, radix: 16) else { return nil }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}
