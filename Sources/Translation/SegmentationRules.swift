import Foundation

/// 断句相关的确定性文本规则（移植自 segmentation_rules.py / split_by_llm.py）。
enum SegmentationRules {
    static let maxWords = 19
    static let minSentenceWords = 3
    static let minLastSegmentWords = 2

    private static func isNonLatin(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x4E00...0x9FFF, 0x3040...0x309F, 0x30A0...0x30FF, 0xAC00...0xD7AF, 0x0E00...0x0E7F,
             0x0600...0x06FF, 0x0400...0x04FF, 0x0590...0x05FF, 0x1E00...0x1EFF, 0x3130...0x318F: true
        default: false
        }
    }

    /// 英文按空白分词，非拉丁文字按字符计数。
    static func countWords(_ text: String) -> Int {
        var n = 0
        var rest = String.UnicodeScalarView()
        for u in text.unicodeScalars {
            if isNonLatin(u) { n += 1; rest.append(" ") } else { rest.append(u) }
        }
        return n + String(rest).split(whereSeparator: \.isWhitespace).count
    }

    /// 词元序列上的预分句：以 `!`/`?` 结尾，或以 `.` 结尾且 `.` 前不是数字的词元为候选句末；
    /// 累计 ≥3 词才断，尾段 <2 词并入前段。返回词元下标区间。
    static func presplit(_ tokens: [String]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for i in tokens.indices {
            let t = tokens[i]
            let isEnd = t.hasSuffix("!") || t.hasSuffix("?")
                || (t.hasSuffix(".") && !(t.dropLast().last?.isNumber ?? false))
            if isEnd, i + 1 - start >= minSentenceWords {
                ranges.append(start..<(i + 1))
                start = i + 1
            }
        }
        if start < tokens.count {
            if let last = ranges.last, tokens.count - start < minLastSegmentWords {
                ranges[ranges.count - 1] = last.lowerBound..<tokens.count
            } else {
                ranges.append(start..<tokens.count)
            }
        }
        return ranges
    }

    /// 超过 maxWords 的区间按 maxWords 硬切。
    static func hardSplit(_ ranges: [Range<Int>], maxWords: Int) -> [Range<Int>] {
        ranges.flatMap { r in
            stride(from: r.lowerBound, to: r.upperBound, by: maxWords).map { $0..<min($0 + maxWords, r.upperBound) }
        }
    }

    /// 字符串上的按句末标记分割（LLM 输出后处理）：句末标记须后跟空格，小数点不算；保护过短尾段。
    static func splitByEndMarks(_ sentence: String) -> [String] {
        let chars = Array(sentence)
        var positions: [Int] = []
        for (i, c) in chars.enumerated() where ".!?".contains(c) && i + 1 < chars.count && chars[i + 1] == " " {
            if c == "." && i > 0 && chars[i - 1].isNumber { continue }
            positions.append(i + 1)
        }
        guard !positions.isEmpty else { return [sentence] }
        var segments: [String] = []
        var start = 0
        for pos in positions {
            let seg = String(chars[start..<pos]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !seg.isEmpty, countWords(seg) >= minSentenceWords {
                segments.append(seg)
                start = pos
            }
        }
        let last = String(chars[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty {
            if !segments.isEmpty, countWords(last) < minLastSegmentWords {
                segments[segments.count - 1] += " " + last
            } else {
                segments.append(last)
            }
        }
        return segments.count > 1 ? segments : [sentence]
    }

    /// LLM 断句结果的本地后处理：按句末再切；超过 1.2 倍上限则语义切分，仍过长（>1.5 倍）再兜底切分。
    static func refine(_ sentences: [String]) -> [String] {
        let tolerance = Int(Double(maxWords) * 1.2), warning = Int(Double(maxWords) * 1.5)
        var out: [String] = []
        for sentence in sentences {
            for segment in splitByEndMarks(sentence) {
                let wc = countWords(segment)
                var parts = [segment]
                if wc > tolerance && wc > maxWords {
                    parts = aggressiveSplit(segment, maxWords)
                    if parts.count == 1 && wc > warning { parts = fallbackSplit(segment, maxWords, warning) }
                }
                out += parts
            }
        }
        return out
    }

    private static let coordinating: Set<String> = ["and", "but", "or", "so", "yet", "nor"]
    private static let subordinating: Set<String> = ["because", "although", "though", "unless", "since", "while",
                                                     "whereas", "if", "when", "before", "after"]
    private static let relative: Set<String> = ["that", "which", "who", "whom", "whose", "where", "when", "whether"]

    static func aggressiveSplit(_ text: String, _ maxWords: Int) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let n = words.count
        guard n > maxWords else { return [text] }

        var candidates: [(pos: Int, priority: Int)] = []
        if n - 2 > 3 {
            for i in 3..<(n - 2) {
                let word = words[i]
                if let l = word.last {
                    if ".!?".contains(l) { candidates.append((i + 1, 10)) }
                    if ";:".contains(l) { candidates.append((i + 1, 9)) }
                    if l == "," { candidates.append((i + 1, 8)) }
                }
                let norm = word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.!?"))
                if coordinating.contains(norm) { candidates.append((i, 7)) }
                if subordinating.contains(norm) { candidates.append((i, 6)) }
                if relative.contains(norm) { candidates.append((i, 5)) }
            }
        }
        guard var best = candidates.first else { return [text] }
        for c in candidates.dropFirst() {
            let key = (-c.priority, abs(c.pos - n / 2)), bestKey = (-best.priority, abs(best.pos - n / 2))
            if key < bestKey { best = c }
        }
        return [words[..<best.pos], words[best.pos...]].flatMap { slice -> [String] in
            let part = slice.joined(separator: " ")
            return countWords(part) > Int(Double(maxWords) * 1.5) ? aggressiveSplit(part, maxWords) : [part]
        }
    }

    static func fallbackSplit(_ text: String, _ maxWords: Int, _ warning: Int) -> [String] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        let n = words.count
        let numSegments = (n + maxWords - 1) / maxWords
        guard numSegments > 1 else { return [text] }

        func score(_ pos: Int) -> Int {
            if let l = words[pos - 1].last {
                if ".!?".contains(l) { return 10 }
                if ",;:".contains(l) { return 8 }
            }
            return ["and", "but", "or", "so", "because", "when", "while"].contains(words[pos].lowercased()) ? 6 : 1
        }

        var boundaries = [0]
        for index in 1..<numSegments {
            let ideal = Int(Double(n) / Double(numSegments) * Double(index))
            var best = max(1, ideal - 5)
            for pos in max(1, ideal - 5)...max(max(1, ideal - 5), min(n - 1, ideal + 5)) {
                if (score(pos), -abs(pos - ideal)) > (score(best), -abs(best - ideal)) { best = pos }
            }
            boundaries.append(best)
        }
        boundaries.append(n)

        var out: [String] = []
        for (s, e) in zip(boundaries, boundaries.dropFirst()) where s < e {
            let part = Array(words[s..<e])
            if countWords(part.joined(separator: " ")) > warning {
                let mid = part.count / 2
                out += [part[..<mid].joined(separator: " "), part[mid...].joined(separator: " ")]
            } else {
                out.append(part.joined(separator: " "))
            }
        }
        return out
    }
}
