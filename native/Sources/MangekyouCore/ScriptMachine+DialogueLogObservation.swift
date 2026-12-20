import Foundation

extension ScriptMachine {
    package struct DialogueLogMenuObservation: Encodable, Sendable {
        package struct Button: Encodable, Sendable {
            package let action: String
            package let x: Int32
            package let y: Int32
            package let resourceSHA256: String
            package let usableJump: Bool
        }
        package struct Entry: Encodable, Sendable {
            let indexFromNewest: Int
            let textSHA256: String
            let location: ScriptLocation
        }
        package let menuSource: String
        package let menuSHA256: String
        package let historyCount: Int
        package let buttons: [Button]
        package let visibleEntries: [Entry]
    }

    package func observeDialogueLogMenu() throws -> DialogueLogMenuObservation {
        guard isWaitingInDialogueLog else { throw ResourceError.rejected("dialogue_log_menu_not_waiting") }
        let layers = staticImageLayers
        let buttons = dialogueLogButtons.sorted().compactMap { handle -> DialogueLogMenuObservation.Button? in
            guard let action = storage.buttonUserStrings[handle]?[0].map(asciiLower),
                  let layer = layers.first(where: { $0.id == handle }), layer.opacity > 0,
                  (0..<1280).contains(layer.x), (0..<720).contains(layer.y) else { return nil }
            return .init(action: action, x: layer.x, y: layer.y, resourceSHA256: layer.resource.sourceSHA256,
                         usableJump: canUseDialogueLogJump(handle))
        }
        let texts = messageTextLayers.filter { layer in
            guard layer.isVisible, let b = layer.canvasBounds, b.count == 4 else { return false }
            return b[0] < 1280 && b[1] < 720 && b[2] > 0 && b[3] > 0
        }.map(\.text)
        let entries = storage.dialogueLogEntries.suffix(100).reversed().enumerated().compactMap {
            index, entry -> DialogueLogMenuObservation.Entry? in
            guard !entry.text.isEmpty, texts.contains(where: { $0.contains(entry.text) }) else { return nil }
            return .init(indexFromNewest: index, textSHA256: Data(entry.text.utf8).sha256Hex, location: entry.location)
        }
        let source = program.document.source
        return .init(menuSource: source.relativePath, menuSHA256: source.sha256,
                     historyCount: storage.dialogueLogEntries.count, buttons: buttons, visibleEntries: entries)
    }
}
