import Foundation

struct TranslationReport: Sendable {
    var cueCount: Int
    var untranslated: Int
    var batches: Int
    /// 批次级 API 失败的原因（去重）
    var errors: [String]
}

struct BatchExecutionResult: Sendable {
    var cached: CachedBatch
    var error: String?
    var isFatal: Bool
}

/// 原生翻译入口：确定性分批 → 复用增量缓存 → 每批（LLM 断句 → 对齐 → 翻译）并发流水线 → 写出双语 SRT。
struct Translator: Sendable {
    let config: LLMConfig

    func translate(sourceSRT: URL,
                   outputEN: URL,
                   outputZH: URL,
                   title: String,
                   contextDir: URL,
                   cacheURL: URL? = nil,
                   clientOverride: (any LLMChatClient)? = nil,
                   progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void) async throws -> TranslationReport {
        let client: any LLMChatClient = try clientOverride ?? LLMClient(config)
        let plan = try TranslationPlanner.prepare(from: sourceSRT)

        var completed: [Int: CachedBatch] = if let cacheURL {
            TranslationCache.load(from: cacheURL, matching: plan)
        } else {
            [:]
        }

        let batchTranslator = BatchTranslator(
            llm: client,
            terminology: .load(local: contextDir.appending(path: "terminology.txt")),
            context: Self.context(title: title, dir: contextDir)
        )
        let total = plan.totalBatches
        let initialDone = completed.count
        progress(initialDone, total)

        let pendingBatches = plan.batches.filter { completed[$0.index] == nil }
        var fallbackResults: [Int: CachedBatch] = [:]
        var errors: [String] = []

        try await withThrowingTaskGroup(of: (Int, BatchExecutionResult).self) { group in
            for batch in pendingBatches {
                group.addTask {
                    let result = try await Self.executeBatch(
                        batch,
                        client: client,
                        batchTranslator: batchTranslator
                    )
                    return (batch.index, result)
                }
            }
            var done = initialDone
            for try await (index, result) in group {
                if let err = result.error {
                    if !errors.contains(err) { errors.append(err) }
                    // 批次 API 彻底失败时不写入缓存，留待下次重翻；本次输出仍保留原文占位。
                    fallbackResults[index] = result.cached
                } else {
                    completed[index] = result.cached
                    if let cacheURL {
                        try? TranslationCache.save(batches: completed, plan: plan, to: cacheURL)
                    }
                }
                done += 1
                progress(done, total)
            }
        }

        try Task.checkCancellation()
        let merged = completed.merging(fallbackResults) { existing, _ in existing }
        let aggregated = TranslationPlanner.aggregateAll(plan: plan, completedBatches: merged)
        try SRTFile.write(aggregated.en, to: outputEN)
        try SRTFile.write(aggregated.zh, to: outputZH)
        if let cacheURL, errors.isEmpty {
            TranslationCache.clear(at: cacheURL)
        }
        return TranslationReport(
            cueCount: aggregated.en.count,
            untranslated: aggregated.untranslated,
            batches: total,
            errors: errors
        )
    }

    /// 发一个极短请求验证配置；失败时抛出错误。
    func testConnection() async throws {
        _ = try await LLMClient(config).chat([("user", "Reply with OK.")], temperature: 0, timeout: 30)
    }

    // MARK: 单批执行（完整翻译与按需翻译共用）

    static func executeBatch(_ batch: PreparedBatch,
                             client: any LLMChatClient,
                             batchTranslator: BatchTranslator) async throws -> BatchExecutionResult {
        try Task.checkCancellation()
        let segments = try await segment(batch.words, client)
        try Task.checkCancellation()
        let (items, error, isFatal) = try await batchTranslator.run(segments.map(\.text))
        try Task.checkCancellation()

        var en: [TextCue] = []
        var zh: [TextCue] = []
        var untranslated = 0
        for (seg, item) in zip(segments, items) where !item.discarded {
            var english = SRTFile.normalizeEnglish(item.optimized)
            if english.isEmpty { english = SRTFile.normalizeEnglish(seg.text) }
            let chinese = SRTFile.normalizeChinese(item.translation)
            if chinese.isEmpty { untranslated += 1 }
            en.append(TextCue(text: english, start: seg.start, end: seg.end))
            zh.append(TextCue(text: chinese, start: seg.start, end: seg.end))
        }
        return BatchExecutionResult(
            cached: CachedBatch(en: en, zh: zh, untranslated: untranslated),
            error: error,
            isFatal: isFatal
        )
    }

    // MARK: 断句

    /// LLM 断句 + 本地后处理 + 时间戳对齐 + 合并短段。LLM 失败时降级为纯规则断句。
    static func segment(_ words: [TextCue], _ client: any LLMChatClient) async throws -> [TextCue] {
        let text = words.map(\.text).joined(separator: " ")
        var sentences = [text]
        do {
            sentences = try await llmSplit(text, client)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if let llmError = error as? LLMError, llmError.isFatalForAutoFollow { throw llmError }
        }
        return Aligner.mergeShort(Aligner.align(words, SegmentationRules.refine(sentences)))
    }

    private static func llmSplit(_ text: String, _ client: any LLMChatClient) async throws -> [String] {
        let system = Prompts.split.replacingOccurrences(of: "{max_word_count_english}", with: String(SegmentationRules.maxWords))
        var lastError: Error = LLMError.emptyContent
        for _ in 0..<3 {
            try Task.checkCancellation()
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
    static func context(title: String, dir: URL) -> String {
        let external = (try? String(contentsOf: dir.appending(path: "context.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hints = title.isEmpty ? "" : "Terminology hints:\n- \(title)"
        return [external, hints].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
