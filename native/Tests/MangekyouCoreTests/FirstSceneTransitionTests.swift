import CoreGraphics
import Foundation
import XCTest
@testable import MangekyouCore
@testable import MangekyouMedia

final class FirstSceneTransitionTests: XCTestCase {
    private func machine(_ text: String) throws -> ScriptMachine {
        let document = try ScriptDocument(data: Data(text.utf8), relativePath: "scene-test.s")
        return try ScriptMachine(program: ScriptProgram(document), allowExperimental: true)
    }

    func testCaptureIsTakenBeforeReplacementAndNotRepeatedForPreservedScreen() throws {
        let text = "\\scp,eff\n\\c,990\n\\c,500\n\\fdi,0,1000,\"\",990,0\n\\clk,1000\n"
        var player = try machine(text)
        XCTAssertEqual(try player.runSlice(stepQuota: 100, stopAtCapture: true)?.lineNumber, 2)
        XCTAssertEqual(player.phase, .ready)
        let capture = ScriptMachine.FirstSceneCapture(source: .story, priority: 990, layers: [],
                                                       step: player.playbackStatus.steps)
        XCTAssertNil(player.firstSceneFade(for: capture))
        XCTAssertNil(try player.runSlice(stepQuota: 100, stopAtCapture: true))
        let fade = try XCTUnwrap(player.firstSceneFade(for: capture))
        XCTAssertEqual(fade.style, .overlap)
        XCTAssertEqual(fade.priority, 990)
        XCTAssertEqual(fade.duration, 1000)
        XCTAssertEqual(fade.outgoingOpacity, 255)
        var replay = try machine(text)
        try replay.run()
        XCTAssertEqual(player.playbackStatus.steps, replay.playbackStatus.steps)
        XCTAssertEqual(player.clickWaitRemaining, replay.clickWaitRemaining)
        try player.advanceClickWait(ticks: 500)
        try player.advancePlacementClock(ticks: 500)
        XCTAssertEqual(player.firstSceneFade(for: capture)?.outgoingOpacity, 128)
        try player.advanceClickWait(ticks: 500)
        try player.advancePlacementClock(ticks: 500)
        XCTAssertEqual(player.firstSceneFade(for: capture)?.outgoingOpacity, 0)
    }

    func testImplicitFadeUsesVisualClockAndResetOrCutDiscardsIt() throws {
        let text = "\\scp,eff\n\\c,990\n\\fdi,0,200,\"\",990,0\n\\clk,1\n\\i\n\\clk,1\n"
        var player = try machine(text)
        try player.run()
        let capture = ScriptMachine.FirstSceneCapture(source: .story, priority: 990, layers: [], step: 0)
        player.advanceVisualClock(ticks: 100)
        XCTAssertEqual(player.firstSceneFade(for: capture)?.outgoingOpacity, 128)
        XCTAssertEqual(player.clickWaitRemaining, 1)
        try player.advanceClickWait(ticks: 1)
        try player.run()
        XCTAssertNil(player.firstSceneFade(for: capture))
        var cut = try machine("\\scp,eff\n\\c,990\n\\fdi,0,0,\"\",990,0\n\\clk,1\n")
        try cut.run()
        XCTAssertNil(cut.firstSceneFade(for: capture))
    }

    func testFirstMarkerFractionalTickRoundTripsWithoutAdmittingOtherClocks() throws {
        var s = ScriptStorage()
        try s.declare("CursorImage", category: "gvar", type: "img")
        let id = try XCTUnwrap(s.images.keys.first)
        let sha = "8ebcf5053480aae6faf085abffa649b392304cba64da6a7f976ecf13ddd8419a"
        let source = ScriptLocation(sourceFile: "data7.pack/library/avg/window/click.b", sourceSHA256: sha,
            byteOffset: 0, byteLength: 12, rangeSHA256: sha, lineNumber: 1)
        var image = try XCTUnwrap(s.images[id])
        image.resource = source
        image.resourceName = "click.b"
        image.memberCount = 2
        image.hasExtendedContainerMetadata = true
        image.hasIndependentActionClock = true
        image.animationSpeed = 1
        image.selectNativeMotion(0, at: 0, rowFlags: [1])
        image.motionElapsedBeforeSpeedChange = 80
        image.layerClockRemainder = 0.8
        s.images[id] = image
        s.savedObjectBaseWords[id] = 0
        let data = try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: id, storage: s, repository: nil)
        let template = Data("CalVal\0\0".utf8) + Data([1,0,0,0,0,0,0,0]) + Data(repeating: 0, count: 4)
        let output = try SaveVariableArrays.encodeCalValValues(template: template, storage: s,
            newBindingKeys: [Data("cursorimage".utf8)], objectPayloads: [id:data])
        let arrays = try SaveVariableArrays.readCalVal(state: output, at: 0)
        let payload = try XCTUnwrap(arrays.summary(in: output, at: 0).imagePayloads.first)
        XCTAssertEqual(payload.nativeActionElapsed, 1)
        XCTAssertEqual(payload.nativeLayerRemainder, 1)
        let entry = ScriptStorage.SavedImageResource(location: source, resourceName: "click.b",
            width: 1, height: 1, memberCount: 2, hasExtendedContainerMetadata: true, motionCount: 2)
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedGlobalImageIdentities(arrays,
            resources: [payload.decodedOffset: entry], savedState: output), 1)
        let marker = try XCTUnwrap(restored.images.values.first)
        XCTAssertEqual(marker.actionAdvancePercent, 1)
        XCTAssertEqual(marker.selectedMember, 0)
        XCTAssertEqual(marker.layerClockRemainder, 1)
        s.images[id]?.layerClockRemainder = 0.6
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: id, storage: s, repository: nil))
        s.images[id] = image
        s.global.removeAll()
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: id, storage: s, repository: nil))
    }

    func testMaskUsesBothEndpointsAndDoesNotInvertOrMirrorTheRule() throws {
        func context() throws -> CGContext {
            try XCTUnwrap(CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
                bytesPerRow: 1280 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        }
        let field = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let rule = try context()
        rule.setFillColor(gray: 1, alpha: 1)
        rule.fill(field)
        rule.setFillColor(gray: 0, alpha: 1)
        rule.fill(CGRect(x: 0, y: 360, width: 640, height: 360))
        let mask = try FirstTransitionMask(image: XCTUnwrap(rule.makeImage()))
        let plate = try context()
        plate.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        plate.fill(field)
        let source = try XCTUnwrap(plate.makeImage())
        let dst = try context()
        let pixels = try XCTUnwrap(dst.data).assumingMemoryBound(to: UInt8.self)
        for power: Int32 in [0, 3, 7] {
            for progress in [0.0, 0.5, 1.0] {
                let overlay = try mask.applying(to: source, progress: progress, power: power)
                dst.clear(field)
                dst.draw(overlay, in: field)
                XCTAssertEqual(pixels[(80 * 1280 + 80) * 4], progress == 0 ? 255 : 0)
                XCTAssertEqual(pixels[(600 * 1280 + 80) * 4], progress == 1 ? 0 : 255)
                XCTAssertEqual(pixels[(80 * 1280 + 1000) * 4], progress == 1 ? 0 : 255)
            }
        }
    }
}
