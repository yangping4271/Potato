import Foundation
import Synchronization

struct LLMConfig: Sendable {
    var provider: ProviderID
    var baseURL: String
    var model: String
    var apiKey: String
    var concurrency: Int
    var proxy: String
    var thinking: ThinkingLevel
}

enum LLMError: LocalizedError {
    case notConfigured
    case http(status: Int, message: String)
    case emptyContent
    case truncated

    var errorDescription: String? {
        switch self {
        case .notConfigured: "请先在 设置 > AI 供应商 中选择供应商并填写模型"
        case .http(let status, let message): "HTTP \(status)：\(message)"
        case .emptyContent: "模型返回空内容"
        case .truncated: "模型输出被截断"
        }
    }
}

enum ResponseFormat { case none, jsonSchema, jsonObject }

/// 非流式聊天客户端，并发由 `Limiter` 限制。
final class LLMClient: Sendable {
    private actor Limiter {
        private var available: Int
        private var waiters: [CheckedContinuation<Void, Never>] = []
        init(_ n: Int) { available = max(1, n) }
        func acquire() async {
            if available > 0 { available -= 1 } else { await withCheckedContinuation { waiters.append($0) } }
        }
        func release() {
            if waiters.isEmpty { available += 1 } else { waiters.removeFirst().resume() }
        }
    }

    let settings: LLMConfig
    private let base: URL
    private let endpoint: URL
    private let host: String
    private let session: URLSession
    private let limiter: Limiter
    private let sessionID = "potato-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private let formatUnsupported = Mutex(false)

    init(_ settings: LLMConfig) throws {
        guard !settings.baseURL.trimmingCharacters(in: .whitespaces).isEmpty,
              !settings.model.trimmingCharacters(in: .whitespaces).isEmpty,
              (settings.provider == .custom || !settings.apiKey.isEmpty),
              let base = URL(string: settings.baseURL.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
              ["http", "https"].contains(base.scheme?.lowercased() ?? ""), base.host != nil
        else { throw LLMError.notConfigured }
        self.settings = settings
        self.base = base
        endpoint = base.appending(path: settings.provider.protocolKind == .anthropicMessages ? "v1/messages" : "chat/completions")
        host = (base.host ?? "").lowercased()
        limiter = Limiter(settings.concurrency)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        if let proxy = URL(string: settings.proxy.trimmingCharacters(in: .whitespaces)), let h = proxy.host, let port = proxy.port {
            config.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": h, "HTTPPort": port,
                "HTTPSEnable": 1, "HTTPSProxy": h, "HTTPSPort": port,
            ]
        }
        session = URLSession(configuration: config)
    }

    /// 翻译批次用：优先结构化输出，不支持时回退并记住。
    var translationFormat: ResponseFormat {
        if settings.provider.protocolKind == .anthropicMessages || formatUnsupported.withLock({ $0 }) { return .none }
        return settings.provider == .deepseek ? .jsonObject : .jsonSchema
    }

    private static let userAgent: String = {
        "Potato/" + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev")
    }()

    /// 返回 (content, finish_reason)。网络错误/408/409/429/5xx 指数退避重试 2 次。
    func chat(_ messages: [(role: String, content: String)], temperature: Double, format: ResponseFormat = .none,
              timeout: TimeInterval = 80) async throws -> (content: String, finishReason: String?) {
        do {
            return try await send(messages, temperature, format, timeout)
        } catch LLMError.http(400, let message) where settings.provider.protocolKind == .openAIChat && format != .none && Self.isFormatUnsupported(message) {
            formatUnsupported.withLock { $0 = true }
            return try await send(messages, temperature, .none, timeout)
        }
    }

    private static func isFormatUnsupported(_ message: String) -> Bool {
        let m = message.lowercased()
        return ["response_format", "json_schema", "json_object"].contains(where: m.contains)
            && ["not support", "unsupported", "not available"].contains(where: m.contains)
    }

    func makeRequest(_ messages: [(role: String, content: String)], temperature: Double,
                     format: ResponseFormat = .none, timeout: TimeInterval = 80) throws -> URLRequest {
        var body: [String: Any] = ["model": settings.model, "stream": false]
        if settings.provider.protocolKind == .anthropicMessages {
            body["system"] = messages.filter { $0.role == "system" }.map(\.content).joined(separator: "\n\n")
            body["messages"] = messages.filter { $0.role != "system" }.map { ["role": $0.role, "content": $0.content] }
            let budget = settings.thinking.anthropicBudget
            body["max_tokens"] = budget + 8192
            if budget > 0 { body["thinking"] = ["type": "enabled", "budget_tokens": budget] }
            else { body["temperature"] = temperature }
        } else {
            body["temperature"] = temperature
            body["messages"] = messages.map { ["role": $0.role, "content": $0.content] }
            switch format {
            case .none: break
            case .jsonObject: body["response_format"] = ["type": "json_object"]
            case .jsonSchema: body["response_format"] = Self.schema
            }
            switch settings.provider {
            case .openai:
                let name = settings.model.lowercased()
                if name.hasPrefix("gpt-5") || name.hasPrefix("gpt-6") || ["o1", "o3", "o4"].contains(where: name.hasPrefix) {
                    body["reasoning_effort"] = settings.thinking == .off ? "none" : settings.thinking.rawValue
                }
            case .gemini:
                body["reasoning_effort"] = settings.thinking == .off ? "none" : settings.thinking.rawValue
            case .deepseek:
                body["thinking"] = ["type": settings.thinking == .off ? "disabled" : "enabled"]
            case .openrouter:
                body["reasoning"] = ["effort": settings.thinking == .off ? "none" : settings.thinking.rawValue]
            case .custom:
                body.merge(Self.thinkingFields(host: host, model: settings.model, level: settings.thinking)) { $1 }
            case .anthropic: break
            }
        }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        addHeaders(to: &request)
        return request
    }

    private func addHeaders(to request: inout URLRequest) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        if settings.provider.protocolKind == .anthropicMessages {
            request.setValue(settings.apiKey, forHTTPHeaderField: "x-api-key")
        } else if !settings.apiKey.isEmpty {
            request.setValue("Bearer " + settings.apiKey, forHTTPHeaderField: "Authorization")
        }
        for (header, value) in settings.provider.extraHeaders { request.setValue(value, forHTTPHeaderField: header) }
        if settings.provider == .custom && host.hasSuffix("opencode.ai") {
            request.setValue(sessionID, forHTTPHeaderField: "x-opencode-session")
        }
    }

    static func fetchModels(_ config: LLMConfig) async throws -> [String] {
        var listConfig = config
        if listConfig.model.isEmpty { listConfig.model = "model-list" }
        let client = try LLMClient(listConfig)
        let url = client.base.appending(path: config.provider.protocolKind == .anthropicMessages ? "v1/models" : "models")
        var request = URLRequest(url: url, timeoutInterval: 30)
        client.addHeaders(to: &request)
        let (data, response) = try await client.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw LLMError.http(status: status, message: errorMessage(data)) }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [[String: Any]] else { throw LLMError.emptyContent }
        return rows.compactMap { $0["id"] as? String }.sorted()
    }

    private func send(_ messages: [(role: String, content: String)], _ temperature: Double, _ format: ResponseFormat,
                      _ timeout: TimeInterval) async throws -> (content: String, finishReason: String?) {
        let request = try makeRequest(messages, temperature: temperature, format: format, timeout: timeout)

        var delay = 0.5
        var attempt = 0
        while true {
            await limiter.acquire()
            let result: Result<(Data, URLResponse), Error>
            do { result = .success(try await session.data(for: request)) } catch { result = .failure(error) }
            await limiter.release()
            try Task.checkCancellation()

            do {
                let (data, response) = try result.get()
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else { throw LLMError.http(status: status, message: Self.errorMessage(data)) }
                return try Self.parse(data, provider: settings.provider)
            } catch let e as LLMError {
                guard case .http(let status, _) = e, [408, 409, 429].contains(status) || status >= 500, attempt < 2 else { throw e }
            } catch let e as URLError where e.code != .cancelled {
                if attempt >= 2 { throw e }
            }
            try await Task.sleep(for: .seconds(delay))
            delay *= 2
            attempt += 1
        }
    }

    static func errorMessage(_ data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let e = json["error"] as? [String: Any], let m = e["message"] as? String { return m }
            if let m = json["message"] as? String { return m }
        }
        return String(decoding: data.prefix(300), as: UTF8.self)
    }

    private static func parse(_ data: Data, provider: ProviderID) throws -> (String, String?) {
        if provider == .anthropic {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.emptyContent }
            if json["stop_reason"] as? String == "max_tokens" { throw LLMError.truncated }
            let content = (json["content"] as? [[String: Any]] ?? [])
                .compactMap { $0["text"] as? String }.joined()
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LLMError.emptyContent }
            return (content, json["stop_reason"] as? String)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (json["choices"] as? [[String: Any]])?.first,
              let content = (choice["message"] as? [String: Any])?["content"] as? String,
              !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw LLMError.emptyContent }
        return (content, choice["finish_reason"] as? String)
    }

    /// 兼容端点沿用按模型名推断的思考字段。
    static func thinkingFields(host: String, model: String, level: ThinkingLevel = .off) -> [String: Any] {
        let name = model.lowercased().split(separator: "/").last.map(String.init) ?? ""
        if host.hasSuffix("openrouter.ai") { return ["reasoning": ["effort": level == .off ? "none" : level.rawValue]] }
        if ["deepseek", "glm", "kimi", "minimax", "doubao"].contains(where: name.hasPrefix) {
            return ["thinking": ["type": level == .off ? "disabled" : "enabled"]]
        }
        if name.hasPrefix("qwen") { return ["enable_thinking": level != .off] }
        if name.hasPrefix("gpt-5") || name.hasPrefix("gpt-6") || ["o1", "o3", "o4"].contains(where: name.hasPrefix) {
            return ["reasoning_effort": level == .off ? "none" : level.rawValue]
        }
        return [:]
    }

    private static var schema: [String: Any] { [
        "type": "json_schema",
        "json_schema": [
            "name": "subtitle_translation_batch", "strict": true,
            "schema": [
                "type": "object",
                "properties": ["subtitles": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": ["id": ["type": "integer"], "optimized": ["type": "string"],
                                       "translation": ["type": "string"], "discarded": ["type": "boolean"]],
                        "required": ["id", "optimized", "translation", "discarded"],
                        "additionalProperties": false,
                    ] as [String: Any],
                ] as [String: Any]],
                "required": ["subtitles"], "additionalProperties": false,
            ] as [String: Any],
        ] as [String: Any],
    ] }
}
