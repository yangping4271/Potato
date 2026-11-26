import AppKit
import FluidAudio
import Observation
import Synchronization

/// 识别模型的下载状态与管理；设置页与流水线共用 `shared`。
@MainActor @Observable
final class ModelStore {
    static let shared = ModelStore()

    enum State: Equatable {
        case missing
        case downloading(done: Int, total: Int)
        case ready
    }

    private(set) var state: State = ASRModel.isDownloaded ? .ready : .missing
    private(set) var error: String?
    @ObservationIgnored private var downloadTask: Task<Void, Error>?

    /// 模型就绪前下载；多个调用方共用同一次下载，任一方取消即取消下载。
    func download() async throws {
        if state == .ready { return }
        let task = downloadTask ?? startDownload()
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            try Task.checkCancellation()  // 下载被取消时底层抛 NSURLError，统一为 CancellationError
            throw error
        }
    }

    func cancelDownload() { downloadTask?.cancel() }

    func delete() {
        guard downloadTask == nil else { return }
        try? FileManager.default.removeItem(at: ASRModel.directory)
        state = .missing
        Task { await Recognizer.shared.unload() }
    }

    func reveal() {
        try? FileManager.default.createDirectory(at: ASRModel.directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(ASRModel.directory)
    }

    private func startDownload() -> Task<Void, Error> {
        error = nil
        state = .downloading(done: 0, total: 0)
        // FluidAudio 首次创建共享会话时读取小写代理环境变量。
        let proxy = AppSettings.proxy.trimmingCharacters(in: .whitespaces)
        if proxy.isEmpty {
            unsetenv("https_proxy")
            unsetenv("http_proxy")
        } else {
            setenv("https_proxy", proxy, 1)
            setenv("http_proxy", proxy, 1)
        }

        let lastReport = Mutex(Date.distantPast)
        let task = Task {
            defer { downloadTask = nil; state = ASRModel.isDownloaded ? .ready : .missing }
            do {
                _ = try await AsrModels.download(to: ASRModel.directory, version: ASRModel.version) { p in
                    guard case .downloading(let done, let total) = p.phase else { return }
                    let due = lastReport.withLock { last in
                        let now = Date.now
                        guard now.timeIntervalSince(last) >= 0.2 else { return false }
                        last = now
                        return true
                    }
                    if due { Task { @MainActor in self.updateProgress(done, total) } }
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
                throw error
            }
        }
        downloadTask = task
        return task
    }

    private func updateProgress(_ done: Int, _ total: Int) {
        if downloadTask != nil, total > 0 { state = .downloading(done: done, total: total) }
    }
}
