import SwiftUI
import UniformTypeIdentifiers

/// 独立于 `Form`/`Section` 的插件弹窗状态，避免 SwiftUI 刷新 `Section` 时把详情 sheet 强制收回。
@MainActor
final class PluginsSettingsPresentation: ObservableObject {
    struct SheetTarget: Identifiable, Equatable {
        let id: String
    }

    @Published var selectedPluginID: SheetTarget?
    @Published var showingURLPrompt = false
    @Published var urlInput = ""
    @Published var busy = false
}

/// 挂在 `SettingsView` 最外层（与 `CustomSourcesPresenter` 同级），脱离 `Form`/`Section` 生命周期。
struct PluginsSettingsPresenter: ViewModifier {
    @ObservedObject var presentation: PluginsSettingsPresentation
    @ObservedObject private var manager = AntunesPluginManager.shared
    @ObservedObject private var toasts = ToastCenter.shared

    func body(content: Content) -> some View {
        content
            #if os(iOS)
            .sheet(item: $presentation.selectedPluginID) { target in
                PluginDetailSheet(pluginId: target.id)
            }
            .alert("从链接导入插件", isPresented: $presentation.showingURLPrompt) {
                TextField("https://.../demo.antunesplugin", text: $presentation.urlInput)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                Button("取消", role: .cancel) {}
                Button("导入") {
                    let raw = presentation.urlInput
                    Task { await importFromURL(raw) }
                }
            } message: {
                Text("输入 .antunesplugin 插件包的下载地址")
            }
            #endif
    }

    private func importFromURL(_ raw: String) async {
        presentation.busy = true
        defer { presentation.busy = false }
        do {
            let installed = try await manager.install(fromURLString: raw)
            toasts.show("已安装插件：\(installed.manifest.name.localized)")
        } catch {
            toasts.show(error.localizedDescription)
        }
    }
}

/// 设置 → 「插件」管理视图（与「音源管理」完全独立）。
struct PluginsSettingsSection: View {
    @ObservedObject var presentation: PluginsSettingsPresentation
    @ObservedObject private var manager = AntunesPluginManager.shared
    @ObservedObject private var toasts = ToastCenter.shared
    @EnvironmentObject private var fileImporter: FilePicker

    private static let pluginFileTypes: [UTType] = {
        var types: [UTType] = [.item, .data, .json, .zip]
        if let custom = UTType(filenameExtension: "antunesplugin") {
            types.insert(custom, at: 0)
        }
        return types
    }()

    var body: some View {
        Group {
        Section {
            if manager.plugins.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("尚未安装插件")
                        .font(.subheadline.weight(.medium))
                    Text("支持导入 .antunesplugin 插件包（兼容网络、存储、凭证、登录页、文件选择与声明式主题/界面插槽；关于页受系统锁定，不可被插件修改）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(manager.plugins) { plugin in
                    HStack(spacing: 12) {
                        Button {
                            presentation.selectedPluginID = PluginsSettingsPresentation.SheetTarget(id: plugin.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(plugin.manifest.name.localized)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("v\(plugin.manifest.version)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let err = plugin.lastError, !err.isEmpty {
                                    Text(err)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                        .lineLimit(2)
                                } else if let desc = plugin.manifest.description?.localized, !desc.isEmpty {
                                    Text(desc)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)

                        Toggle("", isOn: Binding(
                            get: { plugin.enabled },
                            set: { next in Task { await manager.setEnabled(next, for: plugin.id) } }
                        ))
                        .labelsHidden()
                    }
                }
            }
        } header: {
            Text("已安装插件")
        } footer: {
            if let theme = manager.activeTheme {
                Text("当前插件主题：\(theme.name)")
            }
        }

        Section {
            Button {
                fileImporter.present(Self.pluginFileTypes, asCopy: true, allowsMultipleSelection: false) { result in
                    handleFileImport(result)
                }
            } label: {
                Label("从文件导入插件 (.antunesplugin)", systemImage: "square.and.arrow.down")
            }
            .disabled(presentation.busy)

            Button {
                presentation.urlInput = ""
                presentation.showingURLPrompt = true
            } label: {
                Label("从链接导入插件", systemImage: "link")
            }
            .disabled(presentation.busy)
        } header: {
            Text("安装插件")
        } footer: {
            Text("插件运行在独立沙箱中，与「自定义音源」互不干扰；仅开放插件声明的权限，且禁止修改关于页。\n\n免责声明：Antunes 不内置、不提供也不推荐任何第三方插件。所有插件均由用户自行获取、安装并决定授予的权限，插件的代码行为、网络请求及所访问的第三方服务不由 Antunes 控制，其安全性、合法性与可用性由插件作者及使用者自行承担责任。请仅从可信来源安装插件，并遵守所在地法律法规。")
        }

        let actionCards = manager.cards(for: .settingsActions)
        if !actionCards.isEmpty {
            Section("插件快捷操作") {
                ForEach(actionCards) { card in
                    PluginSlotCardRow(card: card)
                }
            }
        }

        if !manager.navItems.isEmpty {
            Section("底栏与板块扩展") {
                ForEach(manager.navItems) { item in
                    Button {
                        Task { await manager.triggerAction(pluginId: item.pluginId, actionId: item.actionId) }
                    } label: {
                        HStack {
                            Label(item.title, systemImage: item.icon)
                            Spacer()
                            if let badge = item.badge, !badge.isEmpty {
                                Text(badge).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        presentation.busy = true
        Task {
            defer { presentation.busy = false }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let installed = try await manager.install(packageData: data)
                toasts.show("已安装插件：\(installed.manifest.name.localized)")
            } catch {
                toasts.show(error.localizedDescription)
            }
        }
    }
}

/// 声明式插件卡片视图（可嵌入首页、我的、插件设置页；不嵌入关于页）。
struct PluginSlotCardRow: View {
    let card: AntunesPluginSlotCard
    @ObservedObject private var manager = AntunesPluginManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(card.title)
                    .font(.headline)
                if let badge = card.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background((Color.antunesHex(card.accentHex) ?? Theme.accent).opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.antunesHex(card.accentHex) ?? Theme.accent)
                }
                Spacer()
            }
            if let subtitle = card.subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let body = card.body, !body.isEmpty {
                Text(body)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !card.buttons.isEmpty {
                HStack(spacing: 8) {
                    ForEach(card.buttons) { btn in
                        Button {
                            Task { await manager.triggerAction(pluginId: card.pluginId, actionId: btn.actionId) }
                        } label: {
                            Text(btn.title)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    btn.style == "primary"
                                        ? (Color.antunesHex(card.accentHex) ?? Theme.accent)
                                        : Color.secondary.opacity(0.15),
                                    in: Capsule()
                                )
                                .foregroundStyle(btn.style == "primary" ? Color.white : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// 供首页 / 我的页挂载的声明式插槽容器。
struct PluginSlotBannerStack: View {
    let slot: AntunesPluginSlotTarget
    @ObservedObject private var manager = AntunesPluginManager.shared

    var body: some View {
        let cards = manager.cards(for: slot)
        if !cards.isEmpty {
            VStack(spacing: 10) {
                ForEach(cards) { card in
                    PluginSlotCardRow(card: card)
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// 供设置各分类页（播放/外观/底栏板块/播放器风格/通用）挂载的声明式插件扩展区（绝不挂载到关于页）。
struct PluginSettingsSlotSection: View {
    let slot: AntunesPluginSlotTarget
    @ObservedObject private var manager = AntunesPluginManager.shared

    var body: some View {
        let cards = manager.cards(for: slot)
        if !cards.isEmpty {
            Section("插件扩展") {
                ForEach(cards) { card in
                    PluginSlotCardRow(card: card)
                }
            }
        }
    }
}

struct AntunesPluginModalSheet: View {
    let modal: AntunesPluginModalSpec
    @ObservedObject private var manager = AntunesPluginManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let msg = modal.message, !msg.isEmpty {
                    Section {
                        Text(msg).font(.subheadline)
                    }
                }
                if !modal.items.isEmpty {
                    Section("详情") {
                        ForEach(modal.items) { item in
                            LabeledContent(item.label, value: item.value)
                        }
                    }
                }
                if !modal.buttons.isEmpty {
                    Section("操作") {
                        ForEach(modal.buttons) { btn in
                            Button(btn.title) {
                                Task { await manager.triggerAction(pluginId: modal.pluginId, actionId: btn.actionId) }
                            }
                            .foregroundStyle(btn.style == "primary" ? Theme.accent : .primary)
                        }
                    }
                }
            }
            .navigationTitle(modal.title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

private struct PluginDetailSheet: View {
    let pluginId: String
    @ObservedObject private var manager = AntunesPluginManager.shared
    @Environment(\.dismiss) private var dismiss

    private var plugin: InstalledAntunesPlugin? {
        manager.plugins.first(where: { $0.id == pluginId })
    }

    var body: some View {
        NavigationStack {
            List {
                if let plugin {
                    Section("基本信息") {
                        LabeledContent("名称", value: plugin.manifest.name.localized)
                        LabeledContent("标识", value: plugin.manifest.id)
                        LabeledContent("版本", value: plugin.manifest.version)
                        if let author = plugin.manifest.author, !author.isEmpty {
                            LabeledContent("作者", value: author)
                        }
                        LabeledContent("校验和", value: String(plugin.sha256.prefix(16)) + "…")
                    }

                    Section("声明的权限") {
                        let perms = Array(plugin.manifest.parsedPermissions).sorted { $0.rawValue < $1.rawValue }
                        if perms.isEmpty {
                            Text("无额外敏感权限").foregroundStyle(.secondary)
                        } else {
                            ForEach(perms, id: \.self) { perm in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(perm.rawValue).font(.subheadline.monospaced())
                                    Text(perm.displayName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if let hosts = plugin.manifest.hosts, !hosts.isEmpty {
                        Section("网络域名白名单") {
                            ForEach(hosts, id: \.self) { host in
                                Text(host).font(.subheadline.monospaced())
                            }
                        }
                    }

                    Section {
                        let logs = manager.logs(for: pluginId)
                        if logs.isEmpty {
                            Text("暂无运行日志").foregroundStyle(.secondary)
                        } else {
                            ForEach(logs.reversed()) { entry in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("[\(entry.level.uppercased())] \(entry.message)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(entry.level == "error" ? .red : (entry.level == "warn" ? .orange : .primary))
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text("运行日志")
                            Spacer()
                            Button("清空") { manager.clearLogs(for: pluginId) }
                                .font(.caption)
                        }
                    }

                    Section {
                        Button("卸载插件", role: .destructive) {
                            manager.uninstall(pluginId)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(plugin?.manifest.name.localized ?? "插件详情")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
