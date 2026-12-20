import XCTest
import Foundation
@testable import MangekyouCore

final class ScriptTests: XCTestCase {
    func testUninitializedResultRegistersReadAsFixedWidthDefaults() throws {
        let storage = ScriptStorage()
        for index: Int32 in [0, 15] {
            XCTAssertEqual(try storage.readIndexed("ResultInt", index), .integer(0))
            XCTAssertEqual(try storage.readIndexed("ResultStr", index), .string(""))
        }
        XCTAssertThrowsError(try storage.readIndexed("ResultInt", 16))
        XCTAssertThrowsError(try storage.readIndexed("ResultStr", -1))
        XCTAssertThrowsError(try storage.readIndexed("Uninitialized", 0))
    }

    func testLegacyFontResetSwapsPreviousSlotAndIgnoresInvalidSlots() throws {
        let output = try ScriptStorage.MessageObject.parseOutput(
            "[f,2][f,5][f,9][f][f][f,-1][f]", legacyJapanese: true)
        var fonts = ScriptStorage.MessageObject.FontSelection(legacyJapanese: true)
        let slots = output.compactMap { operation -> Int32? in
            guard case .directive("f", let operands) = operation else { return nil }
            fonts.select(operands)
            return fonts.slot
        }
        XCTAssertEqual(slots, [2, 5, 5, 2, 5, 5, 2])
        XCTAssertThrowsError(try ScriptStorage.MessageObject.parseOutput("[f]"))
    }

    func testLegacyCenteredTextRetainsLiteralOperandAndRestoresRevealSpeed() throws {
        let raw = "[spd,0][pc,甲乙][spd]丙"
        let parsed = try ScriptStorage.MessageObject.parseOutput(raw, legacyJapanese: true)
        var message = ScriptStorage.MessageObject()
        message.usesLegacyJapaneseOutput = true
        message.enqueueOutput(raw, parsed: parsed)
        XCTAssertEqual(try message.legacyRevealTicks(defaultSpeed: 10), 20)
        try message.commitOutput()
        XCTAssertTrue(message.committedOutput.contains(.centeredText("甲乙")))
        XCTAssertNil(message.legacyRevealSpeed)
        XCTAssertEqual(message.primaryTextWriteCandidate()?.displayed, raw)
        XCTAssertEqual(try ScriptStorage.MessageObject.parseOutput("[pc,65]"), [.text("A")])
    }

    func testStandaloneVideoClockCandidateWrapsAtLoopBoundary() throws {
        var times = [Int32](repeating: 0, count: 256)
        let auxiliary = [Int32](repeating: 0, count: 256)
        times[1] = 42
        for _ in 0..<7 {
            let next = try XCTUnwrap(StandaloneVideoClockCandidate.advance(times: times, auxiliary: auxiliary,
                                                                          delta: 50, duration: 3600))
            times = next.times
        }
        XCTAssertEqual(Float(bitPattern: UInt32(bitPattern: times[0])), 350)
        XCTAssertEqual(times[1], 42)
        times[0] = Int32(bitPattern: Float(3590).bitPattern)
        let wrapped = try XCTUnwrap(StandaloneVideoClockCandidate.advance(times: times, auxiliary: auxiliary,
                                                                          delta: 10, duration: 3600))
        XCTAssertEqual(Float(bitPattern: UInt32(bitPattern: wrapped.times[0])), 0)
        let overshoot = try XCTUnwrap(StandaloneVideoClockCandidate.advance(times: times, auxiliary: auxiliary,
                                                                            delta: 25, duration: 3600))
        XCTAssertEqual(Float(bitPattern: UInt32(bitPattern: overshoot.times[0])), 15)
        var delayed = auxiliary
        delayed[0] = 1
        XCTAssertNil(StandaloneVideoClockCandidate.advance(times: times, auxiliary: delayed, delta: 1, duration: 3600))
    }

    func testStandaloneTheoraDurationAllowsOneInterleavedVorbisStream() throws {
        func littleEndian<T: FixedWidthInteger>(_ value: T) -> Data {
            var value = value.littleEndian
            return withUnsafeBytes(of: &value) { Data($0) }
        }
        func page(serial: UInt32, sequence: UInt32, flags: UInt8, granule: UInt64,
                  packets: [Data]) -> Data {
            var bytes = Data("OggS".utf8)
            bytes.append(0)
            bytes.append(flags)
            bytes.append(littleEndian(granule))
            bytes.append(littleEndian(serial))
            bytes.append(littleEndian(sequence))
            bytes.append(contentsOf: repeatElement(UInt8(0), count: 4))
            bytes.append(UInt8(packets.count))
            bytes.append(contentsOf: packets.map { UInt8($0.count) })
            for packet in packets { bytes.append(packet) }
            return bytes
        }

        var identification = Data(repeating: 0, count: 42)
        identification.replaceSubrange(0..<7, with: Data([0x80] + Array("theora".utf8)))
        identification.replaceSubrange(7..<10, with: [3, 2, 1])
        identification.replaceSubrange(14..<17, with: [0, 5, 0])
        identification.replaceSubrange(17..<20, with: [0, 2, 0xd0])
        identification.replaceSubrange(22..<26, with: [0, 0, 0, 30])
        identification.replaceSubrange(26..<30, with: [0, 0, 0, 1])

        let vorbisID = Data([0x01] + Array("vorbis".utf8) + Array(repeating: 0, count: 23))
        var ogg = page(serial: 0x12345678, sequence: 0, flags: 0x02, granule: 0,
                       packets: [identification])
        ogg.append(page(serial: 0x87654321, sequence: 0, flags: 0x06, granule: 0,
                        packets: [vorbisID]))
        ogg.append(page(serial: 0x12345678, sequence: 1, flags: 0, granule: 0,
                        packets: [Data([0x81])]))
        ogg.append(page(serial: 0x12345678, sequence: 2, flags: 0, granule: 0,
                        packets: [Data([0x82])]))
        ogg.append(page(serial: 0x12345678, sequence: 3, flags: 0x04, granule: 30,
                        packets: Array(repeating: Data([0x00]), count: 30)))

        let dimensions = try ScriptMovieHeader.theoraDimensions(ogg)
        XCTAssertEqual(dimensions.0, 1280)
        XCTAssertEqual(dimensions.1, 720)
        XCTAssertEqual(try ScriptMovieHeader.standaloneTheoraDuration(ogg), 1_000)
    }

    func testCameraFilterAndPriorityUseBoundCameraWithoutLocalInitFlag() throws {
        XCTAssertEqual((0...20).map { ScriptStorage.title03CameraEasingMode(rawMode: Int32($0)) },
                       [0, 1, 1, 2, 7, 1, 1, 3, 8, 1, 1, 1, 12, 13, 14, 4, 9, 5, 10, 6, 11])
        XCTAssertEqual(ScriptStorage.title03CameraEasingMode(rawMode: -1), 1)
        XCTAssertEqual(ScriptStorage.title03CameraEasingMode(rawMode: 21), 1)
        let targetComponents = try ScriptStorage.title03CameraTargetComponents(
            operands: [12, -8, 3, 0, 50, 200, -90, 180, 360])
        XCTAssertEqual(targetComponents.count, 9)
        XCTAssertEqual(targetComponents[0], 12)
        XCTAssertEqual(targetComponents[1], -8)
        XCTAssertEqual(targetComponents[2], -3)
        XCTAssertEqual(targetComponents[3], 0.01, accuracy: 0.000001)
        XCTAssertEqual(targetComponents[4], 0.5)
        XCTAssertEqual(targetComponents[5], 2)
        XCTAssertEqual(targetComponents[6], -0.25)
        XCTAssertEqual(targetComponents[7], 0.5)
        XCTAssertEqual(targetComponents[8], 1)
        var matrixState = ScriptStorage.CameraEasingState()
        let identityBuffers = try matrixState.serializedMatrixBufferCandidate()
        XCTAssertEqual(identityBuffers.count, 128)
        matrixState.current[0] = 12
        matrixState.current[1] = -8
        matrixState.current[2] = 3
        let translatedBuffers = try matrixState.serializedMatrixBufferCandidate()
        func matrixFloat(_ data: Data, _ index: Int) -> Float {
            Float(bitPattern: UInt32(littleEndian: data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
            }))
        }
        XCTAssertEqual(matrixFloat(translatedBuffers, 12), -12)
        XCTAssertEqual(matrixFloat(translatedBuffers, 13), 8)
        XCTAssertEqual(matrixFloat(translatedBuffers, 14), -3)
        XCTAssertEqual(matrixFloat(translatedBuffers, 28), 12)
        XCTAssertEqual(matrixFloat(translatedBuffers, 29), -8)
        XCTAssertEqual(matrixFloat(translatedBuffers, 30), 3)
        matrixState.current[3] = 1.25
        XCTAssertThrowsError(try matrixState.serializedMatrixBufferCandidate())
        XCTAssertEqual(ScriptStorage.title03CameraEasingStrength(rawStrength: -1), 0)
        XCTAssertEqual(ScriptStorage.title03CameraEasingStrength(rawStrength: 50), 0.5)
        XCTAssertEqual(ScriptStorage.title03CameraEasingStrength(rawStrength: 300), 2)
        let generator = try ScriptStorage.GeneratorRequest.title03Candidate(index: 7,
            arguments: [13, -2, 99, 180, 90, 360, 2, 1])
        XCTAssertEqual(generator.index, 3)
        XCTAssertEqual(generator.arguments[0], 0)
        XCTAssertEqual(generator.arguments[6], 2)
        XCTAssertEqual(generator.arguments[7], 1)
        XCTAssertEqual(generator.nativeDuration, 1)
        XCTAssertEqual(generator.nativeScaledValues[0], 0.5)
        XCTAssertEqual(generator.nativeScaledValues[1], 0.25)
        XCTAssertEqual(generator.nativeScaledValues[2], 1)
        XCTAssertTrue(generator.active)
        XCTAssertEqual(generator.currentTime, 1)
        let cameraGenerator = try ScriptStorage.GeneratorRequest.title03Candidate(index: 1,
            arguments: [0, 0, 12, 0, 0, 0, 0, 2], activeOperand: 0)
        XCTAssertFalse(cameraGenerator.active)
        let activeCameraGenerator = try ScriptStorage.GeneratorRequest.title03Candidate(index: 1,
            arguments: [0, 0, 12, 0, 0, 0, 0, 2], activeOperand: 1)
        XCTAssertTrue(activeCameraGenerator.active)
        var linearEasing = ScriptStorage.CameraEasingState()
        let initialComponents = ScriptStorage.CameraEasingState.initialComponents
        let target = [10, 20, 30, 2, 2, 2, 1, 1, 1].map(Float.init)
        try linearEasing.setRequest(duration: 10, selector: 1, strength: 1, target: target)
        XCTAssertEqual(linearEasing.current, initialComponents)
        XCTAssertEqual(linearEasing.start, initialComponents)
        linearEasing.advance(ticks: 5)
        XCTAssertEqual(linearEasing.current[0], 5, accuracy: 0.000001)
        XCTAssertEqual(linearEasing.current[3], 1.5, accuracy: 0.000001)
        linearEasing.advance(ticks: 20)
        XCTAssertEqual(linearEasing.elapsed, 10)
        XCTAssertEqual(linearEasing.current, target)
        let easingRecord = try linearEasing.serializedRecord()
        XCTAssertEqual(easingRecord.count, 125)
        func easingWord(_ offset: Int) -> UInt32 {
            easingRecord.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        XCTAssertEqual(easingWord(0), 2)
        XCTAssertEqual(easingWord(4), 10)
        XCTAssertEqual(easingWord(8), 10)
        XCTAssertEqual(easingRecord[12], 1)
        XCTAssertEqual(easingWord(13), Float(1).bitPattern)
        XCTAssertEqual(easingWord(17), Float(10).bitPattern)
        XCTAssertEqual(easingWord(53), Float(0).bitPattern)
        XCTAssertEqual(easingWord(89), Float(10).bitPattern)

        var heldEasing = ScriptStorage.CameraEasingState()
        try heldEasing.setRequest(duration: 2, selector: 0, strength: 1, target: target)
        heldEasing.advance(ticks: 1)
        XCTAssertEqual(heldEasing.current, initialComponents)
        heldEasing.advance(ticks: 1)
        XCTAssertEqual(heldEasing.current, target)

        var unsupportedEasing = ScriptStorage.CameraEasingState()
        try unsupportedEasing.setRequest(duration: 2, selector: 2, strength: 1, target: target)
        unsupportedEasing.advance(ticks: 1)
        XCTAssertFalse(unsupportedEasing.currentIsKnown)
        unsupportedEasing.advance(ticks: 1)
        XCTAssertTrue(unsupportedEasing.currentIsKnown)
        XCTAssertEqual(unsupportedEasing.current, target)
        unsupportedEasing.advance(ticks: 1)
        XCTAssertTrue(unsupportedEasing.currentIsKnown)
        XCTAssertEqual(unsupportedEasing.current, target)

        var recoveredEasing = ScriptStorage.CameraEasingState()
        try recoveredEasing.setRequest(duration: 2, selector: 2, strength: 1, target: target)
        recoveredEasing.advance(ticks: 1)
        XCTAssertFalse(recoveredEasing.currentIsKnown)
        let recoveredTarget = [40, 30, 20, 1, 1, 1, 0, 0, 0].map(Float.init)
        try recoveredEasing.setRequest(duration: 3, selector: 1, strength: 1, target: recoveredTarget)
        recoveredEasing.advance(ticks: 1)
        XCTAssertFalse(recoveredEasing.currentIsKnown)
        recoveredEasing.advance(ticks: 3)
        XCTAssertTrue(recoveredEasing.currentIsKnown)
        XCTAssertEqual(recoveredEasing.current, recoveredTarget)

        let cameraDefaults = ScriptStorage()
        XCTAssertEqual(cameraDefaults.cameraMotion?.mode, 1)
        XCTAssertEqual(cameraDefaults.cameraMotion?.strength, 100)
        XCTAssertEqual(cameraDefaults.cameraPriorities?.lower, -2000)
        XCTAssertEqual(cameraDefaults.cameraPriorities?.upper, 999)
        XCTAssertEqual(cameraDefaults.cameraBlendMode, 0)
        XCTAssertEqual(cameraDefaults.cameraTextureFilter, 0)

        let filterMachine = try run(#"""
        \scp,camex
        \g2,"filter-name",1
        \wait,1
        """#)
        XCTAssertEqual(filterMachine.phase, .waiting)
        XCTAssertNil(filterMachine.stopReason)

        let priorityMachine = try run("\\scp,camex\n\\pri,10,20\n\\wait,1")
        XCTAssertEqual(priorityMachine.phase, .waiting)
        XCTAssertNil(priorityMachine.stopReason)

        let motionMachine = try run("\\scp,camex\n\\mm,1,50\n\\wait,1")
        XCTAssertEqual(motionMachine.phase, .waiting)
        XCTAssertNil(motionMachine.stopReason)

        let colorMachine = try run("\\scp,camex\n\\col,255,16777215,10,0\n\\wait,1")
        XCTAssertEqual(colorMachine.phase, .waiting)
        XCTAssertNil(colorMachine.stopReason)

        let placementMachine = try run("\\scp,camex\n\\p,0,0,0,100,100,100,0,0,0,0,not_a_third_p_operand\n\\wait,1")
        XCTAssertEqual(placementMachine.phase, .waiting)
        XCTAssertNil(placementMachine.stopReason)

        let generatorMachine = try run("\\scp,camex\n\\g,0,0,0,100,100,100,0,0,0,0\n\\wait,1")
        XCTAssertEqual(generatorMachine.phase, .waiting)
        XCTAssertNil(generatorMachine.stopReason)
    }

    func testTitle03CameraColorUsesAlphaRGBAndElapsedDuration() throws {
        var color = ScriptStorage.CameraColorState()
        color.setRequest(alpha: 300, rgb: 0x00ff_ffff, duration: 4)
        XCTAssertEqual(color.startRGB, 0)
        XCTAssertEqual(color.targetRGB, 0x00ff_ffff)
        XCTAssertEqual(color.targetAlpha, 255)
        XCTAssertEqual(color.elapsed, 0)

        color.advance(ticks: 2)
        XCTAssertEqual(color.currentRGB, 0x007f_7f7f)
        XCTAssertEqual(color.currentAlpha, 127)
        let record = color.serializedRecord()
        XCTAssertEqual(record.count, 28)
        let restored = try ScriptStorage.CameraColorState.restored(from: record)
        XCTAssertEqual(restored, color)

        color.advance(ticks: 2)
        XCTAssertEqual(color.currentRGB, 0x00ff_ffff)
        XCTAssertEqual(color.currentAlpha, 255)

        color.setRequest(alpha: -10, rgb: -1, duration: -1)
        XCTAssertEqual(color.duration, 0)
        XCTAssertEqual(color.currentRGB, 0x00ff_ffff)
        XCTAssertEqual(color.currentAlpha, 0)
        XCTAssertThrowsError(try ScriptStorage.CameraColorState.restored(from: Data(repeating: 0, count: 28)))

        let cameraColorMachine = try run("\\scp,camex\n\\col,300,16777215,4\n\\wait,2")
        XCTAssertEqual(cameraColorMachine.phase, .waiting)
        XCTAssertNil(cameraColorMachine.stopReason)
        let extraOperandMachine = try run("\\scp,camex\n\\col,1,2,3,4,5")
        XCTAssertEqual(extraOperandMachine.stopReason, "color_scope_or_arity_outside_profile")
    }

    func testTitle03ImageColorCommandUsesAlphaMultiplyAddAndDurationOperands() throws {
        let source = "\\gvar,img,Picture\n\\scp,Picture\n\\col,12,1193046,11259375,0\n\\col,,1193046,11259375,0\n\\wait,1\n"
        let program = try ScriptProgram(ScriptDocument(data: Data(source.utf8), relativePath: "title03-col.s"))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        machine.nativeCommandProfile = .title03
        try machine.run()

        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertNil(machine.stopReason)
        XCTAssertEqual(machine.traces.filter { $0.action == "image_color_request_candidate" }.count, 2)

        let wrongSource = "\\gvar,img,Picture\n\\scp,Picture\n\\col,1,2,3,4,5\n"
        var wrongArity = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: Data(wrongSource.utf8),
            relativePath: "title03-col-wrong-arity.s")), allowExperimental: true)
        wrongArity.nativeCommandProfile = .title03
        try wrongArity.run()
        XCTAssertEqual(wrongArity.stopReason, "color_scope_or_arity_outside_profile")
    }

    func testTitle03ScriptSourceSelectorPassesCommandGate() throws {
        for selector in [0, 1] {
            let source = "\\srct,\(selector)\n\\wait,1\n"
            var machine = try ScriptMachine(program: ScriptProgram(document(source)), allowExperimental: true)
            machine.nativeCommandProfile = .title03
            try machine.run()

            XCTAssertEqual(machine.phase, .waiting)
            XCTAssertNil(machine.stopReason)
            XCTAssertTrue(machine.traces.contains { $0.action == "script_source_selector_candidate" })
        }
    }

    func testTitle03GeneratorCommandReadsNativeFieldsAndIgnoresTenthOperand() throws {
        let source = "\\gvar,img,Picture\n\\scp,Picture\n\\g,0,0,100,0,0,0,0,0,1,UnboundIgnoredOperand\n\\wait,1\n"
        var machine = try ScriptMachine(program: ScriptProgram(document(source)), allowExperimental: true)
        machine.nativeCommandProfile = .title03
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertNil(machine.stopReason)
        XCTAssertTrue(machine.traces.contains { $0.action == "image_generator_request_candidate" })
    }

    func testEmptyGeneratorFilterWithResetClearsTheImageFilterList() throws {
        let cleared = try run("\\gvar,img,Picture\n\\gvar,str,Filter\n\\scp,Picture\n\\g2,Filter,1\n\\wait,1\n")
        XCTAssertEqual(cleared.phase, .waiting)
        XCTAssertNil(cleared.stopReason)
        XCTAssertTrue(cleared.traces.contains { $0.action == "image_generator_filter_empty_reset_candidate" })

        let unverified = try run("\\gvar,img,Picture\n\\gvar,str,Filter\n\\scp,Picture\n\\g2,Filter,0\n")
        XCTAssertEqual(unverified.stopReason, "empty_generator_filter_without_reset_unverified")
    }

    func testSaveMenuRegexSubstitutionsHandleSpeakerRubyAndTags() throws {
        let text = "[RB,Ann,voice] text [PC,字幕] [ruby]"
        let speaker = try ScriptRegexSubstitution.replace(input: text,
            pattern: #"\[rb,([^,]+),[^,]+\]"#, with: "$1")
        XCTAssertEqual(speaker, "Ann text [PC,字幕] [ruby]")
        let ruby = try ScriptRegexSubstitution.replace(input: speaker,
            pattern: #"\[pc,([^\]]+)\]"#, with: "$1")
        XCTAssertEqual(ruby, "Ann text 字幕 [ruby]")
        let tags = try ScriptRegexSubstitution.replace(input: ruby,
            pattern: #"\[([^\]]*).*?\]"#, with: "")
        XCTAssertEqual(tags, "Ann text 字幕 ")
        XCTAssertThrowsError(try ScriptRegexSubstitution.replace(input: text,
            pattern: ".*", with: "$0"))
    }

    func testThirdTitleSedSubstitutionsUsePinnedExpressions() throws {
        XCTAssertEqual(try ScriptRegexSubstitution.replaceThirdTitleSed(
            input: "[RB,Ann,voice] text", expression: #"s/\[rb,([^,]+),[^,]+\]/$1/gk"#),
            "Ann text")
        XCTAssertEqual(try ScriptRegexSubstitution.replaceThirdTitleSed(
            input: "A[pc,字幕]B", expression: #"s/\[pc,([^\]]+)\]/$1/gk"#),
            "A字幕B")
        XCTAssertEqual(try ScriptRegexSubstitution.replaceThirdTitleSed(
            input: "A[tag]B[other]C", expression: #"s/\[([^\]]*).*?\]//gk"#),
            "ABC")
        XCTAssertEqual(try ScriptRegexSubstitution.replaceThirdTitleSed(
            input: "@route[k19_01_02]", expression: #"s/.*?\[(.*?)\].*/\1/k"#),
            "k19_01_02")
        XCTAssertThrowsError(try ScriptRegexSubstitution.replaceThirdTitleSed(
            input: "@route[k19_01_02]", expression: #"s/.*?\[(.*?)\].*/\1/z"#))
    }

    func testZencUsesFixedAsciiKanaAndDakutenMappings() throws {
        XCTAssertEqual(try ScriptCharacterConversion.zenc(""), "")
        XCTAssertEqual(try ScriptCharacterConversion.zenc("A z"), "Ａ　ｚ")
        XCTAssertEqual(try ScriptCharacterConversion.zenc("\u{5c}\u{22}\u{27}\u{60}\u{2c}"), "￥”’‘、")
        XCTAssertEqual(try ScriptCharacterConversion.zenc("ｶﾞﾊﾟ"), "ガパ")
        XCTAssertEqual(try ScriptCharacterConversion.zenc("ｱﾞ"), "アﾞ")
        XCTAssertEqual(try ScriptCharacterConversion.zenc("｡セーブ"), "｡セーブ")

        for value in UInt32(0x20)...UInt32(0x7e) {
            let expected: UInt32
            switch value {
            case 0x20: expected = 0x3000
            case 0x22: expected = 0x201d
            case 0x27: expected = 0x2019
            case 0x2c: expected = 0x3001
            case 0x5c: expected = 0xffe5
            case 0x60: expected = 0x2018
            default: expected = value + 0xfee0
            }
            XCTAssertEqual(try ScriptCharacterConversion.zenc(String(Unicode.Scalar(value)!)),
                           String(Unicode.Scalar(expected)!))
        }
        for value in Array(UInt32(0xff66)...UInt32(0xff6f)) + Array(UInt32(0xff71)...UInt32(0xff9d)) {
            let input = String(Unicode.Scalar(value)!)
            XCTAssertEqual(try ScriptCharacterConversion.zenc(input), input.precomposedStringWithCompatibilityMapping)
        }
        for base in Array(UInt32(0xff76)...UInt32(0xff84)) + Array(UInt32(0xff8a)...UInt32(0xff8e)) {
            let input = String(Unicode.Scalar(base)!) + String(Unicode.Scalar(0xff9e)!)
            XCTAssertEqual(try ScriptCharacterConversion.zenc(input), input.precomposedStringWithCompatibilityMapping)
        }
        for base in UInt32(0xff8a)...UInt32(0xff8e) {
            let input = String(Unicode.Scalar(base)!) + String(Unicode.Scalar(0xff9f)!)
            XCTAssertEqual(try ScriptCharacterConversion.zenc(input), input.precomposedStringWithCompatibilityMapping)
        }
        XCTAssertThrowsError(try ScriptCharacterConversion.zenc(String(repeating: "A", count: 8193)))
    }

    func testRegisteredNativeDialogScopeCanBeSelectedAndUnknownDialogCommandStops() throws {
        let machine = try run("\\scp,dlgs\n\\wait,1")
        XCTAssertEqual(machine.phase, .waiting)
        let unknownCommand = try run("\\scp,dlgs\n\\sl,sl,\"\",\"\",\"\",\"\",\"\",1,500,400")
        XCTAssertEqual(unknownCommand.phase, .stopped)
        XCTAssertEqual(unknownCommand.summary.stopReason, "unsupported_command")
    }

    func testDerrReportsEvaluatedMessageAndStopsThroughScriptFailurePath() throws {
        let machine = try run(#"""
\gvar,str,Detail
\cal,Detail="resource unavailable"
\derr,"load failed: "+Detail
\wait,1
"""#)
        XCTAssertEqual(machine.phase, .stopped)
        XCTAssertEqual(machine.summary.stopReason, "script_error: load failed: resource unavailable")
        XCTAssertEqual(machine.traces.last?.action, "stop")
        XCTAssertEqual(machine.traces.last?.reason, "script_error")
    }

    func testDialogueLogThreeStringAppendAndReverseQuery() throws {
        let machine = try run(#"""
        \gvar,str,Speaker,Text,Voice,Extra
        \gvar,int,Int0,Int1,Int2,Int3
        \scp,log
        \a,"Ann","Line","voice.ogg"
        \?g,0
        \cal,Speaker=ResultStr[0],Text=ResultStr[1],Voice=ResultStr[2],Extra=ResultStr[3]
        \cal,Int0=ResultInt[0],Int1=ResultInt[1],Int2=ResultInt[2],Int3=ResultInt[3]
        \wait,1
        """#)
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertEqual(try machine.value(named: "Speaker"), .string("Ann"))
        XCTAssertEqual(try machine.value(named: "Text"), .string("Line"))
        XCTAssertEqual(try machine.value(named: "Voice"), .string("voice.ogg"))
        XCTAssertEqual(try machine.value(named: "Extra"), .string(""))
        for name in ["Int0", "Int1", "Int2", "Int3"] {
            XCTAssertEqual(try machine.value(named: name), .integer(0))
        }
    }

    func testSystemTaskInheritsAndReturnsDialogueLogState() {
        let digest = String(repeating: "a", count: 64)
        let location = ScriptLocation(sourceFile: "scene.s", sourceSHA256: digest,
            byteOffset: 0, byteLength: 0, rangeSHA256: digest, lineNumber: 1)
        var primary = ScriptStorage()
        primary.dialogueLogEntries = [.init(location: location, speaker: "A", text: "Line",
            voice: "voice", extra: "", integerFields: [0, 0, 0, 0])]
        primary.dialogueLogBytes = 10

        var task = ScriptStorage()
        task.syncDialogueLog(from: primary)
        XCTAssertEqual(task.dialogueLogEntries.map(\.text), ["Line"])
        XCTAssertEqual(task.dialogueLogBytes, 10)

        task.dialogueLogEntries.append(.init(location: location, speaker: "B", text: "Next",
            voice: "", extra: "", integerFields: [0, 0, 0, 0]))
        task.dialogueLogBytes += 4
        primary.syncDialogueLog(from: task)
        XCTAssertEqual(primary.dialogueLogEntries.map(\.speaker), ["A", "B"])
        XCTAssertEqual(primary.dialogueLogBytes, 14)
    }

    func testScriptFrameClockClampsSelectedNativeElapsedPath() {
        XCTAssertEqual(ScriptFrameClock.elapsedMilliseconds(current: 100, previous: 100), 1)
        XCTAssertEqual(ScriptFrameClock.elapsedMilliseconds(current: 116, previous: 100), 16)
        XCTAssertEqual(ScriptFrameClock.elapsedMilliseconds(current: 5_100, previous: 100), 5_000)
        XCTAssertEqual(ScriptFrameClock.elapsedMilliseconds(current: 5_101, previous: 100), 5_000)
        XCTAssertEqual(ScriptFrameClock.elapsedMilliseconds(current: 3, previous: UInt32.max - 2), 1)
    }

    func testResearchConfigurationOverlayRoundTripAndBaseIdentity() throws {
        let configText = (1..<8).map { "Font[\($0)].Name=Fallback" }.joined(separator: "\n") + "\nMessageSpeed=10\n"
        let config = try ScriptTable(data: Data(configText.utf8), relativePath: "config.txt")
        let writerSource = Data("\\scp,cfg\n\\ms,33\n\\mtw,44\n\\mcw,55\n\\ma2,0,66\n\\fs,1\n\\il,1\n\\smr\n\\vtv,2,123\n\\vtm,2,1\n\\fn2,0,\"Example\"\n\\wait,1\n".utf8)
        let writerProgram = try ScriptProgram(ScriptDocument(data: writerSource, relativePath: "overlay-writer.s"))
        var writer = try ScriptMachine(program: writerProgram, allowExperimental: true, configuration: config)
        try writer.run()
        XCTAssertEqual(writer.phase, .waiting)
        let overlay = try writer.encodeResearchConfigurationOverlay()
        let readerSource = Data("\\gvar,int,Speed,Wait,Click,Alpha,Volume,Mute,Screen,Quality\n\\gvar,str,Font\n\\scp,cfg\n\\?ms\n\\cal,Speed=ResultInt[0]\n\\?mtw\n\\cal,Wait=ResultInt[0]\n\\?mcw\n\\cal,Click=ResultInt[0]\n\\?ma\n\\cal,Alpha=ResultInt[0]\n\\?fs\n\\cal,Screen=ResultInt[0]\n\\?il\n\\cal,Quality=ResultInt[0]\n\\?vtv,2\n\\cal,Volume=ResultInt[0]\n\\?vtm,2\n\\cal,Mute=ResultInt[0]\n\\?fn\n\\cal,Font=ResultStr[0]\n\\wait,1\n".utf8)
        let readerProgram = try ScriptProgram(ScriptDocument(data: readerSource, relativePath: "overlay-reader.s"))
        var reader = try ScriptMachine(program: readerProgram, allowExperimental: true, configuration: config)
        try reader.applyResearchConfigurationOverlay(overlay)
        try reader.run()
        for (name, value): (String, Int32) in [("Speed",33), ("Wait",44), ("Click",55), ("Alpha",66), ("Screen",1), ("Quality",1), ("Volume",123), ("Mute",1)] {
            XCTAssertEqual(try reader.value(named: name), .integer(value))
        }
        XCTAssertEqual(try reader.value(named: "Font"), .string("Example"))
        XCTAssertEqual(reader.summary.displayConfigurationHostStatus, .unsupported)
        XCTAssertTrue(reader.summary.displayRefreshRequested)
        XCTAssertThrowsError(try reader.applyResearchConfigurationOverlay(overlay))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: overlay) as? [String: Any])
        object["messageAlphaNeedsRendering"] = false
        var rejected = try ScriptMachine(program: readerProgram, allowExperimental: true, configuration: config)
        XCTAssertThrowsError(try rejected.applyResearchConfigurationOverlay(JSONSerialization.data(withJSONObject: object)))
        object["messageAlphaNeedsRendering"] = true
        object["displayNeedsHostUpdate"] = false
        XCTAssertThrowsError(try rejected.applyResearchConfigurationOverlay(JSONSerialization.data(withJSONObject: object)))
        object["displayNeedsHostUpdate"] = true
        object["displayValues"] = ["FullScreen": 7]
        XCTAssertThrowsError(try rejected.applyResearchConfigurationOverlay(JSONSerialization.data(withJSONObject: object)))
        object["displayValues"] = ["FullScreen": 1, "Interlace": 1]
        object["unexpected"] = 1
        XCTAssertThrowsError(try rejected.applyResearchConfigurationOverlay(JSONSerialization.data(withJSONObject: object)))
        try rejected.applyResearchConfigurationOverlay(overlay)
        try rejected.run()
        XCTAssertEqual(try rejected.value(named: "Speed"), .integer(33))
        object.removeValue(forKey: "unexpected")
        object.removeValue(forKey: "displayValues")
        object.removeValue(forKey: "displayNeedsHostUpdate")
        object.removeValue(forKey: "displayRefreshRequested")
        var oldOverlay = try ScriptMachine(program: readerProgram, allowExperimental: true, configuration: config)
        try oldOverlay.applyResearchConfigurationOverlay(JSONSerialization.data(withJSONObject: object))
        try oldOverlay.run()
        XCTAssertEqual(try oldOverlay.value(named: "Screen"), .integer(0))
        XCTAssertEqual(oldOverlay.summary.displayConfigurationHostStatus, .notTested)
        let refreshProgram = try ScriptProgram(ScriptDocument(data: Data("\\scp,cfg\n\\smr\n\\wait,1\n".utf8), relativePath: "refresh-only.s"))
        var refresh = try ScriptMachine(program: refreshProgram, allowExperimental: true, configuration: config)
        try refresh.run()
        var restoredRefresh = try ScriptMachine(program: readerProgram, allowExperimental: true, configuration: config)
        try restoredRefresh.applyResearchConfigurationOverlay(refresh.encodeResearchConfigurationOverlay())
        XCTAssertTrue(restoredRefresh.summary.displayRefreshRequested)
        XCTAssertEqual(restoredRefresh.summary.displayConfigurationHostStatus, .unsupported)
        let otherConfig = try ScriptTable(data: Data("MessageSpeed=11\n".utf8), relativePath: "config.txt")
        var mismatch = try ScriptMachine(program: readerProgram, allowExperimental: true, configuration: otherConfig)
        XCTAssertThrowsError(try mismatch.applyResearchConfigurationOverlay(overlay))
    }

    func testMacDisplayConfigurationHostAcknowledgesFullscreenButRetainsInterlace() throws {
        let config = try ScriptTable(data: Data("FullScreen=0\nInterlace=0\n".utf8), relativePath: "config.txt")
        let fullScreenProgram = try ScriptProgram(ScriptDocument(
            data: Data("\\scp,cfg\n\\fs,1\n\\smr\n\\wait,1\n".utf8), relativePath: "fullscreen-host.s"))
        var fullScreen = try ScriptMachine(program: fullScreenProgram, allowExperimental: true, configuration: config)
        try fullScreen.run()
        let fullScreenRequest = try XCTUnwrap(fullScreen.displayConfigurationHostRequest)
        XCTAssertEqual(fullScreenRequest.fullScreen, 1)
        XCTAssertNil(fullScreenRequest.interlace)
        XCTAssertTrue(fullScreenRequest.refreshRequested)
        XCTAssertEqual(fullScreen.summary.displayConfigurationHostStatus, .unsupported)
        try fullScreen.acknowledgeMacDisplayConfigurationHost(revision: fullScreenRequest.revision,
            appliedFullScreenValue: 1, refreshed: true)
        XCTAssertNil(fullScreen.displayConfigurationHostRequest)
        XCTAssertEqual(fullScreen.summary.displayConfigurationHostStatus, .verified)

        let interlaceProgram = try ScriptProgram(ScriptDocument(
            data: Data("\\scp,cfg\n\\il,1\n\\smr\n\\wait,1\n".utf8), relativePath: "interlace-host.s"))
        var interlace = try ScriptMachine(program: interlaceProgram, allowExperimental: true, configuration: config)
        try interlace.run()
        let interlaceRequest = try XCTUnwrap(interlace.displayConfigurationHostRequest)
        XCTAssertNil(interlaceRequest.fullScreen)
        XCTAssertEqual(interlaceRequest.interlace, 1)
        try interlace.acknowledgeMacDisplayConfigurationHost(revision: interlaceRequest.revision,
            appliedFullScreenValue: nil, refreshed: true)
        XCTAssertEqual(interlace.summary.displayConfigurationHostStatus, .unsupported)
        XCTAssertEqual(interlace.displayConfigurationHostRequest?.interlace, 1)
    }

    func testFullscreenOverrideSurvivesConfigSystemTaskReturn() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/config-system-task-persistence-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let root = Data("\\scp,cfg\n\\thrd,1,@@!Config\n\\wait,1\n".utf8)
        let startup = Data("@@!Config\n\\go,@@Top,\"Script/Config/main.s\"\n".utf8)
        let configScript = Data("@@Top\n\\scp,cfg\n\\fs,1\n\\smr\n\\thrd,0\n".utf8)
        for (name, data) in [("root.s", root), ("sysstartup.s", startup),
                             ("data8.pack/script/config/main.s", configScript)] {
            let target = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: target)
        }
        let sources = [("root.s", root, "root.s"), ("sysstartup.s", startup, "sysstartup.s"),
                       ("script/config/main.s", configScript, "data8.pack/script/config/main.s")]
        let catalog = try ScriptModuleCatalog(entries: sources.map {
            ScriptModuleReference(logicalPath: $0.0, sourceFile: $0.2, sourceSHA256: $0.1.sha256Hex)
        })
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        let config = try ScriptTable(data: Data("FullScreen=0\nInterlace=0\n".utf8), relativePath: "config.txt")
        var primary = try ScriptMachine(
            program: ScriptProgram(ScriptDocument(data: root, relativePath: "root.s")),
            allowExperimental: true, repository: repository, configuration: config)
        try primary.run()
        XCTAssertEqual(primary.phase, .waitingForSystemTask)

        var task = try primary.startSystemLoadTask()
        try task.run(stepQuota: 100)
        XCTAssertNil(task.stopReason)
        XCTAssertEqual(task.phase, .finished)
        try primary.finishSystemLoadTask(task)
        XCTAssertEqual(primary.phase, .ready)
        let request = try XCTUnwrap(primary.displayConfigurationHostRequest)
        XCTAssertEqual(request.fullScreen, 1)
        XCTAssertTrue(request.refreshRequested)
        try primary.acknowledgeMacDisplayConfigurationHost(revision: request.revision,
            appliedFullScreenValue: 1, refreshed: true)
        XCTAssertNil(primary.displayConfigurationHostRequest)
        XCTAssertEqual(primary.summary.displayConfigurationHostStatus, .verified)
    }

    func testSystemLoadTaskInheritsHeadlessDirectSoundCapacityAndLock() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/system-task-direct-sound-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = Data("\\thrd,1,@@!Load\n\\wait,1\n".utf8)
        let startup = Data(#"""
        @@!Load
        \gvar,int,Type,Volume
        \scp,dsnd[14]
        \i
        \l,"clip.wav"
        \vtn,3
        \v,123
        \p
        \scp,dsnd[15]
        """#.utf8)
        let clip = Data("RIFF0000WAVE".utf8)
        for (name, data) in [("root.s", root), ("sysstartup.s", startup), ("clip.wav", clip)] {
            try data.write(to: directory.appendingPathComponent(name))
        }
        let references = [
            ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: root.sha256Hex),
            ScriptModuleReference(logicalPath: "sysstartup.s", sourceFile: "sysstartup.s", sourceSHA256: startup.sha256Hex),
            ScriptModuleReference(logicalPath: "clip.wav", sourceFile: "clip.wav", sourceSHA256: clip.sha256Hex),
        ]
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: references))
        var primary = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: root, relativePath: "root.s")),
            allowExperimental: true, repository: repository)
        try primary.configureHeadlessDirectSound(channelCount: 15, lockMilliseconds: 50)
        try primary.run()
        XCTAssertEqual(primary.phase, .waitingForSystemTask)

        var task = try primary.startSystemLoadTask()
        try task.run(stepQuota: 100)
        XCTAssertEqual(task.phase, .waitingForMedia, task.summary.stopReason ?? "system task did not use inherited sound config")
        XCTAssertEqual(task.soundPlaybackChannel.flatMap(ScriptMachine.directSoundChannelIndex), 14)
        try task.acknowledgeSoundPlayback()
        try task.run(stepQuota: 100)
        XCTAssertEqual(task.summary.stopReason, "direct_sound_channel_outside_profile")
    }

    func testInitialMessageConfigurationQueries() throws {
        let source = Data("\\gvar,int,A,B,C,D,Speed,Delay,NewSpeed,NewDelay,NewClick,RawAlpha,Alpha0,Alpha1,Alpha3\n\\gvar,msg,Sample\n\\scp,Sample\n\\e\n\\o,\"test\"\n\\scp,cfg\n\\?ma\n\\cal,A=ResultInt[0],B=ResultInt[1],C=ResultInt[2],D=ResultInt[3]\n\\?ms\n\\cal,Speed=ResultInt[0]\n\\?mtw\n\\cal,Delay=ResultInt[0]\n\\ms,-7\n\\mtw,42\n\\mcw,66\n\\?ms\n\\cal,NewSpeed=ResultInt[0]\n\\?mtw\n\\cal,NewDelay=ResultInt[0]\n\\?mcw\n\\cal,NewClick=ResultInt[0]\n\\fs,1\n\\ma2,-1,300\n\\?ma\n\\cal,RawAlpha=ResultInt[0]\n\\ma,,-7,,999\n\\?ma\n\\cal,Alpha0=ResultInt[0],Alpha1=ResultInt[1],Alpha3=ResultInt[3]\n\\if,1\\then\n\\stop,@@!End\n\\end\n@@!End\n\\ret\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "message-config-query.s"))
        let table = try ScriptTable(data: Data("MessageAlpha=178\nMessageAlpha1=12\nMessageAlpha2=invalid\nMessageSpeed=11\n".utf8), relativePath: "config.txt")
        var machine = try ScriptMachine(program: program, allowExperimental: true, configuration: table)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForEvent)
        for (name, value): (String, Int32) in [("A", 178), ("B", 12), ("C", 255), ("D", 255), ("Speed", 11), ("Delay", 30), ("NewSpeed", -7), ("NewDelay", 42), ("NewClick", 66), ("RawAlpha", 300), ("Alpha0", 300), ("Alpha1", 0), ("Alpha3", 255)] {
            XCTAssertEqual(try machine.value(named: name), .integer(value))
        }
        XCTAssertTrue(try machine.commitHeadlessMessageOutput())
        XCTAssertTrue(try XCTUnwrap(machine.messageTextLayers.first).unhandledDirectives.contains("config_message_alpha"))
        XCTAssertTrue(try XCTUnwrap(machine.messageTextLayers.first).unhandledDirectives.contains("config_display_state"))
    }
    func testInitialDisplayQueriesUseConfiguredValuesAndFallbacks() throws {
        let source = Data("\\gvar,int,Value,InterlaceValue\n\\scp,cfg\n\\?fs\n\\cal,Value=ResultInt[0]\n\\?il\n\\cal,InterlaceValue=ResultInt[0]\n\\wait,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "fullscreen-query.s"))
        for (config, expected, interlace): (String, Int32, Int32) in [("FullScreen=1\nInterlace=1\n", 1, 1),
            ("FullScreen=-2\nInterlace=-3\n", -2, -3), ("FullScreen=invalid\nInterlace=invalid\n", 0, 0),
            ("Other=1\n", 0, 0)] {
            let table = try ScriptTable(data: Data(config.utf8), relativePath: "config.txt")
            var machine = try ScriptMachine(program: program, allowExperimental: true, configuration: table)
            try machine.run()
            XCTAssertEqual(machine.phase, .waiting)
            XCTAssertEqual(try machine.value(named: "Value"), .integer(expected))
            XCTAssertEqual(try machine.value(named: "InterlaceValue"), .integer(interlace))
        }
    }
    func testResearchAudioSnapshotComparisonPreservesStringBytes() {
        func location(_ name: String) -> ScriptLocation {
            ScriptLocation(sourceFile: name, sourceSHA256: "hash", byteOffset: 0,
                           byteLength: 1, rangeSHA256: "range", lineNumber: 1)
        }
        func snapshot(_ name: String, filter: String? = nil) -> ScriptMachine.ResearchActiveAudioSnapshot {
            .init(kind: "stream", index: 1, source: location(name), playbackStartStep: 1,
                  probedDurationMilliseconds: 100, loopRequest: 0, filterRequest: filter, volumeFilterCandidate: nil,
                  filterChainCandidateText: nil,
                  volumeType: 0, appliedVolumeType: 0, volumeTarget: 128, volumeDuration: 0,
                  volumeDelay: 0, volumeChangePending: false, volumeAcknowledgementPending: false,
                  panDuration: 0, panDelay: 0, panTarget: 0, panInvariantDiagnostic: nil, panChangePending: false,
                  panAcknowledgementPending: false, seekPending: false, seekTarget: nil)
        }
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        XCTAssertEqual(composed, decomposed)
        XCTAssertEqual(snapshot(composed), snapshot(composed))
        XCTAssertNotEqual(snapshot(composed), snapshot(decomposed))
        XCTAssertNotEqual(snapshot("file", filter: composed), snapshot("file", filter: decomposed))
    }

    func testPositiveLineAdvanceMovesEstimatedPenAndRejectsOtherForms() throws {
        let output = try ScriptStorage.MessageObject.parseOutput("[n,6]text")
        guard output.count == 2, case .directive("n", let operands) = output[0], case .text("text") = output[1] else {
            return XCTFail("Expected the unrendered directive and text to be preserved")
        }
        XCTAssertEqual(operands, [6])
        var message = ScriptStorage.MessageObject()
        message.committedOutput = try ScriptStorage.MessageObject.parseOutput("A[n,6]B")
        XCTAssertEqual(message.headlessTextPosition, [12, 6])
        XCTAssertThrowsError(try ScriptStorage.MessageObject.parseOutput("[n,-1]"))
        XCTAssertThrowsError(try ScriptStorage.MessageObject.parseOutput("[n,0]"))
    }

    func testZeroOffsetPositionDirectiveFromConfigPreview() throws {
        let output = try ScriptStorage.MessageObject.parseOutput("[p,0,0]Preview")
        XCTAssertEqual(output, [.directive(name: "p", operands: [0, 0]), .text("Preview")])
        XCTAssertThrowsError(try ScriptStorage.MessageObject.parseOutput("[p,1,0]Preview"))
        var message = ScriptStorage.MessageObject()
        message.committedOutput = output
        XCTAssertEqual(message.headlessTextPosition, [84, 0])
    }

    func testButtonImageBindingAcceptsConfigurationVoiceSlotFour() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/config-button-slot-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = Data("\\gvar,btn,B\n\\scp,B\n\\l,\"button.b\"\n\\li,4,\"voice.png\"\n".utf8)
        let button = Data("button-resource".utf8), voice = Data("voice-image".utf8)
        try source.write(to: directory.appendingPathComponent("root.s"))
        try button.write(to: directory.appendingPathComponent("button.b"))
        try voice.write(to: directory.appendingPathComponent("voice.png"))
        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex),
            ScriptModuleReference(logicalPath: "button.b", sourceFile: "button.b", sourceSHA256: button.sha256Hex),
            ScriptModuleReference(logicalPath: "voice.png", sourceFile: "voice.png", sourceSHA256: voice.sha256Hex)
        ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 4) })
        try machine.run()
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertTrue(machine.traces.contains { $0.action == "button_image_bind_candidate" })
    }

    func testMissingDynamicImageTraceIncludesRequestedResourcePath() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/missing-dynamic-image-trace-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data(#"""
        \gvar,str,resourcePath
        \cal,resourcePath="missing.b"
        \gvar,img,Picture
        \scp,Picture
        \l,resourcePath
        """#.utf8)
        let missingImage = Data("expected-image".utf8)
        try source.write(to: directory.appendingPathComponent("root.s"))
        try missingImage.write(to: directory.appendingPathComponent("missing.b"))
        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex),
            ScriptModuleReference(logicalPath: "missing.b", sourceFile: "missing.b", sourceSHA256: missingImage.sha256Hex)
        ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        try FileManager.default.removeItem(at: directory.appendingPathComponent("missing.b"))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 1) })

        try machine.run()
        XCTAssertEqual(machine.phase, .stopped)
        XCTAssertEqual(machine.traces.last?.action, "stop")
        XCTAssertEqual(machine.traces.last?.resourceRequestPath, "missing.b")
    }

    func testNamedImageMemberMetadataStopIncludesContainerIdentity() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/named-image-member-trace-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data(#"""
        \gvar,img,Picture
        \scp,Picture
        \l,"image.b"
        \m,"none"
        """#.utf8)
        let image = Data("opaque-image-container".utf8)
        try source.write(to: directory.appendingPathComponent("root.s"))
        try image.write(to: directory.appendingPathComponent("image.b"))
        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex),
            ScriptModuleReference(logicalPath: "image.b", sourceFile: "image.b", sourceSHA256: image.sha256Hex)
        ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 1) })

        try machine.run()
        XCTAssertEqual(machine.summary.stopReason, "named_image_member_metadata_required")
        XCTAssertEqual(machine.traces.last?.resourceRequestPath, "image.b")
        XCTAssertEqual(machine.traces.last?.resource?.sourceFile, "image.b")
        XCTAssertEqual(machine.traces.last?.resource?.sourceSHA256, image.sha256Hex)
    }

    func testTitle03ImageBindingAcceptsNativeSlot31AndRejects32() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/title03-image-slot-boundary-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let baseImage = Data("base-image".utf8)
        let overlayImage = Data("overlay-image".utf8)
        let slot31Source = Data("\\gvar,img,Picture\n\\scp,Picture\n\\l,\"base.png\"\n\\li,31,\"overlay.png\"\n".utf8)
        let slot32Source = Data("\\gvar,img,Picture\n\\scp,Picture\n\\l,\"base.png\"\n\\li,32,\"overlay.png\"\n".utf8)
        try baseImage.write(to: directory.appendingPathComponent("base.png"))
        try overlayImage.write(to: directory.appendingPathComponent("overlay.png"))
        try slot31Source.write(to: directory.appendingPathComponent("slot31.s"))
        try slot32Source.write(to: directory.appendingPathComponent("slot32.s"))

        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "slot31.s", sourceFile: "slot31.s", sourceSHA256: slot31Source.sha256Hex),
            ScriptModuleReference(logicalPath: "slot32.s", sourceFile: "slot32.s", sourceSHA256: slot32Source.sha256Hex),
            ScriptModuleReference(logicalPath: "base.png", sourceFile: "base.png", sourceSHA256: baseImage.sha256Hex),
            ScriptModuleReference(logicalPath: "overlay.png", sourceFile: "overlay.png", sourceSHA256: overlayImage.sha256Hex)
        ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)

        var slot31 = try ScriptMachine(
            program: ScriptProgram(ScriptDocument(data: slot31Source, relativePath: "slot31.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 4) })
        slot31.nativeCommandProfile = .title03
        try slot31.run()
        XCTAssertEqual(slot31.phase, .finished)
        XCTAssertNil(slot31.stopReason)
        XCTAssertEqual(slot31.researchSceneObjectInventory.items.first?.imageSlots, [31])
        XCTAssertTrue(slot31.traces.contains { $0.action == "image_slot_bind_candidate" })

        var slot32 = try ScriptMachine(
            program: ScriptProgram(ScriptDocument(data: slot32Source, relativePath: "slot32.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 4) })
        slot32.nativeCommandProfile = .title03
        try slot32.run()
        XCTAssertEqual(slot32.stopReason, "button_image_binding_shape")
    }

    func testTitle03ButtonImageAndSoundBindingsAcceptNativeSlot31AndReject32() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/title03-button-slot-boundary-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let button = Data("button-resource".utf8)
        let icon = Data("button-icon".utf8)
        let sound = Data("RIFF0000WAVE".utf8)
        let validSource = Data(#"""
        \gvar,btn,B
        \scp,B
        \l,"button.b"
        \li,31,"icon.png"
        \ls,31,"sound.wav"
        """#.utf8)
        let invalidImageSource = Data(#"""
        \gvar,btn,B
        \scp,B
        \l,"button.b"
        \li,32,"icon.png"
        """#.utf8)
        let invalidSoundSource = Data(#"""
        \gvar,btn,B
        \scp,B
        \l,"button.b"
        \li,31,"icon.png"
        \ls,32,"sound.wav"
        """#.utf8)
        let sources = [
            ("valid.s", validSource),
            ("invalid-image.s", invalidImageSource),
            ("invalid-sound.s", invalidSoundSource)
        ]
        for (name, data) in sources {
            try data.write(to: directory.appendingPathComponent(name))
        }
        try button.write(to: directory.appendingPathComponent("button.b"))
        try icon.write(to: directory.appendingPathComponent("icon.png"))
        try sound.write(to: directory.appendingPathComponent("sound.wav"))
        let catalog = try ScriptModuleCatalog(entries:
            sources.map { ScriptModuleReference(logicalPath: $0.0, sourceFile: $0.0, sourceSHA256: $0.1.sha256Hex) } + [
                ScriptModuleReference(logicalPath: "button.b", sourceFile: "button.b", sourceSHA256: button.sha256Hex),
                ScriptModuleReference(logicalPath: "icon.png", sourceFile: "icon.png", sourceSHA256: icon.sha256Hex),
                ScriptModuleReference(logicalPath: "sound.wav", sourceFile: "sound.wav", sourceSHA256: sound.sha256Hex)
            ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)

        func run(_ name: String, _ source: Data) throws -> ScriptMachine {
            var machine = try ScriptMachine(
                program: ScriptProgram(ScriptDocument(data: source, relativePath: name)),
                allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 4) })
            machine.nativeCommandProfile = .title03
            try machine.run()
            return machine
        }

        let valid = try run("valid.s", validSource)
        XCTAssertEqual(valid.phase, .finished)
        XCTAssertNil(valid.stopReason)
        XCTAssertEqual(valid.researchSceneObjectInventory.items.first?.imageSlots, [31])
        XCTAssertEqual(valid.researchSceneObjectInventory.items.first?.soundSlots, [31])
        XCTAssertTrue(valid.traces.contains { $0.action == "button_image_bind_candidate" })
        XCTAssertTrue(valid.traces.contains { $0.action == "button_sound_bind_candidate" })

        let invalidImage = try run("invalid-image.s", invalidImageSource)
        XCTAssertEqual(invalidImage.stopReason, "button_image_binding_shape")
        let invalidSound = try run("invalid-sound.s", invalidSoundSource)
        XCTAssertEqual(invalidSound.stopReason, "button_image_binding_shape")
    }

    func testTitle03ButtonConstructorSeedsSceneGatesAndDisableKeepsDrawGate() throws {
        let program = try ScriptProgram(document(#"""
        \gvar,btn,VisibleButton,DisabledButton
        \scp,DisabledButton
        \d
        \wait,1
        """#))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        machine.nativeCommandProfile = .title03
        try machine.run()
        guard case .object(let visible) = try machine.value(named: "VisibleButton"),
              case .object(let disabled) = try machine.value(named: "DisabledButton") else {
            return XCTFail("expected declared title-three buttons")
        }
        let snapshots = machine.researchButtonAvailabilitySnapshots
        XCTAssertEqual(snapshots.first { $0.handle == visible }?.enabled, true)
        XCTAssertEqual(snapshots.first { $0.handle == disabled }?.enabled, false)
    }

    func testMultiFieldButtonUserStringCanDispatchStopCallback() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/multifield-button-callback-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data(#"""
        \gvar,btn,Button
        \gvar,btn,SysButton
        \gvar,str,CallbackTarget
        \scp,Button
        \l,"button.b"
        \us,"View","@@!Generic_Callback","self"
        \p,100,120,0
        \e
        \scp,SysButton
        \l,"button.b"
        \us,"View","@@!Avg_OnSysButton_View","self"
        \p,100,140,0
        \e
        \stop,@@!OnStop
        \wait,1
        @@!OnStop
        \scp,inp
        \gbc
        \scp,sys
        \cal,CallbackTarget=ResultStr[1]
        \play
        \ret
        """#.utf8)
        let button = Data("button-resource".utf8)
        try source.write(to: directory.appendingPathComponent("root.s"))
        try button.write(to: directory.appendingPathComponent("button.b"))
        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex),
            ScriptModuleReference(logicalPath: "button.b", sourceFile: "button.b", sourceSHA256: button.sha256Hex)
        ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 4) })
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForEvent, machine.summary.stopReason ?? "missing stop reason")
        let viewButton = try XCTUnwrap(machine.windowViewButton)
        XCTAssertNil(machine.stopCallbackButtons[viewButton])
        let control = try XCTUnwrap(machine.stopCallbackButtons.first)
        XCTAssertEqual(machine.stopCallbackButtons.count, 1)
        XCTAssertEqual(control.value.array, "button")
        XCTAssertEqual(control.value.index, 0)

        try machine.dispatchStopCallback(buttonIndex: control.value.index, buttonArray: control.value.array)
        try machine.run()
        XCTAssertEqual(try machine.value(named: "CallbackTarget"), .string("@@!Generic_Callback"))
    }

    func testSystemButtonUserStringDispatchesPinnedCustomCallback() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/sysbutton-custom-callback-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data(#"""
        \gvar,btn,SysButton
        \scp,SysButton
        \l,"button.b"
        \us,"Voice","@@!Avg_OnSysButton_Voice","self"
        \p,100,140,0
        \e
        \stop,@@!OnStop
        \wait,1
        @@!OnStop
        \play
        \ret
        """#.utf8)
        let button = Data("button-resource".utf8)
        let callback = Data(#"""
        @@!Avg_OnSysButton_Voice
        \ret
        """#.utf8)
        try source.write(to: directory.appendingPathComponent("root.s"))
        try button.write(to: directory.appendingPathComponent("button.b"))
        let callbackDirectory = directory.appendingPathComponent("avg", isDirectory: true)
        try FileManager.default.createDirectory(at: callbackDirectory, withIntermediateDirectories: true)
        try callback.write(to: callbackDirectory.appendingPathComponent("avgsystem_custom.s"))
        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex),
            ScriptModuleReference(logicalPath: "button.b", sourceFile: "button.b", sourceSHA256: button.sha256Hex),
            ScriptModuleReference(logicalPath: "avg/avgsystem_custom.s", sourceFile: "avg/avgsystem_custom.s",
                                  sourceSHA256: callback.sha256Hex)
        ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (16, 16, 4) })
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForEvent)
        let control = try XCTUnwrap(machine.stopCallbackButtons.first)
        XCTAssertEqual(control.value.array, "sysbutton")
        XCTAssertEqual(control.value.index, 0)

        try machine.dispatchStopCallback(buttonIndex: control.value.index, buttonArray: control.value.array)
        XCTAssertEqual(machine.phase, .ready)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForEvent)
        XCTAssertTrue(machine.traces.contains { $0.location.sourceFile == "avg/avgsystem_custom.s" })
    }

    func testEstimatedPenUsesConfiguredLineBreakClasses() throws {
        var message = ScriptStorage.MessageObject()
        message.textBounds = [0, 0, 100, 100]
        message.kinsokuWordLength = 1
        message.prohibitedLineStart = "、"
        message.prohibitedLineEnd = "（"
        message.committedOutput = try ScriptStorage.MessageObject.parseOutput("[s,20,20]甲乙丙丁、甲")
        XCTAssertEqual(message.headlessTextPosition, [20, 20])
        message.committedOutput = try ScriptStorage.MessageObject.parseOutput("[s,20,20]甲乙丙（甲")
        XCTAssertEqual(message.headlessTextPosition, [40, 20])
    }

    func testResourceRepositoryAllowsBoundedLargeOggMovies() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/large-ogg-resource-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let byteCount = 32 * 1024 * 1024 + 1
        var payload = Data("OggS".utf8)
        payload.append(Data(repeating: 0, count: byteCount - payload.count))
        let moviePath = "data3.pack/movie.ogv"
        let imagePath = "data3.pack/image.png"
        for path in [moviePath, imagePath] {
            let file = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try payload.write(to: file)
        }
        let movie = ScriptModuleReference(logicalPath: "movie.ogv", sourceFile: moviePath,
                                          sourceSHA256: payload.sha256Hex)
        let image = ScriptModuleReference(logicalPath: "image.png", sourceFile: imagePath,
                                          sourceSHA256: payload.sha256Hex)
        var repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [movie, image]))

        XCTAssertEqual(try repository.readResource("movie.ogv").1.count, byteCount)
        XCTAssertThrowsError(try repository.readResource("movie.ogv", byteLimit: 16 * 1024 * 1024))
        XCTAssertThrowsError(try repository.readResource("image.png"))
    }

    func testUnchangedPlacementRequestPreservesActiveTransition() {
        let transform = ScriptStorage.ImageTransform(depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)
        let changed = ScriptStorage.ImageTransform(depth: 0, scale: [101, 100, 100], rotation: [0, 0, 0], loop: 0)
        let transition = ScriptStorage.PlacementTransition(destination: [0, 3, 140], duration: 250,
                                                            elapsed: 7, destinationTransform: transform)
        XCTAssertTrue(transition.matchesUnchangedRequest(destination: [0, 3, 140], duration: 250, transform: transform))
        XCTAssertFalse(transition.matchesUnchangedRequest(destination: [0, 3, 141], duration: 250, transform: transform))
        XCTAssertFalse(transition.matchesUnchangedRequest(destination: [0, 3, 140], duration: 251, transform: transform))
        XCTAssertFalse(transition.matchesUnchangedRequest(destination: [0, 3, 140], duration: 250, transform: changed))
        XCTAssertEqual(transition.elapsed, 7)
    }

    func testImmediateMessagePlacementResetsPriorScale() throws {
        let script = #"""
        \gvar,msg,sample
        \scp,sample
        \ts,0,0,240,80
        \p4,0,0,0,50,70,100,0,0,0,1,0
        \p,10,20,1
        \e
        \o,"text"
        \if,1\then
        \stop,@@!Resume
        \end
        @@!Resume
        \ret
        """#
        var machine = try run(script)
        XCTAssertTrue(try machine.commitHeadlessMessageOutput())
        let layer = try XCTUnwrap(machine.messageTextLayers.first)
        XCTAssertEqual([layer.x, layer.y, layer.scaleXPercent, layer.scaleYPercent], [10, 20, 100, 100])
    }

    func testMessagePreviewReportsUnimplementedCustomLineRules() throws {
        let script = #"""
        \gvar,msg,sample
        \scp,sample
        \ts,0,0,240,80
        \kwb,"、"
        \kwe,"（"
        \nsw,"除"
        \kwl,3
        \p,0,0,1
        \e
        \o,"text"
        \if,1\then
        \stop,@@!Resume
        \end
        @@!Resume
        \ret
        """#
        var machine = try run(script)
        XCTAssertTrue(try machine.commitHeadlessMessageOutput())
        XCTAssertEqual(try XCTUnwrap(machine.messageTextLayers.first).unhandledDirectives,
                       ["kwb", "kwe", "kwl", "nsw"])
    }

    func testMessagePreviewRetainsLineEndOverridesThatCanAffectText() throws {
        for (text, expected) in [("name", []), ("0", ["kwe", "kwl"]), ("（name", ["kwe", "kwl"])] {
            let script = #"""
            \gvar,msg,sample
            \scp,sample
            \ts,0,0,240,80
            \kwe,0
            \kwl,1
            \p,0,0,1
            \e
            \o,"\#(text)"
            \if,1\then
            \stop,@@!Resume
            \end
            @@!Resume
            \ret
            """#
            var machine = try run(script)
            XCTAssertTrue(try machine.commitHeadlessMessageOutput())
            let layer = try XCTUnwrap(machine.messageTextLayers.first)
            XCTAssertEqual(layer.unhandledDirectives, expected, text)
            XCTAssertEqual(layer.lineBreakCandidate?.reserve, expected.isEmpty ? nil : 1, text)
        }
    }

    func testImagePlacementResetsScaleAtImmediateAndTimedEndpoints() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/owned-image-placement-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = Data([1, 2, 3])
        try image.write(to: directory.appendingPathComponent("image.png"))
        for (duration, initialXScale) in [(0, 50), (100, 50), (100, 51)] {
            let script = "\\gvar,img,sample\n\\scp,sample\n\\l,\"image.png\"\n\\p2,0,0,1,\(initialXScale),70,0\n\\p,10,20,1,\(duration)\n\\e\n\\wait,1\n"
            let bytes = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
            let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: bytes.sha256Hex)
            let resource = ScriptModuleReference(logicalPath: "image.png", sourceFile: "image.png", sourceSHA256: image.sha256Hex)
            let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [root, resource]))
            var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: bytes, relativePath: "root.s")),
                                            allowExperimental: true, repository: repository, imageLoader: { _ in (10, 10, 1) })
            try machine.run()
            if duration > 0 {
                machine.advanceVisualClock(ticks: 50)
                let midpoint = try XCTUnwrap(machine.staticImageLayers.first)
                XCTAssertEqual([midpoint.x, midpoint.y, midpoint.scaleYPercent], [5, 10, 85])
                XCTAssertEqual(midpoint.unappliedTransform, initialXScale == 51)
                if initialXScale == 50 { XCTAssertEqual(midpoint.scaleXPercent, 75) }
                else { XCTAssertEqual(midpoint.fractionalScalePercent, SIMD2<Float>(75.5, 85)) }
                machine.advanceVisualClock(ticks: 50)
            }
            let layer = try XCTUnwrap(machine.staticImageLayers.first, machine.summary.stopReason ?? "missing image")
            XCTAssertEqual([layer.x, layer.y, layer.scaleXPercent, layer.scaleYPercent], [10, 20, 100, 100])
        }
    }

    func testTitle03CameraTranslationReachesImageAndMessageLayers() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/owned-title03-camera-render-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let image = Data([1, 2, 3])
        try image.write(to: directory.appendingPathComponent("image.png"))
        let script = #"""
        \gvar,img,scene
        \gvar,msg,caption
        \scp,camex
        \p,5,-10,0,100,100,100,0,0,0,10
        \scp,scene
        \l,"image.png"
        \p,100,200,1
        \e
        \scp,caption
        \ts,0,0,240,80
        \p,300,400,2
        \e
        \o,"caption"
        \if,1\then
        \stop,@@!Resume
        \end
        @@!Resume
        \ret
        """#
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: bytes.sha256Hex)
        let resource = ScriptModuleReference(logicalPath: "image.png", sourceFile: "image.png", sourceSHA256: image.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [root, resource]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: bytes, relativePath: "root.s")),
            allowExperimental: true, repository: repository, imageLoader: { _ in (10, 10, 1) })
        machine.nativeCommandProfile = .title03
        try machine.run()
        XCTAssertTrue(try machine.commitHeadlessMessageOutput())

        let initialImage = try XCTUnwrap(machine.staticImageLayers.first)
        XCTAssertEqual([initialImage.x, initialImage.y], [100, 200])
        let initialMessage = try XCTUnwrap(machine.messageTextLayers.first)
        XCTAssertEqual([initialMessage.x, initialMessage.y], [300, 400])
        XCTAssertEqual(initialMessage.canvasBounds, [300, 400, 540, 480])

        machine.advanceVisualClock(ticks: 5)
        let midpointImage = try XCTUnwrap(machine.staticImageLayers.first)
        XCTAssertEqual([midpointImage.x, midpointImage.y], [98, 205])
        XCTAssertTrue(midpointImage.unappliedTransform)
        let midpointMessage = try XCTUnwrap(machine.messageTextLayers.first)
        XCTAssertEqual([midpointMessage.x, midpointMessage.y], [298, 405])
        XCTAssertEqual(midpointMessage.canvasBounds, [298, 405, 538, 485])
        XCTAssertTrue(midpointMessage.unhandledDirectives.contains("camera_translation_unapplied"))

        machine.advanceVisualClock(ticks: 5)
        let finalImage = try XCTUnwrap(machine.staticImageLayers.first)
        XCTAssertEqual([finalImage.x, finalImage.y], [95, 210])
        XCTAssertFalse(finalImage.unappliedTransform)
        let finalMessage = try XCTUnwrap(machine.messageTextLayers.first)
        XCTAssertEqual([finalMessage.x, finalMessage.y], [295, 410])
        XCTAssertEqual(finalMessage.canvasBounds, [295, 410, 535, 490])
        XCTAssertFalse(finalMessage.unhandledDirectives.contains("camera_translation_unapplied"))
    }

    func testSHA256HexUsesCanonicalLowercaseEncoding() {
        XCTAssertEqual(Data().sha256Hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(Data("abc".utf8).sha256Hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testTimedImageOpacityUsesQuantizedProgress() {
        var image = ScriptStorage.ImageObject()
        image.immediateOpacity = 0
        image.opacityEndpoint = (255, 500, 500, 0)
        XCTAssertEqual(image.presentedOpacity, 0)
        image.opacityEndpoint?.remaining = 250
        XCTAssertEqual(image.presentedOpacity, 128)
        image.opacityEndpoint?.remaining = 0
        XCTAssertEqual(image.presentedOpacity, 255)
    }

    func testTimedImageOpacityRepeatsOnlyAfterEndpoint() {
        var image = ScriptStorage.ImageObject()
        image.immediateOpacity = 0
        image.opacityEndpoint = (255, 500, 500, 1)
        image.advanceOpacity(ticks: 500)
        XCTAssertEqual(image.presentedOpacity, 255)
        XCTAssertEqual(image.opacityEndpoint?.repeats, 1)
        image.advanceOpacity(ticks: 1)
        XCTAssertEqual(image.presentedOpacity, 1)
        XCTAssertEqual(image.opacityEndpoint?.repeats, 0)
        image.advanceOpacity(ticks: 499)
        XCTAssertNil(image.opacityEndpoint)
        XCTAssertEqual(image.presentedOpacity, 255)
    }

    func document(_ text: String) throws -> ScriptDocument {
        try ScriptDocument(data: Data([0xef,0xbb,0xbf]) + Data(text.utf8),relativePath: "owned/scene.s")
    }
    func run(_ text: String, maximumSteps: Int = 1000, maximumFrames: Int = 64) throws -> ScriptMachine {
        var machine = try ScriptMachine(program: ScriptProgram(document(text)),allowExperimental: true,
            maximumSteps: maximumSteps,maximumFrames: maximumFrames)
        try machine.run(); return machine
    }

    func testMacExceptionBackupUsesLastSafeStopWaitWithoutThumbnail() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-mac-exception-backup-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data("@@Scene\n\\stop,@@!Continue\n@@!Continue\n\\mystery,private\n".utf8)
        let sourceFile = "data6.pack/scenario/root.s"
        let sourceURL = directory.appendingPathComponent(sourceFile)
        try FileManager.default.createDirectory(at: sourceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try source.write(to: sourceURL)
        let reference = ScriptModuleReference(logicalPath: "scenario/root.s", sourceFile: sourceFile,
                                              sourceSHA256: source.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [reference]))
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: sourceFile))
        var safeWait = try ScriptMachine(program: program, allowExperimental: true, repository: repository)
        safeWait.allowPrimarySave = true
        try safeWait.setReadOnlySaveSlots([], directory: SafeDirectory(directory),
                                          headerTemplate: Data(repeating: 0, count: 40))
        try safeWait.configureSystemDataSave(name: "SystemData.dat", headerTemplate: Data(repeating: 0, count: 44),
                                             expectedSHA256: nil)
        try safeWait.run()
        XCTAssertEqual(safeWait.phase, .waitingForEvent)

        var injected = safeWait
        try injected.injectMacExceptionBackupFailureForTesting(reason: "controlled_mac_exception_backup_probe")
        try injected.run()
        XCTAssertEqual(injected.phase, .stopped)
        XCTAssertEqual(injected.scriptStepFailure?.reason, "controlled_mac_exception_backup_probe")

        var failed = safeWait
        try failed.dispatchStopCallback()
        try failed.run()
        XCTAssertEqual(failed.phase, .stopped)
        let failure = try XCTUnwrap(failed.scriptStepFailure)
        XCTAssertEqual(failure.reason, "unsupported_command")

        XCTAssertTrue(try safeWait.beginMacExceptionBackup(fromSafeWait: failure))
        XCTAssertEqual(safeWait.phase, .waitingForPrimarySave)
        XCTAssertEqual(safeWait.primarySaveRequest?.name, "ExceptionBackup.svd")
        XCTAssertEqual(safeWait.primarySaveRequest?.needsThumbnail, false)
        let thread = try safeWait.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64),
                                                       allowsIndexedLocals: true)
        try safeWait.validateTimedWaitReturnCursors(thread)
        let reader = try SaveReaderCursor(threadState: thread)
        XCTAssertEqual(reader.routines.last?.rawState, 2)
        XCTAssertGreaterThan(reader.routines.last?.eventLabel.length ?? 0, 0)

        try safeWait.failPrimarySave(ResourceError.rejected("controlled_write_failure"))
        XCTAssertEqual(safeWait.phase, .ready)
        XCTAssertEqual(safeWait.lastSaveWriteIssue, "controlled_write_failure")
        try safeWait.run()
        XCTAssertEqual(safeWait.phase, .stopped)
        XCTAssertTrue(safeWait.stopReason?.contains("failure=unsupported_command") == true)
        XCTAssertTrue(safeWait.stopReason?.contains("save=controlled_write_failure") == true)
    }

    func testTimedStopCountdownsAndIndefiniteZero() throws {
        let source = #"""
        \gvar,int,Observed
        \stop,@@!OnStop,10,2
        \wait,1
        @@!OnStop
        \cal,Observed=ResultStopInt
        \ret
        """#
        var machine = try run(source)
        XCTAssertEqual(machine.phase, .waitingForEvent)
        try machine.advanceTimedStop(ticks: 3)
        XCTAssertEqual(machine.timedStopRequest?.duration, 7)
        XCTAssertEqual(machine.timedStopRequest?.alternateDuration, 0)
        try machine.advanceTimedStop(ticks: 7)
        XCTAssertEqual(machine.phase, .ready)
        XCTAssertNil(machine.timedStopRequest)

        var indefinite = try run(source.replacingOccurrences(of: ",10,2", with: ",0,2"))
        XCTAssertEqual(indefinite.timedStopRequest?.duration, -1)
        try indefinite.advanceTimedStop(ticks: Int32.max)
        XCTAssertEqual(indefinite.phase, .waitingForEvent)
        XCTAssertEqual(indefinite.timedStopRequest?.duration, -1)
        XCTAssertEqual(indefinite.timedStopRequest?.alternateDuration, 2)
        try indefinite.dispatchStopCallback()
        try indefinite.run()
        XCTAssertEqual(try indefinite.value(named: "Observed"), .integer(-1))
    }

    func testResearchWindowSaveDiagnosticIdentifiesFiniteWaitAndTimedStopBlockers() throws {
        let finiteWait = try run("@@Start\n\\wait,120\n\\cal,1\n")
        XCTAssertEqual(finiteWait.phase, .waiting)
        XCTAssertEqual(finiteWait.researchWindowSaveUnavailableReason, "missing_button")

        let timedStop = try run("@@Start\n\\stop,@@OnStop,120,0\n@@OnStop\n\\wait,1\n")
        XCTAssertEqual(timedStop.phase, .waitingForEvent)
        XCTAssertEqual(timedStop.researchWindowSaveUnavailableReason, "timed_stop")
    }

    func testSkipQueryRejectsUnmodelledActiveModes() throws {
        for mode in 3...5 {
            let machine = try run("\\scp,sys\n\\p,\(mode)\n\\?skp\n\\wait,1\n")
            XCTAssertEqual(machine.summary.stopReason, "system_skip_frame_state_unsupported")
        }
        let reset = try run(#"""
        \gvar,int,Observed
        \scp,sys
        \p,3
        \p,0
        \?skp
        \cal,Observed=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(reset.phase, .waiting, reset.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try reset.value(named: "Observed"), .integer(0))
    }
    func testResearchSkipFrameRequiresSampleAndResets() throws {
        let source = #"""
        \gvar,int,Active,Reset
        \scp,sys
        \p,3
        \wait,1
        \?skp
        \cal,Active=ResultInt[0]
        \p,0
        \?skp
        \cal,Reset=ResultInt[0]
        \wait,1
        """#
        var machine = try ScriptMachine(program: ScriptProgram(document(source)), allowExperimental: true)
        machine.allowResearchSkipFrameCandidate = true
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        try machine.advanceClickWait(ticks: 1)
        try machine.advancePlacementClock(ticks: 1)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try machine.value(named: "Active"), .integer(1))
        XCTAssertEqual(try machine.value(named: "Reset"), .integer(0))
        XCTAssertEqual(machine.researchSkipFrameSamples, 1)
    }
    func testResearchSkipFrameModeWriteKeepsPreviousSampleUntilNextFrame() throws {
        let source = #"""
        \gvar,int,BeforeFrame,AfterFrame
        \wait,1
        \scp,sys
        \p,3
        \?skp
        \cal,BeforeFrame=ResultInt[0]
        \wait,1
        \?skp
        \cal,AfterFrame=ResultInt[0]
        \wait,1
        """#
        var machine = try ScriptMachine(program: ScriptProgram(document(source)), allowExperimental: true)
        machine.allowResearchSkipFrameCandidate = true
        try machine.run()
        for _ in 0..<2 {
            try machine.advanceClickWait(ticks: 1)
            try machine.advancePlacementClock(ticks: 1)
            try machine.run()
        }
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try machine.value(named: "BeforeFrame"), .integer(0))
        XCTAssertEqual(try machine.value(named: "AfterFrame"), .integer(1))
    }
    func testResearchSkipTimeAccumulatesUntilFiniteHostFrame() throws {
        let source = #"""
        \skip,200
        \skip,300
        \wait,501
        \wait,1
        """#
        var machine = try ScriptMachine(program: ScriptProgram(document(source)), allowExperimental: true)
        machine.allowResearchSkipTimeCandidate = true
        try machine.run()
        XCTAssertEqual(machine.pendingResearchSkipTime, 500)
        XCTAssertEqual(try machine.consumeResearchSkipTime(hostTicks: 0), 0)
        let elapsed = try machine.consumeResearchSkipTime(hostTicks: 1)
        XCTAssertEqual(elapsed, 501)
        try machine.advanceClickWait(ticks: elapsed)
        try machine.advancePlacementClock(ticks: elapsed)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(machine.clickWaitRemaining, 1)
        XCTAssertEqual(machine.pendingResearchSkipTime, 0)
        XCTAssertEqual(machine.researchSkipTimeConsumed, 500)

        var zero = try ScriptMachine(program: ScriptProgram(document("\\zero\n\\skip,500\n\\wait,501\n")), allowExperimental: true)
        zero.allowResearchSkipFrameCandidate = true
        zero.allowResearchSkipTimeCandidate = true
        try zero.run()
        let zeroElapsed = try zero.consumeResearchWaitZeroClock(hostTicks: 1)
        XCTAssertEqual(zeroElapsed, 500)
        XCTAssertEqual(zero.pendingResearchSkipTime, 0)
        XCTAssertEqual(zero.researchSkipTimeConsumed, 500)
        try zero.advanceClickWait(ticks: zeroElapsed)
        XCTAssertEqual(zero.clickWaitRemaining, 1)
    }
    func testResearchStopCallbackLocationDistinguishesSameFileCallbacks() throws {
        let source = #"""
        \stop,@@!First
        \stop,@@!Second
        \wait,1
        @@!First
        \play
        \ret
        @@!Second
        \ret
        """#
        var machine = try ScriptMachine(program: ScriptProgram(document(source)), allowExperimental: true)
        try machine.run()
        let first = try XCTUnwrap(machine.researchStopCallbackLocation)
        try machine.dispatchStopCallback()
        try machine.run()
        let second = try XCTUnwrap(machine.researchStopCallbackLocation)
        XCTAssertEqual(first.sourceFile, second.sourceFile)
        XCTAssertNotEqual(first, second)
    }
    func testResearchDrawBoundarySuspendsBeforeFollowingCommand() throws {
        let source = #"""
        \gvar,int,After
        \draw,1
        \cal,After=1
        \wait,1
        """#
        var machine = try ScriptMachine(program: ScriptProgram(document(source)), allowExperimental: true)
        machine.researchStopAtDrawBoundary = true
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForFrame)
        XCTAssertEqual(machine.researchPendingDrawCount, 1)
        XCTAssertEqual(try machine.value(named: "After"), .integer(0))
        try machine.advanceResearchDrawFrame(ticks: 1)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertEqual(try machine.value(named: "After"), .integer(1))
        var pending = try ScriptMachine(program: ScriptProgram(document("\\skip,5\n\\draw,1\n\\wait,1\n")), allowExperimental: true)
        pending.allowResearchSkipTimeCandidate = true
        try pending.run()
        XCTAssertEqual(pending.phase, .waitingForFrame)
        XCTAssertEqual(pending.pendingResearchSkipTime, 5)
        XCTAssertThrowsError(try pending.advanceResearchDrawFrame(ticks: 1))
        XCTAssertEqual(pending.pendingResearchSkipTime, 5)
        try pending.advanceResearchDrawFrame(ticks: 1, consumePendingSkipTime: true)
        XCTAssertEqual(pending.pendingResearchSkipTime, 0)
        XCTAssertEqual(pending.researchSkipTimeConsumed, 5)
        XCTAssertEqual(pending.researchVisualTicks, 6)
        XCTAssertEqual(pending.phase, .ready)
        var zeroAndSkip = try ScriptMachine(program: ScriptProgram(document("\\zero\n\\skip,5\n\\draw,1\n")), allowExperimental: true)
        zeroAndSkip.allowResearchSkipTimeCandidate = true
        try zeroAndSkip.run()
        try zeroAndSkip.advanceResearchDrawFrame(ticks: 1, consumePendingSkipTime: true)
        XCTAssertEqual(zeroAndSkip.researchVisualTicks, 5)
        XCTAssertEqual(zeroAndSkip.pendingResearchSkipTime, 0)
        XCTAssertEqual(zeroAndSkip.researchDrawZeroClockFrames, 1)
        var excessive = try ScriptMachine(program: ScriptProgram(document("\\skip,60000\n\\draw,1\n")), allowExperimental: true)
        excessive.allowResearchSkipTimeCandidate = true
        try excessive.run()
        XCTAssertThrowsError(try excessive.advanceResearchDrawFrame(ticks: 1, consumePendingSkipTime: true))
        XCTAssertEqual(excessive.pendingResearchSkipTime, 60_000)
        XCTAssertEqual(excessive.researchVisualTicks, 0)
        let zeroSource = #"""
        \gvar,int,Observed
        \scp,sys
        \p,3
        \zero
        \draw,1
        \?skp
        \cal,Observed=ResultInt[0]
        \wait,1
        """#
        var zero = try ScriptMachine(program: ScriptProgram(document(zeroSource)), allowExperimental: true)
        zero.allowResearchSkipFrameCandidate = true
        zero.researchStopAtDrawBoundary = true
        try zero.run()
        try zero.advanceResearchDrawFrame(ticks: 1)
        try zero.run()
        XCTAssertEqual(zero.phase, .waiting, zero.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try zero.value(named: "Observed"), .integer(1))
        XCTAssertEqual(zero.researchDrawZeroClockFrames, 1)
        var stale = try ScriptMachine(program: ScriptProgram(document("\\zero\n\\wait,1\n\\draw,1\n")), allowExperimental: true)
        stale.allowResearchSkipFrameCandidate = true
        stale.researchStopAtDrawBoundary = true
        try stale.run()
        try stale.advanceClickWait(ticks: 1)
        try stale.advancePlacementClock(ticks: 1)
        try stale.run()
        XCTAssertThrowsError(try stale.advanceResearchDrawFrame(ticks: 1)) { error in
            XCTAssertEqual(String(describing: error), "draw_frame_zero_history_unmodelled")
        }
        var guarded = try ScriptMachine(program: ScriptProgram(document("\\zero\n\\wait,1\n\\draw,1\n")), allowExperimental: true)
        guarded.allowResearchSkipFrameCandidate = true
        guarded.researchStopAtDrawBoundary = true
        try guarded.run()
        let zeroTicks = try guarded.consumeResearchWaitZeroClock(hostTicks: 1)
        XCTAssertEqual(zeroTicks, 0)
        try guarded.advanceClickWait(ticks: zeroTicks)
        try guarded.advancePlacementClock(ticks: zeroTicks)
        XCTAssertEqual(guarded.clickWaitRemaining, 1)
        XCTAssertEqual(guarded.researchWaitZeroClockFrames, 1)
        try guarded.advanceClickWait(ticks: 1)
        try guarded.advancePlacementClock(ticks: 1)
        try guarded.run()
        XCTAssertEqual(guarded.phase, .waitingForFrame)
        try guarded.advanceResearchDrawFrame(ticks: 1)
        XCTAssertEqual(guarded.phase, .ready)
    }
    func testSystemOutputMaskWriteQueryAndReset() throws {
        let machine = try run(#"""
        \gvar,int,Before,After,Input
        \scp,sys
        \in,37
        \out,123
        \?out
        \cal,Before=ResultInt[0]
        \out
        \?out
        \cal,After=ResultInt[0]
        \?in
        \cal,Input=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(try machine.value(named: "Before"), .integer(123))
        XCTAssertEqual(try machine.value(named: "After"), .integer(0xffffff))
        XCTAssertEqual(try machine.value(named: "Input"), .integer(37))
    }
    func testInputWindowPositionQueryUsesFixedMacLogicalCanvasBaseline() throws {
        let machine = try run(#"""
        \gvar,int,XOffset,Height,Width,Direction,Flags,OriginX,OriginY,YOffset
        \scp,inp
        \?swp,1
        \cal,XOffset=ResultInt[0],Height=ResultInt[1],Width=ResultInt[2],Direction=ResultInt[3],Flags=ResultInt[4],OriginX=ResultInt[5],OriginY=ResultInt[6],YOffset=ResultInt[7]
        \wait,1
        """#)
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertEqual(try machine.value(named: "XOffset"), .integer(0))
        XCTAssertEqual(try machine.value(named: "Height"), .integer(0))
        XCTAssertEqual(try machine.value(named: "Width"), .integer(0))
        XCTAssertEqual(try machine.value(named: "Direction"), .integer(-1))
        XCTAssertEqual(try machine.value(named: "Flags"), .integer(0))
        XCTAssertEqual(try machine.value(named: "OriginX"), .integer(0))
        XCTAssertEqual(try machine.value(named: "OriginY"), .integer(0))
        XCTAssertEqual(try machine.value(named: "YOffset"), .integer(0))
        XCTAssertTrue(machine.traces.contains { $0.action == "input_window_position_fixed_canvas_candidate" })
    }

    func testInputWindowPositionQueryRejectsWrongScopeAndNonIntegerOperand() throws {
        let wrongScope = try run("\\scp,sys\n\\?swp,1\n")
        XCTAssertEqual(wrongScope.stopReason, "input_window_position_query_outside_profile")
        let wrongOperand = try run("\\scp,inp\n\\?swp,\"bad\"\n")
        XCTAssertEqual(wrongOperand.stopReason, "input_window_position_query_requires_integer")
    }
    func testCaseIgnoresEmptyAlternativeOperand() throws {
        let source = #"""
        \gvar,int,Selector,Result
        \cal,Selector=0
        \case,Selector
        \of,$026,
        \cal,Result=26
        \of,$028
        \cal,Result=28
        \else
        \cal,Result=-1
        \end
        \wait,1
        """#
        let noMatch = try run(source)
        XCTAssertEqual(noMatch.phase, .waiting)
        XCTAssertEqual(try noMatch.value(named: "Result"), .integer(-1))

        let matched = try run(source.replacingOccurrences(of: "Selector=0", with: "Selector=38"))
        XCTAssertEqual(matched.phase, .waiting)
        XCTAssertEqual(try matched.value(named: "Result"), .integer(26))
    }
    func testResearchSceneOutputMaskCandidate() throws {
        let machine = try run(#"""
        \gvar,img,Gallery,Viewer
        \gvar,btn,DefaultButton,ViewerButton
        \gvar,msg,UnknownMessage,ViewerMessage
        \scp,Viewer
        \out,$10000
        \scp,ViewerButton
        \out,$10000
        \scp,ViewerMessage
        \out,$10000
        \scp,sys
        \out,$10000
        \wait,1
        """#)
        func handle(_ name: String) throws -> UInt64 {
            guard case .object(let value) = try machine.value(named: name) else {
                throw ResourceError.rejected("fixture_object_missing")
            }
            return value
        }
        XCTAssertEqual(machine.researchSceneOutputVisibility(try handle("Gallery")), false)
        XCTAssertEqual(machine.researchSceneOutputVisibility(try handle("Viewer")), true)
        XCTAssertEqual(machine.researchSceneOutputVisibility(try handle("DefaultButton")), false)
        XCTAssertEqual(machine.researchSceneOutputVisibility(try handle("ViewerButton")), true)
        XCTAssertNil(machine.researchSceneOutputVisibility(try handle("UnknownMessage")))
        XCTAssertEqual(machine.researchSceneOutputVisibility(try handle("ViewerMessage")), true)
    }
    func testDeclaredListArrayHasIndependentElements() throws {
        let machine = try run(#"""
        \gvar,int,A,B
        \gvar,list,Items[2]
        \scp,Items[0]
        \a,"first"
        \?c
        \cal,A=ResultInt[0]
        \scp,Items[1]
        \?c
        \cal,B=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(try machine.value(named: "A"), .integer(1))
        XCTAssertEqual(try machine.value(named: "B"), .integer(0))
        let single = try run(#"""
        \gvar,int,Count
        \gvar,list,Items[1]
        \scp,Items[0]
        \a,"one"
        \?c
        \cal,Count=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(single.phase, .waiting, single.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try single.value(named: "Count"), .integer(1))
    }
    func testListSplitObservedFiveArgumentMode() throws {
        let machine = try run(#"""
        \gvar,int,Count,EmptyCount,PaddedCount,LongCount
        \gvar,list,Items[4]
        \scp,Items[0]
        \ad,",","one,two,",0,0,1
        \?c
        \cal,Count=ResultInt[0]
        \scp,Items[1]
        \ad,",","",0,0,1
        \?c
        \cal,EmptyCount=ResultInt[0]
        \scp,Items[2]
        \ad,",","one,two",0,0,3
        \?c
        \cal,PaddedCount=ResultInt[0]
        \scp,Items[3]
        \ad,",","one,two,three,four",0,0,3
        \?c
        \cal,LongCount=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(try machine.value(named: "Count"), .integer(3))
        XCTAssertEqual(try machine.value(named: "EmptyCount"), .integer(1))
        XCTAssertEqual(try machine.value(named: "PaddedCount"), .integer(3))
        XCTAssertEqual(try machine.value(named: "LongCount"), .integer(4))
    }
    func testMiscExtractExtensionUsesLastPathBoundary() throws {
        let machine = try run(#"""
        \gvar,str,Extension,Missing
        \scp,misc
        \efe,"dir.name\\track.ogg"
        \cal,Extension=ResultStr[0]
        \efe,"dir.name\\track"
        \cal,Missing=ResultStr[0]
        \wait,1
        """#)
        XCTAssertEqual(try machine.value(named: "Extension"), .string(".ogg"))
        XCTAssertEqual(try machine.value(named: "Missing"), .string(""))
    }
    func testListLineReplacementUpdatesNamedLookup() throws {
        let machine = try run(#"""
        \gvar,str,Line,Value
        \gvar,list,Items[2]
        \scp,Items[0]
        \a,"old=1"
        \s,0,"new=2"
        \?s,0
        \cal,Line=ResultStr[0]
        \?v,"new"
        \cal,Value=ResultStr[0]
        \wait,1
        """#)
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try machine.value(named: "Line"), .string("new=2"))
        XCTAssertEqual(try machine.value(named: "Value"), .string("2"))
    }
    func testBarMotionSamplingRequiresExplicitEasing() throws {
        let power = try XCTUnwrap(BarMotionSampling.animationTime(start: 0, target: 100, maximum: 100,
            duration: 100, remaining: 50, animationDuration: 1000, easing: .power))
        let quartic = try XCTUnwrap(BarMotionSampling.animationTime(start: 0, target: 100, maximum: 100,
            duration: 100, remaining: 50, animationDuration: 1000, easing: .quartic))
        XCTAssertEqual(power, 928.206, accuracy: 0.01)
        XCTAssertEqual(quartic, 937.5, accuracy: 0.001)
        XCTAssertEqual(BarMotionSampling.animationTime(start: 0, target: 100, maximum: 100,
            duration: 100, remaining: 101, animationDuration: 1000, easing: .quartic), nil)
    }

    func testBarPointerGeometryUsesExplicitRounding() throws {
        let geometry = try XCTUnwrap(BarPointerGeometry(knobLength: 0, trackLength: 399, maximum: 100_000))
        XCTAssertEqual(geometry.start, 0)
        XCTAssertEqual(geometry.end, 399)
        XCTAssertEqual(geometry.value(pointer: 409, origin: 210, rounding: .nearestEven), 49_875)
        XCTAssertEqual(geometry.value(pointer: 409, origin: 210, rounding: .down), 49_874)
        XCTAssertEqual(geometry.value(pointer: 609, origin: 210, rounding: .nearestEven), 100_000)
        XCTAssertEqual(geometry.value(pointer: 100, origin: 210, rounding: .nearestEven), 0)
        let half = try XCTUnwrap(BarPointerGeometry(knobLength: 0, trackLength: 10, maximum: 1))
        XCTAssertEqual(half.value(pointer: 5, origin: 0, rounding: .nearestEven), 0)
        XCTAssertEqual(half.value(pointer: 5, origin: 0, rounding: .up), 1)
        let overflow = try XCTUnwrap(BarPointerGeometry(knobLength: 0, trackLength: 10, maximum: .max))
        XCTAssertEqual(overflow.value(pointer: 2, origin: 0, rounding: .nearestEven), 0)
    }

    func testExplicitEntryArgumentsPopulateParameterArrays() throws {
        let program = try ScriptProgram(document(#"""
        @@!Entry
        \gvar,int,Number,Count
        \gvar,str,Text
        \cal,Text=ParamStr[0],Number=ParamInt[1],Count=ParamCount
        \wait,1
        """#))
        var machine = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@!Entry",
                                        entryArguments: [.string("clip.ogv"), .integer(192)])
        try machine.run()
        XCTAssertEqual(try machine.value(named: "Text"), .string("clip.ogv"))
        XCTAssertEqual(try machine.value(named: "Number"), .integer(192))
        XCTAssertEqual(try machine.value(named: "Count"), .integer(2))
        XCTAssertThrowsError(try ScriptMachine(program: program, allowExperimental: true,
                                               entryArguments: [.integer(1)]))
    }

    func testSoundCategoryGainPreservesIndependentMuteRule() throws {
        var storage = ScriptStorage()
        var sound = ScriptStorage.SoundChannel()
        sound.volumeType = 4
        storage.configVoiceValues[4] = 128
        sound.appliedVolumeType = 4
        sound.volumeType = 0
        XCTAssertEqual(try storage.soundCategoryGain(sound), 128)
        storage.configVoiceModes[4] = 1
        XCTAssertEqual(try storage.soundCategoryGain(sound), 0)
        storage.configVoiceModes[4] = 2
        XCTAssertEqual(try storage.soundCategoryGain(sound), 128)
        sound.appliedVolumeType = 32
        XCTAssertThrowsError(try storage.soundCategoryGain(sound))
    }

    func testTitle03StreamPlayerFlagsUseNativeEqualsOneSemantics() throws {
        var storage = ScriptStorage()
        guard case .object(let handle) = try storage.readIndexed("snd", 0) else {
            return XCTFail("expected indexed stream channel")
        }
        try storage.setStreamPlayerFlags(handle, firstOperand: 1, secondOperand: 2)
        let channel = try XCTUnwrap(storage.soundChannels[handle])
        XCTAssertEqual(channel.v5PlayerFlag500, 1)
        XCTAssertEqual(channel.v5PlayerFlag501, 0)
        XCTAssertTrue(channel.v5PlayerFlagsKnown)
    }

    func testTitle03StreamPlayOptionsRetainNativeByteArguments() throws {
        var storage = ScriptStorage()
        guard case .object(let handle) = try storage.readIndexed("snd", 0) else {
            return XCTFail("expected indexed stream channel")
        }
        storage.ensureStreamChannel(handle)
        let initialized = try XCTUnwrap(storage.soundChannels[handle])
        XCTAssertEqual(initialized.v5PlayOption491, 0)
        XCTAssertEqual(initialized.v5PlayOption495, 0)
        XCTAssertTrue(initialized.v5PlayOptionsKnown)
        try storage.setStreamPlayOptions(handle, option491: 255, option495: 1)
        let channel = try XCTUnwrap(storage.soundChannels[handle])
        XCTAssertEqual(channel.v5PlayOption491, 255)
        XCTAssertEqual(channel.v5PlayOption495, 1)
        XCTAssertTrue(channel.v5PlayOptionsKnown)
        XCTAssertThrowsError(try storage.setStreamPlayOptions(handle, option491: 256, option495: 0))
    }

    func testTitle03StreamControlTailRetainsDelayedVolumeAndMappedPan() throws {
        var storage = ScriptStorage()
        guard case .object(let handle) = try storage.readIndexed("snd", 0) else {
            return XCTFail("expected indexed stream channel")
        }
        storage.ensureStreamChannel(handle)
        storage.recordStreamV5VolumeTransition(handle, target: 128,
            durationMilliseconds: 800, delayMilliseconds: 500)
        try storage.recordStreamV5PanTransition(handle, target: 128,
            durationMilliseconds: 800, delayMilliseconds: 0)
        storage.recordStreamV5VolumeTransition(handle, target: 0,
            durationMilliseconds: 300, delayMilliseconds: 0)
        let channel = try XCTUnwrap(storage.soundChannels[handle])
        XCTAssertEqual(Float(bitPattern: channel.v5VolumeDelaySecondsBits), 0.5)
        XCTAssertEqual(Float(bitPattern: channel.v5VolumeDurationSecondsBits), 0.8)
        XCTAssertEqual(channel.v5VolumeTargetGain, 0)
        XCTAssertEqual(Float(bitPattern: channel.v5PanTargetBits), 0.5)
        XCTAssertEqual(Float(bitPattern: channel.v5PanDurationSecondsBits), 0.8)
        XCTAssertEqual(channel.v5PanThirdValue, 0)
        XCTAssertTrue(channel.v5VolumeControlTailKnown)
        XCTAssertTrue(channel.v5PanControlTailKnown)
    }

    func testTitle03PmCommandDispatchesForStreamScope() throws {
        let script = #"""
        \scp,snd[0]
        \pm,1,0
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        var machine = try ScriptMachine(
            program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
            allowExperimental: true)
        machine.nativeCommandProfile = .title03
        var actions: [String] = []
        for _ in 0..<8 {
            guard let result = machine.step() else { break }
            actions.append(result.action)
            if result.action == "stream_player_flags_candidate" { break }
        }
        XCTAssertTrue(actions.contains("stream_player_flags_candidate"), actions.joined(separator: ","))
    }

    func testRepeatedStreamP2PreservesPlaybackAndPendingControl() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-stream-p2-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        ogg[5] = 2; ogg[26] = 1; ogg.append(30)
        ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
        try ogg.write(to: directory.appendingPathComponent("clip.ogg"))
        let script = #"""
        \scp,snd[0]
        \l,"clip.ogg"
        \p2,0
        \v,128,100
        \p2,-2
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [root, clip]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForMedia, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertFalse(machine.soundPlaybackPreservesPosition)
        let channel = try XCTUnwrap(machine.soundPlaybackChannel)
        let firstStep = try XCTUnwrap(machine.activeStreamPlaybackSnapshots[channel]?.step)
        try machine.acknowledgeSoundPlayback()
        while machine.phase == .ready {
            if machine.step()?.action == "sound_v_candidate" { break }
        }
        let change = try XCTUnwrap(machine.takeSoundVolumeChanges()[channel])
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForMedia, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertTrue(machine.soundPlaybackPreservesPosition)
        XCTAssertEqual(machine.soundPlaybackRepeatCount, -1)
        XCTAssertEqual(machine.activeStreamPlaybackSnapshots[channel]?.step, firstStep)
        try machine.acknowledgeSoundPlayback()
        XCTAssertTrue(machine.acknowledgeSoundControlChange(change, channel: channel, kind: .volume))
    }

    func testTitle03PanIgnoresThirdTimingOperandOnlyInTitle03Profile() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-title03-pan-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        ogg[5] = 2; ogg[26] = 1; ogg.append(30)
        ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
        try ogg.write(to: directory.appendingPathComponent("clip.ogg"))
        let script = #"""
        \scp,snd[0]
        \l,"clip.ogg"
        \p,0
        \pan,64,300,700
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [root, clip]))
        func panChange(profile: ScriptMachine.NativeCommandProfile) throws -> ScriptMachine.SoundControlChange {
            var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                            allowExperimental: true, repository: repository)
            machine.nativeCommandProfile = profile
            try machine.run()
            XCTAssertEqual(machine.phase, .waitingForMedia, machine.summary.stopReason ?? "unexpected phase")
            try machine.acknowledgeSoundPlayback()
            try machine.run()
            return try XCTUnwrap(machine.takeSoundPanChanges()[ScriptStorage.soundHandle])
        }
        let title03 = try panChange(profile: .title03)
        XCTAssertEqual(title03.target, 64)
        XCTAssertEqual(title03.duration, 300)
        XCTAssertEqual(title03.delay, 0)
        let sharedSeries = try panChange(profile: .sharedSeries)
        XCTAssertEqual(sharedSeries.target, 64)
        XCTAssertEqual(sharedSeries.duration, 300)
        XCTAssertEqual(sharedSeries.delay, 700)
    }

    func testStreamDurationQueryAcceptsMatchingHostPlaybackProbe() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-stream-duration-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        ogg[5] = 2; ogg[26] = 1; ogg.append(30)
        ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
        try ogg.write(to: directory.appendingPathComponent("clip.ogg"))
        let script = #"""
        \gvar,int,Duration,Position
        \scp,snd[0]
        \l,"clip.ogg"
        \p
        \?tt
        \cal,Duration=ResultInt[0]
        \?sk
        \cal,Position=ResultInt[0]
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [root, clip]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        machine.allowLiveSoundPositionQuery = true
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForMedia, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(machine.activeSoundChannels.count, 1)
        try machine.acknowledgeSoundPlayback(durationMilliseconds: 12_345)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForSoundPosition, machine.summary.stopReason ?? "unexpected phase")
        let positionRequest = try XCTUnwrap(machine.soundPositionRequest)
        try machine.acknowledgeSoundPosition(4_321, for: positionRequest)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try machine.value(named: "Duration"), .integer(12_345))
        XCTAssertEqual(try machine.value(named: "Position"), .integer(4_321))
    }

    func testLiveSoundSeekSurvivesSnapshotConsumptionBeforeHostAcknowledgement() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-stream-seek-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        ogg[5] = 2; ogg[26] = 1; ogg.append(30)
        ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
        try ogg.write(to: directory.appendingPathComponent("clip.ogg"))
        let script = #"""
        \scp,snd[0]
        \l,"clip.ogg"
        \p
        \sk,1500
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [root, clip]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        machine.allowLiveSoundPositionQuery = true
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForMedia, machine.summary.stopReason ?? "unexpected phase")
        try machine.acknowledgeSoundPlayback(durationMilliseconds: 12_345)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForSoundSeek, machine.summary.stopReason ?? "unexpected phase")
        let request = try XCTUnwrap(machine.soundSeekRequest)
        let channel = try XCTUnwrap(machine.activeSoundChannels.first)
        XCTAssertEqual(machine.takeActiveSoundSeeks()[channel], 1_500)
        XCTAssertNoThrow(try machine.acknowledgeSoundSeek(request))
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
    }

    func testStreamLoadNameQueryPreservesRequestedSpellingAndReset() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-stream-name-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        ogg[5] = 2; ogg[26] = 1; ogg.append(30)
        ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
        try ogg.write(to: directory.appendingPathComponent("clip.ogg"))
        let script = #"""
        \gvar,str,Before,Loaded,After,Filter,ResetFilter
        \scp,snd[0]
        \?l
        \cal,Before=ResultStr[0]
        \l,"CLIP.OGG"
        \?l
        \cal,Loaded=ResultStr[0]
        \fo,"candidate-filter"
        \?fo
        \cal,Filter=ResultStr[0]
        \i
        \?l
        \cal,After=ResultStr[0]
        \?fo
        \cal,ResetFilter=ResultStr[0]
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [root, clip]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try machine.value(named: "Before"), .string(""))
        XCTAssertEqual(try machine.value(named: "Loaded"), .string("CLIP.OGG"))
        XCTAssertEqual(try machine.value(named: "After"), .string(""))
        XCTAssertEqual(try machine.value(named: "Filter"), .string("candidate-filter"))
        XCTAssertEqual(try machine.value(named: "ResetFilter"), .string(""))
    }

    func testLiveStreamFilterIssueRetainsTransientActiveChange() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-stream-filter-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        ogg[5] = 2; ogg[26] = 1; ogg.append(30)
        ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
        try ogg.write(to: directory.appendingPathComponent("clip.ogg"))
        let script = #"""
        \scp,snd[0]
        \l,"clip.ogg"
        \fo,"pending"
        \fo,""
        \fo,"volume,vol:150"
        \fo,"volume,pan:25"
        \p
        \fo,"candidate-filter"
        \fo,""
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [root, clip]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForMedia)
        XCTAssertEqual(machine.researchLiveStreamFilterIssue, "live_audio_stream_filter_application_unverified")
        let volume = try XCTUnwrap(machine.researchActiveAudioSnapshots.first?.volumeFilterCandidate)
        XCTAssertEqual(volume, .init(volume: 150, pan: 25, range: 200))
        let channel = try XCTUnwrap(machine.soundPlaybackChannel)
        XCTAssertNil(machine.researchLiveStreamFilterIssue(accepting: [channel: volume]))
        XCTAssertNotNil(machine.researchLiveStreamFilterIssue(accepting: [channel: .init()]))
        try machine.acknowledgeSoundPlayback()
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertEqual(machine.researchLiveStreamFilterIssue, "live_audio_stream_filter_application_unverified")
        XCTAssertNotNil(machine.researchLiveStreamFilterIssue(accepting: [channel: volume]))

        let liveScript = script.replacingOccurrences(of: "candidate-filter", with: "volume,pan:75")
        let liveSource = Data([0xef, 0xbb, 0xbf]) + Data(liveScript.utf8)
        let liveRoot = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: liveSource.sha256Hex)
        let liveRepository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [liveRoot, clip]))
        var live = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: liveSource, relativePath: "root.s")),
                                     allowExperimental: true, repository: liveRepository)
        live.allowLiveSoundFilterHandoff = true
        try live.run()
        try live.acknowledgeSoundPlayback()
        try live.run()
        XCTAssertEqual(live.phase, .waitingForSoundFilter)
        let request = try XCTUnwrap(live.soundFilterRequest)
        XCTAssertEqual(request.previous, .init(volume: 150, pan: 25, range: 200))
        XCTAssertEqual(request.updated, .init(volume: 150, pan: 75, range: 200))
        let invalid = ScriptMachine.SoundFilterRequest(channel: request.channel, source: request.source,
            playbackStep: request.playbackStep, previous: request.previous, updated: .init(), previousChain: nil)
        XCTAssertThrowsError(try live.acknowledgeSoundFilter(invalid))
        try live.acknowledgeSoundFilter(request)
        try live.run()
        XCTAssertEqual(live.phase, .waitingForSoundFilter)
        let cleared = try XCTUnwrap(live.soundFilterRequest)
        XCTAssertNil(cleared.updated)
        try live.acknowledgeSoundFilter(cleared)
        try live.run()
        XCTAssertEqual(live.phase, .waiting)
        XCTAssertNil(live.researchLiveStreamFilterIssue)
    }

    func testLiveStreamSwapRequiresMatchingHostAcknowledgement() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-stream-swap-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        ogg[5] = 2; ogg[26] = 1; ogg.append(30)
        ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
        try ogg.write(to: directory.appendingPathComponent("clip.ogg"))
        let script = #"""
        \scp,snd[0]
        \l,"clip.ogg"
        \v,192,400,100
        \pan,-80,600,100
        \p
        \swap,snd[0],snd[1]
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [root, clip]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        machine.allowLiveSoundSwapHandoff = true
        try machine.run()
        let originalChannel = try XCTUnwrap(machine.soundPlaybackChannel)
        let original = try XCTUnwrap(machine.activeStreamPlaybackSnapshots[originalChannel])
        try machine.acknowledgeSoundPlayback()
        let volume = try XCTUnwrap(machine.takeSoundVolumeChanges()[originalChannel])
        let pan = try XCTUnwrap(machine.takeSoundPanChanges()[originalChannel])
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForSoundSwap)
        let request = try XCTUnwrap(machine.soundSwapRequest)
        XCTAssertEqual(request.first, originalChannel)
        XCTAssertEqual(machine.streamChannelTransitions.last?.action, "sound_channel_swap_candidate")
        XCTAssertEqual(machine.streamChannelTransitions.last?.before, [0])
        XCTAssertEqual(machine.streamChannelTransitions.last?.after, [1])
        XCTAssertEqual(machine.streamChannelTransitions.last?.swappedHandles, [request.first, request.second])
        let (capturedTransitions, omittedTransitions) = machine.takeStreamChannelTransitions()
        XCTAssertEqual(capturedTransitions.last?.action, "sound_channel_swap_candidate")
        XCTAssertEqual(omittedTransitions, 0)
        XCTAssertTrue(machine.streamChannelTransitions.isEmpty)
        XCTAssertEqual(machine.streamChannelTransitionsOmitted, 0)
        XCTAssertNil(machine.activeStreamPlaybackSnapshots[request.first])
        XCTAssertEqual(machine.activeStreamPlaybackSnapshots[request.second]?.source, original.source)
        XCTAssertEqual(machine.activeStreamPlaybackSnapshots[request.second]?.step, original.step)
        XCTAssertThrowsError(try machine.acknowledgeSoundSwap(.init(first: request.second, second: request.first)))
        XCTAssertEqual(machine.phase, .waitingForSoundSwap)
        try machine.acknowledgeSoundSwap(request)
        XCTAssertFalse(machine.acknowledgeSoundControlChange(volume, channel: request.first, kind: .volume))
        XCTAssertFalse(machine.acknowledgeSoundControlChange(pan, channel: request.first, kind: .pan))
        XCTAssertTrue(machine.acknowledgeSoundControlChange(volume, channel: request.second, kind: .volume))
        XCTAssertTrue(machine.acknowledgeSoundControlChange(pan, channel: request.second, kind: .pan))
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)

        var defaultMachine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                               allowExperimental: true, repository: repository)
        try defaultMachine.run()
        try defaultMachine.acknowledgeSoundPlayback()
        try defaultMachine.run()
        XCTAssertEqual(defaultMachine.phase, .waiting)
        XCTAssertNil(defaultMachine.soundSwapRequest)
    }

    func testDirectSoundRepeatLoadUpdatesTypeWithoutResettingVolume() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-direct-sound-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let wave = Data("RIFF0000WAVE".utf8)
        try wave.write(to: directory.appendingPathComponent("clip.wav"))
        let script = #"""
        \gvar,int,Type,Volume
        \scp,dsnd[12]
        \i
        \l,"clip.wav"
        \vtn,3
        \v,123
        \l,"clip.wav"
        \?vtn
        \cal,Type=ResultInt[0]
        \?v
        \cal,Volume=ResultInt[0]
        \p
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.wav", sourceFile: "clip.wav", sourceSHA256: wave.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [root, clip]))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
            allowExperimental: true, repository: repository)
        try machine.configureHeadlessDirectSound(channelCount: 16, lockMilliseconds: 50)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForMedia, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertFalse(machine.soundPlaybackIsStream)
        XCTAssertEqual(machine.soundPlaybackChannel.flatMap(ScriptMachine.directSoundChannelIndex), 12)
        try machine.acknowledgeSoundPlayback()
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try machine.value(named: "Type"), .integer(2))
        XCTAssertEqual(try machine.value(named: "Volume"), .integer(123))
    }

    func testDirectSoundCooldownUsesSignedWrappingMilliseconds() {
        XCTAssertFalse(DirectSoundTiming.permitsPlayback(now: 149, previous: 100, lockMilliseconds: 50))
        XCTAssertTrue(DirectSoundTiming.permitsPlayback(now: 150, previous: 100, lockMilliseconds: 50))
        XCTAssertTrue(DirectSoundTiming.permitsPlayback(now: 30, previous: UInt32.max - 20, lockMilliseconds: 50))
        XCTAssertFalse(DirectSoundTiming.permitsPlayback(now: 0x80000000, previous: 0, lockMilliseconds: 50))
    }

    func testStreamChannelObservedUpperBound() throws {
        let storage = ScriptStorage()
        guard case .object(let handle) = try storage.readIndexed("snd", 31) else {
            return XCTFail("stream handle expected")
        }
        XCTAssertEqual(ScriptStorage.streamChannelIndex(handle), 31)
        XCTAssertThrowsError(try storage.readIndexed("snd", 32))
    }

    func testMoviePlaybackVolumeUsesConfiguredSlotAndMute() throws {
        var storage = ScriptStorage()
        var movie = ScriptStorage.MovieObject()
        XCTAssertEqual(try storage.effectiveMovieVolume(movie), 256)
        movie.volumeTarget = 5
        movie.volume = 192
        storage.configVoiceValues[5] = 128
        XCTAssertEqual(try storage.effectiveMovieVolume(movie), 96)
        storage.configVoiceModes[5] = 1
        XCTAssertEqual(try storage.effectiveMovieVolume(movie), 0)
        movie.volumeTarget = 32
        XCTAssertThrowsError(try storage.effectiveMovieVolume(movie))

        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-movie-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var page = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        page[5] = 2
        page[26] = 1
        page.append(42)
        var packet = Data([0x80]) + Data("theora".utf8) + Data(repeating: 0, count: 35)
        packet[15] = 5
        packet[18] = 2
        packet[19] = 208
        page.append(packet)
        try page.write(to: directory.appendingPathComponent("clip.ogv"))
        let script = #"""
        \gvar,theora,Movie
        \scp,cfg
        \vtv,5,128
        \scp,Movie
        \i
        \l,"clip.ogv",1
        \vtn,5
        \v,192
        \pp,0,0,0
        \e
        \p
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogv", sourceFile: "clip.ogv", sourceSHA256: page.sha256Hex)
        let catalog = try ScriptModuleCatalog(entries: [root, clip])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: source, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        try machine.run()
        XCTAssertEqual(machine.moviePlaybackRequest?.volume, 96, "\(machine.summary.stopReason ?? "missing request") \(machine.traces.suffix(4))")
    }

    func testStandaloneTheoraImageDimensionsRequireMatchingHeader() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-image-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var page = Data("OggS".utf8) + Data(repeating: 0, count: 23)
        page[5] = 2
        page[26] = 1
        page.append(42)
        var packet = Data([0x80]) + Data("theora".utf8) + Data(repeating: 0, count: 35)
        packet[15] = 5
        packet[18] = 2
        packet[19] = 208
        packet[25] = 30
        packet[29] = 1
        page.append(packet)
        let rate = try ScriptMovieHeader.theoraFrameRate(page)
        XCTAssertEqual(rate.numerator, 30)
        XCTAssertEqual(rate.denominator, 1)
        var invalidRate = page
        invalidRate[invalidRate.count - 42 + 29] = 0
        XCTAssertThrowsError(try ScriptMovieHeader.theoraFrameRate(invalidRate))
        try page.write(to: directory.appendingPathComponent("clip.ogv"))
        let script = #"""
        \gvar,img,Picture
        \gvar,int,Width,Height
        \scp,Picture
        \l,"clip.ogv"
        \?wh
        \cal,Width=ResultInt[0]
        \cal,Height=ResultInt[1]
        \wait,1
        """#
        let source = Data([0xef, 0xbb, 0xbf]) + Data(script.utf8)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let clip = ScriptModuleReference(logicalPath: "clip.ogv", sourceFile: "clip.ogv", sourceSHA256: page.sha256Hex)
        let catalog = try ScriptModuleCatalog(entries: [root, clip])
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "root.s"))
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        var machine = try ScriptMachine(program: program, allowExperimental: true, repository: repository,
                                        imageLoader: { _ in (1280, 720, 1) })
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.summary.stopReason ?? "unexpected phase")
        XCTAssertEqual(try machine.value(named: "Width"), .integer(1280))
        XCTAssertEqual(try machine.value(named: "Height"), .integer(720))
        var mismatched = try ScriptMachine(program: program, allowExperimental: true, repository: repository,
                                           imageLoader: { _ in (640, 720, 1) })
        try mismatched.run()
        XCTAssertEqual(mismatched.summary.stopReason, "theora_image_header_dimensions_mismatch")

        let timingScript = #"""
        \gvar,img,Picture
        \scp,Picture
        \l,"clip.ogv"
        \p,0,0,0
        \wait,1
        \e
        \wait,1
        \d
        \wait,1
        \e
        \wait,1
        """#
        let timingBytes = Data([0xef, 0xbb, 0xbf]) + Data(timingScript.utf8)
        let timingRoot = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: timingBytes.sha256Hex)
        let timingRepository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [timingRoot, clip]))
        var timing = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: timingBytes, relativePath: "root.s")),
                                       allowExperimental: true, repository: timingRepository,
                                       imageLoader: { _ in (1280, 720, 1) })
        try timing.run()
        timing.advanceVisualClock(ticks: 500)
        try timing.advanceClickWait(ticks: 1)
        try timing.run()
        var layer = try XCTUnwrap(timing.staticImageLayers.first)
        XCTAssertEqual(layer.selectedMember, 0)
        XCTAssertEqual(layer.motionElapsedTicks, 0)
        timing.advanceVisualClock(ticks: 200)
        layer = try XCTUnwrap(timing.staticImageLayers.first)
        XCTAssertEqual(layer.motionElapsedTicks, 200)
        try timing.advanceClickWait(ticks: 1)
        try timing.run()
        timing.advanceVisualClock(ticks: 500)
        try timing.advanceClickWait(ticks: 1)
        try timing.run()
        layer = try XCTUnwrap(timing.staticImageLayers.first)
        XCTAssertEqual(layer.motionElapsedTicks, 200)
        timing.advanceVisualClock(ticks: 100)
        XCTAssertEqual(try XCTUnwrap(timing.staticImageLayers.first).motionElapsedTicks, 300)
    }

    func testConfigVolumeAndMuteQueriesRespectSlots() throws {
        let machine = try run(#"""
        \gvar,int,Default,Volume,Missing,Mode,ModeZero
        \scp,cfg
        \?vtv,5
        \cal,Default=ResultInt[0]
        \vtv,5,173
        \?vtv,5
        \cal,Volume=ResultInt[0]
        \?vtv,32
        \cal,Missing=ResultInt[0]
        \vtm,5,7
        \?vtm,5
        \cal,Mode=ResultInt[0]
        \vtm,0,9
        \?vtm,0
        \cal,ModeZero=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(try machine.value(named: "Default"), .integer(256))
        XCTAssertEqual(try machine.value(named: "Volume"), .integer(173))
        XCTAssertEqual(try machine.value(named: "Missing"), .integer(0))
        XCTAssertEqual(try machine.value(named: "Mode"), .integer(7))
        XCTAssertEqual(try machine.value(named: "ModeZero"), .integer(0))
    }

    func testBarLockAndQueryUseExactOne() throws {
        var bar = ScriptStorage.BarObject()
        bar.setImmediatePlacement([0, 0, 0])
        XCTAssertFalse(bar.placementSet)
        bar.setImmediatePlacement([210, 92, 110])
        bar.setImmediatePlacement([210, 92, 110])
        XCTAssertTrue(bar.placementSet)
        bar.setLock(false)
        XCTAssertFalse(bar.lockStateChanged)
        bar.setLock(true)
        bar.setLock(false)
        XCTAssertFalse(bar.locked)
        XCTAssertTrue(bar.lockStateChanged)
        let machine = try run(#"""
        \gvar,int,First,Second,Third
        \gvar,bar,Control
        \scp,Control
        \lk,1
        \?lk
        \cal,First=ResultInt[0]
        \lk,2
        \?lk
        \cal,Second=ResultInt[0]
        \lk,0
        \?lk
        \cal,Third=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(try machine.value(named: "First"), .integer(1))
        XCTAssertEqual(try machine.value(named: "Second"), .integer(0))
        XCTAssertEqual(try machine.value(named: "Third"), .integer(0))
    }

    func testBarPlacementDefaultsOmittedModeToZeroOnTheMacHost() throws {
        let missingArgument = try run(#"""
        \gvar,bar,Control
        \scp,Control
        \p,210,92,110
        \e
        \wait,1
        """#)
        XCTAssertEqual(missingArgument.phase, .waiting)
        XCTAssertNil(missingArgument.stopReason)
        XCTAssertEqual(missingArgument.traces.first(where: { $0.command == "p" })?.action,
                       "bar_placement_default_mode_zero_candidate")
        XCTAssertTrue(missingArgument.traces.contains(where: { $0.command == "wait" }))
        XCTAssertEqual(missingArgument.unrenderedBarSnapshots.first?.placement, [210, 92, 110])
        XCTAssertEqual(missingArgument.unrenderedBarSnapshots.first?.placementSet, true)

        let presentArgument = try run(#"""
        \gvar,bar,Control
        \scp,Control
        \p,210,92,110,0
        \e
        \wait,1
        """#)
        XCTAssertEqual(presentArgument.phase, .waiting)
        XCTAssertEqual(presentArgument.traces.first(where: { $0.command == "p" })?.action,
                       "bar_placement_candidate")
        XCTAssertEqual(presentArgument.unrenderedBarSnapshots.first?.placement, [210, 92, 110])

        let unsupportedMode = try run(#"""
        \gvar,bar,Control
        \scp,Control
        \p,210,92,110,1
        """#)
        XCTAssertEqual(unsupportedMode.summary.stopReason, "bar_animated_placement_unsupported")
    }

    func testBarUserIntegersAndChangeResultConsumption() throws {
        let machine = try run(#"""
        \gvar,int,First,Third
        \gvar,bar,Control
        \scp,Control
        \ui,7,,9
        \?ui
        \cal,First=ResultInt[0],Third=ResultInt[2]
        \wait,1
        """#)
        XCTAssertEqual(try machine.value(named: "First"), .integer(7))
        XCTAssertEqual(try machine.value(named: "Third"), .integer(9))

        var storage = ScriptStorage()
        try storage.declare("Control", category: "gvar", type: "bar")
        guard case .object(let handle) = try storage.read("Control") else { return XCTFail("missing bar") }
        try storage.declare("Second", category: "gvar", type: "bar")
        guard case .object(let second) = try storage.read("Second") else { return XCTFail("missing second bar") }
        storage.bars[second]?.userStrings[0] = "@@!Second"
        storage.bars[second]?.changeCyclesRemaining = 4
        storage.bars[handle]?.userStrings[0] = "@@!Seek"
        storage.bars[handle]?.userIntegers[0] = 37
        storage.bars[handle]?.changeCyclesRemaining = 4
        try storage.setBarChangeResults()
        XCTAssertEqual(try storage.readIndexed("ResultObj", 0), .object(handle))
        XCTAssertEqual(try storage.readIndexed("ResultStr", 0), .string("@@!Seek"))
        XCTAssertEqual(try storage.readIndexed("ResultInt", 0), .integer(37))
        XCTAssertEqual(storage.bars[handle]?.changeCyclesRemaining, 0)
        XCTAssertEqual(storage.bars[second]?.changeCyclesRemaining, 4)
        try storage.setBarChangeResults()
        XCTAssertEqual(try storage.readIndexed("ResultObj", 0), .object(second))
        XCTAssertEqual(try storage.readIndexed("ResultStr", 0), .string("@@!Second"))
        XCTAssertEqual(storage.bars[second]?.changeCyclesRemaining, 0)
        try storage.setBarChangeResults()
        XCTAssertEqual(try storage.readIndexed("ResultObj", 0), .object(ScriptStorage.nullHandle))
    }

    func testEmptyBarChangeQueryWorksInStopCallback() throws {
        let program = try ScriptProgram(document(#"""
        \gvar,int,NoChange
        \stop,@@!OnStop
        \wait,1
        @@!OnStop
        \scp,inp
        \gsc
        \if,ResultObj[0]==null\then
          \cal,NoChange=1
        \end
        \play
        \ret
        """#))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        try machine.run()
        try machine.dispatchStopCallback()
        try machine.run()
        XCTAssertEqual(try machine.value(named: "NoChange"), .integer(1))
    }

    func testStandardKeyScanPreservesPendingPointerClickInStopCallback() throws {
        let program = try ScriptProgram(document(#"""
        \gvar,int,KeyValue,PointerClick
        \stop,@@!OnStop
        \wait,1
        @@!OnStop
        \scp,inp
        \k2,$10002,$1001B
        \cal,KeyValue=ResultInt[0]
        \sc
        \cal,PointerClick=ResultInt[0]
        \play
        \ret
        """#))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        try machine.run()
        XCTAssertEqual(machine.phase, .waitingForEvent)

        try machine.dispatchStopCallback(pointer: (x: 0, y: 0), click: true)
        try machine.run()

        XCTAssertEqual(try machine.value(named: "KeyValue"), .integer(0))
        XCTAssertEqual(try machine.value(named: "PointerClick"), .integer(1))
        XCTAssertTrue(machine.traces.contains { $0.action == "input_key_range_during_pointer_click_candidate" })
    }

    func testBarTracksValueAndEnablesDrawGatesWithoutClaimingRender() throws {
        let machine = try run(#"""
        \gvar,int,Observed,Clamped,Immediate
        \gvar,bar,Control
        \scp,Control
        \mv,10
        \v,20
        \?v
        \cal,Observed=ResultInt[0]
        \vt,100
        \v,8,2
        \?v
        \cal,Immediate=ResultInt[0]
        \p,1,2,3
        \us,"@@!Changed"
        \mv,5
        \?v
        \cal,Clamped=ResultInt[0]
        \e
        """#)
        XCTAssertEqual(try machine.value(named: "Observed"), .integer(10))
        XCTAssertEqual(try machine.value(named: "Immediate"), .integer(8))
        XCTAssertEqual(try machine.value(named: "Clamped"), .integer(5))
        XCTAssertNil(machine.summary.stopReason)
        XCTAssertEqual(machine.unrenderedBarSnapshots.count, 1)
        XCTAssertEqual(machine.unrenderedBarSnapshots.first?.rendering, .unsupported)
        XCTAssertEqual(machine.unrenderedBarSnapshots.first?.pointerInput, .unsupported)
        let transition = try run(#"""
        \gvar,int,Observed
        \gvar,bar,Control
        \scp,Control
        \us,"@@!Changed"
        \vt,100
        \v,1,0
        \?v
        \cal,Observed=ResultInt[0]
        \wait,1
        """#)
        XCTAssertEqual(try transition.value(named: "Observed"), .integer(1))
    }
    func testSourceVisitsAreOptInAndReferenceExecutedRecords() throws {
        let program = try ScriptProgram(document("\\cal,1\n\\cal,2\n"))
        var disabled = try ScriptMachine(program: program, allowExperimental: true)
        try disabled.run()
        XCTAssertNil(disabled.summary.sourceVisits)
        var enabled = try ScriptMachine(program: program, allowExperimental: true)
        enabled.captureSourceVisits = true
        enabled.coverageSourceFile = "owned/scene.s"
        try enabled.run()
        let visits = try XCTUnwrap(enabled.summary.sourceVisits)
        XCTAssertEqual(visits.count, 1)
        XCTAssertEqual(visits[0].firstStep, enabled.traces.first?.sequence)
        XCTAssertEqual(visits[0].firstLocation, enabled.traces.first?.location)
        XCTAssertEqual(visits[0].entries, 1)
        XCTAssertEqual(enabled.summary.sourceVisitsTruncated, false)
        let coverage = try XCTUnwrap(enabled.summary.sourceCoverage)
        XCTAssertEqual(coverage.sourceFile, "owned/scene.s")
        XCTAssertFalse(coverage.truncated)
        XCTAssertEqual(coverage.entries.map(\.location), enabled.traces.filter { $0.recordType == .command }.map(\.location))
        XCTAssertTrue(coverage.entries.allSatisfy { $0.executions == 1 })
    }

    func testFocusedCommandCoverageRetainsUnsupportedHeaderAndSystemScope() throws {
        let program = try ScriptProgram(document("\\scp,sys\n\\tz,7\n\\hdr,1\n"))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        machine.coverageSourceFile = "*"
        try machine.run()

        XCTAssertEqual(machine.phase, .stopped)
        let coverage = try XCTUnwrap(machine.summary.sourceCoverage)
        let focused = coverage.focusedCommandAttempts
        XCTAssertEqual(focused.map(\.command), ["tz", "hdr"])
        let byToken = Dictionary(uniqueKeysWithValues: focused.map { ($0.command, $0) })
        XCTAssertEqual(byToken["tz"]?.attempts, 1)
        XCTAssertEqual(byToken["tz"]?.inferred, 1)
        XCTAssertEqual(byToken["tz"]?.unsupported, 0)
        XCTAssertEqual(byToken["tz"]?.sources.first?.scopeCounts.first?.scopeKinds, ["system"])
        XCTAssertEqual(byToken["hdr"]?.attempts, 1)
        XCTAssertEqual(byToken["hdr"]?.inferred, 0)
        XCTAssertEqual(byToken["hdr"]?.unsupported, 1)
        XCTAssertEqual(byToken["hdr"]?.sources.first?.scopeCounts.first?.scopeKinds, ["system"])
        XCTAssertEqual(coverage.executedMutationTokenCounts["tz"], 1)
        XCTAssertEqual(coverage.executedMutationTokenCounts["hdr"], 0)
    }

    func testReaderAdvanceFastPathPreservesTraceAndCoverage() throws {
        let program = try ScriptProgram(document("@@Start\n\n  \n// comment\n\\cal,1\n"))
        var fast = try ScriptMachine(program: program, allowExperimental: true)
        var reference = fast
        fast.captureSourceVisits = true; reference.captureSourceVisits = true
        fast.coverageSourceFile = "owned/scene.s"; reference.coverageSourceFile = "owned/scene.s"
        reference.allowLabelProgressCandidate = true
        try fast.run(); try reference.run()
        XCTAssertEqual(fast.phase, .finished)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(fast.traces), try encoder.encode(reference.traces))
        XCTAssertEqual(try encoder.encode(fast.summary.sourceCoverage), try encoder.encode(reference.summary.sourceCoverage))
        XCTAssertEqual(try encoder.encode(fast.summary.sourceVisits), try encoder.encode(reference.summary.sourceVisits))
    }
    func value(_ text: String, reads: @escaping (String) throws -> ScriptValue = { _ in throw ResourceError.rejected("unbound") }) throws -> ScriptValue {
        try ScriptExpression.parse(text).evaluate(read: reads,write: { _,_ in throw ResourceError.rejected("unexpected_write") })
    }

    func testRepeatedExpressionParsingPreservesCurrentValuesAndLiteralBytes() throws {
        XCTAssertEqual(try value("count + 1", reads: { _ in .integer(2) }), .integer(3))
        XCTAssertEqual(try value("count + 1", reads: { _ in .integer(7) }), .integer(8))
        for spelling in ["\u{00e9}", "e\u{0301}", "\u{00e9}"] {
            guard case .string(let result) = try value("\"\(spelling)\"") else {
                return XCTFail("Expected a string literal")
            }
            XCTAssertEqual(Array(result.utf8), Array(spelling.utf8))
        }
    }

    func testCP932AliasOriginalByteSpansAndSingleByteExtensions() throws {
        let bytes = Data([0xfa,0x40,0x81,0x60,0x80,0xa0,0xfd,0xfe,0xff])
        let source = try ScriptSource(data: bytes,relativePath: "owned.s")
        XCTAssertEqual(source.scalars.map { $0.value.value }, [0x2170,0xff5e,0x80,0xf8f0,0xf8f1,0xf8f2,0xf8f3])
        XCTAssertEqual(source.scalars.map(\.bytes), [0..<2,2..<4,4..<5,5..<6,6..<7,7..<8,8..<9])
        XCTAssertEqual(source.encodingStatus,.inferred)
    }
    func testUTF16SurrogateBoundariesAndFieldLocations() throws {
        let text = "\\cal,\"字😀\"\r\n\\ret"
        for (bom,encoding) in [(Data([0xff,0xfe]),String.Encoding.utf16LittleEndian),(Data([0xfe,0xff]),.utf16BigEndian)] {
            let data = bom + text.data(using: encoding)!
            let doc = try ScriptDocument(data: data,relativePath: "owned.s")
            let scalar = try XCTUnwrap(doc.source.scalars.first { $0.value.value == 0x1f600 })
            XCTAssertEqual(scalar.bytes.count,4)
            let field = try XCTUnwrap(doc.records.first { $0.command == "cal" }?.fields.first)
            XCTAssertEqual(field.raw,"\"字😀\""); XCTAssertEqual(field.location.byteLength,10)
            XCTAssertEqual(field.location.rangeSHA256,data.subdata(in: field.location.byteOffset..<field.location.byteOffset+field.location.byteLength).sha256Hex)
            XCTAssertEqual(doc.records.first { $0.command == "ret" }?.location.lineNumber,2)
        }
    }
    func testInlineCommandsQuotedBackslashesAndSparseFields() throws {
        let doc = try document("\\sub,@@Own,,\"C:\\owned\\image.png\" \\cal,1\n")
        let commands = doc.records.filter { $0.kind == .command }
        XCTAssertEqual(commands.map(\.command),["sub","cal"])
        XCTAssertEqual(commands[0].fields.count,3); XCTAssertEqual(commands[0].fields[1].raw,"")
        XCTAssertEqual(commands[0].fields[2].value,"C:\\owned\\image.png")
        XCTAssertEqual(commands[0].fields[1].location.byteLength,0)
    }
    func testSignedFieldCounterMatchesReviewedModelNotBracketStack() throws {
        let doc = try document("\\own,(1,2),x \\own,],a,b")
        let rows = doc.records.filter { $0.kind == .command }
        XCTAssertEqual(rows[0].fields.map(\.raw),["(1,2)","x"])
        XCTAssertEqual(rows[1].fields.map(\.raw),["]","a","b"])
    }
    func testSourceRecordCoverageIncludesBOMLayoutAndBlankRuns() throws {
        let doc = try document("\n \n@@Own\r\n  \\cal,1  \\cal,2\r\n\n")
        var cursor = 0
        for record in doc.records {
            XCTAssertEqual(record.location.byteOffset,cursor)
            cursor += record.location.byteLength
        }
        XCTAssertEqual(cursor,doc.source.data.count)
        XCTAssertEqual(doc.records.first { $0.kind == .empty }?.lineCount,2)
        XCTAssertEqual(doc.records.first?.kind,.bom)
    }
    func testInvalidEncodingsControlsPathsQuotesAndFieldCapsAreRejected() throws {
        for data in [Data([0x81]),Data([0x81,0x7f]),Data([0xff,0xfe,0x00]),Data([0xff,0xfe,0x00,0xd8]),Data([0x00]),Data([0xef,0xbb,0xbf,0xff])] {
            XCTAssertThrowsError(try ScriptDocument(data: data,relativePath: "owned.s"))
        }
        XCTAssertThrowsError(try ScriptDocument(data: Data(),relativePath: "../owned.s"))
        XCTAssertThrowsError(try document("\\cal,\"unclosed"))
        XCTAssertThrowsError(try document("\\own," + Array(repeating: "x",count: 4096).joined(separator: ",")))
        XCTAssertThrowsError(try document("\\own," + String(repeating: "(",count: 65)))
    }
    func testEmptyAndBOMOnlySourcesRemainDistinct() throws {
        XCTAssertTrue(try ScriptDocument(data: Data(),relativePath: "owned.s").records.isEmpty)
        XCTAssertEqual(try ScriptDocument(data: Data([0xff,0xfe]),relativePath: "owned.s").records.map(\.kind),[.bom])
    }
    func testSingleLineFragmentBudgetIsEnforcedBeforeBuildingAllRecords() throws {
        XCTAssertThrowsError(try document(String(repeating: "\\x",count: 200_001))) { error in
            XCTAssertEqual(String(describing: error),"script_fragment_limit")
        }
    }
    func testIntegerLiteralBoundariesAndHexBits() throws {
        XCTAssertEqual(try ScriptExpression.integerLiteral("$FFFFFFFF"),-1)
        XCTAssertEqual(try ScriptExpression.integerLiteral("-$FFFFFFFF"),1)
        XCTAssertEqual(try value("-2147483648"),.integer(.min))
        for raw in ["2147483648","4294967295","$100000000","12x","0x",""] {
            XCTAssertThrowsError(try ScriptExpression.integerLiteral(raw))
        }
    }
    func testOperatorGroupsAndLeftAssociationAreNotHostLanguageDefaults() throws {
        XCTAssertEqual(try value("1||0&&0"),.integer(0))
        XCTAssertEqual(try value("8^3&1"),.integer(1))
        XCTAssertEqual(try value("10-3-2"),.integer(5))
        XCTAssertEqual(try value("2+3*4"),.integer(14))
    }
    func testLogicalOperatorsEagerlyResolveBothSidesAndRequireOne() throws {
        var reads: [String] = []
        XCTAssertEqual(try value("a&&b",reads: { reads.append($0); return .integer($0 == "a" ? 0 : 1) }),.integer(0))
        XCTAssertEqual(reads,["a","b"])
        XCTAssertEqual(try value("2||0"),.integer(0))
        XCTAssertThrowsError(try value("0&&unbound"))
    }
    func testUnsafeOrUnreviewedExpressionFormsNeverSilentlyCoerce() throws {
        for text in ["","x++","++x","a[0][0]","a.b","fn(1)","x=(y=1)","(x=1)+x","^1"] {
            XCTAssertThrowsError(try ScriptExpression.parse(text),text)
        }
        for text in ["2147483647+1","1/0","-2147483648/-1","1.5"] {
            XCTAssertThrowsError(try value(text),text)
        }
        XCTAssertEqual(try value("\"a\"+\"b\""), .string("ab"))
        XCTAssertThrowsError(try ScriptExpression.parse(Array(repeating: "1",count: 100).joined(separator: "+")))
    }
    func testLeftShiftUsesX86CountMask() throws {
        XCTAssertEqual(try value("1<<34"), .integer(4))
    }
    func testAssignmentReturnsOneAndNeedsAnExistingTypedScalar() throws {
        let machine = try run("\\var,int,count\n\\cal,count=7")
        XCTAssertEqual(try machine.value(named: "COUNT"),.integer(7)); XCTAssertEqual(machine.lastResult,.integer(1))
        XCTAssertEqual(try run("\\cal,count=7").stopReason,"assignment_target_not_declared")
        let mismatch = try run("\\var,int,count\n\\cal,count=\"private content\"")
        XCTAssertEqual(mismatch.phase,.finished); XCTAssertEqual(try mismatch.value(named: "count"),.integer(0))
    }
    func testRedeclarationKeepsExistingVisibleBindingAndCategory() throws {
        let machine = try run("\\svar,int,x\n\\cal,x=1\n\\gvar,int,x\n\\cal,x=2\n\\var,int,x\n\\cal,x=3")
        XCTAssertEqual(try machine.value(named: "x"),.integer(3))
        XCTAssertEqual(machine.summary.variableCounts,["system":1,"global":0,"all_local_frames":0])
    }
    func testHashSigilIsRetainedAsPartOfScalarIdentity() throws {
        let machine = try run("\\svar,int,#counter\n\\cal,#counter=#counter+1\n\\var,int,counter\n\\cal,counter=9")
        XCTAssertEqual(try machine.value(named: "#COUNTER"),.integer(1))
        XCTAssertEqual(try machine.value(named: "counter"),.integer(9))
    }
    func testLabelLogInitializePreservesValuesAndUnknownReadStatusStops() throws {
        let machine = try run(#"""
        \gvar,int,Found,Missing,Empty
        \scp,llog
        \lk,1
        \s,"MiXeD",321
        \i
        \?g,"mixed"
        \cal,Found=ResultInt[0]
        \?g,"absent"
        \cal,Missing=ResultInt[0]
        \s,"",7
        \?g,""
        \cal,Empty=ResultInt[0]
        \?k2
        """#)
        XCTAssertEqual(try machine.value(named: "Found"), .integer(321))
        XCTAssertEqual(try machine.value(named: "Missing"), .integer(-1))
        XCTAssertEqual(try machine.value(named: "Empty"), .integer(-1))
        XCTAssertEqual(machine.stopReason, "label_read_status_unsupported")
        let unsupportedFresh = try run("\\scp,llog\n\\?k2")
        XCTAssertEqual(unsupportedFresh.stopReason, "label_read_status_unsupported")
        let document = try ScriptDocument(data: Data("\\scp,llog\n\\?k2".utf8), relativePath: "fresh.s")
        var research = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true)
        research.allowLabelHistoryCandidate = true
        try research.run()
        XCTAssertEqual(research.stopReason, "label_read_status_context_unsupported")
        XCTAssertFalse(research.traces.contains { $0.action == "label_read_status_missing_key_candidate" })
    }
    func testMissingLabelReadStatusUsesOnlyResolvableCurrentLabel() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/fresh-label-read-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data("@@Scene\n\\scp,llog\n\\s,\"unrelated\",123\n\\?k2\n\\gvar,int,status\n\\cal,status=ResultInt[0]\n".utf8)
        let document = try ScriptDocument(data: source, relativePath: "scenario/root.s")
        let reference = ScriptModuleReference(logicalPath: "scenario/root.s", sourceFile: "scenario/root.s", sourceSHA256: source.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [reference]))
        var machine = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true, repository: repository)
        try machine.run()

        XCTAssertEqual(machine.phase, .finished, machine.stopReason ?? "no stop reason")
        XCTAssertEqual(try machine.value(named: "status"), .integer(0))
        XCTAssertTrue(machine.traces.contains { $0.action == "label_read_status_missing_key_candidate" })
    }
    func testExplicitLabelReadCandidateIncludesUniqueInternalLabel() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/internal-label-read-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data(#"""
        @@!Internal
        \gvar,int,status
        \scp,llog
        \s,"scenario\root.s@@!Internal",100
        \?k2
        \cal,status=ResultInt[0]
        \wait,1
        """#.utf8)
        let document = try ScriptDocument(data: source, relativePath: "scenario/root.s")
        let reference = ScriptModuleReference(logicalPath: "scenario/root.s", sourceFile: "scenario/root.s",
                                              sourceSHA256: source.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
            catalog: ScriptModuleCatalog(entries: [reference]))
        var strict = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true,
                                       repository: repository)
        try strict.run()
        XCTAssertEqual(strict.stopReason, "label_read_status_unsupported")

        var research = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true,
                                         repository: repository)
        research.allowLabelHistoryCandidate = true
        try research.run()
        XCTAssertEqual(research.phase, .waiting, research.stopReason ?? "no stop reason")
        XCTAssertEqual(try research.value(named: "status"), .integer(1))
        XCTAssertTrue(research.traces.contains { $0.action == "label_read_status_context_candidate" })
    }
    func testPendingSentenceBlankPrefixAfterCommand() throws {
        let machine = try run(#"""
        @@Root
        \gvar,int,Imo_SentenceFlag,Calls
        \scp,rep
        \nt,"\subp,@@!Blank"
        \scp,
        \cal,Imo_SentenceFlag=1
        \cal,Calls=2

        \jmp,@@!Done
        @@!Blank
        \cal,Calls=Calls+1
        \cal,Imo_SentenceFlag=0
        \ret
        @@!Done
        """#)
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertEqual(try machine.value(named: "Calls"), .integer(3))
        XCTAssertTrue(machine.traces.contains { $0.action == "blank_line_prefix_call_candidate" })
        let internalLabel = try run(#"""
        @@!Root
        \gvar,int,Imo_SentenceFlag,Calls
        \scp,rep
        \nt,"\subp,@@!Blank"
        \scp,
        \cal,Imo_SentenceFlag=1

        \cal,Imo_SentenceFlag=0
        \jmp,@@!Done
        @@!Blank
        \cal,Calls=1
        \ret
        @@!Done
        """#)
        XCTAssertEqual(internalLabel.phase, .finished)
        XCTAssertEqual(try internalLabel.value(named: "Calls"), .integer(0))
        XCTAssertFalse(internalLabel.traces.contains { $0.action == "blank_line_prefix_call_candidate" })
        let noSentenceFlag = try run(#"""
        @@Root
        \gvar,int,Calls
        \scp,rep
        \nt,"\subp,@@!Blank"
        \scp,

        \jmp,@@!Done
        @@!Blank
        \cal,Calls=Calls+1
        \ret
        @@!Done
        """#)
        XCTAssertEqual(noSentenceFlag.phase, .finished)
        XCTAssertEqual(try noSentenceFlag.value(named: "Calls"), .integer(1))
        let recursive = try run(#"""
        @@Root
        \gvar,int,Calls
        \scp,rep
        \nt,"\subp,@@Blank"
        \scp,

        \jmp,@@!Done
        @@Blank
        \cal,Calls=Calls+1

        \ret
        @@!Done
        """#)
        XCTAssertEqual(recursive.stopReason, "blank_line_prefix_recursive_unsupported")
    }
    func testRepeatedBlankPrefixUsesDistinctPhysicalLines() throws {
        let machine = try run(#"""
        @@Root
        \gvar,int,Imo_SentenceFlag,Calls
        \scp,rep
        \nt,"\subp,@@!Blank"
        \scp,
        \cal,Imo_SentenceFlag=1



        \jmp,@@!Done
        @@!Blank
        \if,Imo_SentenceFlag==0\then
        \ret
        \end
        \cal,Calls=Calls+1
        \if,Calls==2\then
        \cal,Imo_SentenceFlag=0
        \end
        \ret
        @@!Done
        """#)
        let calls = machine.traces.filter { $0.action == "blank_line_prefix_call_candidate" }
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertEqual(try machine.value(named: "Calls"), .integer(2))
        XCTAssertEqual(calls.count, 3)
        if calls.count == 3 {
            XCTAssertEqual(calls[1].location.lineNumber, calls[0].location.lineNumber + 1)
            XCTAssertEqual(calls[2].location.lineNumber, calls[1].location.lineNumber + 1)
            XCTAssertGreaterThan(calls[1].location.byteOffset, calls[0].location.byteOffset)
        }
    }
    func testFileLogInitializePreservesEntriesUntilExplicitClear() throws {
        let machine = try run(#"""
        \gvar,int,Before,After
        \scp,flog
        \s,"file.s",123
        \lk,1
        \i
        \?g,"file.s"
        \cal,Before=ResultInt[0]
        \cc
        \?g,"file.s"
        \cal,After=ResultInt[0]
        """#)
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertEqual(try machine.value(named: "Before"), .integer(123))
        XCTAssertEqual(try machine.value(named: "After"), .integer(-1))
    }
    func testFileLogPathsNormalizeDeduplicateAndRemove() throws {
        var storage = ScriptStorage()
        try storage.addFileLogPath("Folder/Scene.S")
        try storage.addFileLogPath("folder/scene.s")
        try storage.addFileLogPath("\u{00e9}.s")
        try storage.addFileLogPath("e\u{0301}.s")
        XCTAssertEqual(storage.fileLogPaths.count, 3)
        XCTAssertEqual(storage.fileLogPaths.first, "folder/scene.s")
        storage.removeFileLogPath("FOLDER/SCENE.S")
        storage.removeFileLogPath("missing.s")
        XCTAssertEqual(storage.fileLogPaths.count, 2)
        let machine = try run("\\scp,flog\n\\a,\"Scene.S\"\n\\d,\"scene.s\"")
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertTrue(machine.traces.contains { $0.action == "file_log_path_remove_candidate" })
    }
    func testImageFileLogCandidateMatchesRegisteredPathAndHonorsLock() throws {
        var storage = ScriptStorage()
        try storage.addFileLogPath("CG\\Scene")
        storage.fileLogLocked = false
        let key = Data("cg\\scene\\image.png".utf8)
        XCTAssertEqual(try storage.recordImageFileLogCandidate("CG/Scene/Image.PNG"), .matched)
        try storage.recordImageFileLogCandidate("cg/scene/image.png")
        XCTAssertEqual(storage.fileLogValues[key], 2)
        let snapshot = storage.fileLogPatternSnapshot()
        XCTAssertEqual(snapshot.registeredPaths, 1)
        XCTAssertEqual(snapshot.matchingEntries, 1)
        XCTAssertFalse(snapshot.truncated)
        XCTAssertEqual(try storage.recordImageFileLogCandidate("other/image.png"), .noMatch)
        try storage.recordImageFileLogCandidate("$$$cg/scene/image.png")
        XCTAssertEqual(storage.fileLogValues.count, 1)
        storage.fileLogLocked = true
        XCTAssertEqual(try storage.recordImageFileLogCandidate("cg/scene/image.png"), .locked)
        XCTAssertEqual(storage.fileLogValues[key], 2)
        storage.fileLogLocked = false
        storage.fileLogValues[key] = 0x0fffffff
        try storage.recordImageFileLogCandidate("cg/scene/image.png")
        XCTAssertEqual(storage.fileLogValues[key], 0x0fffffff)
        storage.fileLogValues[key] = -12
        try storage.recordImageFileLogCandidate("cg/scene/image.png")
        XCTAssertEqual(storage.fileLogValues[key], 1)
        var rooted = ScriptStorage()
        try rooted.addFileLogPath("\\\\cg\\scene\\")
        rooted.fileLogLocked = false
        XCTAssertEqual(try rooted.recordImageFileLogCandidate("cg/scene/image.png"), .matched)
        XCTAssertEqual(rooted.fileLogValues[key], 1)
    }
    func testLabelLogClearAndBothLockQueriesUseFileLock() throws {
        let machine = try run(#"""
        \gvar,int,FileLock,LabelLock,AfterClear,ResetLock
        \scp,flog
        \i
        \lk,1
        \?lk
        \cal,FileLock=ResultInt[0]
        \scp,llog
        \lk,0
        \?lk
        \cal,LabelLock=ResultInt[0]
        \s,"entry",17
        \cc
        \?g,"entry"
        \cal,AfterClear=ResultInt[0]
        \scp,flog
        \i
        \?lk
        \cal,ResetLock=ResultInt[0]
        """#)
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertEqual(try machine.value(named: "FileLock"), .integer(1))
        XCTAssertEqual(try machine.value(named: "LabelLock"), .integer(1))
        XCTAssertEqual(try machine.value(named: "AfterClear"), .integer(-1))
        XCTAssertEqual(try machine.value(named: "ResetLock"), .integer(0))
    }
    func testLabelHistoryCountsSimpleIncludeAndRejectsChildLabels() throws {
        func probe(_ childText: String?) throws -> LabelHistoryProbe.Frame {
            let source = try document(childText == nil ? "@@Scene\n\\unknown" : "@@Scene\n@@@child.s\n\\unknown")
            var records = source.records, sources: [Data: ScriptSource] = [:]
            if let childText {
                let child = try ScriptDocument(data: Data(childText.utf8), relativePath: "owned/child.s")
                let marker = try XCTUnwrap(records.firstIndex { $0.kind == .include })
                records.insert(contentsOf: child.records, at: marker + 1)
                sources[Data(child.source.relativePath.utf8)] = child.source
            }
            let expanded = ScriptDocument(expandedSource: source.source, records: records)
            let program = try ScriptProgram(expanded, sources: sources, includesExpanded: true)
            var machine = try ScriptMachine(program: program, allowExperimental: true)
            try machine.run()
            return try XCTUnwrap(machine.labelHistoryProbe.frames.first)
        }
        XCTAssertEqual(try probe(nil).relativeLine, 1)
        XCTAssertEqual(try probe("// one\n\n// two\n").relativeLine, 4)
        let withinChild = try probe("// one\n\\unknown\n")
        XCTAssertEqual(withinChild.nearestLabel?.sourceFile, "owned/scene.s")
        XCTAssertEqual(withinChild.relativeLine, 2)
        XCTAssertNil(try probe("@@Child\n// text\n").relativeLine)
        XCTAssertNil(try probe("@@@nested.s\n// text\n").relativeLine)

        let siblings = try document("@@Scene\n@@@first.s\n@@@second.s\n\\unknown")
        let first = try ScriptDocument(data: Data("// first\n\n\n\n".utf8), relativePath: "owned/first.s")
        let second = try ScriptDocument(data: Data("// second\n\\unknown\n\n".utf8), relativePath: "owned/second.s")
        let children = ["first.s": first, "second.s": second]
        let siblingRecords = siblings.records.flatMap { record in
            if record.kind == .include, let name = record.identifier, let child = children[name] {
                return [record] + child.records
            }
            return [record]
        }
        let siblingProgram = try ScriptProgram(ScriptDocument(expandedSource: siblings.source, records: siblingRecords),
            sources: [Data(first.source.relativePath.utf8): first.source,
                      Data(second.source.relativePath.utf8): second.source], includesExpanded: true)
        let compiled = siblingProgram.document.records
        let siblingAnchor = try XCTUnwrap(compiled.firstIndex { $0.kind == .label })
        let secondCommand = try XCTUnwrap(compiled.firstIndex {
            $0.command == "unknown" && $0.location.sourceFile == second.source.relativePath
        })
        let finalCommand = try XCTUnwrap(compiled.lastIndex { $0.command == "unknown" })
        XCTAssertEqual(siblingProgram.candidateLabelRelativeLine(anchor: siblingAnchor, position: secondCommand), 6)
        XCTAssertEqual(siblingProgram.candidateLabelRelativeLine(anchor: siblingAnchor, position: finalCommand), 8)

        // A foreign record without an include marker is not a simple span,
        // even after execution returns to the anchor's physical source.
        let parent = try document("@@Scene\n\\unknown")
        let child = try ScriptDocument(data: Data("// foreign\n".utf8), relativePath: "owned/child.s")
        var mixed = parent.records
        let label = try XCTUnwrap(mixed.firstIndex { $0.kind == .label })
        mixed.insert(contentsOf: child.records, at: label + 1)
        let expanded = ScriptDocument(expandedSource: parent.source, records: mixed)
        let program = try ScriptProgram(expanded, sources: [Data(child.source.relativePath.utf8): child.source], includesExpanded: true)
        let command = try XCTUnwrap(mixed.lastIndex { $0.command == "unknown" })
        XCTAssertNil(program.candidateLabelRelativeLine(anchor: label, position: command))
    }
    func testLabelProgressRejectsForeignRecordWithoutInclude() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-label-progress-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let parentData = Data("@@Scene\n\\gvar,int,x\n\\cal,x=1\n\\wait,1\n".utf8)
        let parent = try ScriptDocument(data: parentData, relativePath: "root.s")
        let child = try ScriptDocument(data: Data("// foreign\n".utf8), relativePath: "child.s")
        var mixed = parent.records
        let label = try XCTUnwrap(mixed.firstIndex { $0.kind == .label })
        mixed.insert(contentsOf: child.records, at: label + 1)
        let expanded = ScriptDocument(expandedSource: parent.source, records: mixed)
        let program = try ScriptProgram(expanded, sources: [Data("child.s".utf8): child.source], includesExpanded: true)
        let root = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: parentData.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [root]))
        var machine = try ScriptMachine(program: program, allowExperimental: true, repository: repository)
        machine.allowLabelProgressCandidate = true
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertGreaterThan(machine.labelProgressCandidateOutcomes["includeOrForeignSpan"] ?? 0, 0)
        XCTAssertNil(machine.labelProgressCandidateOutcomes["advanced"])
        XCTAssertNil(machine.labelProgressCandidateOutcomes["includeAdvanced"])
    }
    func testBlankLineProgressWaitsForPrefixReturn() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-label-progress-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = Data(#"""
        @@Scene
        \gvar,int,Value
        \scp,rep
        \nt,"\subp,@@!Blank"
        \scp,

        \cal,Value=1
        \wait,1
        @@!Blank
        \wait,1
        \ret
        """#.utf8)
        let document = try ScriptDocument(data: source, relativePath: "root.s")
        let reference = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: ScriptModuleCatalog(entries: [reference]))
        var machine = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true, repository: repository)
        machine.allowLabelProgressCandidate = true
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertEqual(machine.labelHistoryProbe.frames.first { $0.eligibleLabel }?.candidateStoredLine, 5)
        XCTAssertNil(machine.labelProgressReturnOutcomes["advanced"])
        try machine.advanceClickWait(ticks: 1)
        var returned = false
        for _ in 0..<8 {
            guard let item = machine.step() else { break }
            if item.action == "local_return" { returned = true; break }
        }
        XCTAssertTrue(returned)
        XCTAssertEqual(machine.labelHistoryProbe.frames.first { $0.eligibleLabel }?.candidateStoredLine, 6)
        XCTAssertEqual(machine.labelProgressReturnOutcomes["advanced"], 1)
    }
    func testExactOneBranchesAndAllSkippedRecordsAreAccountedFor() throws {
        for condition in [0,1,2,-1] {
            let machine = try run("\\var,int,x\n\\if,\(condition)\\then\n\\cal,x=7\n\\else\n\\cal,x=9\n\\end")
            XCTAssertEqual(machine.phase,.finished)
            XCTAssertEqual(try machine.value(named: "x"),.integer(condition == 1 ? 7 : 9))
            XCTAssertTrue(machine.traces.contains { $0.skipped != nil })
        }
    }
    func testNestedInactiveUnknownsAreRecordedWithoutBeingExecuted() throws {
        let machine = try run("\\var,int,x\n\\if,0\\then\n\\unknown,opaque\n\\if,1\\then\n\\cal,x=100\n\\end\n\\else\n\\cal,x=9\n\\end")
        XCTAssertEqual(machine.phase,.finished); XCTAssertEqual(try machine.value(named: "x"),.integer(9))
        XCTAssertTrue(machine.traces.contains { ($0.skipped?.recordTypes["command"] ?? 0) >= 5 })
        XCTAssertFalse(machine.traces.contains { $0.command == "unknown" })
    }
    func testInactiveBranchAcrossAnIncludeRetainsEachSourceRange() throws {
        let parent = try document("\\var,int,x\n\\if,0\\then\n@@@child.s\n\\end\n\\cal,x=9")
        let child = try ScriptDocument(data: Data("\\cal,x=100\n".utf8), relativePath: "owned/child.s")
        var records = parent.records
        let marker = try XCTUnwrap(records.firstIndex { $0.kind == .include })
        records.insert(contentsOf: child.records, at: marker + 1)
        let expanded = ScriptDocument(expandedSource: parent.source, records: records)
        let program = try ScriptProgram(expanded, sources: [Data(child.source.relativePath.utf8): child.source],
                                        includesExpanded: true)
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        try machine.run()
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertEqual(try machine.value(named: "x"), .integer(9))
        let trace = try XCTUnwrap(machine.traces.first { $0.action == "if_not_exact_one" })
        let spans = try XCTUnwrap(trace.skippedSpans)
        XCTAssertEqual(spans.map { $0.location.sourceFile },
                       [parent.source.relativePath, child.source.relativePath, parent.source.relativePath])
        XCTAssertEqual(spans[1].location.sourceSHA256, child.source.sha256)
        XCTAssertEqual(spans[1].recordTypes["command"], 1)
    }
    func testSameFileCallsReturnToRetainedCallerAndDropCalleeLocals() throws {
        let machine = try run("\\gvar,int,total\n\\var,int,local\n\\cal,total=1\n\\cal,local=42\n\\sub,@@Work\n\\cal,total=total+10\n\\jmp,@@Done\n@@Work\n\\var,int,local\n\\cal,local=7\n\\cal,total=total+1\n\\ret\n@@Done")
        XCTAssertEqual(machine.phase,.finished); XCTAssertEqual(try machine.value(named: "total"),.integer(12))
        XCTAssertEqual(try machine.value(named: "local"),.integer(42)); XCTAssertEqual(machine.summary.callDepth,1)
        XCTAssertTrue(machine.traces.contains { $0.action == "local_return" && $0.target != nil })
    }
    func testCalleeDoesNotInventCallerLocalInheritance() throws {
        let machine = try run("\\var,int,callerOnly\n\\sub,@@Work\n@@Work\n\\cal,callerOnly+1")
        XCTAssertEqual(machine.stopReason,"undefined_or_unbound_scalar"); XCTAssertEqual(machine.summary.callDepth,2)
    }
    func testUnknownCommandAndTextStopAtExactUnchangedPC() throws {
        for text in ["\\mystery,private\n\\cal,1","Original owned prose\n\\cal,1","$owned=unreviewed\n\\cal,1","@@@owned.s\n\\cal,1","^owned,private\n\\cal,1"] {
            var machine = try run(text)
            XCTAssertEqual(machine.phase,.stopped)
            let pc = machine.pc, count = machine.traces.count
            try machine.run(); XCTAssertEqual(machine.pc,pc); XCTAssertEqual(machine.traces.count,count)
            XCTAssertEqual(machine.summary.currentLocation,machine.traces.last?.location)
        }
    }
    func testUnboundScalarSummaryContainsOnlyItsNameDigest() throws {
        let machine = try run("\\cal,missing+1")
        XCTAssertEqual(machine.stopReason, "undefined_or_unbound_scalar")
        XCTAssertEqual(machine.summary.unboundScalarNameSHA256, Data("missing".utf8).sha256Hex)
    }
    func testQuickLoadThreadRequestRetainsItsTarget() throws {
        let machine = try run("\\thrd,1,@@!QuickLoad")
        XCTAssertEqual(machine.phase, .waitingForSystemTask)
        XCTAssertEqual(machine.systemTaskRequest?.entryLabel, "@@!QuickLoad")
        let config = try run("\\thrd,1,@@!Config")
        XCTAssertEqual(config.phase, .waitingForSystemTask)
        XCTAssertEqual(config.systemTaskRequest?.entryLabel, "@@!Config")
        let unsupported = try run("\\thrd,1,@@!Unknown")
        XCTAssertEqual(unsupported.stopReason, "system_task_request_outside_profile")
    }
    func testSystemTaskKeepsExplicitModuleVariantSelection() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/system-task-selection-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let root = Data("\\scp,sys\\n2,3,\"original\"\n\\thrd,1,@@!Config\n".utf8)
        let startup = Data("@@!Config\n\\go,@@Top,\"Script/Config/main.s\"\n".utf8)
        let oldConfig = Data("@@Top\n\\cal,7\n".utf8)
        let selectedConfig = Data("@@Top\n\\cal,8\n".utf8)
        for (name, data) in [("root.s", root), ("sysstartup.s", startup),
                             ("data7.pack/script/config/main.s", oldConfig),
                             ("data8.pack/script/config/main.s", selectedConfig)] {
            let target = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: target)
        }
        let sources = [("root.s", root, "root.s"), ("sysstartup.s", startup, "sysstartup.s"),
                       ("script/config/main.s", oldConfig, "data7.pack/script/config/main.s"),
                       ("script/config/main.s", selectedConfig, "data8.pack/script/config/main.s")]
        var catalog = try ScriptModuleCatalog(entries: sources.map {
            ScriptModuleReference(logicalPath: $0.0, sourceFile: $0.2, sourceSHA256: $0.1.sha256Hex)
        })
        try catalog.select(sourceFile: "data8.pack/script/config/main.s")
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        let machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: root, relativePath: "root.s")),
                                       allowExperimental: true, repository: repository)
        var primary = machine
        try primary.run()
        XCTAssertEqual(primary.phase, .waitingForSystemTask)
        var task = try primary.startSystemLoadTask()
        try task.run(stepQuota: 100)
        XCTAssertEqual(task.stopReason, nil)
        XCTAssertEqual(task.program.document.source.relativePath, "data8.pack/script/config/main.s")
    }

    func testSavedNativeResourcePrefixesResolveOnlyUniquePinnedPaths() throws {
        let root = ScriptModuleReference(logicalPath: "script/title/main.s", sourceFile: "data7.pack/script/title/main.s",
                                         sourceSHA256: String(repeating: "a", count: 64))
        let scenario = ScriptModuleReference(logicalPath: "Scenario/本編/next.s", sourceFile: "data8.pack/Scenario/本編/next.s",
                                             sourceSHA256: String(repeating: "b", count: 64))
        var catalog = try ScriptModuleCatalog(entries: [root, scenario])
        try catalog.setNativeResourceSearchPrefixes(["Scenario\\本編\\", "Avg\\"])
        XCTAssertEqual(try catalog.resourcePath("next.s", currentSourceFile: root.sourceFile), "Scenario/本編/next.s")

        let average = ScriptModuleReference(logicalPath: "Avg/next.s", sourceFile: "data7.pack/Avg/next.s",
                                            sourceSHA256: String(repeating: "c", count: 64))
        var ambiguous = try ScriptModuleCatalog(entries: [root, scenario, average])
        try ambiguous.setNativeResourceSearchPrefixes(["Scenario\\本編\\", "Avg\\"])
        XCTAssertThrowsError(try ambiguous.resourcePath("next.s", currentSourceFile: root.sourceFile)) { error in
            guard case ResourceError.rejected(let issue) = error else {
                return XCTFail("expected bounded prefix ambiguity rejection")
            }
            XCTAssertEqual(issue, "native_resource_search_path_ambiguity")
        }
        XCTAssertThrowsError(try ambiguous.setNativeResourceSearchPrefixes(["../outside\\"]))
        XCTAssertThrowsError(try ambiguous.setNativeResourceSearchPrefixes(["\\outside\\"]))
    }
    func testBarLoadAcceptsObservedConfigButtonTrackShape() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/config-bar-load-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data("\\gvar,bar,B\n\\scp,B\n\\l2,\"button.b\",\"track.b\",\"\",0\n\\p,100,200,50\n\\e\n".utf8)
        let button = Data("button-container".utf8)
        let track = Data("track-container".utf8)
        try source.write(to: directory.appendingPathComponent("root.s"))
        try button.write(to: directory.appendingPathComponent("button.b"))
        try track.write(to: directory.appendingPathComponent("track.b"))
        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: source.sha256Hex),
            ScriptModuleReference(logicalPath: "button.b", sourceFile: "button.b", sourceSHA256: button.sha256Hex),
            ScriptModuleReference(logicalPath: "track.b", sourceFile: "track.b", sourceSHA256: track.sha256Hex)
        ])
        let repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "root.s"))
        var machine = try ScriptMachine(program: program, allowExperimental: true, repository: repository,
                                        imageLoader: { _ in (16, 8, 4) })
        try machine.run()
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertTrue(machine.traces.contains { $0.action == "bar_resources_loaded_candidate" })
    }
    func testDeleteLocalScalarRevealsOuterBinding() throws {
        let machine = try run("\\gvar,int,x\n\\cal,x=9\n\\sub,@@Work\n\\jmp,@@Done\n@@Work\n\\var,int,t\n\\cal,t=3\n\\del,t\n\\ret\n@@Done")
        XCTAssertEqual(machine.phase, .finished)
        XCTAssertEqual(try machine.value(named: "x"), .integer(9))
        XCTAssertThrowsError(try machine.value(named: "t"))
    }
    func testQuickLoadTaskStartsWithNativeFilenameDefaults() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/quick-load-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = Data("\\thrd,1,@@!QuickLoad\n".utf8)
        let startup = Data("@@!QuickLoad\n\\cal,_SelectSaveFilename\n\\thrd,0\n".utf8)
        let waiting = Data("\\scp,sys\n\\lk,2\n\\clk,500\n\\cal,7\n".utf8)
        try root.write(to: directory.appendingPathComponent("root.s"))
        try startup.write(to: directory.appendingPathComponent("sysstartup.s"))
        try waiting.write(to: directory.appendingPathComponent("wait.s"))
        let references = [("root.s", root), ("sysstartup.s", startup), ("wait.s", waiting)].map {
            ScriptModuleReference(logicalPath: $0.0, sourceFile: $0.0, sourceSHA256: $0.1.sha256Hex)
        }
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
                                              catalog: ScriptModuleCatalog(entries: references))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: root, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        machine.nativeCommandProfile = .title03
        try machine.run()
        let task = try machine.startSystemLoadTask()
        XCTAssertEqual(task.nativeCommandProfile, .title03)
        XCTAssertEqual(try task.value(named: "_SelectSaveFilename"), .string("SelectSaveData.svd"))
        XCTAssertEqual(try task.value(named: "_QuickSaveFilename"), .string("QuickSaveData.svd"))

        var host = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: waiting, relativePath: "wait.s")),
                                     allowExperimental: true, repository: repository)
        try host.setReadOnlySaveSlots([], directory: SafeDirectory(directory))
        try host.run()
        try host.advanceClickWait(ticks: 150)
        XCTAssertThrowsError(try host.dispatchQuickSave())
        try host.dispatchQuickLoad()
        XCTAssertEqual(host.systemTaskRequest?.entryLabel, "@@!QuickLoad")
        var linked = try host.startSystemLoadTask()
        let pausedScene = try host.pausedSystemTaskScene()
        XCTAssertEqual(pausedScene.phase, .waiting)
        XCTAssertEqual(pausedScene.clickWaitRemaining, 350)
        XCTAssertEqual(host.phase, .waitingForSystemTask)
        try host.runSystemLoadTask(&linked)
        try host.finishSystemLoadTask(linked)
        XCTAssertEqual(host.phase, .waiting)
        XCTAssertEqual(host.clickWaitRemaining, 350)
    }
    func testFailedSystemTaskRestoresSaveMetadataNames() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/system-task-rollback-test/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = Data("\\scp,sys\n\\n2,3,\"original\"\n\\thrd,1,@@!QuickLoad\n".utf8)
        let startup = Data("@@!QuickLoad\n\\scp,sys\n\\n2,3,\"temporary\"\n\\not_a_real_command\n".utf8)
        try root.write(to: directory.appendingPathComponent("root.s"))
        try startup.write(to: directory.appendingPathComponent("sysstartup.s"))
        let references = [("root.s", root), ("sysstartup.s", startup)].map {
            ScriptModuleReference(logicalPath: $0.0, sourceFile: $0.0, sourceSHA256: $0.1.sha256Hex)
        }
        let repository = try ScriptRepository(directory: SafeDirectory(directory),
                                              catalog: ScriptModuleCatalog(entries: references))
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: root, relativePath: "root.s")),
                                        allowExperimental: true, repository: repository)
        try machine.run()
        XCTAssertEqual(machine.nativeSaveMetadata[3], "original")
        var task = try machine.startSystemLoadTask()
        try machine.runSystemLoadTask(&task)
        XCTAssertEqual(task.phase, .stopped)
        XCTAssertEqual(machine.nativeSaveMetadata[3], "temporary")
        XCTAssertTrue(machine.abortSystemLoad())
        XCTAssertEqual(machine.nativeSaveMetadata[3], "original")
    }
    func testVisualDeclarationTypesSurviveUntilDeletion() throws {
        var storage = ScriptStorage()
        for type in ["img", "simg", "btn", "sbtn"] {
            try storage.declare("v_" + type, category: "gvar", type: type)
            guard case .object(let handle) = try storage.read("v_" + type) else {
                return XCTFail("expected visual handle")
            }
            XCTAssertEqual(storage.visualObjectTypes[handle], type)
            try storage.deleteGlobalBinding("v_" + type)
            XCTAssertNil(storage.visualObjectTypes[handle])
        }
    }
    func testObjectAliasKeepsOnlyExplicitReferenceText() throws {
        var storage = ScriptStorage()
        try storage.declare("TableA", category: "gvar", type: "table")
        try storage.declare("AliasA", category: "gvar", type: "obj")
        let key = Data("aliasa".utf8)
        XCTAssertEqual(storage.globalAliasReferences[key]?[0], "")
        try storage.write("AliasA", .string("TableA"))
        XCTAssertEqual(storage.globalAliasReferences[key]?[0], "TableA")
        XCTAssertThrowsError(try storage.write("AliasA", .string("missing")))
        XCTAssertEqual(storage.globalAliasReferences[key]?[0], "TableA")
        let handle = try storage.read("TableA")
        try storage.write("AliasA", handle)
        XCTAssertNil(storage.globalAliasReferences[key]?[0])
        let sound = try storage.readIndexed("snd", 3)
        try storage.write("AliasA", sound)
        guard case .object(let soundHandle) = sound else { return XCTFail("expected sound handle") }
        try storage.recordSoundAliasReference(target: "AliasA", index: 0, soundIndex: 4, handle: soundHandle)
        XCTAssertNil(storage.globalAliasReferences[key]?[0])
        try storage.recordSoundAliasReference(target: "AliasA", index: 0, soundIndex: 3, handle: soundHandle)
        XCTAssertEqual(storage.globalAliasReferences[key]?[0], "snd[3]")
        XCTAssertEqual(storage.recordedSoundAliasIndex(source: "AliasA", index: 0, handle: soundHandle), 3)
        XCTAssertNil(storage.recordedSoundAliasIndex(source: "AliasA", index: 1, handle: soundHandle))
        try storage.declare("LocalAlias", category: "var", type: "obj")
        try storage.write("LocalAlias", sound)
        try storage.recordSoundAliasReference(target: "LocalAlias", index: 0, soundIndex: 3, handle: soundHandle)
        XCTAssertEqual(storage.recordedSoundAliasIndex(source: "LocalAlias", index: 0, handle: soundHandle), 3)
        try storage.declare("NullAlias", category: "gvar", type: "obj")
        let nullKey = Data("nullalias".utf8)
        let emptyTemplate = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0]) + Data(repeating: 0, count: 8)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: emptyTemplate, storage: storage,
            newBindingKeys: [key, nullKey])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedSoundAliases(arrays), 2)
        XCTAssertEqual(try restored.read("AliasA"), sound)
        XCTAssertEqual(try restored.read("NullAlias"), .object(ScriptStorage.nullHandle))
        XCTAssertEqual(restored.savedSoundAliasTexts(key), ["snd[3]"])
        let rewrittenAliases = try SaveVariableArrays.encodeCalValValues(template: encoded, storage: storage)
        XCTAssertEqual(rewrittenAliases, encoded)
        let generatedLocals = try SaveVariableArrays.encodeIndexedLocals(in: Data("tail".utf8), at: 0,
                                                                          frames: storage.frames)
        let localGroup = try SaveVariableArrays(state: generatedLocals.bytes, decodedOffset: 16)
        var restoredLocals = try ScriptStorage.stageSavedGlobalScalars(localGroup)
        XCTAssertEqual(try restoredLocals.stageSavedSoundAliases(localGroup), 1)
        XCTAssertEqual(try restoredLocals.read("LocalAlias"), sound)
        let nextSound = try storage.readIndexed("snd", 4)
        try storage.write("LocalAlias", nextSound)
        guard case .object(let nextHandle) = nextSound else { return XCTFail("expected sound handle") }
        try storage.recordSoundAliasReference(target: "LocalAlias", index: 0, soundIndex: 4, handle: nextHandle)
        let updatedLocals = try SaveVariableArrays.encodeIndexedLocals(in: generatedLocals.bytes, at: 0,
                                                                        frames: storage.frames)
        let updatedGroup = try SaveVariableArrays(state: updatedLocals.bytes, decodedOffset: 16)
        var updatedStorage = try ScriptStorage.stageSavedGlobalScalars(updatedGroup)
        XCTAssertEqual(try updatedStorage.stageSavedSoundAliases(updatedGroup), 1)
        XCTAssertEqual(try updatedStorage.read("LocalAlias"), nextSound)
        XCTAssertEqual(updatedStorage.savedSoundAliasTexts(Data("localalias".utf8)), ["snd[4]"])
        try storage.write("LocalAlias", sound)
        XCTAssertThrowsError(try SaveVariableArrays.encodeIndexedLocals(in: generatedLocals.bytes, at: 0,
                                                                         frames: storage.frames))
        try storage.write("AliasA", sound)
        XCTAssertNil(SaveVariableArrays.generatedBindingType(key, in: storage))
        try storage.deleteGlobalBinding("AliasA")
        XCTAssertNil(storage.globalAliasReferences[key])
    }
    func testLegacyScopeIdentityUsesOwnedScalarNameAndRejectsArrays() throws {
        var storage = ScriptStorage()
        try storage.declare("SceneTable", category: "gvar", type: "table")
        guard case .object(let tableHandle) = try storage.read("SceneTable") else {
            return XCTFail("expected table handle")
        }
        try storage.declare("SceneAlias", category: "gvar", type: "obj")
        try storage.write("SceneAlias", .string("SceneTable"))

        var frame = ScriptFrame(returnIndex: nil)
        frame.tableScope = [tableHandle]
        XCTAssertEqual(try storage.legacyScopeFields(for: frame),
                       ["SceneTable"] + Array(repeating: "", count: 15))

        try storage.declare("ItemTables", category: "gvar", type: "list", count: 2,
                            explicitArray: true)
        guard case .object(let arrayHandle) = try storage.readIndexed("ItemTables", 0) else {
            return XCTFail("expected array object handle")
        }
        frame.tableScope = [arrayHandle]
        XCTAssertThrowsError(try storage.legacyScopeFields(for: frame)) {
            XCTAssertEqual(String(describing: $0), "legacy_scope_write_identity_missing")
        }
    }
    func testMalformedBlocksAliasesNamedReturnsAndCallArgumentsAreNotGuessed() throws {
        for text in ["\\end","\\then","\\if,1\\then"] { XCTAssertThrowsError(try ScriptProgram(document(text))) }
        for text in ["\\subp,@@Work","\\subr,@@Work","\\ret,@@Other","\\sub,@@Work,private","\\go,@@Other,private","\\var,unreviewedType,x"] {
            let machine = try run(text); XCTAssertEqual(machine.phase,.stopped); XCTAssertEqual(machine.summary.callDepth,1)
        }
        XCTAssertEqual(try run("\\ret").stopReason,"root_return_outside_profile")
    }
    func testAmbiguousTargetsAndJumpingAcrossControlScopeAreRejected() throws {
        XCTAssertEqual(try run("\\jmp,@@Same\n@@same\n@@Same").stopReason,"ambiguous_same_file_target")
        XCTAssertEqual(try run("\\jmp,@@Inside\n\\if,1\\then\n@@Inside\n\\end").stopReason,"jump_crosses_control_scope")
        XCTAssertEqual(try run("\\jmp,@@Elsewhere").stopReason,"unresolved_same_file_target")
    }
    func testAtomicFailurePreservesValuesAndConditionalAssignmentsAreExcluded() throws {
        let machine = try run("\\var,int,x\n\\cal,x=9\n\\cal,x=1/0")
        XCTAssertEqual(try machine.value(named: "x"),.integer(9))
        let condition = try run("\\var,int,x\n\\if,x=1\\then\n\\end")
        XCTAssertEqual(condition.stopReason,"assignment_condition_outside_profile")
        XCTAssertEqual(try condition.value(named: "x"),.integer(0))
    }
    func testExplicitOptInAndStepAndRecursionBoundsAreEnforced() throws {
        let program = try ScriptProgram(document("@@Loop\n\\jmp,@@Loop"))
        XCTAssertThrowsError(try ScriptMachine(program: program,allowExperimental: false))
        var looping = try ScriptMachine(program: program,allowExperimental: true,maximumSteps: 8)
        try looping.run(); XCTAssertEqual(looping.traces.count,8); XCTAssertEqual(looping.stopReason,"machine_total_step_limit")
        let recursive = try run("@@Loop\n\\sub,@@Loop",maximumFrames: 2)
        XCTAssertEqual(recursive.stopReason,"call_frame_limit"); XCTAssertEqual(recursive.summary.callDepth,2)
        var stepper = try ScriptMachine(program: program,allowExperimental: true)
        try stepper.run(stepQuota: 1); XCTAssertEqual(stepper.phase,.ready); XCTAssertEqual(stepper.traces.count,1)
        XCTAssertThrowsError(try stepper.run(stepQuota: 0))
    }
    func testEncodedTraceCannotLeakOperandTextOrVariableNames() throws {
        let machine = try run("\\var,int,privateIdentifier\n\\cal,\"Original owned secret sentence\"\n\\unsupported,privateArgument")
        let encoder = JSONEncoder(); let json = String(data: try encoder.encode(machine.summary),encoding: .utf8)!
        for text in ["privateIdentifier","Original owned secret sentence","privateArgument"] { XCTAssertFalse(json.contains(text)) }
        XCTAssertTrue(json.contains("not_tested")); XCTAssertTrue(json.contains("inferred"))
    }
}

extension ScriptTests {
    func testBarHitGeometryCandidateBoundaryAndWinding() {
        let xx: [Float] = [0, 10, 10, 0], yy: [Float] = [0, 0, 10, 10]
        XCTAssertEqual(BarHitGeometry.contains(x: 5, y: 5, vertexX: xx, vertexY: yy), true)
        XCTAssertEqual(BarHitGeometry.contains(x: 0, y: 5, vertexX: xx, vertexY: yy), false)
        XCTAssertEqual(BarHitGeometry.contains(x: 10, y: 5, vertexX: xx, vertexY: yy), false)
        XCTAssertEqual(BarHitGeometry.contains(x: 5, y: 11, vertexX: xx, vertexY: yy), false)
        XCTAssertEqual(BarHitGeometry.contains(x: 5, y: 5, vertexX: xx.reversed(), vertexY: yy.reversed()), false)
        let sx: [Float] = [0, 10, 15, 5], sy: [Float] = [0, 0, 10, 10]
        XCTAssertEqual(BarHitGeometry.contains(x: 2, y: 4, vertexX: sx, vertexY: sy), true)
        XCTAssertNil(BarHitGeometry.contains(x: .nan, y: 4, vertexX: sx, vertexY: sy))
    }

    func testSoundmodeBarPointerCandidateUsesPinnedTrackIdentityAndBounds() {
        XCTAssertEqual(SoundmodeBarPointerCandidate.value(callback: "@@!Seek",
            trackSHA256: "dfa258edcb8c202d7f14a42cc68063a8e48e91d23a9acf831b9f65c59ee97103",
            trackSize: SIMD2(400, 32), origin: SIMD2(210, 92), maximum: 100_000,
            pointer: SIMD2(410, 108)), 50_000)
        XCTAssertEqual(SoundmodeBarPointerCandidate.value(callback: "@@!Volume",
            trackSHA256: "2a49af71474099d1ee9174d4f8f93f49d438f44f102b2f5c88ecc39675012357",
            trackSize: SIMD2(208, 32), origin: SIMD2(700, 92), maximum: 100,
            pointer: SIMD2(804, 108)), 50)
        XCTAssertNil(SoundmodeBarPointerCandidate.value(callback: "@@!Seek",
            trackSHA256: "dfa258edcb8c202d7f14a42cc68063a8e48e91d23a9acf831b9f65c59ee97103",
            trackSize: SIMD2(400, 32), origin: SIMD2(210, 92), maximum: 100_000,
            pointer: SIMD2(210, 108)))
        XCTAssertNil(SoundmodeBarPointerCandidate.value(callback: "@@!Seek",
            trackSHA256: "unknown", trackSize: SIMD2(400, 32), origin: SIMD2(210, 92),
            maximum: 100_000, pointer: SIMD2(410, 108)))
    }
}
