import Foundation
import Synchronization

enum TranslationProgress: Sendable {
    case segmenting(done: Int, total: Int)
    case translating(done: Int, total: Int)
}

struct TranslationReport: Sendable {
    var cueCount: Int
    var untranslated: Int
    var batches: Int
    /// 批次级 API 失败的原因（去重）
    var errors: [String]
}

/// 原生翻译入口：词级化 → 预分句 → 分批 → 每批（LLM 断句 → 对齐 → 翻译）并发流水线 → 写出双语 SRT。
struct Translator: Sendable {
    let config: LLMConfig

    func translate(sourceSRT: URL, outputEN: URL, outputZH: URL, title: String, contextDir: URL,
                   progress: @escaping @Sendable (TranslationProgress) -> Void) async throws -> TranslationReport {
        let client = try LLMClient(config)

        var cues = try SRTFile.load(sourceSRT)
        if !SRTFile.isWordLevel(cues) { cues = SRTFile.splitToWords(cues) }
        let words = cues
        let sentences = SegmentationRules.hardSplit(SegmentationRules.presplit(words.map(\.text)), maxWords: Batching.maxWords)
        let batches = Batching.partition(sentences).map { r in
            Array(words[sentences[r.lowerBound].lowerBound..<sentences[r.upperBound - 1].upperBound])
        }

        let translator = BatchTranslator(llm: client, terminology: .load(local: contextDir.appending(path: "terminology.txt")),
                                         context: Self.context(title: title, dir: contextDir))
        let total = batches.count
        let segmented = Mutex(0)
        progress(.segmenting(done: 0, total: total))
        progress(.translating(done: 0, total: total))

        typealias BatchResult = (segments: [TextCue], items: [TranslationItem], error: String?)
        var results = [BatchResult?](repeating: nil, count: total)
        try await withThrowingTaskGroup(of: (Int, BatchResult).self) { group in
            for (index, batch) in batches.enumerated() {
                group.addTask {
                    let segments = try await segment(batch, client)
                    progress(.segmenting(done: segmented.withLock { $0 += 1; return $0 }, total: total))
                    let (items, error) = try await translator.run(segments.map(\.text))
                    return (index, (segments, items, error))
                }
            }
            var done = 0
            for try await (index, result) in group {
                results[index] = result
                done += 1
                progress(.translating(done: done, total: total))
            }
        }

        var en: [TextCue] = [], zh: [TextCue] = [], untranslated = 0
        for result in results.compactMap({ $0 }) {
            for (seg, item) in zip(result.segments, result.items) where !item.discarded {
                var english = SRTFile.normalizeEnglish(item.optimized)
                if english.isEmpty { english = SRTFile.normalizeEnglish(seg.text) }
                let chinese = SRTFile.normalizeChinese(item.translation)
                if chinese.isEmpty { untranslated += 1 }
                en.append(TextCue(text: english, start: seg.start, end: seg.end))
                zh.append(TextCue(text: chinese, start: seg.start, end: seg.end))
            }
        }
        try Task.checkCancellation()
        try SRTFile.write(en, to: outputEN)
        try SRTFile.write(zh, to: outputZH)

        var errors: [String] = []
        for e in results.compactMap({ $0?.error }) where !errors.contains(e) { errors.append(e) }
        return TranslationReport(cueCount: en.count, untranslated: untranslated, batches: total, errors: errors)
    }

    /// 发一个极短请求验证配置；失败时抛出错误。
    func testConnection() async throws {
        _ = try await LLMClient(config).chat([("user", "Reply with OK.")], temperature: 0, timeout: 30)
    }

    // MARK: 断句

    /// LLM 断句 + 本地后处理 + 时间戳对齐 + 合并短段。LLM 失败时降级为纯规则断句。
    private func segment(_ words: [TextCue], _ client: LLMClient) async throws -> [TextCue] {
        let text = words.map(\.text).joined(separator: " ")
        var sentences = [text]
        do { sentences = try await llmSplit(text, client) } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
        }
        return Aligner.mergeShort(Aligner.align(words, SegmentationRules.refine(sentences)))
    }

    private func llmSplit(_ text: String, _ client: LLMClient) async throws -> [String] {
        let system = Prompts.split.replacingOccurrences(of: "{max_word_count_english}", with: String(SegmentationRules.maxWords))
        var lastError: Error = LLMError.emptyContent
        for _ in 0..<3 {
            do {
                let (content, _) = try await client.chat([("system", system), ("user", "Segment this subtitle text:\n" + text)],
                                                         temperature: 0.2)
                let sentences = content
                    .replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: [.regularExpression, .caseInsensitive])
                    .replacingOccurrences(of: "\\s*\\n+\\s*", with: " ", options: .regularExpression)
                    .components(separatedBy: "<br>")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if sentences.isEmpty { throw LLMError.emptyContent }
                return sentences
            } catch LLMError.emptyContent {
                lastError = LLMError.emptyContent
            }
        }
        throw lastError
    }

    // MARK: 上下文

    /// `<reference>` 内容：影片目录 context.txt（若有）+ `Terminology hints:` 标题行。
    private static func context(title: String, dir: URL) -> String {
        let external = (try? String(contentsOf: dir.appending(path: "context.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hints = title.isEmpty ? "" : "Terminology hints:\n- \(title)"
        return [external, hints].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
