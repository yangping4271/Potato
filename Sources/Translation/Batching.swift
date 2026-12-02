import Foundation

enum Batching {
    /// 统一采用中小均衡批次（约 40~60 秒视频），按需翻译首字更快且边界稳定。
    static let minSize = 4, maxSize = 12, targetSize = 8, maxWords = 150
    static var signature: String { "v5-min\(minSize)-t\(targetSize)-max\(maxSize)-w\(maxWords)-bilingual-split" }

    /// 在句数与词数限制内，把连续预分句分成尽量均衡的批（DP，代价函数同原实现）。返回每批包含的句子区间。
    static func partition(_ sentences: [Range<Int>],
                          minSize: Int = minSize,
                          maxSize: Int = maxSize,
                          targetSize: Int = targetSize,
                          maxWords: Int = maxWords) -> [Range<Int>] {
        let n = sentences.count
        guard n > 0 else { return [] }
        var prefix = [0]
        for s in sentences { prefix.append(prefix.last! + s.count) }

        func solve(_ batchCount: Int) -> [Int]? {
            let idealSentences = Double(n) / Double(batchCount)
            let idealWords = Double(prefix[n]) / Double(batchCount)
            // stages[k][end] = (cost, previous end)：k 批恰好覆盖前 end 句
            var stages: [[Int: (cost: Double, prev: Int)]] = [[0: (0, -1)]]
            for done in 0..<batchCount {
                var next: [Int: (cost: Double, prev: Int)] = [:]
                let left = batchCount - done - 1
                for start in stages[done].keys.sorted() {
                    let cost = stages[done][start]!.cost
                    for end in (start + 1)...min(start + maxSize, n) {
                        let remaining = n - end
                        if remaining < left || remaining > left * maxSize { continue }
                        let words = prefix[end] - prefix[start], size = end - start
                        if words > maxWords && size > 1 { break }
                        let sd = (Double(size) - idealSentences) / Double(targetSize)
                        let wd = (Double(words) - idealWords) / max(idealWords, 1)
                        let small = Double(max(0, minSize - size))
                        let c = cost + sd * sd + 0.35 * wd * wd + 0.05 * small * small
                        if next[end] == nil || c < next[end]!.cost { next[end] = (c, start) }
                    }
                }
                stages.append(next)
            }
            guard stages[batchCount][n] != nil else { return nil }
            var sizes: [Int] = [], end = n
            for k in stride(from: batchCount, to: 0, by: -1) {
                let prev = stages[k][end]!.prev
                sizes.append(end - prev)
                end = prev
            }
            return sizes.reversed()
        }

        let minBatches = max((n + targetSize - 1) / targetSize, (prefix[n] + maxWords - 1) / maxWords)
        let sizes = (minBatches...max(minBatches, n)).lazy.compactMap(solve).first ?? Array(repeating: 1, count: n)
        var out: [Range<Int>] = [], i = 0
        for s in sizes { out.append(i..<(i + s)); i += s }
        return out
    }
}
