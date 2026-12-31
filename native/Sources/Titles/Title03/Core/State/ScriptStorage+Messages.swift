import Foundation
import CoreGraphics
import CoreText

package func messageTextFont(name: String?, width: Int32, height: Int32) -> CTFont {
    let size = CGFloat(height)
    var matrix = CGAffineTransform(scaleX: CGFloat(width) / size, y: 1)
    let requested = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let normalized = requested.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? requested
    let family: String
    switch normalized {
    case "": family = "Hiragino Sans"
    case "MS 明朝", "ＭＳ 明朝": family = "HiraMinProN-W3"
    case "MS ゴシック", "MS ｺﾞｼｯｸ", "ＭＳ ゴシック": family = "HiraKakuProN-W3"
    default: family = requested
    }
    return CTFontCreateWithName(family as CFString, size, &matrix)
}

extension ScriptStorage {
    struct ReplacementRule: Sendable {
        let key: String
        let value: String
    }

    mutating func registerReplacement(key: String, value: String) throws {
        guard !key.isEmpty, key.utf8.count <= 256, key.utf8.allSatisfy({ $0 < 128 }),
              !value.isEmpty, value.utf8.count <= 8192 else {
            throw ResourceError.rejected("replacement_registration_outside_profile")
        }
        let normalized = Data(asciiLower(key).utf8)
        guard replacementRules[normalized] != nil || replacementRules.count < 512 else {
            throw ResourceError.rejected("replacement_registration_limit")
        }
        if replacementRules[normalized] == nil { replacementOrder.append(normalized) }
        replacementRules[normalized] = ReplacementRule(key: key,value: value)
    }

    mutating func restoreReaderReplacements(_ cursor: SaveReaderCursor, in state: Data) throws {
        guard cursor.replaceEnableByte != 0 else { return }
        guard cursor.replacements.count <= 512 else {
            throw ResourceError.rejected("saved_reader_replacement_limit")
        }
        var candidate = self
        for rule in cursor.replacements {
            let key = try rule.firstText.utf16Text(in: state)
            let value = try rule.secondText.utf16Text(in: state)
            guard rule.rawField == 0, key.hasPrefix("^"),
                  candidate.replacementRules[Data(asciiLower(key).utf8)] == nil else {
                throw ResourceError.rejected("saved_reader_replacement_outside_profile")
            }
            try candidate.registerReplacement(key: key, value: value)
        }
        self = candidate
    }

    mutating func restoreReaderPrefixes(_ cursor: SaveReaderCursor, in state: Data) throws {
        let text = try cursor.textPrefix.utf16Text(in: state)
        let empty = try cursor.emptyLineText.utf16Text(in: state)
        guard [text, empty].allSatisfy({ prefix in
            prefix.utf8.count <= 8192 && !prefix.unicodeScalars.contains { $0.value < 32 }
        }) else {
            throw ResourceError.rejected("saved_reader_prefix_outside_profile")
        }
        exceptTextPrefix = text.isEmpty ? nil : text
        noWordLineText = empty.isEmpty ? nil : empty
    }

    struct DialogueLogEntry: Sendable {
        let location: ScriptLocation
        let speaker: String
        let text: String
        let voice: String
        let extra: String
        let integerFields: [Int32]
    }

    mutating func syncDialogueLog(from other: ScriptStorage) {
        dialogueLogEntries = other.dialogueLogEntries
        dialogueLogBytes = other.dialogueLogBytes
    }

    struct MessageObject: Sendable {
        struct SavedBackgroundLayerTimeSnapshot: Sendable {
            let times: [Int32]
            let auxiliary: [Int32]
            let visualTick: Int64
        }

        var usesTimedCenterText: Bool {
            guard let action = backgroundSelectedMember, (0...4).contains(action) else { return false }
            return background?.sourceSHA256 == "97bb05fa8aaaff094f9ef12978d6fca0c7af6bd3081a01bbedd7ae5c02902a68"
        }

        enum Output: Sendable, Equatable {
            case directive(name: String, operands: [Int32])
            case text(String)
            case centeredText(String)
            case ruby(base: String, annotation: String)
        }

        struct FontSelection {
            let legacyJapanese: Bool
            private(set) var slot: Int32 = 0
            private var previousSlot: Int32 = 0

            mutating func select(_ operands: [Int32]) {
                let next = operands.first ?? previousSlot
                guard !legacyJapanese || (0...7).contains(next) else { return }
                // Title 3's setter at 0x5197ac retains the previous slot on every valid selection.
                previousSlot = slot
                slot = next
            }
        }

        /// Shared bounded adapter for script output and saved primary text.
        static func parseOutput(_ text: String, legacyJapanese: Bool = false) throws -> [Output] {
            guard text.utf8.count <= 8192 else {
                throw ResourceError.rejected("message_output_requires_bounded_directive_string")
            }
            var remaining = text[...]
            var output: [Output] = []
            let arities = ["n": 0, "i": 1, "f": 1, "rf": 1, "s": 2, "c": 1, "rc": 1, "pi": 2, "rs": 2, "rpi": 2, "rp": 2]
            while !remaining.isEmpty {
                guard output.count < 128 else { throw ResourceError.rejected("message_pending_output_limit") }
                if remaining.first != "[" {
                    let end = remaining.firstIndex(of: "[") ?? remaining.endIndex
                    output.append(.text(String(remaining[..<end])))
                    remaining = remaining[end...]
                    continue
                }
                guard let end = remaining.firstIndex(of: "]") else {
                    throw ResourceError.rejected("message_markup_outside_profile")
                }
                let fields = remaining[remaining.index(after: remaining.startIndex)..<end]
                    .split(separator: ",", omittingEmptySubsequences: false)
                if fields.first == "rb", fields.count == 3, !fields[1].isEmpty, !fields[2].isEmpty {
                    output.append(.ruby(base: String(fields[1]), annotation: String(fields[2])))
                    remaining = remaining[remaining.index(after: end)...]
                    continue
                }
                if fields.first == "pc", fields.count == 2 {
                    if legacyJapanese {
                        // 0x518b46 measures and centers the literal operand,
                        // then feeds its characters back into the drawing queue.
                        output.append(.centeredText(String(fields[1])))
                        remaining = remaining[remaining.index(after: end)...]
                        continue
                    }
                    // 0x67a391 uses numeric conversion with U+005F fallback.
                    let code = ScriptExpression.integerTextCache(String(fields[1])) ?? 0x5f
                    guard let scalar = Unicode.Scalar(UInt16(truncatingIfNeeded: code)) else {
                        throw ResourceError.rejected("message_code_unit_outside_profile")
                    }
                    output.append(.text(String(scalar)))
                    remaining = remaining[remaining.index(after: end)...]
                    continue
                }
                if fields.first == "spd", fields.count <= 2 {
                    // Title 3's 0x519229 sends an optional signed operand to
                    // the per-message speed setter; omission restores the default.
                    let speed = fields.count == 2 ? ScriptExpression.integerTextCache(String(fields[1])) ?? -1 : -1
                    output.append(.directive(name: "spd", operands: [speed]))
                    remaining = remaining[remaining.index(after: end)...]
                    continue
                }
                if fields.count == 2, fields.first == "n",
                   let advance = Int32(fields[1]), advance > 0 {
                    output.append(.directive(name: "n", operands: [advance]))
                    remaining = remaining[remaining.index(after: end)...]
                    continue
                }
                if fields == ["p", "0", "0"] {
                    // The configuration font preview uses only the zero-offset form.
                    output.append(.directive(name: "p", operands: [0, 0]))
                    remaining = remaining[remaining.index(after: end)...]
                    continue
                }
                if legacyJapanese, fields == ["f"] {
                    // 0x518f65 selects the previous font slot when the operand is absent.
                    output.append(.directive(name: "f", operands: []))
                    remaining = remaining[remaining.index(after: end)...]
                    continue
                }
                guard let name = fields.first, let arity = arities[String(name)], fields.count == arity + 1 else {
                    if legacyJapanese {
                        let name = fields.first ?? ""
                        let isIdentifier = !name.isEmpty && name.utf8.count <= 16 && name.utf8.allSatisfy {
                            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95
                        }
                        let tag = isIdentifier ? String(name) : "non_identifier"
                        throw ResourceError.rejected("message_directive_outside_profile:tag=\(tag):operands=\(max(0, fields.count - 1))")
                    }
                    throw ResourceError.rejected("message_directive_outside_profile")
                }
                let operands = try fields.dropFirst().map { operand -> Int32 in
                    if name == "c" || name == "rc", operand.first == "$",
                       let color = UInt32(operand.dropFirst(), radix: 16) {
                        return Int32(bitPattern: color)
                    }
                    guard let integer = Int32(operand) else {
                        throw ResourceError.rejected("message_directive_operand_outside_profile")
                    }
                    return integer
                }
                output.append(.directive(name: String(name), operands: operands))
                remaining = remaining[remaining.index(after: end)...]
            }
            return output
        }

        var pendingOutput: [Output] = []
        var committedOutput: [Output] = []
        var usesLegacyJapaneseOutput = false
        var legacyRevealSpeed: Int32?
        // Preserve exact script syntax when available. Oversized or externally
        // reconstructed state remains usable for playback but not for writing.
        var pendingRawOutput: String? = ""
        var committedRawOutput: String? = ""

        mutating func enqueueOutput(_ text: String, parsed: [Output]) {
            pendingOutput.append(contentsOf: parsed)
            if let old = pendingRawOutput, old.utf8.count + text.utf8.count <= 8192 {
                pendingRawOutput = old + text
            } else {
                pendingRawOutput = nil
            }
        }

        mutating func clearOutput() {
            pendingOutput.removeAll()
            committedOutput.removeAll()
            pendingRawOutput = ""
            committedRawOutput = ""
        }

        func primaryTextWriteCandidate() -> (displayed: String, pending: String)? {
            func normalized(_ items: [Output]) -> [Output] {
                var result: [Output] = []
                for item in items {
                    if case .text(let text) = item, case .text(let previous)? = result.last {
                        result[result.count - 1] = .text(previous + text)
                    } else { result.append(item) }
                }
                return result
            }
            guard let displayed = committedRawOutput, let pending = pendingRawOutput,
                  displayed.utf8.count + pending.utf8.count <= 8192,
                  !(displayed + pending).unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
                  let shown = try? Self.parseOutput(displayed, legacyJapanese: usesLegacyJapaneseOutput),
                  let queued = try? Self.parseOutput(pending, legacyJapanese: usesLegacyJapaneseOutput),
                  shown.count + queued.count <= 128,
                  normalized(shown) == normalized(committedOutput),
                  normalized(queued) == normalized(pendingOutput) else { return nil }
            return (displayed, pending)
        }

        mutating func commitOutput() throws {
            guard pendingOutput.count <= 1024 - committedOutput.count else {
                throw ResourceError.rejected("message_committed_output_limit")
            }
            for case .directive("spd", let operands) in pendingOutput {
                legacyRevealSpeed = operands[0] >= 0 ? operands[0] : nil
            }
            committedOutput.append(contentsOf: pendingOutput)
            pendingOutput.removeAll()
            if let shown = committedRawOutput, let queued = pendingRawOutput,
               shown.utf8.count + queued.utf8.count <= 8192 {
                committedRawOutput = shown + queued
            } else {
                committedRawOutput = nil
            }
            pendingRawOutput = ""
        }

        func legacyRevealTicks(defaultSpeed: Int32) throws -> Int64 {
            var speed = legacyRevealSpeed ?? defaultSpeed
            var ticks: Int64 = 0
            // Title 3's 0x51791b charges the current speed before each
            // queue token. Its byte scanner advances by a CP932 character
            // for text, or by a complete bracket command.
            for operation in pendingOutput {
                switch operation {
                case .text(let text):
                    ticks += Int64(try legacyJapaneseCharacters(text).count) * Int64(speed)
                case .centeredText(let text):
                    // The alignment command takes one queue step before the literal characters.
                    ticks += Int64(1 + (try legacyJapaneseCharacters(text).count)) * Int64(speed)
                case .directive("spd", let operands):
                    ticks += Int64(speed)
                    speed = operands[0] >= 0 ? operands[0] : defaultSpeed
                case .directive, .ruby:
                    ticks += Int64(speed)
                }
            }
            return ticks
        }

        /// The older pen query keeps its existing headless estimate.
        var headlessTextPosition: [Int32] {
            textMetrics().position
        }

        /// Measure the local font advances for the native occupied-area query.
        func drawnTextArea(fontName: @escaping (Int32) -> String?) -> [Int32] {
            var fonts: [[Int32]: CTFont] = [:]
            return textMetrics { character, slot, width, height in
                let key = [slot, width, height]
                let font: CTFont
                if let cached = fonts[key] {
                    font = cached
                } else {
                    font = messageTextFont(name: fontName(slot), width: width, height: height)
                    fonts[key] = font
                }
                let glyph = NSAttributedString(string: String(character), attributes: [
                    .init(kCTFontAttributeName as String): font
                ])
                let advance = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(glyph), nil, nil, nil)
                return advance.isFinite ? Int64(min(65_536, max(0, advance)).rounded()) : 0
            }.area
        }

        private func textMetrics(
            glyphAdvance: ((Character, Int32, Int32, Int32) -> Int64)? = nil
        ) -> (position: [Int32], area: [Int32]) {
            var x: Int64 = 0, y: Int64 = 0
            let measuringArea = glyphAdvance != nil
            let initialSize: Int64 = measuringArea ? 32 : 24
            var width = initialSize, height = initialSize
            var font = FontSelection(legacyJapanese: usesLegacyJapaneseOutput)
            var horizontalPitch: Int64 = 0
            var verticalPitch: Int64 = 0
            var lineHeight: Int64 = 0
            var right: Int64 = 0, bottom: Int64 = 0
            let limit = textBounds.map { max(1, Int64($0[2]) - Int64($0[0])) }
            func newLine() {
                x = 0
                y += measuringArea ? max(height, lineHeight) + verticalPitch : height
                lineHeight = 0
            }
            func advanceForCharacter(_ character: Character) -> Int64 {
                if let glyphAdvance {
                    return glyphAdvance(character, font.slot, Int32(width), Int32(height))
                }
                return character.unicodeScalars.allSatisfy(\.isASCII) ? max(1, width / 2) : width
            }
            func includeGlyph() {
                lineHeight = max(lineHeight, height)
                // 0x6784fe tracks the largest glyph height in the line;
                // 0x678368 merges the pen and line bottom into the occupied area.
                right = max(right, x)
                bottom = max(bottom, y + lineHeight)
            }
            for operation in committedOutput {
                switch operation {
                case .directive("s", let size):
                    width = min(8192, max(1, Int64(size[0])))
                    height = min(8192, max(1, Int64(size[1])))
                case .directive("pi", let pitch) where pitch.count == 2:
                    horizontalPitch = Int64(pitch[0])
                    verticalPitch = Int64(pitch[1])
                case .directive("f", let slots):
                    font.select(slots)
                case .directive("n", let operands):
                    if let advance = operands.first {
                        // 0x67a53d resets the pen X and adds the positive argument to Y.
                        x = 0
                        y += Int64(advance)
                        lineHeight = 0
                    } else {
                        newLine()
                    }
                case .directive("i", let offset):
                    // 0x679761 adds to the horizontal pen and clamps it at zero.
                    x = max(0, x + Int64(offset[0]))
                case .directive("p", let position) where position == [0, 0]:
                    break
                case .text(let text), .centeredText(let text):
                    if case .centeredText = operation {
                        let availableWidth = limit ?? 0
                        let measured = text.reduce(Int64(0)) { $0 + advanceForCharacter($1) + horizontalPitch }
                        x = max(0, (availableWidth - measured) / 2)
                    }
                    for character in text {
                        if character.isNewline {
                            newLine()
                        } else {
                            let advance = advanceForCharacter(character)
                            if let limit, let reserve = kinsokuWordLength, width + horizontalPitch > 0 {
                                // 0x67b134 uses the declared width and pitch to
                                // classify the next token. The pen itself is still
                                // only estimated here; font metrics and nsw are not
                                // supplied by this headless path.
                                let available = (limit - x) / (width + horizontalPitch)
                                let token = Array(String(character).utf16)
                                func containsToken(_ haystack: String) -> Bool {
                                    let units = Array(haystack.utf16)
                                    guard !token.isEmpty, token.count <= units.count else { return false }
                                    return (0...(units.count - token.count)).contains { start in
                                        units[start..<(start + token.count)].elementsEqual(token)
                                    }
                                }
                                let atStart = reserve != 0 && containsToken(prohibitedLineStart)
                                let atEnd = reserve != 0 && containsToken(prohibitedLineEnd)
                                let remaining = available - Int64(reserve)
                                if available < 1 || (!atStart && (atEnd ? remaining < 2 : remaining < 1)) {
                                    newLine()
                                }
                            } else if let limit, x > 0, x + advance > limit {
                                newLine()
                            }
                            x += advance + ((measuringArea || kinsokuWordLength != nil) ? horizontalPitch : 0)
                            if measuringArea { includeGlyph() }
                        }
                    }
                case .ruby(let text, _):
                    // Ruby is handled as a separate native operation, so keep
                    // the existing estimate until its complete placement is known.
                    for character in text {
                        if character.isNewline {
                            newLine()
                        } else {
                            let advance = advanceForCharacter(character)
                            if let limit, x > 0, x + advance > limit { newLine() }
                            x += advance
                            if measuringArea { includeGlyph() }
                        }
                    }
                default:
                    break
                }
            }
            return ([Int32(clamping: x), Int32(clamping: y)], [0, 0, Int32(clamping: right), Int32(clamping: bottom)])
        }

        var generatorFilterRequests: [String] = []
        var placement: [Int32]?
        var transform: ImageTransform?
        var alignment: (Int32, Int32)?
        var enabled = false
        var background: ScriptLocation?
        var backgroundBoundImages: [Int32: ScriptLocation] = [:]
        var backgroundBoundImageNames: [Int32: String] = [:]
        var backgroundMemberCount = 0
        var backgroundIsTheora = false
        var backgroundSelectedMember: Int32?
        var backgroundMotionStartTick: Int64?
        var backgroundHasExtendedContainerMetadata = false
        var backgroundLayerAuxiliaryFlags: [UInt8]? = Array(repeating: 1, count: 256)
        var backgroundSavedLayerTimeSnapshot: SavedBackgroundLayerTimeSnapshot?
        var backgroundMotionElapsedBeforeSpeedChange: Int64 = 0
        var backgroundRestoredMotionThreshold: Int64?
        var backgroundRestoredMotionRemainder: Int64 = 0
        var backgroundAnimationSpeed: Int32 = 0
        var backgroundPlaybackSpeed: Int32 = 100
        var backgroundExtendedDefaultsPrepared = false
        var backgroundDrawGate: Bool?
        var ignoredReturnWords = ""
        var kinsokuWordLength: Int32?
        var prohibitedLineStart = ""
        var prohibitedLineEnd = ""
        var textBounds: [Int32]?
        var textMargins: [Int32]?
        var returnSpacing: (Int32, Int32)?
        var apEnabled = false
        var asEnabled = false
        var volumeType: Int32?
        var inputMask: Int32?
        var outputMask: Int32?
        var drawChannel: Int32?
        var backgroundName: String?
        var backgroundLegacySerializedResourceName: String?
        // Original script location for the background's relative-path lookup.
        // Saved payloads do not carry this caller context, so restored records leave it nil.
        var backgroundResourceLoadLocation: ScriptLocation?

        mutating func selectNativeBackgroundMotion(_ index: Int32, at tick: Int64, rowFlags: [UInt8]?) {
            backgroundSelectedMember = index
            backgroundMotionStartTick = tick
            backgroundMotionElapsedBeforeSpeedChange = 0
            backgroundRestoredMotionThreshold = nil
            backgroundRestoredMotionRemainder = 0
            if let rowFlags, rowFlags.count <= 256 {
                var flags = backgroundLayerAuxiliaryFlags ?? Array(repeating: UInt8(1), count: 256)
                for (offset, value) in rowFlags.enumerated() { flags[offset] = value }
                backgroundLayerAuxiliaryFlags = flags
                backgroundSavedLayerTimeSnapshot = .init(times: Array(repeating: 0, count: 256),
                    auxiliary: Array(repeating: 0, count: 256), visualTick: tick)
            } else if backgroundHasExtendedContainerMetadata {
                backgroundLayerAuxiliaryFlags = nil
                backgroundSavedLayerTimeSnapshot = nil
            } else {
                backgroundSavedLayerTimeSnapshot = .init(times: Array(repeating: 0, count: 256),
                    auxiliary: Array(repeating: 0, count: 256), visualTick: tick)
            }
        }

        func backgroundMotionElapsed(at tick: Int64) -> Int64? {
            guard let backgroundMotionStartTick else { return nil }
            if backgroundRestoredMotionThreshold != nil {
                return backgroundMotionElapsedBeforeSpeedChange
            }
            let elapsed = min(tick - backgroundMotionStartTick, Int64(Int32.max) * 100)
            return min(backgroundMotionElapsedBeforeSpeedChange + elapsed * 100,
                       Int64(Int32.max) * 100)
        }
    }
}
