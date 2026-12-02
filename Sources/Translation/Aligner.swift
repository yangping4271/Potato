import Foundation

/// 把 LLM 断句结果对齐回词级时间戳，并合并过短分段（移植自 splitter.py）。
enum Aligner {
    static let maxGap = 1500, maxShift = 30, maxUnmatched = 5
    static let threshold = 0.5, shortGap = 300, shortMinWords = 5

    /// 去掉非单词字符并折叠大小写。
    private static func key(_ s: String) -> String {
        String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" }.map(Character.init)).lowercased()
    }

    static func align(_ words: [TextCue], _ sentences: [String]) -> [TextCue] {
        let keys = words.map { key($0.text) }
        var index = 0, unmatched = 0, shift = maxShift
        var out: [TextCue] = []

        for sentence in sentences {
            let proc = sentence.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let k = key(proc)
            let wc = SegmentationRules.countWords(proc)
            let maxWin = min(wc * 2, words.count - index), minWin = max(1, wc / 2)
            let windows = maxWin >= minWin ? Array(minWin...maxWin).sorted { abs($0 - wc) < abs($1 - wc) } : []

            func candidates() -> [(start: Int, size: Int)] {
                windows.flatMap { size in
                    (index..<max(index, min(index + shift + 1, words.count - size + 1))).map { ($0, size) }
                }
            }
            func joined(_ c: (start: Int, size: Int)) -> String { keys[c.start..<(c.start + c.size)].joined() }

            // 先找完全相等（等价于相似度 1.0 的首个窗口），否则取相似度最高者。
            var best: (start: Int, size: Int)?
            var bestRatio = 0.0
            if let exact = candidates().first(where: { joined($0) == k && !k.isEmpty }) {
                best = exact; bestRatio = 1
            } else {
                for c in candidates() {
                    let r = ratio(k, joined(c))
                    if r > bestRatio { bestRatio = r; best = c }
                }
            }

            if bestRatio >= threshold, let b = best {
                out += words[index..<b.start]
                let span = Array(words[b.start..<(b.start + b.size)])
                let groups = groupByGap(span)
                let sourceKey = key(span.map(\.text).joined())
                for g in groups {
                    let text = groups.count == 1 && sourceKey == k ? proc : g.map(\.text).joined(separator: " ")
                    out.append(TextCue(text: text, start: g.first!.start, end: g.last!.end))
                }
                shift = maxShift
                index = b.start + b.size
            } else {
                unmatched += 1
                if unmatched > maxUnmatched { return fallbackGrouped(words) }
                shift = 100
            }
        }
        if out.isEmpty { return fallbackGrouped(words) }
        out += words[index...]
        return out
    }

    /// 断句对齐失败时的句级兜底，避免退回逐词翻译。
    private static func fallbackGrouped(_ words: [TextCue]) -> [TextCue] {
        guard !words.isEmpty else { return [] }
        let ranges = SegmentationRules.hardSplit(
            SegmentationRules.presplit(words.map(\.text)),
            maxWords: SegmentationRules.maxWords
        )
        return ranges.compactMap { r in
            let slice = words[r]
            guard let first = slice.first, let last = slice.last else { return nil }
            return TextCue(text: slice.map(\.text).joined(separator: " "), start: first.start, end: last.end)
        }
    }

    private static func groupByGap(_ cues: [TextCue]) -> [[TextCue]] {
        var groups: [[TextCue]] = []
        for c in cues {
            if let last = groups.last?.last, c.start - last.end <= maxGap { groups[groups.count - 1].append(c) } else { groups.append([c]) }
        }
        return groups
    }

    /// 合并相邻的短分段：间隔 <300ms、一侧词数偏少、合并后不超限、当前段不以句末或分句标点结尾。
    static func mergeShort(_ segments: [TextCue]) -> [TextCue] {
        var s = segments, i = 0
        while i < s.count - 1 {
            let cur = s[i], next = s[i + 1]
            let cw = SegmentationRules.countWords(cur.text), nw = SegmentationRules.countWords(next.text)
            let boundaryEnd = cur.text.trimmingCharacters(in: .whitespaces).last.map { ".?!,;".contains($0) } ?? false
            if abs(next.start - cur.end) < shortGap, cw < shortMinWords || nw <= shortMinWords,
               cw + nw <= SegmentationRules.maxWords, !boundaryEnd {
                s[i].text += " " + next.text
                s[i].end = next.end
                s.remove(at: i + 1)
            } else {
                i += 1
            }
        }
        return s
    }

    // MARK: Ratcliff-Obershelp 相似度（等价于 difflib.SequenceMatcher.ratio，不含 autojunk）

    static func ratio(_ a: String, _ b: String) -> Double {
        let x = Array(a.unicodeScalars.map(\.value)), y = Array(b.unicodeScalars.map(\.value))
        guard !x.isEmpty || !y.isEmpty else { return 1 }
        return 2 * Double(matches(x, 0, x.count, y, 0, y.count)) / Double(x.count + y.count)
    }

    private static func matches(_ a: [UInt32], _ alo: Int, _ ahi: Int, _ b: [UInt32], _ blo: Int, _ bhi: Int) -> Int {
        guard alo < ahi, blo < bhi else { return 0 }
        // 最长公共子串；并列取在 a 中最靠前、再在 b 中最靠前者
        var bestI = alo, bestJ = blo, bestK = 0
        var prev = [Int](repeating: 0, count: bhi - blo + 1)
        for i in alo..<ahi {
            var cur = [Int](repeating: 0, count: bhi - blo + 1)
            for j in blo..<bhi where a[i] == b[j] {
                let k = prev[j - blo] + 1
                cur[j - blo + 1] = k
                if k > bestK { bestK = k; bestI = i - k + 1; bestJ = j - k + 1 }
            }
            prev = cur
        }
        guard bestK > 0 else { return 0 }
        return bestK + matches(a, alo, bestI, b, blo, bestJ) + matches(a, bestI + bestK, ahi, b, bestJ + bestK, bhi)
    }
}
