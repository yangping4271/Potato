import Foundation

enum SubtitleState {
    case none, original, bilingual

    var label: String {
        switch self {
        case .none: "无字幕"
        case .original: "原文"
        case .bilingual: "双语"
        }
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

    /// 播放用的原文：优先 source.en.srt，否则 source.srt。
    var originalURL: URL? { exists(sourceEN) ? sourceEN : (exists(sourceSRT) ? sourceSRT : nil) }
    var translationURL: URL? { exists(sourceZH) ? sourceZH : nil }

    var subtitleState: SubtitleState {
        guard originalURL != nil else { return .none }
        return translationURL != nil ? .bilingual : .original
    }
}
