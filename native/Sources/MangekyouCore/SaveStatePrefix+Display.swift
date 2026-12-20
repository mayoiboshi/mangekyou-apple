import Foundation

extension SaveStatePrefix {
    package struct ARGBHeader: Encodable, Sendable {
        package let mode: UInt8
        package let firstPayloadLength: Int
        package let secondPayloadLength: Int

        package init(_ data: Data) throws {
            let magic = Data("ARGBSaveData1".utf8) + Data(repeating: 0, count: 3)
            guard data.count >= 25, data.starts(with: magic) else {
                throw ResourceError.rejected("invalid_saved_argb_header")
            }
            mode = data[data.startIndex + 16]
            firstPayloadLength = Int(Int32(bitPattern: try data.u32(17)))
            secondPayloadLength = Int(Int32(bitPattern: try data.u32(21)))
            guard firstPayloadLength >= 0, secondPayloadLength >= 0,
                  firstPayloadLength <= data.count - 25,
                  secondPayloadLength == data.count - 25 - firstPayloadLength else {
                throw ResourceError.rejected("invalid_saved_argb_payload_lengths")
            }
        }
    }

    package struct ImageLibrarySummary: Encodable, Sendable {
        struct Slot: Encodable, Sendable {
            let index: Int
            let name: SaveReaderCursor.Reference?
            let embeddedOffset: Int
            let embeddedLength: Int
            let embeddedSignature: String?
            let nativeReloadRequested: Bool
            let nativeDecoder: String?
        }
        let decodedOffset: Int
        let byteLength: Int
        let sourceName: SaveReaderCursor.Reference?
        let slots: [Slot]
        let generators: [SaveImageGenerators.Record]
    }

    static func imageDecoder(for name: String) -> String? {
        let decoders = ["bmp": "BMP", "jpg": "JPEG", "png": "PNG", "dpng": "DPNG", "argb": "ARGB"]
        return decoders[asciiLower((name as NSString).pathExtension)]
    }

    static func imageDecoder(_ decoder: String?, accepts signature: String) -> Bool {
        guard let decoder else { return false }
        if decoder == "PNG" || decoder == "DPNG" {
            return signature == "PNG" || signature == "DPNG"
        }
        return decoder == signature
    }

    package struct DisplaySummary: Encodable, Sendable {
        package struct Reload: Encodable, Sendable {
            package struct Transform: Encodable, Sendable {
                package let translationX: Int32
                package let translationY: Int32
                package let scaleX: Double
                package let scaleY: Double
                package let rotationTurns: Double
            }
            let resource: SaveReaderCursor.Reference
            let rawOperands: [Int32]
            let normalizedOperands: [Double]
            package let transform: Transform

            package func readImage(in state: Data, repository: inout ScriptRepository) throws -> (ScriptModuleReference, Data) {
                let path = try resource.utf16Text(in: state)
                guard !path.isEmpty, path.utf8.count <= 4096 else {
                    throw ResourceError.rejected("saved_display_resource_name_outside_profile")
                }
                let (source, bytes) = try repository.readResource(path, byteLimit: 16 * 1024 * 1024)
                let signature = InventoryScanner.signature(Data(bytes.prefix(16)))
                guard SaveStatePrefix.imageDecoder(SaveStatePrefix.imageDecoder(for: path), accepts: signature) else {
                    throw ResourceError.rejected("saved_display_resource_native_decoder_mismatch")
                }
                return (source, bytes)
            }

        }
        package struct ProceduralRect: Encodable, Sendable {
            package let left: Int32
            package let top: Int32
            package let right: Int32
            package let bottom: Int32
            package let colorARGB: UInt32

            init(_ text: String) throws {
                let fields = text.split(separator: ",", omittingEmptySubsequences: false)
                guard fields.count == 6, asciiLower(String(fields[0])) == "rect" else {
                    throw ResourceError.rejected("saved_display_rect_field_count")
                }
                func value(_ index: Int, fallback: Int32) throws -> Int32 {
                    let field = String(fields[index])
                    if field.isEmpty { return fallback }
                    guard let number = ScriptExpression.integerTextCache(field) else {
                        throw ResourceError.rejected("saved_display_rect_invalid_number")
                    }
                    return number
                }
                left = try value(1, fallback: 0)
                top = try value(2, fallback: 0)
                right = try value(3, fallback: 800)
                bottom = try value(4, fallback: 600)
                colorARGB = UInt32(bitPattern: try value(5, fallback: -1))
                guard right >= left, bottom >= top else {
                    throw ResourceError.rejected("saved_display_rect_inverted_edges")
                }
            }
        }
        struct ObjectSurfaceReplacement: Encodable, Sendable {
            let objectIndex: Int
            let displaySurfaceIndex: Int
            let embeddedOffset: Int?
            let requiresLiveDisplayFlags: Bool
        }
        let decodedOffset: Int
        let rawMode: UInt8
        let capturePriority: Int32?
        let surfaces: [ImageLibrarySummary.Slot]
        let nestedImageLibraryOffset: Int?
        let objectSurfaceReplacements: [ObjectSurfaceReplacement]?
        let postReplacementReloadRequested: Bool?
        let nestedImageLibrarySource: SaveReaderCursor.Reference?
        package let proceduralRect: ProceduralRect?
        package let proceduralRectIssue: String?
        package let externalReload: Reload?
    }

    package struct DisplayState: Encodable, Sendable {
        package let calValOffset: Int
        package let imageLibraries: [ImageLibrarySummary]
        package let display: DisplaySummary
    }

    package func inspectDisplayState(in state: Data) throws -> DisplayState {
        var libraries: [ImageLibrarySummary] = []
        var display: DisplaySummary?
        let offset = try locateCalVal(in: state, visitImageLibrary: { libraries.append($0) },
                                      visitDisplay: { display = $0 })
        guard let display else { throw ResourceError.rejected("saved_display_record_unavailable") }
        return .init(calValOffset: offset, imageLibraries: libraries, display: display)
    }

    package func inspectDisplay(in state: Data) throws -> DisplaySummary {
        var display: DisplaySummary?
        _ = try locateCalVal(in: state, visitImageLibrary: nil, visitDisplay: { display = $0 })
        guard let display else { throw ResourceError.rejected("saved_display_record_unavailable") }
        return display
    }

    package func displaySurfaceBytes(in state: Data, index: Int) throws -> Data {
        var selected: ImageLibrarySummary.Slot?
        _ = try locateCalVal(in: state, visitImageLibrary: nil, visitDisplay: { display in
            selected = display.surfaces.first { $0.index == index }
        })
        guard let selected else { throw ResourceError.rejected("saved_display_surface_unavailable") }
        guard let signature = selected.embeddedSignature,
              Self.imageDecoder(selected.nativeDecoder, accepts: signature) else {
            throw ResourceError.rejected("saved_display_surface_format_unsupported")
        }
        guard selected.embeddedLength <= 16 * 1024 * 1024 else {
            throw ResourceError.rejected("saved_display_surface_decode_budget")
        }
        let start = state.startIndex + selected.embeddedOffset
        return Data(state[start..<(start + selected.embeddedLength)])
    }

    /// Replace an embedded surface in the existing display profile. The host
    /// owns image encoding and validates the captured image before calling.
    func replacingDisplaySurface(in state: Data, index: Int, payload: Data) throws -> Data {
        let display = try inspectDisplay(in: state)
        guard let slot = display.surfaces.first(where: { $0.index == index }),
              slot.embeddedLength > 0, !payload.isEmpty,
              payload.count <= SaveEnvelope.maxFileBytes - (state.count - slot.embeddedLength),
              slot.embeddedSignature == InventoryScanner.signature(payload),
              Self.imageDecoder(slot.nativeDecoder, accepts: InventoryScanner.signature(payload)) else {
            throw ResourceError.rejected("saved_display_surface_write_outside_profile")
        }
        let start = state.startIndex + slot.embeddedOffset
        var result = state
        var encoded = withUnsafeBytes(of: Int32(payload.count).littleEndian) { Data($0) }
        encoded.append(payload)
        result.replaceSubrange((start - 4)..<(start + slot.embeddedLength), with: encoded)
        guard try displaySurfaceBytes(in: result, index: index) == payload else {
            throw ResourceError.rejected("saved_display_surface_write_roundtrip")
        }
        return result
    }

    @discardableResult
    static func walkImageLibrary(_ bytes: UnsafeRawBufferPointer, take: (Int) throws -> Int,
                                 integer: () throws -> Int, stringRange: () throws -> Range<Int>,
                                 imageSlot: ((Int, Range<Int>, Int, Int, Bool) -> ImageLibrarySummary.Slot)? = nil,
                                 visitUserInteger: ((Range<Int>) -> Void)? = nil,
                                 visitUserString: ((Range<Int>) -> Void)? = nil,
                                 visitSoundName: ((Range<Int>) -> Void)? = nil,
                                 visitFilterName: ((Range<Int>) -> Void)? = nil,
                                 visitLayerAuxiliaryBytes: ((Range<Int>) -> Void)? = nil,
                                 visitGeneratorGroup: ((Range<Int>, [SaveImageGenerators.Record]) -> Void)? = nil,
                                 visitAnchorName: ((Range<Int>) -> Void)? = nil,
                                 visit: ((Int, Int, Range<Int>, [ImageLibrarySummary.Slot], [SaveImageGenerators.Record]) -> Void)? = nil) throws -> Bool {
        let start = try take(0xA5E)
        let sourceRange = try stringRange()
        var slots: [ImageLibrarySummary.Slot] = []
        for index in 0..<33 {
            let name = try stringRange()
            let length = try integer()
            let payload = try take(length)
            if let imageSlot, !name.isEmpty || length != 0 {
                slots.append(imageSlot(index, name, payload, length, length != 0))
            }
        }
        for _ in 0..<32 {
            let sound = try stringRange()
            visitSoundName?(sound)
        }
        for _ in 0..<32 {
            let name = try stringRange()
            visitFilterName?(name)
        }
        let auxiliaryStart = try take(256)
        visitLayerAuxiliaryBytes?(auxiliaryStart..<(auxiliaryStart + 256))
        var generators: [SaveImageGenerators.Record] = []
        let visitGenerator: ((SaveImageGenerators.Record) -> Void)? =
            imageSlot == nil ? nil : { generators.append($0) }
        for _ in 0..<4 { try SaveImageGenerators.skip(bytes, take: take, visit: visitGenerator) }
        try SaveImageGenerators.skipGroup(bytes, take: take, visit: visitGenerator, visitGroup: visitGeneratorGroup)
        for _ in 0..<8 {
            let integerOffset = try take(4)
            visitUserInteger?(integerOffset..<(integerOffset + 4))
            let text = try stringRange()
            visitUserString?(text)
        }
        let anchor = try stringRange()
        visitAnchorName?(anchor)
        visit?(start, try take(0), sourceRange, slots, generators)
        return !sourceRange.isEmpty
    }

    /// Walk the two image libraries and display records in serialization order.
    package func locateCalVal(in state: Data) throws -> Int {
        try locateCalVal(in: state, visitImageLibrary: nil, visitDisplay: nil)
    }

    func locateCalVal(in state: Data, visitImageLibrary: ((ImageLibrarySummary) -> Void)?,
                      visitDisplay: ((DisplaySummary) -> Void)?) throws -> Int {
        try state.withUnsafeBytes { bytes in
            var offset = nextDecodedOffset
            func take(_ size: Int) throws -> Int {
                guard offset >= 0, offset <= bytes.count, size >= 0, size <= bytes.count - offset else {
                    throw ResourceError.rejected("invalid_save_image_display_bounds")
                }
                let start = offset
                offset += size
                return start
            }
            func integer() throws -> Int {
                Int(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(4), as: Int32.self)))
            }
            func stringRange() throws -> Range<Int> {
                let size = Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(2), as: Int16.self))) * 2
                let start = try take(size)
                return start..<(start + size)
            }
            func imageSlot(index: Int, nameRange: Range<Int>, payload: Int, length: Int, reloadRequested: Bool) -> ImageLibrarySummary.Slot {
                let name = nameRange.isEmpty ? nil : SaveReaderCursor.Reference(
                    decodedOffset: nameRange.lowerBound, length: nameRange.count,
                    sha256: Data(bytes[nameRange]).sha256Hex)
                let signature = length == 0 ? nil : InventoryScanner.signature(
                    Data(bytes[payload..<(payload + min(length, 16))]))
                // Both readers call 0x54f0c4, whose helper selects by saved suffix.
                let text = try? name?.utf16Text(in: state)
                let decoder = text.flatMap(Self.imageDecoder(for:))
                return .init(index: index, name: name, embeddedOffset: payload, embeddedLength: length,
                             embeddedSignature: signature, nativeReloadRequested: reloadRequested,
                             nativeDecoder: reloadRequested ? decoder : nil)
            }
            func imageLibrary() throws -> Bool {
                try Self.walkImageLibrary(bytes, take: take, integer: integer, stringRange: stringRange,
                    imageSlot: visitImageLibrary == nil ? nil : imageSlot, visit: { start, end, sourceRange, slots, generators in
                        guard let visitImageLibrary else { return }
                        let source = sourceRange.isEmpty ? nil : SaveReaderCursor.Reference(
                            decodedOffset: sourceRange.lowerBound, length: sourceRange.count,
                            sha256: Data(bytes[sourceRange]).sha256Hex)
                        visitImageLibrary(.init(decodedOffset: start, byteLength: end - start,
                                                sourceName: source, slots: slots, generators: generators))
                    })
            }

            _ = try imageLibrary()
            _ = try imageLibrary()
            let display = try take(140)
            let displayName = try stringRange()
            var surfaces: [ImageLibrarySummary.Slot] = []
            for (index, flag) in bytes[(display + 33)..<(display + 35)].enumerated() where flag == 1 {
                let nameRange = try stringRange()
                let length = try integer()
                let payload = try take(length)
                if visitDisplay != nil {
                    surfaces.append(imageSlot(index: index, nameRange: nameRange, payload: payload, length: length,
                                              reloadRequested: true))
                }
            }
            let mode = bytes[display + 9]
            let nestedOffset = mode == 9 ? offset : nil
            let nestedReload = nestedOffset == nil ? nil : try imageLibrary()
            var reload: DisplaySummary.Reload?
            if visitDisplay != nil, mode == 4 || mode == 5 {
                // 0x692518–0x692532 passes these signed words to 0x693cb0.
                let raw = (0..<5).map {
                    Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: display + 52 + $0 * 4, as: Int32.self))
                }
                let divisors: [Double] = [1, 1, 100, 100, 360]
                let normalized = zip(raw, divisors).map { Double($0) / $1 }
                // 0x5368cd/0x5368da scale around the target center; 0x536929/0x536938 then translate.
                let transform = DisplaySummary.Reload.Transform(translationX: raw[0], translationY: raw[1],
                    scaleX: normalized[2], scaleY: normalized[3], rotationTurns: normalized[4])
                reload = .init(resource: .init(decodedOffset: displayName.lowerBound, length: displayName.count,
                                               sha256: Data(bytes[displayName]).sha256Hex),
                               rawOperands: raw, normalizedOperands: normalized, transform: transform)
            }
            let nestedSource = mode == 9 && !displayName.isEmpty ? SaveReaderCursor.Reference(
                decodedOffset: displayName.lowerBound, length: displayName.count,
                sha256: Data(bytes[displayName]).sha256Hex) : nil
            var rect: DisplaySummary.ProceduralRect?
            var rectIssue: String?
            if visitDisplay != nil, let nestedSource,
               let text = try? nestedSource.utf16Text(in: state), asciiLower(text).hasPrefix("rect,") {
                do { rect = try .init(text) }
                catch { rectIssue = String(describing: error) }
            }
            // 0x692565 and 0x692594 replace object image payloads before
            // loading the nested library. The second checks live flags.
            let replacements: [DisplaySummary.ObjectSurfaceReplacement]? = mode == 9 ? (0..<2).map { index in
                .init(objectIndex: index, displaySurfaceIndex: index,
                      embeddedOffset: surfaces.first { $0.index == index }?.embeddedOffset,
                      requiresLiveDisplayFlags: index == 1)
            } : nil
            // 0x6925b2 restores at +0x44, and eff ?c reads priority at +0x61.
            let capturePriority = mode == 1
                ? Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: display + 29, as: Int32.self)) : nil
            visitDisplay?(.init(decodedOffset: display, rawMode: mode, capturePriority: capturePriority, surfaces: surfaces,
                                nestedImageLibraryOffset: nestedOffset, objectSurfaceReplacements: replacements,
                                postReplacementReloadRequested: nestedReload, nestedImageLibrarySource: nestedSource,
                                proceduralRect: rect, proceduralRectIssue: rectIssue, externalReload: reload))

            _ = try take(69)
            let count = try integer()
            guard (0...min(65_535, (bytes.count - offset) / 12)).contains(count) else {
                throw ResourceError.rejected("invalid_post_display_count")
            }
            for _ in 0..<count {
                _ = try take(4)
                for _ in 0..<4 { _ = try stringRange() }
            }
            _ = try take(4)
            for _ in 0..<27 {
                _ = try stringRange()
                _ = try take(12)
            }
            _ = try take(141)
            return offset
        }
    }
}
