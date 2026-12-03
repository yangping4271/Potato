import Foundation

/// 术语表：全局（Application Support/Potato/terminology.txt）+ 每影片目录覆盖；只读 `[简体中文]` 区块。
struct Terminology: Sendable {
    struct Entry: Sendable {
        var term: String
        var translation: String
        var aliases: [String]
    }

    static let language = "简体中文"
    private(set) var entries: [Entry] = []

    static var globalURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "Potato/terminology.txt")
    }

    /// 全局术语表不存在时：从旧位置复制，仍没有则写入说明模板。
    static func ensureGlobalFile() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: globalURL.path) else { return }
        try? fm.createDirectory(at: globalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let legacy = URL(fileURLWithPath: NSHomeDirectory() + "/.config/subtitle-translator/terminology.txt")
        if fm.fileExists(atPath: legacy.path), (try? fm.copyItem(at: legacy, to: globalURL)) != nil { return }
        let template = "# 格式：标准术语 = 标准翻译 | aliases: 错误识别1, 错误识别2\n[\(language)]\n"
        try? template.write(to: globalURL, atomically: true, encoding: .utf8)
    }

    static func load(global: URL = globalURL, local: URL?) -> Terminology {
        var t = Terminology()
        for url in [global, local].compactMap({ $0 }) { t.merge(parse(url)) }
        return t
    }

    /// 以自动术语为底，再由现有（全局 + 影片）条目覆盖。
    func withAutoTerms(_ auto: [Entry]) -> Terminology {
        var t = Terminology()
        t.merge(auto)
        t.merge(entries)
        return t
    }

    private mutating func merge(_ other: [Entry]) {
        for e in other {
            if let i = entries.firstIndex(where: { $0.term == e.term }) { entries[i] = e } else { entries.append(e) }
        }
    }

    static func parse(_ url: URL) -> [Entry] {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(text: content)
    }

    static func parse(text content: String) -> [Entry] {
        var inSection = false
        var out: [Entry] = []
        for raw in content.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") { inSection = line.dropFirst().dropLast() == language; continue }
            guard inSection, let eq = line.firstIndex(of: "=") else { continue }
            let term = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty, !value.isEmpty else { continue }
            out.append(parseEntry(term, value))
        }
        return out
    }

    /// `翻译 | aliases: a, b`（也认 alias / asr / asr aliases）。
    private static func parseEntry(_ term: String, _ value: String) -> Entry {
        let parts = value.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        var aliases: [String] = []
        for part in parts.dropFirst() {
            guard let colon = part.firstIndex(of: ":"),
                  ["alias", "aliases", "asr", "asr aliases"].contains(part[..<colon].trimmingCharacters(in: .whitespaces).lowercased())
            else { continue }
            aliases += part[part.index(after: colon)...].replacingOccurrences(of: "，", with: ",").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return Entry(term: term, translation: parts[0], aliases: aliases)
    }

    /// 按词边界命中，允许连续空白变化，忽略大小写。
    static func matches(_ text: String, _ term: String) -> Bool {
        let body = term.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
        guard !body.isEmpty else { return false }
        return text.range(of: "(?<!\\w)\(body)(?!\\w)", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// 生成注入 prompt 的 `User terms` / `ASR aliases` 段；仅包含命中 `sourceText` 的条目。
    func prompt(for sourceText: String) -> String {
        var userLines: [String] = [], corrections: [String] = []
        for e in entries {
            var seen = Set<String>()
            let hit = e.aliases.filter { Self.matches(sourceText, $0) && seen.insert($0).inserted }
            if hit.isEmpty && !Self.matches(sourceText, e.term) { continue }
            if !e.translation.isEmpty && e.translation != e.term {
                userLines.append("\(e.term) → \(e.translation)")
            } else if hit.isEmpty {
                userLines.append("\(e.term) (keep)")
            }
            corrections += hit.map { "\($0) → \(e.term)" }
        }
        return [("User terms", userLines), ("ASR aliases", corrections)]
            .filter { !$1.isEmpty }.map { "\($0):\n" + $1.joined(separator: "\n") }.joined(separator: "\n")
    }
}
