import Foundation

/// Uncommitted state for one instruction. The machine publishes the candidate only
/// after the instruction, progress bookkeeping and any pending save operations.
struct ScriptStep {
    let record: ScriptRecord
    var storage: ScriptStorage
    var repository: ScriptRepository?
    var nextProgram: ScriptProgram
    var next: Int
    var action = "advance"
    var target: ScriptLocation?
    var skip: ScriptSkippedSpan?
    var result: ScriptValue?
    var resourceLocation: ScriptLocation?
    var researchResourceLogicalPath: String?
    var labelProgressReturnedLine: (program: ScriptProgram, index: Int)?
    var imageFileLogOutcome: ScriptStorage.ImageFileLogOutcome?
    var audioFileLogOutcome: ScriptStorage.ImageFileLogOutcome?
    var swappedStreamHandles: [UInt64]?
    var labelHistoryReadOutcome: Int32?
    var researchLineLogLineageEvents: [ResearchLineLogLineageEvent] = []
    var unreadLabelProbe: LabelHistoryProbe?
    var imageFileLogSnapshot: FileLogPatternSnapshot?
    var pendingSaveWrite: (name: String, metadata: [String])?
    var pendingSaveDeletion: String?

    func callLabel(_ slot: Int = 0) throws -> String {
        try record.callLabel(slot, in: storage)
    }
}
