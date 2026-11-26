import AppKit
import AVFoundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable
final class Library {
    static let extensions: Set<String> = ["mp4", "mov", "m4v"]

    private(set) var items: [LibraryItem] = []
    private(set) var importing = 0
    /// 字幕文件变化后递增，让依赖文件存在性的视图刷新。
    var revision = 0
    var importError: String?

    init() { reload() }

    private var root: URL { AppSettings.libraryRoot }

    func reload() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        items = dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appending(path: "item.json")),
                  var item = try? decoder.decode(LibraryItem.self, from: data) else { return nil }
            item.folder = dir
            return item
        }.sorted { $0.addedAt > $1.addedAt }
        revision += 1
    }

    func state(of item: LibraryItem) -> SubtitleState {
        _ = revision
        return item.subtitleState
    }

    func delete(_ item: LibraryItem) {
        try? FileManager.default.trashItem(at: item.folder, resultingItemURL: nil)
        reload()
    }

    func presentImportPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v")].compactMap { $0 }
        guard panel.runModal() == .OK else { return }
        Task { await importFiles(panel.urls) }
    }

    func importFiles(_ urls: [URL]) async {
        let videos = urls.filter { Self.extensions.contains($0.pathExtension.lowercased()) }
        importing += videos.count
        for url in videos {
            do { try await importOne(url) } catch { importError = "导入「\(url.lastPathComponent)」失败：\(error.localizedDescription)" }
            importing -= 1
            reload()
        }
    }

    private func importOne(_ src: URL) async throws {
        let fm = FileManager.default
        let id = UUID()
        let title = src.deletingPathExtension().lastPathComponent
        let safe = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let dir = root.appending(path: "\(safe) [\(id.uuidString.prefix(8))]")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            let video = dir.appending(path: "video." + src.pathExtension)
            try await Task.detached { try FileManager.default.copyItem(at: src, to: video) }.value

            let asset = AVURLAsset(url: video)
            let duration = try await asset.load(.duration).seconds
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 640, height: 360)
            if let cg = try? await generator.image(at: CMTime(seconds: min(3, duration / 2), preferredTimescale: 600)).image,
               let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
                try jpeg.write(to: dir.appending(path: "cover.jpg"))
            }

            let item = LibraryItem(id: id, title: title, duration: duration, addedAt: .now, sourcePath: src.path, folder: dir)
            try importSubtitles(from: src, into: item)

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(item).write(to: dir.appending(path: "item.json"))
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    /// 只导入同名外挂字幕；没有则由用户生成。
    private func importSubtitles(from src: URL, into item: LibraryItem) throws {
        let fm = FileManager.default
        let stem = src.deletingPathExtension().path
        func sidecar(_ suffix: String) -> URL? {
            let u = URL(fileURLWithPath: stem + suffix)
            return fm.fileExists(atPath: u.path) ? u : nil
        }
        let en = sidecar(".en.srt")
        if let original = sidecar(".srt") ?? en {
            try fm.copyItem(at: original, to: item.sourceSRT)
            if let en { try fm.copyItem(at: en, to: item.sourceEN) }
            if let zh = sidecar(".zh.srt") { try fm.copyItem(at: zh, to: item.sourceZH) }
        }
    }
}

