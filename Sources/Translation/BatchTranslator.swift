import Foundation

struct TranslationItem: Sendable {
    var id: Int
    var original: String
    var optimized: String
    var translation: String
    var discarded: Bool

    var failed: Bool { !discarded && translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// 一个翻译批次：批量翻译 → 失败项批量重试 1 次 → 单条降级 2 次（移植自 translation_execution.py / translation_retry.py）。
struct BatchTranslator: Sendable {
    let llm: any LLMChatClient
    let terminology: Terminology
    let context: String
    /// 增强模式降温至 0.3；批量、重试与单条降级共用。
    var temperature = 0.7
    /// 增强模式的邻批只读原文；为空时提示词与默认模式一致。
    var neighbors: (before: String, after: String) = ("", "")

    private var hasNeighbors: Bool { !neighbors.before.isEmpty || !neighbors.after.isEmpty }

    private func withNeighbors(_ subtitles: String) -> String {
        guard hasNeighbors else { return subtitles }
        let before = neighbors.before.isEmpty ? "" : "<context_before>\(neighbors.before)</context_before>\n"
        let after = neighbors.after.isEmpty ? "" : "\n<context_after>\(neighbors.after)</context_after>"
        return before + subtitles + after
    }

    /// 某次 API 调用彻底失败时，error 非 nil，剩余失败项保留原文、译文为空。
    func run(_ texts: [String]) async throws -> (items: [TranslationItem], error: String?, isFatal: Bool) {
        let pairs = texts.enumerated().map { (id: $0.offset + 1, text: $0.element) }
        var items: [TranslationItem]
        do { items = try await request(pairs) } catch {
            try Self.rethrowCancellation(error)
            let fatal = (error as? LLMError)?.isFatalForAutoFollow == true
            return (pairs.map { Self.placeholder($0.id, $0.text) }, error.localizedDescription, fatal)
        }

        var failed = items.filter(\.failed)
        if failed.isEmpty { return (items, nil, false) }
        do {
            let retried = try await request(failed.map { (id: $0.id, text: $0.original) })
            for r in retried where !r.failed { items[r.id - 1] = r }
        } catch {
            try Self.rethrowCancellation(error)
            let fatal = (error as? LLMError)?.isFatalForAutoFollow == true
            return (items, error.localizedDescription, fatal)
        }

        failed = items.filter(\.failed)
        await withTaskGroup(of: TranslationItem?.self) { group in
            for f in failed { group.addTask { await single(f.id, f.original) } }
            for await s in group { if let s { items[s.id - 1] = s } }
        }
        try Task.checkCancellation()
        return (items, nil, false)
    }

    private static func rethrowCancellation(_ error: Error) throws {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
    }

    private static func placeholder(_ id: Int, _ text: String) -> TranslationItem {
        TranslationItem(id: id, original: text, optimized: text, translation: "", discarded: false)
    }

    // MARK: 批量请求

    private func request(_ pairs: [(id: Int, text: String)]) async throws -> [TranslationItem] {
        let source = pairs.map { "\"\($0.id)\": \(Self.jsonString($0.text))" }.joined(separator: ", ")
        var user = withNeighbors("<subtitles>{\(source)}</subtitles>")
        if !context.isEmpty { user += "\n\n<reference>\n\(context)\n</reference>" }
        let system = Prompts.translate
            .replacingOccurrences(of: "{target_language}", with: Terminology.language)
            .replacingOccurrences(of: "{terminology}", with: terminology.prompt(for: pairs.map(\.text).joined(separator: "\n")))
            + (hasNeighbors ? Prompts.neighborRule : "")

        let parsed: [String: Parsed]
        do {
            let (content, finish) = try await llm.chat([("system", system), ("user", user)], temperature: temperature, format: llm.translationFormat)
            if finish == "length" { throw LLMError.truncated }
            parsed = Self.parse(content)
        } catch LLMError.emptyContent {
            parsed = [:]
        } catch LLMError.truncated {
            parsed = [:]
        }

        return pairs.map { id, original in
            let item = parsed[String(id)]
            var optimized = item?.optimized ?? ""
            var shifted = false
            if optimized.isEmpty {
                optimized = original
            } else if Self.isSuspiciousShift(original, optimized) {
                optimized = original
                shifted = true
            }
            return TranslationItem(id: id, original: original, optimized: optimized,
                                   translation: shifted ? "" : item?.translation ?? "",
                                   discarded: !shifted && item?.discarded == true)
        }
    }

    // MARK: 单条降级

    private func single(_ id: Int, _ text: String) async -> TranslationItem? {
        let system = Prompts.single
            .replacingOccurrences(of: "{target_language}", with: Terminology.language)
            .replacingOccurrences(of: "{terminology}", with: terminology.prompt(for: text))
            + (hasNeighbors ? Prompts.neighborRule : "")
        let user = withNeighbors("<subtitles>\(text)</subtitles>") + (context.isEmpty ? "" : "\n<reference>\(context)</reference>")
        for _ in 0..<2 {
            if Task.isCancelled { return nil }
            do {
                let (content, finish) = try await llm.chat([("system", system), ("user", user)], temperature: temperature)
                if finish == "length" { continue }
                return TranslationItem(id: id, original: text, optimized: text,
                                       translation: content.trimmingCharacters(in: .whitespacesAndNewlines), discarded: false)
            } catch LLMError.emptyContent {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    // MARK: 响应解析（仅 JSON）

    struct Parsed {
        var optimized: String
        var translation: String
        var discarded: Bool
    }

    static func parse(_ response: String) -> [String: Parsed] {
        var s = response.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "(?s)```(?:json|xml)?\\s*(.*?)```", with: "$1", options: [.regularExpression, .caseInsensitive])
        guard let json = try? JSONSerialization.jsonObject(with: Data(s.trimmingCharacters(in: .whitespacesAndNewlines).utf8)) else { return [:] }

        var items: [[String: Any]] = []
        if let dict = json as? [String: Any] {
            if let list = dict["subtitles"] as? [[String: Any]] {
                items = list
            } else {
                items = dict.compactMap { key, value in (value as? [String: Any]).map { $0.merging(["id": key]) { $1 } } }
            }
        } else if let list = json as? [[String: Any]] {
            items = list
        }

        var out: [String: Parsed] = [:]
        for item in items {
            guard let id = (item["id"] as? Int).map(String.init) ?? item["id"] as? String else { continue }
            func text(_ keys: String...) -> String {
                keys.lazy.compactMap { item[$0] as? String }.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            out[id] = Parsed(optimized: text("optimized_subtitle", "optimized"), translation: text("translation"),
                             discarded: item["discarded"] as? Bool == true)
        }
        return out
    }

    /// 与 Python `json.dumps(ensure_ascii=False)` 的字符串转义一致。
    static func jsonString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }

    // MARK: optimized 错位检测

    private static func tokens(_ s: String) -> [String] {
        s.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.map(String.init)
    }

    /// optimized 是否疑似搬移了其他字幕的内容。原文不足 4 个词元时不检测。
    static func isSuspiciousShift(_ original: String, _ optimized: String) -> Bool {
        let ot = tokens(original), nt = tokens(optimized)
        guard ot.count >= 4, !nt.isEmpty else { return false }
        let punctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")
        func plain(_ s: String) -> String { String(s.lowercased().filter { !punctuation.contains($0) }) }
        if plain(original) == plain(optimized) { return false }

        let os = Set(ot), ns = Set(nt)
        let coverage = Double(os.intersection(ns).count) / Double(os.count)
        let extra = Double(ns.subtracting(os).count) / Double(ns.count)
        let lengthRatio = Double(nt.count) / Double(ot.count)
        return coverage < 0.45 || (lengthRatio > 1.8 && extra > 0.35)
    }
}
