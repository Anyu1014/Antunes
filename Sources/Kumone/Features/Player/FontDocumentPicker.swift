#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 选字体文件用的系统文件选择器。
///
/// 用 `UIDocumentPickerViewController(asCopy: true)` 而不是 SwiftUI 的 `.fileImporter`：
/// 后者放在 sheet 里时，选完文件迟迟不回调（界面卡在「文件」页），偶尔还会把整屏判成灰色不可选。
/// `asCopy` 让系统把文件复制进 App 的临时目录，拿到的就是一个普通 URL，
/// 既不用 `startAccessingSecurityScopedResource()`，iCloud 未下载的文件也会在这一步落盘。
struct FontDocumentPicker: UIViewControllerRepresentable {
    let types: [UTType]
    let onPick: (Result<URL, Error>) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (Result<URL, Error>) -> Void
        private var finished = false

        init(onPick: @escaping (Result<URL, Error>) -> Void) { self.onPick = onPick }

        // 只回调一次：系统在某些路径上会先 didPick 再 dismiss。
        private func finish(_ result: Result<URL, Error>) {
            guard !finished else { return }
            finished = true
            onPick(result)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                finish(.failure(LyricFont.ImportError.readFailed("没有拿到文件")))
                return
            }
            finish(.success(url))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish(.failure(CancellationError()))
        }
    }
}
#endif
