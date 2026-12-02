import Foundation

enum AppSettings {
    enum Key {
        static let libraryRoot = "libraryRoot"
        static let fullscreenOnOpen = "fullscreenOnOpen"
        static let apiBaseURL = "apiBaseURL"
        static let apiModel = "apiModel"
        static let concurrency = "translationConcurrency"
        static let legacyImported = "legacyTranslationImported"
        static let proxy = "proxy"
        static let subtitleMode = "subtitleMode"
        static let subtitleSize = "subtitleSize"
        static let subtitleBackgroundStyle = "subtitleBackgroundStyle"
        static let translationOnTop = "translationOnTop"
        /// JSON 编码的 SubtitleLineStyle
        static let subtitleOriginalStyle = "subtitleOriginalStyle"
        static let subtitleTranslationStyle = "subtitleTranslationStyle"
        static let subtitleBottomOffset = "subtitleBottomOffset"
        static let appearance = "appearance"
        static let volume = "playerVolume"
        static let muted = "playerMuted"
        static let libraryViewMode = "libraryViewMode"
        static let translationMode = "translationMode"
        static let translationTrigger = "translationTrigger"
    }

    static let defaultLibraryRoot = NSHomeDirectory() + "/Movies/Potato"
    static let apiKeyAccount = "apiKey"
    static let defaultProxy = ""

    static var translationMode: TranslationMode {
        get {
            UserDefaults.standard.string(forKey: Key.translationMode).flatMap(TranslationMode.init(rawValue:)) ?? .onDemand
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.translationMode)
        }
    }

    static var translationTrigger: TranslationTrigger {
        get {
            UserDefaults.standard.string(forKey: Key.translationTrigger).flatMap(TranslationTrigger.init(rawValue:)) ?? .autoOnPlay
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: Key.translationTrigger)
        }
    }

    private static func string(_ key: String, _ fallback: String) -> String {
        let v = UserDefaults.standard.string(forKey: key) ?? ""
        return v.isEmpty ? fallback : v
    }

    private static func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }

    static var libraryRoot: URL { URL(fileURLWithPath: expand(string(Key.libraryRoot, defaultLibraryRoot))) }
    static var llmConfig: LLMConfig {
        guard let id = ProviderStore.current else {
            return LLMConfig(provider: .custom, baseURL: "", model: "", apiKey: "", concurrency: 4, proxy: proxy, thinking: .off)
        }
        let config = ProviderStore.load(id)
        return LLMConfig(provider: id, baseURL: config.enabled ? config.effectiveBaseURL : "",
                         model: config.enabled ? config.model : "", apiKey: config.apiKey,
                         concurrency: config.concurrency, proxy: proxy, thinking: config.thinking)
    }

    /// 首次启动：设置未配置且旧版 ~/.config/subtitle-translator/.env 存在时，一次性导入 API 配置（Key 存钥匙串）。
    static func importLegacyOnce() {
        defer { ProviderStore.migrateOnce() }
        let d = UserDefaults.standard
        guard !d.bool(forKey: Key.legacyImported) else { return }
        d.set(true, forKey: Key.legacyImported)
        guard d.string(forKey: Key.apiBaseURL) == nil, d.string(forKey: Key.apiModel) == nil,
              let text = try? String(contentsOfFile: NSHomeDirectory() + "/.config/subtitle-translator/.env", encoding: .utf8)
        else { return }
        var env: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { continue }
            env[String(t[..<eq]).trimmingCharacters(in: .whitespaces)] =
                t[t.index(after: eq)...].trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
        }
        if let v = env["OPENAI_BASE_URL"] { d.set(v, forKey: Key.apiBaseURL) }
        if let v = env["LLM_MODEL"] { d.set(v, forKey: Key.apiModel) }
        if let v = env["OPENAI_API_KEY"] { Keychain.set(apiKeyAccount, v) }
    }
    /// 允许用户清空代理，因此不做空值回退。
    static var proxy: String { UserDefaults.standard.string(forKey: Key.proxy) ?? defaultProxy }
}

func formatTime(_ seconds: Double) -> String {
    let s = Int(max(0, seconds.isFinite ? seconds : 0))
    let (h, m, sec) = (s / 3600, s % 3600 / 60, s % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

enum TranslationMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case onDemand
    case full

    var id: String { rawValue }

    var label: String {
        switch self {
        case .onDemand: "按需翻译"
        case .full: "完整翻译"
        }
    }
}

enum TranslationTrigger: String, CaseIterable, Codable, Identifiable, Sendable {
    case autoOnPlay
    case manual

    var id: String { rawValue }

    var label: String {
        switch self {
        case .autoOnPlay: "播放时自动开始"
        case .manual: "手动开始"
        }
    }
}

enum ProviderProtocol: Sendable { case openAIChat, anthropicMessages }

enum ProviderID: String, CaseIterable, Codable, Identifiable, Sendable {
    case openai, anthropic, gemini, deepseek, openrouter, custom

    var id: String { rawValue }

    var name: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        case .deepseek: "DeepSeek"
        case .openrouter: "OpenRouter"
        case .custom: "OpenAI 兼容"
        }
    }

    var protocolKind: ProviderProtocol { self == .anthropic ? .anthropicMessages : .openAIChat }

    var extraHeaders: [String: String] {
        switch self {
        case .anthropic: ["anthropic-version": "2023-06-01"]
        case .openrouter: ["HTTP-Referer": "https://github.com", "X-Title": "Potato"]
        default: [:]
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openai: "https://api.openai.com/v1"
        case .anthropic: "https://api.anthropic.com"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .deepseek: "https://api.deepseek.com"
        case .openrouter: "https://openrouter.ai/api/v1"
        case .custom: ""
        }
    }

    var recommendedModels: [String] {
        switch self {
        case .openai: ["gpt-5.4-mini"]
        case .anthropic: ["claude-haiku-4-5"]
        case .gemini: ["gemini-flash-latest"]
        case .deepseek: ["deepseek-v4-flash"]
        case .openrouter: ["deepseek/deepseek-v4-flash"]
        case .custom: []
        }
    }
}

enum ThinkingLevel: String, CaseIterable, Codable, Identifiable, Sendable {
    case off, low, medium, high
    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "关闭"
        case .low: "低"
        case .medium: "中"
        case .high: "高"
        }
    }
    var anthropicBudget: Int {
        switch self {
        case .off: 0
        case .low: 1024
        case .medium: 4096
        case .high: 16384
        }
    }
}

struct ProviderConfig: Sendable {
    var id: ProviderID
    var enabled: Bool
    var baseURL: String
    var apiKey: String
    var model: String
    var thinking: ThinkingLevel
    var concurrency: Int
    var models: [String]

    var effectiveBaseURL: String {
        let value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? id.defaultBaseURL : value
    }

    var configured: Bool {
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !effectiveBaseURL.isEmpty && (id == .custom || !apiKey.isEmpty)
    }
}

enum ProviderStore {
    private static let currentKey = "provider.current"
    private static let migratedKey = "provider.migrated"

    static var current: ProviderID? {
        migrateOnce()
        return UserDefaults.standard.string(forKey: currentKey).flatMap(ProviderID.init(rawValue:))
    }

    static func setCurrent(_ id: ProviderID?) {
        if let id {
            UserDefaults.standard.set(id.rawValue, forKey: currentKey)
            UserDefaults.standard.set(true, forKey: key(id, "enabled"))
        } else {
            UserDefaults.standard.removeObject(forKey: currentKey)
        }
    }

    private static func key(_ id: ProviderID, _ field: String) -> String { "provider.\(id.rawValue).\(field)" }

    static func load(_ id: ProviderID) -> ProviderConfig {
        migrateOnce()
        let d = UserDefaults.standard
        let n = d.object(forKey: key(id, "concurrency")) as? Int ?? 4
        return ProviderConfig(id: id, enabled: d.bool(forKey: key(id, "enabled")),
                              baseURL: d.string(forKey: key(id, "baseURL")) ?? "",
                              apiKey: Keychain.get("apiKey.\(id.rawValue)"),
                              model: d.string(forKey: key(id, "model")) ?? "",
                              thinking: ThinkingLevel(rawValue: d.string(forKey: key(id, "thinking")) ?? "") ?? .off,
                              concurrency: min(16, max(1, n)), models: d.stringArray(forKey: key(id, "models")) ?? [])
    }

    static func save(_ config: ProviderConfig) {
        let d = UserDefaults.standard
        let id = config.id
        d.set(config.enabled, forKey: key(id, "enabled"))
        d.set(config.baseURL, forKey: key(id, "baseURL"))
        d.set(config.model, forKey: key(id, "model"))
        d.set(config.thinking.rawValue, forKey: key(id, "thinking"))
        d.set(min(16, max(1, config.concurrency)), forKey: key(id, "concurrency"))
        d.set(config.models, forKey: key(id, "models"))
    }

    /// 旧版单配置只迁一次，保留旧钥匙串项作为备份。
    static func migrateOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: migratedKey) else { return }
        let base = d.string(forKey: AppSettings.Key.apiBaseURL) ?? ""
        let model = d.string(forKey: AppSettings.Key.apiModel) ?? ""
        let oldKey = Keychain.get(AppSettings.apiKeyAccount)
        guard !base.isEmpty || !model.isEmpty || !oldKey.isEmpty else {
            d.set(true, forKey: migratedKey)
            return
        }
        let id = ProviderID.custom
        d.set(base, forKey: key(id, "baseURL"))
        d.set(model, forKey: key(id, "model"))
        d.set(true, forKey: key(id, "enabled"))
        let oldConcurrency = d.integer(forKey: AppSettings.Key.concurrency)
        d.set(min(16, max(1, oldConcurrency > 0 ? oldConcurrency : 4)), forKey: key(id, "concurrency"))
        if !oldKey.isEmpty {
            Keychain.set("apiKey.custom", oldKey)
            guard Keychain.get("apiKey.custom") == oldKey else { return }
        }
        d.set(id.rawValue, forKey: currentKey)
        d.set(true, forKey: migratedKey)
    }
}
