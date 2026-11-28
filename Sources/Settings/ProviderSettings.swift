import SwiftUI

struct ProviderSettingsView: View {
    @Bindable var model: ProviderSettingsModel
    @State private var revealed = false
    @State private var hovered: ProviderID?

    var body: some View {
        let config = model.selectedConfig
        HStack(spacing: 0) {
            providerList
            Color.separatorLine.frame(width: 1)
            detail(config)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Color.textPrimary)
        .tint(Color.accent)
        .onChange(of: model.selection) { _, _ in revealed = false }
    }

    private var providerList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AI 供应商")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.textSecondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 10)
            VStack(spacing: 4) {
                ForEach(ProviderID.allCases) { id in
                    providerRow(id)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 22)
        .padding(.bottom, 12)
        .frame(width: 184)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color.sidebarBackground)
    }

    private func providerRow(_ id: ProviderID) -> some View {
        let selected = model.selection == id
        let current = model.current == id
        let failed = model.results[id]?.ok == false
        return Button {
            model.selection = id
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(id.name)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.accent : Color.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if current {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.success)
                            .accessibilityHidden(true)
                    }
                }
                HStack(spacing: 4) {
                    if current {
                        Text("当前")
                            .foregroundStyle(Color.success)
                    }
                    Text(model.testing.contains(id) ? "正在测试…" : model.status(for: id))
                        .foregroundStyle(failed && !model.testing.contains(id) ? Color.error : Color.textTertiary)
                        .lineLimit(1)
                    if model.testing.contains(id) {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.selectedFill : hovered == id ? Color.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering in
            if hovering {
                hovered = id
            } else if hovered == id {
                hovered = nil
            }
        }
    }

    private func detail(_ config: ProviderConfig) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(config.id.name)
                .font(.system(size: 26, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28)
                .padding(.top, 22)
                .padding(.bottom, 18)

            SettingsScroll(bottomPadding: 16, maxContentWidth: 640) {
                provider(config)
                connection(config)
                translationOptions(config)
            }
            Color.separatorLine.frame(height: 1)
            footer(for: config.id)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.windowBackground)
    }

    private func provider(_ config: ProviderConfig) -> some View {
        SettingsGroup {
            SettingsRow("用于字幕翻译") {
                HStack(spacing: 10) {
                    if model.current == config.id {
                        Label("当前", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Color.success)
                        Button("停用") { model.setCurrent(nil) }
                    } else {
                        Button("设为当前") { model.setCurrent(config.id) }
                    }
                }
            }
        }
    }

    private func connection(_ config: ProviderConfig) -> some View {
        let id = config.id
        return SettingsGroup(title: "连接") {
            SettingsRow("API Key", detail: id == .custom ? "可留空" : nil) {
                HStack(spacing: 8) {
                    Group {
                        if revealed {
                            TextField("API Key", text: model.binding(id, \.apiKey), prompt: Text(""))
                        } else {
                            SecureField("API Key", text: model.binding(id, \.apiKey), prompt: Text(""))
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    Button {
                        revealed.toggle()
                    } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                            .frame(width: 22, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .help(revealed ? "隐藏 API Key" : "显示 API Key")
                    .accessibilityLabel(revealed ? "隐藏 API Key" : "显示 API Key")
                }
                .frame(minWidth: 160, maxWidth: 344)
            }
            SettingsRowDivider()
            SettingsRow("Base URL", detail: id == .custom ? "必填" : nil) {
                TextField("Base URL", text: model.binding(id, \.baseURL),
                          prompt: Text(id == .custom ? "https://example.com/v1" : id.defaultBaseURL))
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 160, maxWidth: 344)
            }
            SettingsRowDivider()
            SettingsRow("模型") {
                modelField(config)
                    .frame(minWidth: 160, maxWidth: 344)
            }
            if let error = model.refreshErrors[id] {
                message(error, icon: "exclamationmark.circle", color: .error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
    }

    private func modelField(_ config: ProviderConfig) -> some View {
        let id = config.id
        let options = Set(id.recommendedModels + config.models).sorted()
        return HStack(spacing: 8) {
            TextField("模型", text: model.binding(id, \.model), prompt: Text("输入模型名"))
                .textFieldStyle(.roundedBorder)
            Menu("选择") {
                ForEach(options, id: \.self) { option in
                    Button(option) { model.change(id) { $0.model = option } }
                }
            }
            .fixedSize()
            .disabled(options.isEmpty)
            .accessibilityLabel("选择模型")
            Button {
                model.refresh(id)
            } label: {
                Group {
                    if model.refreshing.contains(id) {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .frame(width: 22, height: 20)
            }
            .buttonStyle(.borderless)
            .disabled(model.refreshing.contains(id))
            .help("刷新模型列表")
            .accessibilityLabel("刷新模型列表")
        }
    }

    private func translationOptions(_ config: ProviderConfig) -> some View {
        let id = config.id
        return SettingsGroup(title: "翻译参数") {
            SettingsRow("思考强度") {
                Picker("思考强度", selection: model.binding(id, \.thinking)) {
                    ForEach(ThinkingLevel.allCases) { level in Text(level.title).tag(level) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 204)
            }
            SettingsRowDivider()
            SettingsRow("最高并发") {
                Stepper(value: model.binding(id, \.concurrency), in: 1...16) {
                    Text(config.concurrency.formatted())
                        .monospacedDigit()
                }
                .fixedSize()
                .accessibilityLabel("最高并发")
                .accessibilityValue(config.concurrency.formatted())
            }
        }
    }

    private func footer(for id: ProviderID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button("测试连接") { model.test(id) }
                    .fixedSize()
                    .disabled(model.testing.contains(id))
                if model.testing.contains(id) {
                    ProgressView("正在测试…")
                        .controlSize(.small)
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                }
                Spacer(minLength: 0)
            }
            if !model.testing.contains(id) {
                if let result = model.results[id] {
                    message(result.message, icon: result.ok ? "checkmark.circle.fill" : "xmark.circle.fill",
                            color: result.ok ? .success : .error)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("测试可能产生少量费用。")
                        .font(.caption)
                        .foregroundStyle(Color.textSecondary)
                }
            }
            Text("识别在本机完成。翻译时，字幕文本会发送给当前供应商。")
                .font(.caption)
                .foregroundStyle(Color.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 640, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background(Color.windowBackground)
    }

    private func message(_ text: String, icon: String, color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.caption)
            .foregroundStyle(color)
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

@MainActor @Observable
final class ProviderSettingsModel {
    struct Result {
        var ok: Bool
        var message: String
    }

    var selection: ProviderID
    private(set) var current: ProviderID?
    private var configs: [ProviderID: ProviderConfig]
    private(set) var testing: Set<ProviderID> = []
    private(set) var refreshing: Set<ProviderID> = []
    private(set) var results: [ProviderID: Result] = [:]
    private(set) var refreshErrors: [ProviderID: String] = [:]

    init() {
        let current = ProviderStore.current
        self.current = current
        selection = current ?? .openai
        configs = Dictionary(uniqueKeysWithValues: ProviderID.allCases.map { ($0, ProviderStore.load($0)) })
    }

    var selectedConfig: ProviderConfig { configs[selection]! }

    func status(for id: ProviderID) -> String {
        if results[id]?.ok == false { return "测试失败" }
        return configs[id]?.configured == true ? "已配置" : "未配置"
    }

    func binding<Value>(_ id: ProviderID, _ keyPath: WritableKeyPath<ProviderConfig, Value>) -> Binding<Value> {
        Binding(
            get: { self.configs[id]![keyPath: keyPath] },
            set: { value in self.change(id) { $0[keyPath: keyPath] = value } }
        )
    }

    func change(_ id: ProviderID, _ update: (inout ProviderConfig) -> Void) {
        guard var config = configs[id] else { return }
        let oldKey = config.apiKey
        update(&config)
        configs[id] = config
        ProviderStore.save(config)
        if config.apiKey != oldKey { Keychain.set("apiKey.\(id.rawValue)", config.apiKey) }
        results[id] = nil
    }

    func setCurrent(_ id: ProviderID?) {
        if let id {
            change(id) { $0.enabled = true }
        } else if let current {
            change(current) { $0.enabled = false }
        }
        current = id
        ProviderStore.setCurrent(id)
    }

    private func llmConfig(_ id: ProviderID) -> LLMConfig {
        let config = configs[id]!
        return LLMConfig(provider: id, baseURL: config.effectiveBaseURL, model: config.model,
                         apiKey: config.apiKey, concurrency: config.concurrency,
                         proxy: AppSettings.proxy, thinking: config.thinking)
    }

    func refresh(_ id: ProviderID) {
        refreshing.insert(id)
        refreshErrors[id] = nil
        let config = llmConfig(id)
        Task {
            do {
                let models = try await LLMClient.fetchModels(config)
                change(id) { $0.models = models }
            } catch { refreshErrors[id] = shortError(error, key: config.apiKey) }
            refreshing.remove(id)
        }
    }

    func test(_ id: ProviderID) {
        testing.insert(id)
        results[id] = nil
        let config = llmConfig(id)
        Task {
            let start = ContinuousClock.now
            do {
                try await Translator(config: config).testConnection()
                let seconds = start.duration(to: .now).components
                let elapsed = Double(seconds.seconds) + Double(seconds.attoseconds) / 1e18
                results[id] = Result(ok: true, message: String(format: "连接成功 · %.1f s", elapsed))
            } catch {
                results[id] = Result(ok: false, message: shortError(error, key: config.apiKey))
            }
            testing.remove(id)
        }
    }

    private func shortError(_ error: Error, key: String) -> String {
        let raw: String
        if case LLMError.http(let status, let message) = error {
            raw = "HTTP \(status)：" + String(message.prefix(200))
        } else {
            raw = error.localizedDescription
        }
        return key.isEmpty ? raw : raw.replacingOccurrences(of: key, with: "[已隐藏]")
    }
}
