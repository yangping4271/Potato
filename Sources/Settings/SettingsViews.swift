import AppKit
import SwiftUI

struct GeneralSettings: View {
    @Environment(Library.self) private var library
    @AppStorage(AppSettings.Key.appearance) private var appearance = AppearanceMode.system
    @AppStorage(AppSettings.Key.libraryRoot) private var root = AppSettings.defaultLibraryRoot
    @AppStorage(AppSettings.Key.fullscreenOnOpen) private var fullscreenOnOpen = false
    @AppStorage(AppSettings.Key.proxy) private var proxy = AppSettings.defaultProxy

    var body: some View {
        Form {
            Picker("外观", selection: $appearance) {
                ForEach(AppearanceMode.allCases) { mode in Text(mode.label).tag(mode) }
            }
            LabeledContent("资料库位置") {
                HStack {
                    Text(root).textSelection(.enabled).foregroundStyle(Color.textSecondary).lineLimit(1).truncationMode(.middle)
                    Button("选择…", action: choose)
                }
            }
            Toggle("打开视频时全屏", isOn: $fullscreenOnOpen)
            LabeledContent("HTTP 代理") {
                TextField("留空使用系统代理", text: $proxy)
                    .textFieldStyle(.roundedBorder)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.windowBackground)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        root = url.path
        library.reload()
    }
}

struct SubtitleSettings: View {
    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    @AppStorage(AppSettings.Key.subtitleSize) private var size = SubtitleSize.medium
    @AppStorage(AppSettings.Key.subtitleBackgroundStyle) private var background = SubtitleBackground.outline
    @AppStorage(AppSettings.Key.translationOnTop) private var translationOnTop = false

    var body: some View {
        Form {
            Picker("默认显示模式", selection: $mode) {
                ForEach(SubtitleMode.allCases) { value in Text(value.label).tag(value) }
            }
            Picker("字号", selection: $size) {
                ForEach(SubtitleSize.allCases) { value in Text(value.label).tag(value) }
            }
            Picker("背景样式", selection: $background) {
                ForEach(SubtitleBackground.allCases) { value in Text(value.label).tag(value) }
            }
            Toggle("译文在上", isOn: $translationOnTop)
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.windowBackground)
    }
}

struct RecognitionSettings: View {
    private let store = ModelStore.shared

    var body: some View {
        Form {
            LabeledContent("模型", value: ASRModel.name)
            LabeledContent("语言", value: "英文")
            LabeledContent("大小", value: ASRModel.sizeText)
            LabeledContent("状态") {
                switch store.state {
                case .missing: Text("未下载").foregroundStyle(.secondary)
                case .downloading(let done, let total):
                    VStack(alignment: .leading, spacing: 4) {
                        Text("下载中 \(done)/\(total) 个文件")
                        ProgressView(value: Double(done), total: Double(max(total, 1)))
                    }
                case .ready: Label("已就绪", systemImage: "checkmark.circle.fill").foregroundStyle(Color.success)
                }
            }
            if let error = store.error {
                Text(error).font(.caption).foregroundStyle(Color.error).textSelection(.enabled)
            }
            HStack {
                switch store.state {
                case .missing: Button("下载") { Task { try? await store.download() } }
                case .downloading: Button("取消下载") { store.cancelDownload() }
                case .ready: Button("删除", role: .destructive) { store.delete() }
                }
                Button("在 Finder 中显示") { store.reveal() }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.windowBackground)
    }
}
