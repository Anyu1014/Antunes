import SwiftUI

/// 歌词颜色的十六进制互转。
///
/// 只在设置里存字符串（`#RRGGBB` 或 `#RRGGBBAA`），空串表示「跟随系统」，
/// 这样调色盘、预设色和导入的旧值都能落到同一套表示上。
enum LyricColor {
    static func color(hex: String) -> Color? {
        guard let rgba = rgba(hex: hex) else { return nil }
        return Color(.sRGB, red: rgba.0, green: rgba.1, blue: rgba.2, opacity: rgba.3)
    }

    static func rgba(hex: String) -> (Double, Double, Double, Double)? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, text.allSatisfy({ $0.isHexDigit }) else { return nil }
        var value: UInt64 = 0
        Scanner(string: text).scanHexInt64(&value)
        if text.count == 6 { value = value << 8 | 0xFF }
        return (Double((value >> 24) & 0xFF) / 255,
                Double((value >> 16) & 0xFF) / 255,
                Double((value >> 8) & 0xFF) / 255,
                Double(value & 0xFF) / 255)
    }

    static func hex(_ color: Color, alpha: Double? = nil) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #if canImport(UIKit)
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return "" }
        #else
        guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return "" }
        r = converted.redComponent; g = converted.greenComponent
        b = converted.blueComponent; a = converted.alphaComponent
        #endif
        let a2 = alpha ?? Double(a)
        let rv = Int((r * 255).rounded()), gv = Int((g * 255).rounded()), bv = Int((b * 255).rounded())
        let av = Int((a2 * 255).rounded())
        return av >= 255
            ? String(format: "#%02X%02X%02X", rv, gv, bv)
            : String(format: "#%02X%02X%02X%02X", rv, gv, bv, av)
    }

    /// 拆成 HSBA（调色盘用）。跨平台：UIKit / AppKit 各一套，取不到就给个中性值。
    static func hsba(_ color: Color) -> (h: Double, s: Double, b: Double, a: Double) {
        #if canImport(UIKit)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (Double(h), Double(s), Double(b), Double(a))
        #else
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return (0, 0, 0, 1) }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (Double(h), Double(s), Double(b), Double(a))
        #endif
    }

    /// 拆成 RGB（0…1），R/G/B 滑杆用。
    static func rgbComponents(_ color: Color) -> (Double, Double, Double) {
        if let rgba = rgba(hex: hex(color)) { return (rgba.0, rgba.1, rgba.2) }
        return (0, 0, 0)
    }

    /// 「跟随系统」时给调色盘一个能看到东西的起点：浅色用近黑，深色用近白。
    static func seed(dark: Bool) -> Color {
        dark ? Color(.sRGB, white: 0.96, opacity: 1) : Color(.sRGB, white: 0.08, opacity: 1)
    }
}
