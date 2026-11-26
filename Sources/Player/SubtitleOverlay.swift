import SwiftUI

struct SubtitleOverlay: View {
    let model: PlayerModel
    let videoWidth: CGFloat
    let videoHeight: CGFloat
    let bottomInset: CGFloat

    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    @AppStorage(AppSettings.Key.subtitleSize) private var size = SubtitleSize.medium
    @AppStorage(AppSettings.Key.subtitleBackgroundStyle) private var background = SubtitleBackground.outline
    @AppStorage(AppSettings.Key.translationOnTop) private var translationOnTop = false

    var body: some View {
        let original = (mode == .bilingual || mode == .original) ? model.currentOriginal : nil
        let translation = (mode == .bilingual || mode == .translation) ? model.currentTranslation : nil
        let base = size.baseSize(forHeight: videoHeight)
        VStack(spacing: 4) {
            if translationOnTop {
                line(translation, size: base, weight: .semibold, opacity: 1)
                line(original, size: base * 0.9, weight: .medium, opacity: 0.9)
            } else {
                line(original, size: base * 0.9, weight: .medium, opacity: 0.9)
                line(translation, size: base, weight: .semibold, opacity: 1)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: min(videoWidth * 0.84, 1100))
        .padding(.horizontal, background == .box ? 10 : 0)
        .padding(.vertical, background == .box ? 6 : 0)
        .background(background == .box ? Color.playerCanvas.opacity(0.6) : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .opacity(original == nil && translation == nil ? 0 : 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 0)
        .padding(.bottom, bottomInset)
        .animation(.easeOut(duration: 0.18), value: bottomInset)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func line(_ text: String?, size: CGFloat, weight: Font.Weight, opacity: Double) -> some View {
        if let text {
            Text(text)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(Color.controlText.opacity(opacity))
                .lineLimit(2)
                .padding(.horizontal, 8)
                .modifier(SubtitleOutline(enabled: background == .outline))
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
