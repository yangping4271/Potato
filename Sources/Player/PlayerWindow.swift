import AppKit
import SwiftUI

extension FocusedValues {
    @Entry var playerModel: PlayerModel?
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

    var body: some View {
        if let item = library.items.first(where: { $0.id == itemID }) {
            PlayerContent(item: item)
                .modelDownloadConfirmation()
        } else {
            ContentUnavailableView("找不到这个视频", systemImage: "film", description: Text("它可能已从资料库移除。"))
        }
    }
}

private struct PlayerContent: View {
    let item: LibraryItem
    @State private var model: PlayerModel
    @Environment(Library.self) private var library
    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    @AppStorage(AppSettings.Key.fullscreenOnOpen) private var fullscreenOnOpen = false
    @AppStorage(AppSettings.Key.showTranscript) private var showPanel = false
    @AppStorage(AppSettings.Key.volume) private var volume = 1.0
    @AppStorage(AppSettings.Key.muted) private var muted = false

    @State private var chromeVisible = true
    @State private var subtitlesOpen = false
    @State private var controlHover = false
    @State private var menuOpen = false
    @State private var dragging = false
    @State private var hideTask: Task<Void, Never>?
    @State private var window: NSWindow?
    @State private var monitor: Any?
    @State private var outsideMonitor: Any?
    @State private var didAutoFullscreen = false
    @State private var isFullscreen = false
    /// 全屏切换时控制栏会滑到静止指针下；指针真正移动前不把悬停当作阻止隐藏的理由
    @State private var hoverArmed = true
    @State private var armPoint = NSPoint.zero
    @State private var controlFrame = CGRect.zero

    init(item: LibraryItem) {
        self.item = item
        _model = State(initialValue: PlayerModel(item: item))
    }

    var body: some View {
        HStack(spacing: 0) {
            videoArea
            if showPanel {
                SidePanel(model: model)
                    .frame(width: 340)
                    .overlay(alignment: .leading) { Color.controlSeparator.frame(width: 1) }
            }
        }
        .background(Color.playerChrome)
        .frame(minWidth: 640, minHeight: 400)
        .focusedSceneValue(\.playerModel, model)
        .navigationTitle(item.title)
        .background(WindowGrabber { configureWindow($0) })
        .onAppear {
            model.start()
            model.applyVolume(volume, muted: muted)
            installMonitor()
            wake()
        }
        .onDisappear {
            model.stop()
            hideTask?.cancel()
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
            monitor = nil
            outsideMonitor = nil
        }
        .onChange(of: library.revision) { model.reloadSubtitles() }
        .onChange(of: model.isPlaying) { _, playing in
            if playing { wake() }
            else { chromeVisible = true; hideTask?.cancel(); NSCursor.setHiddenUntilMouseMoves(false) }
        }
        .onChange(of: subtitlesOpen) { _, open in if open { wake() } else { scheduleHide() } }
        .onChange(of: controlHover) { _, hover in if hover && hoverArmed { wake() } else { scheduleHide() } }
        .onChange(of: dragging) { _, active in if active { wake() } else { scheduleHide() } }
        .onChange(of: menuOpen) { _, open in if open { wake() } else { scheduleHide() } }
        .onChange(of: chromeVisible) {
            if isFullscreen { window?.titleVisibility = chromeVisible ? .visible : .hidden }
        }
        .onChange(of: volume) { model.applyVolume(volume, muted: muted) }
        .onChange(of: muted) { model.applyVolume(volume, muted: muted) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            window?.titleVisibility = chromeVisible ? .visible : .hidden
            isFullscreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            // 原生全屏默认自动隐藏菜单栏与 Dock，不再改 presentationOptions（会导致重入后画面偏移）。
            hoverArmed = false; armPoint = NSEvent.mouseLocation
            wake()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            window?.titleVisibility = .visible
            isFullscreen = false
            hoverArmed = false; armPoint = NSEvent.mouseLocation
            wake()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard note.object as? NSWindow === window else { return }
            hideWhenOutside()
        }
    }

    private var videoArea: some View {
        GeometryReader { geo in
            let rect = videoRect(in: geo.size)
            ZStack {
                Color.playerCanvas
                VideoSurface(player: model.player)
                    .contentShape(Rectangle())
                    .gesture(TapGesture(count: 2).exclusively(before: TapGesture(count: 1)).onEnded { value in
                        switch value {
                        case .first: toggleFullscreen()
                        case .second:
                            model.togglePlay()
                            wake()
                        }
                    })
                SubtitleOverlay(model: model, videoWidth: rect.width, videoHeight: rect.height,
                                bottomInset: chromeVisible
                                    ? max(max(32, rect.height * 0.05), rect.maxY - (geo.size.height - 110))
                                    : max(32, rect.height * 0.05))
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                if chromeVisible {
                    ControlBar(model: model, subtitlesOpen: $subtitlesOpen, showPanel: $showPanel,
                               hovering: $controlHover, dragging: $dragging, menuOpen: $menuOpen,
                               isFullscreen: isFullscreen,
                               videoWidth: geo.size.width,
                               onFullscreen: toggleFullscreen, onEscape: escape)
                        .frame(maxWidth: 960)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { controlFrame = $0 }
                        .padding(.horizontal, isFullscreen ? 20 : 16)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.18), value: chromeVisible)
            .onContinuousHover { phase in
                if case .active = phase { wake() }
                else if let window, !window.frame.contains(NSEvent.mouseLocation) { hideWhenOutside() }
            }
        }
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
        guard let candidate else { return }
        if window !== candidate { window = candidate }
        candidate.appearance = NSAppearance(named: .darkAqua)
        candidate.collectionBehavior.insert(.fullScreenPrimary)
        candidate.minSize = NSSize(width: 640, height: 400)
        candidate.toolbar = nil
        if fullscreenOnOpen, !didAutoFullscreen {
            didAutoFullscreen = true
            Task { @MainActor in candidate.toggleFullScreen(nil) }
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { _ in
            if let window, !window.frame.contains(NSEvent.mouseLocation) { hideWhenOutside() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved]) { event in
            guard let window, NSApp.keyWindow === window else { return event }
            if event.type == .mouseMoved {
                if event.window === window {
                    if NSEvent.mouseLocation != armPoint { hoverArmed = true }
                    wake()
                }
                else if !window.frame.contains(NSEvent.mouseLocation) { hideWhenOutside() }
                return event
            }
            if event.keyCode == 53, isFullscreen || subtitlesOpen { escape(); return nil }
            guard !(window.firstResponder is NSText) else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.command) && flags.contains(.control), event.charactersIgnoringModifiers?.lowercased() == "f" {
                toggleFullscreen(); wake(); return nil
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
                    case "s": subtitlesOpen.toggle()
                    case "t": showPanel.toggle()
                    case "f": toggleFullscreen()
                    default: handled = false
                    }
                }
            }
            if handled { wake(); return nil }
            return event
        }
    }

    private func cycleMode() {
        var next = mode
        repeat {
            next = next.next
            if next == .off || (next == .bilingual && !model.original.isEmpty && !model.translation.isEmpty)
                || (next == .original && !model.original.isEmpty)
                || (next == .translation && !model.translation.isEmpty) { mode = next; return }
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

    private func toggleFullscreen() { window?.toggleFullScreen(nil); wake() }

    private func escape() {
        subtitlesOpen = false
        if isFullscreen { window?.toggleFullScreen(nil) }
        wake()
    }

    private func wake() {
        chromeVisible = true
        NSCursor.setHiddenUntilMouseMoves(false)
        scheduleHide()
    }

    /// 控制栏出现在静止指针下时 onHover 不触发，所以同时按几何位置判断
    private func overControls() -> Bool {
        guard hoverArmed else { return false }
        if controlHover { return true }
        guard let view = window?.contentView else { return false }
        var p = view.convert(window!.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        if !view.isFlipped { p.y = view.bounds.height - p.y }
        return controlFrame.contains(p)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard model.isPlaying, !subtitlesOpen, !overControls(), !dragging, !menuOpen else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, model.isPlaying, !subtitlesOpen, !overControls(), !dragging, !menuOpen else { return }
            chromeVisible = false
            if let window, window.frame.contains(NSEvent.mouseLocation) {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }

    private func hideWhenOutside() {
        hideTask?.cancel()
        if model.isPlaying, !subtitlesOpen, !dragging, !menuOpen { chromeVisible = false }
    }
}
