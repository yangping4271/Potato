import Foundation
import Synchronization
import XCTest
@testable import Potato

private actor MockLLMClient: LLMChatClient {
    enum Behavior: Sendable {
        case normal(delayMs: Int)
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
                let response = Self.fakeTranslationJSON(from: userText)
                return (response, "stop")
            }
        }
    }

    private static func fakeTranslationJSON(from userPrompt: String) -> String {
        guard let start = userPrompt.range(of: "<subtitles>"),
              let end = userPrompt.range(of: "</subtitles>")
        else { return "{\"subtitles\":[]}" }
        let jsonText = String(userPrompt[start.upperBound..<end.lowerBound])
        guard let data = jsonText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return "{\"subtitles\":[]}" }

        let rows: [[String: Any]] = dict.compactMap { key, value in
            guard let id = Int(key) else { return nil }
            return [
                "id": id,
                "optimized": value,
                "translation": "译:\(value)",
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

        // 外挂句级字幕：回退原文应不丢句、不重复。
        let fallbackTotal = planA.batches.reduce(0) { $0 + $1.fallbackCues.count }
        XCTAssertEqual(fallbackTotal, 80)

        // 词级 SRT（ASR 输出）：回退原文应已合并为句级而非逐词。
        let wordPlan = TranslationPlanner.prepare(rawSRT: makeWordLevelSRT(sentenceCount: 20))
        let wordFallbackTotal = wordPlan.batches.reduce(0) { $0 + $1.fallbackCues.count }
        XCTAssertEqual(wordFallbackTotal, 20)
    }

    func testSelectWindowBoundariesAndLookahead() {
        let batches = (0..<10).map { i in
            PreparedBatch(index: i, words: [], fallbackCues: [], startMs: i * 40_000, endMs: (i + 1) * 40_000)
        }

        // 0s，预读 75s：覆盖 batch 0 (0-40s), batch 1 (40-80s)；batch 2 起点 80s > 75s 不应包含。
        let w0 = TranslationPlanner.selectWindow(batches: batches, currentTimeMs: 0, lookaheadMs: 75_000, maxBatches: 3)
        XCTAssertEqual(w0.primaryIndex, 0)
        XCTAssertEqual(w0.windowIndices, [0, 1])

        // 10s，预读 75s (horizon=85s)：覆盖 batch 0, 1, 2。
        let w1 = TranslationPlanner.selectWindow(batches: batches, currentTimeMs: 10_000, lookaheadMs: 75_000, maxBatches: 3)
        XCTAssertEqual(w1.primaryIndex, 0)
        XCTAssertEqual(w1.windowIndices, [0, 1, 2])

        // 跳播到第 5 分钟 (300s)：batch 7 覆盖 280s~320s，horizon=375s -> [7, 8, 9]。
        let wJump = TranslationPlanner.selectWindow(batches: batches, currentTimeMs: 300_000, lookaheadMs: 75_000, maxBatches: 3)
        XCTAssertEqual(wJump.primaryIndex, 7)
        XCTAssertEqual(wJump.windowIndices, [7, 8, 9])

        // 超出末尾返回空窗口。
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
        // 确认槽位未被泄露，后续可立即获取。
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

        // 源字幕修改后，指纹不匹配应返回空缓存。
        let plan2 = TranslationPlanner.prepare(rawSRT: raw1 + "\n999\n00:50:00,000 --> 00:50:02,000\nExtra line.\n")
        XCTAssertTrue(TranslationCache.load(from: cacheURL, matching: plan2).isEmpty)
    }

    func testSeekPreemptsInFlightAndReusesCache() async throws {
        let dir = try makeTempDir()
        let raw = makeSampleSRT(sentenceCount: 100, secondsPerSentence: 6) // ~10 分钟
        let sourceSRT = dir.appending(path: "source.srt")
        let cacheURL = dir.appending(path: "translation-cache.json")
        let outputEN = dir.appending(path: "source.en.srt")
        let outputZH = dir.appending(path: "source.zh.srt")
        try raw.write(to: sourceSRT, atomically: true, encoding: .utf8)

        let plan = TranslationPlanner.prepare(rawSRT: raw)
        XCTAssertGreaterThanOrEqual(plan.totalBatches, 8)

        let client = MockLLMClient(behavior: .normal(delayMs: 250), concurrency: 2)
        let jumpTargetMs = plan.batches[plan.totalBatches - 2].startMs + 1000
        let expectedJumpBatch = plan.totalBatches - 2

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
            if case .batchCompleted(let idx, _, _, _, _) = event, idx == expectedJumpBatch {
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
        try await Task.sleep(for: .milliseconds(60))
        await session.ensurePlaybackTime(ms: jumpTargetMs, isSeek: true)

        await fulfillment(of: [jumpedDone], timeout: 5)
        try await Task.sleep(for: .milliseconds(350))

        let snapshot = await session.snapshot()
        XCTAssertNotNil(snapshot[expectedJumpBatch], "跳播目标批次应已完成")
        XCTAssertNil(snapshot[0], "被跳播抢占取消的 0 号批次不应写入缓存")

        let beforeRevisit = await client.counts()
        XCTAssertGreaterThan(beforeRevisit.cancelled, 0, "旧在途请求应被取消")

        // 回访已翻译位置：不应发起新的 API 调用。
        await session.ensurePlaybackTime(ms: jumpTargetMs, isSeek: true)
        try await Task.sleep(for: .milliseconds(80))
        let afterRevisit = await client.counts()
        XCTAssertEqual(afterRevisit.translates, beforeRevisit.translates)

        await session.dispose()

        // 切回完整翻译：应复用 translation-cache.json 中已完成的批次，仅翻译缺失批次。
        let persisted = TranslationCache.load(from: cacheURL, matching: plan)
        XCTAssertFalse(persisted.isEmpty)
        let missingCount = plan.totalBatches - persisted.count

        let fullClient = MockLLMClient(behavior: .normal(delayMs: 5), concurrency: 4)
        let dummyConfig = LLMConfig(provider: .custom, baseURL: "http://127.0.0.1", model: "mock",
                                    apiKey: "", concurrency: 4, proxy: "", thinking: .off)
        let report = try await Translator(config: dummyConfig).translate(
            sourceSRT: sourceSRT,
            outputEN: outputEN,
            outputZH: outputZH,
            title: "Test",
            contextDir: dir,
            cacheURL: cacheURL,
            clientOverride: fullClient
        ) { _, _ in }

        let fullCounts = await fullClient.counts()
        XCTAssertEqual(fullCounts.translates, missingCount, "完整翻译应仅调用缺失批次数")
        XCTAssertEqual(report.batches, plan.totalBatches)
        XCTAssertEqual(report.untranslated, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputEN.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputZH.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path), "全部完成后应清理临时缓存")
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
            case .batchCompleted(let idx, _, _, _, _) where idx == 0:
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

        // 致命错误后再次随播放推进不应继续发请求。
        let countAfterFatal = await client.counts().splits
        await session.ensurePlaybackTime(ms: 10_000, isSeek: false)
        try await Task.sleep(for: .milliseconds(80))
        let countAfterFollow = await client.counts().splits
        XCTAssertEqual(countAfterFollow, countAfterFatal)

        // 修复配置并手动 retry 后应正常恢复。
        await client.setBehavior(.normal(delayMs: 10))
        await session.retry(atMs: 0)
        await fulfillment(of: [recovered], timeout: 3)
        await session.dispose()
    }

    func testRealLongVideoE2EIfEnabled() async throws {
        guard let videoPath = ProcessInfo.processInfo.environment["POTATO_E2E_VIDEO"],
              !videoPath.isEmpty else {
            throw XCTSkip("未设置 POTATO_E2E_VIDEO，跳过真实长视频端到端测试")
        }
        let videoURL = URL(fileURLWithPath: videoPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))

        let dir = try makeTempDir()
        let sourceSRT = dir.appending(path: "source.srt")
        let cacheURL = dir.appending(path: "translation-cache.json")
        let outputEN = dir.appending(path: "source.en.srt")
        let outputZH = dir.appending(path: "source.zh.srt")

        // 1. 方案 B1：本地 ASR 识别真实 12 分钟英文视频
        let asrStart = ContinuousClock.now
        try await Recognizer.shared.recognize(video: videoURL, output: sourceSRT) { _ in }
        let asrElapsed = asrStart.duration(to: .now)
        let plan = try TranslationPlanner.prepare(from: sourceSRT)
        let wordCount = plan.batches.reduce(0) { $0 + $1.words.count }
        print("[E2E] ASR elapsed: \(asrElapsed), words: \(wordCount), batches: \(plan.totalBatches)")
        XCTAssertGreaterThan(plan.totalBatches, 6)

        // 验证未翻前 30s 处回退原文是流畅的句级而非逐词
        let beforeCompose = TranslationPlanner.compose(plan: plan, completedBatches: [:])
        let sampleOriginal = SRT.cue(at: 30, in: beforeCompose.original)
        XCTAssertNotNil(sampleOriginal)
        XCTAssertGreaterThan(sampleOriginal?.text.split(separator: " ").count ?? 0, 2)

        // 2. 在真实 12 分钟视频 ASR 产物上验证：跳播到 6:00 按需翻译 → 缓存落盘 → 切回完整补全
        let client = MockLLMClient(behavior: .normal(delayMs: 80), concurrency: 2)
        let jumpMs = 360_000
        let window = TranslationPlanner.selectWindow(batches: plan.batches, currentTimeMs: jumpMs)
        let primaryIdx = try XCTUnwrap(window.primaryIndex)
        XCTAssertGreaterThan(primaryIdx, 1)

        let primaryDone = expectation(description: "primary batch at 6:00 translated")
        let doneFlag = Mutex(false)
        let session = OnDemandTranslationSession(
            plan: plan,
            client: client,
            terminology: .load(local: nil),
            context: "Terminology hints:\n- How to stay calm when you know you'll be stressed",
            outputs: .init(cacheURL: cacheURL, outputEN: outputEN, outputZH: outputZH)
        ) { event in
            if case .batchCompleted(let idx, _, _, _, _) = event, idx == primaryIdx {
                let should = doneFlag.withLock { f -> Bool in
                    if f { return false }
                    f = true
                    return true
                }
                if should { primaryDone.fulfill() }
            }
        }

        // 先从 0:00 开始，20ms 后直接跳播到 6:00 抢占取消前面批次
        await session.ensurePlaybackTime(ms: 0, isSeek: false)
        try await Task.sleep(for: .milliseconds(20))
        await session.ensurePlaybackTime(ms: jumpMs, isSeek: true)
        await fulfillment(of: [primaryDone], timeout: 10)
        try await Task.sleep(for: .milliseconds(200))
        await session.dispose()

        let loadedCache = TranslationCache.load(from: cacheURL, matching: plan)
        XCTAssertNotNil(loadedCache[primaryIdx], "6:00 对应主批次应已落盘缓存")
        XCTAssertNil(loadedCache[0], "0:00 对应 0 号批次已被跳播取消，不应写入缓存")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputZH.path), "部分完成前不应提前写出不完整的 source.zh.srt")

        let composed = TranslationPlanner.compose(plan: plan, completedBatches: loadedCache)
        let sampleBatch = try XCTUnwrap(loadedCache[primaryIdx])
        XCTAssertFalse(sampleBatch.zh.isEmpty)
        XCTAssertNotNil(SRT.cue(at: Double(sampleBatch.zh.first!.start) / 1000 + 0.05, in: composed.translation))
        // 未翻译区间（30s）仍能正常显示回退英文字幕
        XCTAssertNotNil(SRT.cue(at: 30, in: composed.original))

        // 3. 切回完整翻译：应复用缓存仅补齐剩余批次
        let remaining = plan.totalBatches - loadedCache.count
        let fullClient = MockLLMClient(behavior: .normal(delayMs: 2), concurrency: 4)
        let dummyConfig = LLMConfig(provider: .custom, baseURL: "http://127.0.0.1", model: "mock",
                                    apiKey: "", concurrency: 4, proxy: "", thinking: .off)
        let report = try await Translator(config: dummyConfig).translate(
            sourceSRT: sourceSRT,
            outputEN: outputEN,
            outputZH: outputZH,
            title: "e2e-sample",
            contextDir: dir,
            cacheURL: cacheURL,
            clientOverride: fullClient
        ) { _, _ in }
        let fullCounts = await fullClient.counts()
        XCTAssertEqual(fullCounts.translates, remaining)
        XCTAssertEqual(report.batches, plan.totalBatches)
        XCTAssertEqual(report.untranslated, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputEN.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputZH.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheURL.path))
        print("[E2E] Passed! ASR=\(asrElapsed), batches=\(plan.totalBatches), jumped=#\(primaryIdx), cached=\(loadedCache.count), fullBackfill=\(remaining), totalCues=\(report.cueCount)")
    }
}
