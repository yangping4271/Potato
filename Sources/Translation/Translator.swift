import Foundation

struct BatchExecutionResult: Sendable {
    var cached: CachedBatch
    var error: String?
    var isFatal: Bool
}

/// 按需翻译执行核心：有标点源直通整句单次翻译，无标点长段按条件断句恢复，中文长句在句内按标点分屏并微延静音。
struct Translator: Sendable {
    let config: LLMConfig

    /// 发一个极短请求验证配置；失败时抛出错误。
    func testConnection() async throws {
        _ = try await LLMClient(config).chat([("user", "Reply with OK.")], temperature: 0, timeout: 30)
    }

    static func executeBatch(_ batch: PreparedBatch,
                             client: any LLMChatClient,
                             batchTranslator: BatchTranslator) async throws -> BatchExecutionResult {
        try Task.checkCancellation()

        let prepared = SentenceSplitter.prepareSentences(for: batch)
        let sentences: [SourceSentence]
        if prepared.needsLLMSplit {
            let aligned = try await segment(batch.words, client)
            sentences = SentenceSplitter.fromAlignedCues(aligned, batch: batch)
        } else {
            sentences = prepared.sentences
        }

        try Task.checkCancellation()
        guard !sentences.isEmpty else {
            return BatchExecutionResult(cached: CachedBatch(en: [], zh: [], untranslated: 0), error: nil, isFatal: false)
        }

        let (items, error, isFatal) = try await batchTranslator.run(sentences.map(\.text))
        try Task.checkCancellation()

        var en: [TextCue] = []
        var zh: [TextCue] = []
        var untranslated = 0
        for (sentence, item) in zip(sentences, items) where !item.discarded {
            var english = SRTFile.normalizeEnglish(item.optimized)
            if english.isEmpty { english = SRTFile.normalizeEnglish(sentence.text) }

            let rawChinese = item.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            let zhScreens: [TextCue]
            if rawChinese.isEmpty {
                untranslated += 1
                zhScreens = []
            } else {
                zhScreens = SentenceSplitter.splitChineseForDisplay(rawChinese, sentence: sentence)
                zh.append(contentsOf: zhScreens)
            }
            en.append(contentsOf: SentenceSplitter.splitEnglishForDisplay(english, sentence: sentence, zhScreens: zhScreens))
        }

        let adjustedZH = SentenceSplitter.extendIntoSilence(zh, batchEndMs: batch.endMs)
        return BatchExecutionResult(
            cached: CachedBatch(en: en, zh: adjustedZH, untranslated: untranslated),
            error: error,
            isFatal: isFatal
        )
    }

    // MARK: 无标点源回退断句

    /// 仅在批内存在超长无标点段落时触发：LLM 断句 + 本地后处理 + 时间戳对齐 + 合并短段。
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
