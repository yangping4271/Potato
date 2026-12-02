import AppKit
import SwiftUI

extension FocusedValues {
    @Entry var playerModel: PlayerModel?
}

/// 仅拦截全屏演示选项以自动隐藏菜单栏与 Dock，其余 `NSWindowDelegate` 回调透传给 SwiftUI 原生 delegate。
@MainActor
private final class FullScreenDelegateProxy: NSObject, NSWindowDelegate {
    weak var forward: (any NSWindowDelegate)?

    init(forward: (any NSWindowDelegate)?) {
        self.forward = forward
    }

    func window(_ window: NSWindow,
                willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar, .autoHideDock]
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return forward?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let forward, forward.responds(to: aSelector) { return forward }
        return super.forwardingTarget(for: aSelector)
    }
}

private struct WindowGrabber: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class GrabView: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            let current = window
            Task { @MainActor in onWindow?(current) }
        }
    }

    func makeNSView(context: Context) -> GrabView {
        let view = GrabView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: GrabView, context: Context) {}
}

struct PlayerWindow: View {
    let itemID: UUID
    @Environment(Library.self) private var library
    @Environment(SubtitlePipeline.self) private var pipeline
    @Environment(LibraryNavigation.self) private var navigation

    /// 播放时窗口最小内容尺寸；资料库的 880×560 只在资料库界面生效
    static let minSize = CGSize(width: 400, height: 240)

    var body: some View {
        if let item = library.items.first(where: { $0.id == itemID }) {
            PlayerContent(item: item, library: library, pipeline: pipeline)
        } else {
            ContentUnavailableView {
                Label("找不到这个视频", systemImage: "film")
            } description: {
                Text("它可能已从资料库移除。")
            } actions: {
                Button("返回资料库") { navigation.closePlayer() }
            }
        }
    }
}

private struct PlayerContent: View {
    let item: LibraryItem
    @State private var model: PlayerModel
    @Environment(Library.self) private var library
    @Environment(LibraryNavigation.self) private var navigation
    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    @AppStorage(AppSettings.Key.fullscreenOnOpen) private var fullscreenOnOpen = false
    @AppStorage(AppSettings.Key.volume) private var volume = 1.0
    @AppStorage(AppSettings.Key.muted) private var muted = false

    @State private var chromeVisible = false
    @State private var subtitlesOpen = false
    @State private var dragging = false
    @State private var hideTask: Task<Void, Never>?
    @State private var lastPointerLocation = NSPoint.zero
    @State private var lastHoverPoint: CGPoint?
    @State private var window: NSWindow?
    @State private var delegateProxy: FullScreenDelegateProxy?
    @State private var saved: SavedWindow?
    @State private var didFit = false
    @State private var monitor: Any?
    @State private var outsideMonitor: Any?
    @State private var didAutoFullscreen = false
    @State private var isFullscreen = false
    @State private var barSize = CGSize(width: ControlBar.maxWidth, height: 86)
    /// 控制栏相对默认位置（右侧、2/3 高度）的偏移，仅在本窗口生命周期内记住
    @State private var barOffset = CGSize.zero

    init(item: LibraryItem, library: Library, pipeline: SubtitlePipeline) {
        self.item = item
        _model = State(initialValue: PlayerModel(item: item, library: library, pipeline: pipeline))
    }

    var body: some View {
        videoArea
        .background(Color.playerChrome)
        .frame(minWidth: PlayerWindow.minSize.width, minHeight: PlayerWindow.minSize.height)
        .focusedSceneValue(\.playerModel, model)
        .navigationTitle(displayName)
        .toolbar(.hidden, for: .windowToolbar)
        .background(WindowGrabber { configureWindow($0) })
        .onAppear {
            model.start()
            model.applyVolume(volume, muted: muted)
            installMonitor()
            lastPointerLocation = NSEvent.mouseLocation
            scheduleHide()
        }
        .onDisappear {
            model.stop()
            hideTask?.cancel()
            hideTask = nil
            NSCursor.setHiddenUntilMouseMoves(false)
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
            monitor = nil
            outsideMonitor = nil
            restoreWindow()
        }
        .onChange(of: library.revision) { model.reloadSubtitles() }
        .onChange(of: model.isPlaying) { _, playing in
            if playing {
                scheduleHide()
            } else {
                hideTask?.cancel()
                NSCursor.setHiddenUntilMouseMoves(false)
                if let window, pointerIsInside(window) { chromeVisible = true }
            }
        }
        .onChange(of: subtitlesOpen) { _, open in
            if open { wake(schedule: false) }
            else { scheduleHide() }
        }
        .onChange(of: dragging) { _, active in
            if active { wake(schedule: false) }
            else { syncChromeToPointer(); scheduleHide() }
        }
        .onChange(of: chromeVisible) { setTrafficLights(chromeVisible) }
        .onChange(of: volume) { model.applyVolume(volume, muted: muted) }
        .onChange(of: muted) { model.applyVolume(volume, muted: muted) }
        .onChange(of: model.presentationSize) { fitWindow(); updateAspectLock() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            setTrafficLights(true)
            isFullscreen = true
            window?.contentResizeIncrements = NSSize(width: 1, height: 1)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            lastPointerLocation = NSEvent.mouseLocation
            syncChromeToPointer()
            scheduleHide()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            isFullscreen = false
            // 从全屏打开播放器时，退出全屏后 AppKit 恢复的才是资料库窗口尺寸
            if saved?.frame == nil { saved?.frame = window?.frame }
            if !didFit { fitWindow() }
            updateAspectLock()
            setTrafficLights(chromeVisible)
            NSCursor.setHiddenUntilMouseMoves(false)
            syncChromeToPointer()
            scheduleHide()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            syncChromeToPointer()
        }
    }

    private var videoArea: some View {
        GeometryReader { geo in
            let rect = videoRect(in: geo.size)
            ZStack {
                // 画面比例与窗口不一致时（极端比例、全屏）统一用深色留边
                Color.playerCanvas
                VideoSurface(player: model.player)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).exclusively(before: TapGesture(count: 1)).onEnded { value in
                        switch value {
                        case .first: toggleFullscreen()
                        case .second: model.togglePlay()
                        }
                    })
                    .simultaneousGesture(WindowDragGesture(), isEnabled: !isFullscreen)
                SubtitleOverlay(model: model, videoWidth: rect.width, videoHeight: rect.height)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                if chromeVisible {
                    titleBar
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                    closeButton
                        .padding(.leading, isFullscreen ? 16 : 12)
                        .padding(.top, isFullscreen ? 16 : Self.titlebarHeight + 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .transition(.opacity)
                    ControlBar(model: model, subtitlesOpen: $subtitlesOpen,
                               dragging: $dragging,
                               isFullscreen: isFullscreen,
                               viewport: geo.size, size: barSize, offset: $barOffset,
                               onFullscreen: toggleFullscreen, onEscape: escape)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { barSize = $0 }
                        .offset(shownOffset(in: geo.size))
                        .padding(.top, ControlBar.defaultY(viewport: geo.size, size: barSize))
                        .padding(.trailing, ControlBar.margin)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: chromeVisible)
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    if lastHoverPoint != point {
                        lastHoverPoint = point
                        wake()
                    }
                case .ended:
                    lastHoverPoint = nil
                    syncChromeToPointer()
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }

    static let titlebarHeight: CGFloat = 28

    /// 进入播放器前的窗口状态，返回资料库时恢复
    struct SavedWindow {
        var frame: NSRect?
        let fullSize: Bool
        let transparent: Bool
        let titleVisibility: NSWindow.TitleVisibility
        let separator: NSTitlebarSeparatorStyle
        let increments: NSSize
        weak var delegate: (any NSWindowDelegate)?
    }

    /// 原始文件名（含扩展名）；旧条目没有 sourcePath 时退回标题 + 本地视频扩展名
    private var displayName: String {
        let name = (item.sourcePath as NSString).lastPathComponent
        if !name.isEmpty { return name }
        let ext = item.videoURL.pathExtension
        return ext.isEmpty || item.title.hasSuffix("." + ext) ? item.title : "\(item.title).\(ext)"
    }

    /// 居中文件名，与红绿灯同一行；顶部渐变只为文字提供对比，不拦截点击
    private var titleBar: some View {
        let scrim = Color.playerCanvas
        return Text(displayName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.controlText)
            .shadow(color: scrim.opacity(0.6), radius: 3)
            .lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, 84)
            .frame(maxWidth: .infinity)
            .frame(height: Self.titlebarHeight)
            .padding(.top, isFullscreen ? 12 : 0)
            .padding(.bottom, 36)
            .background(LinearGradient(colors: [scrim.opacity(0.45), scrim.opacity(0)], startPoint: .top, endPoint: .bottom))
            .accessibilityAddTraits(.isHeader)
    }

    private var closeButton: some View {
        Button { navigation.closePlayer() } label: {
            Label("关闭", systemImage: "xmark")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.controlText)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background { PlaybackChrome(cornerRadius: 8) }
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .help("关闭播放并返回资料库")
    }

    private func setTrafficLights(_ visible: Bool) {
        guard let window, !isFullscreen else { return }
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.animator().alphaValue = visible ? 1 : 0
        }
    }

    private func shownOffset(in viewport: CGSize) -> CGSize {
        ControlBar.clamp(barOffset, viewport: viewport, size: barSize)
    }

    private func videoRect(in viewport: CGSize) -> CGRect {
        let size = model.presentationSize
        guard size.width > 0, size.height > 0, viewport.width > 0, viewport.height > 0 else {
            return CGRect(origin: .zero, size: viewport)
        }
        let scale = min(viewport.width / size.width, viewport.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: (viewport.width - width) / 2, y: (viewport.height - height) / 2,
                      width: width, height: height)
    }

    private func configureWindow(_ candidate: NSWindow?) {
        guard let candidate, window !== candidate, navigation.playingItemID == item.id else { return }
        window = candidate
        isFullscreen = candidate.styleMask.contains(.fullScreen)
        saved = SavedWindow(frame: isFullscreen ? nil : candidate.frame,
                            fullSize: candidate.styleMask.contains(.fullSizeContentView),
                            transparent: candidate.titlebarAppearsTransparent,
                            titleVisibility: candidate.titleVisibility,
                            separator: candidate.titlebarSeparatorStyle,
                            increments: candidate.contentResizeIncrements,
                            delegate: candidate.delegate)
        let proxy = FullScreenDelegateProxy(forward: candidate.delegate)
        delegateProxy = proxy
        candidate.delegate = proxy
        candidate.collectionBehavior.insert(.fullScreenPrimary)
        candidate.styleMask.insert(.fullSizeContentView)
        candidate.titlebarAppearsTransparent = true
        candidate.titleVisibility = .hidden
        candidate.titlebarSeparatorStyle = .none
        fitWindow()
        updateAspectLock()
        syncChromeToPointer()
        setTrafficLights(chromeVisible)
        if fullscreenOnOpen, !isFullscreen, !didAutoFullscreen {
            didAutoFullscreen = true
            Task { @MainActor in
                if navigation.playingItemID == item.id { candidate.toggleFullScreen(nil) }
            }
        }
    }

    /// 窗口化时按视频显示比例调整窗口：保留当前宽度与左上角位置，限制在屏幕可见区域内。
    /// 全屏及其过渡期间不改尺寸；画面始终 resizeAspect，无法贴合时由深色留边承接。
    private func fitWindow() {
        let size = model.presentationSize
        guard let window, !isFullscreen, !window.styleMask.contains(.fullScreen),
              size.width > 0, size.height > 0, let visible = window.screen?.visibleFrame else { return }
        didFit = true
        let aspect = size.width / size.height
        let limit = window.contentRect(forFrameRect: visible).size
        let current = window.contentRect(forFrameRect: window.frame).width
        var videoWidth = min(max(current, PlayerWindow.minSize.width), limit.width, limit.height * aspect)
        videoWidth = max(videoWidth, PlayerWindow.minSize.width)
        let height = min(limit.height, max(PlayerWindow.minSize.height, videoWidth / aspect))
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: videoWidth, height: height))
        frame.origin.x = min(max(window.frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(window.frame.maxY - frame.height, visible.minY), visible.maxY - frame.height)
        guard abs(frame.width - window.frame.width) > 1 || abs(frame.height - window.frame.height) > 1
                || abs(frame.minY - window.frame.minY) > 1 || abs(frame.minX - window.frame.minX) > 1 else { return }
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    /// 比例常规时锁定内容比例，拖动缩放不出现留边；其余情况解除锁定
    private func updateAspectLock() {
        guard let window, !isFullscreen, !window.styleMask.contains(.fullScreen) else { return }
        let size = model.presentationSize
        let aspect = size.height > 0 ? size.width / size.height : 0
        if (0.5...3).contains(aspect) { window.contentAspectRatio = size }
        else { window.contentResizeIncrements = NSSize(width: 1, height: 1) }
    }

    private func restoreWindow() {
        guard let window, let saved else { return }
        self.saved = nil
        if window.delegate === delegateProxy {
            window.delegate = saved.delegate
        }
        delegateProxy = nil
        if !saved.fullSize { window.styleMask.remove(.fullSizeContentView) }
        window.titlebarAppearsTransparent = saved.transparent
        window.titleVisibility = saved.titleVisibility
        window.titlebarSeparatorStyle = saved.separator
        window.contentResizeIncrements = saved.increments
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.alphaValue = 1
        }
        guard var frame = saved.frame, !window.styleMask.contains(.fullScreen), window.isVisible,
              let visible = window.screen?.visibleFrame else { return }
        // 恢复资料库尺寸，但沿用用户在播放期间移动后的左上角
        frame.origin.x = min(max(window.frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(window.frame.maxY - frame.height, visible.minY), visible.maxY - frame.height)
        window.setFrame(frame, display: true, animate: true)
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { _ in
            if let window, !pointerIsInside(window) { hideChrome() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved]) { event in
            guard let window else { return event }
            if event.type == .mouseMoved {
                let loc = NSEvent.mouseLocation
                if event.window === window {
                    if loc != lastPointerLocation {
                        lastPointerLocation = loc
                        wake()
                    }
                } else if !pointerIsInside(window) {
                    hideChrome()
                }
                return event
            }
            guard NSApp.keyWindow === window else { return event }
            if event.keyCode == 53, isFullscreen || subtitlesOpen { escape(); return nil }
            guard !(window.firstResponder is NSText) else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command) && flags.contains(.control), event.charactersIgnoringModifiers?.lowercased() == "f" {
                toggleFullscreen(); return nil
            }
            guard flags.isDisjoint(with: [.command, .control, .option]) else { return event }
            let shift = flags.contains(.shift)
            let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
            var handled = true
            switch event.keyCode {
            case 49: model.togglePlay()
            case 123: model.skip(by: shift ? -30 : -5)
            case 124: model.skip(by: shift ? 30 : 5)
            case 126: adjustVolume(0.05)
            case 125: adjustVolume(-0.05)
            default:
                if shift { handled = false }
                else {
                    switch key {
                    case "k": model.togglePlay()
                    case "j": model.skip(by: -10)
                    case "l": model.skip(by: 10)
                    case "m":
                        if muted && volume == 0 { volume = 1 }
                        muted.toggle()
                    case "[": stepRate(-1)
                    case "]": stepRate(1)
                    case "\\": model.setRate(1)
                    case "c": cycleMode()
                    case "s":
                        if !subtitlesOpen { chromeVisible = true }
                        subtitlesOpen.toggle()
                    case "f": toggleFullscreen()
                    default: handled = false
                    }
                }
            }
            return handled ? nil : event
        }
    }

    private func cycleMode() {
        let canShowTranslation = !model.translation.isEmpty || model.isOnDemandFollowing
        var next = mode
        repeat {
            next = next.next
            if next == .off || (next == .bilingual && !model.original.isEmpty && canShowTranslation)
                || (next == .original && !model.original.isEmpty)
                || (next == .translation && canShowTranslation) { mode = next; return }
        } while next != mode
    }

    private func stepRate(_ delta: Int) {
        let rates = ControlBar.rates
        let index = rates.firstIndex(of: model.rate) ?? 2
        model.setRate(rates[max(0, min(rates.count - 1, index + delta))])
    }

    private func adjustVolume(_ delta: Double) {
        let next = min(1, max(0, (muted ? 0 : volume) + delta))
        if next == 0 { muted = true }
        else { volume = next; muted = false }
    }

    private func toggleFullscreen() { window?.toggleFullScreen(nil) }

    private func escape() {
        subtitlesOpen = false
        if isFullscreen { window?.toggleFullScreen(nil) }
        syncChromeToPointer()
    }

    private func pointerIsInside(_ window: NSWindow) -> Bool {
        let point = NSEvent.mouseLocation
        if window.frame.contains(point) { return true }
        return subtitlesOpen && window.childWindows?.contains {
            $0.isVisible && $0.frame.contains(point)
        } == true
    }

    private func wake(schedule: Bool = true) {
        chromeVisible = true
        NSCursor.setHiddenUntilMouseMoves(false)
        if schedule { scheduleHide() }
        else { hideTask?.cancel() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard model.isPlaying, !subtitlesOpen, !dragging else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, model.isPlaying, !subtitlesOpen, !dragging else { return }
            chromeVisible = false
            if let window, window.isKeyWindow, pointerIsInside(window) {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    private func syncChromeToPointer() {
        if let window, pointerIsInside(window) {
            chromeVisible = true
            scheduleHide()
        } else {
            hideChrome()
        }
    }

    private func hideChrome() {
        guard !dragging else { return }
        hideTask?.cancel()
        subtitlesOpen = false
        chromeVisible = false
    }
}
