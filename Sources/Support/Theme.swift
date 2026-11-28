import AppKit
import SwiftUI

/// 资料库、设置与播放器共用的主题色。
extension Color {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // 本辅助函数只接受 8 位 0xRRGGBBAA，必须显式按带 alpha 解析。
            return NSColor(hex: isDark ? dark : light, alpha: true)
        })
    }

    /// 0xRRGGBB 或 0xRRGGBBAA（`alpha: true`）。
    private static func hex(_ v: UInt32, alpha: Bool = false) -> Color { Color(nsColor: NSColor(hex: v, alpha: alpha)) }

    // 资料库与 Settings（随外观切换），8 位值为 RRGGBBAA
    static let windowBackground = dynamic(0xF5F5F7FF, 0x1B1B1EFF)
    static let sidebarBackground = dynamic(0xEFEFF2FF, 0x202024FF)
    static let surface = dynamic(0xFFFFFFFF, 0x26262AFF)
    static let textPrimary = dynamic(0x1D1D1FFF, 0xF5F5F7FF)
    static let textSecondary = dynamic(0x5F5F66FF, 0xABABB3FF)
    static let textTertiary = dynamic(0x767680FF, 0x8E8E96FF)
    static let separatorLine = dynamic(0xD9D9DFFF, 0x3B3B42FF)
    static let hoverFill = dynamic(0x0000000A, 0xFFFFFF0F)
    static let selectedFill = dynamic(0xE8EEFFFF, 0x2B3A60FF)
    static let accent = dynamic(0x3159C9FF, 0x8AA6FFFF)
    static let onAccent = dynamic(0xFFFFFFFF, 0x101114FF)
    static let success = dynamic(0x237346FF, 0x62D58BFF)
    static let warning = dynamic(0x8A5200FF, 0xF0B44CFF)
    static let error = dynamic(0xB3261EFF, 0xFF746DFF)
    static let info = accent

    // 播放器界面（随窗口外观切换）
    static let playerChrome = dynamic(0xF5F5F7FF, 0x101012FF)
    static let playerText = dynamic(0x1D1D1FFF, 0xF5F5F7FF)
    static let controlTextSecondary = dynamic(0x5F5F66FF, 0xC6C6CDFF)
    static let playerHover = dynamic(0x1D1D1F14, 0xFFFFFF14)
    static let controlSeparator = dynamic(0x1D1D1F26, 0xFFFFFF26)
    static let progressPlayed = accent

    // 视频、字幕预览与封面上的固定配色
    static let playerCanvas = hex(0x000000)
    static let controlText = hex(0xF5F5F7)
    static let controlHover = hex(0xFFFFFF14, alpha: true)
    static let coverPlaceholder = hex(0x2A2F39)
    // 字幕示例画面（石板蓝暮色）
    static let sampleSceneTop = hex(0x4A5A78)
    static let sampleSceneBottom = hex(0x141821)
}

extension NSColor {
    /// 6 位 0xRRGGBB；`alpha` 或值超过 24 位时按 0xRRGGBBAA 解析。
    convenience init(hex v: UInt32, alpha: Bool = false) {
        let rgba = alpha || v > 0xFFFFFF
        let (r, g, b, a) = rgba
            ? ((v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF)
            : ((v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF, 0xFF)
        self.init(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: CGFloat(a) / 255)
    }
}
