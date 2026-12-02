import Foundation

/// 整句翻译单元（保留源词区间与停顿/原 cue 边界，用于句内分屏与时间吸附）。
struct SourceSentence: Sendable, Equatable {
    let text: String
    let start: Int
    let end: Int
    /// 源词级时间戳（用于把长英文按切分时间点精准对应到词边界）。
    let words: [TextCue]
    /// 真实语音词间停顿中点（仅词级 ASR 源有效，停顿 >= 250ms）。
    let pausesMs: [Int]
    /// 落在本句内的外挂原 cue 结束时间点（仅句级外挂源有效）。
    let cueBoundariesMs: [Int]
}

/// 三方共识的整句直通、长句预切、中文句内分屏与静音微延纯函数模块。
enum SentenceSplitter {
    /// 批内单段超过此词数仍无句末标点时，视为无标点源，触发一次断句 LLM 恢复。
    static let unpunctuatedThresholdWords = 45
    /// 单句超过此词数或时长时，尝试在「逗号/分号 + 真实停顿」处预切一次，防句内时间漂移。
    static let longSentenceMaxWords = 30
    static let longSentenceMaxMs = 10_000
    static let realPauseThresholdMs = 250

    /// 中文分屏与阅读节奏参数（简洁、克制）。
    static let maxSingleScreenUnits = 20
    static let minChunkUnits = 6
    static let minScreenDurationMs = 1200
    static let snapRadiusMs = 800
    static let targetCharsPerSecond = 9.0
    static let maxSilenceExtensionMs = 500

    private static let strongChineseBreak = Set<Character>("。！？；.!?;")
    /// 句内切屏只认分句标点，绝不在顿号 `、` 中间把并列词组劈成两屏。
    private static let softChineseBreak = Set<Character>("，：,:")
    private static let englishPhraseLeads: Set<String> = [
        "and", "but", "or", "so", "with", "for", "in", "on", "to", "from", "that", "which", "when", "while", "because",
    ]

    // MARK: 1. 源句准备（有标点直通，无标点长段走 LLM 断句）

    static func prepareSentences(for batch: PreparedBatch) -> (sentences: [SourceSentence], needsLLMSplit: Bool) {
        let words = batch.words
        guard !words.isEmpty else { return ([], false) }

        let presplitRanges = SegmentationRules.presplit(words.map(\.text))
        // 仅在真正缺乏标点时走断句 LLM：整批超过 45 词却没有任何句末标点，或某段超过 60 词且连逗号/分号都没有。
        let hasUnpunctuatedRun = (presplitRanges.count == 1 && words.count > unpunctuatedThresholdWords)
            || presplitRanges.contains { range in
                range.count > 60 && !words[range].contains { w in w.text.last.map { ",;".contains($0) } ?? false }
            }
        if hasUnpunctuatedRun {
            return ([], true)
        }

        var out: [SourceSentence] = []
        for range in presplitRanges {
            let subRanges = presplitLongSentence(range, in: words,
                                                 isWordLevel: batch.isWordLevelSource,
                                                 cueBoundaries: batch.cueBoundariesMs)
            for r in subRanges {
                out.append(makeSentence(from: Array(words[r]),
                                        isWordLevel: batch.isWordLevelSource,
                                        cueBoundaries: batch.cueBoundariesMs))
            }
        }
        return (out, false)
    }

    /// 将 `Aligner` 对齐后的回退分段转换为 `SourceSentence`（用于无标点源）。
    static func fromAlignedCues(_ cues: [TextCue], batch: PreparedBatch) -> [SourceSentence] {
        cues.map { cue in
            let segWords = batch.words.filter { $0.start >= cue.start && $0.end <= cue.end }
            let pauses: [Int] = batch.isWordLevelSource ? realPauses(in: segWords) : []
            let boundaries = batch.cueBoundariesMs.filter { $0 > cue.start && $0 < cue.end }
            return SourceSentence(text: cue.text, start: cue.start, end: cue.end,
                                  words: segWords, pausesMs: pauses, cueBoundariesMs: boundaries)
        }
    }

    private static func makeSentence(from words: [TextCue], isWordLevel: Bool, cueBoundaries: [Int]) -> SourceSentence {
        let start = words.first?.start ?? 0
        let end = words.last?.end ?? start
        let text = words.map(\.text).joined(separator: " ")
        let pauses = isWordLevel ? realPauses(in: words) : []
        let innerBoundaries = isWordLevel ? [] : cueBoundaries.filter { $0 > start && $0 < end }
        return SourceSentence(text: text, start: start, end: end,
                              words: words, pausesMs: pauses, cueBoundariesMs: innerBoundaries)
    }

    /// 仅在超长句（>30 词或 >10 秒）且存在「逗号/分号 + 真实停顿/原 cue 边界」时预切一次。
    private static func presplitLongSentence(_ range: Range<Int>,
                                             in words: [TextCue],
                                             isWordLevel: Bool,
                                             cueBoundaries: [Int]) -> [Range<Int>] {
        let count = range.count
        let startMs = words[range.lowerBound].start
        let endMs = words[range.upperBound - 1].end
        guard count > longSentenceMaxWords || (endMs - startMs) > longSentenceMaxMs else {
            return [range]
        }

        let minSide = 6
        guard count >= minSide * 2 else { return [range] }

        let mid = range.lowerBound + count / 2
        var bestPausedCut: Int?
        var bestPausedDist = Int.max
        var bestPlainCommaCut: Int?
        var bestPlainCommaDist = Int.max

        for i in (range.lowerBound + minSide - 1)..<(range.upperBound - minSide) {
            let word = words[i].text
            guard let last = word.last, ",;".contains(last) else { continue }
            let nextIndex = i + 1
            let dist = abs(nextIndex - mid)
            if dist < bestPlainCommaDist {
                bestPlainCommaDist = dist
                bestPlainCommaCut = nextIndex
            }
            let hasPause: Bool
            if isWordLevel {
                hasPause = words[nextIndex].start - words[i].end >= realPauseThresholdMs
            } else {
                let t = words[i].end
                hasPause = cueBoundaries.contains { abs($0 - t) <= 150 }
            }
            if hasPause, dist < bestPausedDist {
                bestPausedDist = dist
                bestPausedCut = nextIndex
            }
        }

        // 优先在「逗号/分号 + 真实停顿」切；若句子极端长（>45 词）且无长停顿，退而在最居中逗号处切一次。
        guard let cut = bestPausedCut ?? (count > unpunctuatedThresholdWords ? bestPlainCommaCut : nil) else {
            return [range]
        }
        let left = range.lowerBound..<cut
        let right = cut..<range.upperBound
        return presplitLongSentence(left, in: words, isWordLevel: isWordLevel, cueBoundaries: cueBoundaries)
            + presplitLongSentence(right, in: words, isWordLevel: isWordLevel, cueBoundaries: cueBoundaries)
    }

    private static func realPauses(in words: [TextCue]) -> [Int] {
        guard words.count >= 2 else { return [] }
        var pauses: [Int] = []
        for i in 0..<(words.count - 1) {
            let gap = words[i + 1].start - words[i].end
            if gap >= realPauseThresholdMs {
                pauses.append((words[i].end + words[i + 1].start) / 2)
            }
        }
        return pauses
    }

    // MARK: 2. 句内中文分屏（基于未去标点的规范中文 + 停顿/原 cue 边界微吸附 + 防闪屏）

    static func splitChineseForDisplay(_ rawTranslation: String, sentence: SourceSentence) -> [TextCue] {
        let prepared = SRTFile.spacingChinese(rawTranslation)
        let cleanedWhole = SRTFile.normalizeChinese(prepared)
        guard !cleanedWhole.isEmpty else {
            return [TextCue(text: "", start: sentence.start, end: sentence.end)]
        }

        let anchors = !sentence.pausesMs.isEmpty ? sentence.pausesMs : sentence.cueBoundariesMs
        let pieces = splitRecursive(text: prepared, start: sentence.start, end: sentence.end,
                                    anchors: anchors, depth: 0)
        return pieces.compactMap { piece in
            let text = SRTFile.normalizeChinese(piece.text)
            return text.isEmpty ? nil : TextCue(text: text, start: piece.start, end: piece.end)
        }
    }

    /// 英文过长或中文已分屏时同步切分英文，避免长单词（虽不足 18 词但超 95 字符）叠出三行压屏。
    static func splitEnglishForDisplay(_ english: String,
                                       sentence: SourceSentence,
                                       zhScreens: [TextCue]) -> [TextCue] {
        let tokens = english.split(whereSeparator: \.isWhitespace).map(String.init)
        let shouldSyncWithZH = zhScreens.count > 1 && (tokens.count > 10 || english.count > 60)
        let tooLongStandalone = tokens.count > 16 || english.count > 95
        guard shouldSyncWithZH || tooLongStandalone else {
            return [TextCue(text: english, start: sentence.start, end: sentence.end)]
        }

        // 决定初始时间段：中文已分屏时优先沿用中文分屏时间段（同步翻页）；否则仅当英文过长且时长 ≥2.4s 时拆分。
        let spans: [(start: Int, end: Int)]
        if zhScreens.count > 1 {
            spans = zhScreens.map { ($0.start, $0.end) }
        } else if sentence.end - sentence.start >= minScreenDurationMs * 2 {
            let mid = (sentence.start + sentence.end) / 2
            let anchors = !sentence.pausesMs.isEmpty ? sentence.pausesMs : sentence.cueBoundariesMs
            let cut = snappedCutTime(idealMs: mid, start: sentence.start, end: sentence.end, anchors: anchors)
            spans = [(sentence.start, cut), (cut, sentence.end)]
        } else {
            return [TextCue(text: english, start: sentence.start, end: sentence.end)]
        }

        let initialPieces = splitEnglishTokens(tokens, sentence: sentence, spans: spans)
        // 若拆分后仍有单屏超过 105 字符且时长足够（如全屏大号 Serif 字体下会出第 3 行），再拆一次兜底。
        var finalPieces: [TextCue] = []
        for piece in initialPieces {
            let pieceTokens = piece.text.split(whereSeparator: \.isWhitespace).map(String.init)
            if piece.text.count > 105, pieceTokens.count >= 8, piece.end - piece.start >= minScreenDurationMs * 2 {
                let mid = (piece.start + piece.end) / 2
                let subSentence = SourceSentence(
                    text: piece.text,
                    start: piece.start,
                    end: piece.end,
                    words: sentence.words.filter { $0.start >= piece.start && $0.end <= piece.end },
                    pausesMs: sentence.pausesMs.filter { $0 > piece.start && $0 < piece.end },
                    cueBoundariesMs: sentence.cueBoundariesMs.filter { $0 > piece.start && $0 < piece.end }
                )
                let anchors = !subSentence.pausesMs.isEmpty ? subSentence.pausesMs : subSentence.cueBoundariesMs
                let cut = snappedCutTime(idealMs: mid, start: piece.start, end: piece.end, anchors: anchors)
                finalPieces.append(contentsOf: splitEnglishTokens(pieceTokens, sentence: subSentence,
                                                                  spans: [(piece.start, cut), (cut, piece.end)]))
            } else {
                finalPieces.append(piece)
            }
        }
        return finalPieces
    }

    private static func splitEnglishTokens(_ tokens: [String],
                                           sentence: SourceSentence,
                                           spans: [(start: Int, end: Int)]) -> [TextCue] {
        let totalDuration = max(1, sentence.end - sentence.start)
        let n = tokens.count
        guard spans.count > 1, n >= spans.count * 2 else {
            return [TextCue(text: SRTFile.normalizeEnglish(tokens.joined(separator: " ")),
                            start: sentence.start, end: sentence.end)]
        }

        var cutIndices: [Int] = []
        var prevCut = 0
        for i in 0..<(spans.count - 1) {
            let cutMs = spans[i].end
            let rawIdx: Int
            if !sentence.words.isEmpty {
                let leftSourceCount = sentence.words.prefix { ($0.start + $0.end) / 2 <= cutMs }.count
                rawIdx = Int((Double(leftSourceCount) / Double(sentence.words.count) * Double(n)).rounded())
            } else {
                let ratio = Double(cutMs - sentence.start) / Double(totalDuration)
                rawIdx = Int((ratio * Double(n)).rounded())
            }

            let remainingSpans = spans.count - 1 - i
            let lo = prevCut + 2
            let hi = n - remainingSpans * 2
            guard lo <= hi else { break }
            let clamped = min(max(rawIdx, lo), hi)

            // 在目标位置 ±4 词内优先贴合逗号/分号/冒号，其次贴合介词/连词前（避免拆开 "Gemini 4 family" 之类短语）。
            let searchLo = max(lo, clamped - 4)
            let searchHi = min(hi, clamped + 4)
            let punctCut = (searchLo...searchHi)
                .filter { idx in tokens[idx - 1].last.map { ",;:".contains($0) } ?? false }
                .min { abs($0 - clamped) < abs($1 - clamped) }
            let phraseCut = (searchLo...searchHi)
                .filter { idx in englishPhraseLeads.contains(tokens[idx].lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)) }
                .min { abs($0 - clamped) < abs($1 - clamped) }
            let chosen = punctCut ?? phraseCut ?? clamped
            cutIndices.append(chosen)
            prevCut = chosen
        }

        guard cutIndices.count == spans.count - 1 else {
            return [TextCue(text: SRTFile.normalizeEnglish(tokens.joined(separator: " ")),
                            start: sentence.start, end: sentence.end)]
        }

        var result: [TextCue] = []
        var startIdx = 0
        for (i, span) in spans.enumerated() {
            let endIdx = i < cutIndices.count ? cutIndices[i] : n
            let piece = SRTFile.normalizeEnglish(tokens[startIdx..<endIdx].joined(separator: " "))
            if !piece.isEmpty {
                result.append(TextCue(text: piece, start: span.start, end: span.end))
            }
            startIdx = endIdx
        }
        return result.isEmpty
            ? [TextCue(text: SRTFile.normalizeEnglish(tokens.joined(separator: " ")), start: sentence.start, end: sentence.end)]
            : result
    }

    private static func splitRecursive(text: String,
                                       start: Int,
                                       end: Int,
                                       anchors: [Int],
                                       depth: Int) -> [TextCue] {
        let units = readingUnits(text)
        let duration = end - start
        // 正常长度、时长不足以拆两屏、或已拆到最多 3 屏（深度 2）时不再切分。
        guard depth < 2, units > maxSingleScreenUnits, duration >= minScreenDurationMs * 2 else {
            return [TextCue(text: text, start: start, end: end)]
        }

        let candidates = chineseBreakIndices(in: text)
        guard !candidates.isEmpty else {
            return [TextCue(text: text, start: start, end: end)]
        }

        var best: (left: String, right: String, cutMs: Int, score: Double)?
        for (idx, isStrong) in candidates {
            let left = String(text[..<idx]).trimmingCharacters(in: .whitespaces)
            let right = String(text[idx...]).trimmingCharacters(in: .whitespaces)
            let lUnits = readingUnits(left)
            let rUnits = readingUnits(right)
            guard lUnits >= minChunkUnits, rUnits >= minChunkUnits else { continue }

            let totalUnits = lUnits + rUnits
            let idealMs = start + Int((Double(duration) * Double(lUnits) / Double(totalUnits)).rounded())
            let cutMs = snappedCutTime(idealMs: idealMs, start: start, end: end, anchors: anchors)
            guard cutMs - start >= minScreenDurationMs, end - cutMs >= minScreenDurationMs else { continue }

            let imbalance = Double(abs(lUnits - rUnits)) / Double(totalUnits)
            let strongBonus = isStrong ? 0.25 : 0.0
            let score = strongBonus - imbalance
            if best == nil || score > best!.score {
                best = (left, right, cutMs, score)
            }
        }

        guard let chosen = best else {
            return [TextCue(text: text, start: start, end: end)]
        }

        let leftAnchors = anchors.filter { $0 > start && $0 < chosen.cutMs }
        let rightAnchors = anchors.filter { $0 > chosen.cutMs && $0 < end }
        return splitRecursive(text: chosen.left, start: start, end: chosen.cutMs, anchors: leftAnchors, depth: depth + 1)
            + splitRecursive(text: chosen.right, start: chosen.cutMs, end: end, anchors: rightAnchors, depth: depth + 1)
    }

    /// 若预计切点附近存在真实停顿或原 cue 边界，且吸附后不造成短闪屏，则微调至该边界。
    private static func snappedCutTime(idealMs: Int, start: Int, end: Int, anchors: [Int]) -> Int {
        let nearby = anchors.filter {
            abs($0 - idealMs) <= snapRadiusMs && ($0 - start) >= minScreenDurationMs && (end - $0) >= minScreenDurationMs
        }
        return nearby.min { abs($0 - idealMs) < abs($1 - idealMs) } ?? idealMs
    }

    private static func chineseBreakIndices(in text: String) -> [(String.Index, Bool)] {
        var result: [(String.Index, Bool)] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            let next = text.index(after: idx)
            if next < text.endIndex {
                if strongChineseBreak.contains(ch) {
                    let isInnerDot = ch == "." && idx > text.startIndex
                        && isAlphaNum(text[text.index(before: idx)]) && isAlphaNum(text[next])
                    if !isInnerDot { result.append((next, true)) }
                } else if softChineseBreak.contains(ch) {
                    let isNumericComma = ch == "," && idx > text.startIndex
                        && text[text.index(before: idx)].isNumber && text[next].isNumber
                    if !isNumericComma { result.append((next, false)) }
                }
            }
            idx = next
        }
        return result
    }

    // MARK: 3. 安全静音微延（只向确有静音的尾部借最多 500ms，不盖下一句、不越批界、不做合并）

    static func extendIntoSilence(_ cues: [TextCue], batchEndMs: Int) -> [TextCue] {
        guard !cues.isEmpty else { return [] }
        var out = cues
        for i in out.indices {
            let text = out[i].text
            guard !text.isEmpty else { continue }
            let duration = out[i].end - out[i].start
            let units = readingUnits(text)
            let desiredMs = max(minScreenDurationMs, Int((Double(units) / targetCharsPerSecond * 1000).rounded()))
            guard duration < desiredMs else { continue }

            let nextStart = i + 1 < out.count ? out[i + 1].start : batchEndMs
            let availableGap = max(0, nextStart - out[i].end)
            let extend = min(desiredMs - duration, min(maxSilenceExtensionMs, availableGap))
            if extend > 0 {
                out[i].end += extend
            }
        }
        return out
    }

    // MARK: 辅助

    /// 估算中文字幕的有效阅读长度（中文汉字按 1，英文词按 2，忽略标点与空白）。
    static func readingUnits(_ text: String) -> Int {
        var count = 0
        var inAsciiWord = false
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) {
                if inAsciiWord { count += 2; inAsciiWord = false }
                count += 1
            } else if scalar.isASCII && (Character(scalar).isLetter || Character(scalar).isNumber) {
                inAsciiWord = true
            } else if inAsciiWord {
                count += 2
                inAsciiWord = false
            }
        }
        if inAsciiWord { count += 2 }
        return count
    }

    private static func isAlphaNum(_ c: Character) -> Bool {
        c.isLetter || c.isNumber
    }
}
