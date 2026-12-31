import XCTest
@testable import MangekyouCore

final class MessageTextPresentationTests: XCTestCase {
    func testPrefixingCharactersUsesGraphemeClustersAndPreservesRunStyles() {
        let family = "👩‍👩‍👧‍👦"
        let combining = "e\u{301}"
        let first = ScriptMachine.MessageTextLayer.Run(
            text: family + combining, width: 24, height: 24, ruby: nil,
            colorARGB: 0xffff_ffff, fontName: "Test", estimatedTracking: 3
        )
        let second = ScriptMachine.MessageTextLayer.Run(
            text: "BC", width: 18, height: 20, ruby: nil,
            colorARGB: 0xff00_0000, fontName: "Other"
        )
        let layer = ScriptMachine.MessageTextLayer(
            id: 7, runs: [first, second], unhandledDirectives: ["character_spacing"],
            lineBreakCandidate: nil, returnSpacing: nil, canvasBounds: [0, 0, 120, 40],
            surfaceMargins: [0, 0], x: 0, y: 0, scaleXPercent: 100, scaleYPercent: 100,
            isVisible: true, priority: 1
        )

        let prefix = layer.prefixingCharacters(2)
        XCTAssertEqual(prefix.text, family + combining)
        XCTAssertEqual(prefix.text.count, 2)
        XCTAssertEqual(prefix.runs.count, 1)
        XCTAssertEqual(prefix.runs[0].estimatedTracking, 3)
        XCTAssertEqual(prefix.unhandledDirectives, ["character_spacing"])
        XCTAssertTrue(layer.prefixingCharacters(0).text.isEmpty)
        XCTAssertEqual(layer.prefixingCharacters(99).text, layer.text)
    }

    func testPartialRubyWaitsUntilItsBaseRunIsComplete() {
        let ruby = ScriptMachine.MessageTextLayer.Ruby(
            text: "annotation", fontName: "Test", width: 8, height: 8, colorARGB: 0xffff_ffff
        )
        let run = ScriptMachine.MessageTextLayer.Run(
            text: "漢字", width: 24, height: 24, ruby: ruby,
            colorARGB: 0xffff_ffff, fontName: "Test"
        )
        let layer = ScriptMachine.MessageTextLayer(
            id: 8, runs: [run], canvasBounds: [0, 0, 80, 40], surfaceMargins: [0, 0],
            x: 0, y: 0, scaleXPercent: 100, scaleYPercent: 100, isVisible: true, priority: 1
        )

        XCTAssertNil(layer.prefixingCharacters(1).runs.first?.ruby)
        XCTAssertEqual(layer.prefixingCharacters(2).runs.first?.ruby?.text, "annotation")
    }
}
