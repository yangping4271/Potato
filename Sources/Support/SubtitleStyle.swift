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

/// 旧版字号档位，现作为未单独设置字号时的默认值。points 为视频满高时的译文字号，原文取 0.9 倍。
enum SubtitleSize: String, CaseIterable, Identifiable {
    case small, medium, large, xlarge
    var id: Self { self }

    var points: Int {
        switch self {
        case .small: 28
        case .medium: 32
        case .large: 38
        case .xlarge: 44
        }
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

// MARK: - 逐行样式

/// 原文、译文各自一套样式
enum SubtitleLine: String, CaseIterable, Identifiable {
    case translation, original
    var id: Self { self }
    var label: String { self == .translation ? "译文" : "原文" }
    var other: SubtitleLine { self == .translation ? .original : .translation }
}

/// 字体族；nil 为系统字体。以字体族名持久化，旧版枚举原始值（hiragino 等）解码时映射为对应字体族。
/// face 为可选的指定字形（PostScript 名），由 SubtitleLineStyle 单独保存；未安装的字体族或字形保留选择，渲染时逐级回退。
struct SubtitleFont: Codable, Hashable {
    var family: String?
    var face: String?

    static let system = SubtitleFont(family: nil)
    /// 常用快捷项，仅显示本机已安装的
    static let common = ["Hiragino Sans GB", "Songti SC", "Kaiti SC", "Yuanti SC", "Avenir Next", "Georgia"]

    struct Entry: Identifiable {
        let family: String
        let label: String
        var id: String { family }
        func matches(_ query: String) -> Bool {
            family.localizedCaseInsensitiveContains(query) || label.localizedCaseInsensitiveContains(query)
        }
    }

    /// 字体族内的一个字形
    struct Face: Identifiable {
        let name: String
        let label: String
        var id: String { name }
    }

    /// 本机全部字体族（含本地化名称），每次读取以反映新装字体
    @MainActor static var installed: [Entry] {
        let manager = NSFontManager.shared
        return manager.availableFontFamilies.map {
            Entry(family: $0, label: manager.localizedName(forFamily: $0, face: nil))
        }
    }

    @MainActor var isInstalled: Bool {
        guard let family else { return true }
        return NSFontManager.shared.availableFontFamilies.contains(family)
    }

    @MainActor var label: String {
        guard let family else { return "系统默认" }
        guard isInstalled else { return "\(family)（未安装）" }
        return NSFontManager.shared.localizedName(forFamily: family, face: nil)
    }

    /// 当前字体族的全部字形
    @MainActor var faces: [Face] {
        guard let family, isInstalled else { return [] }
        return (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { member in
            guard let name = member.first as? String, member.count > 1, let label = member[1] as? String else { return nil }
            return Face(name: name, label: label)
        }
    }

    /// 指定字形时精确使用；否则按字体族取常规或粗体字形。缺字形回退字体族，字体族未安装回退系统字体
    @MainActor func nsFont(size: CGFloat, bold: Bool) -> NSFont {
        if let face, let ns = NSFont(name: face, size: size) { return ns }
        guard let family, isInstalled,
              let ns = NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [],
                                                 weight: bold ? 9 : 5, size: size)
        else { return .systemFont(ofSize: size, weight: bold ? .semibold : .medium) }
        return ns
    }

    init(family: String?, face: String? = nil) {
        self.family = family
        self.face = face
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "system": family = nil
        case "hiragino": family = "Hiragino Sans GB"
        case "songti": family = "Songti SC"
        case "kaiti": family = "Kaiti SC"
        case "yuanti": family = "Yuanti SC"
        case "avenir": family = "Avenir Next"
        case "georgia": family = "Georgia"
        default: family = raw
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(family ?? "system")
    }
}

/// sRGB 颜色（含透明度），以 0xRRGGBBAA 保存。旧版预设名（white 等）仍可解码，且这五色仍按旧名编码。
struct SubtitleColor: Codable, Hashable {
    var rgba: UInt32

    static let white = SubtitleColor(rgba: 0xF5F5F7FF)
    static let silver = SubtitleColor(rgba: 0xDCDDE2FF)
    static let yellow = SubtitleColor(rgba: 0xFFD84DFF)
    static let blue = SubtitleColor(rgba: 0xA9C4FFFF)
    static let mint = SubtitleColor(rgba: 0x92E8C4FF)
    static let orange = SubtitleColor(rgba: 0xFFA94DFF)
    static let pink = SubtitleColor(rgba: 0xFF9EC4FF)

    static let swatches: [(name: String, color: SubtitleColor)] = [
        ("白色", .white), ("银灰", .silver), ("明黄", .yellow), ("冰蓝", .blue),
        ("薄荷", .mint), ("橙色", .orange), ("粉色", .pink),
        ("纯黄", SubtitleColor(rgba: 0xFFFF00FF)), ("纯绿", SubtitleColor(rgba: 0x00FF00FF)),
    ]
    private static let legacyNames: [String: SubtitleColor] = [
        "white": .white, "silver": .silver, "yellow": .yellow, "blue": .blue, "mint": .mint,
    ]

    var color: Color {
        Color(.sRGB, red: Double(rgba >> 24 & 0xFF) / 255, green: Double(rgba >> 16 & 0xFF) / 255,
              blue: Double(rgba >> 8 & 0xFF) / 255, opacity: Double(rgba & 0xFF) / 255)
    }

    init(rgba: UInt32) { self.rgba = rgba }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        func byte(_ v: CGFloat) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        rgba = byte(ns.redComponent) << 24 | byte(ns.greenComponent) << 16 | byte(ns.blueComponent) << 8 | byte(ns.alphaComponent)
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if let legacy = Self.legacyNames[raw] {
            self = legacy
        } else if raw.hasPrefix("#"), let value = UInt32(raw.dropFirst(), radix: 16) {
            rgba = value
        } else {
            self = .white
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let legacy = Self.legacyNames.first { $0.value == self }?.key
        try container.encode(legacy ?? "#" + String(format: "%08X", rgba))
    }
}

struct SubtitleLineStyle: Codable, Equatable {
    var font = SubtitleFont.system
    /// 视频满高（约 1066pt）时的字号；nil 表示沿用旧版 subtitleSize 档位
    var size: Int?
    var color: SubtitleColor
    var bold: Bool

    static let sizeRange = 14...72

    init(font: SubtitleFont = .system, size: Int? = nil, color: SubtitleColor, bold: Bool) {
        self.font = font
        self.size = size
        self.color = color
        self.bold = bold
    }

    /// 旧版数据没有 font、size 键
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        font = try c.decodeIfPresent(SubtitleFont.self, forKey: .font) ?? .system
        font.face = try c.decodeIfPresent(String.self, forKey: .face)
        size = try c.decodeIfPresent(Int.self, forKey: .size)
        color = try c.decode(SubtitleColor.self, forKey: .color)
        bold = try c.decode(Bool.self, forKey: .bold)
    }

    private enum CodingKeys: String, CodingKey { case font, size, color, bold, face }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(font, forKey: .font)
        try c.encodeIfPresent(size, forKey: .size)
        try c.encode(color, forKey: .color)
        try c.encode(bold, forKey: .bold)
        try c.encodeIfPresent(font.face, forKey: .face)
    }

    static func defaults(_ line: SubtitleLine) -> Self {
        line == .translation ? Self(color: .white, bold: true) : Self(color: .silver, bold: false)
    }

    /// 按视频显示高度缩放：小窗口最低保留 57%，同时不超过画面高度的 7.5%
    static func scaled(_ size: Int, forHeight h: CGFloat) -> CGFloat {
        let n = CGFloat(size)
        return min(min(max(n * h / 1066, n * 0.57), n), max(h * 0.075, 12))
    }
}

/// 渲染所需的完整样式；字号已解析为具体数值
struct SubtitleAppearance: Equatable {
    var original: SubtitleLineStyle
    var translation: SubtitleLineStyle
    var background: SubtitleBackground

    subscript(line: SubtitleLine) -> SubtitleLineStyle {
        get { line == .translation ? translation : original }
        set { if line == .translation { translation = newValue } else { original = newValue } }
    }

    /// 预设只改字号、颜色、粗细和背景，保留当前字体
    func applying(_ preset: SubtitlePreset) -> SubtitleAppearance {
        var result = preset.appearance
        result.original.font = original.font
        result.translation.font = translation.font
        return result
    }
}

struct SubtitlePreset: Identifiable {
    let id: String
    let name: String
    let appearance: SubtitleAppearance

    static let all: [SubtitlePreset] = [
        SubtitlePreset(id: "outline", name: "经典描边", appearance: SubtitleAppearance(
            original: .init(size: 29, color: .silver, bold: false),
            translation: .init(size: 32, color: .white, bold: true), background: .outline)),
        SubtitlePreset(id: "box", name: "柔和底框", appearance: SubtitleAppearance(
            original: .init(size: 29, color: .silver, bold: false),
            translation: .init(size: 32, color: .white, bold: true), background: .box)),
        SubtitlePreset(id: "bold", name: "醒目大字", appearance: SubtitleAppearance(
            original: .init(size: 34, color: .white, bold: true),
            translation: .init(size: 42, color: .yellow, bold: true), background: .outline)),
    ]
}

/// 字幕样式由播放画面和设置预览共用。未写入的键保持旧版默认，启动时不写偏好。
struct SubtitleStyleStore: DynamicProperty {
    @AppStorage(AppSettings.Key.subtitleSize) private var legacySize = SubtitleSize.medium
    @AppStorage(AppSettings.Key.subtitleBackgroundStyle) var background = SubtitleBackground.outline
    @AppStorage(AppSettings.Key.translationOnTop) var translationOnTop = false
    @AppStorage(AppSettings.Key.subtitleBottomOffset) private var storedOffset = Self.defaultOffset
    @AppStorage(AppSettings.Key.subtitleOriginalStyle) private var originalData = Data()
    @AppStorage(AppSettings.Key.subtitleTranslationStyle) private var translationData = Data()

    static let defaultOffset = 50
    static let offsetRange = 0...200

    /// 视频满高（1000pt）时字幕距画面底边的距离；小窗口按比例缩小，最低 64%
    var bottomOffset: Int {
        get { min(max(storedOffset, Self.offsetRange.lowerBound), Self.offsetRange.upperBound) }
        nonmutating set { storedOffset = min(max(newValue, Self.offsetRange.lowerBound), Self.offsetRange.upperBound) }
    }

    func bottomInset(forHeight h: CGFloat) -> CGFloat {
        let n = CGFloat(bottomOffset)
        return min(max(n * h / 1000, n * 0.64), h * 0.25)
    }

    var appearance: SubtitleAppearance {
        get {
            SubtitleAppearance(original: resolved(.original), translation: resolved(.translation), background: background)
        }
        nonmutating set {
            for line in SubtitleLine.allCases { setStyle(newValue[line], for: line) }
            background = newValue.background
        }
    }

    func setStyle(_ style: SubtitleLineStyle, for line: SubtitleLine) {
        var style = style
        style.size = style.size.map { min(max($0, SubtitleLineStyle.sizeRange.lowerBound), SubtitleLineStyle.sizeRange.upperBound) }
        let data = (try? JSONEncoder().encode(style)) ?? Data()
        if line == .translation { translationData = data } else { originalData = data }
    }

    private func resolved(_ line: SubtitleLine) -> SubtitleLineStyle {
        let data = line == .translation ? translationData : originalData
        var style = (try? JSONDecoder().decode(SubtitleLineStyle.self, from: data)) ?? .defaults(line)
        if style.size == nil {
            let points = Double(legacySize.points)
            style.size = Int((line == .translation ? points : points * 0.9).rounded())
        }
        return style
    }

    /// 恢复全部样式默认值；不改显示模式
    func reset() {
        legacySize = .medium
        background = .outline
        translationOnTop = false
        storedOffset = Self.defaultOffset
        originalData = Data()
        translationData = Data()
    }
}
