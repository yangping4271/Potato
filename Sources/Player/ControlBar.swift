import SwiftUI

struct ControlBar: View {
    let model: PlayerModel
    @Binding var subtitlesOpen: Bool
    @Binding var showPanel: Bool
    @Binding var hovering: Bool
    @Binding var dragging: Bool
    @Binding var menuOpen: Bool
    let isFullscreen: Bool
    let videoWidth: CGFloat
    let onFullscreen: () -> Void
    let onEscape: () -> Void

    @AppStorage(AppSettings.Key.volume) private var volume = 1.0
    @AppStorage(AppSettings.Key.muted) private var muted = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var scrubbing = false
    @State private var scrubValue = 0.0
    @State private var hoverTime: Double?
    @State private var hoverX: CGFloat = 0

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        VStack(spacing: 4) {
            progress
            if videoWidth < 500 {
                ScrollView(.horizontal) { buttons }.scrollIndicators(.hidden)
            } else {
                buttons
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.controlText)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(reduceTransparency ? Color.controlBackgroundOpaque : Color.controlBackground,
                    in: RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in menuOpen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in menuOpen = false }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
                icon(model.isPlaying ? "pause.fill" : "play.fill", help: "播放/暂停 (Space)") { model.togglePlay() }
                icon("gobackward.10", help: "后退 10 秒 (J)") { model.skip(by: -10) }
                icon("goforward.10", help: "前进 10 秒 (L)") { model.skip(by: 10) }
                icon(muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", help: "静音/恢复 (M)") {
                    if muted && volume == 0 { volume = 1 }
                    muted.toggle()
                }
                if videoWidth >= 720 { volumeSlider }
                Text("\(formatTime(scrubbing ? scrubValue : model.currentTime)) / \(formatTime(model.duration))")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.controlTextSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Menu {
                    ForEach(Self.rates, id: \.self) { r in
                        Button { model.setRate(r) } label: {
                            if model.rate == r { Label(rateLabel(r), systemImage: "checkmark") }
                            else { Text(rateLabel(r)) }
                        }
                    }
                } label: { Text(rateLabel(model.rate)).font(.system(size: 12, weight: .medium, design: .monospaced)).frame(minWidth: 32) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("播放速度 ([ / ])")
                icon("captions.bubble", help: "字幕 (S)") { subtitlesOpen.toggle() }
                    .popover(isPresented: $subtitlesOpen, arrowEdge: .top) {
                        SubtitleMenu(model: model)
                            .focusable().focusEffectDisabled()
                            .onKeyPress(.escape) { onEscape(); return .handled }
                    }
                icon("sidebar.right", help: "文稿 (T)", active: showPanel) { showPanel.toggle() }
                icon(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                     help: isFullscreen ? "退出全屏 (F)" : "全屏 (F)", action: onFullscreen)
            }
            .frame(height: 36)
    }

    private var volumeSlider: some View {
        Slider(value: Binding(get: { muted ? 0 : volume }, set: {
            if $0 == 0 { muted = true }
            else { volume = $0; muted = false }
        }), in: 0...1) { editing in
            dragging = editing
        }
        .frame(width: 88)
        .help("音量")
    }

    private var progress: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let fraction = CGFloat((scrubbing ? scrubValue : model.currentTime) / max(0.1, model.duration))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.progressTrack)
                    .frame(height: hoverTime == nil && !scrubbing ? 3 : 5)
                Capsule().fill(Color.progressPlayed)
                    .frame(width: max(0, min(width, width * fraction)), height: hoverTime == nil && !scrubbing ? 3 : 5)
                if hoverTime != nil || scrubbing {
                    Circle().fill(Color.controlText).frame(width: 12, height: 12)
                        .offset(x: max(0, min(width - 12, width * fraction - 6)))
                }
                if let time = hoverTime ?? (scrubbing ? scrubValue : nil) {
                    Text(formatTime(time))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .padding(.horizontal, 8).frame(height: 26)
                        .background(Color.previewBubble, in: RoundedRectangle(cornerRadius: 6))
                        .offset(x: max(8, min(width - 58, hoverX - 25)), y: -27)
                }
            }
            .frame(height: 20)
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
        .frame(height: 20)
    }

    private func icon(_ symbol: String, help: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15))
                .foregroundStyle(active ? Color.accent : Color.controlText)
                .frame(width: isFullscreen ? 36 : 32, height: isFullscreen ? 36 : 32)
                .contentShape(Rectangle())
        }.help(help)
    }

    private func rateLabel(_ value: Float) -> String { String(format: "%g×", value) }
}
