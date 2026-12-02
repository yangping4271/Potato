import Foundation
import Synchronization
import XCTest
@testable import Potato

private actor MockLLMClient: LLMChatClient {
    enum Behavior: Sendable {
        case normal(delayMs: Int)
        case emptyFirstItem
        case failHTTP(status: Int, message: String)
    }

    nonisolated let translationFormat: ResponseFormat = .none
    private var behavior: Behavior
    private(set) var splitCalls: [String] = []
    private(set) var translateCalls: [String] = []
    private(set) var cancelledCalls = 0
    private let limiter: AsyncLimiter

    init(behavior: Behavior = .normal(delayMs: 0), concurrency: Int = 4) {
        self.behavior = behavior
        self.limiter = AsyncLimiter(concurrency)
    }

    func setBehavior(_ next: Behavior) {
        behavior = next
    }

    func counts() -> (splits: Int, translates: Int, cancelled: Int) {
        (splitCalls.count, translateCalls.count, cancelledCalls)
    }

    func chat(_ messages: [(role: String, content: String)], temperature: Double, format: ResponseFormat,
              timeout: TimeInterval) async throws -> (content: String, finishReason: String?) {
        let userText = messages.last?.content ?? ""
        let isSplit = userText.hasPrefix("Segment this subtitle text:")

        do {
            try await limiter.acquire()
        } catch is CancellationError {
            cancelledCalls += 1
            throw CancellationError()
        }
        defer { Task { await limiter.release() } }

        switch behavior {
        case .failHTTP(let status, let message):
            throw LLMError.http(status: status, message: message)
        case .emptyFirstItem:
            if isSplit {
                splitCalls.append(userText)
                return (userText.replacingOccurrences(of: "Segment this subtitle text:\n", with: ""), "stop")
            }
            translateCalls.append(userText)
            if userText.contains("<subtitles>{") {
                return (Self.fakeTranslationJSON(from: userText, dropFirstTranslation: true), "stop")
            }
            // 单条降级也返回空，模拟彻底重试耗尽。
            throw LLMError.emptyContent
        case .normal(let delayMs):
            if delayMs > 0 {
                do {
                    try await Task.sleep(for: .milliseconds(delayMs))
                } catch is CancellationError {
                    cancelledCalls += 1
                    throw CancellationError()
                }
            }
            if Task.isCancelled {
                cancelledCalls += 1
                throw CancellationError()
            }

            if isSplit {
                splitCalls.append(userText)
                let body = userText.replacingOccurrences(of: "Segment this subtitle text:\n", with: "")
                return (body, "stop")
            } else {
                translateCalls.append(userText)
                let response = Self.fakeTranslationJSON(from: userText, dropFirstTranslation: false)
                return (response, "stop")
            }
        }
    }

    private static func fakeTranslationJSON(from userPrompt: String, dropFirstTranslation: Bool) -> String {
        guard let start = userPrompt.range(of: "<subtitles>"),
              let end = userPrompt.range(of: "</subtitles>")
        else { return "{\"subtitles\":[]}" }
        let jsonText = String(userPrompt[start.upperBound..<end.lowerBound])
        guard let data = jsonText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return "{\"subtitles\":[]}" }

        let rows: [[String: Any]] = dict.compactMap { key, value in
            guard let id = Int(key) else { return nil }
            let zh: String
            if dropFirstTranslation && id == 1 {
                zh = ""
            } else {
                zh = "这是第\(id)句的自然中文译文，用来验证按需翻译和分屏节奏。"
            }
            return [
                "id": id,
                "optimized": value,
                "translation": zh,
                "discarded": false,
            ]
        }.sorted { ($0["id"] as? Int ?? 0) < ($1["id"] as? Int ?? 0) }

        let payload: [String: Any] = ["subtitles": rows]
        let out = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return String(decoding: out, as: UTF8.self)
    }
}

final class OnDemandTranslationTests: XCTestCase {
    private func makeSampleSRT(sentenceCount: Int, secondsPerSentence: Int = 5) -> String {
        var lines: [String] = []
        for i in 0..<sentenceCount {
            let start = i * secondsPerSentence
            let end = start + secondsPerSentence - 1
            let text = "Sentence number \(i + 1) explains a clear topic about Swift concurrency and playback."
            lines.append("\(i + 1)\n\(SRTFile.timestamp(start * 1000)) --> \(SRTFile.timestamp(end * 1000))\n\(text)\n")
        }
        return lines.joined(separator: "\n")
    }

    private func makeWordLevelSRT(sentenceCount: Int) -> String {
        var lines: [String] = []
        var idx = 1
        var ms = 0
        for s in 0..<sentenceCount {
            let words = ["Hello", "world", "segment", "\(s + 1)", "starts", "right", "now."]
            for w in words {
                lines.append("\(idx)\n\(SRTFile.timestamp(ms)) --> \(SRTFile.timestamp(ms + 400))\n\(w)\n")
                idx += 1
                ms += 450
            }
            ms += 500
        }
        return lines.joined(separator: "\n")
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "potato-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testDeterministicBatchingAndFallbacks() {
        let raw = makeSampleSRT(sentenceCount: 80, secondsPerSentence: 5)
        let planA = TranslationPlanner.prepare(rawSRT: raw)
        let planB = TranslationPlanner.prepare(rawSRT: raw)

        XCTAssertGreaterThan(planA.totalBatches, 4)
        XCTAssertEqual(planA.sourceFingerprint, planB.sourceFingerprint)
        XCTAssertEqual(planA.batches, planB.batches)
        XCTAssertFalse(planA.batches[0].isWordLevelSource)
        XCTAssertFalse(planA.batches[0].cueBoundariesMs.isEmpty)

        // 外挂句级字幕：回退原文应不丢句、不重复。
        let fallbackTotal = planA.batches.reduce(0) { $0 + $1.fallbackCues.count }
        XCTAssertEqual(fallbackTotal, 80)

        // 词级 SRT（ASR 输出）：回退原文应已合并为句级而非逐词。
        let wordPlan = TranslationPlanner.prepare(rawSRT: makeWordLevelSRT(sentenceCount: 20))
        XCTAssertTrue(wordPlan.batches[0].isWordLevelSource)
        let wordFallbackTotal = wordPlan.batches.reduce(0) { $0 + $1.fallbackCues.count }
        XCTAssertEqual(wordFallbackTotal, 20)
    }

    func testSelectWindowBoundariesAndLookahead() {
        let batches = (0..<10).map { i in
            PreparedBatch(index: i, words: [], cueBoundariesMs: [], isWordLevelSource: true,
                          fallbackCues: [], startMs: i * 40_000, endMs: (i + 1) * 40_000)
        }

        let w0 = TranslationPlanner.selectWindow(batches: batches, currentTimeMs: 0, lookaheadMs: 75_000, maxBatches: 3)
        XCTAssertEqual(w0.primaryIndex, 0)
        XCTAssertEqual(w0.windowIndices, [0, 1])

        let w1 = TranslationPlanner.selectWindow(batches: batches, currentTimeMs: 10_000, lookaheadMs: 75_000, maxBatches: 3)
        XCTAssertEqual(w1.primaryIndex, 0)
        XCTAssertEqual(w1.windowIndices, [0, 1, 2])

        let wJump = TranslationPlanner.selectWindow(batches: batches, currentTimeMs: 300_000, lookaheadMs: 75_000, maxBatches: 3)
        XCTAssertEqual(wJump.primaryIndex, 7)
        XCTAssertEqual(wJump.windowIndices, [7, 8, 9])

        let wEnd = TranslationPlanner.selectWindow(batches: batches, currentTimeMs: 500_000, lookaheadMs: 75_000, maxBatches: 3)
        XCTAssertNil(wEnd.primaryIndex)
        XCTAssertTrue(wEnd.windowIndices.isEmpty)
    }

    func testAsyncLimiterReleasesCancelledWaiterImmediately() async throws {
        let limiter = AsyncLimiter(1)
        try await limiter.acquire()

        let waiterStarted = expectation(description: "waiter queued")
        let waiterCancelled = expectation(description: "waiter cancelled")

        let waitingTask = Task {
            waiterStarted.fulfill()
            do {
                try await limiter.acquire()
                XCTFail("Should have been cancelled before acquiring")
            } catch is CancellationError {
                waiterCancelled.fulfill()
            }
        }

        await fulfillment(of: [waiterStarted], timeout: 2)
        try await Task.sleep(for: .milliseconds(30))
        waitingTask.cancel()
        await fulfillment(of: [waiterCancelled], timeout: 2)

        await limiter.release()
        try await limiter.acquire()
        await limiter.release()
    }

    func testCachePersistenceAndFingerprintInvalidation() throws {
        let dir = try makeTempDir()
        let cacheURL = dir.appending(path: "translation-cache.json")

        let raw1 = makeSampleSRT(sentenceCount: 40)
        let plan1 = TranslationPlanner.prepare(rawSRT: raw1)
        let sampleBatch = CachedBatch(
            en: [TextCue(text: "Hello", start: 0, end: 2000)],
            zh: [TextCue(text: "你好", start: 0, end: 2000)],
            untranslated: 0
        )

        try TranslationCache.save(batches: [1: sampleBatch], plan: plan1, to: cacheURL)
        let loaded = TranslationCache.load(from: cacheURL, matching: plan1)
        XCTAssertEqual(loaded[1], sampleBatch)

        let progress = TranslationCache.progress(at: cacheURL)
        XCTAssertEqual(progress?.done, 1)
        XCTAssertEqual(progress?.total, plan1.totalBatches)

        let plan2 = TranslationPlanner.prepare(rawSRT: raw1 + "\n999\n00:50:00,000 --> 00:50:02,000\nExtra line.\n")
        XCTAssertTrue(TranslationCache.load(from: cacheURL, matching: plan2).isEmpty)
    }

    func testSeekPreemptsInFlightDirectSinglePassAndReusesCache() async throws {
        let dir = try makeTempDir()
        let raw = makeSampleSRT(sentenceCount: 100, secondsPerSentence: 6)
        let cacheURL = dir.appending(path: "translation-cache.json")
        let outputEN = dir.appending(path: "source.en.srt")
        let outputZH = dir.appending(path: "source.zh.srt")

        let plan = TranslationPlanner.prepare(rawSRT: raw)
        XCTAssertGreaterThanOrEqual(plan.totalBatches, 8)

        let client = MockLLMClient(behavior: .normal(delayMs: 220), concurrency: 2)
        let expectedJumpBatch = plan.totalBatches - 2
        let jumpTargetMs = plan.batches[expectedJumpBatch].startMs + 1000

        let jumpedDone = expectation(description: "jump batch completed")
        let fulfilled = Mutex(false)

        let session = OnDemandTranslationSession(
            plan: plan,
            client: client,
            terminology: Terminology(entries: []),
            context: "",
            outputs: .init(cacheURL: cacheURL, outputEN: outputEN, outputZH: outputZH),
            lookaheadMs: 60_000,
            maxWindowBatches: 2
        ) { event in
            if case .batchUpdated(let idx, _, _, _, _, _) = event, idx == expectedJumpBatch {
                let shouldFulfill = fulfilled.withLock { flag -> Bool in
                    if flag { return false }
                    flag = true
                    return true
                }
                if shouldFulfill { jumpedDone.fulfill() }
            }
        }

        // 从 0s 启动后，立刻跳播到尾部附近抢占取消前面在途请求。
        await session.ensurePlaybackTime(ms: 0, isSeek: false)
        try await Task.sleep(for: .milliseconds(50))
        await session.ensurePlaybackTime(ms: jumpTargetMs, isSeek: true)

        await fulfillment(of: [jumpedDone], timeout: 5)
        try await Task.sleep(for: .milliseconds(300))

        let snapshot = await session.snapshot()
        XCTAssertNotNil(snapshot[expectedJumpBatch], "跳播目标批次应已完成")
        XCTAssertNil(snapshot[0], "被跳播抢占取消的 0 号批次不应写入缓存")

        let beforeRevisit = await client.counts()
        XCTAssertEqual(beforeRevisit.splits, 0, "有标点源应直通单次翻译，不调用独立断句 LLM")
        XCTAssertGreaterThan(beforeRevisit.cancelled, 0, "旧在途请求应被取消")

        // 回访已翻译位置：零新增 API 调用。
        await session.ensurePlaybackTime(ms: jumpTargetMs, isSeek: true)
        try await Task.sleep(for: .milliseconds(80))
        let afterRevisit = await client.counts()
        XCTAssertEqual(afterRevisit.translates, beforeRevisit.translates)
        await session.dispose()

        // 模拟重启新建会话：加载磁盘缓存后访问已翻批次不重复调用 API。
        let persisted = TranslationCache.load(from: cacheURL, matching: plan)
        XCTAssertNotNil(persisted[expectedJumpBatch])
        let secondClient = MockLLMClient(behavior: .normal(delayMs: 10), concurrency: 2)
        let restored = OnDemandTranslationSession(
            plan: plan,
            client: secondClient,
            terminology: Terminology(entries: []),
            context: "",
            initialCompleted: persisted,
            outputs: .init(cacheURL: cacheURL, outputEN: outputEN, outputZH: outputZH),
            lookaheadMs: 1_000,
            maxWindowBatches: 1
        ) { _ in }
        await restored.ensurePlaybackTime(ms: jumpTargetMs, isSeek: true)
        try await Task.sleep(for: .milliseconds(80))
        let restoredCounts = await secondClient.counts()
        XCTAssertEqual(restoredCounts.translates, 0, "重启加载缓存后命中批次不应重复请求 API")
        await restored.dispose()
    }

    func testUntranslatedEmptyItemsAreNotPersistedAndCanBeRetried() async throws {
        let dir = try makeTempDir()
        let raw = makeSampleSRT(sentenceCount: 8, secondsPerSentence: 5)
        let cacheURL = dir.appending(path: "translation-cache.json")
        let outputEN = dir.appending(path: "source.en.srt")
        let outputZH = dir.appending(path: "source.zh.srt")
        let plan = TranslationPlanner.prepare(rawSRT: raw)
        XCTAssertEqual(plan.totalBatches, 1)

        let client = MockLLMClient(behavior: .emptyFirstItem, concurrency: 2)
        let partialSeen = expectation(description: "partial displayed")
        let completedSeen = expectation(description: "completed after retry")
        let flags = Mutex((partial: false, done: false))

        let session = OnDemandTranslationSession(
            plan: plan,
            client: client,
            terminology: Terminology(entries: []),
            context: "",
            outputs: .init(cacheURL: cacheURL, outputEN: outputEN, outputZH: outputZH)
        ) { event in
            if case .batchUpdated(_, let display, let completedCount, _, _, let isComplete) = event {
                if !isComplete && completedCount == 0 && !(display[0]?.zh.isEmpty ?? true) {
                    let should = flags.withLock { s -> Bool in
                        if s.partial { return false }
                        s.partial = true
                        return true
                    }
                    if should { partialSeen.fulfill() }
                } else if isComplete {
                    let should = flags.withLock { s -> Bool in
                        if s.done { return false }
                        s.done = true
                        return true
                    }
                    if should { completedSeen.fulfill() }
                }
            }
        }

        await session.ensurePlaybackTime(ms: 0, isSeek: true)
        await fulfillment(of: [partialSeen], timeout: 3)

        // 含空译文的批次不应落盘缓存，也不应固化为正式 source.zh.srt。
        let cachedAfterPartial = TranslationCache.load(from: cacheURL, matching: plan)
        XCTAssertTrue(cachedAfterPartial.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputZH.path))

        // 恢复正常响应并重试后，应全部完成并自动物化正式双语 SRT。
        await client.setBehavior(.normal(delayMs: 10))
        await session.retry(atMs: 0)
        await fulfillment(of: [completedSeen], timeout: 3)
        await session.dispose()

        XCTAssertTrue(FileManager.default.fileExists(atPath: outputEN.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputZH.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))
    }

    func testFatalErrorStopsFurtherAutoFollowUntilRetry() async throws {
        let raw = makeSampleSRT(sentenceCount: 40, secondsPerSentence: 5)
        let plan = TranslationPlanner.prepare(rawSRT: raw)
        let client = MockLLMClient(behavior: .failHTTP(status: 401, message: "Unauthorized"), concurrency: 2)

        let fatalSeen = expectation(description: "fatal error reported")
        let recovered = expectation(description: "recovered after retry")
        let flags = Mutex((fatal: false, recover: false))

        let session = OnDemandTranslationSession(
            plan: plan,
            client: client,
            terminology: Terminology(entries: []),
            context: "",
            lookaheadMs: 60_000,
            maxWindowBatches: 2
        ) { event in
            switch event {
            case .failed(_, let isFatal, _) where isFatal:
                let should = flags.withLock { state -> Bool in
                    if state.fatal { return false }
                    state.fatal = true
                    return true
                }
                if should { fatalSeen.fulfill() }
            case .batchUpdated(let idx, _, let completedCount, _, _, _) where idx == 0 && completedCount >= 1:
                let should = flags.withLock { state -> Bool in
                    if state.recover { return false }
                    state.recover = true
                    return true
                }
                if should { recovered.fulfill() }
            default:
                break
            }
        }

        await session.ensurePlaybackTime(ms: 0, isSeek: true)
        await fulfillment(of: [fatalSeen], timeout: 3)

        let countAfterFatal = await client.counts().translates
        await session.ensurePlaybackTime(ms: 10_000, isSeek: false)
        try await Task.sleep(for: .milliseconds(80))
        let countAfterFollow = await client.counts().translates
        XCTAssertEqual(countAfterFollow, countAfterFatal)

        await client.setBehavior(.normal(delayMs: 10))
        await session.retry(atMs: 0)
        await fulfillment(of: [recovered], timeout: 3)
        await session.dispose()
    }
}
