import Foundation

/// 按播放进度按需翻译会话：
/// - 维护固定滑动预读窗口，优先翻译当前播放点所在批次并预读前方窗口；
/// - 跳播时立即取消离开新窗口的在途任务，释放并发槽与 API 请求；
/// - 每批完成后增量落盘 `translation-cache.json`，全片集齐后自动写出正式双语 SRT。
actor OnDemandTranslationSession {
    enum Event: Sendable {
        case windowUpdated(done: Int, total: Int, inFlight: [Int], primary: Int?)
        case batchCompleted(index: Int, completed: [Int: CachedBatch], inFlight: [Int], primary: Int?, isComplete: Bool)
        case failed(message: String, isFatal: Bool, inFlight: [Int])
    }

    struct Outputs: Sendable {
        var cacheURL: URL
        var outputEN: URL
        var outputZH: URL
    }

    private struct InFlightEntry {
        let token: UUID
        let task: Task<Void, Never>
    }

    let plan: TranslationPlan
    private let client: any LLMChatClient
    private let batchTranslator: BatchTranslator
    private let outputs: Outputs?
    private let lookaheadMs: Int
    private let maxWindowBatches: Int
    private let retryCooldownSeconds: TimeInterval
    private let onEvent: @Sendable (Event) -> Void

    private var completed: [Int: CachedBatch]
    private var inFlight: [Int: InFlightEntry] = [:]
    private var failedCooldownUntil: [Int: Date] = [:]
    private var lastPrimaryIndex: Int?
    private var fatalMessage: String?
    private var disposed = false

    init(plan: TranslationPlan,
         client: any LLMChatClient,
         terminology: Terminology,
         context: String,
         initialCompleted: [Int: CachedBatch] = [:],
         outputs: Outputs? = nil,
         lookaheadMs: Int = TranslationPlanner.defaultLookaheadMs,
         maxWindowBatches: Int = TranslationPlanner.defaultMaxWindowBatches,
         retryCooldownSeconds: TimeInterval = 15,
         onEvent: @escaping @Sendable (Event) -> Void) {
        self.plan = plan
        self.client = client
        self.batchTranslator = BatchTranslator(llm: client, terminology: terminology, context: context)
        self.outputs = outputs
        self.lookaheadMs = lookaheadMs
        self.maxWindowBatches = maxWindowBatches
        self.retryCooldownSeconds = retryCooldownSeconds
        self.onEvent = onEvent
        self.completed = initialCompleted.filter { $0.key >= 0 && $0.key < plan.totalBatches }
    }

    private var isComplete: Bool { plan.totalBatches > 0 && completed.count >= plan.totalBatches }

    func snapshot() -> [Int: CachedBatch] { completed }

    /// 同步播放时间（毫秒）：取消离开新窗口的在途批次，优先启动窗口内缺失批次。
    func ensurePlaybackTime(ms: Int, isSeek: Bool = false) {
        guard !disposed, fatalMessage == nil else { return }

        let window = TranslationPlanner.selectWindow(
            batches: plan.batches,
            currentTimeMs: ms,
            lookaheadMs: lookaheadMs,
            maxBatches: maxWindowBatches
        )
        let windowSet = Set(window.windowIndices)
        let primaryChanged = window.primaryIndex != lastPrimaryIndex
        lastPrimaryIndex = window.primaryIndex

        // 跳播或切入新主批次时，立刻允许重试该主批次（不受上次偶发失败冷却期限制）。
        if let primary = window.primaryIndex, isSeek || primaryChanged {
            failedCooldownUntil.removeValue(forKey: primary)
        }

        // 取消离开新窗口的在途请求，立刻释放并发槽与网络请求。
        var cancelledAny = false
        for (batchIndex, entry) in inFlight where !windowSet.contains(batchIndex) {
            entry.task.cancel()
            inFlight.removeValue(forKey: batchIndex)
            cancelledAny = true
        }

        let now = Date()
        let toLaunch = window.windowIndices.filter { idx in
            guard completed[idx] == nil, inFlight[idx] == nil else { return false }
            if let until = failedCooldownUntil[idx], until > now { return false }
            return true
        }

        guard !toLaunch.isEmpty else {
            if cancelledAny || primaryChanged {
                onEvent(.windowUpdated(done: completed.count, total: plan.totalBatches,
                                       inFlight: inFlight.keys.sorted(), primary: window.primaryIndex))
            }
            return
        }

        // 按窗口顺序启动（primaryIndex 排在首位，确保在低并发下最先拿到槽位）。
        for batchIndex in toLaunch {
            let batch = plan.batches[batchIndex]
            let token = UUID()
            let task = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.runBatch(batch, token: token)
            }
            inFlight[batchIndex] = InFlightEntry(token: token, task: task)
        }

        onEvent(.windowUpdated(done: completed.count, total: plan.totalBatches,
                               inFlight: inFlight.keys.sorted(), primary: window.primaryIndex))
    }

    /// 手动重试当前播放位置（清除致命错误或单批冷却）。
    func retry(atMs ms: Int) {
        guard !disposed else { return }
        fatalMessage = nil
        failedCooldownUntil.removeAll()
        ensurePlaybackTime(ms: ms, isSeek: true)
    }

    /// 销毁会话，立即取消全部在途任务。
    func dispose() {
        guard !disposed else { return }
        disposed = true
        for entry in inFlight.values {
            entry.task.cancel()
        }
        inFlight.removeAll()
    }

    private func runBatch(_ batch: PreparedBatch, token: UUID) async {
        do {
            let result = try await Translator.executeBatch(
                batch,
                client: client,
                batchTranslator: batchTranslator
            )
            guard !Task.isCancelled, !disposed, inFlight[batch.index]?.token == token else { return }
            inFlight.removeValue(forKey: batch.index)

            if let error = result.error {
                handleBatchFailure(batch.index, message: error, isFatal: result.isFatal)
                return
            }

            failedCooldownUntil.removeValue(forKey: batch.index)
            completed[batch.index] = result.cached
            let complete = isComplete

            if let outputs {
                if complete {
                    let aggregated = TranslationPlanner.aggregateAll(plan: plan, completedBatches: completed)
                    try? SRTFile.write(aggregated.en, to: outputs.outputEN)
                    try? SRTFile.write(aggregated.zh, to: outputs.outputZH)
                    TranslationCache.clear(at: outputs.cacheURL)
                } else {
                    try? TranslationCache.save(batches: completed, plan: plan, to: outputs.cacheURL)
                }
            }

            onEvent(.batchCompleted(
                index: batch.index,
                completed: completed,
                inFlight: inFlight.keys.sorted(),
                primary: lastPrimaryIndex,
                isComplete: complete
            ))
        } catch is CancellationError {
            if inFlight[batch.index]?.token == token {
                inFlight.removeValue(forKey: batch.index)
            }
        } catch let urlError as URLError where urlError.code == .cancelled {
            if inFlight[batch.index]?.token == token {
                inFlight.removeValue(forKey: batch.index)
            }
        } catch {
            guard !disposed, inFlight[batch.index]?.token == token else { return }
            inFlight.removeValue(forKey: batch.index)
            let isFatal = (error as? LLMError)?.isFatalForAutoFollow == true
            handleBatchFailure(batch.index, message: error.localizedDescription, isFatal: isFatal)
        }
    }

    private func handleBatchFailure(_ batchIndex: Int, message: String, isFatal: Bool) {
        if isFatal {
            fatalMessage = message
            for entry in inFlight.values { entry.task.cancel() }
            inFlight.removeAll()
        } else {
            failedCooldownUntil[batchIndex] = Date().addingTimeInterval(retryCooldownSeconds)
        }
        onEvent(.failed(message: message, isFatal: isFatal, inFlight: inFlight.keys.sorted()))
    }
}
