import Foundation

/// 增强翻译的全片简报（摘要 + 自动术语），存影片目录 `translation-brief.json`，按源字幕指纹校验。
struct TranslationBrief: Codable, Sendable, Equatable {
    struct Term: Codable, Sendable, Equatable {
        var source: String
        var target: String
        var aliases: [String]?
    }

    static let currentVersion = 1
    static let maxInputWords = 20_000
    static let headWords = 3_000
    static let maxTerms = 40

    var version = currentVersion
    var sourceFingerprint: String
    var summary: String
    var terms: [Term]

    var entries: [Terminology.Entry] {
        terms.map { Terminology.Entry(term: $0.source, translation: $0.target, aliases: $0.aliases ?? []) }
    }

    static func load(_ url: URL, fingerprint: String) -> TranslationBrief? {
        guard let data = try? Data(contentsOf: url),
              let brief = try? JSONDecoder().decode(TranslationBrief.self, from: data),
              brief.version == currentVersion, brief.sourceFingerprint == fingerprint
        else { return nil }
        return brief
    }

    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// 一次低温 JSON 调用生成简报；超时 30 秒。
    static func generate(plan: TranslationPlan, title: String, client: any LLMChatClient) async throws -> TranslationBrief {
        let sentences = plan.batches.flatMap { $0.fallbackCues.map(\.text) }
        var user = "<transcript>\n\(sample(sentences).joined(separator: "\n"))\n</transcript>"
        if !title.isEmpty { user = "<title>\(title)</title>\n" + user }
        let system = Prompts.brief.replacingOccurrences(of: "{target_language}", with: Terminology.language)
        let format: ResponseFormat = client.translationFormat == .none ? .none : .jsonObject
        let (content, _) = try await client.chat([("system", system), ("user", user)], temperature: 0.2, format: format, timeout: 30)
        guard let parsed = parse(content) else { throw LLMError.emptyContent }
        return TranslationBrief(sourceFingerprint: plan.sourceFingerprint, summary: parsed.summary, terms: parsed.terms)
    }

    /// 超出词数上限时：保留开头约 3000 词与最后一句，中间按句均匀抽样。
    static func sample(_ sentences: [String], maxWords: Int = maxInputWords, headWords: Int = headWords) -> [String] {
        let counts = sentences.map(SegmentationRules.countWords)
        guard counts.reduce(0, +) > maxWords, sentences.count > 2 else { return sentences }
        var head = 0, used = 0
        while head < sentences.count - 1, used + counts[head] <= headWords { used += counts[head]; head += 1 }
        let tail = sentences.count - 1
        let middleWords = counts[head..<tail].reduce(0, +)
        let ratio = Double(max(0, maxWords - used - counts[tail])) / Double(max(middleWords, 1))
        // 每句按比例累加配额，配额够整句时选入：选入总词数不超预算且分布均匀。
        var picked: [Int] = [], quota = 0.0
        for i in head..<tail {
            quota += Double(counts[i]) * ratio
            if quota >= Double(counts[i]) { picked.append(i); quota -= Double(counts[i]) }
        }
        return (Array(0..<head) + picked + [tail]).map { sentences[$0] }
    }

    static func parse(_ response: String) -> (summary: String, terms: [Term])? {
        let s = response.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: [.regularExpression, .caseInsensitive])
        guard let lo = s.firstIndex(of: "{"), let hi = s.lastIndex(of: "}"),
              let json = try? JSONSerialization.jsonObject(with: Data(s[lo...hi].utf8)) as? [String: Any]
        else { return nil }
        let summary = (json["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let terms = (json["terms"] as? [[String: Any]] ?? []).compactMap { t -> Term? in
            guard let source = (t["source"] as? String)?.trimmingCharacters(in: .whitespaces), !source.isEmpty, source.count <= 60,
                  let target = (t["target"] as? String)?.trimmingCharacters(in: .whitespaces), !target.isEmpty
            else { return nil }
            let aliases = (t["aliases"] as? [String])?.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != source }
            return Term(source: source, target: target, aliases: aliases?.isEmpty == false ? aliases : nil)
        }
        guard !summary.isEmpty || !terms.isEmpty else { return nil }
        return (summary, Array(terms.prefix(maxTerms)))
    }
}
