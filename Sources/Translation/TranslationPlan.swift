import CryptoKit
import Foundation

struct PreparedBatch: Sendable, Equatable {
    let index: Int
    let words: [TextCue]
    /// 源字幕为外挂句级时，记录落在本批内的原始 cue 结束时间（ms），供句内分屏吸附。
    let cueBoundariesMs: [Int]
    /// true 表示源本身是词级时间戳（如 Parakeet ASR，有真实词间停顿）；false 表示由句级插值拆词。
    let isWordLevelSource: Bool
    /// 未翻译完成时展示给播放器的回退英文字幕（外挂句级保持原句，ASR 逐词自动拼句）。
    let fallbackCues: [Cue]
    let startMs: Int
    let endMs: Int
}

struct BatchWindow: Sendable, Equatable {
    let windowIndices: [Int]
    let primaryIndex: Int?
}

struct TranslationPlan: Sendable {
    let sourceFingerprint: String
    let batchSignature: String
    let batches: [PreparedBatch]

    var totalBatches: Int { batches.count }
}

enum TranslationPlanner {
    static let defaultLookaheadMs = 75_000
    static let defaultMaxWindowBatches = 3

    static func prepare(from url: URL) throws -> TranslationPlan {
        let raw = try String(contentsOf: url, encoding: .utf8)
        return prepare(rawSRT: raw)
    }

    /// 本地确定性预分句与固定分批（零 LLM 调用）。
    /// 相同源字幕在任意时间点、任意跳播顺序下产出完全一致的批次边界。
    static func prepare(rawSRT: String) -> TranslationPlan {
        let fingerprint = sha256Hex(rawSRT)
        let parsed = SRTFile.parse(rawSRT)
        let wordLevel = SRTFile.isWordLevel(parsed)
        let words = wordLevel ? parsed : SRTFile.splitToWords(parsed)
        guard !words.isEmpty else {
            return TranslationPlan(sourceFingerprint: fingerprint, batchSignature: Batching.signature, batches: [])
        }

        let preSentences = SegmentationRules.hardSplit(
            SegmentationRules.presplit(words.map(\.text)),
            maxWords: Batching.maxWords
        )
        let batchRanges = Batching.partition(preSentences)

        // 先构造每批词序列与时间范围。
        let batchWordLists: [[TextCue]] = batchRanges.map { range in
            Array(words[preSentences[range.lowerBound].lowerBound..<preSentences[range.upperBound - 1].upperBound])
        }
        let spans: [(start: Int, end: Int)] = batchWordLists.map { list in
            (list.first?.start ?? 0, list.last?.end ?? 0)
        }

        // 为每批分配未译时的回退原文：
        // - 外挂句级字幕：按原始条目中点时间归属到唯一批次，保证不重复不遗漏；
        // - ASR 逐词字幕：在批次内按规则拼成易读的句级字幕，避免逐词闪烁。
        var assignedFallback = [[Cue]](repeating: [], count: batchWordLists.count)
        var assignedBoundaries = [[Int]](repeating: [], count: batchWordLists.count)
        if !wordLevel {
            for cue in parsed {
                let mid = (cue.start + cue.end) / 2
                let idx = batchIndex(forMidMs: mid, spans: spans)
                assignedFallback[idx].append(Cue(
                    id: assignedFallback[idx].count,
                    start: Double(cue.start) / 1000,
                    end: Double(cue.end) / 1000,
                    text: cue.text
                ))
                assignedBoundaries[idx].append(cue.end)
            }
        } else {
            for (i, list) in batchWordLists.enumerated() {
                assignedFallback[i] = buildSentenceFallback(from: list)
            }
        }

        let batches = batchWordLists.enumerated().map { index, list in
            PreparedBatch(
                index: index,
                words: list,
                cueBoundariesMs: assignedBoundaries[index],
                isWordLevelSource: wordLevel,
                fallbackCues: assignedFallback[index],
                startMs: spans[index].start,
                endMs: spans[index].end
            )
        }

        return TranslationPlan(
            sourceFingerprint: fingerprint,
            batchSignature: Batching.signature,
            batches: batches
        )
    }

    /// 根据播放时间（毫秒）选择需要覆盖的按需翻译窗口：
    /// 优先覆盖当前时间所在（或即将到来）的批次，并向前预读 lookaheadMs 内的若干批次。
    static func selectWindow(batches: [PreparedBatch],
                             currentTimeMs: Int,
                             lookaheadMs: Int = defaultLookaheadMs,
                             maxBatches: Int = defaultMaxWindowBatches) -> BatchWindow {
        guard !batches.isEmpty, maxBatches > 0 else {
            return BatchWindow(windowIndices: [], primaryIndex: nil)
        }
        let safeMs = max(0, currentTimeMs)
        guard let primary = batches.firstIndex(where: { $0.endMs > safeMs }) else {
            return BatchWindow(windowIndices: [], primaryIndex: nil)
        }

        var indices = [primary]
        let horizon = safeMs + max(0, lookaheadMs)
        var idx = primary + 1
        while idx < batches.count && indices.count < maxBatches {
            if batches[idx].startMs <= horizon {
                indices.append(idx)
                idx += 1
            } else {
                break
            }
        }
        return BatchWindow(windowIndices: indices, primaryIndex: primary)
    }

    /// 合成供播放器渲染的字幕序列：已翻批次输出优化后的双语，未翻批次输出回退原文。
    static func compose(plan: TranslationPlan, completedBatches: [Int: CachedBatch]) -> (original: [Cue], translation: [Cue]) {
        var original: [Cue] = []
        var translation: [Cue] = []
        for batch in plan.batches {
            if let cached = completedBatches[batch.index] {
                for cue in cached.en {
                    original.append(Cue(id: original.count, start: Double(cue.start) / 1000, end: Double(cue.end) / 1000, text: cue.text))
                }
                for cue in cached.zh where !cue.text.isEmpty {
                    translation.append(Cue(id: translation.count, start: Double(cue.start) / 1000, end: Double(cue.end) / 1000, text: cue.text))
                }
            } else {
                for cue in batch.fallbackCues {
                    original.append(Cue(id: original.count, start: cue.start, end: cue.end, text: cue.text))
                }
            }
        }
        return (original, translation)
    }

    /// 聚合全部已完成批次，用于写出正式 `source.en.srt` 与 `source.zh.srt`。
    static func aggregateAll(plan: TranslationPlan, completedBatches: [Int: CachedBatch]) -> (en: [TextCue], zh: [TextCue], untranslated: Int) {
        var en: [TextCue] = []
        var zh: [TextCue] = []
        var untranslated = 0
        for batch in plan.batches {
            guard let cached = completedBatches[batch.index] else { continue }
            en.append(contentsOf: cached.en)
            zh.append(contentsOf: cached.zh)
            untranslated += cached.untranslated
        }
        return (en, zh, untranslated)
    }

    /// 增强模式的邻批只读原文：前批末尾、后批开头各 ≤maxWords 词，优先取贴近批界的完整句；
    /// 紧邻句本身超长时截取靠近批界的 maxWords 词。
    static func neighborContext(batches: [PreparedBatch], index: Int, maxWords: Int = 30) -> (before: String, after: String) {
        func edge(_ words: [TextCue], fromEnd: Bool) -> String {
            let ranges = SegmentationRules.presplit(words.map(\.text))
            var kept = 0
            for r in (fromEnd ? ranges.reversed() : ranges) {
                guard kept + r.count <= maxWords else { break }
                kept += r.count
            }
            let n = min(words.count, kept > 0 ? kept : maxWords)
            return (fromEnd ? words.suffix(n) : words.prefix(n)).map(\.text).joined(separator: " ")
        }
        let before = index > 0 ? edge(batches[index - 1].words, fromEnd: true) : ""
        let after = index + 1 < batches.count ? edge(batches[index + 1].words, fromEnd: false) : ""
        return (before, after)
    }

    private static func batchIndex(forMidMs mid: Int, spans: [(start: Int, end: Int)]) -> Int {
        if let idx = spans.firstIndex(where: { mid <= $0.end }) { return idx }
        return max(0, spans.count - 1)
    }

    private static func buildSentenceFallback(from words: [TextCue]) -> [Cue] {
        guard !words.isEmpty else { return [] }
        let ranges = SegmentationRules.hardSplit(
            SegmentationRules.presplit(words.map(\.text)),
            maxWords: SegmentationRules.maxWords
        )
        return ranges.enumerated().compactMap { idx, range in
            let slice = words[range]
            guard let first = slice.first, let last = slice.last else { return nil }
            let text = SRTFile.normalizeEnglish(slice.map(\.text).joined(separator: " "))
            guard !text.isEmpty else { return nil }
            return Cue(id: idx, start: Double(first.start) / 1000, end: Double(last.end) / 1000, text: text)
        }
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
