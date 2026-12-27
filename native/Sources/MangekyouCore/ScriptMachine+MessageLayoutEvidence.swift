import Foundation

extension ScriptMachine {
    package struct ResearchMessageLayoutState: Encodable {
        let explicitReserve: Int32?
        let effectiveReserve: Int32?
        let startUnits: [UInt16]
        let endUnits: [UInt16]
        let spacing: [Int32]?
        let spacingWords: [UInt16]
    }

    /// Read-only state before the presentation layer normalizes equivalent cases.
    package func researchMessageLayoutState(_ handle: UInt64) -> ResearchMessageLayoutState? {
        guard let message = storage.messages[handle],
              [message.prohibitedLineStart, message.prohibitedLineEnd, message.ignoredReturnWords]
                .allSatisfy({ $0.utf16.count <= 8192 }) else { return nil }
        return .init(explicitReserve: message.kinsokuWordLength, effectiveReserve: message.effectiveKinsokuWordLength,
                     startUnits: Array(message.prohibitedLineStart.utf16),
                     endUnits: Array(message.prohibitedLineEnd.utf16),
                     spacing: message.returnSpacing.map { [$0.0, $0.1] },
                     spacingWords: Array(message.ignoredReturnWords.utf16))
    }
}
