import Foundation
import Observation

/// 后台本地语音识别队列（翻译完全由播放器的按需翻译会话负责）。
@MainActor @Observable
final class SubtitlePipeline {
    enum Status: Equatable {
        case queued
        case downloadingModel
        case recognizing(since: Date, progress: Double?)
        case failed(String)
    }

    private(set) var status: [UUID: Status] = [:]
    /// 等待用户确认下载识别模型的请求（由 `.modelDownloadConfirmation()` 呈现）。
    var pendingDownload: LibraryItem?
    @ObservationIgnored private var queue: [LibraryItem] = []
    @ObservationIgnored private var current: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private let library: Library

    init(library: Library) { self.library = library }

    func isBusy(_ id: UUID) -> Bool {
        if case .failed? = status[id] { return false }
        return status[id] != nil
    }

    /// UI 入口：模型未就绪时先请求用户确认下载，否则直接入队识别。
    func requestRecognition(_ item: LibraryItem) {
        if ModelStore.shared.state == .missing {
            pendingDownload = item
        } else {
            enqueueRecognition(item)
        }
    }

    func enqueueRecognition(_ item: LibraryItem) {
        guard !isBusy(item.id) else { return }
        status[item.id] = .queued
        queue.append(item)
        pump()
    }

    func cancel(_ id: UUID) {
        queue.removeAll { $0.id == id }
        if current?.id == id { current?.task.cancel() } else { status[id] = nil }
    }

    private func pump() {
        guard current == nil, !queue.isEmpty else { return }
        let item = queue.removeFirst()
        let task = Task {
            await run(item)
            current = nil
            library.revision += 1
            pump()
        }
        current = (item.id, task)
    }

    private func run(_ item: LibraryItem) async {
        try? Data().write(to: item.logURL)
        do {
            try await recognize(item)
            status[item.id] = nil
        } catch is CancellationError {
            status[item.id] = nil
        } catch {
            appendLog("识别失败：\(error.localizedDescription)", item)
            status[item.id] = .failed(error.localizedDescription)
        }
    }

    private func recognize(_ item: LibraryItem) async throws {
        let id = item.id
        let store = ModelStore.shared
        if store.state != .ready {
            status[id] = .downloadingModel
            try await store.download()
        }
        let started = Date.now
        status[id] = .recognizing(since: started, progress: nil)
        let fm = FileManager.default
        let tmp = item.folder.appending(path: "source.tmp.srt")
        defer { try? fm.removeItem(at: tmp) }
        try await Recognizer.shared.recognize(video: item.videoURL, output: tmp) { p in
            Task { @MainActor [self] in
                if case .recognizing? = status[id] { status[id] = .recognizing(since: started, progress: p) }
            }
        }
        try Task.checkCancellation()
        try Data(contentsOf: tmp).write(to: item.sourceSRT, options: .atomic)
        // 原文替换成功后，旧译文、断句结果与按需翻译缓存一并失效。
        for subtitle in [item.sourceEN, item.sourceZH, item.translationCacheURL, item.translationBriefURL] {
            try? fm.removeItem(at: subtitle)
        }
    }

    private func appendLog(_ text: String, _ item: LibraryItem) {
        guard let h = try? FileHandle(forWritingTo: item.logURL) else { return }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data((text + "\n").utf8))
        try? h.close()
    }
}
