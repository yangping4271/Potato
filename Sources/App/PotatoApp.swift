import SwiftUI

@main
struct PotatoApp: App {
    @State private var library: Library
    @State private var pipeline: SubtitlePipeline
    @AppStorage(AppSettings.Key.appearance) private var appearance = AppearanceMode.system

    init() {
        AppSettings.importLegacyOnce()
        Terminology.ensureGlobalFile()
        let library = Library()
        _library = State(initialValue: library)
        _pipeline = State(initialValue: SubtitlePipeline(library: library))
    }

    var body: some Scene {
        WindowGroup("Potato") {
            LibraryView()
                .environment(library)
                .environment(pipeline)
                .frame(minWidth: 880, minHeight: 560)
                .onAppear { appearance.apply() }
                .onChange(of: appearance) { _, mode in mode.apply() }
        }
        .defaultSize(width: 1100, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入视频…") { library.presentImportPanel() }
                    .keyboardShortcut("o")
            }
            PlayerCommands()
        }

        WindowGroup("播放", for: UUID.self) { $id in
            if let id {
                PlayerWindow(itemID: id)
                    .environment(library)
                    .environment(pipeline)
            }
        }
        .defaultSize(width: 1280, height: 760)

        Settings {
            TabView {
                GeneralSettings()
                    .tabItem { Label("通用", systemImage: "gearshape") }
                SubtitleSettings()
                    .tabItem { Label("字幕", systemImage: "captions.bubble") }
                RecognitionSettings()
                    .tabItem { Label("识别", systemImage: "waveform") }
                ProviderSettingsView()
                    .tabItem { Label("AI 供应商", systemImage: "sparkles") }
            }
            .frame(width: 760, height: 520)
            .environment(library)
            .environment(pipeline)
            .onAppear { appearance.apply() }
            .onChange(of: appearance) { _, mode in mode.apply() }
        }
    }
}
