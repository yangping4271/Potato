import AppKit
import SwiftUI

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general, recognition, translation, subtitleStyle, providers

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "通用"
        case .recognition: "识别"
        case .translation: "翻译"
        case .subtitleStyle: "字幕样式"
        case .providers: "AI 供应商"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .recognition: "waveform"
        case .translation: "character.book.closed"
        case .subtitleStyle: "textformat.size"
        case .providers: "sparkles"
        }
    }
}

struct SettingsView: View {
    let category: SettingsCategory
    @Binding var providers: ProviderSettingsModel?

    var body: some View {
        Group {
            switch category {
            case .general:
                page { GeneralSettings() }
            case .recognition:
                page { RecognitionSettings() }
            case .translation:
                page { TranslationSettings() }
            case .subtitleStyle:
                page { SubtitleStyleSettings() }
            case .providers:
                if let providers {
                    ProviderSettingsView(model: providers)
                } else {
                    Color.clear.onAppear { providers = ProviderSettingsModel() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.windowBackground)
        .foregroundStyle(Color.textPrimary)
        .tint(Color.accent)
        .navigationTitle("设置")
    }

    private func page<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        SettingsScroll(maxContentWidth: 600) {
            Text(category.title)
                .font(.system(size: 26, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 22)
            content()
        }
    }
}

struct SettingsScroll<Content: View>: View {
    var bottomPadding: CGFloat = 20
    var maxContentWidth: CGFloat = .infinity
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                content
            }
            .frame(maxWidth: maxContentWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
            .padding(.bottom, bottomPadding)
        }
    }
}

struct SettingsGroup<Content: View>: View {
    var title: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.textSecondary)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                content
            }
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.separatorLine.opacity(0.7), lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let content: Content

    init(_ title: String, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            Spacer(minLength: 0)
            content
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .frame(minHeight: 42)
    }
}

struct SettingsRowDivider: View {
    var body: some View {
        Color.separatorLine.opacity(0.7)
            .frame(height: 1)
            .padding(.horizontal, 14)
            .accessibilityHidden(true)
    }
}

private struct GeneralSettings: View {
    @Environment(Library.self) private var library
    @AppStorage(AppSettings.Key.appearance) private var appearance = AppearanceMode.system
    @AppStorage(AppSettings.Key.libraryRoot) private var root = AppSettings.defaultLibraryRoot
    @AppStorage(AppSettings.Key.fullscreenOnOpen) private var fullscreenOnOpen = false
    @AppStorage(AppSettings.Key.proxy) private var proxy = AppSettings.defaultProxy

    var body: some View {
        SettingsGroup {
            SettingsRow("外观") {
                Picker("外观", selection: $appearance) {
                    ForEach(AppearanceMode.allCases) { mode in Text(mode.label).tag(mode) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }
            SettingsRowDivider()
            SettingsRow("打开视频时全屏") {
                Toggle("打开视频时全屏", isOn: $fullscreenOnOpen)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
        SettingsGroup(title: "资料库") {
            SettingsRow("存储位置") {
                Text(root)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(Color.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(root)
                Button("选择文件夹…", action: choose)
                    .fixedSize()
            }
        }
        SettingsGroup(title: "网络") {
            SettingsRow("HTTP 代理", detail: "留空时使用系统代理") {
                TextField("HTTP 代理", text: $proxy, prompt: Text(verbatim: "http://127.0.0.1:7890"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 256)
            }
        }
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

private struct RecognitionSettings: View {
    private let store = ModelStore.shared

    var body: some View {
        SettingsGroup {
            HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.accent)
                    .frame(width: 42, height: 42)
                    .background(Color.selectedFill, in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ASRModel.name)
                        .font(.system(size: 15, weight: .semibold))
                    Text("英文 · \(ASRModel.sizeText)")
                        .font(.callout)
                        .foregroundStyle(Color.textSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)

            SettingsRowDivider()
            SettingsRow("模型状态") { status }
            if let error = store.error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color.error)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
            SettingsRowDivider()
            HStack {
                Button("在 Finder 中显示") { store.reveal() }
                Spacer()
                switch store.state {
                case .missing:
                    Button("下载模型") { Task { try? await store.download() } }
                        .buttonStyle(.borderedProminent)
                case .downloading:
                    Button("取消下载") { store.cancelDownload() }
                case .ready:
                    Button("删除模型", role: .destructive) { store.delete() }
                }
            }
            .padding(14)
        }
        Text("下载模型后，可在本机识别英文音频。")
            .font(.callout)
            .foregroundStyle(Color.textSecondary)
    }

    @ViewBuilder
    private var status: some View {
        switch store.state {
        case .missing:
            Text("未下载").foregroundStyle(Color.textSecondary)
        case .downloading(let done, let total):
            if total > 0 {
                ProgressView(value: Double(done), total: Double(total)) {
                    Text("下载中 \(done)/\(total) 个文件")
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                }
                .frame(width: 220)
            } else {
                ProgressView("正在准备下载…")
                    .controlSize(.small)
            }
        case .ready:
            Label("已就绪", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.success)
        }
    }
}

/// 全局术语表的编辑草稿；单例保存，切换设置分类时不丢未保存内容。
@MainActor @Observable
final class TerminologyDocument {
    static let shared = TerminologyDocument()

    enum Status { case saved, failed(String) }

    var text = ""
    private(set) var savedText = ""
    private(set) var loaded = false
    private(set) var status: Status?

    var isDirty: Bool { loaded && text != savedText }

    /// 有未保存修改时不覆盖草稿；否则从磁盘重新读取（可能已在外部编辑）。
    func loadIfClean() {
        guard !isDirty else { return }
        Terminology.ensureGlobalFile()
        do {
            savedText = try String(contentsOf: Terminology.globalURL, encoding: .utf8)
            text = savedText
            loaded = true
            status = nil
        } catch {
            loaded = false
            status = .failed("无法读取术语表：\(error.localizedDescription)")
        }
    }

    func revert() {
        text = savedText
        status = nil
    }

    func save() {
        let url = Terminology.globalURL
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            savedText = text
            status = .saved
        } catch {
            status = .failed("保存失败：\(error.localizedDescription)")
        }
    }
}

private struct TranslationSettings: View {
    @Bindable private var doc = TerminologyDocument.shared
    @AppStorage(AppSettings.Key.translationMode) private var translationMode = TranslationMode.onDemand
    @AppStorage(AppSettings.Key.translationTrigger) private var translationTrigger = TranslationTrigger.autoOnPlay

    var body: some View {
        SettingsGroup {
            SettingsRow("翻译方式", detail: "按需翻译跟随播放进度优先翻译附近片段并缓存复用；完整翻译一次性翻完。") {
                Picker("翻译方式", selection: $translationMode) {
                    ForEach(TranslationMode.allCases) { mode in Text(mode.label).tag(mode) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 210)
            }
            SettingsRowDivider()
            SettingsRow("触发方式", detail: "自动开始仅在已配置 AI 供应商时静默生效；无字幕且未下载模型时仍会先确认。") {
                Picker("触发方式", selection: $translationTrigger) {
                    ForEach(TranslationTrigger.allCases) { trigger in Text(trigger.label).tag(trigger) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 230)
            }
            SettingsRowDivider()
            SettingsRow("目标语言") {
                Text(Terminology.language).foregroundStyle(Color.textSecondary)
            }
            SettingsRowDivider()
            SettingsRow("供应商与模型", detail: "思考强度、并发和 API 在「AI 供应商」中设置") { EmptyView() }
        }

        SettingsGroup(title: "全局术语表") {
            VStack(alignment: .leading, spacing: 6) {
                Text("每行一条：标准术语 = 标准翻译 | aliases: 错误识别1, 错误识别2。只读取 [\(Terminology.language)] 区块，# 开头为注释。")
                    .font(.caption)
                    .foregroundStyle(Color.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            SettingsRowDivider()
            TextEditor(text: $doc.text)
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .disabled(!doc.loaded)
                .frame(height: 320)
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .accessibilityLabel("全局术语表")
            SettingsRowDivider()
            HStack(spacing: 10) {
                statusLabel
                Spacer(minLength: 8)
                Button("在 Finder 中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([Terminology.globalURL])
                }
                .fixedSize()
                Button("还原") { doc.revert() }
                    .fixedSize()
                    .disabled(!doc.isDirty)
                Button("保存") { doc.save() }
                    .fixedSize()
                    .keyboardShortcut("s", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!doc.isDirty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        Text("影片目录中的 terminology.txt 会覆盖同名条目。保存后从下一次翻译起生效。")
            .font(.callout)
            .foregroundStyle(Color.textSecondary)
            .onAppear { doc.loadIfClean() }
    }

    @ViewBuilder
    private var statusLabel: some View {
        let count = Terminology.parse(text: doc.text).count
        Group {
            if case .failed(let message)? = doc.status {
                Label(message, systemImage: "xmark.circle.fill")
                    .foregroundStyle(Color.error)
                    .textSelection(.enabled)
            } else if doc.isDirty {
                Label("有未保存的更改 · \(count) 条", systemImage: "circle.fill")
                    .foregroundStyle(Color.warning)
            } else if case .saved? = doc.status {
                Label("已保存 · \(count) 条", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.success)
            } else {
                Text("\(count) 条术语").foregroundStyle(Color.textSecondary)
            }
        }
        .font(.caption)
        .lineLimit(2)
    }
}
