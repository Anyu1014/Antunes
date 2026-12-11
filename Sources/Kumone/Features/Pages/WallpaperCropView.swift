#if os(iOS)
import SwiftUI
import PhotosUI
import UIKit

/// 「我的」页壁纸：横竖各存一张，选图后在框里拖动/双指缩放，存成 JPEG。
/// 与安卓端 app.js 的 openWallpaperCrop / bakeWallpaper 是同一套算法：
/// 框按目标方向取屏幕长宽比，图片按 aspectFill 铺满，位移上限 =（显示尺寸×缩放 − 框）/2。
enum WallpaperTarget: String, Identifiable, CaseIterable {
    case portrait, landscape
    var id: String { rawValue }
    var title: String { self == .portrait ? "主页竖屏壁纸" : "主页横屏壁纸" }
    var storageKey: String { self == .portrait ? "libraryWallpaper" : "libraryWallpaperLandscape" }

    /// 裁剪框比例 = 屏幕长边 / 短边，方向由目标决定，与当前设备朝向无关。
    var ratio: CGFloat {
        let bounds = UIScreen.main.bounds.size
        let long = max(bounds.width, bounds.height)
        let short = min(bounds.width, bounds.height)
        guard short > 0 else { return 1 }
        return self == .portrait ? short / long : long / short
    }
}

struct WallpaperCropView: View {
    let target: WallpaperTarget
    var onDone: (Data?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pickerItem: PhotosPickerItem?
    @State private var showPicker = false
    @State private var source: UIImage?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var frameSize: CGSize = .zero

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Text("双指缩放、拖动调整，框里就是壁纸显示的范围")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ZStack {
                    Color.black
                    if let source {
                        let disp = Self.aspectFill(source.size, in: frameSize)
                        Image(uiImage: source)
                            .resizable()
                            .frame(width: disp.width, height: disp.height)
                            .offset(offset)
                            .scaleEffect(scale)
                    } else {
                        ProgressView()
                    }
                }
                .frame(width: frameSize.width, height: frameSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
                .gesture(drag.simultaneously(with: magnify))
                .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onDone(nil); dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("换一张") { showPicker = true }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        onDone(render())
                        dismiss()
                    }
                    .disabled(source == nil)
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear.onAppear { layout(in: geo.size) }
                        .onChange(of: geo.size) { new in layout(in: new) }
                }
            )
        }
        .photosPicker(isPresented: $showPicker, selection: $pickerItem, matching: .images)
        .onAppear { if source == nil { showPicker = true } }
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            showPicker = false
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    await MainActor.run {
                        source = Self.downscale(image, maxSide: 2400)
                        scale = 1
                        offset = .zero
                    }
                }
            }
        }
    }

    private func layout(in size: CGSize) {
        let ratio = target.ratio
        let availW = max(120, size.width - 40)
        let availH = max(160, min(size.height * 0.68, 700))
        var w = availW
        var h = w / ratio
        if h > availH { h = availH; w = h * ratio }
        frameSize = CGSize(width: w.rounded(), height: h.rounded())
    }

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                offset = clamp(CGSize(width: baseOffset.width + value.translation.width,
                                      height: baseOffset.height + value.translation.height))
            }
            .onEnded { _ in baseOffset = offset }
    }

    private var magnify: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                scale = min(4, max(1, baseScale * value))
                offset = clamp(offset)
            }
            .onEnded { _ in baseScale = scale }
    }

    private func clamp(_ point: CGSize) -> CGSize {
        guard let source, frameSize.width > 0 else { return point }
        let disp = Self.aspectFill(source.size, in: frameSize)
        let mx = max(0, (disp.width * scale - frameSize.width) / 2)
        let my = max(0, (disp.height * scale - frameSize.height) / 2)
        return CGSize(width: min(mx, max(-mx, point.width)), height: min(my, max(-my, point.height)))
    }

    /// 与安卓 bakeWallpaper 同一套变换：先平移到“框中心 + 位移”，再按 scale 缩放，图片以中心对齐绘制。
    private func render() -> Data? {
        guard let source, frameSize.width > 0 else { return nil }
        let outW: CGFloat = 1080
        let k = outW / frameSize.width
        let outH = max(1, (frameSize.height * k).rounded())
        let disp = Self.aspectFill(source.size, in: frameSize)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outW, height: outH), format: format)
        let out = renderer.image { ctx in
            let c = ctx.cgContext
            c.translateBy(x: outW / 2 + offset.width * k, y: outH / 2 + offset.height * k)
            c.scaleBy(x: scale * k, y: scale * k)
            source.draw(in: CGRect(x: -disp.width / 2, y: -disp.height / 2, width: disp.width, height: disp.height))
        }
        return out.jpegData(compressionQuality: 0.78)
    }

    /// aspectFill 后的显示尺寸。
    static func aspectFill(_ imageSize: CGSize, in frame: CGSize) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, frame.width > 0, frame.height > 0 else {
            return CGSize(width: max(frame.width, 1), height: max(frame.height, 1))
        }
        let ratio = max(frame.width / imageSize.width, frame.height / imageSize.height)
        return CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
    }

    /// 存 AppStorage 前先压到 2400 长边，避免几十 MB 的原始照片塞进 UserDefaults。
    static func downscale(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxSide else { return image }
        let ratio = maxSide / longest
        let size = CGSize(width: image.size.width * ratio, height: image.size.height * ratio)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
#endif
