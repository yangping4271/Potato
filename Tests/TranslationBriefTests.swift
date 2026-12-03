import XCTest
@testable import Potato

final class TranslationBriefTests: XCTestCase {
    func testSampleKeepsHeadAndTailWithinBudget() {
        let sentences = (0..<2000).map { i in "s\(i) " + Array(repeating: "w", count: 9).joined(separator: " ") }
        let sampled = TranslationBrief.sample(sentences, maxWords: 2000, headWords: 300)
        let words = sampled.map(SegmentationRules.countWords).reduce(0, +)
        XCTAssertLessThanOrEqual(words, 2000)
        XCTAssertGreaterThan(words, 1800)
        XCTAssertEqual(Array(sampled.prefix(30)), Array(sentences.prefix(30)))
        XCTAssertEqual(sampled.last, sentences.last)
        XCTAssertEqual(TranslationBrief.sample(Array(sentences.prefix(10))), Array(sentences.prefix(10)))
    }

    func testNeighborContextPrefersWholeSentencesAndFallsBackForLongOnes() {
        func batch(_ text: String) -> PreparedBatch {
            let words = text.split(separator: " ").enumerated().map { TextCue(text: String($1), start: $0 * 100, end: $0 * 100 + 90) }
            return PreparedBatch(index: 0, words: words, cueBoundariesMs: [], isWordLevelSource: true,
                                 fallbackCues: [], startMs: 0, endMs: words.count * 100)
        }
        let long = (1...40).map { "w\($0)" }.joined(separator: " ") + "."
        let batches = [batch("Alpha beta gamma delta. " + long), batch("Middle part here."),
                       batch("One two three four. " + long)]
        let ctx = TranslationPlanner.neighborContext(batches: batches, index: 1)
        XCTAssertEqual(ctx.before.split(separator: " ").count, 30)
        XCTAssertTrue(ctx.before.hasSuffix("w40."))
        XCTAssertEqual(ctx.after, "One two three four.")
        XCTAssertEqual(TranslationPlanner.neighborContext(batches: batches, index: 0).before, "")
    }

    func testParseFiltersInvalidTerms() {
        let raw = """
        ```json
        {"summary":"讲解 Claude Code","terms":[{"source":"Claude Code","target":"Claude Code","aliases":["cloud code","Claude Code"]},
        {"source":"","target":"x"},{"source":"MCP","target":""}]}
        ```
        """
        let parsed = TranslationBrief.parse(raw)
        XCTAssertEqual(parsed?.summary, "讲解 Claude Code")
        XCTAssertEqual(parsed?.terms, [.init(source: "Claude Code", target: "Claude Code", aliases: ["cloud code"])])
        XCTAssertNil(TranslationBrief.parse("not json"))
    }
}
