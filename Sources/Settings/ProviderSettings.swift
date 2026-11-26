import AppKit
import SwiftUI

struct ProviderSettingsView: View {
    private struct Result {
        var ok: Bool
        var message: String
    }

    @State private var selection: ProviderID? = ProviderStore.current ?? .openai
    @State private var current = ProviderStore.current
    @State private var configs = Dictionary(uniqueKeysWithValues: ProviderID.allCases.map { ($0, ProviderStore.load($0)) })
    @State private var revealed: Set<ProviderID> = []
    @State private var testing: Set<ProviderID> = []
    @State private var refreshing: Set<ProviderID> = []
    @State private var results: [ProviderID: Result] = [:]
    @State private var refreshErrors: [ProviderID: String] = [:]

    var body: some View {
        Form {
            VStack(alignment: .leading, spacing: 12) {
                Text("识别在本机完成；翻译时会把字幕文本发送给当前供应商。")
                    .font(.system(size: 11)).foregroundStyle(Color.textSecondary)
                HStack(alignment: .top, spacing: 0) {
                    List(ProviderID.allCases, selection: $selection) { id in
                        row(id).tag(id)
                    }
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .background(Color.sidebarBackground)
                    .frame(width: 200)
                    Rectangle().fill(Color.separatorLine).frame(width: 1)
                    if let id = selection, let config = configs[id] {
                        ScrollView {
                            detail(config)
                                .padding(24)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .background(Color.windowBackground)
                    }
                }
                .frame(minHeight: 410)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .formStyle(.grouped)
        .navigationTitle("AI 供应商")
    }

    private func row(_ id: ProviderID) -> some View {
        let configured = configs[id]?.configured == true
        let failed = results[id]?.ok == false
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                if current == id { Circle().fill(Color.success).frame(width: 7, height: 7) }
                Text(id.name).font(.system(size: 13))
                Spacer(minLength: 0)
            }
            HStack(spacing: 4) {
                if current == id { Text("当前").foregroundStyle(Color.success) }
                Text(failed ? "测试失败" : configured ? "已配置" : "未配置")
                    .foregroundStyle(failed ? Color.error : configured ? Color.textSecondary : Color.textTertiary)
            }
            .font(.system(size: 11))
        }
        .padding(.vertical, 4)
    }

    private func detail(_ config: ProviderConfig) -> some View {
        let id = config.id
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(id.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.textPrimary)
                Spacer()
                if current == id {
                    Label("当前翻译供应商", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11)).foregroundStyle(Color.success)
                } else {
                    Button("设为当前") { setCurrent(id) }
                }
            }
            Toggle("启用", isOn: binding(id, \.enabled))
                .onChange(of: config.enabled) { _, enabled in
                    if enabled { setCurrent(id) }
                    else if current == id { current = nil; ProviderStore.setCurrent(nil) }
                }
            field("API Key") {
                HStack(spacing: 8) {
                    if revealed.contains(id) {
                        TextField("", text: binding(id, \.apiKey))
                            .textFieldStyle(.roundedBorder)
                    } else {
                        SecureField("", text: binding(id, \.apiKey))
                            .textFieldStyle(.roundedBorder)
                    }
                    Button { if !revealed.insert(id).inserted { revealed.remove(id) } } label: {
                        Image(systemName: revealed.contains(id) ? "eye.slash" : "eye")
                    }
                    .buttonStyle(.borderless)
                    .help(revealed.contains(id) ? "隐藏 API Key" : "显示 API Key")
                }
            }
            field("Base URL") {
                TextField("", text: binding(id, \.baseURL), prompt: Text(id.defaultBaseURL.isEmpty ? "必填" : id.defaultBaseURL))
                    .textFieldStyle(.roundedBorder)
                if id == .custom { Text("OpenAI 兼容供应商需填写 Base URL。")
                    .font(.system(size: 11)).foregroundStyle(Color.textSecondary) }
            }
            field("模型") {
                HStack(spacing: 8) {
                    TextField("模型名", text: binding(id, \.model)).textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(Array(Set(id.recommendedModels + config.models)).sorted(), id: \.self) { model in
                            Button(model) { change(id) { $0.model = model } }
                        }
                    } label: { Image(systemName: "chevron.down").frame(width: 20) }
                    .disabled(id.recommendedModels.isEmpty && config.models.isEmpty)
                    Button("刷新") { refresh(id) }.disabled(refreshing.contains(id))
                    if refreshing.contains(id) { ProgressView().controlSize(.small) }
                }
                if let error = refreshErrors[id] {
                    Text(error).font(.system(size: 11)).foregroundStyle(Color.error).lineLimit(3).textSelection(.enabled)
                }
            }
            field("思考强度") {
                Picker("", selection: binding(id, \.thinking)) {
                    ForEach(ThinkingLevel.allCases) { level in Text(level.title).tag(level) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            Stepper("最高并发：\(config.concurrency)", value: binding(id, \.concurrency), in: 1...16)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button("测试连接") { test(id) }.disabled(testing.contains(id))
                    if testing.contains(id) {
                        ProgressView().controlSize(.small)
                        Text("正在连接…").font(.system(size: 11)).foregroundStyle(Color.textSecondary)
                    }
                }
                if let result = results[id] {
                    Label(result.message, systemImage: result.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(result.ok ? Color.success : Color.error)
                        .lineLimit(3).textSelection(.enabled)
                }
                Text("测试会发送一条极短请求，可能产生少量费用。")
                    .font(.system(size: 11)).foregroundStyle(Color.textSecondary)
            }
            Spacer(minLength: 4)
            Button("术语表…") {
                Terminology.ensureGlobalFile()
                NSWorkspace.shared.open(Terminology.globalURL)
            }
        }
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13)).foregroundStyle(Color.textPrimary)
            content()
        }
    }

    private func binding<Value>(_ id: ProviderID, _ keyPath: WritableKeyPath<ProviderConfig, Value>) -> Binding<Value> {
        Binding(get: { configs[id]![keyPath: keyPath] }, set: { value in change(id) { $0[keyPath: keyPath] = value } })
    }

    private func change(_ id: ProviderID, _ update: (inout ProviderConfig) -> Void) {
        guard var config = configs[id] else { return }
        let oldKey = config.apiKey
        update(&config)
        configs[id] = config
        ProviderStore.save(config)
        if config.apiKey != oldKey { Keychain.set("apiKey.\(id.rawValue)", config.apiKey) }
        results[id] = nil
    }

    private func setCurrent(_ id: ProviderID) {
        change(id) { $0.enabled = true }
        current = id
        ProviderStore.setCurrent(id)
    }

    private func llmConfig(_ id: ProviderID) -> LLMConfig {
        let config = configs[id]!
        return LLMConfig(provider: id, baseURL: config.effectiveBaseURL, model: config.model,
                         apiKey: config.apiKey, concurrency: config.concurrency,
                         proxy: AppSettings.proxy, thinking: config.thinking)
    }

    private func refresh(_ id: ProviderID) {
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

    private func test(_ id: ProviderID) {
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
        let message = key.isEmpty ? raw : raw.replacingOccurrences(of: key, with: "[已隐藏]")
        return message
    }
}
