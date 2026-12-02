import Foundation

/// 毫秒精度的字幕条；翻译流程内部使用。
struct TextCue: Codable, Sendable, Equatable {
    var text: String
    var start: Int
    var end: Int
}

enum SRTFile {
    /// 解析 SRT：多行文本合并为一行，丢弃纯标点条目，按开始时间稳定排序。
    static func load(_ url: URL) throws -> [TextCue] {
        parse(try String(contentsOf: url, encoding: .utf8))
    }

    static func parse(_ raw: String) -> [TextCue] {
        SRT.parse(raw)
            .map { TextCue(text: $0.text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces),
                           start: Int(($0.start * 1000).rounded()), end: Int(($0.end * 1000).rounded())) }
            .filter { !isPurePunctuation($0.text) }
            .enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
    }

    static func write(_ cues: [TextCue], to url: URL) throws {
        let body = cues.enumerated().map { i, c in "\(i + 1)\n\(timestamp(c.start)) --> \(timestamp(c.end))\n\(c.text)\n" }
        try body.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func timestamp(_ ms: Int) -> String {
        String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    static func isPurePunctuation(_ s: String) -> Bool {
        !s.contains { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    // MARK: 词级化

    /// 80% 以上的条目只含一个英文单词（或不超过 2 个字符）即视为词级时间戳。
    static func isWordLevel(_ cues: [TextCue]) -> Bool {
        guard !cues.isEmpty else { return false }
        let valid = cues.filter { c in
            let t = c.text.trimmingCharacters(in: .whitespaces)
            return (t.split(whereSeparator: \.isWhitespace).count == 1 && t.allSatisfy(\.isASCII)) || t.count <= 2
        }
        return Double(valid.count) / Double(cues.count) >= 0.8
    }

    // 与原实现的词元模式一致；额外允许词内 `.`（Node.js）与数字内的 `.`/`,`（3.5），避免被拆成两个词元。
    private static let wordPattern = try! NSRegularExpression(pattern:
        "[a-zA-Z\\u00c0-\\u00ff\\u0100-\\u017f']+(?:\\.[a-zA-Z\\u00c0-\\u00ff\\u0100-\\u017f']+)*[.,!?;:]*"
        + "|[\\u0400-\\u04ff]+|[\\u0370-\\u03ff]+|[\\u0600-\\u06ff]+|[\\u0590-\\u05ff]+"
        + "|\\d+(?:[.,]\\d+)*[.,]*"
        + "|[\\u4e00-\\u9fff]|[\\u3040-\\u309f]|[\\u30a0-\\u30ff]|[\\uac00-\\ud7af]"
        + "|[\\u0e00-\\u0e7f][\\u0e30-\\u0e3a\\u0e47-\\u0e4e]*|[\\u0900-\\u097f]|[\\u0980-\\u09ff]|[\\u0e80-\\u0eff]|[\\u1000-\\u109f]")

    /// 非词级字幕按字符权重（每 4 字符 1 个音素）分配时间拆成词级；未匹配的标点附着到前一个词（开头的附着到第一个词）。
    static func splitToWords(_ cues: [TextCue]) -> [TextCue] {
        var out: [TextCue] = []
        for cue in cues {
            let ns = cue.text as NSString
            let matches = wordPattern.matches(in: cue.text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var words = matches.map { ns.substring(with: $0.range) }
            let weights = words.map { (($0.count + 3) / 4) }
            // 附着未匹配的非空白片段
            words[0] = ns.substring(to: matches[0].range.location).trimmingCharacters(in: .whitespacesAndNewlines) + words[0]
            for (i, m) in matches.enumerated() {
                let gapStart = m.range.upperBound
                let gapEnd = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
                words[i] += ns.substring(with: NSRange(location: gapStart, length: gapEnd - gapStart))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let per = Double(cue.end - cue.start) / Double(weights.reduce(0, +))
            var t = cue.start
            for (w, wt) in zip(words, weights) {
                let e = min(t + Int(per * Double(wt)), cue.end)
                out.append(TextCue(text: w, start: t, end: e))
                t = e
            }
        }
        return out
    }

    // MARK: 输出规范化

    /// 英文：只删行尾的 `, ; :` 和单个 `.`（保留 `3.5`、`Node.js`、`...`）。
    static func normalizeEnglish(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let l = s.last, ",;:".contains(l) { s.removeLast() }
        if s.hasSuffix("."), !s.hasSuffix("..") { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// 译文：压缩空白并补齐中英/数字间距（保留句内与行尾标点，供分屏复用）。
    static func spacingChinese(_ text: String) -> String {
        var s = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        s = s.replacingOccurrences(of: "([\\u4e00-\\u9fff])([A-Za-z0-9])", with: "$1 $2", options: .regularExpression)
        s = s.replacingOccurrences(of: "([A-Za-z0-9])([\\u4e00-\\u9fff])", with: "$1 $2", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 译文：压缩空白、中英/数字间补空格、删行尾弱标点。
    static func normalizeChinese(_ text: String) -> String {
        spacingChinese(text).replacingOccurrences(of: "[，,、。．.；;：:]+$", with: "", options: .regularExpression)
    }
}
