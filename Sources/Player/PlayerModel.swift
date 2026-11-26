import AVFoundation
import Observation

struct TranscriptRow: Identifiable {
    let id: Int
    let start: Double
    let original: String?
    let translation: String?
}

@MainActor @Observable
final class PlayerModel {
    let item: LibraryItem
    let player: AVPlayer

    private(set) var currentTime = 0.0
    private(set) var duration: Double
    private(set) var isPlaying = false
    private(set) var rate: Float = 1
    private(set) var original: [Cue] = []
    private(set) var translation: [Cue] = []
    private(set) var rows: [TranscriptRow] = []
    private(set) var currentOriginal: String?
    private(set) var currentTranslation: String?
    private(set) var currentRow: Int?
    private(set) var presentationSize: CGSize = .zero

    @ObservationIgnored private var observer: Any?

    init(item: LibraryItem) {
        self.item = item
        duration = item.duration
        player = AVPlayer(url: item.videoURL)
    }

    private var base: [Cue] { original.isEmpty ? translation : original }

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
    }

    func stop() {
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.pause()
        isPlaying = false
    }

    func reloadSubtitles() {
        func load(_ url: URL?) -> [Cue] {
            guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
            return SRT.parse(text)
        }
        original = load(item.originalURL)
        translation = load(item.translationURL)
        rows = base.map { cue in
            let zh = original.isEmpty ? nil : SRT.cue(at: (cue.start + cue.end) / 2, in: translation)?.text
            return TranscriptRow(id: cue.id, start: cue.start,
                                 original: original.isEmpty ? nil : cue.text,
                                 translation: original.isEmpty ? cue.text : zh)
        }
        tick(currentTime)
    }

    private func tick(_ t: Double) {
        currentTime = t
        isPlaying = player.timeControlStatus != .paused && (duration <= 0 || t < duration - 0.1)
        let o = SRT.cue(at: t, in: original)?.text
        let z = SRT.cue(at: t, in: translation)?.text
        let row = SRT.index(at: t, in: base)
        if o != currentOriginal { currentOriginal = o }
        if z != currentTranslation { currentTranslation = z }
        if row != currentRow { currentRow = row }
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
}
