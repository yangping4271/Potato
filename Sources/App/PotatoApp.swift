import AppKit
import SwiftUI

@main
struct PotatoApp: App {
    @NSApplicationDelegateAdaptor(PotatoAppDelegate.self) private var appDelegate
    @State private var library: Library
    @State private var pipeline: SubtitlePipeline
    @State private var navigation = LibraryNavigation()
    @AppStorage(AppSettings.Key.appearance) private var appearance = AppearanceMode.system

    init() {
        AppSettings.importLegacyOnce()
        Terminology.ensureGlobalFile()
        let library = Library()
        _library = State(initialValue: library)
        _pipeline = State(initialValue: SubtitlePipeline(library: library))
    }

    var body: some Scene {
        Window("Potato", id: LibraryNavigation.windowID) {
            LibraryView(navigation: navigation)
                .environment(library)
                .environment(pipeline)
                .environment(navigation)
                .modifier(RootMinSize(navigation: navigation))
        }
        .onChange(of: appearance, initial: true) { _, mode in mode.apply() }
        .defaultLaunchBehavior(.presented)
        .defaultSize(width: 1100, height: 700)
        .commands {
            PotatoCommands(library: library, navigation: navigation, appDelegate: appDelegate)
        }
    }
}

@MainActor
private final class PotatoAppDelegate: NSObject, NSApplicationDelegate {
    var openWindow: OpenWindowAction?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, let openWindow else { return true }
        openWindow(id: LibraryNavigation.windowID)
        return false
    }
}

private struct PotatoCommands: Commands {
    let library: Library
    let navigation: LibraryNavigation
    weak var appDelegate: PotatoAppDelegate?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Keep the scene's action available after all window content is gone.
        let _ = (appDelegate?.openWindow = openWindow)

        CommandGroup(replacing: .appSettings) {
            Button("设置…") { navigation.openSettings(using: openWindow) }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("导入视频…") { library.presentImportPanel() }
                .keyboardShortcut("o")
        }
        PlayerCommands()
    }
}

/// 资料库保持 880×560；播放时放宽到播放器自身下限，窗口才能按视频比例缩放
private struct RootMinSize: ViewModifier {
    let navigation: LibraryNavigation

    func body(content: Content) -> some View {
        let playing = navigation.playingItemID != nil
        content.frame(minWidth: playing ? PlayerWindow.minSize.width : 880,
                      minHeight: playing ? PlayerWindow.minSize.height : 560)
    }
}
