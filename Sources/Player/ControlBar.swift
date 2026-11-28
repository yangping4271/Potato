import SwiftUI

struct ControlBar: View {
    let model: PlayerModel
    @Binding var subtitlesOpen: Bool
    @Binding var dragging: Bool
    let isFullscreen: Bool
    let viewport: CGSize
    let size: CGSize
    @Binding var offset: CGSize
    let onFullscreen: () -> Void
    let onEscape: () -> Void

    @AppStorage(AppSettings.Key.volume) private var volume = 1.0
    @AppStorage(AppSettings.Key.muted) private var muted = false
    @State private var scrubbing = false
    @State private var scrubValue = 0.0
    @State private var hoverTime: Double?
    @State private var hoverX: CGFloat = 0

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    static func rateLabel(_ value: Float) -> String { String(format: "%g×", value) }
    static let maxWidth: CGFloat = 500
    static let margin: CGFloat = 16
    private static let horizontalPadding: CGFloat = 14

    static func width(in viewport: CGSize) -> CGFloat { max(0, min(maxWidth, viewport.width - 2 * margin)) }

    static let topInset: CGFloat = 44

    /// 默认位置：右边缘留边距，垂直中心在画面 2/3 高度处（相对左上角的 y）
    static func defaultY(viewport: CGSize, size: CGSize) -> CGFloat {
        let lo = topInset, hi = max(lo, viewport.height - size.height - margin)
        return min(hi, max(lo, viewport.height * 2 / 3 - size.height / 2))
    }

    /// offset 相对默认位置（右侧、2/3 高度）；双向限制在画面内并保留边距
    static func clamp(_ offset: CGSize, viewport: CGSize, size: CGSize) -> CGSize {
        let y0 = defaultY(viewport: viewport, size: size)
        let left = max(0, viewport.width - size.width - 2 * margin)
        let minY = topInset - y0, maxY = max(minY, viewport.height - size.height - margin - y0)
        return CGSize(width: min(0, max(-left, offset.width)), height: min(maxY, max(minY, offset.height)))
    }

    @State private var dragStart: CGSize?
    private var barWidth: CGFloat { Self.width(in: viewport) }

    /// 上排是播放操作，下排是进度和时长。
    var body: some View {
        VStack(spacing: 2) {
            buttons
            progressRow
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.controlText)
        .shadow(color: Color.playerCanvas.opacity(0.35), radius: 1.5)
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(width: barWidth)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            PlaybackChrome(cornerRadius: 18)
                .contentShape(shape)
                .gesture(moveGesture)
        }
    }

    /// 只挂在背景上：按钮、进度条、滑块、菜单在前景先响应，空白处才拖动
    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = Self.clamp(offset, viewport: viewport, size: size)
                    dragging = true
                }
                let start = dragStart ?? .zero
                offset = Self.clamp(CGSize(width: start.width + value.translation.width,
                                           height: start.height + value.translation.height),
                                    viewport: viewport, size: size)
            }
            .onEnded { _ in dragStart = nil; dragging = false }
    }

    /// 播放键位于整条栏的正中；音量在左，设置与全屏在右
    private var buttons: some View {
        let skipWidth: CGFloat = 40
        let playWidth: CGFloat = 48
        let transportSpacing: CGFloat = 6
        let transportWidth = 2 * skipWidth + playWidth + 2 * transportSpacing
        let sideWidth = max(0, (barWidth - 2 * Self.horizontalPadding - transportWidth) / 2)

        return HStack(spacing: 0) {
            HStack(spacing: 4) {
                icon(muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",
                     help: muted ? "取消静音 (M)" : "静音 (M)") {
                    if muted && volume == 0 { volume = 1 }
                    muted.toggle()
                }
                if barWidth >= 440 { volumeSlider }
            }
            .frame(width: sideWidth)

            HStack(spacing: transportSpacing) {
                icon("gobackward.10", help: "后退 10 秒 (J)", size: 19, box: skipWidth) { model.skip(by: -10) }
                icon(model.isPlaying ? "pause.fill" : "play.fill", help: model.isPlaying ? "暂停 (Space)" : "播放 (Space)",
                     size: 28, box: playWidth) { model.togglePlay() }
                icon("goforward.10", help: "前进 10 秒 (L)", size: 19, box: skipWidth) { model.skip(by: 10) }
            }

            HStack(spacing: 4) {
                icon("gearshape", help: "播放设置 (S)") { subtitlesOpen.toggle() }
                    .popover(isPresented: $subtitlesOpen, arrowEdge: .top) {
                        SubtitleMenu(model: model, onClose: { subtitlesOpen = false })
                            .focusable().focusEffectDisabled()
                            .onKeyPress(.escape) { onEscape(); return .handled }
                    }
                icon(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                     help: isFullscreen ? "退出全屏 (F)" : "全屏 (F)", action: onFullscreen)
            }
            .frame(width: sideWidth)
        }
        .frame(height: 48)
    }

    private var volumeSlider: some View {
        Slider(value: Binding(get: { muted ? 0 : volume }, set: {
            if $0 == 0 { muted = true }
            else { volume = $0; muted = false }
        }), in: 0...1) { editing in
            dragging = editing
        }
        .controlSize(.small)
        .tint(Color.controlText)
        .frame(width: 72)
        .environment(\.colorScheme, .dark)
        .help("音量")
        .accessibilityLabel("音量")
    }

    private var progressRow: some View {
        HStack(spacing: 10) {
            timeLabel(scrubbing ? scrubValue : model.currentTime)
                .accessibilityLabel("已播放 \(formatTime(scrubbing ? scrubValue : model.currentTime))")
            progress
            timeLabel(model.duration)
                .accessibilityLabel("总时长 \(formatTime(model.duration))")
        }
        .frame(height: 22)
    }

    private func timeLabel(_ time: Double) -> some View {
        Text(formatTime(time))
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(Color.controlText.opacity(0.8))
            .lineLimit(1)
            .fixedSize()
            .allowsHitTesting(false)
    }

    private var progress: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let fraction = CGFloat((scrubbing ? scrubValue : model.currentTime) / max(0.1, model.duration))
            let active = hoverTime != nil || scrubbing
            ZStack(alignment: .leading) {
                Capsule().fill(Color.controlText.opacity(0.26))
                    .frame(height: active ? 6 : 4)
                Capsule().fill(Color.progressPlayed)
                    .frame(width: max(0, min(width, width * fraction)), height: active ? 6 : 4)
                Circle().fill(Color.controlText).frame(width: active ? 12 : 8, height: active ? 12 : 8)
                    .shadow(color: Color.playerCanvas.opacity(0.3), radius: 2)
                    .offset(x: max(0, min(width - (active ? 12 : 8), width * fraction - (active ? 6 : 4))))
                if let time = hoverTime ?? (scrubbing ? scrubValue : nil) {
                    Text(formatTime(time))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .padding(.horizontal, 8).frame(height: 26)
                        .background { PlaybackChrome(cornerRadius: 6) }
                        .offset(x: max(0, min(width - 58, hoverX - 25)), y: -30)
                }
            }
            .frame(height: 22)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverX = point.x
                    hoverTime = model.duration * min(1, max(0, point.x / width))
                case .ended: hoverTime = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !scrubbing { scrubbing = true; dragging = true }
                    hoverX = value.location.x
                    scrubValue = model.duration * min(1, max(0, value.location.x / width))
                }
                .onEnded { value in
                    model.seek(to: model.duration * min(1, max(0, value.location.x / width)))
                    scrubbing = false; dragging = false
                })
            .help("播放进度")
        }
        .frame(height: 22)
        .accessibilityElement()
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(formatTime(model.currentTime)) / \(formatTime(model.duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.skip(by: 10)
            case .decrement: model.skip(by: -10)
            @unknown default: break
            }
        }
    }

    private func icon(_ symbol: String, help: String, size: CGFloat = 15, box: CGFloat? = nil,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .medium))
                .foregroundStyle(Color.controlText)
                .frame(width: box ?? (isFullscreen ? 36 : 32), height: box ?? (isFullscreen ? 36 : 32))
                .contentShape(Rectangle())
        }
        .help(help)
        .accessibilityLabel(help.components(separatedBy: " (").first ?? help)
    }

}

/// 视频上的浮层底板。使用原生透明玻璃，淡色调帮助浅色控件维持对比。
struct PlaybackChrome: View {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = colorScheme == .dark
        if reduceTransparency {
            shape.fill(Color.playerCanvas)
                .overlay { shape.fill(Color.controlHover) }
                .overlay { shape.strokeBorder(Color.controlText.opacity(0.16), lineWidth: 0.5) }
        } else if #available(macOS 26, *) {
            Color.clear
                .glassEffect(.clear.tint(Color.playerCanvas.opacity(dark ? 0.42 : 0.16)), in: shape)
                .environment(\.colorScheme, .dark)
        } else {
            shape.fill(LinearGradient(colors: [Color.playerCanvas.opacity(dark ? 0.42 : 0.30),
                                               Color.playerCanvas.opacity(dark ? 0.58 : 0.46)],
                                      startPoint: .top, endPoint: .bottom))
                .overlay { shape.strokeBorder(Color.controlText.opacity(0.16), lineWidth: 0.5) }
                .shadow(color: Color.playerCanvas.opacity(0.22), radius: 10, y: 3)
        }
    }
}
