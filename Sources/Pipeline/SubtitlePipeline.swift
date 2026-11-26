import Foundation
import Observation

private struct PipelineError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor @Observable
final class SubtitlePipeline {
    enum Kind { case recognize, translate }

    enum Status: Equatable {
        case queued
        case downloadingModel
        case recognizing(since: Date, progress: Double?)
        case translating(since: Date)
        case failed(String)
    }

    private struct Job {
        let item: LibraryItem
        let kind: Kind
    }

    private(set) var status: [UUID: Status] = [:]
    /// 翻译进度文案（如“翻译中 3/12 批”）；完成后的提示（如“3 条未翻译”），下次入队时清除。
    private(set) var translationStage: [UUID: String] = [:]
    private(set) var notice: [UUID: String] = [:]
    /// 识别已完成但未配置 AI 供应商，翻译未执行。
    private(set) var needsProvider: Set<UUID> = []
    /// 等待用户确认下载识别模型的请求（由 `.modelDownloadConfirmation()` 呈现）。
    var pendingDownload: (item: LibraryItem, kind: Kind)?
    @ObservationIgnored private var stageDone: [UUID: Int] = [:]
    @ObservationIgnored private var queue: [Job] = []
    @ObservationIgnored private var current: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored private let library: Library

    init(library: Library) { self.library = library }

    func isBusy(_ id: UUID) -> Bool {
        if case .failed? = status[id] { return false }
        return status[id] != nil
    }

    /// UI 入口：需要识别且模型未就绪时先请求用户确认下载，否则直接入队。
    func request(_ item: LibraryItem, _ kind: Kind) {
        let needsASR = kind == .recognize || !FileManager.default.fileExists(atPath: item.sourceSRT.path)
        if needsASR, ModelStore.shared.state == .missing {
            pendingDownload = (item, kind)
        } else {
            enqueue(item, kind)
        }
    }

    /// `.translate` 在缺少 source.srt 时会先识别，即“一键生成双语”。
    func enqueue(_ item: LibraryItem, _ kind: Kind) {
        guard !isBusy(item.id) else { return }
        notice[item.id] = nil
        needsProvider.remove(item.id)
        status[item.id] = .queued
        queue.append(Job(item: item, kind: kind))
        pump()
    }

    func cancel(_ id: UUID) {
        queue.removeAll { $0.item.id == id }
        if current?.id == id { current?.task.cancel() } else { status[id] = nil }
    }

    private func pump() {
        guard current == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        let task = Task {
            await run(job)
            current = nil
            library.revision += 1
            pump()
        }
        current = (job.item.id, task)
    }

    private func run(_ job: Job) async {
        let item = job.item
        try? Data().write(to: item.logURL)
        do {
            if job.kind == .recognize || !FileManager.default.fileExists(atPath: item.sourceSRT.path) {
                try await recognize(item)
            }
            if job.kind == .translate { try await translate(item) }
            status[item.id] = nil
        } catch is CancellationError {
            status[item.id] = nil
        } catch LLMError.notConfigured {
            status[item.id] = nil
            needsProvider.insert(item.id)
        } catch {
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
        // 重新识别后旧译文与断句结果已失效
        for name in ["source.srt", "source.en.srt", "source.zh.srt", "source.ass"] {
            try? fm.removeItem(at: item.folder.appending(path: name))
        }
        try fm.moveItem(at: tmp, to: item.sourceSRT)
    }

    private func translate(_ item: LibraryItem) async throws {
        status[item.id] = .translating(since: .now)
        translationStage[item.id] = nil
        stageDone[item.id] = 0
        defer { translationStage[item.id] = nil }
        try? FileManager.default.removeItem(at: item.sourceZH)
        let id = item.id
        do {
            let report = try await Translator(config: AppSettings.llmConfig).translate(
                sourceSRT: item.sourceSRT, outputEN: item.sourceEN, outputZH: item.sourceZH,
                title: item.title, contextDir: item.folder
            ) { [weak self] p in
                guard case .translating(let done, let total) = p else { return }
                Task { @MainActor in self?.setStage(id, done, total) }
            }
            appendLog("翻译完成：\(report.cueCount) 条，\(report.batches) 批，\(report.untranslated) 条未翻译", item)
            report.errors.forEach { appendLog("批次失败：\($0)", item) }
            if report.untranslated > 0 { notice[id] = "\(report.untranslated) 条未翻译" }
        } catch {
            if !(error is CancellationError) { appendLog("翻译失败：\(error.localizedDescription)", item) }
            throw error
        }
    }

    private func setStage(_ id: UUID, _ done: Int, _ total: Int) {
        guard case .translating? = status[id], done >= stageDone[id, default: 0] else { return }
        stageDone[id] = done
        translationStage[id] = "翻译中 \(done)/\(total) 批"
    }

    private func appendLog(_ text: String, _ item: LibraryItem) {
        guard let h = try? FileHandle(forWritingTo: item.logURL) else { return }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data((text + "\n").utf8))
        try? h.close()
    }

    private func failure(_ title: String, _ item: LibraryItem) -> PipelineError {
        let log = (try? String(contentsOf: item.logURL, encoding: .utf8)) ?? ""
        let tail = log.split(separator: "\n", omittingEmptySubsequences: true).suffix(20).joined(separator: "\n")
        return PipelineError(message: tail.isEmpty ? title : title + "\n" + tail)
    }
}
