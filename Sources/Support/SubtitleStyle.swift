import AppKit
import SwiftUI

enum SubtitleMode: String, CaseIterable, Identifiable {
    case off, bilingual, original, translation
    var id: Self { self }

    var label: String {
        switch self {
        case .off: "关闭"
        case .bilingual: "双语"
        case .original: "仅原文"
        case .translation: "仅译文"
        }
    }

    /// C 键循环顺序：关闭→双语→仅原文→仅译文
    var next: SubtitleMode {
        switch self {
        case .off: .bilingual
        case .bilingual: .original
        case .original: .translation
        case .translation: .off
        }
    }
}

/// 基准字号 b = clamp(k·H, min, max)，H 为视频实际显示高度。见 design-spec §5.6。
enum SubtitleSize: String, CaseIterable, Identifiable {
    case small, medium, large, xlarge
    var id: Self { self }

    var label: String {
        switch self {
        case .small: "小"
        case .medium: "中"
        case .large: "大"
        case .xlarge: "特大"
        }
    }

    func baseSize(forHeight h: CGFloat) -> CGFloat {
        let (k, lo, hi): (CGFloat, CGFloat, CGFloat) = switch self {
        case .small: (0.026, 16, 28)
        case .medium: (0.030, 18, 32)
        case .large: (0.036, 22, 38)
        case .xlarge: (0.042, 26, 44)
        }
        return min(max(k * h, lo), hi)
    }
}

enum SubtitleBackground: String, CaseIterable, Identifiable {
    case none, outline, box
    var id: Self { self }

    var label: String {
        switch self {
        case .none: "无底"
        case .outline: "描边"
        case .box: "半透明底"
        }
    }
}

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }

    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    @MainActor func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}
