import Foundation
import XCTest
import MangekyouMedia
@testable import MangekyouCore

final class SaveEnvelopeTests: XCTestCase {
    func testLegacyStreamTimeTellWriterUsesSampledSecondsAndZeroForEmptyChannels() throws {
        let recordBytes = 0x521
        let state = Data(repeating: 0, count: recordBytes * 2)
        let candidate = try SaveLegacyAudioBank.replacingTimeTellSeconds(
            [1.25, 0], in: state, recordOffsets: [0, recordBytes])
        func seconds(_ offset: Int) -> Float {
            candidate.withUnsafeBytes {
                Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(
                    fromByteOffset: offset + 0x49d, as: UInt32.self)))
            }
        }
        XCTAssertEqual(seconds(0), 1.25)
        XCTAssertEqual(seconds(recordBytes), 0)
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingTimeTellSeconds(
            [1.25], in: state, recordOffsets: [0, recordBytes]))
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingTimeTellSeconds(
            [Float.nan, 0], in: state, recordOffsets: [0, recordBytes]))
    }

    func testLegacyStreamSampleWriterStoresAll256FloatSlotsAtOffset() throws {
        let recordBytes = 0x521
        var first = [Float](repeating: 1, count: 256)
        first[0] = 0.5
        first[255] = 2
        var second = [Float](repeating: 1, count: 256)
        second[127] = 0.25
        let state = Data(repeating: 0, count: recordBytes * 2)
        let candidate = try SaveLegacyAudioBank.replacingSampleValues(
            [first, second], in: state, recordOffsets: [0, recordBytes])
        func sample(_ record: Int, _ index: Int) -> Float {
            candidate.withUnsafeBytes {
                Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(
                    fromByteOffset: record * recordBytes + 0x91 + index * 4, as: UInt32.self)))
            }
        }
        XCTAssertEqual(sample(0, 0), 0.5)
        XCTAssertEqual(sample(0, 255), 2)
        XCTAssertEqual(sample(1, 127), 0.25)
        XCTAssertEqual(sample(1, 255), 1)
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingSampleValues(
            [[1]], in: state, recordOffsets: [0]))
        var invalid = first
        invalid[42] = .infinity
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingSampleValues(
            [invalid], in: state, recordOffsets: [0]))
    }

    func testLegacyInitializedStreamRecordUsesMappedV5Defaults() {
        let record = SaveLegacyAudioBank.initializedStreamRecord()
        XCTAssertEqual(record.count, 0x521)
        func int32(_ offset: Int) -> Int32 {
            record.withUnsafeBytes {
                Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
            }
        }
        XCTAssertEqual(int32(0x80), 256)
        XCTAssertEqual(int32(0x84), 0)
        XCTAssertEqual(record[0x90], 0)
        XCTAssertEqual(int32(0x499), 0)
        XCTAssertEqual(int32(0x4a1), 0)
        XCTAssertEqual(int32(0x4a5), 0)
        XCTAssertEqual(int32(0x4a9), 0)
        XCTAssertEqual(int32(0x4ad), 0)
        XCTAssertEqual(int32(0x4b1), 0)
        XCTAssertEqual(int32(0x4b5), 3)
        XCTAssertEqual(record[0x4b9], 1)
        XCTAssertEqual(record[0x4ba], 1)
        XCTAssertEqual(int32(0x4bb), 0)
        XCTAssertEqual(int32(0x4bf), 0)
        XCTAssertEqual(int32(0x4c3), 0)
        XCTAssertEqual(int32(0x4c7), 0)
        XCTAssertEqual(int32(0x4cb), 0)
        XCTAssertEqual(int32(0x4cf), 0)
        XCTAssertEqual(int32(0x4d3), 0)
        for index in 0..<256 {
            let sample = record.withUnsafeBytes {
                Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(
                    fromByteOffset: 0x91 + index * 4, as: UInt32.self)))
            }
            XCTAssertEqual(sample, 1)
        }
    }

    func testLegacyStreamSetterOperandWriterStoresSecondV5Arguments() throws {
        let recordBytes = 0x521
        let state = Data(repeating: 0, count: recordBytes * 2)
        let candidate = try SaveLegacyAudioBank.replacingVolumeAndPanSetterArguments(
            [800, 0], panArguments: [0, 500], in: state,
            recordOffsets: [0, recordBytes])
        func int32(_ offset: Int) -> Int32 {
            candidate.withUnsafeBytes {
                Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
            }
        }
        XCTAssertEqual(int32(0x84), 800)
        XCTAssertEqual(int32(0x4b1), 0)
        XCTAssertEqual(int32(recordBytes + 0x84), 0)
        XCTAssertEqual(int32(recordBytes + 0x4b1), 500)
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingVolumeAndPanSetterArguments(
            [800], panArguments: [0], in: state, recordOffsets: [0, recordBytes]))
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingVolumeAndPanSetterArguments(
            [-1], panArguments: [0], in: state, recordOffsets: [0]))
    }

    func testLegacyStreamPlayerFlagWriterStoresBothMappedBytes() throws {
        let recordBytes = 0x521
        let state = Data(repeating: 0, count: recordBytes * 2)
        let candidate = try SaveLegacyAudioBank.replacingPlayerFlags(
            [0, 1], flag501: [1, 0], in: state, recordOffsets: [0, recordBytes])
        XCTAssertEqual(candidate[0x4b9], 0)
        XCTAssertEqual(candidate[0x4ba], 1)
        XCTAssertEqual(candidate[recordBytes + 0x4b9], 1)
        XCTAssertEqual(candidate[recordBytes + 0x4ba], 0)
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingPlayerFlags(
            [1], flag501: [0], in: state, recordOffsets: [0, recordBytes]))
    }

    func testLegacyStreamPlayOptionWriterStoresZeroExtendedDwords() throws {
        let recordBytes = 0x521
        let state = Data(repeating: 0xff, count: recordBytes * 2)
        let candidate = try SaveLegacyAudioBank.replacingPlayOptions(
            [0, 7], option495: [0, 9], in: state, recordOffsets: [0, recordBytes])
        func uint32(_ offset: Int) -> UInt32 {
            candidate.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        XCTAssertEqual(uint32(0x491), 0)
        XCTAssertEqual(uint32(0x495), 0)
        XCTAssertEqual(uint32(recordBytes + 0x491), 7)
        XCTAssertEqual(uint32(recordBytes + 0x495), 9)
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingPlayOptions(
            [1], option495: [0], in: Data(repeating: 0, count: recordBytes), recordOffsets: [1]))
    }

    func testLegacyStreamControlTailWriterStoresMappedFloatAndIntegerFields() throws {
        let recordBytes = 0x521
        let state = Data(repeating: 0xff, count: recordBytes * 2)
        let tails: [SaveLegacyAudioBank.StreamControlTail] = [
            .init(volumeDelaySecondsBits: Float(0.5).bitPattern,
                  volumeDurationSecondsBits: Float(0.8).bitPattern,
                  volumeTargetGain: 22_050,
                  panTargetBits: Float(-0.5).bitPattern,
                  panDurationSecondsBits: Float(0.25).bitPattern,
                  panThirdValue: 0),
            .init(volumeDelaySecondsBits: 0, volumeDurationSecondsBits: 0,
                  volumeTargetGain: 0, panTargetBits: 0,
                  panDurationSecondsBits: 0, panThirdValue: 0)
        ]
        let candidate = try SaveLegacyAudioBank.replacingControlTails(
            tails, in: state, recordOffsets: [0, recordBytes])
        func word(_ offset: Int) -> UInt32 {
            candidate.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
        }
        XCTAssertEqual(word(0x4bf), Float(0.5).bitPattern)
        XCTAssertEqual(word(0x4c3), Float(0.8).bitPattern)
        XCTAssertEqual(word(0x4c7), 22_050)
        XCTAssertEqual(word(0x4cb), Float(-0.5).bitPattern)
        XCTAssertEqual(word(0x4cf), Float(0.25).bitPattern)
        XCTAssertEqual(word(0x4d3), 0)
        XCTAssertEqual(word(recordBytes + 0x4bf), 0)
        XCTAssertThrowsError(try SaveLegacyAudioBank.replacingControlTails(
            [.init(volumeDelaySecondsBits: Float.nan.bitPattern, volumeDurationSecondsBits: 0,
                   volumeTargetGain: 0, panTargetBits: 0, panDurationSecondsBits: 0, panThirdValue: 0)],
            in: Data(repeating: 0, count: recordBytes), recordOffsets: [0]))
    }

    func testThirdTitleModeSevenSamplesBothHalvesAndRoundsMidpoint() {
        var movement = ScriptStorage.PlacementTransition(destination: [100, 0, 0], duration: 1024, elapsed: 256)
        XCTAssertEqual(movement.sampleAxis(from: 0, to: 100, mode: 7), 40.52677, accuracy: 0.0001)
        movement.elapsed = 512
        XCTAssertEqual(movement.sampleSavedAxis(from: 10, to: 11, mode: 7), 11)
        XCTAssertEqual(movement.sampleSavedAxis(from: -10, to: -11, mode: 7), -11)
        movement.elapsed = 768
        XCTAssertEqual(movement.sampleAxis(from: 0, to: 100, mode: 7), 59.47323, accuracy: 0.0001)
    }

    func testLayerClockWordsConvertBetweenSerializedIntegersAndRuntimeFloats() throws {
        let saved: [Int32] = [0, 1, 7, 12345]
        let runtime = SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: saved)
        XCTAssertEqual(runtime.map { Float(bitPattern: UInt32(bitPattern: $0)) }, saved.map(Float.init))
        XCTAssertEqual(try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: runtime), saved)

        let fractional = [Int32(bitPattern: Float(7.5).bitPattern), Int32(bitPattern: Float(8.5).bitPattern)]
        XCTAssertEqual(try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: fractional), [8, 8])
        XCTAssertThrowsError(try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: [Int32(bitPattern: Float.nan.bitPattern)]))
    }

    func testPlainStopWaitThreadAndCallbackRoundTrip() throws {
        let source = Data("@@Start\n\\scp,sys\n\\stop,@@!Imo_MesWaitAutoOnStop\n\\lk,0\n\\scp,\n\\cal,7\n\\clk\n@@!Imo_MesWaitAutoOnStop\n\\play\n\\ret\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "stop.s"))
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Start")
        try live.run()
        XCTAssertEqual(live.phase, .waitingForEvent)
        let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let reader = try SaveReaderCursor(threadState: thread)
        let routine = try XCTUnwrap(reader.routines.last)
        XCTAssertEqual(routine.rawState, 2)
        XCTAssertEqual(routine.waitTime, -1)
        XCTAssertEqual(routine.skipTime, -1)
        let label = try routine.eventLabel.utf16Text(in: thread)
        XCTAssertEqual(label, "@@!Imo_MesWaitAutoOnStop")
        XCTAssertEqual(try routine.eventName.utf16Text(in: thread), "")
        XCTAssertEqual(try routine.scope[0].utf16Text(in: thread), "sys")
        let anchor = program.document.records[0].location
        let position = try program.sourcePosition(for: reader, anchor: anchor)
        try program.validateSavedStop(position, label: label)
        XCTAssertThrowsError(try program.validateSavedStop(position, label: "@@wrong"))
        let successor = try program.savedResumeIndex(position, reader: reader)
        XCTAssertEqual(program.document.records[successor].command, "lk")
        var restoredStorage = ScriptStorage()
        restoredStorage.frames[0].tableScope = [ScriptStorage.systemHandle]
        let suspended = try XCTUnwrap(ScriptMachine.probeSavedCalculations(program: program, index: successor,
            storage: restoredStorage, savedStopLabel: label))
        XCTAssertEqual(suspended.stopReason, "waiting_for_script_event")
        XCTAssertEqual(suspended.eventWait?.kind, "message_auto_wait")
        XCTAssertTrue(suspended.steps.isEmpty)
        let resumed = try XCTUnwrap(ScriptMachine.probeSavedCalculations(program: program, index: successor,
            storage: restoredStorage, savedStopLabel: label, autoWaitClicks: 1))
        XCTAssertEqual(resumed.consumedInput?.autoWaitClicks, 1)
        XCTAssertTrue(resumed.steps.contains { $0.action == "stop_callback_play_candidate" })
        XCTAssertTrue(resumed.steps.contains { $0.command == "cal" })
        XCTAssertTrue(resumed.steps.contains { $0.command == "lk" })
        XCTAssertEqual(resumed.stopReason, "waiting_for_input_or_timer")
        let timed = try ScriptProgram(ScriptDocument(data: Data("@@Start\n\\stop,@@CB,10,10\n@@CB\n\\ret\n".utf8), relativePath: "timed-stop.s"))
        var timedLive = try ScriptMachine(program: timed, allowExperimental: true, entryLabel: "@@Start")
        try timedLive.run()
        XCTAssertThrowsError(try timedLive.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64)))
    }

    func testLegacyTimedWaitThreadAndReaderWriteV5ByteCursor() throws {
        let fixtures: [(path: String, source: String, state: UInt8, integers: [Int32], text: [String])] = [
            ("wait.s", "@@Start\n\\wait,120\n\\ret\n", 3, [120, 120, 0, 0], ["", "", ""]),
            ("click.s", "@@Start\n\\clk\n\\ret\n", 4, [-1, -1, 0, 0], ["", "", ""]),
            ("stop.s", "@@Start\n\\stop,@@Callback\n@@Callback\n\\ret\n", 2,
             [-1, -1, 0, 0], ["", "@@Callback", ""])
        ]
        for fixture in fixtures {
            let program = try ScriptProgram(ScriptDocument(data: Data(fixture.source.utf8),
                                                           relativePath: fixture.path))
            var machine = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Start")
            try machine.run()
            let encoded = try machine.encodeLegacyTimedWaitThreadAndReader(
                readerOpaqueFields: Data(repeating: 0, count: 257))
            let thread = try SaveLegacyThread(state: encoded.thread)
            let root = try XCTUnwrap(thread.routines.first)
            XCTAssertEqual(root.rawState, fixture.state)
            XCTAssertEqual(root.integerFields, fixture.integers)
            XCTAssertEqual(try root.textFields.map { try $0.cp932Text(in: encoded.thread) }, fixture.text)
            XCTAssertEqual(root.controlBlocks.count, 0)

            let combined = encoded.thread + encoded.reader
            let reader = try SaveLegacyReader(state: combined, decodedOffset: thread.nextDecodedOffset)
            XCTAssertEqual(reader.relativeLine, 1)
            XCTAssertEqual(Int(reader.bufferBytePosition), reader.lineBuffer.length)
            XCTAssertEqual(try reader.scriptPath.cp932Text(in: combined), fixture.path)
            XCTAssertEqual(try reader.lineBuffer.cp932Text(in: combined),
                           String(fixture.source.split(separator: "\n")[1]))
            XCTAssertEqual(reader.nextDecodedOffset, combined.count)
        }
    }

    func testLegacyTimedWaitThreadAndReaderWriteNestedCallReturnBlocks() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/legacy-v5-thread-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data("@@Root\n\\sub,@@Caller\n\\ret\n@@Caller\n\\sub,@@Child\n\\ret\n@@Child\n\\wait,9\n\\ret\n".utf8)
        try source.write(to: directory.appendingPathComponent("nested-wait.s"))
        let catalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "nested-wait.s", sourceFile: "nested-wait.s", sourceSHA256: source.sha256Hex)
        ])
        var repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        let program = try repository.load("nested-wait.s")
        var machine = try ScriptMachine(program: program, allowExperimental: true,
            entryLabel: "@@Root", repository: repository)
        try machine.run()

        let encoded = try machine.encodeLegacyTimedWaitThreadAndReader(
            readerOpaqueFields: Data(repeating: 0, count: 257))
        let thread = try SaveLegacyThread(state: encoded.thread)
        XCTAssertEqual(thread.rootRoutines, 3)
        XCTAssertEqual(thread.totalRoutines, 3)
        XCTAssertEqual(thread.controlBlockCount, 2)
        XCTAssertEqual(thread.routines.map(\.rawState), [0, 0, 3])
        XCTAssertEqual(thread.routines.map { $0.controlBlocks.count }, [0, 1, 1])
        for index in 1..<thread.routines.count {
            let block = thread.routines[index].controlBlocks[0]
            XCTAssertEqual(block.runtimeState, 1)
            XCTAssertEqual(try block.firstText.cp932Text(in: encoded.thread), "nested-wait.s")
            XCTAssertGreaterThan(block.firstValue, 0)
            XCTAssertGreaterThan(block.secondValue, 0)
        }

        let reader = try SaveLegacyReader(state: encoded.thread + encoded.reader,
            decodedOffset: thread.nextDecodedOffset)
        XCTAssertEqual(try reader.scriptPath.cp932Text(in: encoded.thread + encoded.reader), "nested-wait.s")
        XCTAssertEqual(try reader.lineBuffer.cp932Text(in: encoded.thread + encoded.reader), "\\wait,9")
        XCTAssertEqual(reader.nextDecodedOffset, encoded.thread.count + encoded.reader.count)
    }

    func testLegacyTimedWaitThreadAndReaderWriteActiveIfCandidateBlock() throws {
        let source = Data("@@Start\n\\if,1\n\\wait,9\n\\end\n\\ret\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "active-if.s"))
        var machine = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Start")
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)

        let encoded = try machine.encodeLegacyTimedWaitThreadAndReader(
            readerOpaqueFields: Data(repeating: 0, count: 257))
        let thread = try SaveLegacyThread(state: encoded.thread)
        XCTAssertEqual(thread.rootRoutines, 1)
        XCTAssertEqual(thread.controlBlockCount, 1)
        let routine = try XCTUnwrap(thread.routines.first)
        XCTAssertEqual(routine.rawState, 3)
        let control = try XCTUnwrap(routine.controlBlocks.first)
        XCTAssertEqual(control.runtimeState, 2)
        XCTAssertEqual(try control.firstText.cp932Text(in: encoded.thread), "active-if.s")
        XCTAssertEqual(try control.secondText.cp932Text(in: encoded.thread), "Start")
        XCTAssertEqual(control.firstValue, 1)
        XCTAssertEqual(control.secondValue, 5)
        XCTAssertEqual(try control.strings.first?.cp932Text(in: encoded.thread), "1")
        XCTAssertTrue(control.strings.dropFirst().allSatisfy { $0.length == 0 })

        let reader = try SaveLegacyReader(state: encoded.thread + encoded.reader,
            decodedOffset: thread.nextDecodedOffset)
        XCTAssertEqual(try reader.scriptPath.cp932Text(in: encoded.thread + encoded.reader), "active-if.s")
        XCTAssertEqual(try reader.lineBuffer.cp932Text(in: encoded.thread + encoded.reader), "\\wait,9")
        XCTAssertEqual(reader.nextDecodedOffset, encoded.thread.count + encoded.reader.count)
    }

    func testLegacyStateRebasesThreadAndReaderWhilePreservingCompleteSuffix() throws {
        func word(_ value: Int32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func scene() -> Data {
            let fixedLength = 0x12a8
            let transitionOffset = fixedLength + 16 * 2 + 32 * 6 + 64 * 2 + 256
            var data = Data(repeating: 0, count: transitionOffset + 4 * 48 + 2)
            data.replaceSubrange(2..<6, with: [0x00, 0x01, 0x00, 0x00])
            data[0xdf2] = 1
            data[0xdf3] = 6
            for index in 0..<4 {
                data.replaceSubrange((transitionOffset + index * 48)..<(transitionOffset + index * 48 + 4),
                                     with: word(3))
            }
            return data
        }
        func inlineList(_ bindingName: String, ownerName: String, lines: [String]) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            var record = try fixed + ansi(bindingName) + ansi("list")
            for dimension in [Int32(1), 1, 1, 1, 1] { record += word(dimension) }
            record += try ansi(ownerName)
            record += word(Int32(lines.count))
            for line in lines { record += try ansi(line) }
            return record
        }
        func scalar(_ name: String, _ value: Int32) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 0
            var record = try fixed + ansi(name) + ansi("int")
            for dimension in [Int32(1), 1, 1, 1, 1] { record += word(dimension) }
            record += word(value)
            return record
        }

        let opaque = Data(repeating: 0, count: 257)
        let oldRoutine = try SaveLegacyThread.Routine.encode(controlBlocks: [],
            scope: ["Items"] + Array(repeating: "", count: 15), rawState: 3,
            integerFields: [5, 5, 0, 0], textFields: ["", "", ""], resultSnapshot: nil)
        let oldThread = try SaveLegacyThread.encode(routineRecords: [oldRoutine])
        let oldLine = try encodeScriptCP932("\\wait,5")
        let oldReader = try SaveLegacyReader.encodeRecord(scriptPath: "old.s", label: "Start",
            relativeLine: 1, lineBuffer: oldLine, bytePosition: oldLine.count,
            opaqueFields: opaque, replacements: [])
        let script = #"""
        @@Start
        \gvar,list,Items
        \scp,camex
        \mm,1,50
        \pri,10,20
        \bm,14
        \tf,2
        \scp,flog
        \i
        \a,"unused"
        \a,"画像\cg"
        \a,"画像\cg"
        \d,"unused"
        \lk,1
        \scp,llog
        \lk,1
        \scp,Items
        \a,"saved"
        \wait,9
        \ret
        """#
        let program = try ScriptProgram(ScriptDocument(data: encodeScriptCP932(script), relativePath: "new.s"))
        var machine = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Start")
        machine.nativeCommandProfile = .title03
        try machine.configureHeadlessDirectSound(channelCount: 3, lockMilliseconds: 0)
        try machine.run()
        guard let resultClk = try machine.value(named: "ResultClkInt").integer else {
            return XCTFail("expected a live result click integer")
        }

        var state = oldThread + oldReader
        state += word(0) + Data([0]) + word(0) + word(0)
        state += Data(repeating: 0, count: 256 * (3 * 2 + 4 * 4))
        let directAudioOffset = state.count
        var directAudio = Data(repeating: 0, count: 0x112)
        withUnsafeBytes(of: Int32(256).littleEndian) { directAudio.replaceSubrange(0x80..<0x84, with: $0) }
        directAudio[0x84] = 1
        withUnsafeBytes(of: Int32(3).littleEndian) { directAudio.replaceSubrange(0x85..<0x89, with: $0) }
        directAudio[0x8d] = 0
        withUnsafeBytes(of: Int32(2).littleEndian) { directAudio.replaceSubrange(0x96..<0x9a, with: $0) }
        state += directAudio + (try ansi("sound/direct.wav"))
        state += scene() + scene()

        var graphics = Data(repeating: 0, count: 0x8a1)
        graphics += scene() + Data(repeating: 0, count: 5)
        state += graphics
        state += Data(repeating: 0, count: 0xa1 + 0x9c + 3 * 2 + 4)
        state += Data("CalVal\0\0".utf8) + word(1) + word(0) + word(2)
        state += try scalar("ResultClkInt", resultClk)
        state += try inlineList("Items", ownerName: "Items", lines: [])

        var engineFixed = Data(repeating: 0, count: 0x4af)
        engineFixed[0x3b0] = 5
        state += engineFixed
        state += Data([0]) + Data(repeating: 0, count: 0x1001 + 0x896) + word(0)
        for (length, version) in [(21, 2), (125, 2), (168, 1)] {
            var record = Data(repeating: 0, count: length)
            record.replaceSubrange(0..<4, with: word(Int32(version)))
            state += record
        }
        for _ in 0..<4 { state += word(3) + Data(repeating: 0, count: 44) }
        state += try ansi("") + word(0)
        var auxiliary = Data(repeating: 0, count: 28)
        auxiliary.replaceSubrange(0..<4, with: word(1))
        state += auxiliary
        state += Data(repeating: 0, count: 8 * 2)

        let donor = try SaveLegacyDecodedState(state: state, directChannelCount: 1, streamChannelCount: 0)
        var streamFixture = state
        let streamRecord = try SaveLegacyAudioBank.replacingModeAndLoopCounters([3], loopCounters: [-1],
            in: SaveLegacyAudioBank.initializedStreamRecord(), recordOffsets: [0])
        let positionedStream = try SaveLegacyAudioBank.replacingTimeTellSeconds([1.25],
            in: streamRecord, recordOffsets: [0])
        streamFixture.insert(contentsOf: try positionedStream + ansi("music/track.ogg") + ansi(""),
            at: donor.audioBanks.streamOffset)
        let streamDonor = try SaveLegacyDecodedState(state: streamFixture, directChannelCount: 1, streamChannelCount: 1)
        var stagedStream = ScriptStorage()
        let streamLocation = ScriptLocation(sourceFile: "music/track.ogg", sourceSHA256: String(repeating: "a", count: 64),
            byteOffset: 0, byteLength: 32, rangeSHA256: String(repeating: "a", count: 64), lineNumber: 1)
        try streamDonor.audioBanks.stageStreamChannels(in: streamFixture, storage: &stagedStream) { name in
            XCTAssertEqual(name, "music/track.ogg")
            return streamLocation
        }
        let channel = try XCTUnwrap(stagedStream.soundChannels[ScriptStorage.soundHandle])
        XCTAssertTrue(channel.playing)
        XCTAssertEqual(channel.loopRequest, -1)
        XCTAssertEqual(channel.seekSecondsRequest, 1.25)
        XCTAssertEqual(channel.resource, streamLocation)

        var finishedStream = stagedStream
        finishedStream.soundChannels[ScriptStorage.soundHandle]?.playing = false
        finishedStream.soundChannels[ScriptStorage.soundHandle]?.playbackStartStep = 8
        finishedStream.soundChannels[ScriptStorage.soundHandle]?.naturalCompletionStep = 8
        finishedStream.soundChannels[ScriptStorage.soundHandle]?.loopRequest = 0
        let tellOffset = streamDonor.audioBanks.streamChannels[0].fixedRecord.decodedOffset + 0x49d
        let finishedPosition = try streamDonor.audioBanks.replacingLiveStreamTimeTell(
            in: streamFixture, storage: finishedStream, positions: [:])
        XCTAssertEqual(finishedPosition.subdata(in: tellOffset..<(tellOffset + 4)), word(0))
        let finishedBank = try streamDonor.audioBanks.replacingLiveStreamBank(
            in: streamFixture, storage: finishedStream, positions: [:], panSamples: [:],
            currentVolumeSamples: [:], repeatSamples: [:])
        XCTAssertEqual(finishedBank.subdata(in: tellOffset..<(tellOffset + 4)), word(0))

        var transitioningStream = stagedStream
        transitioningStream.soundChannels[ScriptStorage.soundHandle]?.playbackStartStep = 0
        transitioningStream.soundChannels[ScriptStorage.soundHandle]?.volumeDuration = 2_000
        XCTAssertThrowsError(try streamDonor.audioBanks.replacingLiveStreamBank(
            in: streamFixture, storage: transitioningStream, positions: [0: 1_250], panSamples: [:],
            currentVolumeSamples: [:], repeatSamples: [:])) { error in
            XCTAssertTrue(String(describing: error).contains("legacy_stream_current_volume_sample_missing:channel=0"))
        }
        let sampledVolumeBank = try streamDonor.audioBanks.replacingLiveStreamBank(
            in: streamFixture, storage: transitioningStream, positions: [0: 1_250], panSamples: [:],
            currentVolumeSamples: [0: 160], repeatSamples: [:])
        let currentVolumeOffset = streamDonor.audioBanks.streamChannels[0].fixedRecord.decodedOffset + 0x80
        XCTAssertEqual(sampledVolumeBank.subdata(in: currentVolumeOffset..<(currentVolumeOffset + 4)), word(160))

        let cursor = try XCTUnwrap(SaveLegacyScenePair.InitialCursor(targetCount: 16))
        let cursorState = try donor.scenes.replacingInitialCursors(in: state, with: cursor)
        let cursorDecoded = try SaveLegacyDecodedState(state: cursorState, directChannelCount: 1, streamChannelCount: 0)
        XCTAssertTrue(cursorDecoded.scenes.matchesInitialCursors(in: cursorState, cursor: cursor))
        XCTAssertFalse(donor.scenes.matchesInitialCursors(in: state, cursor: cursor))
        XCTAssertEqual(Data(cursorState.suffix(from: cursorDecoded.scenes.nextDecodedOffset)),
                       Data(state.suffix(from: donor.scenes.nextDecodedOffset)))
        for scene in cursorDecoded.scenes.scenes {
            let fixed = try scene.fixedRecord.verifiedBytes(in: cursorState)
            XCTAssertEqual(fixed.subdata(in: 0x81a..<0x822), word(-1) + word(11))
            XCTAssertEqual(fixed.subdata(in: 0x932..<0x93a), word(-10_000) + word(-10_000))
            XCTAssertEqual(scene.opacity.current, 255)
            XCTAssertEqual(scene.opacity.start, 255)
            XCTAssertEqual(scene.opacity.target, 255)
            XCTAssertEqual(try scene.layerFlags.verifiedBytes(in: cursorState), Data(repeating: 1, count: 256))
            XCTAssertTrue(scene.capturedImages.allSatisfy { $0 == nil })
            XCTAssertEqual(try scene.transitionRecords.map { try $0.verifiedBytes(in: cursorState) },
                           Array(repeating: LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord, count: 4))
        }
        var graphicsStorage = ScriptStorage()
        graphicsStorage.title03InitialCursor = cursor
        graphicsStorage.effectCapturePriority = 60000
        graphicsStorage.effectFillColor = 0xff00_0000
        graphicsStorage.effectField5F = 3
        graphicsStorage.fadeInMode = 0
        graphicsStorage.fadeInDuration = 12
        graphicsStorage.fadeInStartTick = 1
        graphicsStorage.visualTicks = 14
        let settledGraphics = try SaveLegacyGraphicAndKeyState.title03GraphicsRecord(
            storage: graphicsStorage, cursor: cursor, streamCount: 32
        ) {
            XCTFail("a completed fade must not serialize its old bitmap")
            return Data()
        }
        graphicsStorage.systemKeyBindings = [
            51: .init(name: "log", target: "@@History", legacyNumericText: "-3", legacyExtraText: "項目"),
            32: .init(name: "menu", target: nil),
        ]
        graphicsStorage.title03SystemKeyOrder = [51, 32]
        let keys = try XCTUnwrap(SaveLegacyGraphicAndKeyState.title03SystemKeyRecord(storage: graphicsStorage))
        let graphicsState = try cursorDecoded.graphicsKeys.replacingRecords(
            in: cursorState, graphics: settledGraphics, keys: keys)
        let reopenedGraphics = try SaveLegacyDecodedState(state: graphicsState,
            directChannelCount: 1, streamChannelCount: 0)
        XCTAssertEqual(reopenedGraphics.graphicsKeys.graphics.mode, 0)
        XCTAssertEqual(reopenedGraphics.graphicsKeys.graphics.version, 3)
        XCTAssertEqual(try reopenedGraphics.graphicsKeys.graphicsBytes(in: graphicsState), settledGraphics)
        XCTAssertEqual(reopenedGraphics.graphicsKeys.systemKeys.bindings.map { $0.key }, [51, 32])
        XCTAssertEqual(try reopenedGraphics.graphicsKeys.systemKeyBytes(in: graphicsState), keys)
        XCTAssertEqual(Data(graphicsState.suffix(from: reopenedGraphics.graphicsKeys.nextDecodedOffset)),
                       Data(cursorState.suffix(from: cursorDecoded.graphicsKeys.nextDecodedOffset)))
        var resumedGraphics = ScriptStorage()
        resumedGraphics.title03InitialCursor = cursor
        try reopenedGraphics.graphicsKeys.restoreSettledTitle03Graphics(
            in: graphicsState, streamCount: 32, storage: &resumedGraphics)
        XCTAssertTrue(resumedGraphics.title03GraphicsKnown)
        XCTAssertEqual(resumedGraphics.fadeInStartTick, -12)
        XCTAssertEqual(resumedGraphics.fadeInDuration, 12)
        XCTAssertEqual(resumedGraphics.effectField5F, 3)
        reopenedGraphics.graphicsKeys.restoreTitle03SystemKeys(in: graphicsState, storage: &resumedGraphics)
        XCTAssertEqual(resumedGraphics.title03SystemKeyOrder, [51, 32])
        XCTAssertEqual(resumedGraphics.systemKeyBindings[51]?.legacyExtraText, "項目")
        XCTAssertEqual(resumedGraphics.systemKeyBindings[51]?.legacyNumericText, "-3")
        XCTAssertEqual(resumedGraphics.systemKeyEnabled, false)
        let presentationRecord = try SaveLegacyPresentationState.title03AtRestRecord()
        let presentationState = try reopenedGraphics.presentation.replacing(in: graphicsState, with: presentationRecord)
        let reopenedPresentation = try SaveLegacyDecodedState(state: presentationState,
            directChannelCount: 1, streamChannelCount: 0)
        let presentation = reopenedPresentation.presentation
        XCTAssertEqual(try presentation.bytes(in: presentationState), presentationRecord)
        let cameraFixed = try presentation.camera.verifiedBytes(in: presentationState)
        XCTAssertEqual(cameraFixed[0x20], 1)
        XCTAssertEqual(cameraFixed.subdata(in: 0x21..<0x39), (0..<6).reduce(into: Data()) { data, _ in data.append(word(1_000)) })
        XCTAssertEqual(presentation.movie.marker, 0xfe86_3265)
        XCTAssertEqual(presentation.movie.version, 3)
        XCTAssertEqual(presentation.movie.filename.length, 0)
        XCTAssertEqual(try presentation.movie.fixedRecord.verifiedBytes(in: presentationState)
            .subdata(in: 0xa4..<0xa8), word(15))
        XCTAssertEqual(try presentation.textDialog.strings.map { try $0.cp932Text(in: presentationState) },
                       ["テキスト入力ダイアログ", "入力してください。", ""])
        XCTAssertEqual(presentation.textDialog.integerField, -1)
        XCTAssertEqual(Data(presentationState.suffix(from: presentation.variableSectionOffset)),
                       Data(graphicsState.suffix(from: reopenedGraphics.presentation.variableSectionOffset)))
        let savedDirect = try XCTUnwrap(donor.audioBanks.directChannels.first)
        XCTAssertEqual(savedDirect.rawVersion, 2)
        XCTAssertEqual(try savedDirect.strings.map { try $0.cp932Text(in: state) }, ["sound/direct.wav"])
        var directStorage = ScriptStorage()
        let directResource = ScriptLocation(sourceFile: "data7.pack/sound/direct.wav",
            sourceSHA256: String(repeating: "a", count: 64), byteOffset: 0, byteLength: 44,
            rangeSHA256: String(repeating: "b", count: 64), lineNumber: 1)
        var resolvedDirectNames: [String] = []
        let directStage = ScriptMachine.stageLegacyDirectAudioChannels(from: donor, into: &directStorage) { name in
            resolvedDirectNames.append(name)
            return (directResource, "sound/direct.wav")
        }
        XCTAssertEqual(directStage.status, .inferred)
        XCTAssertEqual(directStage.stagedChannelCount, 1)
        XCTAssertEqual(directStage.skippedDefaultChannelCount, 0)
        XCTAssertEqual(directStage.unsupportedChannelCount, 0)
        XCTAssertEqual(resolvedDirectNames, ["sound/direct.wav"])
        let directHandle = ScriptStorage.directSoundHandle(0)
        XCTAssertEqual(directStorage.directSoundChannelCount, 1)
        XCTAssertEqual(directStorage.directSoundChannels[directHandle]?.resourceName, "sound/direct.wav")
        XCTAssertEqual(directStorage.directSoundChannels[directHandle]?.volume, 256)
        XCTAssertEqual(directStorage.directSoundChannels[directHandle]?.volumeType, 3)

        let directCatalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "sound/direct.wav", sourceFile: "data7.pack/sound/direct.wav",
                  sourceSHA256: String(repeating: "a", count: 64))
        ])
        let loadedDirectWritten = try donor.audioBanks.replacingLiveDirectChannels(
            in: state, storage: directStorage, catalog: directCatalog)
        let loadedDirectReopened = try SaveLegacyDecodedState(state: loadedDirectWritten,
            directChannelCount: 1, streamChannelCount: 0)
        let loadedDirectRecord = try XCTUnwrap(loadedDirectReopened.audioBanks.directChannels.first)
        let loadedDirectFixed = try loadedDirectRecord.fixedRecord.verifiedBytes(in: loadedDirectWritten)
        XCTAssertEqual(loadedDirectFixed[0x84], 1)
        XCTAssertEqual(try loadedDirectRecord.strings[0].cp932Text(in: loadedDirectWritten), "sound/direct.wav")

        let expandedDirectState = try donor.audioBanks.appendingInitializedDirectChannels(
            to: 3, in: state, streamChannelCount: 0)
        let expandedDirectDonor = try SaveLegacyDecodedState(state: expandedDirectState,
            directChannelCount: 3, streamChannelCount: 0)
        XCTAssertEqual(expandedDirectDonor.audioBanks.directChannels.count, 3)
        XCTAssertEqual(Data(state.suffix(from: donor.audioBanks.nextDecodedOffset)),
            Data(expandedDirectState.suffix(from: expandedDirectDonor.audioBanks.nextDecodedOffset)))
        var expandedDirectStorage = directStorage
        expandedDirectStorage.directSoundChannelCount = 3
        let expandedDirectWritten = try expandedDirectDonor.audioBanks.replacingLiveDirectChannels(
            in: expandedDirectState, storage: expandedDirectStorage, catalog: directCatalog)
        let expandedDirectReopened = try SaveLegacyDecodedState(state: expandedDirectWritten,
            directChannelCount: 3, streamChannelCount: 0)
        for index in 1..<3 {
            let channel = expandedDirectReopened.audioBanks.directChannels[index]
            let fixed = try channel.fixedRecord.verifiedBytes(in: expandedDirectWritten)
            XCTAssertEqual(channel.rawVersion, 2)
            XCTAssertEqual(Int32(littleEndian: fixed.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 0x80, as: Int32.self)
            }), 256)
            XCTAssertEqual(fixed[0x84], 0)
            XCTAssertEqual(try channel.strings[0].cp932Text(in: expandedDirectWritten), "")
        }

        var oneShotState = state
        oneShotState[directAudioOffset + 0x84] = 2
        let oneShotDonor = try SaveLegacyDecodedState(state: oneShotState, directChannelCount: 1, streamChannelCount: 0)
        var oneShotStorage = ScriptStorage()
        let oneShot = ScriptMachine.stageLegacyDirectAudioChannels(from: oneShotDonor, into: &oneShotStorage) { name in
            XCTAssertEqual(name, "sound/direct.wav")
            return (directResource, "sound/direct.wav")
        }
        XCTAssertEqual(oneShot.status, .inferred)
        XCTAssertEqual(oneShot.scheduledPlaybackCount, 1)
        XCTAssertEqual(oneShot.playbackModes.map(\.channelIndex), [0])
        XCTAssertEqual(oneShot.playbackModes.map(\.loopRequest), [0])
        let oneShotHandle = ScriptStorage.directSoundHandle(0)
        oneShotStorage.soundChannels[oneShotHandle] = .init(playing: true, playbackStartStep: 7,
            loopRequest: 0, resource: directResource)
        let oneShotWritten = try oneShotDonor.audioBanks.replacingLiveDirectChannels(
            in: oneShotState, storage: oneShotStorage, catalog: directCatalog)
        let oneShotReopened = try SaveLegacyDecodedState(state: oneShotWritten,
            directChannelCount: 1, streamChannelCount: 0)
        let oneShotRecord = try XCTUnwrap(oneShotReopened.audioBanks.directChannels.first)
        let oneShotFixed = try oneShotRecord.fixedRecord.verifiedBytes(in: oneShotWritten)
        XCTAssertEqual(oneShotFixed[0x84], 2)
        XCTAssertEqual(Int32(littleEndian: oneShotFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x80, as: Int32.self)
        }), 256)
        XCTAssertEqual(Int32(littleEndian: oneShotFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x85, as: Int32.self)
        }), 3)
        XCTAssertEqual(try oneShotRecord.strings[0].cp932Text(in: oneShotWritten), "sound/direct.wav")
        var idleDirectStorage = ScriptStorage()
        idleDirectStorage.directSoundChannelCount = 1
        let idleDirectWritten = try oneShotDonor.audioBanks.replacingLiveDirectChannels(
            in: oneShotState, storage: idleDirectStorage, catalog: directCatalog)
        let idleDirectReopened = try SaveLegacyDecodedState(state: idleDirectWritten,
            directChannelCount: 1, streamChannelCount: 0)
        let idleDirectRecord = try XCTUnwrap(idleDirectReopened.audioBanks.directChannels.first)
        let idleDirectFixed = try idleDirectRecord.fixedRecord.verifiedBytes(in: idleDirectWritten)
        XCTAssertEqual(idleDirectFixed[0x84], 0)
        XCTAssertEqual(try idleDirectRecord.strings[0].cp932Text(in: idleDirectWritten), "")

        var loopingState = state
        loopingState[directAudioOffset + 0x84] = 3
        let loopingDonor = try SaveLegacyDecodedState(state: loopingState, directChannelCount: 1, streamChannelCount: 0)
        var loopingStorage = ScriptStorage()
        let looping = ScriptMachine.stageLegacyDirectAudioChannels(from: loopingDonor, into: &loopingStorage) { name in
            XCTAssertEqual(name, "sound/direct.wav")
            return (directResource, "sound/direct.wav")
        }
        XCTAssertEqual(looping.status, .inferred)
        XCTAssertEqual(looping.scheduledPlaybackCount, 1)
        XCTAssertEqual(looping.playbackModes.map(\.loopRequest), [-1])
        let loopingHandle = ScriptStorage.directSoundHandle(0)
        loopingStorage.soundChannels[loopingHandle] = .init(playing: true, playbackStartStep: 9,
            loopRequest: -1, resource: directResource)
        let loopingWritten = try loopingDonor.audioBanks.replacingLiveDirectChannels(
            in: loopingState, storage: loopingStorage, catalog: directCatalog)
        let loopingReopened = try SaveLegacyDecodedState(state: loopingWritten,
            directChannelCount: 1, streamChannelCount: 0)
        let loopingRecord = try XCTUnwrap(loopingReopened.audioBanks.directChannels.first)
        let loopingFixed = try loopingRecord.fixedRecord.verifiedBytes(in: loopingWritten)
        XCTAssertEqual(loopingFixed[0x84], 3)
        XCTAssertEqual(try loopingRecord.strings[0].cp932Text(in: loopingWritten), "sound/direct.wav")

        var activeState = state
        activeState[directAudioOffset + 0x84] = 4
        let activeDonor = try SaveLegacyDecodedState(state: activeState, directChannelCount: 1, streamChannelCount: 0)
        var unsupportedStorage = ScriptStorage()
        let unsupported = ScriptMachine.stageLegacyDirectAudioChannels(from: activeDonor, into: &unsupportedStorage)
        XCTAssertEqual(unsupported.status, .unsupported)
        XCTAssertEqual(unsupported.unsupportedChannelCount, 1)
        XCTAssertEqual(unsupported.issueCodes, ["legacy_direct_audio_unknown_mode_unrestored"])
        XCTAssertTrue(unsupportedStorage.directSoundChannels.isEmpty)
        let updatedNames = ["SaveA", "SaveB", "SaveC", "SaveD", "SaveE", "SaveF", "SaveG", ""]
        let renamedState = try donor.engine.replacingSystemNamesAndMappedCameraFields(in: state, with: updatedNames)
        let renamed = try SaveLegacyDecodedState(state: renamedState, directChannelCount: 1, streamChannelCount: 0)
        XCTAssertEqual(try renamed.engine.systemNames.map { try $0.cp932Text(in: renamedState) }, updatedNames)

        let descriptorPrefix = donor.engine.camera.transitionList.decodedOffset - 2
        var cameraFilterDonorState = state
        cameraFilterDonorState.replaceSubrange(descriptorPrefix..<(descriptorPrefix + 2),
            with: try ansi("mode") + LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord)
        let cameraFilterDonor = try SaveLegacyDecodedState(state: cameraFilterDonorState,
            directChannelCount: 1, streamChannelCount: 0)
        XCTAssertEqual(cameraFilterDonor.engine.camera.listedTransitions.count, 1)
        let frameEventName = try encodeScriptCP932("@@!実行")
        let registeredState = try cameraFilterDonor.engine.replacingSystemNamesAndMappedCameraFields(
            in: cameraFilterDonorState, with: updatedNames, lineLogLockTag: 1, frameEventName: frameEventName,
            cameraBlendMode: 14, cameraFilterListKnownEmpty: true)
        let registered = try SaveLegacyDecodedState(state: registeredState,
            directChannelCount: 1, streamChannelCount: 0)
        XCTAssertEqual(try registered.engine.optionalName?.verifiedBytes(in: registeredState), frameEventName)
        XCTAssertEqual(registered.engine.rawFlag, 1)
        XCTAssertEqual(registered.engine.camera.transitionList.length, 0)
        XCTAssertTrue(registered.engine.camera.listedTransitions.isEmpty)
        XCTAssertEqual(registered.engine.camera.rawMode, 14)
        let clearedState = try registered.engine.replacingSystemNamesAndMappedCameraFields(
            in: registeredState, with: updatedNames, frameEventName: Data())
        let cleared = try SaveLegacyDecodedState(state: clearedState, directChannelCount: 1, streamChannelCount: 0)
        XCTAssertEqual(cleared.engine.optionalName?.length, 0)
        XCTAssertEqual(cleared.engine.rawFlag, 1)
        XCTAssertEqual(cleared.engine.camera.rawMode, 14)

        var cameraColor = ScriptStorage.CameraColorState()
        cameraColor.setRequest(alpha: 200, rgb: 0x0012_3456, duration: 8)
        cameraColor.advance(ticks: 4)
        let cameraColorState = try donor.engine.replacingSystemNamesAndMappedCameraFields(
            in: state, with: updatedNames, cameraColorState: cameraColor)
        let cameraColorDecoded = try SaveLegacyDecodedState(state: cameraColorState,
            directChannelCount: 1, streamChannelCount: 0)
        XCTAssertEqual(try cameraColorDecoded.engine.camera.colorTransitionRecord.verifiedBytes(in: cameraColorState),
                       cameraColor.serializedRecord())
        XCTAssertEqual(try ScriptStorage.CameraColorState.restored(
            from: cameraColorDecoded.engine.camera.colorTransitionRecord.verifiedBytes(in: cameraColorState)), cameraColor)
        let cameraGenerator = try ScriptStorage.GeneratorRequest.title03Candidate(index: 1,
            arguments: [0, 0, 12, 0, 0, 0, 0, 2], activeOperand: 0)
        var finishedGenerator = try ScriptStorage.GeneratorRequest.title03Candidate(index: 0,
            arguments: [8, 250, 500, 0, 10, 0, 0, 0], activeOperand: 0)
        finishedGenerator.currentTime = 249
        XCTAssertFalse(LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests([0: finishedGenerator]))
        finishedGenerator.currentTime = 20_750
        let cameraGeneratorState = try donor.engine.replacingSystemNamesAndMappedCameraFields(
            in: state, with: updatedNames, cameraGeneratorRequests: [0: finishedGenerator, 1: cameraGenerator])
        let cameraGeneratorDecoded = try SaveLegacyDecodedState(state: cameraGeneratorState,
            directChannelCount: 1, streamChannelCount: 0)
        let expectedCameraGenerator = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(cameraGenerator)
        let expectedFinished = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(finishedGenerator)
        XCTAssertEqual(expectedFinished.subdata(in: 23..<27), word(Int32(bitPattern: Float(10).bitPattern)))
        XCTAssertEqual(expectedFinished.subdata(in: 31..<43), Data(repeating: 0, count: 12))
        let defaultCameraGenerator = LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord
        for (transition, expected) in zip(cameraGeneratorDecoded.engine.camera.transitions,
            [expectedFinished, expectedCameraGenerator, defaultCameraGenerator, defaultCameraGenerator]) {
            XCTAssertEqual(try transition.verifiedBytes(in: cameraGeneratorState), expected)
        }
        let restoredGenerators = try cameraGeneratorDecoded.engine.camera.restoredGenerators(in: cameraGeneratorState)
        XCTAssertEqual(restoredGenerators[0]?.arguments, finishedGenerator.arguments)
        XCTAssertEqual(restoredGenerators[0]?.currentTime, finishedGenerator.currentTime)
        XCTAssertEqual(restoredGenerators[0]?.active, false)
        let cameraFilterDescriptor =
            "mode:sin,cycle:100,fade:out,time:400,infinity:false,target:position,x:0,y:10,z:0"
        var cameraFilterRequest = try XCTUnwrap(
            LegacyV5GeneratorStateCandidate.cameraFilterGeneratorRequest(cameraFilterDescriptor, index: 0))
        cameraFilterRequest.currentTime = 399
        XCTAssertFalse(LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(
            [(cameraFilterDescriptor, cameraFilterRequest)]))
        cameraFilterRequest.currentTime = 20_750
        let cameraFilterState = try donor.engine.replacingSystemNamesAndMappedCameraFields(
            in: state, with: updatedNames,
            cameraGeneratorFilters: [(cameraFilterDescriptor, cameraFilterRequest)])
        let cameraFilterDecoded = try SaveLegacyDecodedState(state: cameraFilterState,
            directChannelCount: 1, streamChannelCount: 0)
        XCTAssertEqual(try cameraFilterDecoded.engine.camera.transitionList.cp932Text(in: cameraFilterState),
                       cameraFilterDescriptor)
        XCTAssertEqual(cameraFilterDecoded.engine.camera.listedTransitions.count, 1)
        let restoredCameraFilters = try cameraFilterDecoded.engine.camera.restoredGeneratorFilters(in: cameraFilterState)
        XCTAssertEqual(restoredCameraFilters.descriptors, [cameraFilterDescriptor])
        XCTAssertEqual(restoredCameraFilters.generators.first?.arguments, cameraFilterRequest.arguments)
        XCTAssertEqual(restoredCameraFilters.generators.first?.currentTime, cameraFilterRequest.currentTime)
        let expectedCameraFilterRecord = try XCTUnwrap(cameraFilterDecoded.engine.camera.listedTransitions.first)
            .verifiedBytes(in: cameraFilterState)
        XCTAssertEqual(expectedCameraFilterRecord,
                       try LegacyV5GeneratorStateCandidate.tGeneratorRecord(cameraFilterRequest))
        var earlyCameraFilter = try XCTUnwrap(
            LegacyV5GeneratorStateCandidate.cameraFilterGeneratorRequest(cameraFilterDescriptor, index: 0))
        XCTAssertTrue(LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(
            [(cameraFilterDescriptor, earlyCameraFilter)]))
        earlyCameraFilter.currentTime = 1
        XCTAssertFalse(LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(
            [(cameraFilterDescriptor, earlyCameraFilter)]))
        let randomCameraFilterDescriptor =
            "mode:random,cycle:7,fade:out,time:2,infinity:false,target:position,x:1,y:-1,z:3"
        var randomCameraFilterRequest = try XCTUnwrap(
            LegacyV5GeneratorStateCandidate.cameraFilterGeneratorRequest(randomCameraFilterDescriptor, index: 0))
        XCTAssertEqual(randomCameraFilterRequest.arguments, [1, 2, 7, 1, -1, 3, 0, 2])
        XCTAssertTrue(LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(
            [(randomCameraFilterDescriptor, randomCameraFilterRequest)]))
        let initialRandomRecord = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(randomCameraFilterRequest)
        XCTAssertEqual(initialRandomRecord.subdata(in: 31..<43), Data(repeating: 0, count: 12))
        let initialRandomState = try donor.engine.replacingSystemNamesAndMappedCameraFields(
            in: state, with: updatedNames,
            cameraGeneratorFilters: [(randomCameraFilterDescriptor, randomCameraFilterRequest)])
        let initialRandomDecoded = try SaveLegacyDecodedState(state: initialRandomState,
            directChannelCount: 1, streamChannelCount: 0)
        let restoredInitialRandom = try initialRandomDecoded.engine.camera
            .restoredGeneratorFilters(in: initialRandomState)
        XCTAssertEqual(restoredInitialRandom.descriptors, [randomCameraFilterDescriptor])
        XCTAssertEqual(restoredInitialRandom.generators.first?.currentTime, 0)
        XCTAssertEqual(try XCTUnwrap(initialRandomDecoded.engine.camera.listedTransitions.first)
            .verifiedBytes(in: initialRandomState), initialRandomRecord)
        randomCameraFilterRequest.currentTime = 2
        XCTAssertTrue(LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(
            [(randomCameraFilterDescriptor, randomCameraFilterRequest)]))
        let randomCameraFilterState = try donor.engine.replacingSystemNamesAndMappedCameraFields(
            in: state, with: updatedNames,
            cameraGeneratorFilters: [(randomCameraFilterDescriptor, randomCameraFilterRequest)])
        let randomCameraFilterDecoded = try SaveLegacyDecodedState(state: randomCameraFilterState,
            directChannelCount: 1, streamChannelCount: 0)
        let restoredRandomCameraFilter = try randomCameraFilterDecoded.engine.camera
            .restoredGeneratorFilters(in: randomCameraFilterState)
        XCTAssertEqual(restoredRandomCameraFilter.descriptors, [randomCameraFilterDescriptor])
        XCTAssertEqual(restoredRandomCameraFilter.generators.first?.arguments, randomCameraFilterRequest.arguments)
        XCTAssertEqual(restoredRandomCameraFilter.generators.first?.currentTime, 2)
        let randomCameraFilterRecord = try XCTUnwrap(randomCameraFilterDecoded.engine.camera.listedTransitions.first)
            .verifiedBytes(in: randomCameraFilterState)
        XCTAssertEqual(randomCameraFilterRecord[4], 1)
        XCTAssertEqual(randomCameraFilterRecord.subdata(in: 31..<43), Data(repeating: 0, count: 12))
        XCTAssertThrowsError(try donor.engine.replacingSystemNamesAndMappedCameraFields(in: state, with: updatedNames,
            cameraMotion: (mode: 1, strength: 201)))
        XCTAssertThrowsError(try donor.engine.replacingSystemNamesAndMappedCameraFields(in: state, with: updatedNames,
            cameraBlendMode: 15))
        let encoded = try machine.encodeLegacyTimedWaitThreadAndReader(readerOpaqueFields: opaque)
        let rebased = try donor.replacingThreadAndReader(thread: encoded.thread, reader: encoded.reader)
        XCTAssertEqual(Data(state[donor.reader.nextDecodedOffset...]),
                       Data(rebased.state[rebased.reader.nextDecodedOffset...]))
        let updated = try machine.assembleLegacyTimedWaitTemplateCandidate(
            from: donor, readerOpaqueFields: opaque)

        let updatedCameraFixed = try updated.engine.camera.fixedRecord.verifiedBytes(in: updated.state)
        XCTAssertEqual(Int32(littleEndian: updatedCameraFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)
        }), 10)
        XCTAssertEqual(Int32(littleEndian: updatedCameraFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 8, as: Int32.self)
        }), 20)
        XCTAssertEqual(Int32(littleEndian: updatedCameraFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 12, as: Int32.self)
        }), 1)
        XCTAssertEqual(Int32(littleEndian: updatedCameraFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 16, as: Int32.self)
        }), 50)
        XCTAssertEqual(updatedCameraFixed[20], 2)
        XCTAssertEqual(updated.engine.camera.rawMode, 14)

        XCTAssertEqual(updated.thread.routines.first?.rawState, 3)
        XCTAssertEqual(updated.thread.routines.first?.integerFields, [9, 9, 0, 0])
        XCTAssertEqual(try updated.reader.lineBuffer.cp932Text(in: updated.state), "\\wait,9")
        let restored = try updated.variables.stageRootStorage(in: updated.state,
                                                               routine: try XCTUnwrap(updated.thread.routines.first))
        guard case .object(let restoredListHandle) = try restored.read("Items") else {
            return XCTFail("expected restored list handle")
        }
        XCTAssertEqual(restored.lists[restoredListHandle]?.rawLines, ["saved"])
        XCTAssertEqual(try restored.read("ResultClkInt").integer, resultClk)
        XCTAssertEqual(updated.engine.nextDecodedOffset, updated.state.count)
        XCTAssertEqual(Data(state[donor.reader.nextDecodedOffset..<donor.variables.globalSectionOffset]),
                       Data(updated.state[updated.reader.nextDecodedOffset..<updated.variables.globalSectionOffset]))
        XCTAssertEqual(try donor.engine.camera.easingRecord.verifiedBytes(in: state),
                       try updated.engine.camera.easingRecord.verifiedBytes(in: updated.state))
        XCTAssertEqual(try donor.engine.camera.matrixRecord.verifiedBytes(in: state),
                       try updated.engine.camera.matrixRecord.verifiedBytes(in: updated.state))
        for after in updated.engine.camera.transitions {
            XCTAssertEqual(try after.verifiedBytes(in: updated.state),
                LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord)
        }
        XCTAssertEqual(try donor.engine.camera.transitionList.verifiedBytes(in: state),
                       try updated.engine.camera.transitionList.verifiedBytes(in: updated.state))
        XCTAssertEqual(try donor.engine.camera.colorTransitionRecord.verifiedBytes(in: state),
                       try updated.engine.camera.colorTransitionRecord.verifiedBytes(in: updated.state))
        XCTAssertEqual(try donor.engine.fixedRecord.verifiedBytes(in: state),
                       try updated.engine.fixedRecord.verifiedBytes(in: updated.state))
        let expectedFileLog = SaveLegacyEngineState.FileLogRegistration(locked: true,
            slots: ["", #"画像\cg"#, #"画像\cg"#] + Array(repeating: "", count: 61))
        XCTAssertEqual(try updated.engine.fileLogRegistration(in: updated.state), expectedFileLog)
        XCTAssertEqual(try donor.engine.flash.verifiedBytes(in: state),
                       try updated.engine.flash.verifiedBytes(in: updated.state))
        XCTAssertEqual(try updated.engine.systemNames.map { try $0.cp932Text(in: updated.state) },
                       Array(repeating: "", count: 8))

        let legacyHeader = Data((0..<32).map(UInt8.init))
        let slotBytes = try machine.encodeTimedWaitResearchSlot(template: state, positions: [:],
            metadata: Array(repeating: "", count: 8), thumbnail: Data(), savedDays: 46_000.5,
            seed: 321, clearHeaderTemplate: legacyHeader, headerSeed: 321,
            legacyDirectChannelCount: 1, legacyStreamChannelCount: 0)
        let slot = try SaveLegacySlot(data: slotBytes, headerTemplate: legacyHeader)
        XCTAssertEqual(slot.summary.version, 5)
        let savedState = try slot.decodeState()
        let savedDecoded = try SaveLegacyDecodedState(state: savedState, directChannelCount: 3, streamChannelCount: 0)
        XCTAssertEqual(savedDecoded.audioBanks.directChannels.count, 3)
        let savedCameraFixed = try savedDecoded.engine.camera.fixedRecord.verifiedBytes(in: savedState)
        XCTAssertEqual(savedCameraFixed, updatedCameraFixed)
        XCTAssertEqual(savedDecoded.engine.camera.rawMode, 14)
        XCTAssertEqual(try savedDecoded.engine.fileLogRegistration(in: savedState), expectedFileLog)
        XCTAssertEqual(savedDecoded.engine.rawFlag, 1)
        let roundTrippedDirect = try XCTUnwrap(savedDecoded.audioBanks.directChannels.first)
        let roundTrippedDirectFixed = try roundTrippedDirect.fixedRecord.verifiedBytes(in: savedState)
        XCTAssertEqual(roundTrippedDirectFixed[0x84], 0)
        XCTAssertEqual(try roundTrippedDirect.strings[0].cp932Text(in: savedState), "")
        XCTAssertEqual(try savedDecoded.reader.lineBuffer.cp932Text(in: savedState), "\\wait,9")
    }

    func testTimedStopSaveFindsCommandAcrossTrailingLayoutSpans() throws {
        let source = Data("@@Start\n\\scp,sys\n\\stop,@@Callback\n\n\n@@Callback\n\\play\n\\ret\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "stop-layout-save.s"))
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Start")
        try live.run()
        XCTAssertEqual(live.phase, .waitingForEvent)
        let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let reader = try SaveReaderCursor(threadState: thread)
        let routine = try XCTUnwrap(reader.routines.last)
        XCTAssertEqual(routine.rawState, 2)
        XCTAssertEqual(try routine.eventLabel.utf16Text(in: thread), "@@Callback")
    }

    func testTimedWaitSaveReportsUnsupportedScopedFrameReason() throws {
        let source = Data("@@Start\n\\scp,dat\n\\clk,100\n\\cal,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "scoped-wait.s"))
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Start")
        try live.run()
        XCTAssertThrowsError(try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))) {
            XCTAssertTrue(String(describing: $0).contains(
                "scope_issue=save_scope_object_type_outside_profile"))
            XCTAssertTrue(String(describing: $0).contains("scope_handles=ffffffffffffffff"))
        }
    }

    func testTimedWaitSaveEncodesUniqueGlobalListScope() throws {
        let source = Data("@@Root\n\\sub,@@Caller\n\\ret\n@@Caller\n\\gvar,list,SelectButtonList\n\\scp,SelectButtonList\n\\sub,@@Child\n\\ret\n@@Child\n\\clk,100\n\\cal,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "list-scope-wait.s"))
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Root")
        try live.run()
        let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let reader = try SaveReaderCursor(threadState: thread)
        XCTAssertEqual(reader.routines.count, 3)
        let scope = try XCTUnwrap(reader.routines[1].scope.first)
        XCTAssertEqual(try scope.utf16Text(in: thread), "selectbuttonlist")

        var restored = ScriptStorage()
        try restored.declare("SelectButtonList", category: "gvar", type: "list")
        let listHandle = try XCTUnwrap(restored.lists.keys.first)
        XCTAssertEqual(try ScriptMachine.restoredScope("selectbuttonlist", storage: restored,
            frame: restored.frames[0]), [listHandle])
    }

    func testTimedWaitSaveEncodesUniqueGlobalInactiveTimerScope() throws {
        let source = Data("@@Root\n\\sub,@@Caller\n\\ret\n@@Caller\n\\gvar,timer,SelectTimer\n\\scp,SelectTimer\n\\sub,@@Child\n\\ret\n@@Child\n\\clk,100\n\\cal,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "timer-scope-wait.s"))
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Root")
        try live.run()
        let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let reader = try SaveReaderCursor(threadState: thread)
        let scope = try XCTUnwrap(reader.routines[1].scope.first)
        XCTAssertEqual(try scope.utf16Text(in: thread), "selecttimer")

        var restored = ScriptStorage()
        try restored.declare("SelectTimer", category: "gvar", type: "timer")
        let timerHandle = try XCTUnwrap(restored.timers.keys.first)
        XCTAssertEqual(try ScriptMachine.restoredScope("selecttimer", storage: restored,
            frame: restored.frames[0]), [timerHandle])
        restored.timers[timerHandle]?.enabled = true
        XCTAssertThrowsError(try ScriptMachine.restoredScope("selecttimer", storage: restored,
            frame: restored.frames[0])) {
            XCTAssertEqual(String(describing: $0), "saved_routine_scope_outside_profile")
        }
    }

    func testTimedWaitSaveEncodesEnabledTimerScopeAfterNativeCommandSequence() throws {
        let source = Data("@@Root\n\\sub,@@Caller\n\\ret\n@@Caller\n\\gvar,timer,SelectTimer\n\\scp,SelectTimer\n\\i\n\\l,\"@@Tick\"\n\\t,100\n\\e\n\\sub,@@Child\n\\ret\n@@Child\n\\clk,250\n\\cal,1\n@@Tick\n\\ret\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "active-timer-scope-wait.s"))
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Root")
        try live.run()
        XCTAssertEqual(live.phase, .waiting)
        let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let reader = try SaveReaderCursor(threadState: thread)
        XCTAssertEqual(try XCTUnwrap(reader.routines[1].scope.first).utf16Text(in: thread), "selecttimer")
    }

    func testButtonSPRoundTripDoesNotAlterPlacementScale() throws {
        var live = ScriptStorage()
        try live.declare("Choice", category: "gvar", type: "btn")
        let handle = try XCTUnwrap(live.buttons.first)
        live.savedObjectBaseWords[handle] = 0
        live.buttonSP[handle] = [1, 7]
        let payload = try SaveVisualObjectEncoder.encodeButtonObjectPayload(handle: handle, storage: live, repository: nil)
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + Data(repeating: 0, count: 4)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("choice".utf8)], objectPayloads: [handle: payload])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        let button = try XCTUnwrap(arrays.summary(in: encoded, at: 0).buttonPayloads.first)
        XCTAssertEqual(button.rawSP, [1, 7])
        XCTAssertEqual(button.spReference.sha256, Data([1, 0, 0, 0, 7, 0, 0, 0]).sha256Hex)
        XCTAssertEqual(button.staticScale, SIMD3(100, 100, 100))
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedGlobalButtonIdentities(arrays, savedState: encoded), 1)
        let restoredHandle = try XCTUnwrap(restored.buttons.first)
        XCTAssertEqual(restored.buttonSP[restoredHandle], [1, 7])
        XCTAssertEqual(restored.savedButtonPlacementScale[restoredHandle], SIMD2(100, 100))
        let source = Data("\\gvar,int,A,B\n\\scp,Choice\n\\?sp\n\\cal,A=ResultInt[0]\n\\cal,B=ResultInt[1]\n\\wait,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "button-sp-query.s"))
        var machine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: program, index: 0,
            storage: restored, repository: nil, wait: nil, maximumSteps: 1000, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.stopReason ?? "unexpected stop")
        XCTAssertEqual(try machine.value(named: "A"), .integer(1))
        XCTAssertEqual(try machine.value(named: "B"), .integer(7))
    }

    func testRestoredDisabledButtonRequiresClearBeforeTextUse() throws {
        var live = ScriptStorage()
        try live.declare("Choice", category: "gvar", type: "btn")
        let handle = try XCTUnwrap(live.buttons.first)
        live.savedObjectBaseWords[handle] = 0
        live.buttonTextBounds[handle] = [0, 0, 100, 30]
        var text = ScriptStorage.MessageObject()
        text.enqueueOutput("old", parsed: [.text("old")])
        live.buttonText[handle] = text
        let payload = try SaveVisualObjectEncoder.encodeButtonObjectPayload(handle: handle, storage: live, repository: nil)
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + Data(repeating: 0, count: 4)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("choice".utf8)], objectPayloads: [handle: payload])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedGlobalButtonIdentities(arrays, savedState: encoded), 1)
        let button = try XCTUnwrap(restored.buttons.first)
        XCTAssertTrue(restored.unknownSavedButtonText.contains(button))
        XCTAssertEqual(restored.buttonTextBounds[button], [0, 0, 100, 30])
        XCTAssertNoThrow(try restored.requireKnownSavedButtonStatesForAdoption())
        let preservedPayload = try SaveVisualObjectEncoder.encodeButtonObjectPayload(handle: button, storage: restored, repository: nil)
        let preserved = try SaveVariableArrays.encodeCalValValues(template: empty, storage: restored,
            newBindingKeys: [Data("choice".utf8)], objectPayloads: [button: preservedPayload])
        let originalText = try XCTUnwrap(arrays.summary(in: encoded, at: 0).buttonPayloads.first)
        let preservedText = try XCTUnwrap(SaveVariableArrays.readCalVal(state: preserved, at: 0)
            .summary(in: preserved, at: 0).buttonPayloads.first)
        XCTAssertEqual(encoded.subdata(in: originalText.fixedRecordOffset..<(originalText.fixedRecordOffset + 189)),
                       preserved.subdata(in: preservedText.fixedRecordOffset..<(preservedText.fixedRecordOffset + 189)))
        XCTAssertEqual(originalText.textStrings.map(\.sha256), preservedText.textStrings.map(\.sha256))
        restored.dirtySavedButtonText.insert(button)
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeButtonObjectPayload(handle: button, storage: restored, repository: nil))
        restored.dirtySavedButtonText.remove(button)
        restored.enabledButtons.insert(button)
        XCTAssertThrowsError(try restored.requireKnownSavedButtonStatesForAdoption())
        restored.enabledButtons.remove(button)
        func machine(_ script: String) throws -> ScriptMachine {
            let program = try ScriptProgram(ScriptDocument(data: Data(script.utf8), relativePath: "button-clear.s"))
            return try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: program, index: 0,
                storage: restored, repository: nil, wait: nil, maximumSteps: 1000, retainFullTrace: true,
                imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        }
        var unsafe = try machine("\\scp,Choice\n\\o,\"new\"\n\\wait,1\n")
        try unsafe.run()
        XCTAssertEqual(unsafe.stopReason, "saved_button_text_unverified")
        var cleared = try machine("\\scp,Choice\n\\kwl,0\n\\cc\n\\o,\"new\"\n\\mc\n\\wait,1\n")
        try cleared.run()
        XCTAssertEqual(cleared.phase, .waiting)
        XCTAssertEqual(cleared.researchButtonTextShape(button)?.operations, ["text_length:3"])
    }

    func testRestoredEnabledButtonRecoversCommittedText() throws {
        var live = ScriptStorage()
        try live.declare("Choice", category: "gvar", type: "btn")
        let handle = try XCTUnwrap(live.buttons.first)
        live.savedObjectBaseWords[handle] = 0
        live.enabledButtons.insert(handle)
        live.buttonTextBounds[handle] = [0, 0, 100, 30]
        var text = ScriptStorage.MessageObject()
        text.apEnabled = true
        text.enqueueOutput("選ぶ", parsed: [.text("選ぶ")])
        live.buttonText[handle] = text
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeButtonObjectPayload(handle: handle, storage: live, repository: nil))
        try text.commitOutput()
        live.buttonText[handle] = text
        let payload = try SaveVisualObjectEncoder.encodeButtonObjectPayload(handle: handle, storage: live, repository: nil)
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + Data(repeating: 0, count: 4)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("choice".utf8)], objectPayloads: [handle: payload])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        let buttonPayload = try XCTUnwrap(arrays.summary(in: encoded, at: 0).buttonPayloads.first)
        let image = ScriptModuleReference(logicalPath: "button.png", sourceFile: "button.png",
            sourceSHA256: Data([1]).sha256Hex).wholeFileLocation(byteLength: 1)
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedGlobalButtonIdentities(arrays,
            resources: [buttonPayload.decodedOffset: image], savedState: encoded), 1)
        try restored.requireKnownSavedButtonStatesForAdoption()
        let restoredButton = try XCTUnwrap(restored.buttons.first)
        let restoredText = try XCTUnwrap(restored.buttonText[restoredButton])
        XCTAssertTrue(restored.enabledButtons.contains(restoredButton))
        XCTAssertTrue(restoredText.apEnabled)
        XCTAssertEqual(restoredText.committedOutput, [.text("選ぶ")])
        XCTAssertEqual(restoredText.primaryTextWriteCandidate()?.displayed, "選ぶ")
    }

    func testResearchVideoSaveRequiresExactProfileAndCurrentClock() throws {
        var storage = ScriptStorage()
        try storage.declare("Video", category: "gvar", type: "img")
        let handle = try XCTUnwrap(storage.images.keys.first)
        let sourceHash = String(repeating: "a", count: 64)
        let filter = "research-filter"
        let profile = ResearchVideoSaveProfile(sourceSHA256: sourceHash,
                                               filterSHA256: Data(filter.utf8).sha256Hex, duration: 3600)
        storage.savedObjectBaseWords[handle] = 0
        storage.images[handle]?.resource = ScriptLocation(sourceFile: "fixture.ogv", sourceSHA256: sourceHash,
            byteOffset: 0, byteLength: 12, rangeSHA256: sourceHash, lineNumber: 1)
        storage.images[handle]?.resourceName = "fixture.ogv"
        storage.images[handle]?.isTheoraResource = true
        storage.images[handle]?.memberCount = 1
        storage.images[handle]?.selectedMember = 0
        storage.images[handle]?.motionStartTick = 0
        storage.images[handle]?.enabled = true
        storage.images[handle]?.filterOverrides = [0: filter]
        storage.visualTicks = 350
        var times = [Int32](repeating: 0, count: 256)
        times[0] = Int32(bitPattern: Float(350).bitPattern)
        storage.images[handle]?.savedLayerTimeSnapshot = .init(times: times,
            auxiliary: [Int32](repeating: 0, count: 256), visualTick: storage.visualTicks)
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: storage, repository: nil))
        XCTAssertThrowsError(try storage.validateSavedImageFilters({ _, _ in }))
        XCTAssertEqual(try storage.validateSavedImageFilters({ _, _ in }, videoProfiles: [sourceHash: profile]), 1)
        XCTAssertNoThrow(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: storage,
                                                                              repository: nil, researchVideoProfiles: [sourceHash: profile]))
        let wrong = ResearchVideoSaveProfile(sourceSHA256: sourceHash, filterSHA256: String(repeating: "b", count: 64), duration: 3600)
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: storage,
                                                                                  repository: nil, researchVideoProfiles: [sourceHash: wrong]))
        let firstImage = try XCTUnwrap(storage.images[handle])
        try storage.declare("OtherVideo", category: "gvar", type: "img")
        let other = try XCTUnwrap(storage.images.keys.first(where: { $0 != handle }))
        let otherHash = String(repeating: "c", count: 64)
        let otherProfile = ResearchVideoSaveProfile(sourceSHA256: otherHash,
                                                    filterSHA256: Data(filter.utf8).sha256Hex, duration: 8000)
        storage.images[other] = firstImage
        storage.savedObjectBaseWords[other] = 0
        storage.images[other]?.resource = ScriptLocation(sourceFile: "other.ogv", sourceSHA256: otherHash,
            byteOffset: 0, byteLength: 12, rangeSHA256: otherHash, lineNumber: 1)
        storage.images[other]?.resourceName = "other.ogv"
        let both = [sourceHash: profile, otherHash: otherProfile]
        XCTAssertEqual(try storage.validateSavedImageFilters({ _, _ in }, videoProfiles: both), 2)
        XCTAssertNoThrow(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: other, storage: storage,
                                                                              repository: nil, researchVideoProfiles: both))
        XCTAssertThrowsError(try storage.validateSavedImageFilters({ _, _ in }, videoProfiles: [sourceHash: profile]))
        storage.images[handle]?.savedLayerTimeSnapshot = .init(times: times,
            auxiliary: [Int32](repeating: 0, count: 256), visualTick: storage.visualTicks - 1)
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: storage,
                                                                                  repository: nil, researchVideoProfiles: [sourceHash: profile]))
    }

    func testStandaloneVideoPauseAndResumeKeepActionAndLayerClocksTogether() throws {
        var storage = ScriptStorage()
        try storage.declare("Clip", category: "gvar", type: "img")
        let handle = try XCTUnwrap(storage.images.keys.first)
        let digest = String(repeating: "a", count: 64)
        var image = try XCTUnwrap(storage.images[handle])
        image.resource = ScriptLocation(sourceFile: "fixture.ogv", sourceSHA256: digest,
                                        byteOffset: 0, byteLength: 10, rangeSHA256: digest, lineNumber: 1)
        image.resourceName = "fixture.ogv"
        image.placement = [0, 0, 0]
        image.memberCount = 1
        image.enabled = true
        image.isTheoraResource = true
        image.standaloneVideoDuration = 3600
        image.selectNativeMotion(0, at: 0, rowFlags: nil)
        image.motionElapsedBeforeSpeedChange = 355_000
        let times = [Int32(bitPattern: Float(3550).bitPattern)] + Array(repeating: Int32(0), count: 255)
        image.savedLayerTimeSnapshot = .init(times: times, auxiliary: Array(repeating: 0, count: 256), visualTick: 0)
        storage.images[handle] = image
        let source = Data("\\scp,Clip\n\\sp,0\n\\skp,50\n\\clk\n\\sp,100\n\\clk\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "pause-resume.s"))
        var machine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: program, index: 0,
            storage: storage, repository: nil, wait: nil, maximumSteps: 100, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        try machine.run()
        machine.advanceVisualClock(ticks: 500)
        XCTAssertEqual(machine.staticImageLayers.first?.motionElapsedTicks, 3550)
        XCTAssertEqual(machine.staticImageLayers.first?.standaloneVideoLayerTicks, 3550)
        XCTAssertEqual(machine.staticImageLayers.first?.motionIsAdvancing, false)

        try machine.completeIndefiniteClickWait()
        try machine.run()
        machine.advanceVisualClock(ticks: 500)
        XCTAssertEqual(machine.staticImageLayers.first?.motionElapsedTicks, 4050)
        XCTAssertEqual(machine.staticImageLayers.first?.standaloneVideoLayerTicks, 450)
        XCTAssertEqual(machine.staticImageLayers.first?.motionIsAdvancing, true)
    }

    func testIndependentImageLayerClockRemainderRoundTrips() throws {
        var live = ScriptStorage()
        try live.declare("Picture", category: "gvar", type: "img")
        let handle = try XCTUnwrap(live.images.keys.first)
        let digest = String(repeating: "a", count: 64)
        let source = ScriptLocation(sourceFile: "fixture.b", sourceSHA256: digest,
                                    byteOffset: 0, byteLength: 10, rangeSHA256: digest, lineNumber: 1)
        var image = try XCTUnwrap(live.images[handle])
        image.resource = source
        image.resourceName = "fixture.b"
        image.hasExtendedContainerMetadata = true
        image.hasIndependentActionClock = true
        image.animationSpeed = 50
        image.selectNativeMotion(0, at: 0, rowFlags: [1])
        image.motionElapsedBeforeSpeedChange = 1200
        image.layerClockRemainder = 4
        live.images[handle] = image
        live.savedObjectBaseWords[handle] = 0
        let payload = try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: live, repository: nil)
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + Data(repeating: 0, count: 4)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("picture".utf8)], objectPayloads: [handle: payload])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        let saved = try XCTUnwrap(arrays.summary(in: encoded, at: 0).imagePayloads.first)
        let resource = ScriptStorage.SavedImageResource(location: source, resourceName: "fixture.b", width: 1,
            height: 1, memberCount: 1, hasExtendedContainerMetadata: true, motionCount: 1, motionUpdateThreshold: 10)
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedGlobalImageIdentities(arrays,
            resources: [saved.decodedOffset: resource], savedState: encoded), 1)
        let restoredHandle = try XCTUnwrap(restored.images.keys.first)
        XCTAssertEqual(restored.images[restoredHandle]?.layerClockRemainder, 4)
        XCTAssertEqual(restored.images[restoredHandle]?.restoredMotionRemainder, 0)
        XCTAssertEqual(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: restoredHandle,
            storage: restored, repository: nil), payload)
        live.images[handle]?.layerClockRemainder = 4.5
        XCTAssertEqual(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle,
            storage: live, repository: nil), payload)
        live.images[handle]?.layerClockRemainder = -1
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle,
            storage: live, repository: nil))

        live.images[handle]?.motionElapsedBeforeSpeedChange = 0
        live.images[handle]?.layerClockRemainder = 0
        let originPayload = try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle,
            storage: live, repository: nil)
        let originData = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("picture".utf8)], objectPayloads: [handle: originPayload])
        let originArrays = try SaveVariableArrays.readCalVal(state: originData, at: 0)
        let originRecord = try XCTUnwrap(originArrays.summary(in: originData, at: 0).imagePayloads.first)
        var originStorage = ScriptStorage()
        XCTAssertEqual(try originStorage.stageSavedGlobalImageIdentities(originArrays,
            resources: [originRecord.decodedOffset: resource], savedState: originData), 1)
        let originImage = try XCTUnwrap(originStorage.images.values.first)
        XCTAssertEqual(originImage.motionElapsedHundredths(at: 0), 0)
        XCTAssertEqual(originImage.actionAdvancePercent, 50)
        XCTAssertNil(originImage.restoredMotionThreshold)

        image.hasIndependentActionClock = false
        image.animationSpeed = 100
        image.placement = [0, 0, 0]
        image.enabled = true
        image.motionElapsedBeforeSpeedChange = 0
        live.images[handle] = image
        let commands = Data("\\scp,Picture\n\\sp,1,1\n\\clk\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: commands, relativePath: "cursor-clock.s"))
        var machine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: program, index: 0,
            storage: live, repository: nil, wait: nil, maximumSteps: 100, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        try machine.run()
        machine.advanceVisualClock(ticks: 1500)
        XCTAssertEqual(machine.staticImageLayers.first?.motionElapsedTicks, 15)
    }

    func testImageAlphaOnlyColorRequestSavesAndResumesOpacity() throws {
        var live = ScriptStorage()
        try live.declare("Picture", category: "gvar", type: "img")
        let handle = try XCTUnwrap(live.images.keys.first)
        live.savedObjectBaseWords[handle] = 0
        live.images[handle]?.colorTransitionActive = true
        live.images[handle]?.colorTransitionChangesRGB = false
        live.images[handle]?.opacityEndpoint = (value: 30, remaining: 750, duration: 1000, repeats: 0)
        let payload = try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: live, repository: nil)
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + Data(repeating: 0, count: 4)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("picture".utf8)], objectPayloads: [handle: payload])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedGlobalImageIdentities(arrays, savedState: encoded), 1)
        let restoredHandle = try XCTUnwrap(restored.images.keys.first)
        XCTAssertEqual(restored.images[restoredHandle]?.presentedOpacity, live.images[handle]?.presentedOpacity)
        restored.images[restoredHandle]?.advanceOpacity(ticks: 750)
        XCTAssertEqual(restored.images[restoredHandle]?.presentedOpacity, 30)

        live.images[handle]?.colorTransitionChangesRGB = true
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: live, repository: nil))
    }

    func testImageLinearPlacementSaveRestoresTransition() throws {
        var live = ScriptStorage()
        try live.declare("Picture", category: "gvar", type: "img")
        let handle = try XCTUnwrap(live.images.keys.first)
        live.savedObjectBaseWords[handle] = 0
        live.images[handle]?.placement = [10, 20, 30]
        live.images[handle]?.transform = .init(depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)
        let target = ScriptStorage.ImageTransform(depth: 0, scale: [150, 80, 100], rotation: [0, 0, 0], loop: 0)
        live.placementTransitions[handle] = .init(destination: [110, 220, 30], duration: 1000,
                                                  elapsed: 250, destinationTransform: target)
        live.images[handle]?.generatorFilterRequests = ["mode"]
        live.images[handle]?.generatorFilterModeClock = 57
        live.images[handle]?.filterOverrides = [3: "sample-filter", 31: "last-filter"]
        let payload = try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: live, repository: nil)
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + Data(repeating: 0, count: 4)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("picture".utf8)], objectPayloads: [handle: payload])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        let image = try XCTUnwrap(arrays.summary(in: encoded, at: 0).imagePayloads.first)
        let motion = try XCTUnwrap(image.activePlacement)
        XCTAssertEqual(motion.origin, SIMD3(10, 20, 30))
        XCTAssertEqual(motion.destination, SIMD3(110, 220, 30))
        XCTAssertEqual(motion.destinationScale, SIMD3(150, 80, 100))
        XCTAssertEqual(motion.duration, 1000)
        XCTAssertEqual(motion.remaining, 750)
        XCTAssertEqual(motion.mode, 1)
        XCTAssertEqual(try image.generatorGroup?.utf16Text(in: encoded), "mode")
        XCTAssertEqual(image.generatorGroupRecords.first?.rawWordsAt04, [57, 1, 100, 0, 0, 0])
        XCTAssertEqual(try image.filterNames[3].utf16Text(in: encoded), "sample-filter")
        XCTAssertEqual(try image.filterNames[31].utf16Text(in: encoded), "last-filter")
        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedGlobalImageIdentities(arrays, savedState: encoded), 1)
        let restoredHandle = try XCTUnwrap(restored.images.keys.first)
        XCTAssertEqual(restored.images[restoredHandle]?.generatorFilterRequests, ["mode"])
        XCTAssertEqual(restored.images[restoredHandle]?.generatorFilterModeClock, 57)
        XCTAssertEqual(restored.images[restoredHandle]?.filterOverrides, [3: "sample-filter", 31: "last-filter"])
        XCTAssertThrowsError(try restored.requireSupportedSavedImageFiltersForAdoption())
        restored.images[restoredHandle]?.filterOverrides = [:]
        XCTAssertNoThrow(try restored.requireSupportedSavedImageFiltersForAdoption())
        live.placementTransitions[handle]?.savedMode = 2
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: live, repository: nil))
        live.images[handle]?.savedPlacementMode = 3
        live.images[handle]?.savedPlacementStrength = 75
        live.placementTransitions[handle] = .init(destination: [110, 220, 40], duration: 250,
            elapsed: 100, destinationTransform: .init(depth: 0, scale: [150, 80, 100], rotation: [0, 0, 0], loop: 0))
        let easedPayload = try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: live, repository: nil)
        let easedBytes = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("picture".utf8)], objectPayloads: [handle: easedPayload])
        let easedArrays = try SaveVariableArrays.readCalVal(state: easedBytes, at: 0)
        let eased = try XCTUnwrap(easedArrays.summary(in: easedBytes, at: 0).imagePayloads.first)
        XCTAssertEqual(eased.activePlacement?.mode, 3)
        XCTAssertEqual(eased.activePlacement?.remaining, 150)
        XCTAssertEqual(eased.activePlacement?.destinationScale, SIMD3(150, 80, 100))
        XCTAssertEqual(eased.rawPlacementStrength, 75)
        for (field, expected) in [(0x8fd, 75), (0x901, 150), (0x905, 36), (0x951, 132), (0x95d, 87)] {
            let current = easedBytes.withUnsafeBytes {
                Int32(littleEndian: $0.loadUnaligned(fromByteOffset: eased.fixedRecord.decodedOffset + field, as: Int32.self))
            }
            XCTAssertEqual(current, Int32(expected))
        }
        var easedRestored = ScriptStorage()
        XCTAssertEqual(try easedRestored.stageSavedGlobalImageIdentities(easedArrays, savedState: easedBytes), 1)
        let easedHandle = try XCTUnwrap(easedRestored.images.keys.first)
        XCTAssertEqual(easedRestored.placementTransitions[easedHandle]?.savedMode, 3)
        XCTAssertEqual(easedRestored.placementTransitions[easedHandle]?.elapsed, 100)
        XCTAssertEqual(easedRestored.images[easedHandle]?.transform?.scale, [100, 100, 100])
        live.images[handle]?.savedPlacementStrength = -100
        XCTAssertThrowsError(try SaveVisualObjectEncoder.encodeImageObjectPayload(handle: handle, storage: live, repository: nil))
    }

    func testNewActiveTimerBindingUsesVerifiedNativeConstructorDefaults() throws {
        let program = try ScriptProgram(ScriptDocument(data: Data("@@Tick\n\\ret\n".utf8),
                                                       relativePath: "new-timer-callback.s"))
        let label = "@@Tick"
        let index = try program.label(label)
        var live = ScriptStorage()
        try live.declare("SelectTimer", category: "gvar", type: "timer")
        let handle = try XCTUnwrap(live.timers.keys.first)
        live.timers[handle] = .init(callback: (program, index, label), enabled: true,
                                    elapsed: 7, argument: "", interval: 25)
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + Data(repeating: 0, count: 4)
        let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: live,
            newBindingKeys: [Data("selecttimer".utf8)])
        let arrays = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
        let payload = try XCTUnwrap(arrays.summary(in: encoded, at: 0).timerPayloads.first)
        XCTAssertTrue(payload.isSupportedEnabledCallbackTimer)
        XCTAssertEqual(payload.baseRecordWord, 0)
        XCTAssertEqual(payload.interval, 25)
        XCTAssertEqual(payload.elapsed, 7)
        XCTAssertEqual(payload.updateMask, 0xff)
        XCTAssertEqual(payload.secondaryUpdateMask, 0xff)
        XCTAssertEqual(payload.rawUpdateMode, 0)
        XCTAssertEqual(try payload.callbackStrings[0].utf16Text(in: encoded), label)

        var restored = ScriptStorage()
        XCTAssertEqual(try restored.stageSavedEnabledCallbackTimers(arrays, state: encoded, program: program), 1)
        let restoredHandle = try XCTUnwrap(restored.timers.keys.first)
        XCTAssertEqual(restored.timers[restoredHandle]?.callback?.label, label)
        XCTAssertEqual(restored.timers[restoredHandle]?.interval, 25)
        try restored.deleteGlobalBinding("SelectTimer")
        let removed = try SaveVariableArrays.encodeCalValValues(template: encoded, storage: restored)
        XCTAssertTrue(try SaveVariableArrays.readCalVal(state: removed, at: 0).records.isEmpty)
        var protected = encoded
        protected[24] = 0
        XCTAssertThrowsError(try SaveVariableArrays.encodeCalValValues(template: protected, storage: restored))
    }

    func testTimedWaitSaveMapsObjectCallParameterThroughSerializedParameterText() throws {
        let source = Data("@@Root\n\\sub,@@Child,,SelectTable\n\\ret\n@@Child\n\\clk,100\n\\cal,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "object-parameter-save.s"))
        var restored = ScriptStorage()
        try restored.declare("SelectTable", category: "gvar", type: "table")
        let tableHandle = try XCTUnwrap(restored.tables.keys.first)
        let callIndex = try XCTUnwrap(program.document.records.indices.first {
            program.document.records[$0].command.map(asciiLower) == "sub"
        })
        let childIndex = try program.label("@@Child")
        var locals: [Data: ScriptBinding] = [:]
        locals[Data("paramcount".utf8)] = .init(elements: [.integer(1)])
        locals[Data("paramint".utf8)] = .init(elements: Array(repeating: .integer(0), count: 16))
        locals[Data("paramstr".utf8)] = .init(elements: [.string("SelectTable")] + Array(repeating: .string(""), count: 15))
        try ScriptMachine.stageSavedCall(callee: program, anchor: program.document.records[childIndex].location,
            caller: program, returnIndex: callIndex + 1, catalog: nil, locals: locals, storage: &restored)
        XCTAssertEqual(restored.frames.last?.objectParameterNames[Data("selecttable".utf8)], tableHandle)
        XCTAssertTrue(ScriptMachine.liveObjectParametersAreRepresentable(try XCTUnwrap(restored.frames.last),
                                                                           storage: restored))
        restored.frames[1].stringParameters?[0] = "DifferentTable"
        XCTAssertFalse(ScriptMachine.liveObjectParametersAreRepresentable(try XCTUnwrap(restored.frames.last),
                                                                            storage: restored))
    }

    func testSavedLineTagReturnReconstructsRegisteredLocalCall() throws {
        let source = Data("@@Root\n^TAG\n\\ret\n@@Child\n\\clk,100\n\\cal,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "line-tag-return.s"))
        let tagIndex = try XCTUnwrap(program.document.records.indices.first {
            program.document.records[$0].kind == .lineTag
        })
        let childIndex = try program.label("@@Child")
        var storage = ScriptStorage()
        try storage.registerReplacement(key: "^TAG", value: "\\sub,@@Child")
        try ScriptMachine.stageSavedCall(callee: program, anchor: program.document.records[childIndex].location,
            caller: program, returnIndex: tagIndex + 1, catalog: nil, storage: &storage)
        XCTAssertEqual(storage.frames.count, 2)
        XCTAssertEqual(storage.frames.last?.entryLabel, "@@Child")
        XCTAssertTrue(storage.frames.last?.completedLineReturnCandidate == true)
        XCTAssertEqual(storage.frames.last?.returnIndex, tagIndex + 1)
    }

    func testSavedObjectAliasRestorationRequiresResolvedHandle() throws {
        var globalStorage = ScriptStorage()
        try globalStorage.declare("Target", category: "gvar", type: "table")
        let target = try XCTUnwrap(globalStorage.tables.keys.first)
        try globalStorage.declare("Alias", category: "gvar", type: "obj")
        let alias = Data("alias".utf8)
        globalStorage.globalAliasReferences[alias] = ["Target"]
        try globalStorage.resolveSavedGlobalObjectAliases()
        XCTAssertEqual(globalStorage.global[alias]?.first, .object(target))
        XCTAssertEqual(globalStorage.savedObjectAliasTexts(alias), ["Target"])
        var deletedTarget = globalStorage
        try deletedTarget.deleteGlobalBinding("Target")
        XCTAssertNil(deletedTarget.savedObjectAliasTexts(alias))
        XCTAssertNil(SaveVariableArrays.generatedBindingType(alias, in: deletedTarget))

        var frameStorage = globalStorage
        let localAlias = Data("localalias".utf8)
        frameStorage.frames.append(ScriptFrame(returnIndex: nil,
            locals: [localAlias: .init(elements: [.object(ScriptStorage.nullHandle)])],
            objectAliases: [localAlias], objectAliasReferences: [localAlias: ["Target"]]))
        try frameStorage.resolveSavedFrameObjectAliases(frameStorage.frames.count - 1)
        XCTAssertEqual(frameStorage.frames.last?.locals[localAlias]?.first, .object(target))

        var unresolved = ScriptStorage()
        try unresolved.declare("Alias", category: "gvar", type: "obj")
        unresolved.globalAliasReferences[alias] = ["Missing"]
        XCTAssertThrowsError(try unresolved.resolveSavedGlobalObjectAliases())
    }

    func testTimedWaitSaveEncodesLineTagCallReturnCursor() throws {
        let source = Data("@@Root\n\\scp,rep\n\\a,\"^TAG\",\"\\sub,@@Child\"\n^TAG\n\\ret\n@@Child\n\\clk,100\n\\cal,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "line-tag-timed-wait.s"))
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Root")
        try live.run()
        XCTAssertEqual(live.phase, .waiting)
        let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64),
                                                     allowsIndexedLocals: true)
        let reader = try SaveReaderCursor(threadState: thread)
        XCTAssertEqual(reader.routines.count, 2)
        XCTAssertEqual(reader.routines[1].controlBlocks.first?.rawState, 1)
    }

    func testMessageEncodesNativeBackgroundClockAndAllowsUnselectedBackground() throws {
        let handle: UInt64 = 42
        var message = ScriptStorage.MessageObject()
        message.enabled = true
        message.clearOutput()
        message.background = ScriptLocation(sourceFile: "test/windowframe.b",
            sourceSHA256: String(repeating: "0", count: 64), byteOffset: 0, byteLength: 0,
            rangeSHA256: Data().sha256Hex, lineNumber: 1)
        message.backgroundName = "windowframe.b"
        message.backgroundMemberCount = 2
        message.backgroundHasExtendedContainerMetadata = true
        message.textBounds = [0, 0, 100, 100]
        var storage = ScriptStorage()
        storage.messages[handle] = message
        storage.savedObjectBaseWords[handle] = 0

        let payload = try SaveVisualObjectEncoder.encodeMessageObjectPayload(handle: handle,
            storage: storage, repository: nil)
        XCTAssertFalse(payload.isEmpty)

        message.selectNativeBackgroundMotion(1, at: storage.visualTicks, rowFlags: [0, 0])
        message.backgroundMotionStartTick = storage.visualTicks - 37
        storage.messages[handle] = message
        let active = try SaveVisualObjectEncoder.encodeMessageObjectPayload(handle: handle,
            storage: storage, repository: nil)
        let fixedFields = [0x808, 0x80c, 0x810, 0x814, 0x894, 0x898]
        let words = active.withUnsafeBytes { bytes in
            fixedFields.map { Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: 12 + $0, as: Int32.self)) }
        }
        XCTAssertEqual(words, [1, 0, 100, 0, 0, 37])
    }

    func testMessageNativeResetMotionTupleIsNotTreatedAsSelectedAction() {
        XCTAssertTrue(SaveVariableArrays.MessagePayload.isNativeResetMotionState(
            rawActionIndex: 0, rawActionElapsed: 0, rawActionClockRemainder: 100,
            rawActionSpeed: 100, rawAnimationSpeed: 0))
        XCTAssertFalse(SaveVariableArrays.MessagePayload.isNativeResetMotionState(
            rawActionIndex: 0, rawActionElapsed: 1, rawActionClockRemainder: 100,
            rawActionSpeed: 100, rawAnimationSpeed: 0))
        XCTAssertFalse(SaveVariableArrays.MessagePayload.isNativeResetMotionState(
            rawActionIndex: 0, rawActionElapsed: 0, rawActionClockRemainder: 0,
            rawActionSpeed: 100, rawAnimationSpeed: 0))
        XCTAssertFalse(SaveVariableArrays.MessagePayload.isNativeResetMotionState(
            rawActionIndex: 1, rawActionElapsed: 0, rawActionClockRemainder: 100,
            rawActionSpeed: 100, rawAnimationSpeed: 0))
    }

    func testNestedIfSaveRestoresBothFrameControls() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = Data("@@Root\n\\if,0\n\\then\n\\cal,1/0\n\\else\n\\sub,@@Child\n\\end\n\\cal,7\n\\clk\n@@Child\n\\if,1\n\\then\n\\stop,@@!Imo_MesWaitAutoOnStop\n\\end\n\\ret\n@@!Imo_MesWaitAutoOnStop\n\\play\n\\ret\n".utf8)
        try source.write(to: directory.appendingPathComponent("nested.s"))
        let catalog = try ScriptModuleCatalog(entries: [.init(logicalPath: "nested.s", sourceFile: "nested.s", sourceSHA256: source.sha256Hex)])
        var repository: ScriptRepository? = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        var loadingRepository = try XCTUnwrap(repository)
        let program = try loadingRepository.load("nested.s")
        repository = loadingRepository
        var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Root", repository: repository)
        try live.run()
        let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let reader = try SaveReaderCursor(threadState: thread)
        XCTAssertEqual(reader.routines.map { $0.controlBlocks.map { $0.rawState } }, [[2], [1, 2]])
        var pinned = try XCTUnwrap(repository)
        let (returnPosition, returnIndex, caller, callerAnchor, returnStatus, resolution) = try SaveReaderCursor.routineReturnPosition(
            reader.routines[1].controlBlocks[0], in: thread, repository: &pinned)
        _ = returnPosition
        XCTAssertEqual(returnStatus, .verified)
        XCTAssertEqual(resolution, "unique_adjacent_sub_successor")
        repository = pinned
        let target = try reader.resolveResumeInstruction(in: thread, repository: &pinned)
        repository = pinned
        let childAnchor = program.document.records[try program.label("@@Child")].location
        var restored = ScriptStorage()
        try ScriptMachine.stageSavedFrameControls(program: caller, index: try XCTUnwrap(returnIndex), anchor: callerAnchor,
            blocks: reader.routines[0].controlBlocks, state: thread, repository: &repository, storage: &restored, frameIndex: 0)
        try ScriptMachine.stageSavedCall(callee: target.program, anchor: childAnchor, caller: caller,
            returnIndex: try XCTUnwrap(returnIndex), catalog: catalog, storage: &restored)
        try ScriptMachine.stageSavedFrameControls(program: target.program, index: target.index, anchor: childAnchor,
            blocks: Array(reader.routines[1].controlBlocks.dropFirst()), state: thread, repository: &repository, storage: &restored, frameIndex: 1)
        let resumed = try XCTUnwrap(ScriptMachine.probeSavedCalculations(program: target.program, index: target.index,
            storage: restored, repository: repository, savedStopLabel: "@@!Imo_MesWaitAutoOnStop", autoWaitClicks: 1))
        XCTAssertEqual(resumed.stopReason, "waiting_for_input_or_timer")
        XCTAssertTrue(resumed.steps.contains { $0.command == "cal" })
    }
    func testRoutineReturnPositionVerifiesExactPinnedCommandBoundary() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = Data("@@Root\n\\cal,1\n\\sub,@@Child\n\\cal,2\n@@Child\n\\ret\n".utf8)
        try source.write(to: directory.appendingPathComponent("test.s"))
        let catalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "test.s", sourceFile: "test.s", sourceSHA256: source.sha256Hex)
        ])
        var repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        _ = try repository.load("test.s")

        func appendInteger(_ value: Int32, to data: inout Data) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendText(_ value: String, to data: inout Data) throws {
            guard let encoded = value.data(using: .utf16LittleEndian),
                  let units = Int16(exactly: encoded.count / 2) else {
                throw ResourceError.rejected("test_reader_text_outside_profile")
            }
            var little = units.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
            data.append(encoded)
        }

        let strings = ["test.s", "Root"] + Array(repeating: "", count: 8)
        let control = try SaveReaderCursor.ControlBlock.encode(rawState: 1,
            rawValueAt38: 3, rawValueAt3C: 0, strings: strings)
        let routine = try SaveReaderCursor.Routine.encode(scope: Array(repeating: "", count: 16),
            rawState: 0, waitTime: 0, skipTime: 0, channel: 0,
            jumpLabel: "", eventLabel: "", eventName: "", resultSnapshot: nil,
            controlBlocks: [control])

        var reader = Data()
        appendInteger(10, to: &reader)
        appendInteger(3, to: &reader)
        appendInteger(0, to: &reader)
        reader.append(0)
        reader.append(Data(repeating: 0, count: 64))
        for value in ["", "test.s", "Root", "", ""] { try appendText(value, to: &reader) }
        appendInteger(0, to: &reader)
        let thread = try SaveReaderCursor.encodeThread(routines: [routine], reader: reader)
        let parsed = try SaveReaderCursor(threadState: thread)
        var pinned = repository
        let block = try XCTUnwrap(parsed.routines.first?.controlBlocks.first)
        let (position, instruction, program, _, status, resolution) = try SaveReaderCursor.routineReturnPosition(
            block, in: thread, repository: &pinned)

        XCTAssertEqual(status, .verified)
        XCTAssertEqual(resolution, "unique_pinned_source_command_boundary")
        XCTAssertEqual(position.lineNumber, 4)
        XCTAssertEqual(program.document.records[try XCTUnwrap(instruction)].command, "cal")
    }
    func testBlankPrefixReturnCursorRoundTrip() throws {
        for lineEnding in ["\n", "\r\n"] {
          for (precedingLine, skipFirstBlank) in [("hello", false), ("\\cal,7", false), ("\\cal,7", true)] {
            let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(".build/owned-save-tests/" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let setup = skipFirstBlank ? "\\gvar,int,PrefixCalls\n" : ""
            let skip = skipFirstBlank ? "\\cal,PrefixCalls=PrefixCalls+1\n\\if,PrefixCalls==1\\then\n\\ret\n\\end\n" : ""
            let sourceText = "@@@included.s\n@@Root\n\\gvar,int,Imo_SentenceFlag\n\(setup)\\cal,Imo_SentenceFlag=1\n\\scp,rep\n\\nt,\"\\subp,@@Blank\"\n\\et,\"\\subp,@@Text,,\"\n\\scp,\n\(precedingLine)\n\n\n\\cal,7\n\\clk\n@@AfterStop\n\\cal,Imo_SentenceFlag=0\n\\ret\n"
            let includedText = "@@Text\n\\ret\n@@Blank\n\(skip)\\if,Imo_SentenceFlag==0\\then\n\\ret\n\\end\n\\stop,@@!Imo_MesWaitAutoOnStop\n\\sub,@@AfterStop\n\\ret\n@@!Imo_MesWaitAutoOnStop\n\\play\n\\ret\n"
            let source = Data(sourceText.replacingOccurrences(of: "\n", with: lineEnding).utf8)
            let included = Data(includedText.replacingOccurrences(of: "\n", with: lineEnding).utf8)
            try source.write(to: directory.appendingPathComponent("blank.s"))
            try included.write(to: directory.appendingPathComponent("included.s"))
            let catalog = try ScriptModuleCatalog(entries: [
                .init(logicalPath: "blank.s", sourceFile: "blank.s", sourceSHA256: source.sha256Hex),
                .init(logicalPath: "included.s", sourceFile: "included.s", sourceSHA256: included.sha256Hex)])
            var repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
            let program = try repository.load("blank.s")
            var live = try ScriptMachine(program: program, allowExperimental: true, entryLabel: "@@Root", repository: repository)
            try live.run()
            XCTAssertEqual(live.phase, .waitingForEvent)
            XCTAssertTrue(live.traces.contains { $0.action == "blank_line_prefix_call_candidate" })
            let thread = try live.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
            try live.validateTimedWaitReturnCursors(thread)
            let reader = try SaveReaderCursor(threadState: thread)
            let block = try XCTUnwrap(reader.routines.last?.controlBlocks.first)
            XCTAssertEqual(Int(block.rawValueAt3C), "\\subp,@@Blank".utf16.count)
            let (_, instruction, caller, _, returnStatus, resolution) = try SaveReaderCursor.routineReturnPosition(block, in: thread,
                repository: &repository, emptyLineText: try reader.emptyLineText.utf16Text(in: thread))
            XCTAssertEqual(returnStatus, .verified)
            XCTAssertEqual(resolution, "verified_blank_line_successor")
            let index = try XCTUnwrap(instruction)
            XCTAssertEqual(caller.document.records[index - 1].kind, .empty)
            let blankRun = caller.document.records[index - 1]
            let successor = caller.document.records[index]
            XCTAssertEqual(successor.location.lineNumber, blankRun.location.lineNumber + blankRun.lineCount)
            XCTAssertEqual(successor.location.byteOffset, blankRun.location.byteOffset + blankRun.location.byteLength)
            if skipFirstBlank { XCTAssertEqual(caller.document.records[index - 2].kind, .empty) }
            let target = try reader.resolveResumeInstruction(in: thread, repository: &repository)
            let anchor = caller.document.records[try caller.label("@@Blank")].location
            var restored = ScriptStorage()
            try restored.restoreReaderPrefixes(reader, in: thread)
            let savedLocal = Data("savedlocal".utf8)
            try ScriptMachine.stageSavedCall(callee: target.program, anchor: anchor, caller: caller,
                returnIndex: index, catalog: catalog,
                locals: [savedLocal: ScriptBinding(elements: [.integer(17)])], storage: &restored)
            XCTAssertEqual(restored.frames.count, 2)
            XCTAssertEqual(restored.frames.last?.locals[savedLocal]?.first, .integer(17))
            XCTAssertThrowsError(try ScriptMachine.stageSavedCall(callee: target.program, anchor: anchor, caller: caller,
                returnIndex: index, catalog: catalog, storage: &restored))
            restored.global[Data("imo_sentenceflag".utf8)] = ScriptBinding(elements: [.integer(1)])
            let expandedTarget = try ScriptMachine.mapSavedPosition(
                (target.program, target.index, anchor), to: caller)
            if precedingLine == "\\cal,7", !skipFirstBlank {
                var resumedProgress = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(
                    program: expandedTarget.program, index: expandedTarget.index, storage: restored,
                    repository: repository, wait: nil, stopLabel: "@@!Imo_MesWaitAutoOnStop",
                    maximumSteps: 1000, retainFullTrace: true, imageLoader: nil, imageMemberLookup: nil,
                    imageExtendedValues: nil, imageMotionNames: nil))
                resumedProgress.allowLabelProgressCandidate = true
                try resumedProgress.dispatchStopCallback()
                try resumedProgress.run()
                XCTAssertGreaterThan(resumedProgress.labelProgressReturnOutcomes["advanced"] ?? 0, 0)
            }
            let resumed = try XCTUnwrap(ScriptMachine.probeSavedCalculations(program: expandedTarget.program,
                index: expandedTarget.index, storage: restored, repository: repository,
                savedStopLabel: "@@!Imo_MesWaitAutoOnStop", autoWaitClicks: 1))
            XCTAssertEqual(resumed.stopReason, "waiting_for_input_or_timer")
            XCTAssertTrue(resumed.steps.contains { $0.command == "sub" })
            XCTAssertThrowsError(try SaveReaderCursor.routineReturnPosition(block, in: thread,
                repository: &repository, emptyLineText: "\\subp,@@Blank,extra"))
          }
        }
    }
    func testSavedBlankPrefixRejectsInternalLabel() throws {
        let source = Data("@@!Internal\n\n\\cal,7\n@@Blank\n\\ret\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "internal.s"))
        let blank = try XCTUnwrap(program.document.records.firstIndex { $0.kind == .empty })
        let anchor = program.document.records[try program.label("@@Blank")].location
        var storage = ScriptStorage()
        storage.noWordLineText = "\\subp,@@Blank"
        XCTAssertThrowsError(try ScriptMachine.stageSavedCall(callee: program, anchor: anchor, caller: program,
            returnIndex: blank + 1, catalog: nil, storage: &storage))
        XCTAssertEqual(storage.frames.count, 1)
    }
    func testSavedConsecutiveBlankPrefixCanRestore() throws {
        let source = Data("@@Root\n\\cal,7\n\n\n\\cal,8\n@@Blank\n\\ret\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "consecutive.s"))
        let blanks = program.document.records.indices.filter { program.document.records[$0].kind == .empty }
        XCTAssertEqual(blanks.count, 2)
        let second = try XCTUnwrap(blanks.last)
        let anchor = program.document.records[try program.label("@@Blank")].location
        var storage = ScriptStorage()
        storage.noWordLineText = "\\subp,@@Blank"
        try ScriptMachine.stageSavedCall(callee: program, anchor: anchor, caller: program,
            returnIndex: second + 1, catalog: nil, storage: &storage)
        XCTAssertEqual(storage.frames.count, 2)
    }
    func testPlainSlotEnvelopeRoundTrip() throws {
        let state = Data("thread\0\0".utf8) + Data([1, 2, 3])
        let metadata = ["A", "雪", "", "", "", "", "", ""]
        let thumbnail = Data([0xff, 0xd8, 0xff, 0xd9])
        let encoded = try SaveEnvelope.encodeSlot(state: state, metadata: metadata,
                                                  thumbnail: thumbnail, savedDays: 45_000.5)
        // Independently assembled with Python struct and save_slot_probe.payload_checksum.
        XCTAssertEqual(encoded.sha256Hex, "c9588ba6a5420df7288be242052c806e09e49096ed9e9e9ad758b0838d5af507")
        let slot = try XCTUnwrap(SaveEnvelope(encoded).slot)
        XCTAssertEqual(slot.headerVersion, 10)
        XCTAssertEqual(slot.savedLocalTime?.hour, 12)
        XCTAssertEqual(Data(encoded.dropFirst(slot.thumbnail.offset).prefix(slot.thumbnail.length)), thumbnail)
        XCTAssertEqual(try SaveEnvelope.readSlotMetadata(encoded), metadata)
        XCTAssertEqual(try SaveEnvelope.decodeSlotState(encoded), state)
        let verification = Data(repeating: 0x5a, count: 40)
        let withVerification = try SaveEnvelope.encodeSlot(state: state, metadata: metadata, thumbnail: thumbnail,
                                                            savedDays: 45_000.5, headerVerification: verification)
        let section = try XCTUnwrap(SaveEnvelope(withVerification).slot?.headerVerification)
        XCTAssertEqual(withVerification.subdata(in: section.offset..<(section.offset + section.length)), verification)
        let clear = Data(repeating: 0x5a, count: 40)
        let encodedPrefix = try SaveEnvelope.encodeSlot(state: Data(clear.prefix(32)), metadata: metadata,
                                                        thumbnail: Data(), savedDays: 0, seed: 123)
        let storedVerification = Data(encodedPrefix.suffix(32)) + clear.suffix(8)
        let verifiedHeader = try SaveEnvelope.encodeSlot(state: state, metadata: metadata,
            thumbnail: thumbnail, savedDays: 45_000.5, headerVerification: storedVerification)
        XCTAssertNoThrow(try SaveEnvelope.verifySlotHeader(verifiedHeader, clearTemplate: clear, seed: 123))
        XCTAssertThrowsError(try SaveEnvelope.verifySlotHeader(verifiedHeader, clearTemplate: clear, seed: 124))
        XCTAssertEqual(try SaveEnvelope.validatedSlotSeed(verifiedHeader, clearTemplate: clear), 123)
        var wrongTemplate = clear
        wrongTemplate[39] = 0
        XCTAssertThrowsError(try SaveEnvelope.validatedSlotSeed(verifiedHeader, clearTemplate: wrongTemplate))
    }

    func testSlotEnvelopeRejectsNegativeHeaderVersion() throws {
        let encoded = try SaveEnvelope.encodeSlot(state: Data("thread\0\0".utf8), metadata: Array(repeating: "", count: 8),
            thumbnail: Data(), savedDays: 45_000.5)
        var payload = Data(encoded.dropFirst(12))
        withUnsafeBytes(of: Int32(-1).littleEndian) { payload.replaceSubrange(56..<60, with: $0) }

        XCTAssertThrowsError(try SaveEnvelope(SaveEnvelope.wrapPayload(payload))) { error in
            XCTAssertEqual(String(describing: error), "unsupported_slot_header_version")
        }
    }

    func testNativeRunLengthSlotRoundTripAndHeaderVerification() throws {
        let state = Data("thread\0\0".utf8) + Data((0..<257).map { UInt8(truncatingIfNeeded: $0 * 37) })
        let metadata = ["slot", "", "", "", "", "", "", ""]
        let thumbnail = Data([0xff, 0xd8, 0xff, 0xd9])
        let clearHeader = Data((0..<40).map { UInt8(truncatingIfNeeded: $0 * 11 + 7) })
        let seed: UInt32 = 0x34a9_17c2

        let encoded = try SaveEnvelope.encodeSlot(state: state, metadata: metadata, thumbnail: thumbnail,
            savedDays: 45_000.5, seed: seed, packedCodec: 1, clearHeaderTemplate: clearHeader)

        let slot = try XCTUnwrap(SaveEnvelope(encoded).slot)
        XCTAssertTrue(slot.transformed)
        XCTAssertTrue(slot.packed)
        XCTAssertEqual(slot.codec, 1)
        XCTAssertEqual(try SaveEnvelope.decodeSlotState(encoded, seed: seed), state)
        XCTAssertNoThrow(try SaveEnvelope.verifySlotHeader(encoded, clearTemplate: clearHeader, seed: seed))
        XCTAssertEqual(try SaveEnvelope.validatedSlotSeed(encoded, clearTemplate: clearHeader), seed)
        XCTAssertThrowsError(try SaveEnvelope.decodeSlotState(encoded))
    }

    func testSystemDataCanStartWithoutDonorAndRollBackNewFile() throws {
        let header = Data((0..<44).map(UInt8.init))
        var storage = ScriptStorage()
        try storage.declare("StoryFlag", category: "svar", type: "int")
        try storage.write("StoryFlag", .integer(7))
        storage.fileLogValues[Data("image".utf8)] = 3
        storage.lineLogValues[Data("route@@label".utf8)] = 12
        let bytes = try SaveSystemData.encodeNew(from: storage, headerTemplate: header, seed: 41)
        let restored = try SaveSystemData(data: bytes, headerTemplate: header)
        XCTAssertEqual(try restored.scalarBindings()[Data("storyflag".utf8)]?.elements, [.integer(7)])
        XCTAssertEqual(restored.fileLog.values, storage.fileLogValues)
        XCTAssertEqual(restored.labelLog.values, storage.lineLogValues)

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-system-data-rollback/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try SafeDirectory(root)
        try directory.replaceAtomically("SystemData.dat", data: bytes, expectedDestination: .absent)
        XCTAssertThrowsError(try directory.removeCreatedFile("SystemData.dat", sha256: Data().sha256Hex,
                                                              limit: SaveEnvelope.maxFileBytes))
        XCTAssertEqual(try directory.read("SystemData.dat"), bytes)
        try directory.removeCreatedFile("SystemData.dat", sha256: bytes.sha256Hex, limit: SaveEnvelope.maxFileBytes)
        XCTAssertTrue(try directory.entries().isEmpty)
    }

    func testLegacySystemDataReencodesChangedCP932ValuesAndLogs() throws {
        let header = Data((0..<32).map(UInt8.init))
        var storage = ScriptStorage()
        try storage.declare("StoryText", category: "svar", type: "str")
        try storage.write("StoryText", .string("初回"))
        let original = try SaveSystemData.encodeNew(from: storage, headerTemplate: header, seed: 41)
        let donor = try SaveSystemData(data: original, headerTemplate: header)
        try storage.write("StoryText", .string("更新"))
        storage.fileLogValues[Data("image/背景".utf8)] = 3
        storage.lineLogValues[Data("route@@章".utf8)] = 12
        let updated = try donor.replacingScalars(from: storage)
        XCTAssertNotEqual(updated, original)
        let restored = try SaveSystemData(data: updated, headerTemplate: header)
        XCTAssertEqual(try restored.scalarBindings()[Data("storytext".utf8)]?.elements, [.string("更新")])
        XCTAssertEqual(restored.fileLog.values, storage.fileLogValues)
        XCTAssertEqual(restored.labelLog.values, storage.lineLogValues)
    }

    func testLegacySlotValidatesFixedHeaderAndDecodesStoredState() throws {
        let template = Data((0..<32).map(UInt8.init))
        let metadata = ["最初", "", "場面", "Chapter", "", "", "終"]
        let thumbnail = Data([0xff, 0xd8, 0xff, 0xd9])
        let state = Data((0..<75).map(UInt8.init))
        let slotBytes = try SaveLegacySlot.encode(state: state, thumbnail: thumbnail, metadata: metadata,
                                                  savedLocalDays: 46_000.5, headerTemplate: template, seed: 321)
        let slot = try SaveLegacySlot(data: slotBytes, headerTemplate: template)
        XCTAssertEqual(slot.summary.version, 5)
        XCTAssertEqual(slot.summary.codec, 1)
        XCTAssertEqual(slot.metadata, metadata)
        XCTAssertEqual(slot.savedLocalDays, 46_000.5)
        XCTAssertEqual(slot.summary.savedLocalTime?.year, 2025)
        XCTAssertEqual(slot.summary.savedLocalTime?.month, 12)
        XCTAssertEqual(slot.summary.savedLocalTime?.day, 9)
        XCTAssertEqual(slot.summary.savedLocalTime?.hour, 12)
        XCTAssertEqual(slot.summary.savedMillisecond, 0)
        XCTAssertEqual(slot.summary.thumbnail.offset, 1040)
        XCTAssertEqual(slot.summary.thumbnail.length, thumbnail.count)
        XCTAssertEqual(try slot.decodeState(), state)
        XCTAssertThrowsError(try SaveEnvelope(slotBytes))
        XCTAssertThrowsError(try SaveLegacySlot(data: slotBytes, headerTemplate: Data(repeating: 0, count: 32)))

        var invalidPayload = Data(slotBytes.dropFirst(12))
        invalidPayload[0x1a] = 128
        XCTAssertThrowsError(try SaveLegacySlot(data: SaveEnvelope.wrapPayload(invalidPayload, usesLegacyChecksum: true),
                                                headerTemplate: template))
    }

    func testLegacySlotAndSystemDataPublishAsOneV5Transaction() throws {
        let slotTemplate = Data((0..<32).map(UInt8.init))
        let systemTemplate = Data((32..<64).map(UInt8.init))
        let state = Data((0..<257).map { UInt8(truncatingIfNeeded: $0 &* 13) })
        let metadata = ["最初", "", "場面", "Chapter", "", "", "終"]
        let slotBytes = try SaveLegacySlot.encode(state: state, thumbnail: Data(), metadata: metadata,
            savedLocalDays: 46_000.5, headerTemplate: slotTemplate, seed: 321)
        let systemBytes = try SaveSystemData.encodeNew(from: ScriptStorage(), headerTemplate: systemTemplate, seed: 321)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/legacy-slot-v5-transaction/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try SafeDirectory(root)

        try SaveTransaction.withRecoveredDirectory(directory,
            legacySlotHeaderTemplate: slotTemplate, legacySystemHeaderTemplate: systemTemplate) { transaction in
            _ = try transaction.replacePair(slotName: "SaveData1.svd", slotData: slotBytes, slotSeed: 321,
                expectedSlot: .absent, systemName: "SystemData.dat", originalSystem: nil,
                updatedSystem: systemBytes)
        }

        let publishedSlot = try directory.read("SaveData1.svd", limit: SaveEnvelope.maxFileBytes)
        XCTAssertEqual(try SaveLegacySlot(data: publishedSlot, headerTemplate: slotTemplate).decodeState(), state)
        _ = try SaveSystemData(data: directory.read("SystemData.dat", limit: SaveEnvelope.maxFileBytes),
                               headerTemplate: systemTemplate)
        XCTAssertFalse(try directory.entries().contains { $0.name == ".mangekyou-save-transaction" })
        var storage = ScriptStorage()
        try storage.recordSessionSaveSlot(name: "SaveData1.svd", bytes: publishedSlot,
                                          legacyHeaderTemplate: slotTemplate)
        XCTAssertTrue(try storage.containsSessionSave("SaveData1.svd"))
        XCTAssertEqual(storage.sessionSaveMetadata[Data("savedata1.svd".utf8)]?.strings, metadata + [""])
    }

    func testLegacySlotInventoryRecognizesThirdTitleV5Files() throws {
        let template = Data((0..<32).map(UInt8.init))
        let metadata = ["最初", "", "場面", "Chapter", "", "", "終"]
        let thumbnail = Data([0xff, 0xd8, 0xff, 0xd9])
        let state = Data((0..<75).map(UInt8.init))
        let slot = try SaveLegacySlot.encode(state: state, thumbnail: thumbnail, metadata: metadata,
                                             savedLocalDays: 46_000.5, headerTemplate: template, seed: 321)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/legacy-slot-inventory/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try SafeDirectory(root)
        try directory.replaceAtomically("SaveData1.svd", data: slot, expectedDestination: .absent)

        let entries = try SaveSlotInventory.scanForPlayback(directory, headerTemplate: template)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entry.name, "SaveData1.svd")
        XCTAssertEqual(entry.status, .verified)
        XCTAssertEqual(entry.legacySlot?.version, 5)
        XCTAssertEqual(entry.metadata, metadata)
        XCTAssertEqual(entry.sourceSHA256, slot.sha256Hex)
        XCTAssertEqual(entry.stateValidation, .notTested)
        XCTAssertEqual(entry.stateValidationIssue, "legacy_full_state_requires_audio_channel_counts")
        XCTAssertEqual(entry.legacyRuntimeResumeStatus, .notTested)
        XCTAssertEqual(entry.legacyRuntimeResumeIssue, "legacy_runtime_resume_not_tested")
        XCTAssertEqual(entry.thumbnail?.rangeSHA256, thumbnail.sha256Hex)
    }

    func testLegacyIndexedLocalScalarsRewriteExistingIntAndStringRecords() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func scalar(_ name: String, type: String, kind: UInt8, value: Data) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = kind
            return try fixed + ansi(name) + ansi(type) + word(1) + word(1) + word(1) + word(1) + word(1) + value
        }

        var state = Data("CalVal\0\0".utf8) + word(1) + word(0) + word(0)
        state += Data("ValIdx\0\0".utf8) + word(0) + word(2)
        state += word(2)
        state += try scalar("LocalInt", type: "int", kind: 0, value: word(7))
        state += try scalar("LocalText", type: "str", kind: 1, value: ansi("before"))
        state += word(2)
        state += try scalar("LocalInt", type: "int", kind: 0, value: word(9))
        state += try scalar("LocalText", type: "str", kind: 1, value: ansi("second"))
        let variables = try SaveLegacyVariableArrays(state: state, at: 0)

        var frame = ScriptFrame(returnIndex: nil)
        frame.locals[Data("localint".utf8)] = ScriptBinding(elements: [.integer(13)])
        frame.locals[Data("localtext".utf8)] = ScriptBinding(elements: [.string("更新")])
        var secondFrame = ScriptFrame(returnIndex: nil)
        secondFrame.parameterCount = 0
        secondFrame.locals[Data("localint".utf8)] = ScriptBinding(elements: [.integer(29)])
        secondFrame.locals[Data("localtext".utf8)] = ScriptBinding(elements: [.string("二番目")])
        let rewrittenState = try variables.replacingIndexedLocalScalars(in: state, frames: [frame, secondFrame])
        let rewritten = try SaveLegacyVariableArrays(state: rewrittenState, at: 0)
        XCTAssertEqual(rewritten.indexedGroups.count, 2)
        let firstGroup = rewritten.indexedGroups[0]
        let secondGroup = rewritten.indexedGroups[1]
        guard case .integers(let firstIntegers) = firstGroup.records[0].values,
              case .strings(let firstStrings) = firstGroup.records[1].values,
              case .integers(let secondIntegers) = secondGroup.records[0].values,
              case .strings(let secondStrings) = secondGroup.records[1].values else {
            return XCTFail("expected rewritten indexed integer and string locals")
        }
        XCTAssertEqual(firstIntegers, [13])
        XCTAssertEqual(try firstStrings.map { try $0.cp932Text(in: rewrittenState) }, ["更新"])
        XCTAssertEqual(secondIntegers, [29])
        XCTAssertEqual(try secondStrings.map { try $0.cp932Text(in: rewrittenState) }, ["二番目"])
    }

    func testLegacyV5WriterCreatesIndexedGroupsForLiveScalarFrames() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func scalar(_ name: String, type: String, kind: UInt8, value: Data) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = kind
            return try fixed + ansi(name) + ansi(type) + word(1) + word(1) + word(1) + word(1) + word(1) + value
        }

        var state = Data("CalVal\0\0".utf8) + word(1) + word(0) + word(2)
        state += try scalar("ExampleInt", type: "int", kind: 0, value: word(4))
        state += try scalar("ExampleText", type: "str", kind: 1, value: ansi("old"))
        state += Data([0x44, 0x55, 0x66, 0x77])
        let variables = try SaveLegacyVariableArrays(state: state, at: 0)
        XCTAssertTrue(variables.indexedGroups.isEmpty)

        var firstFrame = ScriptFrame(returnIndex: nil)
        firstFrame.locals[Data("localint".utf8)] = ScriptBinding(elements: [.integer(13)])
        var secondFrame = ScriptFrame(returnIndex: nil)
        secondFrame.locals[Data("localtext".utf8)] = ScriptBinding(elements: [.string("更新")])
        let rewrittenState = try variables.replacingIndexedLocalScalars(in: state, frames: [firstFrame, secondFrame])
        let rewritten = try SaveLegacyVariableArrays(state: rewrittenState, at: 0)
        XCTAssertEqual(rewritten.indexedGroups.count, 2)
        guard case .integers(let integers) = rewritten.indexedGroups[0].records[0].values,
              case .strings(let strings) = rewritten.indexedGroups[1].records[0].values else {
            return XCTFail("expected generated integer and string local groups")
        }
        XCTAssertEqual(integers, [13])
        XCTAssertEqual(try strings.map { try $0.cp932Text(in: rewrittenState) }, ["更新"])
        XCTAssertEqual(Data(rewrittenState[rewritten.nextDecodedOffset...]), Data([0x44, 0x55, 0x66, 0x77]))
    }

    func testLegacyV5ImageGeneratorRecordRoundTripsRestrictedModeZeroRequest() throws {
        let request = try ScriptStorage.GeneratorRequest.title03Candidate(
            index: 9, arguments: [13, 55, 42, 0, 0, 0, 8, 1])
        XCTAssertEqual(request.index, 3)
        XCTAssertEqual(request.arguments, [0, 55, 42, 0, 0, 0, 0, 1])
        XCTAssertTrue(request.active)
        XCTAssertEqual(request.currentTime, 0)
        XCTAssertTrue(LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests([3: request]))

        let record = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(request)
        XCTAssertEqual(record.count, 48)
        var slots = Array(repeating: LegacyV5GeneratorStateCandidate.emptyTGeneratorRecord, count: 4)
        slots[3] = record
        let restored = try LegacyV5GeneratorStateCandidate.restoredTGeneratorRequests(from: slots)
        let restoredRequest = try XCTUnwrap(restored[3])
        XCTAssertEqual(restoredRequest.arguments, request.arguments)
        XCTAssertEqual(restoredRequest.active, request.active)
        XCTAssertEqual(restoredRequest.currentTime, request.currentTime)

        let nonzeroOutput = try ScriptStorage.GeneratorRequest.title03Candidate(
            index: 0, arguments: [0, 55, 42, 1, 0, 0, 0, 0])
        XCTAssertFalse(LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests([0: nonzeroOutput]))
        XCTAssertThrowsError(try LegacyV5GeneratorStateCandidate.tGeneratorRecord(nonzeroOutput))
    }

    func testLegacySimpleImageSceneRewritesMappedFieldsAndPreservesSceneTail() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        let path = "image/scene.png"
        let resource = ScriptLocation(sourceFile: "data7.pack/image/scene.png",
            sourceSHA256: String(repeating: "a", count: 64), byteOffset: 0, byteLength: 8,
            rangeSHA256: String(repeating: "b", count: 64), lineNumber: 1)
        var fixed = Data(repeating: 0, count: 0x12a8)
        fixed[0xdf2] = 1
        fixed[0xdf3] = 6
        fixed.replaceSubrange(0xc3d..<0xc41, with: word(100))
        fixed.replaceSubrange(0xc42..<0xc46, with: word(1))
        fixed.replaceSubrange(0xc46..<0xc4a, with: word(3))
        for offset in [0xc4e, 0xc52, 0xc56, 0xc5a, 0xc5e, 0xc62, 0xee6, 0xeea, 0xeee] {
            fixed.replaceSubrange(offset..<(offset + 4), with: word(100))
        }
        for offset in [0xe8a, 0xe8e, 0xe92] {
            fixed.replaceSubrange(offset..<(offset + 4), with: word(0x00ff_ffff))
        }
        var sceneBytes = fixed
        for _ in 0..<16 { sceneBytes += try ansi("") }
        for _ in 0..<32 { sceneBytes += try ansi("") + word(0) }
        for _ in 0..<2 {
            for _ in 0..<32 { sceneBytes += try ansi("") }
        }
        sceneBytes += Data(repeating: 0, count: 256)
        for _ in 0..<4 { sceneBytes += word(3) + Data(repeating: 0, count: 44) }
        sceneBytes += try ansi("")

        let parsed = try sceneBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, sceneBytes.count)
            return scene
        }
        var liveLayerFlagSceneBytes = sceneBytes
        let layerFlagsStart = parsed.layerFlags.decodedOffset
        liveLayerFlagSceneBytes.replaceSubrange(layerFlagsStart..<(layerFlagsStart + 256),
                                                with: Data(repeating: 1, count: 256))
        let liveLayerFlagScene = try liveLayerFlagSceneBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            return try SaveLegacyScenePair.readScene(in: &cursor)
        }
        var staticImage = ScriptStorage.ImageObject()
        staticImage.resource = resource
        staticImage.resourceName = path
        staticImage.memberCount = 1
        let liveLayerFlagBytes = try liveLayerFlagScene.replacingSimpleImageState(in: liveLayerFlagSceneBytes,
            image: staticImage, sourceName: path, hasActivePlacementTransition: false)
        let liveLayerFlagRoundTrip = try liveLayerFlagBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            return try SaveLegacyScenePair.readScene(in: &cursor)
        }
        XCTAssertEqual(try liveLayerFlagRoundTrip.layerFlags.verifiedBytes(in: liveLayerFlagBytes),
                       Data(repeating: 1, count: 256))
        var mismatchedLayerFlags = staticImage
        mismatchedLayerFlags.layerAuxiliaryFlags = Array(repeating: 0, count: 256)
        XCTAssertThrowsError(try liveLayerFlagScene.replacingSimpleImageState(in: liveLayerFlagSceneBytes,
            image: mismatchedLayerFlags, sourceName: path, hasActivePlacementTransition: false)) { error in
            XCTAssertTrue(String(describing: error).contains("legacy_layer_flags_live_mismatch"))
        }
        var image = ScriptStorage.ImageObject()
        image.enabled = true
        image.savedDrawGate = false
        image.inputMask = 0x12345678
        image.outputMask = 0x7f
        image.nativeTabParameter = 137
        image.nativeRuntimeActionSpeed = 145
        image.nativeVtnValue = 5
        image.animationSpeed = 145
        image.hasIndependentActionClock = true
        image.nativeSPParameters = SIMD2(31, 47)
        image.extendedScalarValues = [0: 17, 11: 3, 31: -9]
        image.setNativeBlendMode(3)
        image.setNativeTextureFilter(2)
        image.drawChannel = 2
        image.alignment = (50, -100)
        image.motion = .init(mode: 3, strength: 140)
        image.resource = resource
        image.resourceName = path
        image.memberCount = 2
        image.placement = [10, 20, 30]
        image.immediateOpacity = 128
        image.opacityEndpoint = (255, 5, 10, 0)
        let rewrittenBytes = try parsed.replacingSimpleImageState(in: sceneBytes, image: image,
            sourceName: path, hasActivePlacementTransition: false)
        XCTAssertEqual(rewrittenBytes.count, sceneBytes.count)
        XCTAssertEqual(Data(rewrittenBytes[parsed.nextDecodedOffset...]), Data())

        let rewrittenScene = try rewrittenBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, rewrittenBytes.count)
            return scene
        }
        XCTAssertEqual(try rewrittenScene.inlineInputs[0].cp932Text(in: rewrittenBytes), path)
        XCTAssertEqual(rewrittenScene.drawGate, 0)
        XCTAssertEqual(rewrittenScene.enableFlag, 1)
        XCTAssertEqual(rewrittenScene.placement.current, [10, 20, 30])
        XCTAssertEqual(rewrittenScene.opacity.current, 192)
        XCTAssertEqual(rewrittenScene.opacity.start, 128)
        XCTAssertEqual(rewrittenScene.opacity.target, 255)
        XCTAssertEqual(rewrittenScene.opacity.remainingTicks, 5)
        XCTAssertEqual(rewrittenScene.opacity.duration, 10)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa93, as: Int32.self)
        }), 0x12345678)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa97, as: Int32.self)
        }), 0x7f)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xc42, as: Int32.self)
        }), 137)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xc46, as: Int32.self)
        }), 6)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x81e, as: Int32.self)
        }), 2)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa8b, as: Int32.self)
        }), 50)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa8f, as: Int32.self)
        }), -100)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xc3d, as: Int32.self)
        }), 145)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa9b, as: Int32.self)
        }), 31)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa9f, as: Int32.self)
        }), 47)
        XCTAssertEqual(Float(bitPattern: UInt32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xdc4, as: UInt32.self)
        })), 17)
        let reservedScalarBits = UInt32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xdf0, as: UInt32.self)
        })
        XCTAssertEqual(reservedScalarBits, 0x0601_0000)
        XCTAssertEqual(rewrittenBytes[0xdf2], 1)
        XCTAssertEqual(rewrittenBytes[0xdf3], 6)
        XCTAssertEqual(Int32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xdf4, as: Int32.self)
        }), 3)
        XCTAssertEqual(rewrittenBytes[0xdf8], 2)
        XCTAssertEqual(Float(bitPattern: UInt32(littleEndian: rewrittenBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xdc4 + 31 * 4, as: UInt32.self)
        })), -9)
        let restored = try rewrittenScene.restoreImage(in: rewrittenBytes) { _ in
            var resolved = ScriptStorage.ImageObject()
            resolved.resource = resource
            resolved.resourceName = path
            resolved.memberCount = 2
            return resolved
        }
        XCTAssertEqual(restored.enabled, true)
        XCTAssertEqual(restored.savedDrawGate, false)
        XCTAssertEqual(restored.inputMask, 0x12345678)
        XCTAssertEqual(restored.outputMask, 0x7f)
        XCTAssertEqual(restored.placement, [10, 20, 30])
        XCTAssertEqual(restored.presentedOpacity, 192)
        XCTAssertEqual(restored.nativeTabParameter, 137)
        XCTAssertEqual(restored.nativeRuntimeActionSpeed, 145)
        XCTAssertEqual(restored.nativeVtnValue, 5)
        XCTAssertEqual(restored.extendedScalarValues[0], 17)
        XCTAssertEqual(restored.extendedScalarValues[11]?.bitPattern, 0x0601_0000)
        XCTAssertEqual(restored.extendedScalarValues[12]?.bitPattern, 3)
        XCTAssertEqual(restored.extendedScalarValues[13]?.bitPattern, 2)
        XCTAssertEqual(restored.extendedScalarValues[31], -9)
        XCTAssertEqual(restored.blendMode, 3)
        XCTAssertEqual(restored.textureFilter, 2)
        XCTAssertEqual(restored.drawChannel, 2)
        XCTAssertEqual(restored.alignment?.x, 50)
        XCTAssertEqual(restored.alignment?.y, -100)
        XCTAssertNil(restored.motion)
        XCTAssertEqual(restored.memberCount, 2)
        XCTAssertEqual(restored.animationSpeed, 145)
        XCTAssertTrue(restored.hasIndependentActionClock)
        XCTAssertEqual(restored.nativeSPParameters, SIMD2(31, 47))

        var imageWithoutSP = image
        imageWithoutSP.nativeSPParameters = nil
        let defaultSP = try rewrittenScene.replacingSimpleImageState(in: rewrittenBytes, image: imageWithoutSP,
            sourceName: path, hasActivePlacementTransition: false)
        XCTAssertEqual(defaultSP.subdata(in: 0xa9b..<0xaa3), Data(repeating: 0, count: 8))

        var generatorRequest = try ScriptStorage.GeneratorRequest.title03Candidate(
            index: 1, arguments: [0, 55, 42, 0, 0, 0, 0, 1])
        generatorRequest.currentTime = 7
        var generatorImage = image
        generatorImage.generatorRequests[1] = generatorRequest
        generatorImage.volume = 141
        let generatorBytes = try parsed.replacingSimpleImageState(in: sceneBytes, image: generatorImage,
            sourceName: path, hasActivePlacementTransition: false)
        XCTAssertEqual(generatorBytes.count, sceneBytes.count)
        XCTAssertEqual(Int32(littleEndian: generatorBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x002, as: Int32.self)
        }), 141)
        let generatorScene = try generatorBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, generatorBytes.count)
            return scene
        }
        let restoredGeneratorImage = try generatorScene.restoreImage(in: generatorBytes) { _ in
            var resolved = ScriptStorage.ImageObject()
            resolved.resource = resource
            resolved.resourceName = path
            resolved.memberCount = 2
            return resolved
        }
        XCTAssertEqual(restoredGeneratorImage.generatorRequests[1]?.arguments, generatorRequest.arguments)
        XCTAssertEqual(restoredGeneratorImage.generatorRequests[1]?.active, true)
        XCTAssertEqual(restoredGeneratorImage.generatorRequests[1]?.currentTime, 7)
        XCTAssertEqual(restoredGeneratorImage.volume, 141)

        generatorRequest.currentTime = 15
        generatorImage.generatorRequests[1] = generatorRequest
        let resavedGeneratorBytes = try generatorScene.replacingSimpleImageState(in: generatorBytes,
            image: generatorImage, sourceName: path, hasActivePlacementTransition: false)
        let generatorSlot = generatorScene.transitionRecords[1].decodedOffset
        XCTAssertEqual(resavedGeneratorBytes.subdata(in: generatorSlot..<(generatorSlot + 48)),
                       try LegacyV5GeneratorStateCandidate.tGeneratorRecord(generatorRequest))
        var clearedGeneratorImage = image
        clearedGeneratorImage.volume = 0
        let clearedGeneratorBytes = try generatorScene.replacingSimpleImageState(in: generatorBytes,
            image: clearedGeneratorImage, sourceName: path, hasActivePlacementTransition: false)
        XCTAssertEqual(clearedGeneratorBytes, rewrittenBytes)

        var simpleActionImage = image
        simpleActionImage.memberCount = 1
        simpleActionImage.animationSpeed = 100
        simpleActionImage.playbackSpeed = 100
        simpleActionImage.hasIndependentActionClock = false
        simpleActionImage.selectNativeMotion(0, at: 0, rowFlags: Array(repeating: 1, count: 256))
        let simpleActionBytes = try parsed.replacingSimpleImageState(in: sceneBytes, image: simpleActionImage,
            sourceName: path, hasActivePlacementTransition: false)
        let simpleActionScene = try simpleActionBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, simpleActionBytes.count)
            return scene
        }
        let restoredSimpleActionImage = try simpleActionScene.restoreImage(in: simpleActionBytes) { _ in
            var resolved = ScriptStorage.ImageObject()
            resolved.resource = resource
            resolved.resourceName = path
            resolved.memberCount = 1
            return resolved
        }
        XCTAssertEqual(restoredSimpleActionImage.selectedMember, 0)
        XCTAssertEqual(restoredSimpleActionImage.motionStartTick, 0)
        XCTAssertEqual(restoredSimpleActionImage.savedLayerTimeSnapshot?.times, Array(repeating: 0, count: 256))
        XCTAssertEqual(restoredSimpleActionImage.layerAuxiliaryFlags, Array(repeating: 1, count: 256))

        // A playback-speed assignment can accumulate elapsed ticks without moving
        // the native one-member raster's selected frame or any of its layer clocks.
        simpleActionImage.motionElapsedBeforeSpeedChange = 1_925_000
        let elapsedSimpleActionBytes = try parsed.replacingSimpleImageState(in: sceneBytes,
            image: simpleActionImage, sourceName: path, hasActivePlacementTransition: false)
        XCTAssertEqual(elapsedSimpleActionBytes, simpleActionBytes)

        let videoPath = "image/scene.ogv"
        let videoResource = ScriptLocation(sourceFile: "data3.pack/image/scene.ogv",
            sourceSHA256: String(repeating: "c", count: 64), byteOffset: 0, byteLength: 8,
            rangeSHA256: String(repeating: "c", count: 64), lineNumber: 1)
        var videoImage = ScriptStorage.ImageObject()
        videoImage.resource = videoResource
        videoImage.resourceName = videoPath
        videoImage.memberCount = 1
        videoImage.isTheoraResource = true
        videoImage.standaloneVideoDuration = 3600
        videoImage.enabled = true
        videoImage.selectNativeMotion(0, at: 1_000, rowFlags: Array(repeating: 1, count: 256))
        videoImage.savedLayerTimeSnapshot = .init(
            times: [Int32(bitPattern: Float(500).bitPattern)] + Array(repeating: 0, count: 255),
            auxiliary: Array(repeating: 0, count: 256), visualTick: 1_500)
        let savedVideoBytes = try parsed.replacingSimpleImageState(in: sceneBytes, image: videoImage,
            sourceName: videoPath, hasActivePlacementTransition: false, currentVisualTick: 1_500)
        let savedVideoScene = try savedVideoBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            return try SaveLegacyScenePair.readScene(in: &cursor)
        }
        let restoredVideo = try savedVideoScene.restoreImage(in: savedVideoBytes) { _ in
            var resolved = ScriptStorage.ImageObject()
            resolved.resource = videoResource
            resolved.resourceName = videoPath
            resolved.memberCount = 1
            resolved.isTheoraResource = true
            resolved.standaloneVideoDuration = 3_600
            return resolved
        }
        XCTAssertEqual(restoredVideo.standaloneVideoLayerTick(at: 0), 500)
        XCTAssertEqual(restoredVideo.motionElapsedHundredths(at: 0), 50_000)

        var staticColorImage = image
        staticColorImage.opacityEndpoint = nil
        staticColorImage.title03ColorSceneState = true
        staticColorImage.colorRequest = (128, 0x12_3456, 0, 0, 0xab_cdef)
        staticColorImage.colorMultiply = 0x12_3456
        staticColorImage.colorAdd = 0xab_cdef
        staticColorImage.colorTransitionActive = false
        staticColorImage.colorTransitionChangesRGB = false
        let colorBytes = try parsed.replacingSimpleImageState(in: sceneBytes, image: staticColorImage,
            sourceName: path, hasActivePlacementTransition: false)
        for offset in [0xe8a, 0xe8e, 0xe92] {
            XCTAssertEqual(Int32(littleEndian: colorBytes.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
            }), 0x12_3456)
        }
        for offset in [0xe96, 0xe9a, 0xe9e] {
            XCTAssertEqual(Int32(littleEndian: colorBytes.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
            }), 0xab_cdef)
        }
        let colorScene = try colorBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, colorBytes.count)
            return scene
        }
        let restoredColor = try colorScene.restoreImage(in: colorBytes) { _ in
            var resolved = ScriptStorage.ImageObject()
            resolved.resource = resource
            resolved.resourceName = path
            resolved.memberCount = 2
            return resolved
        }
        XCTAssertEqual(restoredColor.colorMultiply, 0x12_3456)
        XCTAssertEqual(restoredColor.colorAdd, 0xab_cdef)
        XCTAssertEqual(restoredColor.colorRequest?.duration, 0)
        XCTAssertTrue(restoredColor.title03ColorSceneState)

        var transitioningColor = staticColorImage
        transitioningColor.colorRequest = (128, 0x12_3456, 0, 100, 0xab_cdef)
        transitioningColor.colorTransitionActive = true
        transitioningColor.colorTransitionChangesRGB = true
        XCTAssertThrowsError(try parsed.replacingSimpleImageState(in: sceneBytes, image: transitioningColor,
            sourceName: path, hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_state_outside_profile"))
        }

        let blank = ScriptStorage.ImageObject()
        let blankBytes = try parsed.replacingSimpleImageState(in: sceneBytes, image: blank,
            sourceName: "", hasActivePlacementTransition: false)
        let blankScene = try blankBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, blankBytes.count)
            return scene
        }
        XCTAssertEqual(blankScene.inlineInputs[0].length, 0)
        var blankResolverCalled = false
        let restoredBlank = try blankScene.restoreImage(in: blankBytes) { _ in
            blankResolverCalled = true
            return ScriptStorage.ImageObject()
        }
        XCTAssertFalse(blankResolverCalled)
        XCTAssertNil(restoredBlank.resourceName)
        XCTAssertNil(restoredBlank.resource)
        XCTAssertEqual(restoredBlank.memberCount, 0)

        var clockedBlankSceneBytes = sceneBytes
        clockedBlankSceneBytes.replaceSubrange(0x00a..<0x00e, with: word(5700))
        clockedBlankSceneBytes.replaceSubrange(0x40a..<0x40e, with: word(250))
        clockedBlankSceneBytes.replaceSubrange(0xee2..<0xee6, with: word(5700))
        let clockedBlankFlagsStart = parsed.layerFlags.decodedOffset
        clockedBlankSceneBytes.replaceSubrange(clockedBlankFlagsStart..<(clockedBlankFlagsStart + 256),
                                               with: Data(repeating: 1, count: 256))
        let clockedBlankScene = try clockedBlankSceneBytes.withUnsafeBytes {
            bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            return try SaveLegacyScenePair.readScene(in: &cursor)
        }
        let clearedBlankClockBytes = try clockedBlankScene.replacingSimpleImageState(
            in: clockedBlankSceneBytes, image: blank, sourceName: "",
            hasActivePlacementTransition: false)
        for offset in [0x00a, 0x40a, 0xee2] {
            XCTAssertEqual(Int32(littleEndian: clearedBlankClockBytes.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
            }), 0)
        }
        let clearedBlankClockScene = try clearedBlankClockBytes.withUnsafeBytes {
            bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            return try SaveLegacyScenePair.readScene(in: &cursor)
        }
        let restoredClockedBlank = try clearedBlankClockScene.restoreImage(in: clearedBlankClockBytes) { _ in
            XCTFail("blank scene unexpectedly requested a resource")
            return ScriptStorage.ImageObject()
        }
        XCTAssertNil(restoredClockedBlank.resource)
        XCTAssertNil(restoredClockedBlank.savedLayerTimeSnapshot)
        XCTAssertEqual(restoredClockedBlank.layerAuxiliaryFlags, Array(repeating: 1, count: 256))
        var nonblankUnknownClockImage = blank
        nonblankUnknownClockImage.resource = resource
        nonblankUnknownClockImage.resourceName = path
        nonblankUnknownClockImage.memberCount = 1
        XCTAssertThrowsError(try clockedBlankScene.replacingSimpleImageState(
            in: clockedBlankSceneBytes, image: nonblankUnknownClockImage, sourceName: path,
            hasActivePlacementTransition: false)) {
                XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_fixed_state_unmapped"))
            }

        var filterOverrideImage = blank
        filterOverrideImage.filterOverrides[0] = "slot-zero-filter"
        filterOverrideImage.filterOverrides[31] = "slot-thirty-one-filter"
        let filterOverrideBytes = try blankScene.replacingSimpleImageState(in: blankBytes,
            image: filterOverrideImage, sourceName: "", hasActivePlacementTransition: false)
        let filterOverrideScene = try filterOverrideBytes.withUnsafeBytes {
            bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, filterOverrideBytes.count)
            return scene
        }
        XCTAssertEqual(try filterOverrideScene.layerNameGroups[1][0].cp932Text(in: filterOverrideBytes),
                       "slot-zero-filter")
        XCTAssertEqual(try filterOverrideScene.layerNameGroups[1][31].cp932Text(in: filterOverrideBytes),
                       "slot-thirty-one-filter")
        let restoredFilterOverrides = try filterOverrideScene.restoreImage(in: filterOverrideBytes) { _ in
            XCTFail("blank filter override candidate must not resolve an image")
            return ScriptStorage.ImageObject()
        }
        XCTAssertEqual(restoredFilterOverrides.filterOverrides, filterOverrideImage.filterOverrides)
        let filterOverrideRoundtrip = try filterOverrideScene.replacingSimpleImageState(
            in: filterOverrideBytes, image: restoredFilterOverrides, sourceName: "",
            hasActivePlacementTransition: false)
        XCTAssertEqual(filterOverrideRoundtrip, filterOverrideBytes)
        var invalidFilterOverride = blank
        invalidFilterOverride.filterOverrides[32] = "outside-native-slots"
        XCTAssertThrowsError(try blankScene.replacingSimpleImageState(in: blankBytes,
            image: invalidFilterOverride, sourceName: "", hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains(
                "legacy_scene_image_filter_override_index_outside_profile"))
        }

        var buttonImage = blank
        buttonImage.inputMask = 0x10203040
        buttonImage.outputMask = 0x50607080
        let buttonBytes = try blankScene.replacingSimpleButtonState(in: blankBytes,
            image: buttonImage, sourceName: "", soundNames: Array(repeating: "", count: 32),
            layerImages: Array(repeating: (name: "", payload: Data()), count: 32),
            userIntegers: [0: 0x12345678, 3: -7], userStrings: [0: "action", 3: "button"],
            currentVisualTick: 0)
        XCTAssertEqual(buttonBytes.count, blankBytes.count)
        XCTAssertEqual(Data(buttonBytes[0x12a8...]), Data(blankBytes[0x12a8...]))
        XCTAssertEqual(Int32(littleEndian: buttonBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x97b, as: Int32.self)
        }), 0x12345678)
        XCTAssertEqual(Int32(littleEndian: buttonBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x987, as: Int32.self)
        }), -7)
        XCTAssertEqual(Array(buttonBytes[0x98b..<0x98b + 0x40]),
                       Array(Data("action".utf8)) + Array(repeating: UInt8(0), count: 0x40 - 6))
        XCTAssertEqual(Array(buttonBytes[0xa4b..<0xa4b + 0x40]),
                       Array(Data("button".utf8)) + Array(repeating: UInt8(0), count: 0x40 - 6))
        XCTAssertEqual(Int32(littleEndian: buttonBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa93, as: Int32.self)
        }), 0x10203040)
        XCTAssertEqual(Int32(littleEndian: buttonBytes.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa97, as: Int32.self)
        }), 0x50607080)
        XCTAssertThrowsError(try blankScene.replacingSimpleButtonState(in: blankBytes,
            image: blank, sourceName: "", soundNames: Array(repeating: "", count: 32),
            layerImages: Array(repeating: (name: "", payload: Data()), count: 32),
            userIntegers: [:], userStrings: [0: String(repeating: "x", count: 64)]))

        var filterImage = blank
        filterImage.generatorFilterRequests = ["plain-filter"]
        let filterBytes = try blankScene.replacingSimpleImageState(in: blankBytes, image: filterImage,
            sourceName: "", hasActivePlacementTransition: false)
        let filterScene = try filterBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, filterBytes.count)
            return scene
        }
        XCTAssertEqual(try filterScene.transitionList.cp932Text(in: filterBytes), "plain-filter")
        XCTAssertEqual(filterScene.listedTransitionRecords.count, 1)
        let filterGenerator = try XCTUnwrap(filterScene.listedTransitionRecords.first?.verifiedBytes(in: filterBytes))
        XCTAssertEqual(filterGenerator.count, 48)
        XCTAssertEqual(Int32(littleEndian: filterGenerator.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0, as: Int32.self)
        }), 3)
        XCTAssertEqual(Array(filterGenerator[4..<7]), [0, 0, 0])
        XCTAssertEqual(Int32(littleEndian: filterGenerator.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 7, as: Int32.self)
        }), 1)
        XCTAssertEqual(Int32(littleEndian: filterGenerator.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 11, as: Int32.self)
        }), 1)
        XCTAssertEqual(Int32(littleEndian: filterGenerator.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 15, as: Int32.self)
        }), 100)
        let restoredFilter = try filterScene.restoreImage(in: filterBytes) { _ in
            XCTFail("blank filter candidate must not resolve an image")
            return ScriptStorage.ImageObject()
        }
        XCTAssertEqual(restoredFilter.generatorFilterRequests, ["plain-filter"])
        let filterRoundtrip = try filterScene.replacingSimpleImageState(in: filterBytes, image: restoredFilter,
            sourceName: "", hasActivePlacementTransition: false)
        XCTAssertEqual(filterRoundtrip, filterBytes)

        var parameterizedFilter = blank
        parameterizedFilter.generatorFilterRequests = ["cycle:25"]
        XCTAssertThrowsError(try blankScene.replacingSimpleImageState(in: blankBytes, image: parameterizedFilter,
            sourceName: "", hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("generator_filter_requests"))
            XCTAssertTrue(String(describing: $0).contains("g2_filter_0_contains_colon_parameters"))
            XCTAssertFalse(String(describing: $0).contains("cycle:25"))
        }

        var layered = image
        layered.boundImages[0] = resource
        XCTAssertThrowsError(try parsed.replacingSimpleImageState(in: sceneBytes, image: layered,
            sourceName: path, hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_state_outside_profile"))
        }

        let rawLayerTexture = Data("raw-layer-texture".utf8)
        let jpegLayerTexture = Data([0xff, 0xd8, 0xff, 0xd9])
        var layerStorage = ScriptStorage()
        layerStorage.savedTextureData[resource] = rawLayerTexture
        var boundLayered = blank
        boundLayered.boundImages[31] = resource
        boundLayered.boundImageNames[31] = "nested/image.png"
        let layerCandidates = try layerStorage.title03ImageLayerCandidates(
            image: boundLayered, repository: nil, jpegEncoder: { _ in jpegLayerTexture })
        let boundLayerBytes = try blankScene.replacingSimpleImageState(in: blankBytes,
            image: boundLayered, sourceName: "", hasActivePlacementTransition: false,
            layerImageCandidates: layerCandidates)
        let boundLayerScene = try boundLayerBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, boundLayerBytes.count)
            return scene
        }
        XCTAssertEqual(try boundLayerScene.layerImages[31].name.cp932Text(in: boundLayerBytes),
                       "nested/image.jpg")
        XCTAssertEqual(try boundLayerScene.layerImages[31].payload.verifiedBytes(in: boundLayerBytes),
                       jpegLayerTexture)
        let restoredBoundLayer = try boundLayerScene.restoreImage(in: boundLayerBytes) { _ in
            XCTFail("blank layer candidate must not resolve a base image")
            return ScriptStorage.ImageObject()
        }
        XCTAssertEqual(restoredBoundLayer.boundImageNames[31], "nested/image.jpg")
        let restoredLayerLocation = try XCTUnwrap(restoredBoundLayer.boundImages[31])
        layerStorage.savedTextureData[restoredLayerLocation] =
            try boundLayerScene.layerImages[31].payload.verifiedBytes(in: boundLayerBytes)
        let restoredLayerCandidates = try layerStorage.title03ImageLayerCandidates(
            image: restoredBoundLayer, repository: nil, jpegEncoder: { _ in jpegLayerTexture })
        let boundLayerRoundtrip = try boundLayerScene.replacingSimpleImageState(in: boundLayerBytes,
            image: restoredBoundLayer, sourceName: "", hasActivePlacementTransition: false,
            layerImageCandidates: restoredLayerCandidates)
        XCTAssertEqual(boundLayerRoundtrip, boundLayerBytes)

        var invalidIndex = image
        invalidIndex.extendedScalarValues[32] = 1
        XCTAssertThrowsError(try parsed.replacingSimpleImageState(in: sceneBytes, image: invalidIndex,
            sourceName: path, hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_extended_scalar_index_outside_profile"))
        }
        var invalidBlendAlias = image
        invalidBlendAlias.blendMode = 4
        XCTAssertThrowsError(try parsed.replacingSimpleImageState(in: sceneBytes, image: invalidBlendAlias,
            sourceName: path, hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_blend_scalar_alias_mismatch"))
        }
        var invalidDrawChannel = image
        invalidDrawChannel.drawChannel = 4
        XCTAssertThrowsError(try parsed.replacingSimpleImageState(in: sceneBytes, image: invalidDrawChannel,
            sourceName: path, hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_draw_channel_outside_profile"))
        }
        var unmappedDrawChannelBytes = sceneBytes
        unmappedDrawChannelBytes.replaceSubrange(0x81e..<0x822, with: word(2))
        let unmappedDrawChannelScene = try unmappedDrawChannelBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, unmappedDrawChannelBytes.count)
            return scene
        }
        XCTAssertThrowsError(try unmappedDrawChannelScene.replacingSimpleImageState(in: unmappedDrawChannelBytes,
            image: ScriptStorage.ImageObject(), sourceName: "", hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_draw_channel_unmapped"))
        }
        var unmappedAlignmentBytes = sceneBytes
        unmappedAlignmentBytes.replaceSubrange(0xa8b..<0xa93, with: word(7) + word(-3))
        let unmappedAlignmentScene = try unmappedAlignmentBytes.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
            var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try SaveLegacyScenePair.readScene(in: &cursor)
            XCTAssertEqual(cursor.offset, unmappedAlignmentBytes.count)
            return scene
        }
        XCTAssertThrowsError(try unmappedAlignmentScene.replacingSimpleImageState(in: unmappedAlignmentBytes,
            image: ScriptStorage.ImageObject(), sourceName: "", hasActivePlacementTransition: false)) {
            XCTAssertTrue(String(describing: $0).contains("legacy_scene_image_alignment_unmapped"))
        }
    }

    func testLegacyCalValWriterRebuildsAndCreatesSimpleObjectPayloads() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func sceneRecord() throws -> Data {
            var fixed = Data(repeating: 0, count: 0x12a8)
            fixed[0xdf2] = 1
            fixed[0xdf3] = 6
            fixed.replaceSubrange(0xc3d..<0xc41, with: word(100))
            fixed.replaceSubrange(0xc42..<0xc46, with: word(1))
            fixed.replaceSubrange(0xc46..<0xc4a, with: word(3))
            for offset in [0xc4e, 0xc52, 0xc56, 0xc5a, 0xc5e, 0xc62, 0xee6, 0xeea, 0xeee] {
                fixed.replaceSubrange(offset..<(offset + 4), with: word(100))
            }
            for offset in [0xe8a, 0xe8e, 0xe92] {
                fixed.replaceSubrange(offset..<(offset + 4), with: word(0x00ff_ffff))
            }
            var scene = fixed
            for _ in 0..<16 { scene += try ansi("") }
            for _ in 0..<32 { scene += try ansi("") + word(0) }
            for _ in 0..<2 {
                for _ in 0..<32 { scene += try ansi("") }
            }
            scene += Data(repeating: 0, count: 256)
            for _ in 0..<4 { scene += word(3) + Data(repeating: 0, count: 44) }
            scene += try ansi("")
            return scene
        }
        func parseScene(_ data: Data) throws -> SaveLegacyScenePair.Scene {
            try data.withUnsafeBytes { bytes in
                var cursor = LegacyStateCursor(bytes: bytes, offset: 0)
                let scene = try SaveLegacyScenePair.readScene(in: &cursor)
                guard cursor.offset == data.count else {
                    throw ResourceError.rejected("test_scene_fixture_boundary")
                }
                return scene
            }
        }

        let savedScene = try sceneRecord()
        let savedSceneModel = try parseScene(savedScene)
        XCTAssertEqual(savedSceneModel.nextDecodedOffset, savedScene.count)
        var fixedVariable = Data(repeating: 0, count: 14)
        fixedVariable[8] = 2
        var objectRecord = try fixedVariable + ansi("SceneBinding") + ansi("img")
        for dimension in [Int32(1), 1, 1, 1] { objectRecord += word(dimension) }
        objectRecord += word(1) + (try ansi("Banner")) + savedScene
        var state = Data("CalVal\0\0".utf8) + word(1) + word(0) + word(1)
        state += objectRecord
        state += Data("ValIdx\0\0".utf8) + word(0) + word(0)
        let variables = try SaveLegacyVariableArrays(state: state, at: 0)

        let imageHandle: UInt64 = 41
        let newImageHandle: UInt64 = 42
        let sceneSourceSHA = String(repeating: "a", count: 64)
        let scriptSourceSHA = String(repeating: "c", count: 64)
        var image = ScriptStorage.ImageObject()
        image.resourceName = "image/scene.png"
        image.resource = .init(sourceFile: "data7.pack/image/scene.png", sourceSHA256: sceneSourceSHA,
            byteOffset: 0, byteLength: 8, rangeSHA256: String(repeating: "b", count: 64), lineNumber: 1)
        image.resourceLoadLocation = .init(sourceFile: "data8.pack/scenario/root.s", sourceSHA256: scriptSourceSHA,
            byteOffset: 0, byteLength: 8, rangeSHA256: scriptSourceSHA, lineNumber: 1)
        image.enabled = true
        image.savedDrawGate = false
        image.outputMask = 0x7f
        image.placement = [10, 20, 30]
        image.immediateOpacity = 128
        image.opacityEndpoint = (255, 5, 10, 0)
        var storage = ScriptStorage()
        storage.images[imageHandle] = image
        storage.legacyObjectInstanceNamesByHandle[imageHandle] = "Banner"
        var newImage = image
        newImage.placement = [40, 50, 60]
        newImage.hasExtendedContainerMetadata = true
        newImage.memberCount = 1
        newImage.selectedMember = 1
        newImage.motionStartTick = 0
        newImage.motionElapsedBeforeSpeedChange = 200
        newImage.layerAuxiliaryFlags = (0..<256).map { UInt8($0 % 2) }
        newImage.savedLayerTimeSnapshot = .init(
            times: Array(repeating: Int32(bitPattern: Float(1).bitPattern), count: 256),
            auxiliary: Array(repeating: Int32(bitPattern: Float(2).bitPattern), count: 256),
            visualTick: 0)
        storage.images[newImageHandle] = newImage
        storage.visualObjectTypes[newImageHandle] = "img"
        storage.legacyObjectInstanceNamesByHandle[newImageHandle] = "NewBanner"
        storage.global[Data("scenebinding".utf8)] = .init(elements: [.object(imageHandle)])
        storage.global[Data("newscenebinding".utf8)] = .init(elements: [.object(newImageHandle)])
        let messageHandle: UInt64 = 44
        var blankMessage = ScriptStorage.MessageObject()
        blankMessage.usesLegacyJapaneseOutput = true
        let displayedMessageText = "表示"
        let pendingMessageText = "続き"
        blankMessage.enqueueOutput(displayedMessageText,
            parsed: try ScriptStorage.MessageObject.parseOutput(displayedMessageText, legacyJapanese: true))
        try blankMessage.commitOutput()
        blankMessage.enqueueOutput(pendingMessageText,
            parsed: try ScriptStorage.MessageObject.parseOutput(pendingMessageText, legacyJapanese: true))
        blankMessage.placement = [10, 20, 30]
        blankMessage.transform = .init(depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)
        blankMessage.alignment = (2, 3)
        blankMessage.enabled = true
        blankMessage.drawChannel = 2
        blankMessage.textBounds = [1, 2, 101, 102]
        blankMessage.textMargins = [4, 5]
        blankMessage.returnSpacing = (6, 7)
        let longLineStart = String(repeating: "始", count: 80)
        blankMessage.prohibitedLineStart = longLineStart
        blankMessage.prohibitedLineEnd = "終"
        blankMessage.apEnabled = true
        blankMessage.kinsokuWordLength = 3
        storage.messages[messageHandle] = blankMessage
        storage.legacyObjectInstanceNamesByHandle[messageHandle] = "NewCaption"
        let backgroundMessageHandle: UInt64 = 45
        var backgroundMessage = ScriptStorage.MessageObject()
        backgroundMessage.backgroundName = "../image/scene.png"
        backgroundMessage.background = .init(sourceFile: "data7.pack/image/scene.png",
            sourceSHA256: sceneSourceSHA, byteOffset: 0, byteLength: 8,
            rangeSHA256: String(repeating: "b", count: 64), lineNumber: 1)
        backgroundMessage.backgroundResourceLoadLocation = .init(sourceFile: "data8.pack/scenario/root.s",
            sourceSHA256: scriptSourceSHA, byteOffset: 0, byteLength: 8,
            rangeSHA256: scriptSourceSHA, lineNumber: 1)
        backgroundMessage.backgroundMemberCount = 1
        storage.messages[backgroundMessageHandle] = backgroundMessage
        storage.legacyObjectInstanceNamesByHandle[backgroundMessageHandle] = "NewBackgroundCaption"
        storage.global[Data("newmessagebinding".utf8)] = .init(
            elements: [.object(messageHandle), .object(backgroundMessageHandle)])
        let tableHandle: UInt64 = 43
        var table = ScriptTable()
        try table.setValue("73", for: "answer")
        storage.tables[tableHandle] = table
        storage.legacyObjectInstanceNamesByHandle[tableHandle] = "Grid"
        storage.global[Data("newtablebinding".utf8)] = .init(elements: [.object(tableHandle)])
        XCTAssertTrue(try storage.declare("ArrayGrid", category: "gvar", type: "table",
                                          count: 2, explicitArray: true))
        let arrayTableBinding = try XCTUnwrap(storage.global[Data("arraygrid".utf8)])
        for (index, value) in arrayTableBinding.elements.enumerated() {
            guard case .object(let handle) = value, var arrayTable = storage.tables[handle] else {
                return XCTFail("expected two newly declared table-array elements")
            }
            try arrayTable.setValue("value\(index)", for: "answer")
            storage.tables[handle] = arrayTable
            let candidate = try XCTUnwrap(storage.legacyArrayOwnerNameCandidatesByHandle[handle])
            XCTAssertEqual(candidate.status, .inferred)
        }
        let aliasKey = Data("newalias".utf8)
        storage.global[aliasKey] = .init(elements: [.object(tableHandle)])
        storage.globalObjectAliases.insert(aliasKey)
        storage.globalAliasReferences[aliasKey] = ["newtablebinding"]
        let catalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "image/scene.png", sourceFile: "data7.pack/image/scene.png",
                  sourceSHA256: sceneSourceSHA),
            .init(logicalPath: "scenario/root.s", sourceFile: "data8.pack/scenario/root.s",
                  sourceSHA256: scriptSourceSHA)
        ])

        let rewrittenState = try variables.replacingExistingGlobalTextObjects(
            in: state, storage: storage, catalog: catalog)
        let rewritten = try SaveLegacyVariableArrays(state: rewrittenState, at: 0)
        XCTAssertEqual(rewritten.globals.records.count, 6)
        let retainedImage = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "SceneBinding"
        })
        let createdImage = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "newscenebinding"
        })
        guard case .objects(let objects) = retainedImage.values,
              case .scene(let rewrittenScene)? = objects.first?.payload else {
            return XCTFail("expected a rewritten V5 image scene payload")
        }
        XCTAssertEqual(try rewrittenScene.inlineInputs[0].cp932Text(in: rewrittenState), "image/scene.png")
        XCTAssertEqual(rewrittenScene.drawGate, 0)
        XCTAssertEqual(rewrittenScene.enableFlag, 1)
        XCTAssertEqual(rewrittenScene.placement.current, [10, 20, 30])
        XCTAssertEqual(rewrittenScene.opacity.current, 192)
        XCTAssertEqual(rewrittenScene.opacity.remainingTicks, 5)
        guard case .objects(let createdObjects) = createdImage.values,
              let createdObject = createdObjects.first,
              case .scene(let createdScene)? = createdObject.payload else {
            return XCTFail("expected a new V5 image scene binding")
        }
        XCTAssertEqual(try createdObject.name.cp932Text(in: rewrittenState), "NewBanner")
        XCTAssertEqual(try createdScene.inlineInputs[0].cp932Text(in: rewrittenState), "image/scene.png")
        XCTAssertEqual(createdScene.placement.current, [40, 50, 60])
        let createdFixed = try createdScene.fixedRecord.verifiedBytes(in: rewrittenState)
        XCTAssertEqual(Int32(littleEndian: createdFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 6, as: Int32.self)
        }), 1)
        XCTAssertEqual(Int32(littleEndian: createdFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xee2, as: Int32.self)
        }), 2)
        XCTAssertEqual((0..<256).map { index in
            Int32(littleEndian: createdFixed.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 0x00a + index * 4, as: Int32.self)
            })
        }, Array(repeating: 1, count: 256))
        XCTAssertEqual((0..<256).map { index in
            Int32(littleEndian: createdFixed.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 0x40a + index * 4, as: Int32.self)
            })
        }, Array(repeating: 2, count: 256))
        XCTAssertEqual(try createdScene.layerFlags.verifiedBytes(in: rewrittenState),
                       Data((0..<256).map { UInt8($0 % 2) }))
        var resolvedImage = ScriptStorage.ImageObject()
        resolvedImage.resourceName = "image/scene.png"
        resolvedImage.hasExtendedContainerMetadata = true
        resolvedImage.memberCount = 1
        let restoredExtendedScene = try createdScene.restoreImage(in: rewrittenState) { _ in resolvedImage }
        XCTAssertEqual(restoredExtendedScene.selectedMember, 1)
        XCTAssertEqual(restoredExtendedScene.motionElapsedBeforeSpeedChange, 200)
        XCTAssertEqual(restoredExtendedScene.layerAuxiliaryFlags, (0..<256).map { UInt8($0 % 2) })
        XCTAssertEqual(restoredExtendedScene.savedLayerTimeSnapshot?.times,
                       Array(repeating: Int32(bitPattern: Float(1).bitPattern), count: 256))
        XCTAssertEqual(restoredExtendedScene.savedLayerTimeSnapshot?.auxiliary,
                       Array(repeating: Int32(bitPattern: Float(2).bitPattern), count: 256))
        let createdMessage = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "newmessagebinding"
        })
        XCTAssertEqual(try createdMessage.descriptor.cp932Text(in: rewrittenState), "msg")
        guard case .objects(let messageObjects) = createdMessage.values,
              messageObjects.count == 2,
              let messageObject = messageObjects.first,
              let backgroundMessageObject = messageObjects.last,
              case .message(let savedMessage)? = messageObject.payload,
              case .message(let savedBackgroundMessage)? = backgroundMessageObject.payload else {
            return XCTFail("expected two V5 message payloads")
        }
        XCTAssertEqual(try messageObject.name.cp932Text(in: rewrittenState), "NewCaption")
        XCTAssertEqual(try savedMessage.strings.map { try $0.cp932Text(in: rewrittenState) },
                       [displayedMessageText, pendingMessageText, "", ""])
        var expectedMessageFixed = Data(repeating: 0, count: 0x29c)
        expectedMessageFixed[0] = 1
        expectedMessageFixed[0x4e] = 6
        expectedMessageFixed[0x52] = 7
        expectedMessageFixed[0x0a] = 1
        expectedMessageFixed[0x0e] = 2
        expectedMessageFixed[0x12] = 101
        expectedMessageFixed[0x16] = 102
        expectedMessageFixed[0x21a] = 0
        expectedMessageFixed[0x21b] = 1
        expectedMessageFixed[0x21d] = 1
        expectedMessageFixed[0x21f] = 2
        expectedMessageFixed[0x223] = 4
        expectedMessageFixed[0x227] = 5
        let lineStartBytes = try encodeScriptCP932(longLineStart)
        let savedLineStartBytes = Data(lineStartBytes.prefix(0x7f))
        expectedMessageFixed[0x76] = UInt8(savedLineStartBytes.count)
        expectedMessageFixed.replaceSubrange(0x77..<(0x77 + savedLineStartBytes.count), with: savedLineStartBytes)
        let prohibitedLineEnd = try encodeScriptCP932("終")
        expectedMessageFixed[0xf6] = UInt8(prohibitedLineEnd.count)
        expectedMessageFixed.replaceSubrange(0xf7..<(0xf7 + prohibitedLineEnd.count), with: prohibitedLineEnd)
        let savedMessageFixed = try savedMessage.fixedRecord.verifiedBytes(in: rewrittenState)
        XCTAssertEqual(savedMessageFixed, expectedMessageFixed)
        XCTAssertEqual(savedMessageFixed[0x21f], 2)
        XCTAssertEqual(try savedMessage.scene.inlineInputs[0].cp932Text(in: rewrittenState), "")
        XCTAssertEqual(savedMessage.scene.placement.current, [10, 20, 30])
        XCTAssertEqual(savedMessage.scene.drawGate, 1)
        XCTAssertEqual(savedMessage.scene.enableFlag, 1)
        let messageSceneFixed = try savedMessage.scene.fixedRecord.verifiedBytes(in: rewrittenState)
        XCTAssertEqual(Int32(littleEndian: messageSceneFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x81e, as: Int32.self)
        }), 2)
        XCTAssertEqual(Int32(littleEndian: messageSceneFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa8b, as: Int32.self)
        }), 2)
        XCTAssertEqual(Int32(littleEndian: messageSceneFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa8f, as: Int32.self)
        }), 3)
        XCTAssertEqual(try backgroundMessageObject.name.cp932Text(in: rewrittenState), "NewBackgroundCaption")
        XCTAssertEqual(try savedBackgroundMessage.scene.inlineInputs[0].cp932Text(in: rewrittenState),
                       "image/scene.png")
        let originalIndexedOffset = try XCTUnwrap(variables.indexedSectionOffset)
        let rewrittenIndexedOffset = try XCTUnwrap(rewritten.indexedSectionOffset)
        XCTAssertEqual(Data(rewrittenState[rewrittenIndexedOffset...]), Data(state[originalIndexedOffset...]))

        var deletedTemplateStorage = storage
        deletedTemplateStorage.global.removeValue(forKey: Data("scenebinding".utf8))
        deletedTemplateStorage.deletedGlobalBindings.insert(Data("scenebinding".utf8))
        let deletedScalarState = try variables.replacingExistingGlobalScalars(
            in: state, storage: deletedTemplateStorage)
        let deletedVariables = try SaveLegacyVariableArrays(state: deletedScalarState, at: 0)
        XCTAssertTrue(deletedVariables.globals.records.isEmpty)
        let recreatedState = try deletedVariables.replacingExistingGlobalTextObjects(
            in: deletedScalarState, storage: deletedTemplateStorage, catalog: catalog,
            imageTemplateState: state, imageTemplateVariables: variables)
        let recreated = try SaveLegacyVariableArrays(state: recreatedState, at: 0)
        XCTAssertEqual(recreated.globals.records.count, 5)
        let recreatedImageRecord = try XCTUnwrap(recreated.globals.records.first {
            (try? $0.name.cp932Text(in: recreatedState)) == "newscenebinding"
        })
        guard case .objects(let recreatedObjects) = recreatedImageRecord.values,
              let recreatedObject = recreatedObjects.first,
              case .scene(let recreatedScene)? = recreatedObject.payload else {
            return XCTFail("expected a new image record to use the original donor scene template")
        }
        XCTAssertEqual(try recreatedObject.name.cp932Text(in: recreatedState), "NewBanner")
        XCTAssertEqual(recreatedScene.placement.current, [40, 50, 60])

        let createdTable = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "newtablebinding"
        })
        XCTAssertEqual(try createdTable.descriptor.cp932Text(in: rewrittenState), "table")
        guard case .objects(let tableObjects) = createdTable.values,
              let savedTableObject = tableObjects.first,
              case .textItems(let tableItems)? = savedTableObject.payload else {
            return XCTFail("expected a new V5 table payload")
        }
        XCTAssertEqual(try savedTableObject.name.cp932Text(in: rewrittenState), "Grid")
        XCTAssertEqual(try tableItems.map { try $0.cp932Text(in: rewrittenState) }, ["answer=73"])

        let createdArrayTable = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "arraygrid"
        })
        XCTAssertEqual(createdArrayTable.dimensions, [2, 1, 1, 1])
        guard case .objects(let arrayObjects) = createdArrayTable.values,
              arrayObjects.count == 2 else {
            return XCTFail("expected a new two-element V5 table array")
        }
        XCTAssertEqual(try arrayObjects.map { try $0.name.cp932Text(in: rewrittenState) },
                       ["0_ArrayGrid,0", "0_ArrayGrid,1"])
        for (index, object) in arrayObjects.enumerated() {
            guard case .textItems(let items)? = object.payload else {
                return XCTFail("expected serialized table-array text items")
            }
            XCTAssertEqual(try items.map { try $0.cp932Text(in: rewrittenState) },
                           ["answer=value\(index)"])
        }

        let createdAlias = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "newalias"
        })
        XCTAssertEqual(createdAlias.rawObjectFlag, 1)
        XCTAssertEqual(try createdAlias.descriptor.cp932Text(in: rewrittenState), "obj")
        guard case .objects(let aliasObjects) = createdAlias.values,
              let savedAliasObject = aliasObjects.first else {
            return XCTFail("expected a new V5 alias payload")
        }
        XCTAssertNil(savedAliasObject.payload)
        XCTAssertEqual(try savedAliasObject.name.cp932Text(in: rewrittenState), "newtablebinding")
    }

    func testLegacyRootRestoresTextObjectsAndResolvesTheirSavedReferences() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func object(_ label: String, _ type: String, flag: UInt8 = 0, elements: [Data]) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            fixed[9] = flag
            var record = try fixed + ansi(label) + ansi(type)
            record += word(Int32(elements.count)) + word(1) + word(1) + word(1) + word(Int32(elements.count))
            for element in elements { record += element }
            return record
        }
        func scalar(_ name: String, type: String, kind: UInt8, value: Data) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = kind
            return try fixed + ansi(name) + ansi(type) + word(1) + word(1) + word(1) + word(1) + word(1) + value
        }

        // ア and ヂ have distinct CP932 trail bytes 0x41 and 0x61.
        let listName = "ア.list", tableName = "ヂ.list"
        let empty = try ansi("")
        var state = word(1) + word(0) + Data("ScrRout\0".utf8) + word(1)
        state += try ansi(listName) + Data(repeating: 0, count: 30)
        state += Data([3]) + word(23) + word(23) + empty + word(0) + empty + empty
        state += word(Int32(bitPattern: 0xe8f68a15)) + word(0) + Data([1])
        state += Data(repeating: 0, count: 16 * 4 + 16 * 2)
        state += try ansi(listName) + Data(repeating: 0, count: 15 * 2) + empty
        state += word(39) + Data(repeating: 0, count: 3 * 4 + 4 * 2 + 2 * 4 + 4 * 4 + 4 * 2)
        let thread = try SaveLegacyThread(state: state)
        let root = try XCTUnwrap(thread.routines.first)
        let variablesOffset = state.count
        state += Data("CalVal\0\0".utf8) + word(1) + word(0) + word(6)
        state += try scalar("Progress", type: "int", kind: 0, value: word(4))
        state += try scalar("Caption", type: "str", kind: 1, value: ansi("before"))
        let alias = try object("ForwardLink", "obj", flag: 1, elements: [ansi(listName), empty])
        let list = try object("SavedList", "list", elements: [ansi(listName) + word(2) + ansi("項目") + empty])
        let table = try object("SavedTable", "table", elements: [ansi(tableName) + word(1) + ansi("answer=73")])
        state += alias + list + table
        state += try object("MusicLink", "obj", flag: 1, elements: [ansi("snd[0]"), empty])
        state += Data("ValIdx\0\0".utf8) + word(0) + word(1) + word(1)
        state += try object("LocalLink", "obj", flag: 1, elements: [ansi(tableName)])
        let variables = try SaveLegacyVariableArrays(state: state, at: variablesOffset)
        var storage = try variables.stageStorage(in: state, routines: [root],
            frames: [ScriptFrame(returnIndex: nil)], resolveImage: nil, legacyStreamCount: 2)
        XCTAssertEqual(variables.nextDecodedOffset, state.count)
        guard case .object(let tableHandle) = try storage.read("SavedTable") else {
            return XCTFail("expected restored table handle")
        }
        guard case .object(let listHandle) = try storage.read("SavedList") else {
            return XCTFail("expected restored list handle")
        }
        XCTAssertEqual(storage.legacyObjectInstanceNamesByHandle[tableHandle], tableName)
        try storage.write("Progress", .integer(19))
        try storage.write("Caption", .string("更新"))
        var liveTable = try XCTUnwrap(storage.tables[tableHandle])
        try liveTable.setValue("74", for: "answer")
        storage.tables[tableHandle] = liveTable
        let listSource = try ScriptSource(data: Data("更新\n".utf8), relativePath: "updated-list.s")
        var liveList = try XCTUnwrap(storage.lists[listHandle])
        try liveList.setLine("更新", at: 0, location: listSource.location(0..<6, line: 1))
        storage.lists[listHandle] = liveList
        let nextMusic = try storage.readIndexed("snd", 1)
        guard case .object(let nextMusicHandle) = nextMusic else { return XCTFail("expected a stream handle") }
        try storage.writeIndexed("MusicLink", 0, nextMusic)
        try storage.recordSoundAliasReference(target: "MusicLink", index: 0, soundIndex: 1, handle: nextMusicHandle)
        let scalarState = try variables.replacingExistingGlobalScalars(in: state, storage: storage)
        let scalarVariables = try SaveLegacyVariableArrays(state: scalarState, at: variablesOffset)
        let rewrittenState = try scalarVariables.replacingExistingGlobalTextObjects(in: scalarState, storage: storage)
        let rewrittenVariables = try SaveLegacyVariableArrays(state: rewrittenState, at: variablesOffset)
        let progress = try XCTUnwrap(rewrittenVariables.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "Progress"
        })
        let caption = try XCTUnwrap(rewrittenVariables.globals.records.first {
            (try? $0.name.cp932Text(in: rewrittenState)) == "Caption"
        })
        guard case .integers(let savedProgress) = progress.values,
              case .strings(let savedCaption) = caption.values else {
            return XCTFail("expected rewritten scalar records")
        }
        XCTAssertEqual(savedProgress, [19])
        XCTAssertEqual(try savedCaption.map { try $0.cp932Text(in: rewrittenState) }, ["更新"])
        XCTAssertEqual(rewrittenVariables.indexedGroups.count, 1)
        let originalAliasIndex = try XCTUnwrap(variables.globals.records.firstIndex {
            (try? $0.name.cp932Text(in: state)) == "ForwardLink"
        })
        let rewrittenAliasIndex = try XCTUnwrap(rewrittenVariables.globals.records.firstIndex {
            (try? $0.name.cp932Text(in: rewrittenState)) == "ForwardLink"
        })
        let originalAliasStart = variables.globals.records[originalAliasIndex].fixedRecord.decodedOffset
        let originalAliasEnd = variables.globals.records[originalAliasIndex + 1].fixedRecord.decodedOffset
        let rewrittenAliasStart = rewrittenVariables.globals.records[rewrittenAliasIndex].fixedRecord.decodedOffset
        let rewrittenAliasEnd = rewrittenVariables.globals.records[rewrittenAliasIndex + 1].fixedRecord.decodedOffset
        let originalGlobalEnd = try XCTUnwrap(variables.indexedSectionOffset)
        let rewrittenGlobalEnd = try XCTUnwrap(rewrittenVariables.indexedSectionOffset)
        XCTAssertEqual(Data(state[originalAliasStart..<originalAliasEnd]),
                       Data(rewrittenState[rewrittenAliasStart..<rewrittenAliasEnd]))
        XCTAssertEqual(Data(state[originalGlobalEnd..<state.count]),
                       Data(rewrittenState[rewrittenGlobalEnd..<rewrittenState.count]))
        let rewrittenStorage = try rewrittenVariables.stageStorage(in: rewrittenState, routines: [root],
            frames: [ScriptFrame(returnIndex: nil)], resolveImage: nil, legacyStreamCount: 2)
        XCTAssertEqual(try rewrittenStorage.readIndexed("MusicLink", 0), nextMusic)
        XCTAssertEqual(try rewrittenStorage.readIndexed("MusicLink", 1), .object(ScriptStorage.nullHandle))
        XCTAssertEqual(try rewrittenStorage.readIndexed("LocalLink", 0), try rewrittenStorage.read("SavedTable"))
        guard case .object(let rewrittenListHandle) = try rewrittenStorage.read("SavedList"),
              case .object(let rewrittenTableHandle) = try rewrittenStorage.read("SavedTable") else {
            return XCTFail("expected rewritten text object handles")
        }
        XCTAssertEqual(try rewrittenStorage.lists[rewrittenListHandle]?.line(at: 0), "更新")
        XCTAssertEqual(try rewrittenStorage.tables[rewrittenTableHandle]?.value(for: "answer"), "74")
        XCTAssertEqual(try storage.readIndexed("ForwardLink", 0), try storage.readIndexed("ResultObj", 0))
        XCTAssertEqual(try storage.readIndexed("ForwardLink", 1), .object(ScriptStorage.nullHandle))
        XCTAssertEqual(try storage.readIndexed("ResultBtnInt", 0), .integer(39))
        try storage.declare("FirstLine", category: "gvar", type: "str")
        try storage.declare("LastLine", category: "gvar", type: "str")
        try storage.declare("Answer", category: "gvar", type: "int")
        let source = Data(#"""
        \?s,0
        \cal,FirstLine=ResultStr[0]
        \?s,1
        \cal,LastLine=ResultStr[0]
        \scp,LocalLink
        \?v,"answer"
        \cal,Answer=ResultInt[0]
        \wait,7
        """#.utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "saved-objects.s"))
        let index = try XCTUnwrap(program.document.records.indices.first { program.document.records[$0].kind == .command })
        var machine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: program, index: index, storage: storage,
            repository: nil, wait: 23, maximumSteps: 64, retainFullTrace: false, imageLoader: nil,
            imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        try machine.advanceClickWait(ticks: 23)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting, machine.stopReason ?? "unexpected interruption")
        XCTAssertEqual(machine.clickWaitRemaining, 7)
        XCTAssertEqual(try machine.value(named: "FirstLine"), .string("更新"))
        XCTAssertEqual(try machine.value(named: "LastLine"), .string(""))
        XCTAssertEqual(try machine.value(named: "Answer"), .integer(74))

        var unresolved = state
        let missing = try object("ForwardLink", "obj", flag: 1, elements: [ansi("lost.instance"), empty])
        let start = try XCTUnwrap(variables.globals.records.first {
            (try? $0.name.cp932Text(in: state)) == "ForwardLink"
        }).fixedRecord.decodedOffset
        unresolved.replaceSubrange(start..<(start + alias.count), with: missing)
        let damaged = try SaveLegacyVariableArrays(state: unresolved, at: variablesOffset)
        XCTAssertThrowsError(try damaged.stageRootStorage(in: unresolved, routine: root)) { error in
            XCTAssertEqual(String(describing: error), "legacy_saved_object_reference_unresolved")
        }
    }

    func testLegacyV5GlobalWritersRemoveExplicitlyDeletedBindings() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func scalar(_ name: String, _ value: Int32) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 0
            return try fixed + ansi(name) + ansi("int") + word(1) + word(1) + word(1) + word(1) + word(1) + word(value)
        }
        func emptySystemObject(_ name: String) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            var record = try fixed + ansi(name) + ansi("sys")
            record += word(1) + word(1) + word(1) + word(1) + word(1)
            record += try ansi("DeletedOwner")
            return record
        }

        var state = Data("CalVal\0\0".utf8) + word(1) + word(0) + word(3)
        state += try scalar("DeletedInt", 4)
        state += try scalar("KeptInt", 5)
        state += try emptySystemObject("DeletedSys")
        state += Data("ValIdx\0\0".utf8) + word(0) + word(0)
        state += Data([0xde, 0xad])
        let variables = try SaveLegacyVariableArrays(state: state, at: 0)

        var storage = ScriptStorage()
        storage.global[Data("keptint".utf8)] = .init(elements: [.integer(19)])
        storage.deletedGlobalBindings = [Data("deletedint".utf8), Data("deletedsys".utf8),
                                         Data("never_saved".utf8)]
        let scalarState = try variables.replacingExistingGlobalScalars(in: state, storage: storage)
        let scalarVariables = try SaveLegacyVariableArrays(state: scalarState, at: 0)
        XCTAssertEqual(scalarVariables.globals.records.count, 1)
        let rewrittenState = try scalarVariables.replacingExistingGlobalTextObjects(
            in: scalarState, storage: storage)
        let rewritten = try SaveLegacyVariableArrays(state: rewrittenState, at: 0)
        XCTAssertEqual(rewritten.globals.records.count, 1)
        XCTAssertEqual(try rewritten.globals.records[0].name.cp932Text(in: rewrittenState), "KeptInt")
        guard case .integers(let values) = rewritten.globals.records[0].values else {
            return XCTFail("expected the retained scalar global")
        }
        XCTAssertEqual(values, [19])
        XCTAssertEqual(Data(rewrittenState[rewritten.nextDecodedOffset...]), Data([0xde, 0xad]))
    }

    func testLegacyV5GlobalScalarWriterCreatesMissingIntAndStringBindings() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func scalar(_ name: String, type: String, kind: UInt8, value: Data) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = kind
            return try fixed + ansi(name) + ansi(type) + word(1) + word(1) + word(1) + word(1) + word(1) + value
        }

        var state = Data("CalVal\0\0".utf8) + word(1) + word(0) + word(2)
        state += try scalar("SeedInt", type: "int", kind: 0, value: word(3))
        state += try scalar("SeedString", type: "str", kind: 1, value: ansi("before"))
        state += Data("ValIdx\0\0".utf8) + word(0) + word(0) + Data([0xfa, 0xce])
        let variables = try SaveLegacyVariableArrays(state: state, at: 0)
        var storage = ScriptStorage()
        storage.global[Data("seedint".utf8)] = .init(elements: [.integer(9)])
        storage.global[Data("seedstring".utf8)] = .init(elements: [.string("after")])
        let newIntegers = (0..<16).map { Int32($0 - 8) }
        let newStrings = (0..<8).map { "value\($0)" }
        storage.global[Data("newint".utf8)] = .init(elements: newIntegers.map(ScriptValue.integer))
        storage.global[Data("newstring".utf8)] = .init(elements: newStrings.map(ScriptValue.string))

        let rewrittenState = try variables.replacingExistingGlobalScalars(in: state, storage: storage)
        let rewritten = try SaveLegacyVariableArrays(state: rewrittenState, at: 0)
        XCTAssertEqual(rewritten.globals.records.count, 4)
        XCTAssertEqual(Data(rewrittenState[rewritten.nextDecodedOffset...]), Data([0xfa, 0xce]))
        let records = Dictionary(uniqueKeysWithValues: try rewritten.globals.records.map { record in
            (try record.name.cp932Text(in: rewrittenState), record)
        })
        guard case .integers(let seedInt)? = records["SeedInt"]?.values,
              case .strings(let seedString)? = records["SeedString"]?.values,
              case .integers(let newInt)? = records["newint"]?.values,
              case .strings(let newString)? = records["newstring"]?.values else {
            return XCTFail("expected retained and generated scalar bindings")
        }
        XCTAssertEqual(seedInt, [9])
        XCTAssertEqual(try seedString.map { try $0.cp932Text(in: rewrittenState) }, ["after"])
        XCTAssertEqual(newInt, newIntegers)
        XCTAssertEqual(try newString.map { try $0.cp932Text(in: rewrittenState) }, newStrings)
    }

    func testLegacyNoPayloadGlobalObjectsAreRetainedOnlyForMatchingIdentity() throws {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func objectRecord(name: String, type: String, payload: Data? = nil) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            var record = try fixed + ansi(name) + ansi(type)
            record += word(1) + word(1) + word(1) + word(1) + word(1)
            if let payload { record += payload }
            else { record += try ansi("DataSnapshot") }
            return record
        }

        let record = try objectRecord(name: "SavedData", type: "dat")
        let state = Data("CalVal\0\0".utf8) + word(1) + word(0) + word(1) + record
        let arrays = try SaveLegacyVariableArrays(state: state, at: 0)
        let handle: UInt64 = 0x12345
        var storage = ScriptStorage()
        storage.global[Data("saveddata".utf8)] = ScriptBinding(elements: [.object(handle)])
        storage.legacyObjectInstanceNamesByHandle[handle] = "DataSnapshot"

        let rewritten = try arrays.replacingExistingGlobalTextObjects(in: state, storage: storage)
        XCTAssertEqual(rewritten, state)
        let checked = try SaveLegacyVariableArrays(state: rewritten, at: 0)
        guard case .objects(let objects) = try XCTUnwrap(checked.globals.records.first).values else {
            return XCTFail("expected retained object record")
        }
        XCTAssertEqual(try objects[0].name.cp932Text(in: rewritten), "DataSnapshot")
        XCTAssertNil(objects[0].payload)

        storage.legacyObjectInstanceNamesByHandle[handle] = "DifferentData"
        XCTAssertThrowsError(try arrays.replacingExistingGlobalTextObjects(in: state, storage: storage)) { error in
            XCTAssertEqual(String(describing: error), "legacy_calval_owned_object_identity_changed")
        }
    }

    func testLegacyV5ButtonWriterRoundTripsMappedUserSlotsAndSystemClickCountdown() throws {
        func word(_ value: Int32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func scene() throws -> Data {
            var fixed = Data(repeating: 0, count: 0x12a8)
            fixed[0xdf2] = 1
            fixed[0xdf3] = 6
            for offset in [0xc4e, 0xc52, 0xc56, 0xc5a, 0xc5e, 0xc62, 0xee6, 0xeea, 0xeee] {
                fixed.replaceSubrange(offset..<(offset + 4), with: word(100))
            }
            for offset in [0xe8a, 0xe8e, 0xe92] {
                fixed.replaceSubrange(offset..<(offset + 4), with: word(0x00ff_ffff))
            }
            var bytes = fixed
            for _ in 0..<16 { bytes += try ansi("") }
            for _ in 0..<32 { bytes += try ansi("") + word(0) }
            for _ in 0..<64 { bytes += try ansi("") }
            bytes += Data(repeating: 0, count: 256)
            for _ in 0..<4 { bytes += word(3) + Data(repeating: 0, count: 44) }
            bytes += try ansi("")
            return bytes
        }
        func imageTemplate() throws -> Data {
            var recordHeader = Data(repeating: 0, count: 14)
            recordHeader[8] = 2
            var record = try recordHeader + ansi("Donor") + ansi("img")
            for dimension in [Int32(1), 1, 1, 1, 1] { record += word(dimension) }
            record += try ansi("DonorImage")
            record += try scene()
            return Data("CalVal\0\0".utf8) + word(1) + word(0) + word(1) + record
        }

        let donorState = try imageTemplate()
        let donorVariables = try SaveLegacyVariableArrays(state: donorState, at: 0)
        let state = Data("CalVal\0\0".utf8) + word(1) + word(0) + word(0)
        let variables = try SaveLegacyVariableArrays(state: state, at: 0)
        let sourceData = Data("source".utf8)
        let buttonData = Data("abmp12".utf8) + Data(repeating: 0, count: 128)
        let soundData = Data("RIFF\0\0\0\0WAVE".utf8)
        let sourceReference = ScriptModuleReference(logicalPath: "avg/main.s",
            sourceFile: "data7.pack/avg/main.s", sourceSHA256: sourceData.sha256Hex)
        let buttonReference = ScriptModuleReference(logicalPath: "avg/button.b",
            sourceFile: "data7.pack/avg/button.b", sourceSHA256: buttonData.sha256Hex)
        let soundReference = ScriptModuleReference(logicalPath: "avg/click.wav",
            sourceFile: "data7.pack/avg/click.wav", sourceSHA256: soundData.sha256Hex)
        let catalog = try ScriptModuleCatalog(entries: [sourceReference, buttonReference, soundReference])
        var storage = ScriptStorage()
        XCTAssertTrue(try storage.declare("FreshButtons", category: "gvar", type: "btn",
            title03ButtonDefaults: true))
        let handle = try XCTUnwrap(storage.buttons.first)
        storage.enabledButtons.remove(handle) // Model the script's explicit `d` before save.
        storage.buttonResources[handle] = buttonReference.wholeFileLocation(byteLength: buttonData.count)
        storage.buttonResourceNames[handle] = "button.b"
        storage.buttonResourceNameSources[handle] = sourceReference.sourceFile
        storage.buttonResourceMemberCounts[handle] = 3
        storage.buttonHasExtendedContainerMetadata.insert(handle)
        storage.buttonSelectedMembers[handle] = 0
        storage.buttonMotionStartTicks[handle] = 0
        storage.buttonMotion[handle] = .init(mode: 3, strength: 140)
        storage.buttonLayerAuxiliaryFlags[handle] = Array(repeating: 1, count: 256)
        storage.buttonSavedLayerTimeSnapshots[handle] = .init(times: Array(repeating: 0, count: 256),
            auxiliary: Array(repeating: 0, count: 256), visualTick: 0)
        storage.buttonSounds[handle] = [0: soundReference.wholeFileLocation(byteLength: soundData.count)]
        storage.buttonSoundNames[handle] = [0: "click.wav"]
        storage.buttonSoundNameSources[handle] = [0: sourceReference.sourceFile]
        storage.buttonUserIntegers[handle] = [0: 0x12345678, 3: -7]
        storage.buttonUserStrings[handle] = [0: "action", 3: "button"]
        storage.buttonExtendedScalarValues[handle] = [1: 1, 17: -7]
        storage.buttonVolumeType[handle] = 7
        storage.buttonInputMasks[handle] = 0x10203040
        storage.buttonOutputMasks[handle] = 0x50607080
        XCTAssertTrue(try storage.declare("FreshSystemButtons", category: "gvar", type: "sbtn",
            title03ButtonDefaults: true))
        let systemButton = try XCTUnwrap(storage.buttons.first(where: { $0 != handle }))
        storage.buttonUserIntegers[systemButton] = [1: 5]
        storage.buttonUserStrings[systemButton] = [2: "system"]
        storage.buttonVolumeType[systemButton] = 9
        storage.recordTitle03SystemButtonClick(systemButton)
        let layerPNG = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGP4DwABAQEAsTj2FAAAAABJRU5ErkJggg=="))
        let layerLocation = ScriptLocation(sourceFile: "data7.pack/avg/system-icon.png",
            sourceSHA256: layerPNG.sha256Hex, byteOffset: 0, byteLength: layerPNG.count,
            rangeSHA256: layerPNG.sha256Hex, lineNumber: 1)
        storage.buttonImages[systemButton] = [1: layerLocation]
        storage.buttonImageNames[systemButton] = [1: "system-icon.png"]
        storage.savedTextureData[layerLocation] = layerPNG

        let rewrittenState = try variables.replacingExistingGlobalTextObjects(in: state, storage: storage,
            catalog: catalog, imageTemplateState: donorState, imageTemplateVariables: donorVariables)
        let rewritten = try SaveLegacyVariableArrays(state: rewrittenState, at: 0)
        let record = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.descriptor.cp932Text(in: rewrittenState)) == "btn"
        })
        XCTAssertEqual(try record.name.cp932Text(in: rewrittenState), "freshbuttons")
        XCTAssertEqual(try record.descriptor.cp932Text(in: rewrittenState), "btn")
        guard case .objects(let objects) = record.values,
              case .button(let payload, let tail)? = objects.first?.payload else {
            return XCTFail("expected one V5 button payload")
        }
        XCTAssertEqual(try payload.strings.map { try $0.cp932Text(in: rewrittenState) }, ["", "", "", ""])
        XCTAssertEqual(try tail.verifiedBytes(in: rewrittenState), Data(repeating: 0, count: 0x84))
        XCTAssertEqual(try payload.scene.inlineInputs[0].cp932Text(in: rewrittenState), "avg/button.b")
        XCTAssertEqual(try payload.scene.layerNameGroups[0][0].cp932Text(in: rewrittenState), "avg/click.wav@")
        XCTAssertEqual(try payload.scene.layerNameGroups[0][1].cp932Text(in: rewrittenState), "")
        let buttonFixed = try payload.scene.fixedRecord.verifiedBytes(in: rewrittenState)
        XCTAssertEqual(Int32(littleEndian: buttonFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x006, as: Int32.self)
        }), 0)
        XCTAssertEqual(Int32(littleEndian: buttonFixed.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xee2, as: Int32.self)
        }), 0)
        XCTAssertEqual(try payload.scene.layerFlags.verifiedBytes(in: rewrittenState),
                       Data(repeating: 1, count: 256))
        let sceneStart = payload.scene.fixedRecord.decodedOffset
        let savedScene = Data(rewrittenState[sceneStart..<payload.scene.nextDecodedOffset])
        XCTAssertEqual(savedScene[0], 1)
        XCTAssertEqual(savedScene[1], 0)
        XCTAssertEqual(Int32(littleEndian: savedScene.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x97b, as: Int32.self)
        }), 0x12345678)
        XCTAssertEqual(Int32(littleEndian: savedScene.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x987, as: Int32.self)
        }), -7)
        XCTAssertEqual(Int32(littleEndian: savedScene.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa93, as: Int32.self)
        }), 0x10203040)
        XCTAssertEqual(Int32(littleEndian: savedScene.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0xa97, as: Int32.self)
        }), 0x50607080)
        XCTAssertEqual(Int32(littleEndian: savedScene.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x8b0, as: Int32.self)
        }), 7)
        XCTAssertEqual(Array(savedScene[0x98b..<0x98b + 0x40]),
                       Array(Data("action".utf8)) + Array(repeating: UInt8(0), count: 0x40 - 6))
        XCTAssertEqual(Array(savedScene[0xa4b..<0xa4b + 0x40]),
                       Array(Data("button".utf8)) + Array(repeating: UInt8(0), count: 0x40 - 6))

        let systemRecord = try XCTUnwrap(rewritten.globals.records.first {
            (try? $0.descriptor.cp932Text(in: rewrittenState)) == "sbtn"
        })
        XCTAssertEqual(try systemRecord.name.cp932Text(in: rewrittenState), "freshsystembuttons")
        guard case .objects(let systemObjects) = systemRecord.values,
              case .button(let systemPayload, let systemTail)? = systemObjects.first?.payload else {
            return XCTFail("expected one sbtn payload")
        }
        var expectedSystemTail = Data(repeating: 0, count: 0x84)
        expectedSystemTail.replaceSubrange(2..<6, with: word(3))
        XCTAssertEqual(try systemTail.verifiedBytes(in: rewrittenState), expectedSystemTail)
        let systemStart = systemPayload.scene.fixedRecord.decodedOffset
        let systemScene = Data(rewrittenState[systemStart..<systemPayload.scene.nextDecodedOffset])
        XCTAssertEqual(systemPayload.scene.layerImages.count, 32)
        XCTAssertEqual(try systemPayload.scene.layerImages[1].name.cp932Text(in: rewrittenState), "system-icon.jpg")
        let layerJPEG = try systemPayload.scene.layerImages[1].payload.verifiedBytes(in: rewrittenState)
        XCTAssertEqual(Array(layerJPEG.prefix(2)), [0xff, 0xd8])
        XCTAssertEqual(systemScene[0], 1)
        XCTAssertEqual(systemScene[1], 1)
        XCTAssertEqual(Int32(littleEndian: systemScene.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x97f, as: Int32.self)
        }), 5)
        XCTAssertEqual(Int32(littleEndian: systemScene.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 0x8b0, as: Int32.self)
        }), 9)
        XCTAssertEqual(Array(systemScene[0xa0b..<0xa0b + 0x40]),
                       Array(Data("system".utf8)) + Array(repeating: UInt8(0), count: 0x40 - 6))

        let root = try SaveLegacyThread.Routine.encode(controlBlocks: [],
            scope: Array(repeating: "", count: 16), rawState: 0,
            integerFields: [0, 0, 0, 0], textFields: ["", "", ""], resultSnapshot: nil)
        let thread = try SaveLegacyThread(state: SaveLegacyThread.encode(routineRecords: [root]))
        var reopened = try rewritten.stageStorage(in: rewrittenState, routines: thread.routines,
            frames: [ScriptFrame(returnIndex: nil)], resolveImage: { name in
                XCTAssertEqual(name, "avg/button.b")
                var image = ScriptStorage.ImageObject()
                image.resource = buttonReference.wholeFileLocation(byteLength: buttonData.count)
                image.resourceName = name
                image.hasExtendedContainerMetadata = true
                image.memberCount = 3
                return image
            }, resolveButtonSound: { name in
                XCTAssertEqual(name, "avg/click.wav")
                return (soundReference.wholeFileLocation(byteLength: soundData.count), name)
            })
        guard case .object(let reopenedButton)? = reopened.global[Data("freshbuttons".utf8)]?.first else {
            return XCTFail("expected restored V5 button handle")
        }
        XCTAssertFalse(reopened.enabledButtons.contains(reopenedButton))
        XCTAssertEqual(reopened.buttonDrawGates[reopenedButton], true)
        XCTAssertEqual(reopened.buttonUserIntegers[reopenedButton]?[3], -7)
        XCTAssertEqual(reopened.buttonUserStrings[reopenedButton]?[3], "button")
        XCTAssertEqual(reopened.buttonSoundNames[reopenedButton]?[0], "avg/click.wav@")
        XCTAssertEqual(reopened.buttonExtendedScalarValues[reopenedButton], [1: 1, 17: -7])
        XCTAssertEqual(savedScene.subdata(in: 0xea6..<0xeaa), word(1))
        XCTAssertEqual(savedScene.subdata(in: 0xf0e..<0xf12), word(-7))
        guard case .object(let reopenedSystemButton)? = reopened.global[Data("freshsystembuttons".utf8)]?.first else {
            return XCTFail("expected restored V5 system button handle")
        }
        XCTAssertEqual(reopened.buttonLegacyClickCountdowns[reopenedSystemButton], 3)
        reopened.advanceTitle03ButtonClickCountdowns()
        XCTAssertEqual(reopened.buttonLegacyClickCountdowns[reopenedSystemButton], 2)

        var clickedStorage = storage
        clickedStorage.markTitle03ButtonTailUnknown(systemButton)
        XCTAssertThrowsError(try variables.replacingExistingGlobalTextObjects(in: state,
            storage: clickedStorage, catalog: catalog,
            imageTemplateState: donorState, imageTemplateVariables: donorVariables))
    }

    func testRestoredButtonSoundNameResolvesThroughUniqueSuppliedResourceIdentity() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("private", isDirectory: true)
            .appendingPathComponent("title-03", isDirectory: true)
            .appendingPathComponent("research", isDirectory: true)
            .appendingPathComponent("button-sound-context-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let moduleData = try encodeScriptCP932("@@Start\n\\ret\n")
        let soundData = Data("RIFF\0\0\0\0WAVE".utf8)
        let dataPack = directory.appendingPathComponent("data7.pack", isDirectory: true)
        let modulePath = dataPack.appendingPathComponent("avg", isDirectory: true)
            .appendingPathComponent("window", isDirectory: true)
            .appendingPathComponent("layout_window.s")
        let soundPath = dataPack.appendingPathComponent("misc", isDirectory: true)
            .appendingPathComponent("sys_onclick.wav")
        try FileManager.default.createDirectory(at: modulePath.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: soundPath.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try moduleData.write(to: modulePath)
        try soundData.write(to: soundPath)

        let module = ScriptModuleReference(logicalPath: "avg/window/layout_window.s",
            sourceFile: "data7.pack/avg/window/layout_window.s", sourceSHA256: moduleData.sha256Hex)
        let sound = ScriptModuleReference(logicalPath: "Misc/Sys_OnClick.wav",
            sourceFile: "data7.pack/misc/sys_onclick.wav", sourceSHA256: soundData.sha256Hex)
        let catalog = try ScriptModuleCatalog(entries: [module], indexedResourceNames: [sound.logicalPath])
        var repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog,
            supplyResource: { logical in
                guard try ScriptModuleCatalog.key(logical) == ScriptModuleCatalog.key(sound.logicalPath) else {
                    throw ResourceError.rejected("unexpected_button_sound_resource")
                }
                return sound
            })
        _ = try repository.load(module.logicalPath)
        let (supplied, bytes) = try repository.readResource(sound.logicalPath)
        XCTAssertEqual(supplied, sound)
        XCTAssertEqual(bytes, soundData)

        var storage = ScriptStorage()
        let handle: UInt64 = 0x1234
        storage.buttonSounds[handle] = [0: supplied.wholeFileLocation(byteLength: bytes.count)]
        storage.buttonSoundNames[handle] = [0: "..\\..\\Misc\\Sys_OnClick.wav"]
        let names = try storage.title03ButtonSoundNamesCandidate(handle: handle,
            catalog: repository.catalog, repository: repository)
        XCTAssertEqual(names[0], "Misc/Sys_OnClick.wav@")
    }

    func testLegacyRootRestoresSystemObjectScopeIdentity() throws {
        func word(_ value: Int32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func ansi(_ text: String) throws -> Data {
            let bytes = try encodeScriptCP932(text)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func object() throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            fixed[9] = 1
            return try fixed + ansi("SystemAlias") + ansi("obj") + word(1) + word(1) + word(1) +
                word(1) + word(1) + ansi("0_sys,0") + ansi("")
        }
        func ownedSystemObject() throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            return try fixed + ansi("SavedSystem") + ansi("sys") + word(1) + word(1) + word(1) +
                word(1) + word(1) + ansi("0_sys,0")
        }
        let empty = try ansi("")
        var state = word(1) + word(0) + Data("ScrRout\0".utf8) + word(1)
        state += try ansi("0_sys,0") + Data(repeating: 0, count: 30)
        state += Data([3]) + word(23) + word(23) + empty + word(0) + empty + empty
        state += word(Int32(bitPattern: 0xe8f68a15)) + word(0) + Data([0])
        let variablesOffset = state.count
        state += Data("CalVal\0\0".utf8) + word(1) + word(0) + word(2) + (try ownedSystemObject()) + (try object())
        state += Data("ValIdx\0\0".utf8) + word(0) + word(0)
        let thread = try SaveLegacyThread(state: state)
        let variables = try SaveLegacyVariableArrays(state: state, at: variablesOffset)
        let storage = try variables.stageRootStorage(in: state, routine: try XCTUnwrap(thread.routines.first))
        XCTAssertEqual(storage.frames[0].tableScope, [ScriptStorage.systemHandle])
        XCTAssertEqual(try storage.readIndexed("SystemAlias", 0), .object(ScriptStorage.systemHandle))
        XCTAssertEqual(try storage.read("SavedSystem"), .object(ScriptStorage.systemHandle))
        XCTAssertEqual(try variables.replacingExistingGlobalTextObjects(in: state, storage: storage), state)
    }

    func testLegacyThreadReadsControlBlocksBeforeRoutineHeader() throws {
        func integer(_ value: UInt32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        func routine(hasExtraFields: Bool) -> Data {
            var result = Data("ScrRout\0".utf8) + integer(1)
            result.append(Data(repeating: 0, count: 15 * 2))
            result.append(contentsOf: [2, 0, 0x8f, 0xcd])
            result.append(Data(repeating: 0, count: 9 + 2 + 4 + 4))
            result.append(integer(0xe8f68a15))
            result.append(integer(0))
            result.append(hasExtraFields ? 1 : 0)
            if hasExtraFields {
                result.append(Data(repeating: 0, count: 16 * 4 + 33 * 2 + 4 * 4 + 4 * 2 + 6 * 4 + 4 * 2))
            }
            return result
        }
        var data = integer(1) + integer(1)
        data.append(contentsOf: [1, 0, 65, 3, 0, 0])
        data.append(integer(17) + integer(UInt32.max))
        data.append(Data(repeating: 0, count: 16))
        data.append(routine(hasExtraFields: true))
        let thread = try SaveLegacyThread(state: data + Data([0xff]))
        XCTAssertEqual(thread.rootRoutines, 1)
        XCTAssertEqual(thread.totalRoutines, 1)
        XCTAssertEqual(thread.controlBlockCount, 1)
        let block = try XCTUnwrap(thread.routines.first?.controlBlocks.first)
        XCTAssertEqual(block.rawState, 3)
        XCTAssertEqual(block.runtimeState, 6)
        let encoded = try SaveLegacyThread.ControlBlock.encode(firstText: "A", runtimeState: 6,
            secondText: "", firstValue: 17, secondValue: -1, strings: Array(repeating: "", count: 8))
        XCTAssertEqual(encoded, data[8..<thread.routines[0].headerOffset])
        let parsedRoutine = thread.routines[0]
        let snapshot = try XCTUnwrap(parsedRoutine.resultSnapshot)
        let encodedRoutine = try SaveLegacyThread.Routine.encode(controlBlocks: [encoded],
            scope: parsedRoutine.scope.map { try $0.cp932Text(in: data) }, rawState: parsedRoutine.rawState,
            integerFields: parsedRoutine.integerFields, textFields: parsedRoutine.textFields.map { try $0.cp932Text(in: data) },
            resultSnapshot: Data(data[snapshot.offset...]))
        XCTAssertEqual(integer(1) + encodedRoutine, data)
        let rootRecord = integer(0) + routine(hasExtraFields: false)
        let twoRoutines = try SaveLegacyThread.encode(routineRecords: [rootRecord, encodedRoutine])
        let roundTrip = try SaveLegacyThread(state: twoRoutines + Data([0xff]))
        XCTAssertEqual(roundTrip.routines.map { $0.controlBlocks.count }, [0, 1])
        XCTAssertEqual(roundTrip.nextDecodedOffset, twoRoutines.count)
        XCTAssertThrowsError(try SaveLegacyThread.encode(routineRecords: [rootRecord + Data([0xff])]))
        XCTAssertThrowsError(try SaveLegacyThread.encode(routineRecords: [
            Data(rootRecord.dropLast()), Data(rootRecord.suffix(1)) + encodedRoutine]))

        let consumed = try encodeScriptCP932("\u{7ae0}\u{524d}")
        let returnBlock = try SaveLegacyThread.ControlBlock.encodeReturn(scriptPath: "story.s", label: "Main",
            relativeLine: 35, consumedLineBytes: consumed)
        let savedCall = integer(1) + integer(1) + returnBlock + routine(hasExtraFields: false)
        let call = try XCTUnwrap(SaveLegacyThread(state: savedCall).routines.first?.controlBlocks.first)
        XCTAssertEqual(call.rawState, 11)
        XCTAssertEqual(call.firstValue, 35)
        XCTAssertEqual(call.secondValue, 4)
        XCTAssertEqual(try call.firstText.cp932Text(in: savedCall), "story.s")
        XCTAssertEqual(try call.secondText.cp932Text(in: savedCall), "Main")
        XCTAssertTrue(call.strings.allSatisfy { $0.length == 0 })
        let storedStates: [UInt8] = [0, 11, 2, 5, 9, 1, 3, 4, 6, 7, 8, 10]
        for (value, stored) in storedStates.enumerated() {
            let record = try SaveLegacyThread.ControlBlock.encode(firstText: "章", runtimeState: UInt8(value),
                secondText: "前", firstValue: -1, secondValue: 17, strings: Array(repeating: "語", count: 8))
            let packet = integer(1) + integer(1) + record + routine(hasExtraFields: false)
            let parsed = try SaveLegacyThread(state: packet)
            let item = try XCTUnwrap(parsed.routines.first?.controlBlocks.first)
            XCTAssertEqual(item.rawState, stored)
            XCTAssertEqual(item.runtimeState, UInt8(value))
            XCTAssertEqual(try item.strings.last?.cp932Text(in: packet), "語")
            XCTAssertEqual(parsed.nextDecodedOffset, packet.count)
        }
        XCTAssertEqual(block.firstValue, 17)
        XCTAssertEqual(block.secondValue, -1)
        XCTAssertEqual(try block.firstText.cp932Text(in: data), "A")
        XCTAssertEqual(thread.nextDecodedOffset, data.count)
        XCTAssertThrowsError(try SaveLegacyThread(state: Data(data.dropLast())))
    }

    func testLegacyScopeResolvesCaseFoldedBuiltinSystemIdentity() throws {
        func word(_ value: Int32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func ansi(_ text: String) throws -> Data {
            let bytes = try encodeScriptCP932(text)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func alias(_ variable: String, target: String) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            fixed[9] = 1
            return try fixed + ansi(variable) + ansi("obj") + word(1) + word(1) + word(1) +
                word(1) + word(1) + ansi(target) + ansi("")
        }
        var state = word(1) + word(0) + Data("ScrRout\0".utf8) + word(1)
        state += try ansi("0_sys,0") + Data(repeating: 0, count: 30)
        let empty = try ansi("")
        state += Data([3]) + word(23) + word(23) + empty + word(0) + empty + empty
        state += word(Int32(bitPattern: 0xe8f68a15)) + word(0) + Data([0])
        let variablesOffset = state.count
        state += Data("CalVal\0\0".utf8) + word(1) + word(0) + word(1) + (try alias("SysAlias", target: "0_SYS,0"))
        state += Data("ValIdx\0\0".utf8) + word(0) + word(0)
        let thread = try SaveLegacyThread(state: state)
        let variables = try SaveLegacyVariableArrays(state: state, at: variablesOffset)
        let storage = try variables.stageRootStorage(in: state, routine: try XCTUnwrap(thread.routines.first))
        XCTAssertEqual(storage.frames[0].tableScope, [ScriptStorage.systemHandle])
        XCTAssertEqual(try storage.readIndexed("SysAlias", 0), .object(ScriptStorage.systemHandle))
    }

    func testLegacySavedObjectIdentityCollisionWithBuiltinSystemIsRejected() throws {
        func word(_ value: Int32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func ansi(_ text: String) throws -> Data {
            let bytes = try encodeScriptCP932(text)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        func record(_ name: String, type: String, flag: UInt8, payload: Data) throws -> Data {
            var fixed = Data(repeating: 0, count: 14)
            fixed[8] = 2
            fixed[9] = flag
            return try fixed + ansi(name) + ansi(type) + word(1) + word(1) + word(1) + word(1) + word(1) + payload
        }

        let empty = try ansi("")
        var state = word(1) + word(0) + Data("ScrRout\0".utf8) + word(1)
        state += empty + Data(repeating: 0, count: 30)
        state += Data([3]) + word(23) + word(23) + empty + word(0) + empty + empty
        state += word(Int32(bitPattern: 0xe8f68a15)) + word(0) + Data([0])
        let variablesOffset = state.count
        state += Data("CalVal\0\0".utf8) + word(1) + word(0) + word(2)
        // A normal list object is given the built-in system registry name.
        state += try record("Collision", type: "list", flag: 0, payload: ansi("0_SYS,0") + word(0))
        state += try record("SystemAlias", type: "obj", flag: 1, payload: ansi("0_sys,0") + empty)
        state += Data("ValIdx\0\0".utf8) + word(0) + word(0)

        let thread = try SaveLegacyThread(state: state)
        let variables = try SaveLegacyVariableArrays(state: state, at: variablesOffset)
        XCTAssertThrowsError(try variables.stageRootStorage(in: state, routine: XCTUnwrap(thread.routines.first))) { error in
            XCTAssertEqual(String(describing: error), "legacy_saved_object_identity_collision")
        }
    }

    func testLegacyScopeFieldsPreserveOrderAndBuiltinSystemIdentity() throws {
        var frame = ScriptFrame(returnIndex: nil)
        frame.tableScope = [23, 17, 23]
        let names: [UInt64: String] = [17: "0_画像,0", 23: "0_画像,1"]
        let fields = try frame.legacyScopeFields(instanceNames: names)
        XCTAssertEqual(fields, ["0_画像,1", "0_画像,0", "0_画像,1"] + Array(repeating: "", count: 13))
        XCTAssertThrowsError(try frame.legacyScopeFields(instanceNames: [17: "0_画像,0"]))
        frame.tableScope = [ScriptStorage.systemHandle, 17]
        XCTAssertEqual(try frame.legacyScopeFields(instanceNames: names),
                       ["0_sys,0", "0_画像,0"] + Array(repeating: "", count: 14))
        XCTAssertThrowsError(try frame.legacyScopeFields(instanceNames: [17: "0_SYS,0"]))
        frame.tableScope = Array(repeating: 17, count: 17)
        XCTAssertThrowsError(try frame.legacyScopeFields(instanceNames: names))
    }

    func testLegacyStatePrefixRebuildsPathsAndChronologicalDialogueLog() throws {
        func word(_ value: Int32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let readerBytes = try SaveLegacyReader.encodeRecord(scriptPath: "story.s", label: "Main",
            relativeLine: 1, lineBuffer: Data(), bytePosition: 0, opaqueFields: Data(repeating: 0, count: 257),
            replacements: [])
        func ansi(_ value: String) throws -> Data {
            let bytes = try encodeScriptCP932(value)
            return withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { Data($0) } + bytes
        }
        var state = readerBytes + word(1) + (try ansi("old/path")) + Data([0])
        state += word(1) + word(1)
        for slot in 0..<256 {
            let strings = slot == 0 ? ["旧話者", "旧本文", "old.ogg"] : ["", "", ""]
            for string in strings { state += try ansi(string) }
            if slot == 0 {
                state += word(1) + word(2) + word(3) + word(4)
            } else {
                state += Data(repeating: 0, count: 16)
            }
        }
        state += Data([0xa1, 0xb2, 0xc3])
        let reader = try SaveLegacyReader(state: state, decodedOffset: 0)
        let prefix = try SaveLegacyStatePrefix(state: state, after: reader)
        let entries = [
            SaveStatePrefix.DialogueLogEntry(speaker: "甲", text: "先", voice: "a.ogg", extra: "", integerFields: [5, 6, 7, 8]),
            SaveStatePrefix.DialogueLogEntry(speaker: "乙", text: "後", voice: "b.ogg", extra: "", integerFields: [-1, 0, 1, 2])
        ]
        let updated = try prefix.replacingPathsAndDialogueLog(in: state,
            paths: ["images", "scenario"], rawPathFlag: 1, entries: entries)
        let updatedReader = try SaveLegacyReader(state: updated, decodedOffset: 0)
        let restored = try SaveLegacyStatePrefix(state: updated, after: updatedReader)
        XCTAssertEqual(try restored.decodedPathReferences(in: updated), ["images", "scenario"])
        XCTAssertEqual(restored.rawPathFlag, 1)
        let restoredLog = try restored.decodedDialogueLog(in: updated)
        let expectedLog = Array(entries.reversed())
        XCTAssertEqual(restoredLog.map { [$0.speaker, $0.text, $0.voice, $0.extra] },
                       expectedLog.map { [$0.speaker, $0.text, $0.voice, ""] })
        XCTAssertEqual(restoredLog.map(\.integerFields), expectedLog.map(\.integerFields))
        XCTAssertEqual(Data(updated.suffix(3)), Data([0xa1, 0xb2, 0xc3]))
        XCTAssertThrowsError(try prefix.replacingPathsAndDialogueLog(in: state, paths: [], rawPathFlag: 2, entries: []))
        XCTAssertThrowsError(try prefix.replacingPathsAndDialogueLog(in: state, paths: [], rawPathFlag: 0,
            entries: [.init(speaker: "", text: "", voice: "", extra: "未対応", integerFields: [0, 0, 0, 0])]))
    }

    func testLegacyIncludedCallReturnKeepsOwningModulePath() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = Data("@@Root\r\n@@@child.s\r\n".utf8)
        let child = try encodeScriptCP932("@@Local\r\n\t\t\\sub,@@日本\r\n@@日本\r\n\\sub,@@Wait\r\n\\ret\r\n@@Wait\r\n\\wait,50\r\n\\ret\r\n")
        try root.write(to: directory.appendingPathComponent("root.s"))
        try child.write(to: directory.appendingPathComponent("child.s"))
        let catalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: root.sha256Hex),
            .init(logicalPath: "child.s", sourceFile: "child.s", sourceSHA256: child.sha256Hex)])
        var repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        let program = try repository.load("root.s")
        let index = try XCTUnwrap(program.document.records.firstIndex { $0.command == "sub" })
        let encoded = try program.encodeLegacyCallReturn(at: index, catalog: catalog)
        let expected = try SaveLegacyThread.ControlBlock.encodeReturn(scriptPath: "root.s", label: "Local",
            relativeLine: 1, consumedLineBytes: encodeScriptCP932("\\sub,@@日本"))
        XCTAssertEqual(encoded, expected)
        var machine = try ScriptMachine(program: program, allowExperimental: true,
                                        entryLabel: "@@Local", repository: repository)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        let inner = try SaveLegacyThread.ControlBlock.encodeReturn(scriptPath: "root.s", label: "日本",
            relativeLine: 1, consumedLineBytes: Data("\\sub,@@Wait".utf8))
        XCTAssertEqual(try machine.encodeLegacyCallReturns(), [expected, inner])
    }

    func testLegacyCallReturnMapsSiblingIncludeBeforeBlankLinePrefix() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let root = Data("@@Root\r\n@@@plain.s\r\n\r\n\\ret\r\n@@Resume\r\n\\wait,50\r\n\\ret\r\n".utf8)
        let included = Data("\\cal,Value=1\r\n\\cal,Value=2\r\n".utf8)
        try root.write(to: directory.appendingPathComponent("root.s"))
        try included.write(to: directory.appendingPathComponent("plain.s"))
        let catalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "root.s", sourceFile: "root.s", sourceSHA256: root.sha256Hex),
            .init(logicalPath: "plain.s", sourceFile: "plain.s", sourceSHA256: included.sha256Hex)
        ])
        var repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)
        let program = try repository.load("root.s")
        let anchor = try program.label("@@Root")
        let blankLine = try XCTUnwrap(program.document.records.indices.first {
            let record = program.document.records[$0]
            return record.location.sourceFile == "root.s" && record.kind == .empty
        })
        XCTAssertEqual(program.labelProgressAnchors[blankLine], anchor)
        XCTAssertFalse(program.labelHistorySimpleSpans[blankLine])
        XCTAssertEqual(program.candidateLabelRelativeLine(anchor: anchor, position: blankLine), 3)

        let encoded = try program.encodeLegacyCallReturn(at: blankLine, catalog: catalog,
                                                        blankLineTarget: "@@Resume")
        let expected = try SaveLegacyThread.ControlBlock.encodeReturn(scriptPath: "root.s", label: "Root",
            relativeLine: 3, consumedLineBytes: encodeScriptCP932("\\subp,@@Resume"))
        XCTAssertEqual(encoded, expected)
    }

    func testLegacyReturnCursorUsesCookedCP932Bytes() throws {
        let data = try encodeScriptCP932("/*start\r\nend*/\t\t\\sub,章//ignored\r\n")
        let source = try ScriptSource(data: data, relativePath: "script.s")
        let end = try XCTUnwrap(data.range(of: Data("//".utf8))).lowerBound
        let cursor = source.location(end..<end, line: 2)
        let prefix = try SaveLegacyReader.consumedLineBytes(at: cursor, in: source)
        XCTAssertEqual(prefix, try encodeScriptCP932("\\sub,章"))
        XCTAssertThrowsError(try SaveLegacyReader.consumedLineBytes(
            at: source.location((end - 1)..<(end - 1), line: 2), in: source))
    }

    func testLegacyReaderMapsCP932BytePositionsAgainstTheSavedLine() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let line = try encodeScriptCP932("章前")
        let script = Data("@@Start\r\n".utf8) + line + Data("\r\n".utf8)
        try script.write(to: root.appendingPathComponent("story.s"))
        let reference = ScriptModuleReference(logicalPath: "story.s", sourceFile: "story.s", sourceSHA256: script.sha256Hex)
        var repository = try ScriptRepository(directory: SafeDirectory(root), catalog: ScriptModuleCatalog(entries: [reference]))

        var state = Data(repeating: 0, count: 521)
        state[0] = 7
        state.replaceSubrange(1..<8, with: "story.s".utf8)
        state[128] = 5
        state.replaceSubrange(129..<134, with: "Start".utf8)
        state[256] = 1
        state[260] = 2
        state.append(contentsOf: [UInt8(line.count), 0])
        state.append(line)
        state.append(Data(repeating: 0, count: 4))
        let opaque = Data(repeating: 0, count: 257)
        let encoded = try SaveLegacyReader.encodeRecord(scriptPath: "story.s", label: "Start",
            relativeLine: 1, lineBuffer: line, bytePosition: 2, opaqueFields: opaque, replacements: [])
        XCTAssertEqual(encoded, state)
        XCTAssertThrowsError(try SaveLegacyReader.encodeRecord(scriptPath: "story.s", label: "Start",
            relativeLine: 1, lineBuffer: line, bytePosition: 1, opaqueFields: opaque, replacements: []))
        let withRule = try SaveLegacyReader.encodeRecord(scriptPath: "story.s", label: "Start",
            relativeLine: 1, lineBuffer: line, bytePosition: 2, opaqueFields: opaque,
            replacements: [("章", "前", -3)])
        let ruleReader = try SaveLegacyReader(state: withRule, decodedOffset: 0)
        let rule = try XCTUnwrap(ruleReader.replacements.first)
        XCTAssertEqual(try rule.firstText.cp932Text(in: withRule), "章")
        XCTAssertEqual(try rule.secondText.cp932Text(in: withRule), "前")
        XCTAssertEqual(rule.rawField, -3)
        let readerConfiguration = try SaveLegacyReader.encodeRuntimeConfiguration(
            textPrefix: "前", emptyLinePrefix: "\\subp,@@!Blank", replacementsEnabled: true)
        let configured = try SaveLegacyReader.encodeRecord(scriptPath: "story.s", label: "Start",
            relativeLine: 1, lineBuffer: line, bytePosition: 2, opaqueFields: readerConfiguration,
            replacements: [("^sample", "章", 0)])
        let configuredReader = try SaveLegacyReader(state: configured, decodedOffset: 0)
        var storage = ScriptStorage()
        try configuredReader.restoreRuntimeConfiguration(in: configured, storage: &storage)
        XCTAssertEqual(storage.exceptTextPrefix, "前")
        XCTAssertEqual(storage.noWordLineText, "\\subp,@@!Blank")
        XCTAssertEqual(storage.replacementRules[Data("^sample".utf8)]?.value, "章")
        let reader = try SaveLegacyReader(state: state, decodedOffset: 0)
        XCTAssertEqual(reader.nextDecodedOffset, state.count)
        let resolved = try reader.resolveSourcePosition(in: state, repository: &repository)
        XCTAssertEqual(resolved.position.byteOffset, Data("@@Start\r\n".utf8).count + 2)
        XCTAssertEqual(resolved.position.lineNumber, 2)

        state[260] = 1
        let middleOfCharacter = try SaveLegacyReader(state: state, decodedOffset: 0)
        XCTAssertThrowsError(try middleOfCharacter.resolveSourcePosition(in: state, repository: &repository))
        state[260] = 2
        state[523] = 0x41
        let alteredBuffer = try SaveLegacyReader(state: state, decodedOffset: 0)
        XCTAssertThrowsError(try alteredBuffer.resolveSourcePosition(in: state, repository: &repository))
    }

    func testLiveSavePairAbortPreservesExternalFilesAndAllowsNextSave() throws {
        let header = Data((0..<44).map(UInt8.init))
        let seed: UInt32 = 41
        func system(_ value: Int32) throws -> Data {
            var storage = ScriptStorage()
            try storage.declare("StoryFlag", category: "svar", type: "int")
            try storage.write("StoryFlag", .integer(value))
            return try SaveSystemData.encodeNew(from: storage, headerTemplate: header, seed: seed)
        }
        func slot(_ state: String) throws -> Data {
            try SaveEnvelope.encodeSlot(state: Data(state.utf8), metadata: Array(repeating: "", count: 8),
                thumbnail: Data([0xff, 0xd8, 0xff, 0xd9]), savedDays: 45_000, seed: seed)
        }
        let oldSlot = try slot("old"), nextSlot = try slot("next"), externalSlot = try slot("external")
        let oldSystem = try system(1), nextSystem = try system(2), externalSystem = try system(3)
        let retrySystem = try system(4)
        let cases: [(existing: Bool, changeAt: SaveTransaction.Checkpoint, replaceSlot: Bool, systemReplacement: Data?)] = [
            (true, .slotStaged, true, nil),
            (false, .slotStaged, true, nil),
            (true, .slotStaged, true, externalSystem),
            (true, .slotStaged, false, externalSystem),
            (true, .journalSynced, false, nextSystem),
        ]
        for (existing, changeAt, replaceSlot, systemReplacement) in cases {
            let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent(".build/owned-pair-abort/" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let directory = try SafeDirectory(root)
            let slotName = "SaveData0.svd", systemName = "SystemData.dat"
            if existing {
                try SaveEnvelope.replaceSlotAtomically(slotName, in: directory, with: oldSlot, seed: seed)
                try directory.replaceAtomically(systemName, data: oldSystem)
            }
            XCTAssertThrowsError(try SaveTransaction.withRecoveredDirectory(directory) { transaction in
                try transaction.replacePair(slotName: slotName, slotData: nextSlot, slotSeed: seed,
                    expectedSlot: existing ? .sha256(oldSlot.sha256Hex) : .absent,
                    systemName: systemName, originalSystem: existing ? oldSystem : nil, updatedSystem: nextSystem) { stage in
                    guard stage == changeAt else { return }
                    do {
                        if replaceSlot {
                            try SaveEnvelope.replaceSlotAtomically(slotName, in: directory, with: externalSlot, seed: seed)
                        }
                        if let systemReplacement {
                            try directory.replaceAtomically(systemName, data: systemReplacement)
                        }
                    } catch {
                        XCTFail("External replacement failed: \(error)")
                    }
                }
            }) { error in
                let expectedIssue = changeAt == .slotStaged && systemReplacement != nil
                    ? "save_transaction_system_changed_before_slot_publication"
                    : "atomic_replace_destination_changed"
                XCTAssertEqual(String(describing: error), expectedIssue)
            }
            let keptSlot = replaceSlot ? externalSlot : oldSlot
            let keptSystem = systemReplacement ?? (existing ? oldSystem : nil)
            XCTAssertEqual(try directory.read(slotName), keptSlot)
            XCTAssertEqual(try directory.readIfPresent(systemName, limit: SaveEnvelope.maxFileBytes), keptSystem)
            XCTAssertFalse(try directory.entries().contains { $0.name == ".mangekyou-save-transaction" })
            try SaveTransaction.withRecoveredDirectory(directory) { transaction in
                _ = try transaction.replacePair(slotName: "SaveData1.svd", slotData: nextSlot, slotSeed: seed,
                    expectedSlot: .absent, systemName: systemName, originalSystem: keptSystem, updatedSystem: retrySystem)
            }
            XCTAssertEqual(try directory.read("SaveData1.svd"), nextSlot)
            XCTAssertEqual(try directory.read(systemName), retrySystem)
            XCTAssertEqual(try directory.read(slotName), keptSlot)
        }
    }

    func testLoadRejectsSlotReplacedAfterInventory() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-race/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try SafeDirectory(root)
        let thumbnail = Data([0xff, 0xd8, 0xff, 0xd9])
        let old = try SaveEnvelope.encodeSlot(state: Data("old-state".utf8), metadata: Array(repeating: "", count: 8),
                                              thumbnail: thumbnail, savedDays: 45_000)
        let replacement = try SaveEnvelope.encodeSlot(state: Data("new-state".utf8), metadata: Array(repeating: "", count: 8),
                                                      thumbnail: thumbnail, savedDays: 45_001)
        try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory, with: old)
        let entries = try SaveSlotInventory.scan(directory, includeMetadata: true)
        let source = Data("\\scp,dat\n\\l,\"SaveData0.svd\"\n\\wait,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "save-race.s"))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        try machine.setReadOnlySaveSlots(entries, directory: directory)
        try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory, with: replacement)
        try machine.run()
        XCTAssertEqual(machine.phase, .stopped)
        XCTAssertEqual(machine.stopReason, "save_restore_slot_changed")
        XCTAssertEqual(try directory.read("SaveData0.svd"), replacement)
    }

    func testCommittedSaveRefreshFailureDropsStaleSessionIndex() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-refresh/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try SafeDirectory(root)
        let thumbnail = Data([0xff, 0xd8, 0xff, 0xd9])
        let old = try SaveEnvelope.encodeSlot(state: Data("old-state".utf8), metadata: Array(repeating: "", count: 8),
                                              thumbnail: thumbnail, savedDays: 45_000)
        let replacement = try SaveEnvelope.encodeSlot(state: Data("new-state".utf8), metadata: Array(repeating: "", count: 8),
                                                      thumbnail: thumbnail, savedDays: 45_001)
        let external = try SaveEnvelope.encodeSlot(state: Data("external-state".utf8), metadata: Array(repeating: "", count: 8),
                                                   thumbnail: thumbnail, savedDays: 45_002)
        let source = Data("\\gvar,int,Before,Saved,After\n\\scp,dat\n\\?g,\"SaveData0.svd\"\n\\cal,Before=ResultInt[0]\n\\s,\"SaveData0.svd\"\n\\cal,Saved=ResultInt[0]\n\\?g,\"SaveData0.svd\"\n\\cal,After=ResultInt[0]\n\\wait,1\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "save-refresh.s"))
        let cases = [(removed: true, syncFailure: false), (removed: true, syncFailure: true),
                     (removed: false, syncFailure: false), (removed: false, syncFailure: true)]
        for (removed, syncFailure) in cases {
            try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory, with: old)
            let entries = try SaveSlotInventory.scan(directory, includeMetadata: true)
            var machine = try ScriptMachine(program: program, allowExperimental: true)
            try machine.setReadOnlySaveSlots(entries, directory: directory)
            machine.saveWriteHandler = { name, _, _, _ in
                let receipt = try SaveEnvelope.replaceSlotAtomically(name, in: directory, with: replacement,
                    directorySyncErrorForTesting: syncFailure ? { _ in 5 } : nil)
                if removed {
                    try FileManager.default.removeItem(at: root.appendingPathComponent(name))
                } else {
                    try SaveEnvelope.replaceSlotAtomically(name, in: directory, with: external)
                }
                return .init(receipt: receipt, name: name, sha256: replacement.sha256Hex)
            }
            try machine.run()
            XCTAssertEqual(machine.phase, .waiting, machine.stopReason ?? "unexpected stop")
            XCTAssertEqual(try machine.value(named: "Before"), .integer(1))
            XCTAssertEqual(try machine.value(named: "Saved"), .integer(1))
            XCTAssertEqual(try machine.value(named: "After"), .integer(0))
            XCTAssertTrue(machine.lastSaveWriteIssue?.contains("save_committed_session_slot_refresh_unconfirmed") == true)
            XCTAssertEqual(machine.lastSaveWriteIssue?.contains("save_committed_directory_sync_unconfirmed_errno_5"), syncFailure)
            if !removed {
                XCTAssertTrue(machine.lastSaveWriteIssue?.contains("save_slot_changed_after_publication") == true)
                XCTAssertEqual(try directory.read("SaveData0.svd"), external)
            }
        }
    }

    func testAtomicSlotWriteAndReplacementValidateBeforePublishing() throws {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let root = base.appendingPathComponent(".build/owned-slot-replacements/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = try SafeDirectory(root)
        let state = Data("thread\0\0".utf8) + Data([1, 2, 3])
        let metadata = ["A", "雪", "", "", "", "", "", ""]
        let thumbnail = Data([0xff, 0xd8, 0xff, 0xd9])
        let previous = try SaveEnvelope.encodeSlot(state: state, metadata: metadata,
            thumbnail: thumbnail, savedDays: 45_000.5)
        let replacement = try SaveEnvelope.encodeSlot(state: state + Data([4]), metadata: metadata,
            thumbnail: thumbnail, savedDays: 45_000.5)

        try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory, with: previous)
        XCTAssertEqual(try directory.read("SaveData0.svd"), previous)
        XCTAssertThrowsError(try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory,
            with: Data([1, 2, 3])))
        XCTAssertEqual(try directory.read("SaveData0.svd"), previous)
        XCTAssertThrowsError(try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory,
            with: replacement, beforePublish: {
                let staged = try directory.entries().contains { $0.name.hasPrefix(".mangekyou-stage-") }
                XCTAssertTrue(staged)
                throw ResourceError.rejected("test_publish_interrupted")
            })) { error in
                XCTAssertEqual(String(describing: error), "test_publish_interrupted")
            }
        XCTAssertEqual(try directory.read("SaveData0.svd"), previous)
        XCTAssertFalse(try directory.entries().contains { $0.name.hasPrefix(".mangekyou-stage-") })
        var observedPublishedState = false
        try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory, with: replacement,
            afterPublish: {
                observedPublishedState = true
                XCTAssertEqual(try directory.read("SaveData0.svd"), replacement)
                XCTAssertFalse(try directory.entries().contains { $0.name.hasPrefix(".mangekyou-stage-") })
            })
        XCTAssertTrue(observedPublishedState)
        XCTAssertEqual(try directory.read("SaveData0.svd"), replacement)
        XCTAssertFalse(try directory.entries().contains { $0.name.hasPrefix(".mangekyou-stage-") })

        let uncertain = try SaveEnvelope.encodeSlot(state: state + Data([5]), metadata: metadata,
            thumbnail: thumbnail, savedDays: 45_000.75)
        let receipt = try SaveEnvelope.replaceSlotAtomically("SaveData0.svd", in: directory,
            with: uncertain, directorySyncErrorForTesting: { _ in 5 })
        XCTAssertEqual(receipt.directorySyncError, 5)
        XCTAssertEqual(try directory.read("SaveData0.svd"), uncertain)
        XCTAssertEqual(try SaveEnvelope.decodeSlotState(uncertain), state + Data([5]))
        XCTAssertFalse(try directory.entries().contains { $0.name.hasPrefix(".mangekyou-stage-") })

        try SaveEnvelope.replaceSlotAtomically("Race.svd", in: directory, with: previous,
                                               expectedDestination: .absent)
        XCTAssertThrowsError(try SaveEnvelope.replaceSlotAtomically("Race.svd", in: directory,
            with: replacement, expectedDestination: .sha256(previous.sha256Hex), beforePublish: {
                try SaveEnvelope.replaceSlotAtomically("Race.svd", in: directory, with: uncertain)
            })) { error in
                XCTAssertEqual(String(describing: error), "atomic_replace_destination_changed")
            }
        XCTAssertEqual(try directory.read("Race.svd"), uncertain)
        XCTAssertThrowsError(try SaveEnvelope.replaceSlotAtomically("New.svd", in: directory,
            with: replacement, expectedDestination: .absent, beforePublish: {
                try SaveEnvelope.replaceSlotAtomically("New.svd", in: directory, with: previous)
            })) { error in
                XCTAssertEqual(String(describing: error), "atomic_replace_destination_changed")
            }
        XCTAssertEqual(try directory.read("New.svd"), previous)
        XCTAssertFalse(try directory.entries().contains { $0.name.hasPrefix(".mangekyou-stage-") })
    }

    func testEngineTailStringSpansPreserveRecordBoundaries() throws {
        var state = Data(repeating: 0, count: 419 + 14 + 69 + 69 + 4 + 68 + 4)
        state += Data("imotwt".utf8) + Data(repeating: 0, count: 258)
        state += Data(repeating: 0, count: 53) + Data([3, 0, 0, 0])
        state += Data(repeating: 0, count: 121)
        for _ in 0..<4 {
            state += Data("vgene\0\0\0".utf8) + Data([3, 0, 0, 0]) + Data(repeating: 0, count: 44)
        }
        state += Data(repeating: 0, count: 10) + Data([2, 0, 0, 0])
        state += Data(repeating: 0, count: 28)
        let firstOffset = state.count
        state += Data([1, 0, 65, 0]) + Data(repeating: 0, count: 14)

        let parsed = try SaveEngineState(state: state, at: 0)
        XCTAssertEqual(parsed.tailStringSpans.map(\.byteLength), [4, 2, 2, 2, 2, 2, 2, 2])
        XCTAssertEqual(parsed.tailStringSpans.first?.decodedOffset, firstOffset)
        XCTAssertEqual(parsed.tailStringSpans.last?.decodedOffset, state.count - 2)
        XCTAssertEqual(parsed.nextDecodedOffset, state.count)
        XCTAssertEqual(try parsed.systemNameSlots(in: state), ["A", "", "", "", "", "", ""])
        var withOpaqueSlot = Data(state.dropLast(2))
        withOpaqueSlot += Data([1, 0, 90, 0])
        let names = ["新名称", "", "", "", "", "", "end"]
        let releaseArgument = "@@!Replay_Sub"
        let closeFilename = "CloseCheckpoint.svd"
        let rewritten = try SaveEngineState.replacingSystemFields(in: withOpaqueSlot, at: 0, names: names,
                                                                 releaseArgument: releaseArgument,
                                                                 formCloseSaveFilename: closeFilename,
                                                                 lockMask: 0x1234, customLockMask: -42)
        let rewrittenTail = try SaveEngineState(state: rewritten, at: 0)
        XCTAssertEqual(try rewrittenTail.systemNameSlots(in: rewritten), names)
        XCTAssertEqual(try rewrittenTail.systemReleaseArgument(in: rewritten), releaseArgument)
        XCTAssertEqual(try rewrittenTail.formCloseSaveFilename(in: rewritten), closeFilename)
        XCTAssertEqual(rewrittenTail.systemLockMask, 0x1234)
        XCTAssertEqual(rewrittenTail.systemCustomLockMask, -42)
        XCTAssertEqual(rewritten.prefix(12), withOpaqueSlot.prefix(12))
        let releaseOffset = 419 + 5 * 2
        let releaseEnd = releaseOffset + 4
        let releaseBytes = (releaseArgument.utf16.count + closeFilename.utf16.count) * 2
        XCTAssertEqual(rewritten[20..<releaseOffset], withOpaqueSlot[20..<releaseOffset])
        XCTAssertEqual(rewritten[(releaseEnd + releaseBytes)..<(firstOffset + releaseBytes)],
                       withOpaqueSlot[releaseEnd..<firstOffset])
        XCTAssertEqual(rewritten.suffix(4), withOpaqueSlot.suffix(4))
        var withCheckpoint = withOpaqueSlot
        let name = try XCTUnwrap("SceneSaveData.svd".data(using: .utf16LittleEndian))
        let fixedFields = Data([0, 1, 2, 3, 4, 5, 6, 7])
        let stream = Data([0x4e, 0x4d, 0x32, 0xfd, 0xa5])
        var checkpointBytes = Data([1, 0, 0, 0, UInt8(name.count / 2), 0])
        checkpointBytes += name + fixedFields + Data([UInt8(stream.count), 0, 0, 0]) + stream
        withCheckpoint.replaceSubrange((parsed.imotwtOffset - 4)..<parsed.imotwtOffset,
                                       with: checkpointBytes)
        let slicedCheckpoint = (Data([0xa5]) + withCheckpoint).dropFirst()
        let checkpointTail = try SaveEngineState(state: slicedCheckpoint, at: 0)
        XCTAssertEqual(checkpointTail.blobCount, 1)
        var storage = ScriptStorage()
        storage.serializedMemoryCheckpoints = try checkpointTail.memoryCheckpoints(in: slicedCheckpoint)
        let checkpoint = try XCTUnwrap(storage.serializedMemoryCheckpoints.first)
        XCTAssertEqual(checkpoint.nameUTF16, name)
        XCTAssertEqual(checkpoint.fixedFields, fixedFields)
        XCTAssertEqual(checkpoint.stream, stream)
        let clearedState = try checkpointTail.replacingMemoryCheckpoints(in: slicedCheckpoint, with: [])
        let clearedTail = try SaveEngineState(state: clearedState, at: 0)
        XCTAssertEqual(clearedTail.blobCount, 0)
        XCTAssertEqual(clearedTail.imotwtOffset, parsed.imotwtOffset)
        let restoredState = try clearedTail.replacingMemoryCheckpoints(in: clearedState, with: [checkpoint])
        let restoredTail = try SaveEngineState(state: restoredState, at: 0)
        XCTAssertEqual(try restoredTail.memoryCheckpoints(in: restoredState).first?.stream, stream)
        XCTAssertEqual(restoredState.suffix(4), slicedCheckpoint.suffix(4))
        XCTAssertEqual(storage.serializedMemoryCheckpointIndex(named: "SceneSaveData.svd"), 0)
        XCTAssertEqual(storage.serializedMemoryCheckpointIndex(named: "scenesavedata.svd"), 0)
        XCTAssertNil(storage.serializedMemoryCheckpointIndex(named: "SelectSaveData.svd"))
        let querySource = """
        \\gvar,int,Present,AfterDelete
        \\scp,mdat
        \\?g,"scenesavedata.svd"
        \\cal,Present=ResultInt[0]
        \\d,"SCENESAVEDATA.SVD"
        \\?g,"SceneSaveData.svd"
        \\cal,AfterDelete=ResultInt[0]
        \\wait,1
        """
        let queryProgram = try ScriptProgram(ScriptDocument(data: Data(querySource.utf8),
                                                            relativePath: "saved-memory-query.s"))
        var queryMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: queryProgram,
            index: 0, storage: storage, repository: nil, wait: nil, maximumSteps: 20, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        try queryMachine.run()
        XCTAssertEqual(queryMachine.phase, .waiting)
        XCTAssertEqual(try queryMachine.value(named: "Present"), .integer(1))
        XCTAssertEqual(try queryMachine.value(named: "AfterDelete"), .integer(0))
        let liveProgram = try ScriptProgram(ScriptDocument(data: Data(
            "\\scp,sys\n\\lk,4660\n\\lkc,-42\n\\n2,0,\"Live\"\n\\scp,\n\\wait,120\n".utf8),
            relativePath: "live-system.s"))
        var liveMachine = try ScriptMachine(program: liveProgram, allowExperimental: true)
        try liveMachine.run()
        let liveTail = try liveMachine.encodeTimedWaitSystemFields(template: withOpaqueSlot)
        let liveFields = try SaveEngineState(state: liveTail, at: 0)
        XCTAssertEqual(liveFields.systemLockMask, 4660)
        XCTAssertEqual(liveFields.systemCustomLockMask, -42)
        XCTAssertEqual(try liveFields.systemNameSlots(in: liveTail).first, "Live")
        let countOffset = 419 + 14 + 69 + 69
        state.replaceSubrange(countOffset..<(countOffset + 4), with: [UInt8](repeating: 255, count: 4))
        let sentinel = try SaveEngineState(state: state, at: 0)
        XCTAssertEqual(sentinel.stringListCount, 0)
        XCTAssertEqual(sentinel.nextDecodedOffset, state.count)
        XCTAssertThrowsError(try SaveEngineState(state: Data(state.dropLast()), at: 0))
    }

    func testSavedCapturePreservesModeOneAndStopsWithoutIt() throws {
        let program = try ScriptProgram(ScriptDocument(
            data: Data("\\scp,eff\n\\c\n".utf8), relativePath: "effect.s"))
        let entry = try XCTUnwrap(program.document.records.firstIndex { $0.command == "scp" })
        var storage = ScriptStorage()
        let missing = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: program, index: entry, storage: storage))
        XCTAssertEqual(missing.stopReason, "saved_effect_capture_requires_restored_state")
        storage.effectCapturePriority = 60000
        let restored = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: program, index: entry, storage: storage))
        XCTAssertTrue(restored.steps.contains { $0.action == "effect_capture_preserved_candidate" })
    }

    func testSavedCaptureFadeUsesVisualClock() throws {
        let script = Data("\\scp,eff\n\\c,60000\n\\fdp,0,0,100,100,0\n\\fdm,1,100\n\\fdi,0,100,\"\",60000\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: script, relativePath: "effect.s"))
        let entry = try XCTUnwrap(program.document.records.firstIndex { $0.command == "scp" })
        var sampledOpacity: [UInt32: UInt8] = [:]
        let result = try ScriptMachine.probeSavedCalculations(program: program, index: entry, storage: ScriptStorage(),
            drawScene: { machine, pass in
                switch pass {
                case .capture:
                    return (.init(status: .inferred), Data([1]))
                case .overlapSample(_, let elapsed, _):
                    var sample = machine
                    sample.advanceVisualClock(ticks: Int32(elapsed))
                    sampledOpacity[elapsed] = sample.savedCaptureFade?.opacity ?? 0
                    return (.init(status: .inferred), nil)
                case .scene, .frozenLayerScene:
                    return (.init(status: .inferred), nil)
                }
            })
        XCTAssertEqual(sampledOpacity, [0: 255, 50: 127, 100: 0], "\(result?.stopReason ?? "nil") \(result?.steps.map(\.action) ?? [])")
    }

    func testSavedPlaybackConsumesSeekOnce() throws {
        var streamTemplate = Data(repeating: 0, count: 131)
        streamTemplate[0x10] = 2
        streamTemplate[0x11] = 7
        streamTemplate[0x25] = 1
        streamTemplate[0x26] = 1
        let playerWords510To524: [Int32] = [11, 22, 33, 44, 55, 66]
        let encodedStream = try SaveStatePrefix.StreamChannel.replacingPlayback(in: streamTemplate,
            milliseconds: 1250, repeats: -1, volume: 192, pan: -48)
        let stream = encodedStream.withUnsafeBytes { SaveStatePrefix.StreamChannel(bytes: $0, start: 0) }
        XCTAssertEqual(stream.rawLoadOption, 7)
        XCTAssertEqual(stream.rawPlayerFlag508, 1)
        XCTAssertEqual(stream.rawPlayerFlag509, 1)
        XCTAssertEqual(stream.rawPlayerStateWords510To524, Array(repeating: 0, count: 6))
        XCTAssertEqual(stream.rawVolumeControlArgumentAt08, 0)
        XCTAssertEqual(stream.rawPanControlArgumentAt21, 0)
        XCTAssertTrue(stream.nativePlayerFlagsMatchFreshLoadDefaults)
        var idleRecord = encodedStream
        idleRecord[0x10] = 0
        let idleStream = idleRecord.withUnsafeBytes { SaveStatePrefix.StreamChannel(bytes: $0, start: 0) }
        var idleControls = ScriptStorage()
        try idleControls.stageSavedIdleStreamControls(idleStream, index: 0)
        guard case .object(let idleHandle) = try idleControls.readIndexed("snd", 0) else {
            return XCTFail("Expected idle stream channel")
        }
        XCTAssertEqual(idleControls.soundChannels[idleHandle]?.volume, 192)
        XCTAssertEqual(idleControls.soundChannels[idleHandle]?.panRequest?.position, -48)
        idleControls.soundChannels[idleHandle]?.playing = true
        idleControls.soundChannels[idleHandle]?.playbackStartStep = 10
        idleControls.requestStreamPan(idleHandle, position: 0, duration: 300, delay: 0)
        XCTAssertEqual(idleControls.soundChannels[idleHandle]?.panControlIsInvariant, false)
        var diagnosticStreamTemplate = Data(repeating: 0, count: 131)
        for (index, value) in playerWords510To524.enumerated() {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) {
                diagnosticStreamTemplate.replaceSubrange((0x2b + index * 4)..<(0x2f + index * 4), with: $0)
            }
        }
        let diagnosticStream = diagnosticStreamTemplate.withUnsafeBytes {
            SaveStatePrefix.StreamChannel(bytes: $0, start: 0)
        }
        XCTAssertEqual(diagnosticStream.rawPlayerStateWords510To524, playerWords510To524)
        XCTAssertFalse(diagnosticStream.nativePlayerFlagsMatchFreshLoadDefaults)
        var nonDefaultAuxiliaryWords = streamTemplate
        withUnsafeBytes(of: Int32(11).littleEndian) {
            nonDefaultAuxiliaryWords.replaceSubrange(0x2b..<0x2f, with: $0)
        }
        let auxiliaryWordsStream = nonDefaultAuxiliaryWords.withUnsafeBytes {
            SaveStatePrefix.StreamChannel(bytes: $0, start: 0)
        }
        XCTAssertTrue(auxiliaryWordsStream.nativePlayerFlagsMatchFreshLoadDefaults)
        XCTAssertEqual(auxiliaryWordsStream.rawPlayerStateWords510To524[0], 11)
        XCTAssertNil(try auxiliaryWordsStream.savedVolumeDelay())
        var delayedStreamBytes = encodedStream
        for (offset, bits) in [(0x2b, Float(0.125).bitPattern), (0x2f, Float(0.5).bitPattern), (0x33, UInt32(44_100))] {
            withUnsafeBytes(of: bits.littleEndian) { delayedStreamBytes.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        let delayedStream = delayedStreamBytes.withUnsafeBytes { SaveStatePrefix.StreamChannel(bytes: $0, start: 0) }
        let delayedVolume = try XCTUnwrap(delayedStream.savedVolumeDelay())
        XCTAssertEqual(delayedVolume.target, 32)
        XCTAssertEqual(delayedVolume.duration, 500)
        XCTAssertEqual(delayedVolume.delay, 1000)
        let nativeRestoreRamp = ScriptMachine.SoundControlChange(target: delayedVolume.target,
            duration: delayedVolume.duration, delay: delayedVolume.delay, token: UUID(), savedVolumeRampTarget: 192)
        XCTAssertEqual(nativeRestoreRamp.sample(initial: 0, target: 0.125, elapsedMilliseconds: 500).value, 0.1875)
        XCTAssertEqual(nativeRestoreRamp.sample(initial: 0, target: 0.125, elapsedMilliseconds: 1250).value, 0.25)
        XCTAssertTrue(nativeRestoreRamp.sample(initial: 0, target: 0.125, elapsedMilliseconds: 1500).completed)
        let panTargetBits = Float(-0.5).bitPattern
        let panDurationBits = Float(0.65).bitPattern
        for (offset, bits) in [(0x37, panTargetBits), (0x3b, panDurationBits), (0x3f, UInt32(24_255))] {
            withUnsafeBytes(of: bits.littleEndian) { delayedStreamBytes.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        let coupledPan = delayedStreamBytes.withUnsafeBytes { SaveStatePrefix.StreamChannel(bytes: $0, start: 0) }
        XCTAssertEqual(try coupledPan.savedVolumeDelay()?.target, 32)
        XCTAssertEqual(coupledPan.savedPanDelay?.targetBits, Int32(bitPattern: panTargetBits))
        XCTAssertEqual(coupledPan.savedPanDelay?.durationBits, Int32(bitPattern: panDurationBits))
        XCTAssertEqual(coupledPan.savedPanDelay?.delay, 550)
        var stoppedStreamBytes = delayedStreamBytes
        stoppedStreamBytes[0x10] = 1
        let stoppedStream = stoppedStreamBytes.withUnsafeBytes {
            SaveStatePrefix.StreamChannel(bytes: $0, start: 0)
        }
        XCTAssertNil(stoppedStream.resumeRepeatCount)
        XCTAssertEqual(try stoppedStream.savedVolumeDelay()?.target, 32)
        XCTAssertEqual(try stoppedStream.savedVolumeDelay()?.delay, 1000)
        XCTAssertEqual(stoppedStream.savedPanDelay?.delay, 550)
        delayedStreamBytes.replaceSubrange(0x33..<0x37, with: repeatElement(UInt8(0), count: 4))
        let closedGate = delayedStreamBytes.withUnsafeBytes { SaveStatePrefix.StreamChannel(bytes: $0, start: 0) }
        XCTAssertNil(try closedGate.savedVolumeDelay())
        XCTAssertNil(closedGate.savedPanDelay)
        var activeVolumeTransition = streamTemplate
        withUnsafeBytes(of: Int32(125).littleEndian) {
            activeVolumeTransition.replaceSubrange(0x08..<0x0c, with: $0)
        }
        let volumeTransition = activeVolumeTransition.withUnsafeBytes {
            SaveStatePrefix.StreamChannel(bytes: $0, start: 0)
        }
        XCTAssertEqual(volumeTransition.rawVolumeControlArgumentAt08, 125)
        XCTAssertTrue(volumeTransition.nativePlayerFlagsMatchFreshLoadDefaults)
        var activePanTransition = streamTemplate
        withUnsafeBytes(of: Int32(250).littleEndian) {
            activePanTransition.replaceSubrange(0x21..<0x25, with: $0)
        }
        let panTransition = activePanTransition.withUnsafeBytes {
            SaveStatePrefix.StreamChannel(bytes: $0, start: 0)
        }
        XCTAssertEqual(panTransition.rawPanControlArgumentAt21, 250)
        XCTAssertTrue(panTransition.nativePlayerFlagsMatchFreshLoadDefaults)
        var nonDefaultFlags = streamTemplate
        nonDefaultFlags[0x25] = 0
        let flagsTransition = nonDefaultFlags.withUnsafeBytes {
            SaveStatePrefix.StreamChannel(bytes: $0, start: 0)
        }
        XCTAssertFalse(flagsTransition.nativePlayerFlagsMatchFreshLoadDefaults)
        var invalidFlags = streamTemplate
        invalidFlags[0x25] = 2
        XCTAssertThrowsError(try SaveStatePrefix.StreamChannel.replacingPlayback(in: invalidFlags,
            milliseconds: 1250, repeats: -1, volume: 192, pan: -48))
        XCTAssertEqual(Float(bitPattern: stream.rawSeekBits), 1.25)
        XCTAssertEqual(stream.resumeRepeatCount, -1)
        XCTAssertEqual(stream.resumeVolume, 192)
        XCTAssertEqual(stream.resumePan, -48)
        let fractional = try SaveStatePrefix.StreamChannel.replacingPlayback(in: streamTemplate,
            milliseconds: 1001, repeats: -1, volume: 192, pan: -48)
        let fractionalStream = fractional.withUnsafeBytes { SaveStatePrefix.StreamChannel(bytes: $0, start: 0) }
        XCTAssertTrue(fractionalStream.matchesEncodedMilliseconds(1001))
        XCTAssertFalse(fractionalStream.matchesEncodedMilliseconds(1000))
        XCTAssertEqual(fractionalStream.resumeSeekSeconds, Double(Float(bitPattern: fractionalStream.rawSeekBits)))
        let readerBytes = try SaveReaderCursor.encodeRecord(relativeLine: 0, utf16Position: 0,
            replaceEnableByte: 0, opaqueFields: Data(repeating: 0, count: 64), lineBuffer: "",
            scriptPath: "test.s", label: "Start", textPrefix: "", emptyLineText: "")
        var streamState = try SaveReaderCursor.encodeThread(routines: [], reader: readerBytes)
        let reader = try SaveReaderCursor(threadState: streamState)
        streamState += Data(repeating: 0, count: 4 + 1 + 76 + 256 * 24)
        streamState += Data("dsnd\0\0\0\0".utf8) + Data(repeating: 0, count: 4)
        streamState += Data("ssnd\0\0\0\0".utf8) + Data([32, 0, 0, 0])
        for index in 0..<32 {
            var record = streamTemplate
            if index > 0 { record[0x10] = 0 }
            streamState += record
            let name = index == 0 ? "a.ogg" : ""
            withUnsafeBytes(of: Int16(name.utf16.count).littleEndian) {
                streamState.append(contentsOf: $0)
            }
            streamState += Data(name.utf16.flatMap { [UInt8($0), 0] })
            streamState += Data([0, 0])
        }
        let sound = ScriptModuleReference(logicalPath: "a.ogg", sourceFile: "assets/a.ogg", sourceSHA256: Data([1]).sha256Hex)
        let catalog = try ScriptModuleCatalog(entries: [sound])
        let prefix = try SaveStatePrefix(state: streamState, after: reader)
        XCTAssertTrue(prefix.streamPlayerFlagsMatchFreshLoadDefaults)
        XCTAssertEqual(prefix.savedStreamNameCandidates(in: streamState)[0], "a.ogg")
        XCTAssertEqual(prefix.savedStreamFilterCandidates(in: streamState)[0], "")
        var changedStreamName = streamState
        let nameReference = try XCTUnwrap(prefix.ssndReferences.first?.strings.first)
        changedStreamName[changedStreamName.startIndex + nameReference.decodedOffset] ^= 1
        XCTAssertNil(prefix.savedStreamNameCandidates(in: changedStreamName)[0])
        var resumedStorage = ScriptStorage()
        resumedStorage.unknownStreamFieldsOnRestore = true
        let firstStreamName = prefix.savedStreamNameCandidates(in: streamState).filter { $0.key == 0 }
        XCTAssertEqual(resumedStorage.stageSavedStreamNames(firstStreamName), 1)
        guard case .object(let resumedChannel) = try resumedStorage.readIndexed("snd", 0),
              case .object(let absentChannel) = try resumedStorage.readIndexed("snd", 1) else {
            return XCTFail("Expected saved stream handles")
        }
        XCTAssertEqual(resumedStorage.soundChannels[resumedChannel]?.filterRequestKnown, false)
        resumedStorage.ensureStreamChannel(absentChannel)
        XCTAssertEqual(resumedStorage.soundChannels[absentChannel]?.requestedSourceNameKnown, false)
        XCTAssertEqual(resumedStorage.soundChannels[absentChannel]?.filterRequestKnown, false)
        XCTAssertEqual(resumedStorage.stageSavedStreamFilters([0: "saved-filter"]), 1)
        let querySource = Data("\\gvar,str,Name,Filter\n\\scp,snd[0]\n\\?l\n\\cal,Name=ResultStr[0]\n\\?fo\n\\cal,Filter=ResultStr[0]\n\\wait,1\n".utf8)
        let queryProgram = try ScriptProgram(ScriptDocument(data: querySource, relativePath: "saved-name-query.s"))
        let queryIndex = try XCTUnwrap(queryProgram.document.records.firstIndex { $0.kind == .command })
        var queryMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: queryProgram,
            index: queryIndex, storage: resumedStorage, repository: nil, wait: nil, maximumSteps: 100,
            retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
            imageExtendedValues: nil, imageMotionNames: nil))
        try queryMachine.run()
        XCTAssertEqual(queryMachine.phase, .waiting)
        XCTAssertEqual(try queryMachine.value(named: "Name"), .string("a.ogg"))
        XCTAssertEqual(try queryMachine.value(named: "Filter"), .string("saved-filter"))
        var liveAudio = ScriptStorage()
        guard case .object(let liveChannel) = try liveAudio.readIndexed("snd", 0) else {
            return XCTFail("Expected stream channel zero")
        }
        XCTAssertEqual(ScriptMachine.streamSaveChannelIndex(liveChannel), 0)
        liveAudio.soundChannels[liveChannel] = .init(playing: true, loopRequest: -1,
            panRequest: (-48, 0, 0), volume: 192, resource: sound.wholeFileLocation(byteLength: 1),
            requestedSourceName: "a.ogg")
        let rewritten = try prefix.replacingStreamPlayback(in: streamState, channel: 0,
            source: sound.wholeFileLocation(byteLength: 1), catalog: catalog,
            milliseconds: 1250, repeats: -1, volume: 192, pan: -48)
        XCTAssertEqual(try prefix.replacingLiveStreamPlayback(in: streamState, channel: 0, storage: liveAudio,
            catalog: catalog, milliseconds: 1250), rewritten)
        let normalized = try prefix.replacingLiveStreams(in: streamState, storage: liveAudio,
            catalog: catalog, positions: [0: 1250])
        var typedAudio = liveAudio
        typedAudio.soundChannels[liveChannel]?.volumeType = 7
        typedAudio.soundChannels[liveChannel]?.appliedVolumeType = 2
        let typedBank = try prefix.replacingLiveStreams(in: streamState, storage: typedAudio,
            catalog: catalog, positions: [0: 1250], channelCount: 32)
        XCTAssertEqual(try SaveStatePrefix(state: typedBank, after: reader).ssndReferences[0]
            .streamChannel?.rawVolumeControlArgumentAt08, 0)
        let typedPrefix = try SaveStatePrefix(state: typedBank, after: reader)
        XCTAssertEqual(typedPrefix.ssndReferences[0].streamChannel?.rawVolumeType, 7)
        var idleAudio = liveAudio
        idleAudio.soundChannels[liveChannel]?.playing = false
        idleAudio.soundChannels[liveChannel]?.volume = 128
        idleAudio.soundChannels[liveChannel]?.volumeDuration = 0
        idleAudio.soundChannels[liveChannel]?.volumeDelay = 0
        idleAudio.soundChannels[liveChannel]?.volumeChangePending = true
        idleAudio.requestStreamPan(liveChannel, position: -32, duration: 0, delay: 0)
        let idleBank = try prefix.replacingLiveStreams(in: streamState, storage: idleAudio,
            catalog: catalog, positions: [:], channelCount: 32)
        let savedIdle = try XCTUnwrap(SaveStatePrefix(state: idleBank, after: reader)
            .ssndReferences[0].streamChannel)
        XCTAssertEqual(savedIdle.rawMode, 1)
        XCTAssertEqual(savedIdle.resumeVolume, 128)
        XCTAssertEqual(savedIdle.resumePan, -32)
        var stoppedAudio = liveAudio
        stoppedAudio.soundChannels[liveChannel]?.playing = false
        stoppedAudio.soundChannels[liveChannel]?.stoppedStreamVolumeBaseline = 192
        stoppedAudio.soundChannels[liveChannel]?.stoppedStreamVolumeDelayFrames = 22_050
        stoppedAudio.soundChannels[liveChannel]?.volume = 32
        stoppedAudio.soundChannels[liveChannel]?.volumeDuration = 0
        stoppedAudio.soundChannels[liveChannel]?.volumeDelay = 500
        stoppedAudio.soundChannels[liveChannel]?.volumeChangePending = true
        stoppedAudio.requestStreamPan(liveChannel, position: -48, duration: 0, delay: 0)
        stoppedAudio.requestStreamPan(liveChannel, position: -32, duration: 0, delay: 500)
        let stoppedBank = try prefix.replacingLiveStreams(in: streamState, storage: stoppedAudio,
            catalog: catalog, positions: [:], channelCount: 32)
        let savedStopped = try XCTUnwrap(SaveStatePrefix(state: stoppedBank, after: reader)
            .ssndReferences[0].streamChannel)
        XCTAssertEqual(savedStopped.rawMode, 1)
        XCTAssertEqual(savedStopped.resumeVolume, 192)
        XCTAssertEqual(savedStopped.resumePan, -48)
        XCTAssertEqual(savedStopped.rawPlayerStateWords510To524[2], 22_050)
        XCTAssertEqual(savedStopped.rawPlayerStateWords510To524[5], 22_050)
        XCTAssertEqual(try savedStopped.savedVolumeDelay()?.target, 32)
        XCTAssertEqual(savedStopped.savedPanDelay?.targetBits, Int32(bitPattern: Float(-0.125).bitPattern))
        XCTAssertEqual(savedStopped.savedPanDelay?.delay, 500)
        let playSource = Data(("""
        \\scp,snd[0]
        \\v,192,0
        \\pan,-48,0
        \\v,32,0,500
        \\pan,-32,0,500
        \\p2,0
        \\wait,1
        """ + "\n").utf8)
        let playProgram = try ScriptProgram(ScriptDocument(data: playSource, relativePath: "stopped-stream.s"))
        let playIndex = try XCTUnwrap(playProgram.document.records.firstIndex { $0.kind == .command })
        var playMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: playProgram,
            index: playIndex, storage: stoppedAudio, repository: nil, wait: nil, maximumSteps: 100,
            retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
            imageExtendedValues: nil, imageMotionNames: nil))
        XCTAssertTrue(playMachine.takeSoundVolumeChanges().isEmpty)
        XCTAssertTrue(playMachine.takeSoundPanChanges().isEmpty)
        try playMachine.run()
        XCTAssertEqual(playMachine.phase, .waitingForMedia)
        XCTAssertEqual(playMachine.soundPlaybackInitialVolume, 192)
        XCTAssertEqual(playMachine.immediateSoundPans[liveChannel], -48)
        let startVolume = try XCTUnwrap(playMachine.takeSoundVolumeChanges()[liveChannel])
        let startPan = try XCTUnwrap(playMachine.takeSoundPanChanges()[liveChannel])
        XCTAssertEqual(startVolume.target, 32)
        XCTAssertEqual(startVolume.delay, 500)
        XCTAssertEqual(startPan.target, 32)
        XCTAssertEqual(startPan.delay, 500)
        stoppedAudio.soundChannels[liveChannel]?.savedPanBaseline = nil
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: stoppedAudio,
            catalog: catalog, positions: [:], channelCount: 32)) { error in
            XCTAssertTrue(String(describing: error).contains("saved_stream_live_control_outside_profile"))
        }
        var restoredTypes = ScriptStorage()
        try restoredTypes.stageSavedStreamVolumeTypes([0: 7, 1: 3])
        guard case .object(let typeHandle) = try restoredTypes.readIndexed("snd", 0) else {
            return XCTFail("Expected stream channel zero")
        }
        XCTAssertEqual(restoredTypes.soundChannels[typeHandle]?.volumeType, 7)
        XCTAssertEqual(restoredTypes.soundChannels[typeHandle]?.appliedVolumeType, 7)
        restoredTypes.configVoiceValues[0] = 23
        restoredTypes.configVoiceValues[7] = 137
        XCTAssertEqual(try restoredTypes.soundCategoryGain(XCTUnwrap(restoredTypes.soundChannels[typeHandle])), 137)
        XCTAssertThrowsError(try restoredTypes.stageSavedStreamVolumeTypes([0: 32]))
        XCTAssertEqual(restoredTypes.soundChannels[typeHandle]?.volumeType, 7)
        let filterReference = try XCTUnwrap(prefix.ssndReferences.first?.strings.last)
        var staleFilterDonor = streamState
        let oldFilter = "old-filter"
        var oldFilterField = Data([UInt8(oldFilter.utf16.count), 0])
        oldFilterField.append(oldFilter.data(using: .utf16LittleEndian)!)
        staleFilterDonor.replaceSubrange((filterReference.decodedOffset - 2)..<(filterReference.decodedOffset + filterReference.length), with: oldFilterField)
        let staleFilterPrefix = try SaveStatePrefix(state: staleFilterDonor, after: reader)
        XCTAssertEqual(staleFilterPrefix.savedStreamFilterCandidates(in: staleFilterDonor)[0], oldFilter)
        let clearedFilter = try staleFilterPrefix.replacingLiveStreams(in: staleFilterDonor, storage: liveAudio,
            catalog: catalog, positions: [0: 1250])
        let clearedFilterPrefix = try SaveStatePrefix(state: clearedFilter, after: reader)
        XCTAssertEqual(clearedFilterPrefix.savedStreamFilterCandidates(in: clearedFilter)[0], "")
        XCTAssertEqual(clearedFilter.count, streamState.count)
        var unhandledFilter = liveAudio
        unhandledFilter.soundChannels[liveChannel]?.filterRequest = "active-filter"
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: unhandledFilter,
            catalog: catalog, positions: [0: 1250])) { error in
            XCTAssertTrue(String(describing: error).contains("saved_stream_filter_application_unverified"))
        }
        var differentlySpelled = liveAudio
        differentlySpelled.soundChannels[liveChannel]?.requestedSourceName = "A.OGG"
        let renamed = try prefix.replacingLiveStreams(in: streamState, storage: differentlySpelled,
            catalog: catalog, positions: [0: 1250])
        let renamedPrefix = try SaveStatePrefix(state: renamed, after: reader)
        XCTAssertEqual(try renamedPrefix.ssndReferences[0].strings[0].utf16Text(in: renamed), "A.OGG")
        var unknownName = liveAudio
        unknownName.soundChannels[liveChannel]?.requestedSourceNameKnown = false
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: unknownName,
            catalog: catalog, positions: [0: 1250]))
        var unobservedRepeats = liveAudio
        unobservedRepeats.soundChannels[liveChannel]?.loopRequest = 2
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: unobservedRepeats,
            catalog: catalog, positions: [0: 1250])) { error in
            XCTAssertTrue(String(describing: error).contains("saved_stream_repeat_count_unobserved"))
        }
        let finiteCheckpoint = try XCTUnwrap(ScriptMachine.SavedFiniteRepeatSample(
            playbackStep: 17, requested: 2, remaining: 1, positionSeconds: 0.25))
        unobservedRepeats.soundChannels[liveChannel]?.playbackStartStep = 16
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: unobservedRepeats,
            catalog: catalog, positions: [0: 1250], streamRepeats: [0: finiteCheckpoint], channelCount: 32))
        unobservedRepeats.soundChannels[liveChannel]?.playbackStartStep = 17
        let finiteBank = try prefix.replacingLiveStreams(in: streamState, storage: unobservedRepeats,
            catalog: catalog, positions: [0: 1250], streamRepeats: [0: finiteCheckpoint], channelCount: 32)
        let finiteRecord = try XCTUnwrap(SaveStatePrefix(state: finiteBank, after: reader).ssndReferences[0].streamChannel)
        XCTAssertEqual(finiteRecord.rawMode, 2)
        XCTAssertEqual(finiteRecord.resumeRepeatCount, 1)
        XCTAssertEqual(finiteRecord.resumeSeekSeconds, 0.25)
        var immediateOutstanding = liveAudio
        let immediateToken = UUID()
        immediateOutstanding.soundChannels[liveChannel]?.volumeControlToken = immediateToken
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: immediateOutstanding,
            catalog: catalog, positions: [0: 1250]))
        XCTAssertTrue(immediateOutstanding.acknowledgeSoundControl(channel: liveChannel, token: immediateToken, volume: true))
        XCTAssertNoThrow(try prefix.replacingLiveStreams(in: streamState, storage: immediateOutstanding,
            catalog: catalog, positions: [0: 1250]))
        var dispatchedFade = liveAudio
        dispatchedFade.soundChannels[liveChannel]?.volumeDuration = 500
        dispatchedFade.soundChannels[liveChannel]?.volumeLastDuration = 500
        dispatchedFade.soundChannels[liveChannel]?.volumeChangePending = false
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: dispatchedFade,
            catalog: catalog, positions: [0: 1250]))
        let volumeToken = UUID()
        dispatchedFade.soundChannels[liveChannel]?.volumeControlToken = volumeToken
        dispatchedFade.soundChannels[liveChannel]?.playbackStartStep = 42
        let originalPlaybackStep = dispatchedFade.soundChannels[liveChannel]?.playbackStartStep
        dispatchedFade.soundChannels[liveChannel]?.volumeControlPlaybackStep = originalPlaybackStep
        let activeVolumeBank = try prefix.replacingLiveStreams(in: streamState, storage: dispatchedFade,
            catalog: catalog, positions: [0: 1250], channelCount: 32)
        let activeVolume = try XCTUnwrap(SaveStatePrefix(state: activeVolumeBank, after: reader)
            .ssndReferences[0].streamChannel)
        XCTAssertEqual(activeVolume.resumeVolume, 192)
        XCTAssertEqual(activeVolume.rawVolumeControlArgumentAt08, 500)
        XCTAssertEqual(activeVolume.rawPlayerStateWords510To524[2], 0)
        dispatchedFade.soundChannels[liveChannel]?.volumeControlPlaybackStep = 41
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: dispatchedFade,
            catalog: catalog, positions: [0: 1250], channelCount: 32))
        dispatchedFade.soundChannels[liveChannel]?.volumeControlPlaybackStep = originalPlaybackStep
        dispatchedFade.soundChannels[liveChannel]?.volumeDelay = 1
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: dispatchedFade,
            catalog: catalog, positions: [0: 1250], channelCount: 32))
        dispatchedFade.soundChannels[liveChannel]?.volumeDelay = 1000
        let delayRequest = ScriptMachine.SoundControlChange(target: 192, duration: 500, delay: 1000, token: volumeToken)
        let delaySample = try XCTUnwrap(ScriptMachine.SavedDelayedVolumeSample(playbackStep: 42,
            change: delayRequest, elapsedMilliseconds: 250, baselineGain: 0.25, started: false))
        let delayedBank = try prefix.replacingLiveStreams(in: streamState, storage: dispatchedFade,
            catalog: catalog, positions: [0: 1250], streamVolumes: [0: delaySample], channelCount: 32)
        let delayedRecord = try XCTUnwrap(SaveStatePrefix(state: delayedBank, after: reader).ssndReferences[0].streamChannel)
        XCTAssertEqual(delayedRecord.resumeVolume, 64)
        XCTAssertEqual(try delayedRecord.savedVolumeDelay()?.target, 192)
        XCTAssertEqual(try delayedRecord.savedVolumeDelay()?.delay, 750)
        var coupledFade = dispatchedFade
        let delayedPanToken = UUID()
        coupledFade.soundChannels[liveChannel]?.panControlToken = delayedPanToken
        coupledFade.soundChannels[liveChannel]?.panControlPlaybackStep = 42
        coupledFade.soundChannels[liveChannel]?.panRequest = (192, 500, 500)
        coupledFade.soundChannels[liveChannel]?.savedPanDelayOperands =
            (Int32(bitPattern: panTargetBits), Int32(bitPattern: panDurationBits))
        let panDelaySample = try XCTUnwrap(ScriptMachine.SavedStreamPanSample(playbackStep: 42,
            controlToken: delayedPanToken, normalizedPan: -0.25, delay: 500, elapsedMilliseconds: 250))
        let coupledBank = try prefix.replacingLiveStreams(in: streamState, storage: coupledFade,
            catalog: catalog, positions: [0: 1250], streamPans: [0: panDelaySample],
            streamVolumes: [0: delaySample], channelCount: 32)
        let coupledRecord = try XCTUnwrap(SaveStatePrefix(state: coupledBank, after: reader)
            .ssndReferences[0].streamChannel)
        XCTAssertEqual(coupledRecord.resumePan, -64)
        XCTAssertEqual(coupledRecord.rawPlayerStateWords510To524[5], 11_025)
        XCTAssertEqual(coupledRecord.savedPanDelay?.targetBits, Int32(bitPattern: panTargetBits))
        XCTAssertEqual(coupledRecord.savedPanDelay?.durationBits, Int32(bitPattern: panDurationBits))
        XCTAssertEqual(coupledRecord.savedPanDelay?.delay, 250)
        let expiredPanSample = try XCTUnwrap(ScriptMachine.SavedStreamPanSample(playbackStep: 42,
            controlToken: delayedPanToken, normalizedPan: 0.5, delay: 500, elapsedMilliseconds: 600, started: true))
        let expiredBank = try prefix.replacingLiveStreams(in: streamState, storage: coupledFade,
            catalog: catalog, positions: [0: 1250], streamPans: [0: expiredPanSample],
            streamVolumes: [0: delaySample], channelCount: 32)
        let expiredRecord = try XCTUnwrap(SaveStatePrefix(state: expiredBank, after: reader)
            .ssndReferences[0].streamChannel)
        XCTAssertEqual(expiredRecord.resumePan, 128)
        XCTAssertNil(expiredRecord.savedPanDelay)
        dispatchedFade.soundChannels[liveChannel]?.volumeDelay = 0
        XCTAssertFalse(dispatchedFade.acknowledgeSoundControl(channel: liveChannel, token: UUID(), volume: true))
        XCTAssertTrue(dispatchedFade.acknowledgeSoundControl(channel: liveChannel, token: volumeToken, volume: true))
        XCTAssertFalse(dispatchedFade.acknowledgeSoundControl(channel: liveChannel, token: volumeToken, volume: true))
        XCTAssertNoThrow(try prefix.replacingLiveStreams(in: streamState, storage: dispatchedFade,
            catalog: catalog, positions: [0: 1250]))
        XCTAssertEqual(dispatchedFade.soundChannels[liveChannel]?.volumeLastDuration, 500)
        let completedBank = try prefix.replacingLiveStreams(in: streamState, storage: dispatchedFade,
            catalog: catalog, positions: [0: 1250], channelCount: 32)
        XCTAssertEqual(try SaveStatePrefix(state: completedBank, after: reader).ssndReferences[0]
            .streamChannel?.rawVolumeControlArgumentAt08, 500)
        var completedFade = liveAudio
        completedFade.soundChannels[liveChannel]?.playing = false
        completedFade.soundChannels[liveChannel]?.playbackStartStep = 42
        completedFade.soundChannels[liveChannel]?.naturalCompletionStep = 42
        completedFade.soundChannels[liveChannel]?.volumeControlPlaybackStep = 42
        completedFade.soundChannels[liveChannel]?.volumeControlToken = UUID()
        completedFade.soundChannels[liveChannel]?.volumeDuration = 2000
        completedFade.soundChannels[liveChannel]?.volumeDelay = 0
        XCTAssertNoThrow(try prefix.replacingLiveStreams(in: streamState, storage: completedFade,
            catalog: catalog, positions: [:], channelCount: 32))
        completedFade.soundChannels[liveChannel]?.volumeDelay = 1
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: completedFade,
            catalog: catalog, positions: [:], channelCount: 32))
        completedFade.soundChannels[liveChannel]?.volumeDelay = 0
        completedFade.soundChannels[liveChannel]?.naturalCompletionStep = 41
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: completedFade,
            catalog: catalog, positions: [:], channelCount: 32))
        var pendingIdle = liveAudio
        pendingIdle.soundChannels[liveChannel]?.playing = false
        pendingIdle.soundChannels[liveChannel]?.volumeChangePending = true
        pendingIdle.soundChannels[liveChannel]?.volumeDuration = 50
        pendingIdle.soundChannels[liveChannel]?.volumeDelay = 0
        XCTAssertNoThrow(try prefix.replacingLiveStreams(in: streamState, storage: pendingIdle,
            catalog: catalog, positions: [:], channelCount: 32))
        pendingIdle.soundChannels[liveChannel]?.volumeDelay = 1
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: pendingIdle,
            catalog: catalog, positions: [:], channelCount: 32))
        pendingIdle.soundChannels[liveChannel]?.volumeDelay = 0
        pendingIdle.soundChannels[liveChannel]?.playing = true
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: pendingIdle,
            catalog: catalog, positions: [0: 1250], channelCount: 32))
        var invariantPanAudio = liveAudio
        invariantPanAudio.soundChannels[liveChannel]?.playbackStartStep = 42
        invariantPanAudio.requestStreamPan(liveChannel, position: -48, duration: 300, delay: 0)
        XCTAssertEqual(invariantPanAudio.soundChannels[liveChannel]?.panControlIsInvariant, true)
        invariantPanAudio.soundChannels[liveChannel]?.panChangePending = false
        invariantPanAudio.soundChannels[liveChannel]?.panControlToken = UUID()
        invariantPanAudio.soundChannels[liveChannel]?.panControlPlaybackStep = 42
        let invariantBank = try prefix.replacingLiveStreams(in: streamState, storage: invariantPanAudio,
            catalog: catalog, positions: [0: 1250], channelCount: 32)
        let invariantStream = try XCTUnwrap(SaveStatePrefix(state: invariantBank, after: reader)
            .ssndReferences[0].streamChannel)
        XCTAssertEqual(invariantStream.resumePan, -48)
        XCTAssertEqual(invariantStream.rawPanControlArgumentAt21, 300)
        XCTAssertEqual(invariantStream.rawPlayerStateWords510To524[5], 0)
        var repeatedPanAudio = invariantPanAudio
        repeatedPanAudio.requestStreamPan(liveChannel, position: -48, duration: 400, delay: 0)
        XCTAssertEqual(repeatedPanAudio.soundChannels[liveChannel]?.panControlIsInvariant, true)
        repeatedPanAudio.soundChannels[liveChannel]?.panChangePending = false
        repeatedPanAudio.soundChannels[liveChannel]?.panControlToken = UUID()
        repeatedPanAudio.soundChannels[liveChannel]?.panControlPlaybackStep = 42
        let repeatedBank = try prefix.replacingLiveStreams(in: streamState, storage: repeatedPanAudio,
            catalog: catalog, positions: [0: 1250], channelCount: 32)
        XCTAssertEqual(try SaveStatePrefix(state: repeatedBank, after: reader).ssndReferences[0]
            .streamChannel?.rawPanControlArgumentAt21, 400)
        var replacedPlayback = invariantPanAudio
        replacedPlayback.soundChannels[liveChannel]?.playbackStartStep = 43
        replacedPlayback.requestStreamPan(liveChannel, position: -48, duration: 400, delay: 0)
        XCTAssertEqual(replacedPlayback.soundChannels[liveChannel]?.panControlIsInvariant, false)
        var movingPanAudio = liveAudio
        movingPanAudio.soundChannels[liveChannel]?.playbackStartStep = 42
        movingPanAudio.requestStreamPan(liveChannel, position: 128, duration: 300, delay: 0)
        XCTAssertEqual(movingPanAudio.soundChannels[liveChannel]?.panControlIsInvariant, false)
        movingPanAudio.soundChannels[liveChannel]?.panChangePending = false
        movingPanAudio.soundChannels[liveChannel]?.panControlToken = UUID()
        movingPanAudio.soundChannels[liveChannel]?.panControlPlaybackStep = 42
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: movingPanAudio,
            catalog: catalog, positions: [0: 1250], channelCount: 32))
        let movingPanToken = try XCTUnwrap(movingPanAudio.soundChannels[liveChannel]?.panControlToken)
        let sample = try XCTUnwrap(ScriptMachine.SavedStreamPanSample(
            playbackStep: 42, controlToken: movingPanToken, normalizedPan: -0.125))
        let movingBank = try prefix.replacingLiveStreams(in: streamState, storage: movingPanAudio,
            catalog: catalog, positions: [0: 1250], streamPans: [0: sample], channelCount: 32)
        let movingStream = try XCTUnwrap(SaveStatePrefix(state: movingBank, after: reader).ssndReferences[0].streamChannel)
        XCTAssertEqual(movingStream.resumePan, -32)
        XCTAssertEqual(movingStream.rawPanControlArgumentAt21, 300)
        XCTAssertEqual(movingStream.rawPlayerStateWords510To524[5], 0)
        movingPanAudio.soundChannels[liveChannel]?.panControlToken = UUID()
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: movingPanAudio,
            catalog: catalog, positions: [0: 1250], streamPans: [0: sample], channelCount: 32))
        invariantPanAudio.soundChannels[liveChannel]?.panControlPlaybackStep = 41
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: invariantPanAudio,
            catalog: catalog, positions: [0: 1250], channelCount: 32))
        var dispatchedPan = liveAudio
        dispatchedPan.soundChannels[liveChannel]?.panRequest = (0, 300, 500)
        dispatchedPan.soundChannels[liveChannel]?.panLastDuration = 300
        dispatchedPan.soundChannels[liveChannel]?.panChangePending = false
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: dispatchedPan,
            catalog: catalog, positions: [0: 1250]))
        let panToken = UUID()
        dispatchedPan.soundChannels[liveChannel]?.panControlToken = panToken
        dispatchedPan.soundChannels[liveChannel]?.panControlPlaybackStep = 1
        dispatchedPan.soundChannels[liveChannel]?.playbackStartStep = 2
        XCTAssertFalse(dispatchedPan.acknowledgeSoundControl(channel: liveChannel, token: panToken, volume: false))
        dispatchedPan.soundChannels[liveChannel]?.panControlPlaybackStep = 2
        XCTAssertTrue(dispatchedPan.acknowledgeSoundControl(channel: liveChannel, token: panToken, volume: false))
        XCTAssertNoThrow(try prefix.replacingLiveStreams(in: streamState, storage: dispatchedPan,
            catalog: catalog, positions: [0: 1250]))
        let completedPanBank = try prefix.replacingLiveStreams(in: streamState, storage: dispatchedPan,
            catalog: catalog, positions: [0: 1250], channelCount: 32)
        XCTAssertEqual(try SaveStatePrefix(state: completedPanBank, after: reader).ssndReferences[0]
            .streamChannel?.rawPanControlArgumentAt21, 300)
        var delayedDonor = streamState
        let recordStart = try XCTUnwrap(prefix.ssndReferences.first).record.decodedOffset
        delayedDonor[recordStart + 0x33] = 1
        delayedDonor[recordStart + 0x3f] = 1
        let delayedPrefix = try SaveStatePrefix(state: delayedDonor, after: reader)
        let cleared = try delayedPrefix.replacingLiveStreams(in: delayedDonor, storage: liveAudio,
            catalog: catalog, positions: [0: 1250])
        XCTAssertEqual(Array(cleared[(recordStart + 0x33)..<(recordStart + 0x37)]), [0, 0, 0, 0])
        XCTAssertEqual(Array(cleared[(recordStart + 0x3f)..<(recordStart + 0x43)]), [0, 0, 0, 0])
        XCTAssertEqual(try SaveStatePrefix(state: normalized, after: reader).ssndReferences.first?.streamChannel?.rawMode, 3)
        let disabledDonor = try prefix.replacingLiveStreams(in: streamState, storage: ScriptStorage(), catalog: catalog, positions: [:])
        let disabledPrefix = try SaveStatePrefix(state: disabledDonor, after: reader)
        XCTAssertEqual(try disabledPrefix.ssndReferences[0].strings[0].utf16Text(in: disabledDonor), "")
        XCTAssertEqual(disabledPrefix.nextDecodedOffset, prefix.nextDecodedOffset - 10)
        XCTAssertEqual(try SaveStatePrefix(state: disabledDonor, after: reader).ssndReferences.first?.streamChannel?.rawMode, 0)
        var directPlaying = ScriptStorage()
        directPlaying.soundChannels[UInt64.max - 2048] = .init(playing: true)
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: directPlaying, catalog: catalog, positions: [:])) {
            XCTAssertEqual(String(describing: $0), "saved_direct_sound_live_state_unsupported: count=1")
        }
        XCTAssertThrowsError(try prefix.replacingLiveDirectBank(in: streamState, storage: directPlaying, catalog: catalog))
        let dsnd = ScriptStorage.directSoundHandle(0)
        let effect = sound.wholeFileLocation(byteLength: 1)
        directPlaying.directSoundChannels[dsnd] = .init(resource: effect, resourceName: "a.ogg", volume: 180, volumeType: 7)
        directPlaying.soundChannels[dsnd] = .init(playing: true, playbackStartStep: 17, loopRequest: 0, resource: effect)
        for (loops, mode): (Int32?, UInt8) in [(0, 2), (-1, 3), (nil, 1)] {
            directPlaying.soundChannels[dsnd]?.playing = loops != nil
            directPlaying.soundChannels[dsnd]?.loopRequest = loops
            let directState = try prefix.replacingLiveDirectBank(in: streamState, storage: directPlaying, catalog: catalog)
            let directPrefix = try SaveStatePrefix(state: directState, after: reader)
            XCTAssertEqual(directPrefix.dsndCount, 16)
            XCTAssertEqual(directPrefix.ssndCount, prefix.ssndCount)
            XCTAssertEqual(directPrefix.savedDirectNameCandidates(in: directState), [0: "a.ogg"])
            XCTAssertEqual(directPrefix.dsndReferences[0].directChannel?.rawMode, mode)
            XCTAssertEqual(directPrefix.dsndReferences[0].directChannel?.volumeInput, 180)
            XCTAssertEqual(directPrefix.dsndReferences[0].directChannel?.rawValueAt09, 7)
        }
        var unknownMode = streamState
        unknownMode[prefix.ssndReferences[0].record.decodedOffset + 0x10] = 4
        let unknownPrefix = try SaveStatePrefix(state: unknownMode, after: reader)
        XCTAssertThrowsError(try unknownPrefix.replacingLiveStreams(in: unknownMode,
            storage: ScriptStorage(), catalog: catalog, positions: [:]))
        XCTAssertThrowsError(try prefix.replacingLiveStreams(in: streamState, storage: liveAudio,
            catalog: catalog, positions: [:])) {
            XCTAssertEqual(String(describing: $0),
                "saved_stream_write_position_coverage: live=[0] template=[0] supplied=[]")
        }
        let parsed = try SaveStatePrefix(state: rewritten, after: reader)
        let saved = try XCTUnwrap(parsed.ssndReferences.first)
        XCTAssertEqual(saved.streamChannel?.rawSeekBits, Float(1.25).bitPattern)
        var idleDonor = rewritten
        idleDonor[saved.record.decodedOffset + 0x10] = 1
        let idlePrefix = try SaveStatePrefix(state: idleDonor, after: reader)
        var uncataloguedDonor = idleDonor
        let uncataloguedName = "効果音/dormant.ogg"
        let nameUnits = Array(uncataloguedName.utf16)
        var encodedName = Data([UInt8(nameUnits.count & 0xff), UInt8((nameUnits.count >> 8) & 0xff)])
        for unit in nameUnits {
            encodedName.append(UInt8(unit & 0xff))
            encodedName.append(UInt8((unit >> 8) & 0xff))
        }
        let donorName = try XCTUnwrap(prefix.ssndReferences[0].strings.first)
        uncataloguedDonor.replaceSubrange((donorName.decodedOffset - 2)..<(donorName.decodedOffset + donorName.length),
            with: encodedName)
        let uncataloguedPrefix = try SaveStatePrefix(state: uncataloguedDonor, after: reader)
        var idleUncataloguedName = ScriptStorage()
        guard case .object(let idleChannel) = try idleUncataloguedName.readIndexed("snd", 0) else {
            return XCTFail("Expected an indexed idle stream")
        }
        let dormantResource = ScriptModuleReference(logicalPath: "効果音/dormant.ogg",
            sourceFile: "data5.pack/効果音/dormant.ogg", sourceSHA256: Data([7, 8, 9]).sha256Hex)
            .wholeFileLocation(byteLength: 3)
        idleUncataloguedName.soundChannels[idleChannel] = .init(resource: dormantResource,
            requestedSourceName: uncataloguedName)
        let idleNameSlot = try uncataloguedPrefix.replacingLiveStreams(in: uncataloguedDonor, storage: idleUncataloguedName,
            catalog: catalog, positions: [:])
        XCTAssertEqual(try SaveStatePrefix(state: idleNameSlot, after: reader)
            .ssndReferences[0].strings[0].utf16Text(in: idleNameSlot), uncataloguedName)
        let activated = try idlePrefix.replacingLiveStreams(in: idleDonor, storage: liveAudio,
            catalog: catalog, positions: [0: 1250])
        let activatedChannel = try XCTUnwrap(SaveStatePrefix(state: activated, after: reader).ssndReferences.first?.streamChannel)
        XCTAssertEqual(activatedChannel.rawMode, 3)
        XCTAssertEqual(activatedChannel.rawLoadOption, 7)
        XCTAssertTrue(activatedChannel.matchesEncodedMilliseconds(1250))
        XCTAssertEqual(activatedChannel.resumeRepeatCount, -1)
        var mismatchedAudio = liveAudio
        mismatchedAudio.soundChannels[liveChannel]?.resource = ScriptModuleReference(logicalPath: "a.ogg",
            sourceFile: "assets/a.ogg", sourceSHA256: Data([2]).sha256Hex).wholeFileLocation(byteLength: 1)
        XCTAssertThrowsError(try idlePrefix.replacingLiveStreams(in: idleDonor, storage: mismatchedAudio,
            catalog: catalog, positions: [0: 1250]))
        liveAudio.soundChannels[liveChannel]?.loopRequest = 0
        let finite = try idlePrefix.replacingLiveStreams(in: idleDonor, storage: liveAudio,
            catalog: catalog, positions: [0: 1250])
        XCTAssertEqual(try SaveStatePrefix(state: finite, after: reader).ssndReferences.first?.streamChannel?.rawMode, 2)
        liveAudio.soundChannels[liveChannel]?.loopRequest = -1
        let withoutDonorStream = try idlePrefix.replacingLiveStreams(in: idleDonor,
            storage: ScriptStorage(), catalog: catalog, positions: [:])
        XCTAssertEqual(try SaveStatePrefix(state: withoutDonorStream, after: reader)
            .ssndReferences.first?.streamChannel?.rawMode, 0)
        liveAudio.soundChannels[liveChannel]?.playing = false
        liveAudio.soundChannels[liveChannel]?.seekRequest = 1250
        XCTAssertEqual(try idlePrefix.replacingLiveStreams(in: idleDonor, storage: liveAudio,
            catalog: catalog, positions: [:]), idleDonor)
        liveAudio.soundChannels[liveChannel]?.seekRequest = 1251
        liveAudio.soundChannels[liveChannel]?.volume = 128
        let rewrittenIdle = try idlePrefix.replacingLiveStreams(in: idleDonor, storage: liveAudio,
            catalog: catalog, positions: [:])
        let idle = try SaveStatePrefix(state: rewrittenIdle, after: reader).ssndReferences.first?.streamChannel
        XCTAssertEqual(idle?.rawMode, 1)
        XCTAssertEqual(idle?.matchesEncodedMilliseconds(1251), true)
        XCTAssertEqual(idle?.resumeVolume, 128)
        XCTAssertEqual(try saved.strings[0].utf16Text(in: rewritten), "a.ogg")
        XCTAssertEqual(parsed.nextDecodedOffset, streamState.count)
        XCTAssertThrowsError(try prefix.replacingStreamPlayback(in: rewritten, channel: 0,
            source: sound.wholeFileLocation(byteLength: 1), catalog: catalog,
            milliseconds: 2500, repeats: -1, volume: 192, pan: -48))
        let script = Data("\\scp,snd[1]\n\\p2,0\n\\p2,0\n".utf8)
        let program = try ScriptProgram(ScriptDocument(data: script, relativePath: "sound.s"))
        let entry = try XCTUnwrap(program.document.records.firstIndex { $0.command == "scp" })
        var storage = ScriptStorage()
        guard case .object(let channel) = try storage.readIndexed("snd", 1) else {
            return XCTFail("Expected an indexed stream")
        }
        XCTAssertEqual(ScriptMachine.streamSaveChannelIndex(channel), 1)
        XCTAssertNil(ScriptMachine.streamSaveChannelIndex(1))
        let source = ScriptModuleReference(logicalPath: "owned.ogg", sourceFile: "owned.ogg",
                                           sourceSHA256: Data().sha256Hex).wholeFileLocation(byteLength: 0)
        storage.soundChannels[channel] = .init(seekRequest: 1250, resource: source)
        var seeks: [Int32?] = []
        let result = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: program, index: entry, storage: storage, decodeSound: { actualSource, seek in
                XCTAssertEqual(actualSource, source)
                seeks.append(seek)
            }))
        XCTAssertEqual(result.decodedSoundRequestCount, 2)
        XCTAssertEqual(seeks, [1250, nil])
    }

    func testSavedPreviewPreservesEarlierFrameFailure() {
        var boundary = ScriptMachine.SaveResumeBoundary(routineCount: 1, resultSnapshotCount: 0,
            controlBlockCount: 0, unresolvedResultObjectReferenceCount: 0, variableArrays: nil)
        boundary.isolatedContinuation = .init(steps: [], nextLocation: nil, stopReason: "waiting_for_script_event",
            eventFrame: .init(status: .unsupported, issue: "first_frame_incomplete"),
            advancedEventFrame: .init(status: .inferred))
        XCTAssertEqual(boundary.replaySceneDraw?.issue, "first_frame_incomplete")
    }

    func testSavedReaderResolvesOnlyExactCommandBoundary() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/owned-save-tests/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let command = "\\cal,#x=1"
        let source = Data([0xef, 0xbb, 0xbf]) + Data("@@Resume\r\n\(command)\r\n\\if,#x==1\r\n\\then\r\n\\cal,1/#x\r\n\\else\r\n\\wait,20\r\n\\end\r\n\\for,#x=0,#x<2,#x++\r\n\\cal,1\r\n\\end\r\n\\wait,10\r\n".utf8)
        try source.write(to: directory.appendingPathComponent("owned.s"))
        let caller = Data("@@Start\n\\jmp,@@Target,#JumpFile\n\\cal,1/0\n@@Callee\n\\cal,1/ParamInt[0]\n\\ret\n".utf8)
        let target = Data("@@Target\n\\cal,1\n\\sub,@@Callee,#CallFile,2\n\\cal,3\n\\clk\n".utf8)
        try caller.write(to: directory.appendingPathComponent("caller.s"))
        try target.write(to: directory.appendingPathComponent("target.s"))
        let waitingCaller = Data("@@Start\n\\sub,@@Child,\"waiting-child.s\"\n\\cal,7\n\\clk\n".utf8)
        let waitingChild = Data("@@Child\n\\scp,rep\n\\et,\"prefix\"\n\\nt,\"empty\"\n\\a,\"^name\",\"value\"\n\\scp,sys\n\\lk,0\n\\lkc,0\n\\scp,\n\\wait,120\n\\ret\n".utf8)
        let aliasSource = Data("@@Start\n\\var,obj,voice\n\\cal,voice=snd[3]\n\\wait,120\n\\cal,7\n".utf8)
        let dialogueLogWaitSource = Data("@@Start\n\\scp,log\n\\a,\"speaker\",\"saved line\",\"voice.ogg\",\"extra\"\n\\scp,\n\\wait,120\n\\cal,1\n".utf8)
        try waitingCaller.write(to: directory.appendingPathComponent("waiting-caller.s"))
        try waitingChild.write(to: directory.appendingPathComponent("waiting-child.s"))
        try aliasSource.write(to: directory.appendingPathComponent("alias-wait.s"))
        try dialogueLogWaitSource.write(to: directory.appendingPathComponent("dialogue-log-wait.s"))
        let catalog = try ScriptModuleCatalog(entries: [
            ScriptModuleReference(logicalPath: "owned.s", sourceFile: "owned.s", sourceSHA256: source.sha256Hex),
            .init(logicalPath: "caller.s", sourceFile: "caller.s", sourceSHA256: caller.sha256Hex),
            .init(logicalPath: "target.s", sourceFile: "target.s", sourceSHA256: target.sha256Hex),
            .init(logicalPath: "waiting-caller.s", sourceFile: "waiting-caller.s", sourceSHA256: waitingCaller.sha256Hex),
            .init(logicalPath: "waiting-child.s", sourceFile: "waiting-child.s", sourceSHA256: waitingChild.sha256Hex),
            .init(logicalPath: "alias-wait.s", sourceFile: "alias-wait.s", sourceSHA256: aliasSource.sha256Hex),
            .init(logicalPath: "dialogue-log-wait.s", sourceFile: "dialogue-log-wait.s",
                  sourceSHA256: dialogueLogWaitSource.sha256Hex)
        ])
        var repository = try ScriptRepository(directory: SafeDirectory(directory), catalog: catalog)

        let timer = try ScriptProgram(ScriptDocument(data: Data(
            "@@Timer\n\\wait,120\n\\cal,1\n".utf8), relativePath: "timer.s"))
        let waitIndex = try XCTUnwrap(timer.document.records.firstIndex { $0.command == "wait" })
        let wait = timer.document.records[waitIndex].location
        let afterWait = wait.byteOffset + wait.byteLength
        let waitCursor = timer.document.source.location(afterWait..<afterWait, line: wait.lineNumber)
        let successor = try timer.savedTimedWaitSuccessor(waitCursor)
        XCTAssertEqual(timer.document.records[successor].command, "cal")
        let timerAnchor = timer.document.records[0].location
        let waitFields = try timer.savedReaderFields(commandIndex: waitIndex, anchor: timerAnchor, afterWaitCommand: "wait")
        XCTAssertEqual(waitFields.line, 1)
        XCTAssertEqual(waitFields.position, 9)
        XCTAssertEqual(waitFields.text, "\\wait,120")
        var liveWait = try ScriptMachine(program: timer, allowExperimental: true, entryLabel: "@@Timer")
        try liveWait.run()
        try liveWait.advanceClickWait(ticks: 101)
        let liveThread = try liveWait.encodeTimedWaitThread(scriptPath: "timer.s",
            readerOpaqueFields: Data(repeating: 0, count: 64))
        let liveReader = try SaveReaderCursor(threadState: liveThread)
        XCTAssertEqual(liveReader.routines.first?.waitTime, 19)
        let livePosition = try liveReader.resolveSourcePosition(anchor: timerAnchor, source: timer.document.source)
        XCTAssertEqual(try timer.savedResumeIndex(livePosition, reader: liveReader), successor)
        let clickProgram = try ScriptProgram(ScriptDocument(data: Data(
            "@@Click\n\\clk\n\\cal,1/0\n".utf8), relativePath: "click.s"))
        var clickWait = try ScriptMachine(program: clickProgram, allowExperimental: true, entryLabel: "@@Click")
        try clickWait.run()
        let clickThread = try clickWait.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let clickReader = try SaveReaderCursor(threadState: clickThread)
        XCTAssertEqual(clickReader.routines.last?.rawState, 4)
        XCTAssertEqual(clickReader.routines.last?.waitTime, -1)
        let clickPosition = try clickProgram.sourcePosition(for: clickReader,
            anchor: clickProgram.document.records[0].location)
        let clickIndex = try clickProgram.savedResumeIndex(clickPosition, reader: clickReader)
        let clickProbe = try XCTUnwrap(ScriptMachine.probeSavedCalculations(program: clickProgram,
            index: clickIndex, storage: ScriptStorage(), savedWait: -1))
        XCTAssertEqual(clickProbe.waitRemaining, -1)
        XCTAssertTrue(clickProbe.steps.isEmpty)

        let finiteClickProgram = try ScriptProgram(ScriptDocument(data: Data(
            "@@Click\n\\scp,eff\n\\clk,100\n\\cal,1/0\n".utf8), relativePath: "finite-click.s"))
        var finiteClick = try ScriptMachine(program: finiteClickProgram, allowExperimental: true, entryLabel: "@@Click")
        try finiteClick.run()
        try finiteClick.advanceClickWait(ticks: 35)
        let finiteThread = try finiteClick.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let finiteReader = try SaveReaderCursor(threadState: finiteThread)
        XCTAssertEqual(finiteReader.routines.last?.rawState, 4)
        XCTAssertEqual(finiteReader.routines.last?.waitTime, 65)
        XCTAssertEqual(finiteReader.routines.last?.skipTime, 100)
        let effectScope = try XCTUnwrap(finiteReader.routines.last?.scope.first)
        XCTAssertEqual(try effectScope.utf16Text(in: finiteThread), "eff")

        let nestedWaitProgram = try ScriptProgram(ScriptDocument(data: Data(
            "@@Root\n\\sub,@@Child\n\\cal,7\n\\clk\n@@Child\n\\wait,120\n\\ret\n".utf8),
            relativePath: "nested.s"))
        var nestedWait = try ScriptMachine(program: nestedWaitProgram, allowExperimental: true, entryLabel: "@@Root")
        try nestedWait.run()
        let nestedThread = try nestedWait.encodeTimedWaitThread(scriptPath: "nested.s",
            readerOpaqueFields: Data(repeating: 0, count: 64))
        let nestedReader = try SaveReaderCursor(threadState: nestedThread)
        XCTAssertEqual(nestedReader.routines.map(\.rawState), [0, 3])
        let returnBlock = try XCTUnwrap(nestedReader.routines.last?.controlBlocks.first)
        XCTAssertEqual(returnBlock.rawState, 1)
        XCTAssertEqual(returnBlock.rawValueAt38, 1)
        XCTAssertEqual(Int(returnBlock.rawValueAt3C), "\\sub,@@Child".utf16.count)
        XCTAssertEqual(try returnBlock.stringReferences[1].utf16Text(in: nestedThread), "Root")
        let crossProgram = try repository.load("waiting-caller.s")
        var crossWait = try ScriptMachine(program: crossProgram, allowExperimental: true,
            entryLabel: "@@Start", repository: repository)
        try crossWait.run()
        XCTAssertThrowsError(try crossWait.encodeTimedWaitThread(scriptPath: "waiting-caller.s",
            readerOpaqueFields: Data(repeating: 0, count: 64))) {
            XCTAssertEqual(String(describing: $0), "save_thread_live_reader_source_mismatch")
        }
        let crossThread = try crossWait.encodeTimedWaitThread(
            readerOpaqueFields: Data(repeating: 0, count: 64))
        let crossReader = try SaveReaderCursor(threadState: crossThread)
        XCTAssertEqual(try crossReader.scriptPath.utf16Text(in: crossThread), "waiting-child.s")
        let emptyBankTemplate = crossThread + Data(repeating: 0, count: 4 + 1 + 76 + 256 * 24)
            + Data("dsnd\0\0\0\0".utf8) + Data(repeating: 0, count: 4)
            + Data("ssnd\0\0\0\0".utf8) + Data(repeating: 0, count: 4)
        XCTAssertEqual(try crossWait.encodeTimedWaitStreams(template: emptyBankTemplate, positions: [:]), emptyBankTemplate)
        XCTAssertThrowsError(try crossWait.encodeTimedWaitStreams(template: emptyBankTemplate, positions: [0: 1250]))
        let completeTemplate = try TimedWaitSaveTemplate.emptyState(thread: crossThread)
        XCTAssertEqual(try crossWait.assembleTimedWaitResearchState(template: completeTemplate, positions: [:]),
                       completeTemplate)
        let logProgram = try repository.load("dialogue-log-wait.s")
        var logWait = try ScriptMachine(program: logProgram, allowExperimental: true,
                                        entryLabel: "@@Start", repository: repository)
        try logWait.run()
        let loggedState = try logWait.assembleTimedWaitResearchState(template: completeTemplate, positions: [:])
        let loggedReader = try SaveReaderCursor(threadState: loggedState)
        let loggedPrefix = try SaveStatePrefix(state: loggedState, after: loggedReader)
        let loadedLog = try loggedPrefix.decodedDialogueLog(in: loggedState)
        XCTAssertEqual(loadedLog.map(\.speaker), ["speaker"])
        XCTAssertEqual(loadedLog.map(\.text), ["saved line"])
        XCTAssertEqual(loadedLog.map(\.voice), ["voice.ogg"])
        XCTAssertEqual(loadedLog.map(\.extra), ["extra"])
        XCTAssertEqual(loggedPrefix.dialogueLogVersion, 10)
        XCTAssertEqual(loggedPrefix.dialogueLogCount, 1)
        let aliasProgram = try repository.load("alias-wait.s")
        var aliasWait = try ScriptMachine(program: aliasProgram, allowExperimental: true,
                                          entryLabel: "@@Start", repository: repository)
        try aliasWait.run()
        let aliasState = try aliasWait.assembleTimedWaitResearchState(template: completeTemplate, positions: [:])
        let aliasReader = try SaveReaderCursor(threadState: aliasState)
        let aliasPrefix = try SaveStatePrefix(state: aliasState, after: aliasReader)
        let aliasArrays = try SaveVariableArrays.readCalVal(state: aliasState, at: aliasPrefix.locateCalVal(in: aliasState))
        var savedFrame: SaveVariableArrays?
        _ = try aliasArrays.summary(in: aliasState, at: try aliasPrefix.locateCalVal(in: aliasState)) { _, _, group in
            savedFrame = group
        }
        let savedFrameGroup = try XCTUnwrap(savedFrame)
        var restoredFrame = try ScriptStorage.stageSavedGlobalScalars(savedFrameGroup)
        _ = try restoredFrame.stageSavedSoundAliases(savedFrameGroup)
        XCTAssertEqual(try restoredFrame.read("voice"), try restoredFrame.readIndexed("snd", 3))
        var laterWait = crossWait
        try laterWait.advanceClickWait(ticks: 101)
        let assembled = try laterWait.assembleTimedWaitResearchState(template: completeTemplate, positions: [:])
        XCTAssertEqual(try SaveReaderCursor(threadState: assembled).routines.last?.waitTime, 19)
        // A donor with a shorter thread must not leave stale section offsets.
        let shortReader = try SaveReaderCursor.encodeRecord(relativeLine: 0, utf16Position: 0,
            replaceEnableByte: 0, opaqueFields: Data(repeating: 0, count: 64), lineBuffer: "",
            scriptPath: "waiting-child.s", label: "Child", textPrefix: "", emptyLineText: "")
        let shortThread = try SaveReaderCursor.encodeThread(routines: [], reader: shortReader)
        let shiftedTemplate = shortThread + completeTemplate.dropFirst(crossThread.count)
        XCTAssertLessThan(shiftedTemplate.count, completeTemplate.count)
        let shifted = try laterWait.assembleTimedWaitResearchState(template: shiftedTemplate, positions: [:])
        XCTAssertEqual(shifted, assembled)
        var surfaceTemplate = completeTemplate
        let imageLibraryLength = 0xA5E + 2 + 33 * 6 + 64 * 2 + 256 + 4 * 56 + 2 + 8 * 6 + 2
        let displayOffset = emptyBankTemplate.count + 2 * imageLibraryLength
        surfaceTemplate[displayOffset + 33] = 1
        surfaceTemplate[displayOffset + 34] = 1
        let originalPNG = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGP4DwABAQEAsTj2FAAAAABJRU5ErkJggg=="))
        let surfaceRecord = Data([5, 0]) + Data("a.png".utf16.flatMap { [UInt8($0), 0] })
            + withUnsafeBytes(of: Int32(originalPNG.count).littleEndian) { Data($0) } + originalPNG
        surfaceTemplate.insert(contentsOf: surfaceRecord + surfaceRecord, at: displayOffset + 142)
        let surfacePrefix = try SaveStatePrefix(state: surfaceTemplate, after: crossReader)
        let oldCalVal = try surfacePrefix.locateCalVal(in: surfaceTemplate)
        let largerSurface = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAIAAAB7QOjdAAAAD0lEQVR4nGP4z8DA8J8BAAf/Af8Bf4mnAAAAAElFTkSuQmCC"))
        let sizeChange = largerSurface.count - originalPNG.count
        let replacedSurface = try surfacePrefix.replacingDisplaySurface(in: surfaceTemplate, index: 0, payload: largerSurface)
        XCTAssertEqual(try surfacePrefix.displaySurfaceBytes(in: replacedSurface, index: 0), largerSurface)
        XCTAssertEqual(try surfacePrefix.locateCalVal(in: replacedSurface), oldCalVal + sizeChange)
        let assembledSurface = try laterWait.assembleTimedWaitResearchState(template: surfaceTemplate,
            positions: [:], displaySurfaces: [0: largerSurface, 1: largerSurface])
        let seed: UInt32 = 0x12345678
        let slotBytes = try laterWait.encodeTimedWaitResearchSlot(template: surfaceTemplate,
            positions: [:], displaySurfaces: [0: largerSurface, 1: largerSurface],
            metadata: Array(repeating: "", count: 8), thumbnail: Data(), savedDays: 45_000, seed: seed)
        let recoveredState = try SaveEnvelope.decodeSlotState(slotBytes, seed: seed)
        XCTAssertEqual(recoveredState, assembledSurface)
        let assembledReader = try SaveReaderCursor(threadState: recoveredState)
        let assembledPrefix = try SaveStatePrefix(state: recoveredState, after: assembledReader)
        XCTAssertEqual(assembledReader.routines.last?.waitTime, 19)
        let recoveredPNG = try assembledPrefix.displaySurfaceBytes(in: recoveredState, index: 0)
        XCTAssertEqual(recoveredPNG, largerSurface)
        XCTAssertEqual(try assembledPrefix.displaySurfaceBytes(in: recoveredState, index: 1), largerSurface)
        let recoveredImage = try ResourceImage.decode(recoveredPNG).image
        XCTAssertEqual(recoveredImage.width, 2)
        XCTAssertEqual(recoveredImage.height, 1)
        XCTAssertEqual(try assembledPrefix.locateCalVal(in: recoveredState), oldCalVal + 2 * sizeChange)
        XCTAssertEqual(try crossReader.textPrefix.utf16Text(in: crossThread), "prefix")
        XCTAssertEqual(try crossReader.emptyLineText.utf16Text(in: crossThread), "empty")
        XCTAssertEqual(crossReader.replaceEnableByte, 1)
        let crossRule = try XCTUnwrap(crossReader.replacements.first)
        XCTAssertEqual(try crossRule.firstText.utf16Text(in: crossThread), "^name")
        XCTAssertEqual(try crossRule.secondText.utf16Text(in: crossThread), "value")
        let crossBlock = try XCTUnwrap(crossReader.routines.last?.controlBlocks.first)
        let (_, returnIndex, returnProgram, _, returnStatus, resolution) = try SaveReaderCursor.routineReturnPosition(
            crossBlock, in: crossThread, repository: &repository)
        XCTAssertEqual(returnStatus, .verified)
        XCTAssertEqual(resolution, "unique_adjacent_sub_successor")
        let resumedIndex = try XCTUnwrap(returnIndex)
        XCTAssertEqual(returnProgram.document.records[resumedIndex].location.sourceFile, "waiting-caller.s")
        XCTAssertEqual(returnProgram.document.records[resumedIndex + 1].command, "cal")
        let crossTarget = try crossReader.resolveLabel(in: crossThread, repository: &repository)
        let crossPosition = try crossTarget.program.sourcePosition(for: crossReader, anchor: crossTarget.location)
        let crossIndex = try crossTarget.program.savedResumeIndex(crossPosition, reader: crossReader)
        var crossStorage = ScriptStorage()
        try crossStorage.restoreReaderPrefixes(crossReader, in: crossThread)
        XCTAssertEqual(crossStorage.exceptTextPrefix, "prefix")
        XCTAssertEqual(crossStorage.noWordLineText, "empty")
        try crossStorage.restoreReaderReplacements(crossReader, in: crossThread)
        XCTAssertEqual(crossStorage.replacementRules[Data("^name".utf8)]?.value, "value")
        try ScriptMachine.stageSavedCall(callee: crossTarget.program, anchor: crossTarget.location,
            caller: returnProgram, returnIndex: resumedIndex, catalog: repository.catalog,
            locals: [:], storage: &crossStorage)
        let crossContinuation = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: crossTarget.program, index: crossIndex, storage: crossStorage, repository: repository,
            savedWait: crossReader.routines.last?.waitTime))
        XCTAssertEqual(crossContinuation.simulatedSavedWaitTicks, 120)
        XCTAssertTrue(crossContinuation.steps.contains { $0.action == "module_return" })
        XCTAssertEqual(crossContinuation.steps.first { $0.action == "calculate" }?.location.sourceFile,
                       "waiting-caller.s")
        XCTAssertEqual(crossContinuation.stopReason, "waiting_for_input_or_timer")
        let resumedTimer = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: timer, index: successor, storage: ScriptStorage(), savedWait: assembledReader.routines.last?.waitTime))
        XCTAssertEqual(resumedTimer.simulatedSavedWaitTicks, 19)
        XCTAssertEqual(resumedTimer.steps.first?.command, "cal")
        let callback = try ScriptProgram(ScriptDocument(data: Data(
            "@@Callback\n\\cal,2\n\\ret\n".utf8), relativePath: "callback.s"))
        var timerStorage = ScriptStorage()
        timerStorage.timers[1] = .init(callback: (callback, try callback.label("@@Callback"), "@@Callback"),
                                       enabled: true, elapsed: 4, interval: 10)
        let interrupted = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: timer, index: successor, storage: timerStorage, savedWait: 19))
        let calculations = interrupted.steps.filter { $0.command == "cal" }
        XCTAssertEqual(calculations.map(\.location.sourceFile), ["callback.s", "callback.s", "timer.s"])
        XCTAssertEqual(interrupted.simulatedSavedWaitTicks, 19)
        let waitingCallback = try ScriptProgram(ScriptDocument(data: Data(
            "@@Callback\n\\wait,7\n\\ret\n".utf8), relativePath: "waiting-callback.s"))
        timerStorage.timers[1]?.callback = (waitingCallback, try waitingCallback.label("@@Callback"), "@@Callback")
        let paused = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: timer, index: successor, storage: timerStorage, savedWait: 19))
        XCTAssertEqual(paused.simulatedSavedWaitTicks, 6)
        XCTAssertEqual(paused.waitRemaining, 7)

        let startOfWait = timer.document.source.location(wait.byteOffset..<wait.byteOffset, line: wait.lineNumber)
        XCTAssertThrowsError(try timer.savedTimedWaitSuccessor(startOfWait))

        let jumpProgram = try repository.load("caller.s")
        let jumpEntry = try XCTUnwrap(jumpProgram.document.records.firstIndex { $0.command == "jmp" })
        var restoredStorage = ScriptStorage()
        for (name, value) in [("#JumpFile", "target.s"), ("#CallFile", "caller.s")] {
            try restoredStorage.declare(name, category: "gvar", type: "str")
            try restoredStorage.write(name, .string(value))
        }
        let jumped = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: jumpProgram, index: jumpEntry, storage: restoredStorage, repository: repository))
        XCTAssertEqual(jumped.steps.first?.action, "module_jump_candidate")
        XCTAssertEqual(jumped.steps.first { $0.action == "calculate" }?.location.sourceFile, "target.s")
        XCTAssertTrue(jumped.steps.contains { $0.action == "module_call" })
        XCTAssertTrue(jumped.steps.contains { $0.action == "module_return" })
        XCTAssertEqual(jumped.steps.filter { $0.action == "calculate" }.map { $0.location.sourceFile },
                       ["target.s", "caller.s", "target.s"])
        XCTAssertEqual(jumped.stopReason, "waiting_for_input_or_timer")
        XCTAssertEqual(jumped.waitRemaining, -1)

        let owned = try ScriptDocument(data: source, relativePath: "owned.s")
        let anchor = try XCTUnwrap(owned.records.first { $0.location.lineNumber == 1 }).location
        let instruction = try XCTUnwrap(owned.records.firstIndex { $0.command == "cal" })
        let fields = try ScriptProgram(owned).savedReaderFields(commandIndex: instruction, anchor: anchor)
        let reader = try SaveReaderCursor.encodeRecord(relativeLine: fields.line, utf16Position: fields.position,
            replaceEnableByte: 0, opaqueFields: Data(repeating: 0, count: 64),
            lineBuffer: fields.text, scriptPath: "owned.s", label: "Resume",
            textPrefix: "prefix", emptyLineText: "empty",
            replacements: [("雪", "测试", -7)])
        let serialized = try SaveReaderCursor.encodeThread(routines: [], reader: reader)
        let slot = try SaveEnvelope.encodeSlot(state: serialized, metadata: Array(repeating: "", count: 8),
                                               thumbnail: Data(), savedDays: 45_000.5, seed: 0)
        let state = try SaveEnvelope.decodeSlotState(slot, seed: 0)
        XCTAssertEqual(state, serialized)
        let cursor = try SaveReaderCursor(threadState: state)
        let replacement = try XCTUnwrap(cursor.replacements.first)
        XCTAssertEqual(cursor.replacementCount, 1)
        XCTAssertEqual(try replacement.firstText.utf16Text(in: state), "雪")
        XCTAssertEqual(try replacement.secondText.utf16Text(in: state), "测试")
        XCTAssertEqual(replacement.rawField, -7)
        XCTAssertEqual(try cursor.textPrefix.utf16Text(in: state), "prefix")
        XCTAssertEqual(try cursor.emptyLineText.utf16Text(in: state), "empty")
        XCTAssertEqual(cursor.replaceEnableByte, 0)
        let resolved = try cursor.resolveLabel(in: state, repository: &repository)
        let position = try resolved.program.sourcePosition(for: cursor, anchor: resolved.location)
        let commandBoundary = try resolved.program.saveCommandBoundary(position)
        XCTAssertEqual(commandBoundary.location.lineNumber, 2)
        XCTAssertEqual(commandBoundary.controlDepth, 0)
        let index = try resolved.program.saveCommandIndex(position)
        var storage = ScriptStorage()
        try storage.declare("#x", category: "gvar", type: "int")
        let continuation = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: resolved.program, index: index, storage: storage))
        let isolated = try XCTUnwrap(continuation.steps.first)
        XCTAssertEqual(continuation.steps.filter { $0.action == "calculate" }.count, 4)
        XCTAssertTrue(continuation.steps.contains { $0.action == "if_exact_one_true" })
        XCTAssertTrue(continuation.steps.contains { $0.action == "skip_else_after_true" })
        let loop = try XCTUnwrap(resolved.program.document.records.first { $0.command == "for" })
        func reference(_ text: String) -> SaveReaderCursor.Reference {
            let bytes = Data(text.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] })
            return .init(decodedOffset: 0, length: bytes.count, sha256: bytes.sha256Hex)
        }
        let blank = reference("")
        let block = SaveReaderCursor.ControlBlock(decodedOffset: 0, rawState: 3, rawValueAt38: 0,
            rawValueAt3C: 0, stringReferences: [blank, blank, reference(loop.fields[1].raw),
                reference(loop.fields[2].raw)] + Array(repeating: blank, count: 6))
        XCTAssertTrue(block.matchesThreeFieldLoop(loop.fields))
        XCTAssertFalse(block.matchesThreeFieldLoop([loop.fields[0], loop.fields[2], loop.fields[1]]))
        let bodyIndex = try XCTUnwrap(resolved.program.document.records.firstIndex {
            $0.kind == .command && $0.location.lineNumber == 10
        })
        let body = resolved.program.document.records[bodyIndex].location
        let originalSource = try XCTUnwrap(resolved.program.sources[Data(body.sourceFile.utf8)])
        let returnPosition = originalSource.location(body.byteOffset..<body.byteOffset, line: body.lineNumber)
        var active = storage
        try active.write("#x", .integer(1))
        try ScriptMachine.stageSavedActiveControls(program: resolved.program, index: bodyIndex, blocks: [block],
            returnLocations: [block.decodedOffset: returnPosition], storage: &active)
        let resumed = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: resolved.program, index: bodyIndex, storage: active))
        XCTAssertEqual(resumed.steps.filter { $0.action == "calculate" }.count, 1)
        XCTAssertTrue(resumed.steps.contains { $0.action == "for_update_then_exit" })
        XCTAssertFalse(resumed.steps.contains { $0.action == "for_enter_candidate" })
        XCTAssertEqual(try active.read("#x"), .integer(1))
        XCTAssertTrue(continuation.steps.contains { $0.action == "for_update_then_repeat" })
        XCTAssertTrue(continuation.steps.contains { $0.action == "for_update_then_exit" })
        XCTAssertEqual(continuation.steps.last?.location.lineNumber, 12)
        XCTAssertEqual(continuation.waitRemaining, 10)
        XCTAssertEqual(continuation.stopReason, "waiting_for_input_or_timer")
        XCTAssertEqual(try storage.read("#x"), .integer(0))
        XCTAssertEqual(isolated.location.byteOffset, commandBoundary.location.byteOffset)
        XCTAssertEqual(isolated.action, "calculate")
        XCTAssertEqual(isolated.resultType, "integer")
        XCTAssertThrowsError(try resolved.program.sourcePosition(for: cursor, anchor: commandBoundary.location))
        XCTAssertThrowsError(try resolved.program.saveCommandBoundary(commandBoundary.location))

        // Same length and source identity, but a different saved reader buffer.
        var replacedState = state
        let lastCharacter = cursor.lineBuffer.decodedOffset + cursor.lineBuffer.length - 2
        replacedState[lastCharacter] = 50
        replacedState[cursor.decodedOffset + 12] = 1
        let replacedCursor = try SaveReaderCursor(state: replacedState, routineCount: 0)
        XCTAssertThrowsError(try resolved.program.sourcePosition(for: replacedCursor, anchor: resolved.location)) {
            XCTAssertEqual(String(describing: $0), "save_reader_line_buffer_differs")
        }
    }

    func testTimerCallbackWaitDoesNotUseDeferredTimerDeadline() throws {
        let source = #"""
        \gvar,int,Observed
        \gvar,timer,Tick
        \scp,Tick
        \t,5
        \l,@@Tick
        \e
        \?t
        \cal,Observed=ResultInt[0]
        \wait,100
        @@Tick
        \wait,20
        \ret
        """#
        let program = try ScriptProgram(ScriptDocument(data: Data(source.utf8), relativePath: "timer.s"))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        try machine.run()
        XCTAssertEqual(try machine.value(named: "Observed"), .integer(5))
        XCTAssertEqual(machine.clickWaitRemaining, 100)
        XCTAssertEqual(machine.ticksUntilTimer, 5)
        try machine.advanceClickWait(ticks: 5)
        try machine.advancePlacementClock(ticks: 5)
        XCTAssertTrue(try machine.dispatchDueTimer())
        try machine.run()
        XCTAssertEqual(machine.clickWaitRemaining, 20)
        try machine.advancePlacementClock(ticks: 5)
        XCTAssertNil(machine.ticksUntilTimer)
        XCTAssertFalse(try machine.dispatchDueTimer())
        try machine.advanceClickWait(ticks: 20)
        try machine.run()
        XCTAssertEqual(machine.phase, .waiting)
        XCTAssertEqual(machine.clickWaitRemaining, 95)
    }

    func testSavedLocalCallReturnsToCallerWithoutReplayingCall() throws {
        let program = try ScriptProgram(ScriptDocument(data: Data(
            "@@Caller\n\\sub,@@Callee\n\\cal,1/(ResultInt[0]+ResultClkInt+ResultStopInt)\n\\wait,10\n@@Callee\n\\cal,1/ParamInt[0]\n\\ret\n".utf8),
            relativePath: "owned.s"))
        let anchor = program.document.records[try program.label("@@Callee")].location
        let returnIndex = try XCTUnwrap(program.document.records.firstIndex { $0.command == "cal" })
        let entry = try XCTUnwrap(program.document.records.firstIndex { $0.command == "ret" })
        var staged = ScriptStorage()
        try ScriptMachine.stageSavedCall(callee: program, anchor: anchor, caller: program,
                                         returnIndex: returnIndex, catalog: nil, storage: &staged)
        staged.frames[1].savedReturnScalars = .init(integers: [1], strings: [""], click: 2, stop: 3)
        let result = try XCTUnwrap(ScriptMachine.probeSavedCalculations(program: program, index: entry, storage: staged))
        XCTAssertEqual(result.steps.first?.action, "local_return")
        XCTAssertEqual(result.steps.filter { $0.action == "calculate" }.count, 1)
        XCTAssertEqual(result.steps.last?.location.lineNumber, 4)
        XCTAssertEqual(result.waitRemaining, 10)
        XCTAssertEqual(result.stopReason, "waiting_for_input_or_timer")
        XCTAssertEqual(staged.frames.count, 2)

        let caller = try ScriptProgram(ScriptDocument(data: Data(
            "@@Caller\n\\sub,@@Callee,\"owned.s\",-2,\"42\"\n\\cal,3\n\\ret\n".utf8), relativePath: "caller.s"))
        let catalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "owned.s", sourceFile: "owned.s", sourceSHA256: program.document.source.sha256)
        ])
        let moduleReturn = try XCTUnwrap(caller.document.records.firstIndex { $0.command == "cal" })
        staged = ScriptStorage()
        try ScriptMachine.stageSavedCall(callee: program, anchor: anchor, caller: caller,
            returnIndex: moduleReturn, catalog: catalog, storage: &staged)
        let crossModule = try XCTUnwrap(ScriptMachine.probeSavedCalculations(program: program, index: entry, storage: staged))
        XCTAssertEqual(crossModule.steps.first?.action, "module_return")
        XCTAssertEqual(crossModule.steps.first { $0.action == "calculate" }?.location.sourceFile, "caller.s")
        XCTAssertEqual(crossModule.nextLocation?.sourceFile, "caller.s")
        XCTAssertEqual(try staged.readIndexed("ParamInt", 0), .integer(-2))
        XCTAssertEqual(try staged.readIndexed("ParamInt", 1), .integer(42))
        XCTAssertEqual(try staged.readIndexed("ParamStr", 1), .string("42"))
        let parameterEntry = try XCTUnwrap(program.document.records.firstIndex {
            $0.command == "cal" && $0.location.lineNumber > anchor.lineNumber
        })
        let parameterProbe = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: program, index: parameterEntry, storage: staged))
        XCTAssertEqual(parameterProbe.steps.first?.action, "calculate")

        let dynamicCaller = try ScriptProgram(ScriptDocument(data: Data(
            "@@Caller\n\\sub,@@Callee,\"owned.s\",#Unavailable\n\\cal,3\n".utf8), relativePath: "dynamic.s"))
        let dynamicReturn = try XCTUnwrap(dynamicCaller.document.records.firstIndex { $0.command == "cal" })
        let savedParameters: [Data: ScriptBinding] = [
            Data("paramcount".utf8): .init(elements: [.integer(1)]),
            Data("paramint".utf8): .init(elements: [.integer(7)] + Array(repeating: .integer(0), count: 15)),
            Data("paramstr".utf8): .init(elements: [.string("7")] + Array(repeating: .string(""), count: 15))
        ]
        staged = ScriptStorage()
        try ScriptMachine.stageSavedCall(callee: program, anchor: anchor, caller: dynamicCaller,
            returnIndex: dynamicReturn, catalog: catalog, locals: savedParameters, storage: &staged)
        XCTAssertEqual(try staged.readIndexed("ParamInt", 0), .integer(7))
        XCTAssertEqual(try staged.readIndexed("ParamStr", 0), .string("7"))

        let outer = try ScriptProgram(ScriptDocument(data: Data(
            "@@Outer\n\\sub,@@Caller,\"caller.s\"\n\\cal,4\n\\wait,10\n".utf8), relativePath: "outer.s"))
        let nestedCatalog = try ScriptModuleCatalog(entries: [
            .init(logicalPath: "owned.s", sourceFile: "owned.s", sourceSHA256: program.document.source.sha256),
            .init(logicalPath: "caller.s", sourceFile: "caller.s", sourceSHA256: caller.document.source.sha256)
        ])
        let callerAnchor = caller.document.records[try caller.label("@@Caller")].location
        let outerReturn = try XCTUnwrap(outer.document.records.firstIndex { $0.command == "cal" })
        staged = ScriptStorage()
        try ScriptMachine.stageSavedCall(callee: caller, anchor: callerAnchor, caller: outer,
            returnIndex: outerReturn, catalog: nestedCatalog, storage: &staged)
        try ScriptMachine.stageSavedCall(callee: program, anchor: anchor, caller: caller,
            returnIndex: moduleReturn, catalog: nestedCatalog, storage: &staged)
        let nested = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: program, index: entry, storage: staged, savedWait: 25))
        XCTAssertEqual(nested.simulatedSavedWaitTicks, 25)
        XCTAssertEqual(nested.steps.first?.action, "module_return")
        XCTAssertEqual(nested.steps.filter { $0.action == "module_return" }.count, 2)
        XCTAssertEqual(nested.steps.filter { $0.action == "calculate" }.map { $0.location.sourceFile },
                       ["caller.s", "outer.s"])
        XCTAssertEqual(nested.steps.last?.location.sourceFile, "outer.s")
        XCTAssertEqual(nested.waitRemaining, 10)
    }

    func testTransformedStateRequiresSeedAndPreservesPartialBlock() throws {
        var slot = Data([0x4e, 0x4d, 0x32, 0xfd, 0x8e, 0x1f, 0x84, 0xe1, 179, 0, 0, 0])
        var header = Data(repeating: 0, count: 138 + 16 + 4)
        header.replaceSubrange(0..<10, with: "IMOSAVE110".utf8)
        header[60] = 1
        withUnsafeBytes(of: Double(45_000.5).bitPattern.littleEndian) {
            header.replaceSubrange(62..<70, with: $0)
        }
        slot.append(header)
        slot.append(contentsOf: [17, 0, 0, 0])
        slot.append(Data(repeating: 0, count: 16))
        slot.append(0x21)
        XCTAssertThrowsError(try SaveEnvelope.readStatePayload(slot))
        let output = try SaveEnvelope.readStatePayload(slot, seed: 0)
        let reencoded = try SaveEnvelope.encodeSlot(state: output, metadata: Array(repeating: "", count: 8),
                                                   thumbnail: Data(), savedDays: 45_000.5, seed: 0)
        XCTAssertEqual(Data(reencoded.suffix(17)), Data(slot.suffix(17)))
        XCTAssertEqual(try SaveEnvelope.decodeSlotState(reencoded, seed: 0), output)
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        let withThumbnail = try SaveEnvelope.replacingSlotThumbnail(in: reencoded, with: jpeg)
        let updatedSlot = try XCTUnwrap(SaveEnvelope(withThumbnail).slot)
        XCTAssertTrue(updatedSlot.transformed)
        XCTAssertEqual(withThumbnail.suffix(17), reencoded.suffix(17))
        XCTAssertEqual(try SaveEnvelope.decodeSlotState(withThumbnail, seed: 0), output)
        XCTAssertEqual(Data(withThumbnail.dropFirst(updatedSlot.thumbnail.offset).prefix(updatedSlot.thumbnail.length)), jpeg)
        XCTAssertEqual(output, Data([
            0xef, 0x21, 0xa8, 0x8b, 0xef, 0x21, 0xa8, 0x8b,
            0x12, 0x17, 0xcd, 0x59, 0x12, 0x17, 0xcd, 0x59, 0x21,
        ]))
        let envelope = try SaveEnvelope(slot)
        XCTAssertEqual(envelope.kind, "slot")
        let program = try ScriptProgram(ScriptDocument(
            data: Data("\\scp,dat\n\\?g,\"savedata1.svd\"".utf8), relativePath: "owned.s"))
        for present in [false, true] {
            var machine = try ScriptMachine(program: program, allowExperimental: true)
            let entry = SaveSlotInventory.Entry(name: "SaveData1.svd", status: .verified,
                                                envelope: envelope, issue: nil)
            try machine.setReadOnlySaveSlots(present ? [entry] : [])
            try machine.run()
            XCTAssertEqual(machine.phase, .finished)
            XCTAssertEqual(try machine.value(named: "ResultInt"), .integer(present ? 1 : 0))
        }
        let metadataProgram = try ScriptProgram(ScriptDocument(
            data: Data("\\scp,dat\n\\?gd,\"savedata1.svd\"".utf8), relativePath: "owned.s"))
        var metadataMachine = try ScriptMachine(program: metadataProgram, allowExperimental: true)
        var entry = SaveSlotInventory.Entry(name: "SaveData1.svd", status: .verified,
                                            envelope: envelope, issue: nil)
        entry.metadata = try SaveEnvelope.readSlotMetadata(slot)
        try metadataMachine.setReadOnlySaveSlots([entry])
        try metadataMachine.run()
        XCTAssertEqual(metadataMachine.phase, .finished)
        XCTAssertEqual(try metadataMachine.value(named: "ResultStr"), .string(""))
        XCTAssertEqual(try metadataMachine.value(named: "ResultInt"), .integer(2023))

        let restoreProgram = try ScriptProgram(ScriptDocument(
            data: Data("\\scp,dat\n\\?g,\"savedata1.svd\"\n\\l,\"savedata1.svd\"".utf8),
            relativePath: "owned.s"))
        for present in [false, true] {
            var machine = try ScriptMachine(program: restoreProgram, allowExperimental: true)
            try machine.setReadOnlySaveSlots(present ? [entry] : [])
            try machine.run()
            XCTAssertEqual(machine.phase, .stopped)
            XCTAssertEqual(machine.stopReason, present ? "save_restore_execution_state_unsupported" :
                "save_restore_slot_unavailable")
            XCTAssertEqual(try machine.value(named: "ResultInt"), .integer(present ? 1 : 0))
        }
    }
    func testSaveDestinationUsesExistingCaseAndRejectsAmbiguity() throws {
        let existing = DirectoryEntry(name: "savedata1.svd", kind: .regular, size: 1)
        let collision = DirectoryEntry(name: "SaveData1.svd", kind: .regular, size: 1)
        XCTAssertEqual(try ScriptMachine.resolveSaveSlotName("SaveData1.svd", entries: [existing]),
                       "savedata1.svd")
        XCTAssertEqual(try ScriptMachine.resolveSaveSlotName("SaveData2.svd", entries: [existing]),
                       "SaveData2.svd")
        XCTAssertThrowsError(try ScriptMachine.resolveSaveSlotName("SaveData1.svd", entries: [existing, collision]))
    }
    func testTimedWaitSaveRoundTripsNativeDialogueLogRing() throws {
        func appendInt16(_ value: Int16, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendInt32(_ value: Int32, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendText(_ value: String, to data: inout Data) throws {
            let encoded = try XCTUnwrap(value.data(using: .utf16LittleEndian))
            appendInt16(try XCTUnwrap(Int16(exactly: value.utf16.count)), to: &data)
            data.append(encoded)
        }
        let readerBytes = try SaveReaderCursor.encodeRecord(relativeLine: 0, utf16Position: 0,
            replaceEnableByte: 0, opaqueFields: Data(repeating: 0, count: 64), lineBuffer: "",
            scriptPath: "test.s", label: "Start", textPrefix: "", emptyLineText: "")
        let thread = try SaveReaderCursor.encodeThread(routines: [], reader: readerBytes)
        var state = thread
        appendInt32(0, to: &state)
        state.append(0)
        var header = Data(repeating: 0, count: 76)
        for (offset, value) in [(0, 10), (4, 2), (8, 2)] {
            withUnsafeBytes(of: Int32(value).littleEndian) {
                header.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        state.append(header)
        for index in 0..<256 {
            let fields = index == 0 ? ["", "older", "voice-a", ""] :
                (index == 1 ? ["speaker", "newer", "voice-b", "extra"] : ["", "", "", ""])
            for field in fields { try appendText(field, to: &state) }
            for value in (index == 0 ? [1, 2, 3, 4] : (index == 1 ? [5, 6, 7, 8] : [0, 0, 0, 0])) {
                appendInt32(Int32(value), to: &state)
            }
        }
        state += Data("dsnd\0\0\0\0".utf8)
        appendInt32(0, to: &state)
        state += Data("ssnd\0\0\0\0".utf8)
        appendInt32(0, to: &state)

        let cursor = try SaveReaderCursor(threadState: state)
        let prefix = try SaveStatePrefix(state: state, after: cursor)
        XCTAssertEqual(prefix.dialogueLogVersion, 10)
        XCTAssertEqual(prefix.dialogueLogCount, 2)
        XCTAssertEqual(prefix.dialogueLogCursor, 2)
        XCTAssertEqual(try prefix.decodedDialogueLog(in: state).map(\.text), ["newer", "older"])
        let location = ScriptLocation(sourceFile: "test.s", sourceSHA256: state.sha256Hex,
                                      byteOffset: 0, byteLength: 0, rangeSHA256: Data().sha256Hex, lineNumber: 1)
        var staged = ScriptStorage()
        try ScriptMachine.stageSavedDialogueLog(prefix, state: state, location: location, storage: &staged)
        XCTAssertEqual(staged.dialogueLogEntries.map(\.text), ["older", "newer"])
        let stagedEntries = staged.dialogueLogEntries.map {
            SaveStatePrefix.DialogueLogEntry(speaker: $0.speaker, text: $0.text, voice: $0.voice,
                                             extra: $0.extra, integerFields: $0.integerFields)
        }
        let roundTrip = try prefix.replacingDialogueLog(in: state, entries: stagedEntries)
        let roundTripPrefix = try SaveStatePrefix(state: roundTrip, after: SaveReaderCursor(threadState: roundTrip))
        XCTAssertEqual(try roundTripPrefix.decodedDialogueLog(in: roundTrip).map(\.text), ["newer", "older"])
        var restaged = ScriptStorage()
        try ScriptMachine.stageSavedDialogueLog(roundTripPrefix, state: roundTrip, location: location, storage: &restaged)
        XCTAssertEqual(restaged.dialogueLogEntries.map(\.text), ["older", "newer"])
        let query = Data("\\gvar,str,Latest,Previous\n\\scp,log\n\\?g,0\n\\cal,Latest=ResultStr[1]\n\\?g,1\n\\cal,Previous=ResultStr[1]\n\\wait,1\n".utf8)
        let queryProgram = try ScriptProgram(ScriptDocument(data: query, relativePath: "saved-log-query.s"))
        var queryMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: queryProgram, index: 0,
            storage: restaged, repository: nil, wait: nil, maximumSteps: 1000, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        try queryMachine.run()
        XCTAssertEqual(queryMachine.phase, .waiting, queryMachine.stopReason ?? "unexpected stop")
        XCTAssertEqual(try queryMachine.value(named: "Latest"), .string("newer"))
        XCTAssertEqual(try queryMachine.value(named: "Previous"), .string("older"))
        var inactiveData = state
        let inactive = prefix.dialogueLogRecords[2]
        let integerOffset = inactive.strings[3].decodedOffset + inactive.strings[3].length
        inactiveData[integerOffset] = 7
        let inactivePrefix = try SaveStatePrefix(state: inactiveData, after: SaveReaderCursor(threadState: inactiveData))
        XCTAssertEqual(try inactivePrefix.decodedDialogueLog(in: inactiveData).map(\.text), ["newer", "older"])
        XCTAssertThrowsError(try inactivePrefix.replacingDialogueLog(in: inactiveData, entries: stagedEntries)) { error in
            XCTAssertEqual(String(describing: error), "saved_dialogue_log_inactive_records_unmapped")
        }
        var rejected = staged
        XCTAssertThrowsError(try ScriptMachine.stageSavedDialogueLog(inactivePrefix, state: inactiveData,
                                                                    location: location, storage: &rejected)) { error in
            XCTAssertEqual(String(describing: error), "saved_dialogue_log_inactive_records_unmapped")
        }
        XCTAssertEqual(rejected.dialogueLogEntries.map(\.text), ["older", "newer"])

        let replacement: [SaveStatePrefix.DialogueLogEntry] = [
            .init(speaker: "", text: "旧", voice: "voice-a", extra: "", integerFields: [11, 12, 13, 14]),
            .init(speaker: "人", text: "新しい台詞", voice: "voice-b", extra: "extra", integerFields: [21, 22, 23, 24]),
        ]
        let rewritten = try prefix.replacingDialogueLog(in: state, entries: replacement)
        let rewrittenPrefix = try SaveStatePrefix(state: rewritten, after: SaveReaderCursor(threadState: rewritten))
        XCTAssertEqual(try rewrittenPrefix.decodedDialogueLog(in: rewritten).map(\.text), ["新しい台詞", "旧"])
        XCTAssertEqual(try rewrittenPrefix.decodedDialogueLog(in: rewritten).map(\.integerFields),
                       [[21, 22, 23, 24], [11, 12, 13, 14]])
        XCTAssertEqual(rewrittenPrefix.dialogueLogCount, 2)
        XCTAssertEqual(rewrittenPrefix.dialogueLogCursor, 2)
        XCTAssertNotEqual(rewrittenPrefix.soundOffset, prefix.soundOffset)
    }

    func testRunLengthRepeatLiteralReferenceAndTail() throws {
        var input = Data(repeating: 0, count: 64)
        input.replaceSubrange(0..<14, with: "runlengthpack\0".utf8)
        input[16] = 1
        input[20] = 16
        input[24] = 1
        input[28] = 33
        input.append(0xff)
        input.append(contentsOf: "ABCD".utf8)
        input.append(contentsOf: [0xc0, 2])
        input.append(contentsOf: "efgh".utf8)
        XCTAssertEqual(try SaveRunLength.decode(input), Data("ABCDABCDefghefgh!".utf8))
        XCTAssertThrowsError(try SaveRunLength.decode(Data(input.prefix(64)) + Data([0xc0])))
        for size in [0, 1, 251, 252, 253, 507] {
            let original = Data((0..<size).map { UInt8(truncatingIfNeeded: $0) })
            XCTAssertEqual(try SaveRunLength.decode(SaveRunLength.encodeLiterals(original)), original)
        }
    }
    func testSaveBPEDictionaryExpansionAndOutputBound() throws {
        let input = Data([0x31, 0x50, 0x43, 0xff, 1, 0, 0, 0, 2, 0, 0, 0,
                          0, 65, 66, 255, 129, 253, 1, 0, 0])
        XCTAssertEqual(try SaveBPE.decode(input), Data("AB".utf8))
        var oversizedExpansion = input
        oversizedExpansion[8] = 1
        XCTAssertThrowsError(try SaveBPE.decode(oversizedExpansion))

        let legacy = Data([2, 0, 0, 0, 0, 65, 66, 255, 129, 253, 1, 0, 0, 0, 0])
        XCTAssertEqual(try SaveBPE.decode(legacy), Data("AB".utf8))
        XCTAssertThrowsError(try SaveBPE.decode(Data(legacy.dropLast())))
        XCTAssertThrowsError(try SaveBPE.decode(Data([0xff, 0xff, 0xff, 0xff])))

        let data = Data((0...8193).map { UInt8(truncatingIfNeeded: $0) }).dropFirst()
        let slot = try SaveEnvelope.encodeSlot(state: data, metadata: Array(repeating: "", count: 8), thumbnail: Data(),
                                               savedDays: 1, seed: 0x12345678, packedCodec: 0)
        XCTAssertEqual(try SaveEnvelope(slot).slot?.codec, 0)
        XCTAssertEqual(try SaveEnvelope.decodeSlotState(slot, seed: 0x12345678), data)
    }
    func testSaveRoutineResultIntegersUseVerifiedSnapshot() throws {
        var state = Data("thread\0\0".utf8) + Data([10, 0, 0, 0, 1, 0, 0, 0])
        state += Data("routine\0".utf8) + Data([10, 0, 0, 0])
        state += Data(repeating: 0, count: 32 + 13 + 6)
        state.append(1)
        let snapshotStart = state.count
        state += Data([0xfe, 0xff, 0xff, 0xff])
        state += Data(repeating: 0, count: 60)
        state += Data([1, 0, 65, 0])
        state += Data(repeating: 0, count: 30)
        state += Data([1, 0, 66, 0])
        state += Data(repeating: 0, count: 32)
        state += Data([11, 0, 0, 0]) + Data(repeating: 0, count: 12)
        state += Data([1, 0, 67, 0]) + Data(repeating: 0, count: 6)
        state += Data([7, 0, 0, 0, 0xfd, 0xff, 0xff, 0xff])
        state += Data([13, 0, 0, 0]) + Data(repeating: 0, count: 12)
        state += Data([1, 0, 68, 0]) + Data(repeating: 0, count: 6 + 4)
        state += Data([10, 0, 0, 0]) + Data(repeating: 0, count: 73 + 14)
        let cursor = try SaveReaderCursor(state: state, routineCount: 1)
        let legacy = Data("thread\0\0".utf8) + Data([9, 0, 0, 0]) + state.dropFirst(cursor.decodedOffset)
        let legacyCursor = try SaveReaderCursor(threadState: legacy, inspectLegacyThread: true)
        XCTAssertEqual(legacyCursor.decodedOffset, 12)
        XCTAssertEqual(legacyCursor.relativeLine, cursor.relativeLine)
        XCTAssertEqual(legacyCursor.utf16Position, cursor.utf16Position)
        XCTAssertTrue(legacyCursor.routines.isEmpty)
        XCTAssertThrowsError(try SaveReaderCursor(threadState: legacy)) {
            XCTAssertEqual(String(describing: $0), "unsupported_thread_header")
        }
        let emptyThread = Data("thread\0\0".utf8) + Data([10, 0, 0, 0, 0, 0, 0, 0])
            + state.dropFirst(cursor.decodedOffset)
        XCTAssertTrue(try SaveReaderCursor(threadState: emptyThread).routines.isEmpty)
        XCTAssertThrowsError(try SaveReaderCursor(playbackState: emptyThread)) {
            XCTAssertEqual(String(describing: $0), "save_restore_execution_state_unsupported:missing_routines")
        }
        var negativeCursor = state
        let position = cursor.decodedOffset + 8
        negativeCursor.replaceSubrange(position..<(position + 4), with: [0xff, 0xff, 0xff, 0xff])
        XCTAssertEqual(try SaveReaderCursor(threadState: negativeCursor).utf16Position, -1)
        XCTAssertThrowsError(try SaveReaderCursor(playbackState: negativeCursor)) {
            XCTAssertEqual(String(describing: $0), "save_reader_cursor_bounds")
        }
        let routine = try XCTUnwrap(cursor.routines.first)
        var nested = state
        nested[cursor.decodedOffset - 4] = 1
        let child = try SaveReaderCursor.ControlBlock.encode(rawState: 3, rawValueAt38: 0, rawValueAt3C: 0,
                                                            strings: Array(repeating: "", count: 10))
        XCTAssertEqual(child, Data([10, 0, 0, 0, 0, 0, 0, 0, 3]) + Data(repeating: 0, count: 24))
        nested.insert(contentsOf: child, at: cursor.decodedOffset)
        let snapshot = try SaveReaderCursor.Routine.encodeResultSnapshot(
            integers: [-2] + Array(repeating: 0, count: 15),
            strings: ["A"] + Array(repeating: "", count: 15),
            objects: ["B"] + Array(repeating: "", count: 15),
            button: "", buttonInts: [11, 0, 0, 0], buttonStrings: ["C", "", "", ""],
            click: 7, stop: -3, subInts: [13, 0, 0, 0], subStrings: ["D", "", "", ""])
        XCTAssertEqual(snapshot, Data(state[snapshotStart..<(cursor.decodedOffset - 4)]))
        let encodedRoutine = try SaveReaderCursor.Routine.encode(scope: Array(repeating: "", count: 16),
            rawState: 0, waitTime: 0, skipTime: 0, channel: 0, jumpLabel: "", eventLabel: "", eventName: "",
            resultSnapshot: snapshot, controlBlocks: [child])
        let reader = Data(state.suffix(from: cursor.decodedOffset))
        let encodedThread = try SaveReaderCursor.encodeThread(routines: [encodedRoutine], reader: reader)
        XCTAssertEqual(encodedThread, nested)
        XCTAssertThrowsError(try SaveReaderCursor.encodeThread(routines: [encodedRoutine], reader: reader + Data([0])))
        let nestedCursor = try SaveReaderCursor(threadState: encodedThread)
        XCTAssertEqual(nestedCursor.routines.count, 1)
        let block = try XCTUnwrap(nestedCursor.routines.first?.controlBlocks.first)
        XCTAssertEqual(block.decodedOffset, cursor.decodedOffset)
        XCTAssertEqual(block.rawState, 3)
        XCTAssertEqual(block.stringReferences.count, 10)
        XCTAssertEqual(nestedCursor.decodedOffset, cursor.decodedOffset + child.count)
        XCTAssertEqual(try routine.resultIntegers(in: state), [-2] + Array(repeating: 0, count: 15))
        XCTAssertEqual(try routine.resultStrings(in: state), ["A"] + Array(repeating: "", count: 15))
        XCTAssertEqual(routine.resultObjectReferences.count, 16)
        XCTAssertEqual(routine.nonEmptyResultObjectReferenceCount, 1)
        XCTAssertEqual(routine.resultClickInt, 7)
        XCTAssertEqual(routine.resultStopInt, -3)
        XCTAssertEqual(try routine.resultObjectReferences.first?.utf16Text(in: state), "B")
        var storage = ScriptStorage()
        try storage.stageRoutineResultScalars(from: routine, in: state)
        XCTAssertEqual(try storage.readIndexed("ResultInt", 0), .integer(-2))
        XCTAssertEqual(try storage.readIndexed("ResultInt", 15), .integer(0))
        XCTAssertEqual(try storage.readIndexed("ResultStr", 0), .string("A"))
        XCTAssertEqual(try storage.readIndexed("ResultStr", 15), .string(""))
        XCTAssertEqual(try storage.readIndexed("ResultBtnInt", 0), .integer(11))
        XCTAssertEqual(try storage.readIndexed("ResultBtnStr", 0), .string("C"))
        XCTAssertEqual(try storage.readIndexed("ResultSubInt", 0), .integer(13))
        XCTAssertEqual(try storage.readIndexed("ResultSubStr", 0), .string("D"))
        XCTAssertEqual(try storage.encodeRoutineResultSnapshot(
            objectNames: ["B"] + Array(repeating: "", count: 15), buttonName: ""), snapshot)
        try storage.declare("B", category: "gvar", type: "list")
        storage.global[Data("resultobj".utf8)] = storage.global[Data("b".utf8)]
        XCTAssertEqual(try storage.encodeRoutineResultSnapshot(buttonName: ""),
            try storage.encodeRoutineResultSnapshot(objectNames: ["b"] + Array(repeating: "", count: 15), buttonName: ""))
        state[snapshotStart] = 0
        XCTAssertThrowsError(try storage.stageRoutineResultScalars(from: routine, in: state))
        XCTAssertEqual(try storage.readIndexed("ResultInt", 0), .integer(-2))
        var invalidState = state
        invalidState[16 + 12 + 32] = 11
        XCTAssertThrowsError(try SaveReaderCursor(state: invalidState, routineCount: 1)) {
            XCTAssertEqual(String(describing: $0), "unsupported_saved_routine_state")
        }
    }
    func testSaveVariableArrayDecodesSignedIntegerAndRejectsTruncation() throws {
        let state = Data([1, 0, 0, 0]) + Data(repeating: 0, count: 38)
            + Data([1, 0, 0, 0, 0xfe, 0xff, 0xff, 0xff])
        let arrays = try SaveVariableArrays(state: state, decodedOffset: 0)
        guard case .integers(let values) = arrays.records[0].values else {
            return XCTFail("Expected integer array")
        }
        XCTAssertEqual(values, [-2])
        XCTAssertEqual(arrays.nextDecodedOffset, state.count)
        XCTAssertThrowsError(try SaveVariableArrays(state: state.dropLast(), decodedOffset: 0))
        var absent = Data(repeating: 0, count: 22)
        absent[12] = 3
        let mixed = Data([2, 0, 0, 0]) + absent + state.dropFirst(4)
        let decoded = try SaveVariableArrays(state: mixed, decodedOffset: 0)
        guard case .absent = decoded.records[0].values,
              case .integers(let following) = decoded.records[1].values else {
            return XCTFail("Expected an absent value followed by an integer array")
        }
        XCTAssertEqual(following, [-2])
        XCTAssertEqual(decoded.nextDecodedOffset, mixed.count)
        var named = state
        named.replaceSubrange(22..<24, with: [1, 0, 0x78, 0])
        let staged = try ScriptStorage.stageSavedGlobalScalars(
            SaveVariableArrays(state: named, decodedOffset: 0))
        XCTAssertEqual(try staged.read("x"), .integer(-2))
        let calVal = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + named
        var deletableCalVal = calVal
        deletableCalVal[24] = 4
        var deleted = try ScriptStorage.stageSavedGlobalScalars(SaveVariableArrays.readCalVal(state: deletableCalVal, at: 0))
        try deleted.deleteGlobalBinding("x")
        let withoutDeleted = try SaveVariableArrays.encodeCalValValues(template: deletableCalVal, storage: deleted)
        XCTAssertTrue(try SaveVariableArrays.readCalVal(state: withoutDeleted, at: 0).records.isEmpty)
        XCTAssertThrowsError(try SaveVariableArrays.encodeCalValValues(template: calVal, storage: deleted))
        try deleted.declare("x", category: "gvar", type: "int")
        XCTAssertFalse(deleted.deletedGlobalBindings.contains(Data("x".utf8)))
        try deleted.write("x", .integer(7))
        let redeclared = try SaveVariableArrays.encodeCalValValues(template: deletableCalVal, storage: deleted)
        let reloaded = try ScriptStorage.stageSavedGlobalScalars(SaveVariableArrays.readCalVal(state: redeclared, at: 0))
        XCTAssertEqual(try reloaded.read("x"), .integer(7))
        let modified = try SaveVariableArrays.replacingCalValScalar(in: calVal, at: 0, name: "X",
                                                                   with: .integers([42]))
        XCTAssertEqual(modified.dropLast(4), calVal.dropLast(4))
        let restored = try ScriptStorage.stageSavedGlobalScalars(SaveVariableArrays.readCalVal(state: modified, at: 0))
        XCTAssertEqual(try restored.read("x"), .integer(42))
        var stringCalVal = calVal
        stringCalVal[16 + 4 + 12] = 1
        stringCalVal.replaceSubrange((stringCalVal.count - 4)..<stringCalVal.count, with: [1, 0, 65, 0])
        let changedString = try SaveVariableArrays.replacingCalValScalar(in: stringCalVal, at: 0, name: "x",
                                                                        with: .strings(["雪"]))
        let strings = try ScriptStorage.stageSavedGlobalScalars(SaveVariableArrays.readCalVal(state: changedString, at: 0))
        XCTAssertEqual(try strings.read("x"), .string("雪"))
        var liveStrings = strings
        try liveStrings.write("x", .string("长字符串"))
        let rebuilt = try SaveVariableArrays.encodeCalValValues(template: stringCalVal, storage: liveStrings)
        let restoredStrings = try ScriptStorage.stageSavedGlobalScalars(SaveVariableArrays.readCalVal(state: rebuilt, at: 0))
        XCTAssertEqual(try restoredStrings.read("x"), .string("长字符串"))
        var twoRecords = calVal
        let dimensionOffset = twoRecords.count - 24
        twoRecords.replaceSubrange(dimensionOffset..<(dimensionOffset + 16),
            with: Array(repeating: [UInt8(1), 0, 0, 0], count: 4).flatMap { $0 })
        twoRecords[16] = 2
        let stringRecord = stringCalVal.dropFirst(20)
        var renamedStringRecord = Data(stringRecord)
        renamedStringRecord[20] = 0x79
        twoRecords.append(renamedStringRecord)
        var liveArrays = try ScriptStorage.stageSavedGlobalScalars(SaveVariableArrays.readCalVal(state: twoRecords, at: 0))
        try liveArrays.setConfigResultArray([.integer(-3), .integer(42)], string: false)
        liveArrays.global[Data("x".utf8)] = liveArrays.global.removeValue(forKey: Data("resultint".utf8))
        try liveArrays.write("y", .string("雪"))
        let rebuiltArrays = try SaveVariableArrays.encodeCalValValues(template: twoRecords, storage: liveArrays)
        let decodedArrays = try SaveVariableArrays.readCalVal(state: rebuiltArrays, at: 0)
        XCTAssertEqual(decodedArrays.nextDecodedOffset, rebuiltArrays.count)
        XCTAssertEqual(rebuiltArrays[dimensionOffset], 2)
        let restoredArrays = try ScriptStorage.stageSavedGlobalScalars(decodedArrays)
        XCTAssertEqual(try restoredArrays.readIndexed("x", 0), .integer(-3))
        XCTAssertEqual(try restoredArrays.readIndexed("x", 1), .integer(42))
        XCTAssertEqual(try restoredArrays.read("y"), .string("雪"))
        let liveProgram = try ScriptProgram(ScriptDocument(data: Data(
            "@@Start\n\\gvar,int,x\n\\cal,x=87\n\\wait,120\n\\cal,1/(x==87)\n\\clk\n".utf8),
            relativePath: "live-globals.s"))
        var liveMachine = try ScriptMachine(program: liveProgram, allowExperimental: true, entryLabel: "@@Start")
        try liveMachine.run()
        try liveMachine.advanceClickWait(ticks: 101)
        let emptyCalVal = Data(calVal.prefix(16)) + Data(repeating: 0, count: 4)
        let generated = try liveMachine.encodeTimedWaitGlobals(template: emptyCalVal)
        let generatedArrays = try SaveVariableArrays.readCalVal(state: generated, at: 0)
        let generatedRecord = try XCTUnwrap(generatedArrays.records.first)
        XCTAssertEqual(generatedRecord.header.prefix(12), Data([0, 0, 0, 0, 255, 0, 0, 0, 240, 0, 0, 0]))
        XCTAssertEqual(try ScriptStorage.stageSavedGlobalScalars(generatedArrays).read("x"), .integer(87))
        let liveThread = try liveMachine.encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64))
        let liveCalVal = try liveMachine.encodeTimedWaitGlobals(template: calVal)
        let liveSlot = try SaveEnvelope.encodeSlot(state: liveThread + liveCalVal,
            metadata: Array(repeating: "", count: 8), thumbnail: Data(), savedDays: 45_000.5)
        let liveState = try SaveEnvelope.decodeSlotState(liveSlot)
        let liveCursor = try SaveReaderCursor(threadState: liveState)
        let liveGlobals = try ScriptStorage.stageSavedGlobalScalars(
            SaveVariableArrays.readCalVal(state: liveState, at: liveCursor.nextDecodedOffset))
        XCTAssertEqual(try liveGlobals.read("x"), .integer(87))
        let liveAnchor = liveProgram.document.records[try liveProgram.label("@@Start")].location
        let livePosition = try liveCursor.resolveSourcePosition(anchor: liveAnchor, source: liveProgram.document.source)
        let liveIndex = try liveProgram.savedResumeIndex(livePosition, reader: liveCursor)
        let liveContinuation = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: liveProgram, index: liveIndex, storage: liveGlobals, savedWait: liveCursor.routines.first?.waitTime))
        XCTAssertEqual(liveContinuation.simulatedSavedWaitTicks, 19)
        XCTAssertTrue(liveContinuation.steps.contains { $0.action == "calculate" })
        XCTAssertEqual(liveContinuation.stopReason, "waiting_for_input_or_timer")
        XCTAssertThrowsError(try SaveVariableArrays.replacingCalValScalar(in: stringCalVal, at: 0, name: "x",
                                                                         with: .strings(["longer"])))
        var objectGroup = Data([1, 0, 0, 0]) + Data(repeating: 0, count: 42)
        objectGroup[16] = 2
        let indexed = state + Data("ValIdx\0\0".utf8) + Data([0, 0, 0, 0, 2, 0, 0, 0])
            + mixed + objectGroup
        let summary = try arrays.summary(in: indexed, at: 0)
        XCTAssertEqual(summary.indexed.groupCount, 2)
        XCTAssertEqual(summary.indexed.recordCount, 3)
        XCTAssertEqual(summary.indexed.objectArrayCount, 1)
        XCTAssertEqual(summary.indexed.groupSpans?.map(\.byteLength), [mixed.count, objectGroup.count])
        XCTAssertEqual(summary.indexed.groupSpans?.map(\.decodedOffset),
                       [state.count + 16, state.count + 16 + mixed.count])
        XCTAssertEqual(summary.indexed.nextDecodedOffset, indexed.count)

        var frame = ScriptFrame(returnIndex: nil)
        frame.locals = strings.global
        let localTemplate = Data("ValIdx\0\0".utf8) + Data([0, 0, 0, 0, 1, 0, 0, 0])
            + stringCalVal.dropFirst(16)
        let encodedLocals = try SaveVariableArrays.encodeIndexedLocals(in: localTemplate, at: 0, frames: [frame])
        XCTAssertEqual(encodedLocals.end, localTemplate.count)
        let localValues = try ScriptStorage.stageSavedGlobalScalars(
            SaveVariableArrays(state: encodedLocals.bytes, decodedOffset: 16))
        XCTAssertEqual(try localValues.read("x"), .string("雪"))
        let reindexedLocals = try SaveVariableArrays.encodeIndexedLocals(in: localTemplate, at: 0,
                                                                         frames: [frame, frame])
        XCTAssertEqual(reindexedLocals.end, localTemplate.count)
        let reindexedGroupCount = reindexedLocals.bytes.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: Int32.self))
        }
        XCTAssertEqual(reindexedGroupCount, 2)
        let firstGroup = try SaveVariableArrays(state: reindexedLocals.bytes, decodedOffset: 16)
        let secondGroup = try SaveVariableArrays(state: reindexedLocals.bytes, decodedOffset: firstGroup.nextDecodedOffset)
        XCTAssertEqual(try ScriptStorage.stageSavedGlobalScalars(firstGroup).read("x"), .string("雪"))
        XCTAssertEqual(try ScriptStorage.stageSavedGlobalScalars(secondGroup).read("x"), .string("雪"))
        var liveObjectStorage = ScriptStorage()
        try liveObjectStorage.declare("T", category: "gvar", type: "table")
        guard case .object(let tableHandle) = try liveObjectStorage.read("T") else {
            return XCTFail("Expected a live table handle")
        }
        var tableFrame = ScriptFrame(returnIndex: nil)
        tableFrame.locals[Data("t".utf8)] = .init(elements: [.object(tableHandle)])
        let reindexedObjectLocals = try SaveVariableArrays.encodeIndexedLocals(in: localTemplate, at: 0,
            frames: [tableFrame, frame], liveStorage: liveObjectStorage)
        XCTAssertEqual(reindexedObjectLocals.end, localTemplate.count)
        XCTAssertEqual(Data(reindexedObjectLocals.bytes.prefix(8)), Data("ValIdx\0\0".utf8))
        let objectLocalCount = reindexedObjectLocals.bytes.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: Int32.self))
        }
        XCTAssertEqual(objectLocalCount, 2)
        let objectLocalFirst = try SaveVariableArrays(state: reindexedObjectLocals.bytes, decodedOffset: 16)
        var restoredObjectLocals = ScriptStorage()
        let objectCounts = try restoredObjectLocals.stageSavedGlobalTextObjects(objectLocalFirst)
        XCTAssertEqual(objectCounts.tables, 1)
        let objectLocalSecond = try SaveVariableArrays(state: reindexedObjectLocals.bytes,
            decodedOffset: objectLocalFirst.nextDecodedOffset)
        XCTAssertEqual(try ScriptStorage.stageSavedGlobalScalars(objectLocalSecond).read("x"), .string("雪"))
        let generatedLocals = try SaveVariableArrays.encodeIndexedLocals(in: Data("tail".utf8), at: 0, frames: [frame])
        XCTAssertEqual(generatedLocals.end, 0)
        let generatedValues = try ScriptStorage.stageSavedGlobalScalars(
            SaveVariableArrays(state: generatedLocals.bytes, decodedOffset: 16))
        XCTAssertEqual(try generatedValues.read("x"), .string("雪"))
        var unsupportedFrame = ScriptFrame(returnIndex: nil)
        unsupportedFrame.locals[Data("obj".utf8)] = ScriptBinding(elements: [.object(1)])
        XCTAssertThrowsError(try SaveVariableArrays.encodeIndexedLocals(in: Data("tail".utf8), at: 0, frames: [unsupportedFrame]))
        let emptyLiveLocals = try SaveVariableArrays.encodeIndexedLocals(in: localTemplate, at: 0,
                                                                        frames: [ScriptFrame(returnIndex: nil)])
        XCTAssertEqual(emptyLiveLocals.end, localTemplate.count)
        XCTAssertTrue(try SaveVariableArrays(state: emptyLiveLocals.bytes, decodedOffset: 16).records.isEmpty)

        var listObject = Data([1, 0, 0, 0]) + Data(repeating: 0, count: 20)
        listObject[16] = 2
        listObject += Data([4, 0, 108, 0, 105, 0, 115, 0, 116, 0])
        listObject += Data(repeating: 0, count: 16) + Data([1, 0, 0, 0, 0, 0])
        listObject += Data("objd".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 65, 0])
        let listArray = try SaveVariableArrays(state: listObject, decodedOffset: 0)
        XCTAssertEqual(listArray.nextDecodedOffset, listObject.count)
        guard case .objectText(let elements) = listArray.records[0].values else {
            return XCTFail("Expected a saved text object")
        }
        XCTAssertEqual(elements.first?.payload?.lines, ["A"])
        XCTAssertEqual(elements.first?.payload?.decodedOffset, listObject.count - 20)
        var inlineList = listObject
        inlineList.replaceSubrange(22..<24, with: [1, 0, 0x6c, 0])
        let listTemplate = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + inlineList
        var inlineListStorage = ScriptStorage()
        _ = try inlineListStorage.stageSavedGlobalTextObjects(SaveVariableArrays.readCalVal(state: listTemplate, at: 0))
        guard case .object(let listHandle) = try inlineListStorage.read("l") else {
            return XCTFail("Expected a restored list")
        }
        let listSource = try ScriptSource(data: Data("test".utf8), relativePath: "list.txt")
        try inlineListStorage.lists[listHandle]?.append("雪", at: listSource.location(0..<4, line: 1))
        let rebuiltList = try SaveVariableArrays.encodeCalValValues(template: listTemplate, storage: inlineListStorage)
        var deletedListTemplate = listTemplate
        deletedListTemplate[24] = 4
        var deletedListStorage = inlineListStorage
        try deletedListStorage.deleteGlobalBinding("l")
        let removedList = try SaveVariableArrays.encodeCalValValues(template: deletedListTemplate, storage: deletedListStorage)
        XCTAssertTrue(try SaveVariableArrays.readCalVal(state: removedList, at: 0).records.isEmpty)
        XCTAssertThrowsError(try SaveVariableArrays.encodeCalValValues(template: listTemplate, storage: deletedListStorage))
        let generatedList = try SaveVariableArrays.encodeCalValValues(
            template: Data(listTemplate.prefix(16)) + Data(repeating: 0, count: 4),
            storage: inlineListStorage, newBindingKeys: [Data("l".utf8)])
        var generatedListStorage = ScriptStorage()
        _ = try generatedListStorage.stageSavedGlobalTextObjects(SaveVariableArrays.readCalVal(state: generatedList, at: 0))
        guard case .object(let generatedListHandle) = try generatedListStorage.read("l") else {
            return XCTFail("Expected a generated list")
        }
        XCTAssertEqual(generatedListStorage.lists[generatedListHandle]?.rawLines, ["A", "雪"])
        let rebuiltListRecord = try XCTUnwrap(SaveVariableArrays.readCalVal(state: rebuiltList, at: 0).records.first)
        guard case .objectText(let rebuiltElements) = rebuiltListRecord.values else {
            return XCTFail("Expected an encoded list")
        }
        XCTAssertEqual(rebuiltElements.first?.payload?.lines, ["A", "雪"])
        var timerObject = Data(listObject.dropLast(20))
        timerObject.replaceSubrange(24..<34, with: [5, 0, 116, 0, 105, 0, 109, 0, 101, 0, 114, 0])
        let timerOffset = timerObject.count
        timerObject += Data("objd".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0])
        let fixedTimerOffset = timerObject.count
        var fixedTimer = Data(repeating: 0, count: 89)
        fixedTimer[0] = 10
        fixedTimer[4] = 25
        fixedTimer[8] = 7
        fixedTimer[12] = 1
        fixedTimer[13] = 0xFF
        fixedTimer[21] = 1
        timerObject += fixedTimer
        timerObject += Data([1, 0, 65, 0, 0, 0])
        XCTAssertThrowsError(try SaveVariableArrays(state: Data(timerObject.dropLast()), decodedOffset: 0))
        let nextTimerOffset = timerObject.count
        timerObject[0] = 2
        timerObject += listObject.dropFirst(4)
        let timerArray = try SaveVariableArrays(state: timerObject, decodedOffset: 0)
        let timerSummary = try timerArray.summary(in: timerObject, at: 0)
        let timerPayload = try XCTUnwrap(timerSummary.timerPayloads.first)
        XCTAssertEqual(timerPayload.decodedOffset, timerOffset)
        XCTAssertEqual(timerPayload.fixedRecord.decodedOffset, fixedTimerOffset)
        XCTAssertEqual(timerPayload.interval, 25)
        XCTAssertEqual(timerPayload.elapsed, 7)
        XCTAssertEqual(timerPayload.enabledByte, 1)
        XCTAssertEqual(timerPayload.updateMask, 0xFF)
        XCTAssertEqual(timerPayload.rawUpdateMode, 1)
        XCTAssertEqual(timerPayload.callbackStrings.map(\.decodedOffset), [fixedTimerOffset + 91, fixedTimerOffset + 95])
        XCTAssertEqual(try timerPayload.callbackStrings.map { try $0.utf16Text(in: timerObject) }, ["A", ""])
        XCTAssertEqual(timerPayload.nextDecodedOffset, nextTimerOffset)
        XCTAssertEqual(timerArray.records[1].decodedOffset, nextTimerOffset)
        XCTAssertEqual(timerArray.nextDecodedOffset, timerObject.count)
        var inactiveTimer = Data(timerObject.prefix(nextTimerOffset))
        inactiveTimer[0] = 1
        for offset in [8, 12, 13, 21] { inactiveTimer[fixedTimerOffset + offset] = 0 }
        inactiveTimer.replaceSubrange((fixedTimerOffset + 89)..<nextTimerOffset, with: [0, 0, 0, 0])
        inactiveTimer.replaceSubrange(22..<24, with: [1, 0, 84, 0])
        let inactiveArrays = try SaveVariableArrays(state: inactiveTimer, decodedOffset: 0)
        var timerStorage = ScriptStorage()
        XCTAssertEqual(try timerStorage.stageSavedInactiveTimers(inactiveArrays), 1)
        XCTAssertEqual(timerStorage.timers.values.first?.interval, 25)
        XCTAssertEqual(timerStorage.timers.values.first?.enabled, false)
        let timerHandle = try XCTUnwrap(timerStorage.timers.keys.first)
        timerStorage.timers[timerHandle]?.interval = 87
        let timerTemplate = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + inactiveTimer
        let encodedTimer = try SaveVariableArrays.encodeCalValValues(template: timerTemplate, storage: timerStorage)
        var restoredTimer = ScriptStorage()
        XCTAssertEqual(try restoredTimer.stageSavedInactiveTimers(
            SaveVariableArrays.readCalVal(state: encodedTimer, at: 0)), 1)
        XCTAssertEqual(restoredTimer.timers.values.first?.interval, 87)
        timerStorage.timers[timerHandle]?.enabled = true
        XCTAssertThrowsError(try SaveVariableArrays.encodeCalValValues(template: timerTemplate, storage: timerStorage))
        let activeTimerTemplate = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + timerObject
        XCTAssertThrowsError(try SaveVariableArrays.encodeCalValValues(template: activeTimerTemplate,
                                                                      storage: timerStorage)) {
            XCTAssertEqual(String(describing: $0), "save_global_object_write_outside_profile")
        }
        var supportedTimerRecord = Data(timerObject.prefix(nextTimerOffset))
        supportedTimerRecord[0] = 1
        supportedTimerRecord.replaceSubrange(22..<24, with: [1, 0, 0x6c, 0])
        let supportedFixedTimerOffset = fixedTimerOffset + 2
        supportedTimerRecord.replaceSubrange((supportedFixedTimerOffset + 13)..<(supportedFixedTimerOffset + 17),
                                             with: [0xff, 0, 0, 0])
        supportedTimerRecord.replaceSubrange((supportedFixedTimerOffset + 17)..<(supportedFixedTimerOffset + 21),
                                             with: [0xff, 0, 0, 0])
        supportedTimerRecord.replaceSubrange((supportedFixedTimerOffset + 21)..<(supportedFixedTimerOffset + 25),
                                             with: Data(repeating: 0, count: 4))
        func savedText(_ value: String) throws -> Data {
            var result = Data()
            let count = try XCTUnwrap(Int16(exactly: value.utf16.count))
            withUnsafeBytes(of: count.littleEndian) { result.append(contentsOf: $0) }
            result.append(try XCTUnwrap(value.data(using: .utf16LittleEndian)))
            return result
        }
        let callbackLabel = "@@Tick"
        let callbackLabelBytes = try savedText(callbackLabel)
        supportedTimerRecord.replaceSubrange((supportedFixedTimerOffset + 89)..<supportedTimerRecord.count,
                                             with: callbackLabelBytes + (try savedText("")))
        let activeTimerState = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + supportedTimerRecord
        let activeTemplatePayload = try XCTUnwrap(SaveVariableArrays.readCalVal(state: activeTimerState, at: 0)
            .summary(in: activeTimerState, at: 0).timerPayloads.first)
        XCTAssertEqual(activeTemplatePayload.interval, 25)
        XCTAssertEqual(activeTemplatePayload.elapsed, 7)
        XCTAssertEqual(activeTemplatePayload.enabledByte, 1)
        XCTAssertEqual(activeTemplatePayload.updateMask, 0xff)
        XCTAssertEqual(activeTemplatePayload.secondaryUpdateMask, 0xff)
        XCTAssertEqual(activeTemplatePayload.rawUpdateMode, 0)
        XCTAssertEqual(try activeTemplatePayload.callbackStrings[0].utf16Text(in: activeTimerState), callbackLabel)
        XCTAssertTrue(activeTemplatePayload.isSupportedEnabledCallbackTimer)
        let timerProgram = try ScriptProgram(ScriptDocument(data: Data("@@Tick\n\\ret\n".utf8),
                                                            relativePath: "timer-callback.s"))
        let callbackIndex = try timerProgram.label(callbackLabel)
        var liveTimerStorage = ScriptStorage()
        try liveTimerStorage.declare("l", category: "gvar", type: "timer")
        let liveTimerHandle = try XCTUnwrap(liveTimerStorage.timers.keys.first)
        liveTimerStorage.timers[liveTimerHandle] = .init(callback: (timerProgram, callbackIndex, callbackLabel),
            enabled: true, elapsed: 7, argument: "", interval: 25)
        let activeRoundTrip = try SaveVariableArrays.encodeCalValValues(template: activeTimerState,
                                                                         storage: liveTimerStorage)
        let activeArrays = try SaveVariableArrays.readCalVal(state: activeRoundTrip, at: 0)
        XCTAssertEqual(activeArrays.records.first?.textFields, ["l", "timer"])
        let activePayload = try XCTUnwrap(activeArrays.summary(in: activeRoundTrip, at: 0).timerPayloads.first)
        XCTAssertTrue(activePayload.isSupportedEnabledCallbackTimer)
        XCTAssertEqual(activePayload.elapsed, 7)
        XCTAssertEqual(try activePayload.callbackStrings[0].utf16Text(in: activeRoundTrip), callbackLabel)
        var restoredActiveTimer = ScriptStorage()
        XCTAssertEqual(try restoredActiveTimer.stageSavedEnabledCallbackTimers(activeArrays,
            state: activeRoundTrip, program: timerProgram), 1)
        let restoredHandle = try XCTUnwrap(restoredActiveTimer.timers.keys.first)
        XCTAssertEqual(restoredActiveTimer.timers[restoredHandle]?.elapsed, 7)
        XCTAssertEqual(restoredActiveTimer.timers[restoredHandle]?.callback?.label, callbackLabel)
        XCTAssertEqual(restoredActiveTimer.timers[restoredHandle]?.argument, "")
        XCTAssertEqual(try ScriptMachine.restoredScope("l", storage: restoredActiveTimer,
            frame: restoredActiveTimer.frames[0]), [restoredHandle])
        var buttonObject = Data(listObject.dropLast(20))
        buttonObject.replaceSubrange(24..<34, with: [4, 0, 115, 0, 98, 0, 116, 0, 110, 0])
        buttonObject += Data("objd".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0])
        let libraryOffset = buttonObject.count
        buttonObject += Data(repeating: 0, count: 0xA5E)
        buttonObject += Data([1, 0, 65, 0])
        buttonObject += Data(repeating: 0, count: 33 * 6 + 64 * 2 + 256)
        for _ in 0..<4 {
            buttonObject += Data("vgene\0\0\0".utf8) + Data([3, 0, 0, 0]) + Data(repeating: 0, count: 44)
        }
        buttonObject += Data(repeating: 0, count: 2 + 8 * 6 + 2)
        let fixedOffset = buttonObject.count
        buttonObject += Data(repeating: 0, count: 189)
        buttonObject.replaceSubrange((fixedOffset + 12)..<(fixedOffset + 28),
            with: [1, 0, 0, 0, 2, 0, 0, 0, 31, 0, 0, 0, 42, 0, 0, 0])
        buttonObject += Data([1, 0, 65, 0]) + Data(repeating: 0, count: 8)
        let buttonOffset = buttonObject.count
        buttonObject += Data(repeating: 0, count: 42)
        let buttonArray = try SaveVariableArrays(state: buttonObject, decodedOffset: 0)
        let button = try XCTUnwrap(buttonArray.summary(in: buttonObject, at: 0).buttonPayloads.first)
        XCTAssertEqual(button.imageLibraryOffset, libraryOffset)
        XCTAssertEqual(button.imageSource?.decodedOffset, libraryOffset + 0xA5E + 2)
        XCTAssertEqual(try button.imageSource?.utf16Text(in: buttonObject), "A")
        XCTAssertEqual(button.fixedRecordOffset, fixedOffset)
        XCTAssertEqual(button.drawableRectangle, [1, 2, 31, 42])
        XCTAssertEqual(button.stringOffsets, [189, 193, 195, 197, 199].map { fixedOffset + $0 })
        XCTAssertEqual(button.buttonRecordOffset, buttonOffset)
        XCTAssertEqual(button.userIntegerWords, [Int32](repeating: 0, count: 8))
        XCTAssertEqual(button.userIntegerReferences.count, 8)
        let buttonJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(button)) as? [String: Any])
        XCTAssertNil(buttonJSON["userIntegerWords"])
        XCTAssertNotNil(buttonJSON["userIntegerReferences"])
        XCTAssertNil(button.rawCheckByte) // Version zero is outside the v10 candidate.
        XCTAssertNil(button.rawLockByte)
        XCTAssertEqual(button.nextDecodedOffset, buttonObject.count)
        XCTAssertThrowsError(try SaveVariableArrays(state: Data(buttonObject.dropLast()), decodedOffset: 0))
        var messageObject = Data(buttonObject.prefix(buttonOffset))
        messageObject.replaceSubrange(24..<34, with: [3, 0, 109, 0, 115, 0, 103, 0])
        messageObject.replaceSubrange(22..<24, with: [1, 0, 109, 0])
        messageObject[fixedOffset + 0x44] = 1
        let messageArrays = try SaveVariableArrays(state: messageObject, decodedOffset: 0)
        let message = try XCTUnwrap(messageArrays.summary(in: messageObject, at: 0).messagePayloads.first)
        XCTAssertEqual(message.drawableRectangle, [1, 2, 31, 42])
        XCTAssertEqual(try message.imageSource?.utf16Text(in: messageObject), "A")
        XCTAssertEqual(message.rawTextCursor, 1)
        XCTAssertEqual(message.textStrings.count, 5)
        XCTAssertEqual(try message.textStrings[0].utf16Text(in: messageObject), "A")
        let plain = try message.primaryText(in: messageObject)
        XCTAssertEqual(plain.displayed, "A")
        XCTAssertEqual(plain.pending, "")
        XCTAssertEqual(message.nextDecodedOffset, messageObject.count)
        let rewrittenMessage = try SaveVariableArrays.replacingMessagePrimaryCandidate(in: messageObject,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, displayed: "你好[s,24,24]字", pending: "[rb,花,はな]")
        let rewrittenArrays = try SaveVariableArrays(state: rewrittenMessage, decodedOffset: 0)
        let rewrittenPayload = try XCTUnwrap(rewrittenArrays.summary(in: rewrittenMessage, at: 0).messagePayloads.first)
        let rewrittenText = try rewrittenPayload.primaryText(in: rewrittenMessage)
        XCTAssertEqual(rewrittenText.displayed, "你好[s,24,24]字")
        XCTAssertEqual(rewrittenText.pending, "[rb,花,はな]")
        XCTAssertEqual(rewrittenPayload.drawableRectangle, message.drawableRectangle)
        XCTAssertThrowsError(try SaveVariableArrays.replacingMessagePrimaryCandidate(in: messageObject,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, displayed: "[s,24", pending: ",24]"))
        var liveMessage = ScriptStorage.MessageObject()
        for text in ["你", "好[s,24,24]字"] {
            liveMessage.enqueueOutput(text, parsed: try ScriptStorage.MessageObject.parseOutput(text))
        }
        try liveMessage.commitOutput()
        let pendingText = "[rb,花,はな]"
        liveMessage.enqueueOutput(pendingText, parsed: try ScriptStorage.MessageObject.parseOutput(pendingText))
        let liveWritten = try SaveVariableArrays.replacingMessagePrimaryCandidate(in: messageObject,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, message: liveMessage)
        let livePayload = try XCTUnwrap(SaveVariableArrays(state: liveWritten, decodedOffset: 0)
            .summary(in: liveWritten, at: 0).messagePayloads.first)
        XCTAssertEqual(try livePayload.primaryText(in: liveWritten).displayed, "你好[s,24,24]字")
        XCTAssertEqual(try livePayload.primaryText(in: liveWritten).pending, pendingText)
        liveMessage.kinsokuWordLength = 3
        liveMessage.prohibitedLineStart = "、😀"
        liveMessage.prohibitedLineEnd = "（"
        liveMessage.ignoredReturnWords = "e\u{0301}"
        liveMessage.asEnabled = true
        liveMessage.textBounds = [-8, 3, 392, 203]
        liveMessage.textMargins = [5, 7]
        let layoutWritten = try SaveVariableArrays.replacingMessageLayoutCandidate(in: liveWritten,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, message: liveMessage)
        let layoutPayload = try XCTUnwrap(SaveVariableArrays(state: layoutWritten, decodedOffset: 0)
            .summary(in: layoutWritten, at: 0).messagePayloads.first)
        XCTAssertEqual(layoutPayload.rawKinsokuWordLength, 3)
        XCTAssertEqual(layoutPayload.rawAsEnabled, 1)
        XCTAssertEqual(layoutPayload.rawApEnabled, 0)
        XCTAssertEqual(layoutPayload.drawableRectangle, [-8, 3, 392, 203])
        XCTAssertEqual(layoutPayload.rawTextMargins, [5, 7])
        XCTAssertEqual(try layoutPayload.textStrings[2].utf16Text(in: layoutWritten), "、😀")
        XCTAssertEqual(try layoutPayload.textStrings[3].utf16Text(in: layoutWritten), "（")
        XCTAssertTrue(try layoutPayload.textStrings[4].utf16Text(in: layoutWritten).utf16.elementsEqual("e\u{0301}".utf16))
        XCTAssertEqual(try layoutPayload.primaryText(in: layoutWritten).pending, pendingText)
        liveMessage.textBounds = [0, 0, 4097, 100]
        XCTAssertThrowsError(try SaveVariableArrays.replacingMessageLayoutCandidate(in: messageObject,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, message: liveMessage))
        liveMessage.kinsokuWordLength = nil
        XCTAssertThrowsError(try SaveVariableArrays.replacingMessageLayoutCandidate(in: messageObject,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, message: liveMessage))
        liveMessage.pendingOutput.removeAll()
        XCTAssertThrowsError(try SaveVariableArrays.replacingMessagePrimaryCandidate(in: messageObject,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, message: liveMessage))
        XCTAssertThrowsError(try SaveVariableArrays(state: Data(messageObject.dropLast()), decodedOffset: 0))
        var surrogateMessage = messageObject
        surrogateMessage.replaceSubrange((fixedOffset + 189)..<(fixedOffset + 193),
                                         with: [2, 0, 0x3d, 0xd8, 0x00, 0xde])
        let surrogateArrays = try SaveVariableArrays(state: surrogateMessage, decodedOffset: 0)
        let surrogatePayload = try XCTUnwrap(surrogateArrays.summary(in: surrogateMessage, at: 0).messagePayloads.first)
        XCTAssertThrowsError(try surrogatePayload.primaryText(in: surrogateMessage))
        surrogateMessage[fixedOffset + 0x44] = 2
        let completeSurrogate = try SaveVariableArrays(state: surrogateMessage, decodedOffset: 0)
        let completePayload = try XCTUnwrap(completeSurrogate.summary(in: surrogateMessage, at: 0).messagePayloads.first)
        XCTAssertEqual(try completePayload.primaryText(in: surrogateMessage).displayed, "😀")
        var markupMessage = messageObject
        markupMessage[fixedOffset + 191] = UInt8(ascii: "[")
        let markupArrays = try SaveVariableArrays(state: markupMessage, decodedOffset: 0)
        let markupPayload = try XCTUnwrap(markupArrays.summary(in: markupMessage, at: 0).messagePayloads.first)
        XCTAssertThrowsError(try markupPayload.primaryText(in: markupMessage))
        var taggedMessage = messageObject
        let taggedText = "[s,24,24]A[rb,字,じ]"
        var taggedBytes = Data([UInt8(taggedText.utf16.count), 0])
        taggedBytes.append(try XCTUnwrap(taggedText.data(using: .utf16LittleEndian)))
        taggedMessage.replaceSubrange((fixedOffset + 189)..<(fixedOffset + 193), with: taggedBytes)
        taggedMessage[fixedOffset + 0x44] = UInt8("[s,24,24]A".utf16.count)
        let taggedArrays = try SaveVariableArrays(state: taggedMessage, decodedOffset: 0)
        let taggedPayload = try XCTUnwrap(taggedArrays.summary(in: taggedMessage, at: 0).messagePayloads.first)
        let tagged = try taggedPayload.primaryText(in: taggedMessage)
        XCTAssertEqual(tagged.displayedOutput.count, 2)
        guard case .ruby(let base, let reading) = try XCTUnwrap(tagged.pendingOutput.first) else {
            return XCTFail("expected pending ruby")
        }
        XCTAssertEqual(base, "字")
        XCTAssertEqual(reading, "じ")
        taggedMessage[fixedOffset + 0x44] = 2
        let splitArrays = try SaveVariableArrays(state: taggedMessage, decodedOffset: 0)
        let splitPayload = try XCTUnwrap(splitArrays.summary(in: taggedMessage, at: 0).messagePayloads.first)
        XCTAssertThrowsError(try splitPayload.primaryText(in: taggedMessage))
        var previewMessage = taggedMessage
        previewMessage[fixedOffset + 0x44] = UInt8("[s,24,24]A".utf16.count)
        previewMessage[fixedOffset + 0x8c] = 3
        previewMessage[fixedOffset + 0x9a] = 1
        previewMessage[fixedOffset + 0x9b] = 1
        for (reference, value) in zip(taggedPayload.textStrings[2...4], ["、", "（", "除"]).reversed() {
            let bytes = try XCTUnwrap(value.data(using: .utf16LittleEndian))
            var field = Data([UInt8(value.utf16.count), 0]); field.append(bytes)
            previewMessage.replaceSubrange((reference.decodedOffset - 2)..<(reference.decodedOffset + reference.length), with: field)
        }
        previewMessage[libraryOffset + 0x9f9] = 1
        previewMessage[libraryOffset + 0x9fa] = 1
        for offset in [0x959, 0x965, 0x971] { previewMessage[libraryOffset + offset] = 100 }
        let previewArrays = try SaveVariableArrays(state: previewMessage, decodedOffset: 0)
        let previewPayload = try XCTUnwrap(previewArrays.summary(in: previewMessage, at: 0).messagePayloads.first)
        let previewSource = ScriptLocation(sourceFile: "preview.png", sourceSHA256: String(repeating: "0", count: 64),
            byteOffset: 0, byteLength: 1, rangeSHA256: String(repeating: "0", count: 64), lineNumber: 1)
        let previewResource = ScriptStorage.SavedImageResource(location: previewSource, width: 1, height: 1,
            memberCount: 1, hasExtendedContainerMetadata: false)
        var previewStorage = ScriptStorage()
        XCTAssertEqual(try previewStorage.stageSavedMessagePreviews(previewArrays, state: previewMessage,
            resources: [previewPayload.decodedOffset: previewResource]), 1)
        let preview = try XCTUnwrap(previewStorage.messages.values.first)
        XCTAssertTrue(preview.enabled)
        XCTAssertEqual(preview.textBounds, [1, 2, 31, 42])
        XCTAssertEqual(preview.prohibitedLineStart, "、")
        XCTAssertEqual(preview.prohibitedLineEnd, "（")
        XCTAssertEqual(preview.ignoredReturnWords, "除")
        XCTAssertEqual(preview.kinsokuWordLength, 3)
        XCTAssertTrue(preview.asEnabled)
        XCTAssertTrue(preview.apEnabled)
        XCTAssertEqual(preview.committedOutput.count, 2)
        XCTAssertEqual(preview.pendingOutput.count, 1)
        XCTAssertEqual(preview.background, previewSource)
        var rejectedPreview = ScriptStorage()
        XCTAssertThrowsError(try rejectedPreview.stageSavedMessagePreviews(previewArrays, state: previewMessage, resources: [:]))
        XCTAssertTrue(rejectedPreview.messages.isEmpty)
        var movingMessage = previewMessage
        movingMessage[libraryOffset + 0x804] = 0
        movingMessage[libraryOffset + 0x80c] = 1
        movingMessage[libraryOffset + 0x894] = 30
        movingMessage[libraryOffset + 0x8ac] = 100
        let movingArrays = try SaveVariableArrays(state: movingMessage, decodedOffset: 0)
        let movingPayload = try XCTUnwrap(movingArrays.summary(in: movingMessage, at: 0).messagePayloads.first)
        let movingResource = ScriptStorage.SavedImageResource(location: previewSource, width: 1, height: 1,
            memberCount: 1, hasExtendedContainerMetadata: true, motionCount: 2)
        var movingPreview = ScriptStorage()
        XCTAssertEqual(try movingPreview.stageSavedMessagePreviews(movingArrays, state: movingMessage,
            resources: [movingPayload.decodedOffset: movingResource]), 1)
        let movingMessagePreview = try XCTUnwrap(movingPreview.messages.values.first)
        XCTAssertEqual(movingMessagePreview.backgroundSelectedMember, 1)
        XCTAssertEqual(movingMessagePreview.backgroundMotionStartTick, -30)
        movingMessage[libraryOffset + 0x810] = 1
        let unresolvedMotion = try SaveVariableArrays(state: movingMessage, decodedOffset: 0)
        var rejectedMotion = ScriptStorage()
        XCTAssertThrowsError(try rejectedMotion.stageSavedMessagePreviews(unresolvedMotion, state: movingMessage,
            resources: [movingPayload.decodedOffset: movingResource]))
        XCTAssertTrue(rejectedMotion.messages.isEmpty)
        movingMessage[libraryOffset + 0x810] = 0
        let textureOffset = libraryOffset + 0xa5e + 4
        movingMessage.replaceSubrange(textureOffset..<(textureOffset + 6), with: [1, 0, 84, 0, 0, 0, 0, 0])
        let texturedArrays = try SaveVariableArrays(state: movingMessage, decodedOffset: 0)
        let texturedPayload = try XCTUnwrap(texturedArrays.summary(in: movingMessage, at: 0).messagePayloads.first)
        var texturedResource = movingResource
        texturedResource.boundTextures = [0: previewSource]
        var texturedPreview = ScriptStorage()
        XCTAssertEqual(try texturedPreview.stageSavedMessagePreviews(texturedArrays, state: movingMessage,
            resources: [texturedPayload.decodedOffset: texturedResource]), 1)
        XCTAssertEqual(texturedPreview.messages.values.first?.backgroundBoundImages[0], previewSource)
        var baseButton = buttonObject
        baseButton.replaceSubrange(24..<34, with: [3, 0, 98, 0, 116, 0, 110, 0])
        baseButton.replaceSubrange(22..<24, with: [1, 0, 98, 0])
        let baseButtonArrays = try SaveVariableArrays(state: baseButton, decodedOffset: 0)
        XCTAssertEqual(try baseButtonArrays.summary(in: baseButton, at: 0).buttonPayloads.count, 1)
        var baseButtonStorage = ScriptStorage()
        XCTAssertEqual(try baseButtonStorage.stageSavedGlobalButtonIdentities(baseButtonArrays, savedState: baseButton), 1)
        guard case .object(let baseButtonHandle) = try baseButtonStorage.read("b") else { return XCTFail("expected button") }
        XCTAssertEqual(baseButtonStorage.visualObjectTypes[baseButtonHandle], "btn")
        XCTAssertFalse(baseButtonStorage.buttonIsKnownUnlocked(baseButtonHandle))
        XCTAssertThrowsError(try baseButtonStorage.requireKnownSavedButtonStatesForAdoption()) {
            XCTAssertEqual(String(describing: $0), "saved_button_state_unverified")
        }
        for (command, issue) in [("?lk", "saved_button_lock_unverified"), ("?ck", "saved_button_check_unverified")] {
            let source = Data("\\scp,b[0]\n\\\(command)\n".utf8)
            let program = try ScriptProgram(ScriptDocument(data: source, relativePath: "unknown-button-state.s"))
            var machine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: program, index: 0,
                storage: baseButtonStorage, repository: nil, wait: nil, maximumSteps: 100,
                retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
                imageExtendedValues: nil, imageMotionNames: nil))
            try machine.run()
            XCTAssertEqual(machine.phase, .stopped)
            XCTAssertEqual(machine.stopReason, issue)
        }
        let resetSource = Data("\\gvar,int,LockValue,CheckValue\n\\scp,b[0]\n\\lk,0\n\\?lk\n\\cal,LockValue=ResultInt[0]\n\\ck,0\n\\?ck\n\\cal,CheckValue=ResultInt[0]\n\\wait,1\n".utf8)
        let resetProgram = try ScriptProgram(ScriptDocument(data: resetSource, relativePath: "reset-button-state.s"))
        var resetMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: resetProgram, index: 0,
            storage: baseButtonStorage, repository: nil, wait: nil, maximumSteps: 100,
            retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
            imageExtendedValues: nil, imageMotionNames: nil))
        try resetMachine.run()
        XCTAssertEqual(resetMachine.phase, .waiting)
        XCTAssertEqual(try resetMachine.value(named: "LockValue"), .integer(0))
        XCTAssertEqual(try resetMachine.value(named: "CheckValue"), .integer(0))

        var baseImage = Data(buttonObject.prefix(fixedOffset))
        baseImage.replaceSubrange(24..<34, with: [3, 0, 105, 0, 109, 0, 103, 0])
        baseImage.replaceSubrange(22..<24, with: [1, 0, 105, 0])
        let baseImageArrays = try SaveVariableArrays(state: baseImage, decodedOffset: 0)
        XCTAssertEqual(try baseImageArrays.summary(in: baseImage, at: 0).imagePayloads.count, 1)
        let basePayload = try XCTUnwrap(baseImageArrays.summary(in: baseImage, at: 0).imagePayloads.first)
        XCTAssertFalse(SaveVariableArrays.ImagePayload.hasVerifiedEmptyFileResource(
            source: basePayload.imageSource, textureSlots: basePayload.textureSlots))
        XCTAssertTrue(SaveVariableArrays.ImagePayload.hasVerifiedEmptyFileResource(source: nil, textureSlots: []))
        XCTAssertFalse(SaveVariableArrays.ImagePayload.hasVerifiedEmptyFileResource(source: nil,
            textureSlots: [.init(index: 0, name: nil, embeddedOffset: 0, embeddedLength: 0)]))
        XCTAssertTrue(SaveVariableArrays.MessagePayload.hasVerifiedEmptyFileResource(source: nil, textureSlots: []))
        XCTAssertFalse(SaveVariableArrays.MessagePayload.hasVerifiedEmptyFileResource(source: nil,
            textureSlots: [.init(index: 0, name: nil, embeddedOffset: 0, embeddedLength: 0)]))
        var timedImage = baseImage
        let imageFixed = basePayload.fixedRecord.decodedOffset
        timedImage.replaceSubrange((imageFixed + 4)..<(imageFixed + 0x804), with: Data(repeating: 0, count: 0x800))
        func storeFloatWord(_ value: Float, at offset: Int) {
            var word = value.bitPattern.littleEndian
            withUnsafeBytes(of: &word) {
                timedImage.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        storeFloatWord(7, at: imageFixed + 4)
        storeFloatWord(1, at: imageFixed + 0x400) // Last time word.
        storeFloatWord(255, at: imageFixed + 0x404)
        storeFloatWord(2, at: imageFixed + 0x800) // Last auxiliary word.
        let timing = try XCTUnwrap(SaveVariableArrays(state: timedImage, decodedOffset: 0)
            .summary(in: timedImage, at: 0).imagePayloads.first?.layerTiming)
        XCTAssertEqual(timing.savedTimeWords.decodedOffset, imageFixed + 4)
        XCTAssertEqual(timing.savedAuxiliaryWords.decodedOffset, imageFixed + 0x404)
        XCTAssertEqual(timing.savedTimeWords.length, 1024)
        XCTAssertEqual(timing.savedAuxiliaryWords.length, 1024)
        XCTAssertEqual(timing.nonzeroTimeCount, 2)
        XCTAssertEqual(timing.nonzeroAuxiliaryCount, 2)
        XCTAssertEqual(timing.restoreStatus, .inferred)
        XCTAssertEqual(timing.timeWords.count, 256)
        XCTAssertEqual(timing.auxiliaryWords.count, 256)
        XCTAssertEqual(timing.timeWords[0], Int32(bitPattern: Float(7).bitPattern))
        XCTAssertEqual(timing.timeWords[255], Int32(bitPattern: Float(1).bitPattern))
        XCTAssertEqual(timing.auxiliaryWords[0], Int32(bitPattern: Float(255).bitPattern))
        XCTAssertEqual(timing.auxiliaryWords[255], Int32(bitPattern: Float(2).bitPattern))
        let timingJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(timing)) as? [String: Any])
        XCTAssertNil(timingJSON["timeWords"])
        XCTAssertNil(timingJSON["auxiliaryWords"])
        XCTAssertEqual(timing.savedTimeWords.sha256, Data(timedImage[(imageFixed + 4)..<(imageFixed + 0x404)]).sha256Hex)
        XCTAssertEqual(timing.savedAuxiliaryWords.sha256, Data(timedImage[(imageFixed + 0x404)..<(imageFixed + 0x804)]).sha256Hex)
        let timingSource = Data("saved-layer-fixture".utf8)
        let timingLocation = ScriptLocation(sourceFile: "saved-layer.b", sourceSHA256: timingSource.sha256Hex,
            byteOffset: 0, byteLength: timingSource.count, rangeSHA256: timingSource.sha256Hex, lineNumber: 1)
        let timingRecipeJSON = """
        [{"container_sha256":"\(timingSource.sha256Hex)","offset":0,"length":\(timingSource.count),"sha256":"\(timingSource.sha256Hex)",
          "motion_timelines":{"0":[
            [{"time":0,"type":4,"offset":0},{"time":5,"type":4,"offset":1}],
            [{"time":0,"type":4,"offset":2},{"time":5,"type":4,"offset":3}]]}}]
        """
        let timingRecipe = try JSONDecoder().decode(ScriptImageRecipe.self, from: Data(timingRecipeJSON.utf8))
        let timingKeys = try XCTUnwrap(timingRecipe.motionKeysAtSavedLayerTimesCandidate(
            timingLocation, selectedMember: 0, layerTimes: timing.timeWords))
        XCTAssertEqual(timingKeys.map(\.offset), [1, 2])
        let positionedImage = try SaveVariableArrays.replacingImagePlacementCandidate(in: baseImage,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0,
            placement: SIMD3(210, 92, 110), scale: SIMD3(80, 120, 100))
        let positionedPayload = try XCTUnwrap(SaveVariableArrays(state: positionedImage, decodedOffset: 0)
            .summary(in: positionedImage, at: 0).imagePayloads.first)
        XCTAssertEqual(positionedPayload.staticPlacement, SIMD3(210, 92, 110))
        XCTAssertEqual(positionedPayload.staticScale, SIMD3(80, 120, 100))
        XCTAssertThrowsError(try SaveVariableArrays.replacingImagePlacementCandidate(in: baseImage,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0,
            placement: SIMD3(0, 0, 0), scale: SIMD3(100, 100, 99)))
        var baseImageStorage = ScriptStorage()
        XCTAssertEqual(try baseImageStorage.stageSavedGlobalImageIdentities(baseImageArrays), 1)
        guard case .object(let baseImageHandle) = try baseImageStorage.read("i") else { return XCTFail("expected image") }
        XCTAssertEqual(baseImageStorage.visualObjectTypes[baseImageHandle], "img")

        var integerImage = baseImage
        XCTAssertEqual(basePayload.userIntegerReferences.count, 8)
        for (reference, value): (SaveReaderCursor.Reference, Int32) in zip(basePayload.userIntegerReferences, [37, -12, 3, 9, 41, -42, 43, -44]) {
            integerImage.replaceSubrange(reference.decodedOffset..<(reference.decodedOffset + 4),
                with: withUnsafeBytes(of: value.littleEndian) { Data($0) })
        }
        let imageUserString = try XCTUnwrap(basePayload.userStrings.first)
        integerImage.replaceSubrange((imageUserString.decodedOffset - 2)..<(imageUserString.decodedOffset + imageUserString.length),
            with: Data([5, 0]) + (try XCTUnwrap("hello".data(using: .utf16LittleEndian))))
        let integerArrays = try SaveVariableArrays(state: integerImage, decodedOffset: 0)
        let integerPayload = try XCTUnwrap(integerArrays.summary(in: integerImage, at: 0).imagePayloads.first)
        XCTAssertEqual(Array(integerPayload.userIntegerWords.prefix(4)), [37, -12, 3, 9])
        let integerJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(integerPayload)) as? [String: Any])
        XCTAssertNil(integerJSON["userIntegerWords"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(integerPayload), as: UTF8.self).contains("hello"))
        let rewrittenIntegerImage = try SaveVariableArrays.replacingImageUserIntegersCandidate(in: integerImage,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, values: [-2, 1024, 0, Int32.min])
        let rewrittenIntegerPayload = try XCTUnwrap(SaveVariableArrays(state: rewrittenIntegerImage, decodedOffset: 0)
            .summary(in: rewrittenIntegerImage, at: 0).imagePayloads.first)
        XCTAssertEqual(rewrittenIntegerPayload.userIntegerWords, [-2, 1024, 0, Int32.min, 41, -42, 43, -44])
        let writableOffsets = Set(integerPayload.userIntegerReferences.prefix(4).flatMap { $0.decodedOffset..<($0.decodedOffset + 4) })
        XCTAssertTrue(integerImage.indices.allSatisfy { writableOffsets.contains($0) || integerImage[$0] == rewrittenIntegerImage[$0] })
        XCTAssertThrowsError(try SaveVariableArrays.replacingImageUserIntegersCandidate(in: integerImage,
            decodedOffset: 0, recordIndex: 0, elementIndex: 0, values: [1]))
        var integerStorage = ScriptStorage()
        XCTAssertThrowsError(try integerStorage.stageSavedGlobalImageIdentities(integerArrays))
        XCTAssertEqual(try integerStorage.stageSavedGlobalImageIdentities(integerArrays, savedState: integerImage), 1)
        let integerSource = Data("\\gvar,int,A,B,C,D\n\\gvar,str,Before,After\n\\scp,i\n\\?ui\n\\cal,A=ResultInt[0]\n\\cal,B=ResultInt[1]\n\\ui,,42\n\\?ui\n\\cal,C=ResultInt[1]\n\\cal,D=ResultInt[3]\n\\?us\n\\cal,Before=ResultStr[0]\n\\us,\"new\"\n\\?us\n\\cal,After=ResultStr[0]\n\\wait,1\n".utf8)
        let integerProgram = try ScriptProgram(ScriptDocument(data: integerSource, relativePath: "saved-image-user-integers.s"))
        let integerIndex = try XCTUnwrap(integerProgram.document.records.firstIndex { $0.kind == .command })
        var integerMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: integerProgram,
            index: integerIndex, storage: integerStorage, repository: nil, wait: nil, maximumSteps: 100,
            retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
            imageExtendedValues: nil, imageMotionNames: nil))
        try integerMachine.run()
        XCTAssertEqual(integerMachine.phase, .waiting)
        for (name, value): (String, Int32) in [("A", 37), ("B", -12), ("C", 42), ("D", 9)] {
            XCTAssertEqual(try integerMachine.value(named: name), .integer(value))
        }
        XCTAssertEqual(try integerMachine.value(named: "Before"), .string("hello"))
        XCTAssertEqual(try integerMachine.value(named: "After"), .string("new"))

        var fadingImage = Data(buttonObject.prefix(fixedOffset))
        fadingImage.replaceSubrange(24..<34, with: [4, 0, 115, 0, 105, 0, 109, 0, 103, 0])
        fadingImage.replaceSubrange(22..<24, with: [1, 0, 105, 0])
        let imageLibraryOffset = libraryOffset + 2 // One UTF-16 unit added for the variable name.
        for (offset, value): (Int, UInt8) in [(0x9c1, 0), (0x9c5, 200), (0x9c9, 25), (0x9cd, 100)] {
            fadingImage[imageLibraryOffset + offset] = value
        }
        fadingImage[imageLibraryOffset + 0x804] = 1
        fadingImage[imageLibraryOffset + 4] = 7
        fadingImage[imageLibraryOffset + 0x894] = 25
        fadingImage[imageLibraryOffset + 0x810] = 3
        fadingImage[imageLibraryOffset + 0x80c] = 1
        fadingImage[imageLibraryOffset + 0x814] = 50
        fadingImage[imageLibraryOffset + 0x8ac] = 50
        fadingImage[imageLibraryOffset + 0x9ed] = 100
        fadingImage[imageLibraryOffset + 0x915] = 42
        for offset in [0x959, 0x965, 0x971] { fadingImage[imageLibraryOffset + offset] = 100 }
        fadingImage[imageLibraryOffset + 0x9f9] = 1
        fadingImage[imageLibraryOffset + 0x9fa] = 0
        var imageStorage = ScriptStorage()
        let imageArrays = try SaveVariableArrays(state: fadingImage, decodedOffset: 0)
        let parsedImage = try XCTUnwrap(imageArrays.summary(in: fadingImage, at: 0).imagePayloads.first)
        XCTAssertEqual(parsedImage.fixedRecord.decodedOffset, imageLibraryOffset)
        XCTAssertEqual(parsedImage.opacityTransition?.remaining, 25)
        XCTAssertEqual(parsedImage.staticPlacement?.x, 42)
        XCTAssertEqual(parsedImage.rawActionIndex, 1)
        XCTAssertEqual(parsedImage.rawActionClockRemainder, 3)
        XCTAssertEqual(parsedImage.drawGate, 1)
        XCTAssertEqual(parsedImage.enableFlag, 0)
        let raster = ScriptLocation(sourceFile: "fixture.png", sourceSHA256: fadingImage.sha256Hex,
                                    byteOffset: 0, byteLength: fadingImage.count,
                                    rangeSHA256: fadingImage.sha256Hex, lineNumber: 1)
        XCTAssertEqual(try imageStorage.stageSavedGlobalImageIdentities(imageArrays,
            resources: [parsedImage.decodedOffset: .init(location: raster, width: 28, height: 25,
                memberCount: 2, hasExtendedContainerMetadata: true, motionCount: 2, motionUpdateThreshold: 8)],
            savedState: fadingImage), 1)
        guard case .object(let imageHandle) = try imageStorage.readIndexed("i", 0) else {
            return XCTFail("Expected a restored image identity")
        }
        var image = try XCTUnwrap(imageStorage.images[imageHandle])
        XCTAssertEqual(image.resource, raster)
        XCTAssertEqual(image.width, 28)
        XCTAssertEqual(image.height, 25)
        XCTAssertEqual(image.memberCount, 2)
        XCTAssertEqual(image.selectedMember, 1)
        XCTAssertEqual(image.motionElapsedHundredths(at: 0), 2500)
        let sevenRuntimeBits = Int32(bitPattern: Float(7).bitPattern)
        XCTAssertEqual(image.savedLayerTimeSnapshot?.times.first, sevenRuntimeBits)
        let savedPreviewProgram = try ScriptProgram(ScriptDocument(data: Data("\\wait,1\n".utf8), relativePath: "saved-preview.s"))
        let savedPreview = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: savedPreviewProgram, index: 0,
            storage: imageStorage, repository: nil, wait: nil, maximumSteps: 100, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        XCTAssertEqual(savedPreview.staticImageLayers.first?.savedLayerTimeCandidate?.first, sevenRuntimeBits)
        var advancedPreview = savedPreview
        advancedPreview.advanceVisualClock(ticks: 1)
        XCTAssertEqual(advancedPreview.staticImageLayers.first?.savedLayerTimeCandidate?.first, sevenRuntimeBits)
        var resumedPreview = savedPreview
        try resumedPreview.run()
        XCTAssertNil(resumedPreview.staticImageLayers.first?.savedLayerTimeCandidate)
        var frozenSample: Int32?
        let frozenContinuation = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: savedPreviewProgram, index: 0, storage: imageStorage,
            drawScene: { machine, pass in
                if case .frozenLayerScene = pass {
                    XCTAssertEqual(machine.executedSteps, 0)
                    frozenSample = machine.staticImageLayers.first?.savedLayerTimeCandidate?.first
                    return (.init(status: .unsupported, issue: "frozen_candidate"), nil)
                }
                return (.init(status: .inferred), nil)
            }, frozenLayerPreview: true, limit: 16))
        XCTAssertEqual(frozenSample, sevenRuntimeBits)
        XCTAssertEqual(frozenContinuation.frozenSceneDraw?.status, .unsupported)
        XCTAssertEqual(frozenContinuation.frozenSceneDraw?.issue, "frozen_candidate")
        var videoImage = fadingImage
        videoImage[imageLibraryOffset + 0x804] = 0
        videoImage[imageLibraryOffset + 0x810] = 100
        videoImage[imageLibraryOffset + 0x814] = 0
        videoImage[imageLibraryOffset + 0x898] = 25
        videoImage[imageLibraryOffset + 0x80c] = 0
        videoImage[imageLibraryOffset + 0x8ac] = 100
        videoImage[imageLibraryOffset + 0x8f1] = 50
        videoImage[imageLibraryOffset + 0x8f5] = 75
        videoImage[imageLibraryOffset + 0x8a0] = 1
        videoImage[imageLibraryOffset + 0x8bd] = 1
        videoImage[imageLibraryOffset + 0x8c1] = 16
        videoImage[imageLibraryOffset + 0x8cd] = 90
        videoImage[imageLibraryOffset + 0x9b9] = 2
        let videoArrays = try SaveVariableArrays(state: videoImage, decodedOffset: 0)
        let videoPayload = try XCTUnwrap(videoArrays.summary(in: videoImage, at: 0).imagePayloads.first)
        var videoStorage = ScriptStorage()
        XCTAssertEqual(try videoStorage.stageSavedGlobalImageIdentities(videoArrays,
            resources: [videoPayload.decodedOffset: .init(location: raster, width: 28, height: 25,
                memberCount: 1, hasExtendedContainerMetadata: false, isTheoraResource: true, motionCount: 1)]), 1)
        guard case .object(let videoHandle) = try videoStorage.readIndexed("i", 0) else {
            return XCTFail("Expected a restored video identity")
        }
        let video = try XCTUnwrap(videoStorage.images[videoHandle])
        XCTAssertTrue(video.isTheoraResource)
        XCTAssertEqual(video.inputMask, 1)
        XCTAssertEqual(video.outputMask, 16)
        XCTAssertEqual(video.tabOrder, 90)
        XCTAssertEqual(video.savedLayerTimeSnapshot?.times.first, sevenRuntimeBits)
        XCTAssertEqual(video.savedLayerTimeSnapshot?.visualTick, videoStorage.visualTicks)
        XCTAssertEqual(video.selectedMember, 0)
        XCTAssertEqual(video.motionElapsedHundredths(at: 0), 2500)
        XCTAssertEqual(video.motionElapsedHundredths(at: 10), 3500)
        videoStorage.images[videoHandle]?.enabled = true
        var videoPreview = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: savedPreviewProgram, index: 0,
            storage: videoStorage, repository: nil, wait: nil, maximumSteps: 100, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        XCTAssertEqual(videoPreview.staticImageLayers.first?.researchVideoLayerTicks, 7)
        XCTAssertEqual(videoPreview.staticImageLayers.first?.alignmentXPercent, 50)
        XCTAssertEqual(videoPreview.staticImageLayers.first?.alignmentYPercent, 75)
        XCTAssertEqual(videoPreview.staticImageLayers.first?.drawChannel, 1)
        XCTAssertEqual(videoPreview.staticImageLayers.first?.textureFilter, 2)
        videoPreview.advanceVisualClock(ticks: 1)
        XCTAssertNil(videoPreview.staticImageLayers.first?.researchVideoLayerTicks)
        var invalidVideo = videoImage
        invalidVideo[imageLibraryOffset + 0x810] = 1
        let invalidVideoArrays = try SaveVariableArrays(state: invalidVideo, decodedOffset: 0)
        var invalidVideoStorage = ScriptStorage()
        XCTAssertThrowsError(try invalidVideoStorage.stageSavedGlobalImageIdentities(invalidVideoArrays,
            resources: [videoPayload.decodedOffset: .init(location: raster, width: 28, height: 25,
                memberCount: 1, hasExtendedContainerMetadata: false, isTheoraResource: true, motionCount: 1)]))
        XCTAssertTrue(invalidVideoStorage.images.isEmpty)
        image.advanceRestoredMotion(ticks: 9)
        XCTAssertEqual(image.motionElapsedHundredths(at: 9), 2500)
        image.advanceRestoredMotion(ticks: 1)
        XCTAssertEqual(image.motionElapsedHundredths(at: 10), 3300)
        XCTAssertTrue(image.hasExtendedContainerMetadata)
        XCTAssertTrue(image.isDrawable)
        XCTAssertFalse(image.enabled)
        XCTAssertEqual(image.presentedOpacity, 150)
        image.advanceOpacity(ticks: 25)
        XCTAssertEqual(image.presentedOpacity, 200)
        XCTAssertNil(image.opacityEndpoint)
        var malformedFade = fadingImage
        malformedFade[imageLibraryOffset + 0x9c2] = 1
        let malformedArrays = try SaveVariableArrays(state: malformedFade, decodedOffset: 0)
        var rejectedStorage = ScriptStorage()
        XCTAssertThrowsError(try rejectedStorage.stageSavedGlobalImageIdentities(malformedArrays)) {
            XCTAssertEqual(String(describing: $0), "saved_drawable_image_opacity_unrestored:\(parsedImage.decodedOffset)")
        }
        XCTAssertTrue(rejectedStorage.images.isEmpty)
        var unmodeledTransform = fadingImage
        unmodeledTransform[imageLibraryOffset + 0x929] = 1
        let transformArrays = try SaveVariableArrays(state: unmodeledTransform, decodedOffset: 0)
        XCTAssertThrowsError(try rejectedStorage.stageSavedGlobalImageIdentities(transformArrays)) {
            XCTAssertEqual(String(describing: $0), "saved_drawable_image_scale_or_transform_unrestored:\(parsedImage.decodedOffset)")
        }
        XCTAssertTrue(rejectedStorage.images.isEmpty)
        var invalidPlacement = fadingImage
        invalidPlacement[imageLibraryOffset + 0x918] = 2
        let invalidPlacementArrays = try SaveVariableArrays(state: invalidPlacement, decodedOffset: 0)
        XCTAssertThrowsError(try rejectedStorage.stageSavedGlobalImageIdentities(invalidPlacementArrays)) {
            XCTAssertEqual(String(describing: $0), "saved_drawable_image_placement_unrestored:\(parsedImage.decodedOffset)")
        }
        XCTAssertTrue(rejectedStorage.images.isEmpty)
        var movingImage = fadingImage
        movingImage[imageLibraryOffset + 0x9ee] = 8 // Duration 2148; the final two ticks sample the destination.
        movingImage[imageLibraryOffset + 0x9e9] = 25
        movingImage[imageLibraryOffset + 0x909] = 11
        for offset in [0x955, 0x959, 0x961, 0x965, 0x96d, 0x971] {
            movingImage[imageLibraryOffset + offset] = 100
        }
        movingImage[imageLibraryOffset + 0x955] = 75
        movingImage[imageLibraryOffset + 0x959] = 125
        let moving = try SaveVariableArrays(state: movingImage, decodedOffset: 0)
        var movingStorage = ScriptStorage()
        XCTAssertEqual(try movingStorage.stageSavedGlobalImageIdentities(moving), 1)
        guard case .object(let movingHandle) = try movingStorage.readIndexed("i", 0) else {
            return XCTFail("Expected a moving image identity")
        }
        XCTAssertEqual(movingStorage.images[movingHandle]?.placement, [11, 0, 0])
        XCTAssertEqual(movingStorage.images[movingHandle]?.transform?.scale, [75, 100, 100])
        XCTAssertEqual(movingStorage.placementTransitions[movingHandle]?.destination, [42, 0, 0])
        XCTAssertEqual(movingStorage.placementTransitions[movingHandle]?.duration, 23)
        XCTAssertEqual(movingStorage.placementTransitions[movingHandle]?.savedMode, 0)
        movingImage[imageLibraryOffset + 0x9fd] = 1
        let linear = try SaveVariableArrays(state: movingImage, decodedOffset: 0)
        let sampled = try XCTUnwrap(linear.summary(in: movingImage, at: 0).imagePayloads.first?.activePlacement)
        XCTAssertEqual(sampled.mode, 1)
        XCTAssertEqual(try linear.summary(in: movingImage, at: 0).imagePayloads.first?.rawPlacementMode, 1)
        var restoredLinear = ScriptStorage()
        XCTAssertEqual(try restoredLinear.stageSavedGlobalImageIdentities(linear), 1)
        guard case .object(let linearHandle) = try restoredLinear.readIndexed("i", 0) else {
            return XCTFail("Expected a restored image identity")
        }
        XCTAssertEqual(restoredLinear.images[linearHandle]?.savedPlacementMode, 1)
        XCTAssertEqual(sampled.remaining, 25)
        XCTAssertEqual(sampled.duration, 2148)
        XCTAssertEqual(sampled.destinationScale.x, 125)
        let midpoint = ScriptStorage.PlacementTransition(destination: [42, 0, 0],
            duration: sampled.duration, elapsed: sampled.duration / 2, savedMode: sampled.mode)
        XCTAssertEqual(midpoint.sampleSavedAxis(from: 75, to: sampled.destinationScale.x), 100)
        XCTAssertEqual(midpoint.sampleSavedAxis(from: 10, to: 11), 10)
        XCTAssertEqual(midpoint.sampleAxis(from: 51, to: 100), 75.5)
        movingImage[imageLibraryOffset + 0x9ed] = 100
        movingImage[imageLibraryOffset + 0x9ee] = 0
        movingImage[imageLibraryOffset + 0x9e9] = 50
        movingImage[imageLibraryOffset + 0x955] = 51
        movingImage[imageLibraryOffset + 0x959] = 100
        let fractionalArrays = try SaveVariableArrays(state: movingImage, decodedOffset: 0)
        var fractionalStorage = ScriptStorage()
        XCTAssertEqual(try fractionalStorage.stageSavedGlobalImageIdentities(fractionalArrays,
            resources: [parsedImage.decodedOffset: .init(location: raster, width: 28, height: 25,
                memberCount: 1, hasExtendedContainerMetadata: false, motionCount: nil, motionUpdateThreshold: nil)]), 1)
        let resumeProgram = try ScriptProgram(ScriptDocument(data: Data("\\wait,1\n".utf8), relativePath: "resume.s"))
        let resumed = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: resumeProgram, index: 0,
            storage: fractionalStorage, repository: nil, wait: 1, maximumSteps: 10, retainFullTrace: false,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil))
        let resumedLayer = try XCTUnwrap(resumed.staticImageLayers.first)
        XCTAssertEqual(resumedLayer.fractionalScalePercent, SIMD2<Float>(75.5, 100))
        XCTAssertTrue(resumedLayer.unappliedTransform)
        fadingImage[imageLibraryOffset + 0xa42] = 1
        let repeating = try SaveVariableArrays(state: fadingImage, decodedOffset: 0)
        var repeatingStorage = ScriptStorage()
        XCTAssertEqual(try repeatingStorage.stageSavedGlobalImageIdentities(repeating), 1)
        guard case .object(let repeatingHandle) = try repeatingStorage.readIndexed("i", 0) else {
            return XCTFail("Expected a repeating image identity")
        }
        var repeatingImage = try XCTUnwrap(repeatingStorage.images[repeatingHandle])
        repeatingImage.advanceOpacity(ticks: 25)
        XCTAssertEqual(repeatingImage.presentedOpacity, 200)
        XCTAssertEqual(repeatingImage.opacityEndpoint?.repeats, 1)
        repeatingImage.advanceOpacity(ticks: 1)
        XCTAssertEqual(repeatingImage.opacityEndpoint?.remaining, 99)
        XCTAssertEqual(repeatingImage.opacityEndpoint?.repeats, 0)
        buttonObject.replaceSubrange(22..<24, with: [1, 0, 98, 0])
        let buttonArrays = try SaveVariableArrays(state: buttonObject, decodedOffset: 0)
        guard case .objectText(let buttonElements) = buttonArrays.records[0].values else {
            return XCTFail("Expected saved button records")
        }
        let userSlot = try XCTUnwrap(buttonElements.first?.buttonPayload?.userStrings.first)
        let buttonPayload = try XCTUnwrap(buttonElements.first?.buttonPayload)
        for (reference, value) in zip(buttonPayload.userIntegerReferences, [Int32(37), -12, 3, 9]) {
            buttonObject.replaceSubrange(reference.decodedOffset..<(reference.decodedOffset + 4),
                with: withUnsafeBytes(of: value.littleEndian) { Data($0) })
        }
        buttonObject[buttonPayload.imageLibraryOffset + 0x9fa] = 1
        buttonObject[buttonPayload.buttonRecordOffset] = 10
        buttonObject[buttonPayload.buttonRecordOffset + 8] = 2
        buttonObject[buttonPayload.buttonRecordOffset + 9] = 7
        let geometry: [(Int, Int32)] = [(0x915, 320), (0x919, 240), (0x91d, 8),
                                        (0x959, 80), (0x965, 90), (0x971, 100)]
        for (offset, value) in geometry {
            let start = buttonPayload.imageLibraryOffset + offset
            buttonObject.replaceSubrange(start..<(start + 4),
                with: withUnsafeBytes(of: value.littleEndian) { Data($0) })
        }
        let buttonResource = ScriptModuleReference(logicalPath: "button.png", sourceFile: "button.png",
            sourceSHA256: Data([1]).sha256Hex).wholeFileLocation(byteLength: 1)
        let hoverTexture = ScriptModuleReference(logicalPath: "hover.png", sourceFile: "hover.png",
            sourceSHA256: Data([2]).sha256Hex).wholeFileLocation(byteLength: 1)
        let label = "@@Click"
        buttonObject.replaceSubrange((userSlot.decodedOffset - 2)..<userSlot.decodedOffset,
            with: Data([UInt8(label.utf16.count), 0]) + (try XCTUnwrap(label.data(using: .utf16LittleEndian))))
        let clickProgram = try ScriptProgram(ScriptDocument(data: Data("@@Click\n\\clk\n".utf8),
            relativePath: "button-target.s"))
        var buttonStorage = ScriptStorage()
        XCTAssertEqual(try buttonStorage.stageSavedGlobalButtonIdentities(
            SaveVariableArrays(state: buttonObject, decodedOffset: 0),
            resources: [buttonPayload.decodedOffset: buttonResource],
            textures: [buttonPayload.decodedOffset: [1: hoverTexture]], savedState: buttonObject, program: clickProgram), 1)
        XCTAssertEqual(try buttonStorage.buttonArrayCount("b"), 1)
        XCTAssertThrowsError(try buttonStorage.requireKnownSavedButtonStatesForAdoption()) {
            XCTAssertEqual(String(describing: $0), "saved_button_text_unverified")
        }
        if case .object(let handle) = try buttonStorage.readIndexed("b", 0) {
            XCTAssertEqual(buttonStorage.drawableRectangles[handle], [1, 2, 31, 42])
            XCTAssertEqual(buttonStorage.buttonUserStrings[handle]?[0], label)
            XCTAssertEqual(buttonStorage.buttonCheckVisual[handle], 2)
            XCTAssertEqual(buttonStorage.buttonLocks[handle], 7)
            XCTAssertEqual(buttonStorage.buttonUserIntegers[handle], [0: 37, 1: -12, 2: 3, 3: 9])
            let checkSource = Data("\\gvar,int,CheckValue,LockValue,User0,User1,User2,User3\n\\scp,b[0]\n\\?ck\n\\cal,CheckValue=ResultInt[0]\n\\?lk\n\\cal,LockValue=ResultInt[0]\n\\?ui\n\\cal,User0=ResultInt[0]\n\\cal,User1=ResultInt[1]\n\\cal,User2=ResultInt[2]\n\\cal,User3=ResultInt[3]\n\\wait,1\n".utf8)
            let checkProgram = try ScriptProgram(ScriptDocument(data: checkSource, relativePath: "saved-button-check.s"))
            let checkIndex = try XCTUnwrap(checkProgram.document.records.firstIndex { $0.kind == .command })
            var checkMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: checkProgram,
                index: checkIndex, storage: buttonStorage, repository: nil, wait: nil, maximumSteps: 100,
                retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
                imageExtendedValues: nil, imageMotionNames: nil))
            try checkMachine.run()
            XCTAssertEqual(checkMachine.phase, .waiting)
            XCTAssertEqual(try checkMachine.value(named: "CheckValue"), .integer(1))
            XCTAssertEqual(try checkMachine.value(named: "LockValue"), .integer(1))
            XCTAssertEqual(try checkMachine.value(named: "User0"), .integer(37))
            XCTAssertEqual(try checkMachine.value(named: "User1"), .integer(-12))
            XCTAssertEqual(try checkMachine.value(named: "User2"), .integer(3))
            XCTAssertEqual(try checkMachine.value(named: "User3"), .integer(9))
            let lockedLayer = try XCTUnwrap(checkMachine.staticImageLayers.first { $0.id == handle })
            XCTAssertNil(lockedLayer.hoverResource)
            XCTAssertEqual(buttonStorage.buttonScriptTargets[handle], label)
            XCTAssertTrue(buttonStorage.enabledButtons.contains(handle))
            XCTAssertEqual(buttonStorage.buttonPlacement[handle], [320, 240, 8])
            XCTAssertEqual(buttonStorage.savedButtonPlacementScale[handle], SIMD2(80, 90))
            let drawProgram = try ScriptProgram(ScriptDocument(data: Data(
                "\\draw,1\n\\draw,1\n\\clk\n".utf8), relativePath: "button-draw.s"))
            let entry = try XCTUnwrap(drawProgram.document.records.firstIndex { $0.command == "draw" })
            var drewButton = false
            var unlockedStorage = buttonStorage
            unlockedStorage.buttonLocks[handle] = 0
            let eventSource = Data("\\gvar,int,Event0,Event1,Event2,Event3\n\\gvar,str,EventName\n\\stop,@@OnStop\n\\wait,1\n@@OnStop\n\\scp,inp\n\\gbc\n\\cal,EventName=ResultStr[0]\n\\cal,Event0=ResultInt[0]\n\\cal,Event1=ResultInt[1]\n\\cal,Event2=ResultInt[2]\n\\cal,Event3=ResultInt[3]\n\\play\n\\ret\n@@Click\n\\ret\n".utf8)
            let eventProgram = try ScriptProgram(ScriptDocument(data: eventSource, relativePath: "saved-button-event.s"))
            let eventIndex = try XCTUnwrap(eventProgram.document.records.firstIndex { $0.kind == .command })
            var lockedEventMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: eventProgram,
                index: eventIndex, storage: buttonStorage, repository: nil, wait: nil, maximumSteps: 200,
                retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
                imageExtendedValues: nil, imageMotionNames: nil))
            try lockedEventMachine.run()
            XCTAssertEqual(lockedEventMachine.phase, .waitingForEvent)
            XCTAssertThrowsError(try lockedEventMachine.dispatchStopCallback(buttonIndex: 0, buttonArray: "b")) {
                XCTAssertEqual(String(describing: $0), "stop_button_not_selectable")
            }
            var eventMachine = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: eventProgram,
                index: eventIndex, storage: unlockedStorage, repository: nil, wait: nil, maximumSteps: 200,
                retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
                imageExtendedValues: nil, imageMotionNames: nil))
            try eventMachine.run()
            try eventMachine.dispatchStopCallback(buttonIndex: 0, buttonArray: "b")
            try eventMachine.run()
            XCTAssertEqual(eventMachine.phase, .waiting)
            XCTAssertEqual(try eventMachine.value(named: "EventName"), .string(label))
            for (name, value): (String, Int32) in [("Event0", 37), ("Event1", -12), ("Event2", 3), ("Event3", 9)] {
                XCTAssertEqual(try eventMachine.value(named: name), .integer(value))
            }
            var unlockedCheck = try XCTUnwrap(ScriptMachine.makeSavedExecutionMachine(program: checkProgram,
                index: checkIndex, storage: unlockedStorage, repository: nil, wait: nil, maximumSteps: 100,
                retainFullTrace: false, imageLoader: nil, imageMemberLookup: nil,
                imageExtendedValues: nil, imageMotionNames: nil))
            try unlockedCheck.run()
            XCTAssertEqual(try unlockedCheck.value(named: "LockValue"), .integer(0))
            let continuation = try ScriptMachine.probeSavedCalculations(program: drawProgram,
                index: entry, storage: unlockedStorage, drawPreview: { .init(status: .inferred) },
                drawScene: { machine, _ in
                    let layer = try XCTUnwrap(machine.staticImageLayers.first { $0.id == handle })
                    XCTAssertEqual(layer.x, 320)
                    XCTAssertEqual(layer.y, 240)
                    XCTAssertEqual(layer.priority, 8)
                    XCTAssertEqual(layer.scaleXPercent, 80)
                    XCTAssertEqual(layer.scaleYPercent, 90)
                    XCTAssertEqual(layer.hoverResource, hoverTexture)
                    drewButton = true
                    return (.init(status: .inferred), nil)
                })
            XCTAssertNotNil(continuation)
            XCTAssertTrue(drewButton)
        } else {
            XCTFail("Expected an isolated button identity")
        }

        var namedList = listObject
        namedList.replaceSubrange(22..<24, with: [1, 0, 108, 0])
        var secondList = Data(namedList.suffix(22))
        secondList[20] = 66
        namedList[namedList.count - 26] = 2
        secondList[14] = 2
        secondList += Data([0, 0])
        namedList += secondList
        var listStorage = ScriptStorage()
        XCTAssertEqual(try listStorage.stageSavedGlobalTextObjects(
            SaveVariableArrays(state: namedList, decodedOffset: 0)).lists, 1)
        guard case .object(let handle) = try listStorage.readIndexed("l", 0),
              case .object(let secondListHandle) = try listStorage.readIndexed("l", 1) else {
            return XCTFail("Expected two staged list handles")
        }
        XCTAssertNotEqual(handle, secondListHandle)
        XCTAssertEqual(try listStorage.lists[handle]?.line(at: 0), "A")
        XCTAssertEqual(try listStorage.lists[secondListHandle]?.line(at: 0), "B")
        XCTAssertEqual(try listStorage.lists[secondListHandle]?.line(at: 1), "")
        XCTAssertThrowsError(try SaveVariableArrays(state: listObject.dropLast(), decodedOffset: 0))
        var tableObject = listObject
        tableObject.replaceSubrange(24..<34, with: Data([5, 0]) + Data([116, 0, 97, 0, 98, 0, 108, 0, 101, 0]))
        XCTAssertEqual(try SaveVariableArrays(state: tableObject, decodedOffset: 0).nextDecodedOffset,
                       tableObject.count)
        tableObject.replaceSubrange(22..<24, with: [1, 0, 116, 0])
        tableObject.replaceSubrange((tableObject.count - 4)..<tableObject.count,
                                    with: [3, 0, 120, 0, 61, 0, 121, 0])
        var secondElement = Data(tableObject.suffix(26))
        secondElement[24] = 122
        tableObject[tableObject.count - 30] = 2
        tableObject += secondElement
        XCTAssertEqual(try listStorage.stageSavedGlobalTextObjects(
            SaveVariableArrays(state: tableObject, decodedOffset: 0)).tables, 1)
        guard case .object(let tableHandle) = try listStorage.readIndexed("t", 0),
              case .object(let secondTableHandle) = try listStorage.readIndexed("t", 1) else {
            return XCTFail("Expected two staged table handles")
        }
        XCTAssertNotEqual(tableHandle, secondTableHandle)
        XCTAssertEqual(try listStorage.tables[tableHandle]?.value(for: "x"), "y")
        XCTAssertEqual(try listStorage.tables[secondTableHandle]?.value(for: "x"), "z")
        var liveTables = listStorage
        try liveTables.tables[tableHandle]?.setValue("雪=1", for: "x")
        let tableTemplate = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0]) + tableObject
        let encodedTables = try SaveVariableArrays.encodeCalValValues(template: tableTemplate, storage: liveTables)
        var restoredTables = ScriptStorage()
        _ = try restoredTables.stageSavedGlobalTextObjects(SaveVariableArrays.readCalVal(state: encodedTables, at: 0))
        guard case .object(let restoredFirst) = try restoredTables.readIndexed("t", 0),
              case .object(let restoredSecond) = try restoredTables.readIndexed("t", 1) else {
            return XCTFail("Expected two restored tables")
        }
        XCTAssertEqual(try restoredTables.tables[restoredFirst]?.value(for: "x"), "雪=1")
        XCTAssertEqual(try restoredTables.tables[restoredSecond]?.value(for: "x"), "z")
        try liveTables.tables[tableHandle]?.setValue("lost//on reload", for: "x")
        XCTAssertThrowsError(try SaveVariableArrays.encodeCalValValues(template: tableTemplate, storage: liveTables))
        let lookup = try ScriptProgram(ScriptDocument(data: Data(
            "\\vexs,t\n\\cal,1/(ResultInt==2)\n\\jmp,@@Lookup\n\\cal,1/0\n@@Lookup\n\\scp,t[1]\n\\?v,\"x\"\n\\cal,1/(ResultStr==\"z\")\n\\wait,10\n".utf8),
            relativePath: "lookup.s"))
        let lookupEntry = try XCTUnwrap(lookup.document.records.firstIndex { $0.command == "vexs" })
        let continuation = try XCTUnwrap(ScriptMachine.probeSavedCalculations(
            program: lookup, index: lookupEntry, storage: listStorage))
        XCTAssertTrue(continuation.steps.contains { $0.action == "local_jump" })
        XCTAssertEqual(continuation.steps.last { $0.command == "cal" }?.action, "calculate")
        XCTAssertEqual(continuation.stopReason, "waiting_for_input_or_timer")

    }
}
