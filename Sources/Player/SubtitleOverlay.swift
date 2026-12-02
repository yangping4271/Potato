import AppKit
import CoreText
import SwiftUI

struct SubtitleOverlay: View {
    let model: PlayerModel
    let videoWidth: CGFloat
    let videoHeight: CGFloat

    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    private var store = SubtitleStyleStore()

    var body: some View {
        SubtitleCaption(original: model.currentOriginal,
                        translation: model.currentTranslation,
                        translationPlaceholder: model.isCurrentSegmentTranslating ? "正在翻译当前片段…" : nil,
                        mode: mode, appearance: store.appearance, translationOnTop: store.translationOnTop,
                        videoWidth: videoWidth, videoHeight: videoHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            // 位置只取决于画面与字幕设置，与控制栏显隐、拖动无关；重叠时控制栏在上层
            .padding(.bottom, store.bottomInset(forHeight: videoHeight))
            .allowsHitTesting(false)
    }
}

/// 字幕渲染器，播放画面、设置预览与预设卡片共用
struct SubtitleCaption: View {
    let original: String?
    let translation: String?
    var translationPlaceholder: String? = nil
    let mode: SubtitleMode
    let appearance: SubtitleAppearance
    let translationOnTop: Bool
    let videoWidth: CGFloat
    let videoHeight: CGFloat

    private var maxWidth: CGFloat { min(videoWidth * 0.84, 1100) }

    var body: some View {
        let original = (mode == .bilingual || mode == .original) ? self.original : nil
        let translation = (mode == .bilingual || mode == .translation) ? self.translation : nil
        let placeholder = (mode == .bilingual || mode == .translation) && translation == nil ? translationPlaceholder : nil
        let box = appearance.background == .box
        VStack(spacing: 4) {
            if translationOnTop {
                translationSlot(translation, placeholder: placeholder)
                line(original, .original)
            } else {
                line(original, .original)
                translationSlot(translation, placeholder: placeholder)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, box ? 10 : 0)
        .padding(.vertical, box ? 6 : 0)
        // 底框贴合文字宽度，换行上限仍为画面宽度的 84%
        .background(box ? Color.playerCanvas.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .frame(maxWidth: maxWidth)
        .opacity(original == nil && translation == nil && placeholder == nil ? 0 : 1)
    }

    @ViewBuilder
    private func translationSlot(_ text: String?, placeholder: String?) -> some View {
        if let text {
            line(text, .translation)
        } else if let placeholder {
            let style = appearance[.translation]
            let size = max(12, SubtitleLineStyle.scaled(style.size ?? 32, forHeight: videoHeight) * 0.62)
            Text(placeholder)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(style.color.color.opacity(0.65))
                .padding(.horizontal, 8)
                .modifier(SubtitleOutline(enabled: appearance.background == .outline))
        }
    }

    @ViewBuilder
    private func line(_ text: String?, _ line: SubtitleLine) -> some View {
        if let text {
            let style = appearance[line]
            let size = SubtitleLineStyle.scaled(style.size ?? 32, forHeight: videoHeight)
            let nsFont = style.font.nsFont(size: size, bold: style.bold)
            // 可用宽度 = 最大宽度 − 底框内边距 − Text 自身水平内边距
            let available = maxWidth - (appearance.background == .box ? 20 : 0) - 16
            Text(SubtitleBalancer.balanced(text, font: nsFont, width: available))
                .font(Font(nsFont as CTFont))
                .foregroundStyle(style.color.color)
                .lineLimit(2)
                .padding(.horizontal, 8)
                .modifier(SubtitleOutline(enabled: appearance.background == .outline))
        }
    }
}

private struct SubtitleOutline: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content
                .shadow(color: Color.playerCanvas.opacity(0.7), radius: 0, x: -1, y: 0)
                .shadow(color: Color.playerCanvas.opacity(0.7), radius: 0, x: 1, y: 0)
                .shadow(color: Color.playerCanvas.opacity(0.7), radius: 0, x: 0, y: -1)
                .shadow(color: Color.playerCanvas.opacity(0.7), radius: 0, x: 0, y: 1)
                .shadow(color: Color.playerCanvas.opacity(0.6), radius: 3, x: 0, y: 1)
        } else { content }
    }
}

/// 在原本需要两行时，寻找能让两行都放得下的最窄宽度。
enum SubtitleBalancer {
    /// 预留的实际排版误差（SwiftUI 与 CoreText 度量的细微差别）
    private static let slack: CGFloat = 2

    static func balanced(_ text: String, font: NSFont, width availableWidth: CGFloat) -> String {
        let width = availableWidth - slack
        guard width > 0, !text.isEmpty, !text.contains(where: \.isNewline) else { return text }
        let ns = text as NSString
        let length = ns.length
        let typesetter = CTTypesetterCreateWithAttributedString(
            NSAttributedString(string: text, attributes: [.font: font]))
        func fit(_ start: Int, _ w: CGFloat) -> Int { start + CTTypesetterSuggestLineBreak(typesetter, start, Double(w)) }

        guard fit(0, availableWidth) < length else { return text }
        let firstAtMax = fit(0, width)
        guard firstAtMax > 0, fit(firstAtMax, width) >= length else { return text }
        // 二分：两行都放得下的最小宽度
        var lo: CGFloat = 1, hi = width
        while hi - lo > 0.5 {
            let mid = (lo + hi) / 2
            let b = fit(0, mid)
            if b > 0, b < length, fit(b, mid) >= length { hi = mid } else { lo = mid }
        }
        let b = fit(0, hi)
        guard b > 0, b < length else { return text }
        let first = ns.substring(to: b).trimmingCharacters(in: .whitespaces)
        let second = ns.substring(from: b).trimmingCharacters(in: .whitespaces)
        guard !first.isEmpty, !second.isEmpty else { return text }
        return first + "\n" + second
    }
}
