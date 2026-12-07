import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// 应用内文件选择器：iOS 上直接使用 `UIDocumentPickerViewController`，避免 SwiftUI `.fileImporter`
/// 在 iOS 26+ 上导致 `.js` 脚本灰显不可选或与同层其它 `.fileImporter` 冲突的问题。
@MainActor
final class FilePicker: ObservableObject {
    struct Request {
        let allowedContentTypes: [UTType]
        /// 将所选文件复制进应用沙箱，关闭选择器后即可直接安全读取。
        let asCopy: Bool
        let allowsMultipleSelection: Bool
        let completion: @MainActor (Result<[URL], Error>) -> Void
    }

    @Published var isPresented = false
    @Published private(set) var request: Request?

    func present(_ allowedContentTypes: [UTType], asCopy: Bool = false, allowsMultipleSelection: Bool = false,
                 completion: @escaping @MainActor (Result<[URL], Error>) -> Void) {
        let request = Request(allowedContentTypes: allowedContentTypes, asCopy: asCopy,
                              allowsMultipleSelection: allowsMultipleSelection, completion: completion)
        #if os(iOS)
        presentDocumentPicker(request)
        #else
        self.request = request
        isPresented = true
        #endif
    }

    fileprivate func finish(_ result: Result<[URL], Error>) {
        guard let request else { return }
        self.request = nil
        // 等选择器完成退场动画再回调，避免紧接着弹出的提示被吞掉。
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            request.completion(result)
        }
    }

    #if os(iOS)
    private var pickerDelegate: PickerDelegate?

    private func presentDocumentPicker(_ request: Request) {
        guard let presenter = Self.topViewController() else {
            request.completion(.failure(CocoaError(.fileReadUnknown)))
            return
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: request.allowedContentTypes,
                                                    asCopy: request.asCopy)
        picker.allowsMultipleSelection = request.allowsMultipleSelection
        let delegate = PickerDelegate { [weak self] urls in
            guard let self else { return }
            self.pickerDelegate = nil
            if let urls { self.finish(.success(urls)) } else { self.request = nil }
        }
        pickerDelegate = delegate
        picker.delegate = delegate
        self.request = request
        presenter.present(picker, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        let onFinish: @MainActor ([URL]?) -> Void
        init(onFinish: @escaping @MainActor ([URL]?) -> Void) { self.onFinish = onFinish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            MainActor.assumeIsolated { onFinish(urls) }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            MainActor.assumeIsolated { onFinish(nil) }
        }
    }
    #endif
}

private struct FilePickerHost: ViewModifier {
    @ObservedObject var importer: FilePicker

    func body(content: Content) -> some View {
        content
            #if os(macOS)
            .fileImporter(isPresented: $importer.isPresented,
                          allowedContentTypes: importer.request?.allowedContentTypes ?? [.data],
                          allowsMultipleSelection: importer.request?.allowsMultipleSelection ?? false) { result in
                importer.finish(result)
            }
            #endif
            .environmentObject(importer)
    }
}

extension View {
    func filePickerHost(_ picker: FilePicker) -> some View {
        modifier(FilePickerHost(importer: picker))
    }
}
