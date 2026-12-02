import Foundation

enum SubtitleState: Equatable, Sendable {
    case none, original, partial(done: Int, total: Int), bilingual

    var isPartial: Bool {
        if case .partial = self { return true }
        return false
    }
}

struct LibraryItem: Identifiable, Hashable, Codable, Sendable {
    var id: UUID
    var title: String
    var duration: Double
    var addedAt: Date
    var sourcePath: String
    /// 不写入 item.json，扫描时由目录位置填充。
    var folder = URL(fileURLWithPath: "/")

    enum CodingKeys: String, CodingKey { case id, title, duration, addedAt, sourcePath }

    private func file(_ name: String) -> URL { folder.appending(path: name) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    var videoURL: URL { file("video." + (sourcePath as NSString).pathExtension) }
    var coverURL: URL { file("cover.jpg") }
    var logURL: URL { file("pipeline.log") }
    var sourceSRT: URL { file("source.srt") }
    var sourceEN: URL { file("source.en.srt") }
    var sourceZH: URL { file("source.zh.srt") }
    var translationCacheURL: URL { file("translation-cache.json") }

    /// 播放用的原文：优先 source.en.srt，否则 source.srt。
    var originalURL: URL? { exists(sourceEN) ? sourceEN : (exists(sourceSRT) ? sourceSRT : nil) }
    var translationURL: URL? { exists(sourceZH) ? sourceZH : nil }

    var subtitleState: SubtitleState {
        guard originalURL != nil else { return .none }
        if translationURL != nil { return .bilingual }
        if let p = TranslationCache.progress(at: translationCacheURL), p.done > 0, p.done < p.total {
            return .partial(done: p.done, total: p.total)
        }
        return .original
    }
}
