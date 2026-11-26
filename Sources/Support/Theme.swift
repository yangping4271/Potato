import AppKit
import SwiftUI

/// 设计 token，见 docs/design-spec.md §2。
extension Color {
    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }

    /// 0xRRGGBB 或 0xRRGGBBAA（`alpha: true`）。
    static func hex(_ v: UInt32, alpha: Bool = false) -> Color { Color(nsColor: NSColor(hex: v, alpha: alpha)) }

    // 资料库与 Settings（随外观切换），8 位值为 RRGGBBAA
    static let windowBackground = dynamic(0xF5F5F7FF, 0x1B1B1EFF)
    static let sidebarBackground = dynamic(0xEFEFF2FF, 0x202024FF)
    static let surface = dynamic(0xFFFFFFFF, 0x26262AFF)
    static let elevated = dynamic(0xFFFFFFFF, 0x2C2C31FF)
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

    // 播放窗口（固定深色）
    static let playerCanvas = hex(0x000000)
    static let playerChrome = hex(0x101012)
    static let controlBackground = hex(0x151519E6, alpha: true)
    static let controlBackgroundOpaque = hex(0x151519)
    static let controlText = hex(0xF5F5F7)
    static let controlTextSecondary = hex(0xC6C6CD)
    static let controlHover = hex(0xFFFFFF14, alpha: true)
    static let controlPressed = hex(0xFFFFFF24, alpha: true)
    static let controlSeparator = hex(0xFFFFFF26, alpha: true)
    static let progressPlayed = hex(0x8AA6FF)
    static let progressTrack = hex(0xFFFFFF38, alpha: true)
    static let previewBubble = hex(0x26262BF2, alpha: true)
    static let coverPlaceholder = hex(0x2A2F39)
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
