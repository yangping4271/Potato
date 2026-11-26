import FluidAudio
import Foundation

enum ASRModel {
    static let version = AsrModelVersion.v2
    static let name = "parakeet-tdt-0.6b-v2"
    static let sizeText = "约 452 MB"
    static let directory = URL.applicationSupportDirectory
        .appending(path: "Potato/Models/\(name)", directoryHint: .isDirectory)
    static var isDownloaded: Bool { AsrModels.modelsExist(at: directory, version: version) }
}

/// 复用已加载的 AsrManager；输出逐词 SRT（翻译模块据此断句）。
actor Recognizer {
    static let shared = Recognizer()
    private var manager: AsrManager?

    func unload() { manager = nil }

    private func loaded() async throws -> AsrManager {
        if let manager { return manager }
        let models = try await AsrModels.load(from: ASRModel.directory, version: ASRModel.version)
        let m = AsrManager(config: .default)
        try await m.loadModels(models)
        manager = m
        return m
    }

    func recognize(video: URL, output: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let asr = try await loaded()
        let samples = try await Self.decode(video)
        try Task.checkCancellation()

        let ticker = Task {
            for try await p in await asr.transcriptionProgressStream { progress(p) }
        }
        defer { ticker.cancel() }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(samples, decoderState: &state)
        try Task.checkCancellation()

        // 80ms 量化的词时间：start 不早于前一词 end，且每词至少 80ms。
        var prevEnd = 0.0
        var srt = ""
        for (i, w) in buildWordTimings(from: result.tokenTimings ?? []).enumerated() {
            let start = max(w.startTime, prevEnd)
            let end = max(w.endTime, start + 0.08)
            prevEnd = end
            srt += "\(i + 1)\n\(Self.stamp(start)) --> \(Self.stamp(end))\n\(w.word)\n\n"
        }
        try srt.write(to: output, atomically: true, encoding: .utf8)
    }

    private nonisolated static func decode(_ url: URL) async throws -> [Float] {
        try AudioConverter().resampleAudioFile(url)
    }

    private static func stamp(_ t: Double) -> String {
        let ms = Int((t * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}
