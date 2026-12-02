import Foundation

struct CachedBatch: Codable, Sendable, Equatable {
    var en: [TextCue]
    var zh: [TextCue]
    var untranslated: Int
}

private struct TranslationCachePayload: Codable, Sendable {
    var version: Int
    var sourceFingerprint: String
    var batchSignature: String
    var targetLanguage: String
    var totalBatches: Int
    var batches: [String: CachedBatch]
}

enum TranslationCache {
    static let currentVersion = 1

    static func load(from url: URL, matching plan: TranslationPlan, targetLanguage: String = Terminology.language) -> [Int: CachedBatch] {
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(TranslationCachePayload.self, from: data),
              payload.version == currentVersion,
              payload.sourceFingerprint == plan.sourceFingerprint,
              payload.batchSignature == plan.batchSignature,
              payload.targetLanguage == targetLanguage,
              payload.totalBatches == plan.totalBatches
        else { return [:] }

        var result: [Int: CachedBatch] = [:]
        for (key, value) in payload.batches {
            if let index = Int(key), index >= 0, index < plan.totalBatches {
                result[index] = value
            }
        }
        return result
    }

    static func save(batches: [Int: CachedBatch], plan: TranslationPlan, to url: URL,
                     targetLanguage: String = Terminology.language) throws {
        var encodedBatches: [String: CachedBatch] = [:]
        for (index, value) in batches where index >= 0 && index < plan.totalBatches {
            encodedBatches[String(index)] = value
        }
        let payload = TranslationCachePayload(
            version: currentVersion,
            sourceFingerprint: plan.sourceFingerprint,
            batchSignature: plan.batchSignature,
            targetLanguage: targetLanguage,
            totalBatches: plan.totalBatches,
            batches: encodedBatches
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(payload)
        try data.write(to: url, options: .atomic)
    }

    static func progress(at url: URL) -> (done: Int, total: Int)? {
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(TranslationCachePayload.self, from: data),
              payload.version == currentVersion,
              payload.totalBatches > 0
        else { return nil }
        return (min(payload.batches.count, payload.totalBatches), payload.totalBatches)
    }

    static func clear(at url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
