import Foundation
import XCTest
@testable import Potato

final class SentenceSplitterTests: XCTestCase {
    private func makeWords(_ tokens: [String], wordMs: Int = 250, gapMs: Int = 50,
                           pauseAfter: [Int: Int] = [:]) -> [TextCue] {
        var out: [TextCue] = []
        var t = 0
        for (i, tok) in tokens.enumerated() {
            let start = t
            let end = start + wordMs
            out.append(TextCue(text: tok, start: start, end: end))
            t = end + (pauseAfter[i] ?? gapMs)
        }
        return out
    }

    func testPunctuatedBatchBypassesLLMSplitAndKeepsExactTimings() {
        let tokens = [
            "We", "shipped", "the", "new", "feature", "today.",
            "Users", "immediately", "loved", "how", "fast", "it", "runs.",
        ]
        let words = makeWords(tokens)
        let batch = PreparedBatch(index: 0, words: words, cueBoundariesMs: [], isWordLevelSource: true,
                                  fallbackCues: [], startMs: words.first!.start, endMs: words.last!.end)

        let (sentences, needsSplit) = SentenceSplitter.prepareSentences(for: batch)
        XCTAssertFalse(needsSplit)
        XCTAssertEqual(sentences.count, 2)
        XCTAssertEqual(sentences[0].start, words[0].start)
        XCTAssertEqual(sentences[0].end, words[5].end)
        XCTAssertEqual(sentences[1].start, words[6].start)
        XCTAssertEqual(sentences[1].end, words[12].end)
    }

    func testUnpunctuatedLongRunTriggersLLMSplitAndAlignerFallbackIsNotWordLevel() {
        let tokens = (1...60).map { "word\($0)" }
        let words = makeWords(tokens)
        let batch = PreparedBatch(index: 0, words: words, cueBoundariesMs: [], isWordLevelSource: true,
                                  fallbackCues: [], startMs: words.first!.start, endMs: words.last!.end)

        let (_, needsSplit) = SentenceSplitter.prepareSentences(for: batch)
        XCTAssertTrue(needsSplit)

        // Aligner 遇到完全不匹配的输入时，必须退回句级分段而非 60 条逐词。
        let fallback = Aligner.align(words, ["completely", "unrelated", "nonsense", "a", "b", "c", "d"])
        XCTAssertLessThan(fallback.count, 10)
        XCTAssertGreaterThan(fallback.count, 1)
    }

    func testVeryLongSentencePresplitsAtCommaWithRealPause() {
        let left = ["When", "we", "originally", "designed", "this", "streaming", "translation", "pipeline",
                    "for", "long", "form", "technical", "talks", "on", "macOS", "devices,"]
        let right = ["we", "realized", "that", "keeping", "complete", "clauses", "together", "produces",
                     "far", "more", "natural", "Chinese", "subtitles", "for", "viewers", "to", "read."]
        let tokens = left + right // 33 词 > 30 词
        let words = makeWords(tokens, wordMs: 220, gapMs: 40, pauseAfter: [left.count - 1: 420])
        let batch = PreparedBatch(index: 0, words: words, cueBoundariesMs: [], isWordLevelSource: true,
                                  fallbackCues: [], startMs: words.first!.start, endMs: words.last!.end)

        let (sentences, needsSplit) = SentenceSplitter.prepareSentences(for: batch)
        XCTAssertFalse(needsSplit)
        XCTAssertEqual(sentences.count, 2)
        XCTAssertTrue(sentences[0].text.hasSuffix("devices,"))
        XCTAssertTrue(sentences[1].text.hasPrefix("we realized"))
    }

    func testLongChineseSplitsAtCommaSnapsToPauseAndAvoidsShortFlash() {
        // 6 秒长句，中间在 3100ms 处有真实语音停顿。
        let sentence = SourceSentence(
            text: "/Swarm is now in preview across the desktop app and the CLI, and it has quickly become a favorite both internally and across the community.",
            start: 0,
            end: 6000,
            words: [],
            pausesMs: [3100],
            cueBoundariesMs: []
        )
        let zh = "/Swarm 现已在桌面应用和 CLI 中进入预览阶段，并迅速成为内部和社区的心头好。"
        let screens = SentenceSplitter.splitChineseForDisplay(zh, sentence: sentence)

        XCTAssertEqual(screens.count, 2)
        XCTAssertEqual(screens[0].text, "/Swarm 现已在桌面应用和 CLI 中进入预览阶段")
        XCTAssertEqual(screens[1].text, "并迅速成为内部和社区的心头好")
        XCTAssertEqual(screens[0].start, 0)
        XCTAssertEqual(screens[0].end, 3100, "切点应吸附到附近的 3100ms 真实停顿")
        XCTAssertEqual(screens[1].start, 3100)
        XCTAssertEqual(screens[1].end, 6000)

        // 若同一句总时长只有 2.0 秒，拆分会造成 <1.2s 闪屏，应保持单屏不强拆。
        let shortSentence = SourceSentence(text: sentence.text, start: 0, end: 2000, words: [], pausesMs: [1000], cueBoundariesMs: [])
        let unsplit = SentenceSplitter.splitChineseForDisplay(zh, sentence: shortSentence)
        XCTAssertEqual(unsplit.count, 1)
    }

    func testLongEnglishSplitsInSyncWithChineseScreensAtComma() {
        let english = "First up, since introducing Gemini 4 Argon last episode, we expanded the Gemini 4 family with three new models built for different parts of your workflow"
        let words = makeWords(english.split(separator: " ").map(String.init), wordMs: 220, gapMs: 40)
        let sentence = SourceSentence(
            text: english,
            start: words.first!.start,
            end: words.last!.end,
            words: words,
            pausesMs: [],
            cueBoundariesMs: []
        )
        let mid = (sentence.start + sentence.end) / 2
        let zhScreens = [
            TextCue(text: "首先，自上期推出 Gemini 4 Argon 以来，我们扩展了 Gemini 4 系列", start: sentence.start, end: mid),
            TextCue(text: "新增了三款针对工作流不同环节打造的模型", start: mid, end: sentence.end),
        ]

        let enScreens = SentenceSplitter.splitEnglishForDisplay(english, sentence: sentence, zhScreens: zhScreens)
        XCTAssertEqual(enScreens.count, 2)
        XCTAssertEqual(enScreens[0].start, sentence.start)
        XCTAssertEqual(enScreens[0].end, mid)
        XCTAssertEqual(enScreens[1].start, mid)
        XCTAssertEqual(enScreens[1].end, sentence.end)
        XCTAssertEqual(enScreens[0].text, "First up, since introducing Gemini 4 Argon last episode")
        XCTAssertEqual(enScreens[1].text, "we expanded the Gemini 4 family with three new models built for different parts of your workflow")
    }

    func testLongEnglishWithLongWordsSplitsAndChineseDoesNotSplitAtEnumerationComma() {
        let english = "And because product managers, scientists, designers, and other knowledge workers are using the same capabilities alongside engineers"
        let words = makeWords(english.split(separator: " ").map(String.init), wordMs: 220, gapMs: 40)
        let sentence = SourceSentence(
            text: english,
            start: words.first!.start,
            end: words.last!.end,
            words: words,
            pausesMs: [],
            cueBoundariesMs: []
        )
        // 中文只有顿号 `、` 没有逗号，不应在顿号中间劈屏把并列名词切开。
        let zh = "由于产品经理、科研人员、设计师和其他知识工作者正与工程师一起使用相同能力"
        let zhScreens = SentenceSplitter.splitChineseForDisplay(zh, sentence: sentence)
        XCTAssertEqual(zhScreens.count, 1, "并列顿号不应触发时间轴切屏")

        // 英文虽只有 17 词，但长达 128 字符，应自动拆分为 2 屏避免 3 行压屏。
        let enScreens = SentenceSplitter.splitEnglishForDisplay(english, sentence: sentence, zhScreens: zhScreens)
        XCTAssertEqual(enScreens.count, 2)
        XCTAssertLessThanOrEqual(enScreens[0].text.count, 85)
        XCTAssertLessThanOrEqual(enScreens[1].text.count, 85)
    }

    func testExtendIntoSilenceRespectsNextCueAndBatchEnd() {
        // 第 1 条 15 字仅 1000ms（需要 ~1667ms），与第 2 条间隔 350ms -> 应只延长 350ms 不覆盖第 2 条。
        // 第 2 条 15 字仅 1000ms，距批尾 900ms -> 最多只借 500ms（到 2850ms）。
        let cues = [
            TextCue(text: "这是一条需要稍微延长一点的字幕", start: 0, end: 1000),
            TextCue(text: "这是第二条需要稍微延长一点的字幕", start: 1350, end: 2350),
        ]
        let extended = SentenceSplitter.extendIntoSilence(cues, batchEndMs: 3250)
        XCTAssertEqual(extended.count, 2)
        XCTAssertEqual(extended[0].end, 1350)
        XCTAssertEqual(extended[1].end, 2850)
    }

    @MainActor
    func testNavigationFollowsChineseTrackInTranslationOnlyMode() {
        let en = [Cue(id: 0, start: 0, end: 6, text: "Long English sentence.")]
        let zh = [
            Cue(id: 0, start: 0, end: 3, text: "中文第一屏"),
            Cue(id: 1, start: 3, end: 6, text: "中文第二屏"),
        ]
        XCTAssertEqual(PlayerModel.navigationCues(mode: .translation, original: en, translation: zh), zh)
        XCTAssertEqual(PlayerModel.navigationCues(mode: .bilingual, original: en, translation: zh), en)
        XCTAssertEqual(PlayerModel.navigationCues(mode: .original, original: en, translation: zh), en)
    }
}
