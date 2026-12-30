import Foundation

extension SaveVariableArrays {
    enum Values {
        case integers([Int32])
        case strings([String])
        case objectText([ObjectElement])
        case absent
    }

    struct ObjectElement {
        let reference: String
        let payload: TextObjectPayload?
        let buttonPayload: ButtonPayload?
        let imagePayload: ImagePayload?
        var timerPayload: TimerPayload? = nil
        var messagePayload: MessagePayload? = nil
        var theoraPayload: TheoraPayload? = nil
        var builtinBaseWord: Int32? = nil
    }

    struct TimerPayload: Encodable, Sendable {
        let decodedOffset: Int
        let baseRecordWord: Int32
        let fixedRecord: SaveReaderCursor.Reference
        let interval: Int32
        let elapsed: Int32
        let enabledByte: UInt8
        let updateMask: UInt32
        let secondaryUpdateMask: UInt32
        let rawUpdateMode: Int32
        let callbackStrings: [SaveReaderCursor.Reference]
        let nextDecodedOffset: Int

        var isInactiveWithoutCallback: Bool {
            enabledByte == 0 && elapsed == 0 && interval >= 0 && rawUpdateMode == 0 &&
                updateMask == 0 && callbackStrings.allSatisfy { $0.length == 0 }
        }

        var isSupportedEnabledCallbackTimer: Bool {
            enabledByte == 1 && interval > 0 && elapsed >= 0 && elapsed < interval &&
                updateMask == 0xff && secondaryUpdateMask == 0xff && rawUpdateMode == 0 &&
                callbackStrings.count == 2 && callbackStrings[0].length > 0
        }
    }

    struct TheoraPayload: Encodable, Sendable {
        let decodedOffset: Int
        let baseRecordWord: Int32
        let fixedRecord: SaveReaderCursor.Reference
        let x: Int32
        let y: Int32
        let z: Int32
        let width: Int32
        let height: Int32
        let filenameOffset: Int
        let filenameLength: Int
        let currentTimeTicks: Int32
        let playing: Bool
        let enabled: Bool
        let volume: Int32
        let volumeType: Int32
        let videoOnly: Bool
        let inputMask: Int32
        let outputMask: Int32
        let blendMode: Int32
        let loop: Bool
        let field125: Bool
        let textureFilter: UInt8
        let nextDecodedOffset: Int

        func filenameString(in state: Data) throws -> String {
            guard filenameLength > 0 else { return "" }
            let lower = state.startIndex + filenameOffset
            let upper = lower + filenameLength
            guard lower >= state.startIndex, upper <= state.endIndex else {
                throw ResourceError.rejected("saved_theora_filename_bounds")
            }
            let slice = Data(state[lower..<upper])
            let dosJapanese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
            guard let name = String(data: slice, encoding: dosJapanese) else {
                throw ResourceError.rejected("saved_theora_filename_invalid")
            }
            return name
        }
    }

    struct ImagePayload: Encodable, Sendable {
        let baseRecordWord: Int32
        let fixedRecord: SaveReaderCursor.Reference
        let userIntegerReferences: [SaveReaderCursor.Reference]
        let userIntegerWords: [Int32]
        let userStrings: [SaveReaderCursor.Reference]
        enum CodingKeys: String, CodingKey {
            case fixedRecord, userIntegerReferences, userStrings, layerTiming, staticPlacement, staticScale, activePlacement, alignment
            case opacityTransition, staticOpacity, textureSlots, rawActionIndex, rawActionElapsed
            case rawActionClockRemainder, rawActionSpeed, rawAnimationSpeed, layerAuxiliaryFlags
            case drawGate, enableFlag, miFlag, decodedOffset
            case byteLength, imageSource, anchorName, rawPlacementMode, rawPlacementStrength, baseRecordWord
            case generatorGroup, generatorGroupRecords
            case filterNames, nativeActionElapsed, drawSettings
        }
        struct LayerTiming: Encodable, Sendable {
            let savedTimeWords: SaveReaderCursor.Reference
            let savedAuxiliaryWords: SaveReaderCursor.Reference
            let nonzeroTimeCount: Int
            let nonzeroAuxiliaryCount: Int
            let restoreStatus: EvidenceStatus = .inferred
            // img/btn/msg native loaders share the fixed image-record reader,
            // which converts serialized integers numerically to runtime floats.
            // Staging retains renderer-facing float bit patterns; reports expose
            // only ranges, hashes and counts.
            let timeWords: [Int32]
            let auxiliaryWords: [Int32]
            enum CodingKeys: String, CodingKey {
                case savedTimeWords, savedAuxiliaryWords, nonzeroTimeCount, nonzeroAuxiliaryCount, restoreStatus
            }
        }
        // The reader restores these two 256-word ranges into per-layer
        // floating-point state. The local renderer uses them as a candidate.
        let layerTiming: LayerTiming
        let staticPlacement: SIMD3<Int32>?
        let staticScale: SIMD3<Int32>?
        let alignment: SIMD2<Int32>
        struct DrawSettings: Encodable, Sendable {
            let recordVersion: Int32
            let channel: Int32
            let inputMask: Int32
            let outputMask: Int32
            let tabOrder: Int32
            let textureFilter: Int32
            let blendMode: Int32
        }
        let drawSettings: DrawSettings
        struct ActivePlacement: Encodable, Sendable {
            let origin: SIMD3<Int32>
            let destination: SIMD3<Int32>
            let destinationScale: SIMD3<Int32>
            let remaining: Int32
            let duration: Int32
            let mode: UInt8
        }
        let activePlacement: ActivePlacement?
        let generatorGroup: SaveReaderCursor.Reference?
        let generatorGroupRecords: [SaveImageGenerators.Record]
        let filterNames: [SaveReaderCursor.Reference]
        struct OpacityTransition: Encodable, Sendable {
            let origin: UInt8
            let target: UInt8
            let remaining: Int32
            let duration: Int32
            let repeats: Int32
        }
        let opacityTransition: OpacityTransition?
        let staticOpacity: UInt8?
        struct TextureSlot: Encodable, Sendable {
            let index: Int
            let name: SaveReaderCursor.Reference?
            let embeddedOffset: Int
            let embeddedLength: Int
        }
        let textureSlots: [TextureSlot]
        let rawActionIndex: Int32
        let rawActionElapsed: Int32
        let rawActionClockRemainder: Int32
        let rawActionSpeed: Int32
        let rawAnimationSpeed: Int32
        // For standalone video, the native writer stores animation speed at
        // +0x810, the layer remainder at +0x814 and action time at +0x898.
        // Keep the earlier report fields for slots written by research builds.
        let nativeActionIndex: Int32
        let nativeActionElapsed: Int32
        let nativeV11AnimationSpeedBits: UInt32?
        var nativeAnimationSpeed: Int32 { rawActionClockRemainder }
        var nativeLayerRemainder: Int32 { rawAnimationSpeed }
        let layerAuxiliaryFlags: SaveReaderCursor.Reference
        let drawGate: UInt8
        let enableFlag: UInt8
        let miFlag: UInt8
        let decodedOffset: Int
        let byteLength: Int
        let imageSource: SaveReaderCursor.Reference?
        let anchorName: SaveReaderCursor.Reference?
        let rawPlacementMode: UInt8
        let rawPlacementStrength: Int32

        // In the pinned EXE, FUN_005ad744 routes a null file pointer to
        // FUN_005aae18, which clears the image resource state. A zero-length
        // filename with no serialized texture slots is therefore an empty
        // resource identity, not an unresolved external file.
        static func hasVerifiedEmptyFileResource(source: SaveReaderCursor.Reference?,
                                                 textureSlots: [TextureSlot]) -> Bool {
            source == nil && textureSlots.isEmpty
        }

        // An early V10 desktop writer serialized a clear for unassigned
        // slot zero. Require the verified UTF-16 marker and no pixel data.
        static func isUnbackedSlotClear(source: SaveReaderCursor.Reference?,
                                        textureSlots: [TextureSlot], state: Data) -> Bool {
            guard source == nil, textureSlots.count == 1, let slot = textureSlots.first,
                  slot.index == 0, slot.embeddedLength == 0, let name = slot.name, name.length == 2 else {
                return false
            }
            return (try? name.utf16Text(in: state)) == "@"
        }
    }

    struct ButtonPayload: Encodable, Sendable {
        let decodedOffset: Int
        let baseRecordWord: Int32
        let imageLibraryOffset: Int
        let imageSource: SaveReaderCursor.Reference?
        let anchorName: SaveReaderCursor.Reference?
        let fixedRecordOffset: Int
        let drawableRectangle: [Int32]
        let stringOffsets: [Int]
        let textStrings: [SaveReaderCursor.Reference]
        let v12TextTail: SaveReaderCursor.Reference?
        let rawTextCursor: Int32
        let rawTextMargins: [Int32]
        let rawKinsokuWordLength: Int32
        let returnSpacing: SIMD2<Int32>
        let rawAsEnabled: UInt8
        let rawApEnabled: UInt8
        let userStrings: [SaveReaderCursor.Reference]
        let userIntegerReferences: [SaveReaderCursor.Reference]
        let userIntegerWords: [Int32]
        let soundNames: [SaveReaderCursor.Reference]
        let textureSlots: [ImagePayload.TextureSlot]
        let rawImageDrawGate: UInt8
        let rawImageEnableFlag: UInt8
        let rawButtonState: UInt8
        let rawVolumeType: Int32
        let layerTiming: ImagePayload.LayerTiming
        let layerAuxiliaryFlags: SaveReaderCursor.Reference
        let rawActionIndex: Int32
        let rawActionElapsed: Int32
        let rawActionClockRemainder: Int32
        let rawActionSpeed: Int32
        let rawAnimationSpeed: Int32
        let rawSP: [Int32]
        let spReference: SaveReaderCursor.Reference
        // Version 10's 42-byte button record maps byte 8 to object +0xf08.
        let rawCheckByte: UInt8?
        let rawLockByte: UInt8?
        let staticPlacement: SIMD3<Int32>?
        let staticScale: SIMD3<Int32>?
        let buttonRecordOffset: Int
        let nextDecodedOffset: Int
        // Keep raw user values in memory; reports expose only offsets and hashes.
        enum CodingKeys: String, CodingKey {
            case decodedOffset, imageLibraryOffset, imageSource, anchorName, fixedRecordOffset, drawableRectangle
            case stringOffsets, textStrings, v12TextTail, rawTextCursor, rawTextMargins, rawKinsokuWordLength, rawAsEnabled, rawApEnabled
            case returnSpacing
            case userStrings, userIntegerReferences, soundNames, textureSlots
            case rawImageDrawGate, rawImageEnableFlag, rawButtonState, rawVolumeType, rawCheckByte, rawLockByte
            case layerTiming, layerAuxiliaryFlags, rawActionIndex, rawActionElapsed, rawActionClockRemainder
            case rawActionSpeed, rawAnimationSpeed
            case spReference
            case staticPlacement, staticScale, buttonRecordOffset, nextDecodedOffset, baseRecordWord
        }
    }

    struct MessagePayload: Encodable, Sendable {
        let decodedOffset: Int
        let baseRecordWord: Int32
        let imageLibraryOffset: Int
        let imageSource: SaveReaderCursor.Reference?
        let anchorName: SaveReaderCursor.Reference?
        let fixedRecordOffset: Int
        let drawableRectangle: [Int32]
        let stringOffsets: [Int]
        let userStrings: [SaveReaderCursor.Reference]
        // The first two serialized strings are object +0xecc and +0xed0.
        // 0x678edd passes fixed +0x44 with the first to the text replay path.
        let textStrings: [SaveReaderCursor.Reference]
        let rawTextCursor: Int32
        let rawTextMargins: [Int32]
        let rawKinsokuWordLength: Int32
        let returnSpacing: SIMD2<Int32>
        let rawAsEnabled: UInt8
        let rawApEnabled: UInt8
        let staticPlacement: SIMD3<Int32>?
        let staticScale: SIMD3<Int32>?
        let rawActionIndex: Int32
        let rawActionElapsed: Int32
        let rawActionClockRemainder: Int32
        let rawActionSpeed: Int32
        let rawAnimationSpeed: Int32
        let nativeActionIndex: Int32
        let nativeActionElapsed: Int32
        let layerTiming: ImagePayload.LayerTiming
        let layerAuxiliaryFlags: SaveReaderCursor.Reference
        let textureSlots: [ImagePayload.TextureSlot]
        let rawImageDrawGate: UInt8
        let rawImageEnableFlag: UInt8
        let nextDecodedOffset: Int

        /// Earlier local writers use this tuple for an unselected background.
        /// The native reader can still select an action for a drawable resource.
        var isNativeResetMotionState: Bool {
            Self.isNativeResetMotionState(rawActionIndex: rawActionIndex,
                rawActionElapsed: rawActionElapsed, rawActionClockRemainder: rawActionClockRemainder,
                rawActionSpeed: rawActionSpeed, rawAnimationSpeed: rawAnimationSpeed)
        }

        static func isNativeResetMotionState(rawActionIndex: Int32, rawActionElapsed: Int32,
                                             rawActionClockRemainder: Int32, rawActionSpeed: Int32,
                                             rawAnimationSpeed: Int32) -> Bool {
            rawActionIndex == 0 && rawActionElapsed == 0 && rawActionClockRemainder == 100 &&
                rawActionSpeed == 100 && rawAnimationSpeed == 0
        }

        // FUN_005ac0b8 serializes TImageLib.FBaseFilename (+0x94) immediately
        // after the 0xa5e-byte fixed record. RTTI identifies that field, and
        // FUN_005abb34 calls FUN_005ad744 only when it is nonempty. With no
        // child texture slots, this proves an empty external file-resource
        // identity; it does not prove message pixels or callback equivalence.
        static func hasVerifiedEmptyFileResource(source: SaveReaderCursor.Reference?,
                                                 textureSlots: [ImagePayload.TextureSlot]) -> Bool {
            source == nil && textureSlots.isEmpty
        }

        /// Candidate for the primary-buffer path only. Additional native
        /// queues and the original renderer are not reconstructed here.
        func primaryText(in state: Data) throws -> (displayed: String, pending: String,
                                                      displayedOutput: [ScriptStorage.MessageObject.Output],
                                                      pendingOutput: [ScriptStorage.MessageObject.Output]) {
            guard let primary = textStrings.first, primary.length <= 16_384,
                  rawTextCursor >= 0, Int(rawTextCursor) <= primary.length / 2 else {
                throw ResourceError.rejected("saved_message_text_cursor_outside_profile")
            }
            let text = try primary.utf16Text(in: state)
            guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
                throw ResourceError.rejected("saved_message_text_control_outside_profile")
            }
            let start = state.startIndex + primary.decodedOffset
            let split = start + Int(rawTextCursor) * 2
            let end = start + primary.length
            guard let displayed = String(data: Data(state[start..<split]), encoding: .utf16LittleEndian),
                  let pending = String(data: Data(state[split..<end]), encoding: .utf16LittleEndian) else {
                throw ResourceError.rejected("saved_message_text_cursor_not_unicode_boundary")
            }
            let displayedOutput = try ScriptStorage.MessageObject.parseOutput(displayed)
            let pendingOutput = try ScriptStorage.MessageObject.parseOutput(pending)
            guard displayedOutput.count + pendingOutput.count <= 128 else {
                throw ResourceError.rejected("saved_message_text_operation_limit")
            }
            return (displayed, pending, displayedOutput, pendingOutput)
        }
    }

    struct TextObjectPayload {
        let decodedOffset: Int
        let baseField: Int32
        let declaredLineCount: Int
        let lines: [String]
    }

    struct Record {
        let decodedOffset: Int
        let valueOffset: Int?
        let nextDecodedOffset: Int
        let header: Data
        let textFields: [String]
        let values: Values
    }
}
