import Foundation

struct Cue: Identifiable, Equatable, Sendable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
}

enum SRT {
    /// 容错 BOM、CRLF、`.` 毫秒分隔；忽略序号行。
    static func parse(_ raw: String) -> [Cue] {
        let lines = raw.drop(while: { $0 == "\u{FEFF}" }).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var cues: [Cue] = []
        var i = 0
        while i < lines.count {
            let parts = lines[i].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = time(parts[0]),
                  let end = time(parts[1].split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) ?? "")
            else { i += 1; continue }
            i += 1
            var text: [String] = []
            while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                text.append(String(lines[i]))
                i += 1
            }
            cues.append(Cue(id: cues.count, start: start, end: end, text: text.joined(separator: "\n")))
        }
        return cues
    }

    private static func time(_ s: String) -> Double? {
        let p = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard p.count == 3, let h = Double(p[0]), let m = Double(p[1]), let sec = Double(p[2]) else { return nil }
        return h * 3600 + m * 60 + sec
    }

    /// 最后一个 start <= t 的条目下标（二分）。
    static func index(at t: Double, in cues: [Cue]) -> Int? {
        var lo = 0, hi = cues.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }

    /// 时间 t 正在显示的条目。
    static func cue(at t: Double, in cues: [Cue]) -> Cue? {
        guard let i = index(at: t, in: cues), t < cues[i].end else { return nil }
        return cues[i]
    }
}
