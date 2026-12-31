import Foundation

/// Desktop binding for the original four-row history page. Use the bar's
/// existing change callback for trackpad, wheel, navigation and dragging.
extension ScriptMachine {
    package var desktopHistoryBar: UnrenderedBarSnapshot? {
        guard isWaitingInDialogueLog,
              program.document.source.sha256 == "af5a90f85451d3bb0c1f2d2f7a5e6287738ce55f8b0b5b061df36e59e2807923",
              case .object(let id) = try? storage.read("ScrollBar"),
              let bar = unrenderedBarSnapshots.first(where: { $0.handle == id }),
              bar.resourceLoadMode == 1, bar.callbackName?.lowercased() == "@@!bar",
              bar.resources.count == 3, bar.resources[2] == nil,
              bar.resources[0]?.sourceSHA256 == "80bbb9eb28b8564f4378e89cafa13fe92141868146a08826ba77443d0339d805",
              bar.resources[1]?.sourceSHA256 == "7e3d4f81fe4f2afa681056f5bd345ba2c3e32280b4c74dd77abea36bd636b175",
              bar.placementSet, bar.placement.count >= 3,
              bar.maximum > 0, (0...bar.maximum).contains(bar.value) else { return nil }
        return bar
    }

    package mutating func desktopScrollHistory(rows: Int32? = nil, thumbY: Int32? = nil) throws {
        guard let bar = desktopHistoryBar else { throw ResourceError.rejected("third_history_bar_missing") }
        guard !bar.locked else { return }
        let target: Int32
        if let rows, [-4, -1, 1, 4].contains(rows) {
            if bar.value == bar.maximum && rows > 0 {
                // @@!Wheel exits when scrolling forward at the newest entry.
                try dispatchLoadMenuEscape()
                return
            }
            target = max(0, min(bar.maximum, bar.value + rows))
        } else if let thumbY,
                  let geometry = BarPointerGeometry(knobLength: DialogueLogScrollbar.knobHeight,
                      trackLength: DialogueLogScrollbar.trackHeight, maximum: bar.maximum),
                  let value = geometry.value(pointer: thumbY, origin: bar.placement[1], rounding: .nearestEven) {
            target = value
        } else {
            throw ResourceError.rejected("third_history_input")
        }
        guard target != bar.value else { return }
        try dispatchStopCallback()
        storage.bars[bar.handle]?.movePointer(to: target, changeCycles: 4)
    }
}
