import CoreImage.CIFilterBuiltins
import SwiftUI
import WebKit

/// 酷狗音乐 / 汽水音乐 / 波点音乐 的扫码登录内嵌视图（供 `LoginSheet` 复用）。
struct ExtraPlatformLoginView: View {
    let platform: MusicPlatform
    let onSuccess: () -> Void

    @State private var qrImage: PlatformImage?
    @State private var status = "正在获取二维码…"
    @State private var refreshToken = UUID()
    @State private var isSaving = false
    @State private var pendingBodianKey: String?
    @StateObject private var qishuiAuth = QishuiMusicAPI(diagnostics: true)

    var body: some View {
        VStack(spacing: 16) {
            Text(hintText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 210, height: 210)
                    .shadow(color: .black.opacity(0.08), radius: 10, y: 4)

                if let qrImage {
                    #if os(macOS)
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 186, height: 186)
                    #else
                    Image(uiImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 186, height: 186)
                    #endif
                } else {
                    ProgressView()
                }
            }

            Text(status)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Button("刷新二维码") {
                refreshToken = UUID()
            }
            .buttonStyle(.bordered)
            .disabled(isSaving)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .task(id: "\(platform.rawValue)-\(refreshToken.uuidString)") {
            await runLogin()
        }
        .onDisappear {
            if platform == .qishui { qishuiAuth.cancelLogin() }
            if platform == .bodian, let key = pendingBodianKey {
                BodianMusicAPI.shared.cancelLogin(key)
            }
        }
        .sheet(isPresented: Binding(
            get: { qishuiAuth.verificationWebView != nil },
            set: { if !$0 { qishuiAuth.cancelVerification() } }
        )) {
            if let web = qishuiAuth.verificationWebView {
                QishuiSecurityVerificationSheet(webView: web, onCancel: { qishuiAuth.cancelVerification() })
            }
        }
    }

    private var hintText: String {
        switch platform {
        case .kugou: return "请使用酷狗音乐 App 扫描二维码并确认登录"
        case .qishui: return "请使用已登录的汽水音乐 App 扫描二维码并确认登录"
        case .bodian: return "请使用波点音乐 App 扫描二维码并确认登录"
        default: return "请扫描二维码确认登录"
        }
    }

    private func runLogin() async {
        qrImage = nil
        status = "正在获取二维码…"
        pendingBodianKey = nil

        do {
            switch platform {
            case .kugou:
                try await loginKugou()
            case .qishui:
                try await loginQishui()
            case .bodian:
                try await loginBodian()
            default:
                break
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                status = error.localizedDescription
            }
        }
    }

    private func loginKugou() async throws {
        let qr = try await KugouMusicAPI.shared.qrKey()
        try Task.checkCancellation()
        qrImage = Self.makeQRImage(qr.url)
        status = "等待使用酷狗音乐扫码"
        var failures = 0
        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(3))
            do {
                let state = try await KugouMusicAPI.shared.pollQR(key: qr.key)
                failures = 0
                switch state {
                case .waiting:
                    status = "等待使用酷狗音乐扫码"
                case .scanned:
                    status = "已扫码，请在酷狗音乐中确认"
                case .expired:
                    status = "二维码已过期，请刷新"
                    return
                case .error(let msg):
                    status = msg
                    return
                case .success(let credentials):
                    await complete(credentials: credentials)
                    return
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                if failures >= 15 { throw error }
            }
        }
    }

    private func loginQishui() async throws {
        let qr = try await qishuiAuth.qrCode()
        try Task.checkCancellation()
        qrImage = Self.makeQRImage(qr.scanURL.absoluteString)
        status = "等待使用汽水音乐扫码"
        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(3))
            if qishuiAuth.isQRCodeExpired(token: qr.token) {
                status = "二维码已过期，请刷新"
                return
            }
            let state = try await qishuiAuth.pollQRCode(token: qr.token)
            try Task.checkCancellation()
            switch state {
            case .waiting:
                status = "等待使用汽水音乐扫码"
            case .scanned:
                status = "已扫码，请在汽水音乐中确认"
            case .processing:
                status = "正在完成登录，请稍候…"
            case .expired:
                status = "二维码已过期，请刷新"
                return
            case .confirmed(let credentials):
                await complete(credentials: credentials)
                return
            }
        }
    }

    private func loginBodian() async throws {
        let qr = try await BodianMusicAPI.shared.qrCode()
        try Task.checkCancellation()
        pendingBodianKey = qr.key
        qrImage = Self.makeQRImage(qr.scanURL.absoluteString)
        status = "等待使用波点音乐扫码"
        var failures = 0
        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(3))
            do {
                let state = try await BodianMusicAPI.shared.pollQRCode(qr.key)
                failures = 0
                switch state {
                case .waiting:
                    status = "等待使用波点音乐扫码"
                case .scanned:
                    status = "已扫码，请在波点音乐中确认"
                case .expired:
                    pendingBodianKey = nil
                    status = "二维码已过期，请刷新"
                    return
                case .confirmed(let credentials):
                    pendingBodianKey = nil
                    await complete(credentials: credentials)
                    return
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                if failures >= 15 { throw error }
            }
        }
    }

    private func complete(credentials: [String: String]) async {
        isSaving = true
        defer { isSaving = false }
        status = "正在保存登录状态…"
        do {
            try await ExtraPlatformAuthStore.shared.saveAndActivate(
                platform: platform,
                credentials: credentials
            )
            ToastCenter.shared.show("✓ \(platform.displayName)登录成功")
            onSuccess()
        } catch {
            status = error.localizedDescription
        }
    }

    private static func makeQRImage(_ text: String) -> PlatformImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        #if os(macOS)
        return NSImage(cgImage: cg, size: NSSize(width: 200, height: 200))
        #else
        return UIImage(cgImage: cg)
        #endif
    }
}

private struct QishuiSecurityVerificationSheet: View {
    let webView: WKWebView
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("完成汽水音乐安全验证").font(.headline)
                Spacer()
                Button("取消", action: onCancel)
            }
            .padding()
            Divider()
            QishuiWebContainer(webView: webView)
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
    }
}

#if os(macOS)
private struct QishuiWebContainer: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
#else
private struct QishuiWebContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
#endif
