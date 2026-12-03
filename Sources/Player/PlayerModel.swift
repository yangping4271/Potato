import AVFoundation
import Observation

@MainActor @Observable
final class PlayerModel {
    enum OnDemandState: Equatable {
        case idle
        case following(done: Int, total: Int, inFlight: [Int], primary: Int?)
        case paused(done: Int, total: Int)
        case needsProvider
        case failed(String)
        case completed
    }

    let item: LibraryItem
    let player: AVPlayer

    private(set) var currentTime = 0.0
    private(set) var duration: Double
    private(set) var isPlaying = false
    private(set) var rate: Float = 1
    private(set) var original: [Cue] = []
    private(set) var translation: [Cue] = []
    private(set) var currentOriginal: String?
    private(set) var currentTranslation: String?
    private(set) var presentationSize: CGSize = .zero
    private(set) var onDemandState: OnDemandState = .idle
    private(set) var cachedProgress: (done: Int, total: Int)?
    private(set) var lastOnDemandError: String?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let pipeline: SubtitlePipeline
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var translationPlan: TranslationPlan?
    @ObservationIgnored private var completedBatches: [Int: CachedBatch] = [:]
    @ObservationIgnored private var session: OnDemandTranslationSession?
    @ObservationIgnored private var activeSessionID: UUID?
    @ObservationIgnored private var lastFollowSyncTime = -Double.infinity
    @ObservationIgnored private var pendingOnDemandAfterASR = false
    @ObservationIgnored private var didSavePartialCache = false

    init(item: LibraryItem, library: Library, pipeline: SubtitlePipeline) {
        self.item = item
        self.library = library
        self.pipeline = pipeline
        duration = item.duration
        player = AVPlayer(url: item.videoURL)
    }

    /// 导航基准轨道：仅译文模式下按中文轨跳转，其他模式按英文轨（无英文时退回中文轨）。
    static func navigationCues(mode: SubtitleMode, original: [Cue], translation: [Cue]) -> [Cue] {
        if mode == .translation, !translation.isEmpty { return translation }
        return original.isEmpty ? translation : original
    }

    private var base: [Cue] {
        let mode = UserDefaults.standard.string(forKey: AppSettings.Key.subtitleMode)
            .flatMap(SubtitleMode.init(rawValue:)) ?? .bilingual
        return Self.navigationCues(mode: mode, original: original, translation: translation)
    }

    var isOnDemandFollowing: Bool {
        if case .following = onDemandState { return true }
        return false
    }

    var hasFullTranslation: Bool {
        item.translationURL != nil
    }

    /// 当前播放位置正处于待翻译的主批次中且尚未出译文（且当前帧有对白），用于界面轻量提示。
    var isCurrentSegmentTranslating: Bool {
        guard currentOriginal != nil, currentTranslation == nil else { return false }
        guard case .following(_, _, let inFlight, let primary) = onDemandState,
              let primary, inFlight.contains(primary) else { return false }
        return true
    }

    func start() {
        reloadSubtitles()
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        Task {
            if let asset = player.currentItem?.asset {
                if let d = try? await asset.load(.duration).seconds, d.isFinite { duration = d }
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let size = try? await track.load(.naturalSize),
                   let transform = try? await track.load(.preferredTransform) {
                    let display = size.applying(transform)
                    presentationSize = CGSize(width: abs(display.width), height: abs(display.height))
                }
            }
        }
        play()
        handleAutoStartIfNeeded()
    }

    func stop() {
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.pause()
        isPlaying = false
        pendingOnDemandAfterASR = false
        disposeSession()
        if didSavePartialCache {
            didSavePartialCache = false
            library.revision += 1
        }
    }

    func reloadSubtitles() {
        let fm = FileManager.default
        if let transURL = item.translationURL {
            disposeSession()
            pendingOnDemandAfterASR = false
            translationPlan = nil
            completedBatches = [:]
            cachedProgress = nil
            lastOnDemandError = nil
            original = Self.loadCues(item.originalURL)
            translation = Self.loadCues(transURL)
            onDemandState = .completed
            tick(currentTime)
            return
        }

        if fm.fileExists(atPath: item.sourceSRT.path),
           let plan = try? TranslationPlanner.prepare(from: item.sourceSRT) {
            let planChanged = translationPlan?.sourceFingerprint != plan.sourceFingerprint
            if planChanged {
                disposeSession()
                completedBatches = [:]
            }
            translationPlan = plan
            let diskCached = TranslationCache.load(from: item.translationCacheURL, matching: plan)
            if completedBatches.isEmpty || diskCached.count > completedBatches.count {
                completedBatches = diskCached
            } else {
                for (k, v) in diskCached where completedBatches[k] == nil {
                    completedBatches[k] = v
                }
            }

            let composed = TranslationPlanner.compose(plan: plan, completedBatches: completedBatches)
            original = composed.original
            translation = composed.translation
            cachedProgress = completedBatches.isEmpty ? nil : (completedBatches.count, plan.totalBatches)

            if session == nil {
                if !completedBatches.isEmpty, plan.totalBatches > 0 {
                    onDemandState = .paused(done: completedBatches.count, total: plan.totalBatches)
                } else if case .completed = onDemandState {
                    onDemandState = .idle
                }
            }

            tick(currentTime)

            if pendingOnDemandAfterASR, !pipeline.isBusy(item.id) {
                pendingOnDemandAfterASR = false
                startOnDemandFollow(explicit: false)
            }
            return
        }

        // 无任何字幕（或刚被删除）
        disposeSession()
        translationPlan = nil
        completedBatches = [:]
        cachedProgress = nil
        original = []
        translation = []
        if !pipeline.isBusy(item.id) { onDemandState = .idle }
        tick(currentTime)
    }

    // MARK: 按需翻译控制

    func startOnDemandFollow(explicit: Bool) {
        if hasFullTranslation {
            onDemandState = .completed
            return
        }

        let fm = FileManager.default
        if !fm.fileExists(atPath: item.sourceSRT.path) {
            guard explicit || ModelStore.shared.state == .ready else { return }
            pendingOnDemandAfterASR = true
            if !pipeline.isBusy(item.id) {
                pipeline.requestRecognition(item)
            }
            return
        }

        if pipeline.isBusy(item.id) {
            pendingOnDemandAfterASR = true
            return
        }

        if translationPlan == nil {
            reloadSubtitles()
        }
        guard let plan = translationPlan, plan.totalBatches > 0 else { return }

        let config = AppSettings.llmConfig
        guard config.isConfigured, let client = try? LLMClient(config) else {
            if explicit { onDemandState = .needsProvider }
            return
        }

        disposeSession()
        lastOnDemandError = nil
        let sessionID = UUID()
        activeSessionID = sessionID

        let outputs = OnDemandTranslationSession.Outputs(
            cacheURL: item.translationCacheURL,
            outputEN: item.sourceEN,
            outputZH: item.sourceZH
        )
        let newSession = OnDemandTranslationSession(
            plan: plan,
            client: client,
            terminology: .load(local: item.folder.appending(path: "terminology.txt")),
            context: Translator.context(title: item.title, dir: item.folder),
            enhancement: AppSettings.enhancedTranslation
                ? .init(briefURL: item.translationBriefURL, title: item.title) : nil,
            initialCompleted: completedBatches,
            outputs: outputs
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleSessionEvent(event, sessionID: sessionID)
            }
        }
        session = newSession
        onDemandState = .following(done: completedBatches.count, total: plan.totalBatches, inFlight: [], primary: nil)
        lastFollowSyncTime = currentTime
        let ms = Int((currentTime * 1000).rounded())
        Task { await newSession.ensurePlaybackTime(ms: ms, isSeek: true) }
    }

    func pauseOnDemandFollow() {
        pendingOnDemandAfterASR = false
        disposeSession()
        lastOnDemandError = nil
        if let plan = translationPlan, !completedBatches.isEmpty {
            onDemandState = .paused(done: completedBatches.count, total: plan.totalBatches)
        } else {
            onDemandState = .idle
        }
        if didSavePartialCache {
            didSavePartialCache = false
            library.revision += 1
        }
    }

    func retryOnDemand() {
        if let session {
            lastOnDemandError = nil
            let ms = Int((currentTime * 1000).rounded())
            Task { await session.retry(atMs: ms) }
        } else {
            startOnDemandFollow(explicit: true)
        }
    }

    func setTranslationTrigger(_ trigger: TranslationTrigger) {
        AppSettings.translationTrigger = trigger
        guard trigger == .autoOnPlay, !hasFullTranslation, !isOnDemandFollowing else { return }
        handleAutoStartIfNeeded()
    }

    func retranslate() {
        pendingOnDemandAfterASR = false
        disposeSession()
        lastOnDemandError = nil
        let fm = FileManager.default
        for url in [item.sourceEN, item.sourceZH, item.translationCacheURL, item.translationBriefURL] {
            try? fm.removeItem(at: url)
        }
        completedBatches = [:]
        cachedProgress = nil
        onDemandState = .idle
        library.revision += 1
        reloadSubtitles()
        startOnDemandFollow(explicit: true)
    }

    // MARK: 播放控制

    private func tick(_ t: Double) {
        currentTime = t
        isPlaying = player.timeControlStatus != .paused && (duration <= 0 || t < duration - 0.1)
        let o = SRT.cue(at: t, in: original)?.text
        let z = SRT.cue(at: t, in: translation)?.text
        if o != currentOriginal { currentOriginal = o }
        if z != currentTranslation { currentTranslation = z }

        if let session, abs(t - lastFollowSyncTime) >= 1.0 {
            lastFollowSyncTime = t
            let ms = Int((t * 1000).rounded())
            Task { await session.ensurePlaybackTime(ms: ms, isSeek: false) }
        }
    }

    func play() {
        if duration > 0, currentTime >= duration - 0.2 { seek(to: 0) }
        player.rate = rate
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func seek(to t: Double) {
        let target = min(max(0, t), duration)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        tick(target)
        if let session {
            lastFollowSyncTime = target
            let ms = Int((target * 1000).rounded())
            Task { await session.ensurePlaybackTime(ms: ms, isSeek: true) }
        }
    }

    func skip(by delta: Double) { seek(to: currentTime + delta) }

    func setRate(_ r: Float) {
        rate = r
        if isPlaying { player.rate = r }
    }

    func applyVolume(_ value: Double, muted: Bool) {
        player.volume = muted ? 0 : Float(value)
    }

    func previousCue() {
        if let c = base.last(where: { $0.start < currentTime - 0.5 }) { seek(to: c.start) } else { seek(to: 0) }
    }

    func nextCue() {
        if let c = base.first(where: { $0.start > currentTime + 0.05 }) { seek(to: c.start) }
    }

    // MARK: 内部辅助

    private func handleAutoStartIfNeeded() {
        guard AppSettings.translationTrigger == .autoOnPlay, !hasFullTranslation, !pipeline.isBusy(item.id) else { return }
        let hasSource = FileManager.default.fileExists(atPath: item.sourceSRT.path)

        if hasSource {
            guard AppSettings.llmConfig.isConfigured else { return }
            startOnDemandFollow(explicit: false)
        } else {
            // 无字幕视频仅在本地 ASR 模型已就绪时静默开始识别，完成后自动进入按需翻译。
            guard ModelStore.shared.state == .ready else { return }
            pendingOnDemandAfterASR = true
            pipeline.enqueueRecognition(item)
        }
    }

    private func handleSessionEvent(_ event: OnDemandTranslationSession.Event, sessionID: UUID) {
        guard activeSessionID == sessionID else { return }
        switch event {
        case .windowUpdated(let done, let total, let inFlight, let primary):
            onDemandState = .following(done: done, total: total, inFlight: inFlight, primary: primary)
        case .batchUpdated(_, let displayBatches, let completedCount, let inFlight, let primary, let isComplete):
            let previousCompleted = completedBatches.count
            if completedCount > previousCompleted {
                didSavePartialCache = true
            }
            completedBatches = displayBatches.filter { $0.value.untranslated == 0 }
            lastOnDemandError = nil
            if isComplete {
                disposeSession()
                didSavePartialCache = false
                onDemandState = .completed
                cachedProgress = nil
                library.revision += 1
                reloadSubtitles()
            } else if let plan = translationPlan {
                let composed = TranslationPlanner.compose(plan: plan, completedBatches: displayBatches)
                original = composed.original
                translation = composed.translation
                cachedProgress = completedCount > 0 ? (completedCount, plan.totalBatches) : nil
                onDemandState = .following(done: completedCount, total: plan.totalBatches, inFlight: inFlight, primary: primary)
                tick(currentTime)
            }
        case .failed(let message, let isFatal, let inFlight):
            lastOnDemandError = message
            if isFatal {
                disposeSession()
                if message == LLMError.notConfigured.errorDescription {
                    onDemandState = .needsProvider
                } else {
                    onDemandState = .failed(message)
                }
            } else if let plan = translationPlan {
                if inFlight.isEmpty {
                    onDemandState = .failed(message)
                } else {
                    onDemandState = .following(done: completedBatches.count, total: plan.totalBatches, inFlight: inFlight, primary: nil)
                }
            }
        }
    }

    private func disposeSession() {
        activeSessionID = nil
        if let existing = session {
            session = nil
            Task { await existing.dispose() }
        }
    }

    private static func loadCues(_ url: URL?) -> [Cue] {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return SRT.parse(text)
    }
}
