import XCTest
@testable import MangekyouCore

final class LegacyGeneratorTests: XCTestCase {
    func testResearchSeededTGeneratorTableIsStableAndBounded() {
        let first = ScriptMachine.researchSeededTGeneratorRandomTable(seed: 0x52)
        let repeated = ScriptMachine.researchSeededTGeneratorRandomTable(seed: 0x52)
        let different = ScriptMachine.researchSeededTGeneratorRandomTable(seed: 0x53)

        XCTAssertEqual(first.count, 1024)
        XCTAssertTrue(first.allSatisfy { $0 < UInt32(Int32.max) })
        XCTAssertEqual(first, repeated)
        XCTAssertNotEqual(first, different)
    }

    func testFixedStreamBankCountDiagnosticRemainsUnsupported() throws {
        let document = try ScriptDocument(data: Data(), relativePath: "root.s")
        var machine = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true)
        func fixedCountObservation() throws -> String {
            try XCTUnwrap(machine.liveLegacyV5EngineSubsegmentObservations().first {
                $0.hasPrefix("live_engine_fixed_stream_bank_count=")
            })
        }

        XCTAssertEqual(try fixedCountObservation(),
            "live_engine_fixed_stream_bank_count=unsupported:offset_0x3c5_native_audio_config_parameter")

        machine.legacyStreamBankOutputChannelCount = 24
        XCTAssertEqual(try fixedCountObservation(),
            "live_engine_fixed_stream_bank_count=unsupported:offset_0x3c5_native_audio_config_parameter")
    }

    func testInitialFilterCannotWriteDelayBeyondReaderLimit() throws {
        typealias Generator = LegacyV5GeneratorStateCandidate
        let descriptor = "mode:sin,cycle:100,fade:out,time:400,infinity:false,target:position,y:10"
        var request = try XCTUnwrap(Generator.cameraFilterGeneratorRequest(descriptor, index: 0))
        request.startOffset = 0x0fff_ffff
        let record = try Generator.tGeneratorRecord(request)
        let restored = try XCTUnwrap(Generator.restoredTGeneratorRequest(from: record, index: 0))
        XCTAssertEqual(restored.startOffset, request.startOffset)
        request.startOffset += 1
        XCTAssertThrowsError(try Generator.tGeneratorRecord(request))
    }
}
