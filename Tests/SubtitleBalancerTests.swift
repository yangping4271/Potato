import AppKit
import NaturalLanguage
import XCTest
@testable import Potato

final class SubtitleBalancerTests: XCTestCase {
    private let font = NSFont.systemFont(ofSize: 32, weight: .semibold)

    func testEnglishScreenshotSentenceBreaksAtComma() {
        let text = "/Swarm is now in preview across the desktop app and the CLI, and it has quickly become a favorite both internally and across the community."
        // 宽度满足两行各自放得下，但单行放不下。
        let broken = SubtitleBalancer.balanced(text, font: font, width: 1180)
        let lines = broken.components(separatedBy: "\n")

        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "/Swarm is now in preview across the desktop app and the CLI,")
        XCTAssertEqual(lines[1], "and it has quickly become a favorite both internally and across the community.")
    }

    func testChineseScreenshotSentenceBreaksAtCommaWithoutSplittingPreview() {
        let text = "/Swarm 现已在桌面应用和 CLI 中进入预览阶段，并迅速成为内部和社区的心头好"
        let broken = SubtitleBalancer.balanced(text, font: font, width: 760)
        let lines = broken.components(separatedBy: "\n")

        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0], "/Swarm 现已在桌面应用和 CLI 中进入预览阶段，")
        XCTAssertEqual(lines[1], "并迅速成为内部和社区的心头好")
        XCTAssertTrue(lines[0].contains("预览"), "「预览」不应被劈开")
    }

    func testChineseLongSentenceWithoutPunctuationDoesNotSplitWords() {
        let text = "这套本地视频播放器会自动识别英文语音并按当前播放进度实时翻译成流畅的中文字幕"
        let broken = SubtitleBalancer.balanced(text, font: font, width: 700)
        let lines = broken.components(separatedBy: "\n")

        XCTAssertEqual(lines.count, 2)
        let breakOffset = lines[0].count

        // 验证折行点未落在 NLTokenizer 识别出的任何词语内部。
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var splitInsideWord = false
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let start = text.distance(from: text.startIndex, to: range.lowerBound)
            let end = text.distance(from: text.startIndex, to: range.upperBound)
            if breakOffset > start && breakOffset < end {
                splitInsideWord = true
                return false
            }
            return true
        }
        XCTAssertFalse(splitInsideWord, "折行点不应劈开词语：\(broken)")
    }
}
