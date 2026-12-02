import AppKit
import CoreText
import NaturalLanguage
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
                .fixedSize(horizontal: false, vertical: true)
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

/// 语义优先的两行换行：
/// 单行放得下则不换行；需要折两行时，若标点后折行且两行比例不太悬殊，优先在标点后断开；
/// 否则在词边界（英文空格、中文 NLTokenizer）中选最均衡位置，避免把词劈开。
enum SubtitleBalancer {
    /// 预留的实际排版误差（SwiftUI 与 CoreText 度量的细微差别）
    private static let slack: CGFloat = 4
    /// 标点折行时允许的最小短行占比（宽松区间，约 1:3 以内即可）
    private static let minPunctuationBalanceRatio: CGFloat = 0.25

    private static let breakPunctuation = Set<Character>(",，、。！？；：.!?;:—")
    private static let noLeadingChars = Set<Character>(",，、。！？；：.?!;:)）】》」』”’\"%")

    static func balanced(_ text: String, font: NSFont, width availableWidth: CGFloat) -> String {
        let maxLineWidth = availableWidth - slack
        guard maxLineWidth > 0, !text.isEmpty, !text.contains(where: \.isNewline) else { return text }
        guard lineWidth(text, font: font) > maxLineWidth else { return text }

        if let byPunctuation = pickMostBalanced(
            in: text,
            breaks: punctuationBreaks(in: text),
            font: font,
            maxLineWidth: maxLineWidth,
            minRatio: minPunctuationBalanceRatio
        ) {
            return byPunctuation
        }

        if let byWord = pickMostBalanced(
            in: text,
            breaks: wordBreaks(in: text),
            font: font,
            maxLineWidth: maxLineWidth,
            minRatio: 0
        ) {
            return byWord
        }

        return text
    }

    private static func pickMostBalanced(in text: String,
                                         breaks: [String.Index],
                                         font: NSFont,
                                         maxLineWidth: CGFloat,
                                         minRatio: CGFloat) -> String? {
        var best: String?
        var bestDiff = CGFloat.infinity

        for index in breaks {
            let first = String(text[..<index]).trimmingCharacters(in: .whitespaces)
            let second = String(text[index...]).trimmingCharacters(in: .whitespaces)
            guard !first.isEmpty, !second.isEmpty else { continue }
            if let lead = second.first, noLeadingChars.contains(lead) { continue }

            let w1 = lineWidth(first, font: font)
            let w2 = lineWidth(second, font: font)
            guard w1 <= maxLineWidth, w2 <= maxLineWidth else { continue }

            let total = max(w1 + w2, 1)
            if minRatio > 0, min(w1, w2) / total < minRatio { continue }

            let diff = abs(w1 - w2)
            if diff < bestDiff {
                bestDiff = diff
                best = first + "\n" + second
            }
        }
        return best
    }

    private static func punctuationBreaks(in text: String) -> [String.Index] {
        var result: [String.Index] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            let next = text.index(after: idx)
            if breakPunctuation.contains(ch), next < text.endIndex {
                let insideDot = ch == "." && idx > text.startIndex
                    && isAlphaNum(text[text.index(before: idx)]) && isAlphaNum(text[next])
                let numericComma = ch == "," && idx > text.startIndex
                    && text[text.index(before: idx)].isNumber && text[next].isNumber
                if !insideDot && !numericComma {
                    result.append(next)
                }
            }
            idx = next
        }
        return result
    }

    private static func wordBreaks(in text: String) -> [String.Index] {
        var set = Set<String.Index>()

        // 英文/空白词边界
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx].isWhitespace {
                set.insert(idx)
            }
            idx = text.index(after: idx)
        }

        // 中文自然分词边界
        if containsCJK(text) {
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                if range.upperBound < text.endIndex {
                    set.insert(range.upperBound)
                }
                return true
            }
        }

        return set.sorted()
    }

    private static func lineWidth(_ text: String, font: NSFont) -> CGFloat {
        let attr = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private static func isAlphaNum(_ c: Character) -> Bool {
        c.isLetter || c.isNumber
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }
}
