import Foundation

/// Camera, movie and text dialog records before the legacy CalVal block.
package struct SaveLegacyPresentationState: Encodable {
    private static let cameraSize = 0xa1
    private static let taggedMovieMarker: UInt32 = 0xfe86_3265
    private static let taggedMovieSize = 0x1a4

    static func title03AtRestRecord() throws -> Data {
        func word(_ value: Int32) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        // TCamera is distinct from camex. The reset calls 0x533af4 with
        // zero duration and translations and identity X/Y scales.
        var camera = Data(repeating: 0, count: cameraSize)
        camera[0x20] = 1
        for offset in [0x21, 0x25, 0x29, 0x2d, 0x31, 0x35] {
            camera.replaceSubrange(offset..<(offset + 4), with: word(1_000))
        }

        // The standalone movie controller has no open file in this state.
        // 0x5377d0 writes the marker and the fixed record from instance +0x14.
        var movie = Data(repeating: 0, count: taggedMovieSize)
        let resetWords: [(Int, Int32)] = [
            (0x08, 10_000), (0x0c, 200), (0x10, 200),
            (0x98, 255), (0xa0, 3), (0xa4, 15),
        ]
        for (offset, value) in resetWords {
            movie.replaceSubrange(offset..<(offset + 4), with: word(value))
        }
        var record = camera + word(Int32(bitPattern: taggedMovieMarker)) + movie
        // The text input dialog's stock caption, prompt and empty input.
        for value in ["テキスト入力ダイアログ", "入力してください。", ""] {
            let bytes = try encodeScriptCP932(value)
            withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { record.append(contentsOf: $0) }
            record.append(bytes)
        }
        record.append(word(-1))
        return record
    }

    struct MovieRecord: Encodable {
        let fixedRecord: SaveReaderCursor.Reference
        let marker: UInt32?
        let version: Int32
        let filename: SaveReaderCursor.Reference
    }

    struct TextDialog: Encodable {
        let offset: Int
        let strings: [SaveReaderCursor.Reference]
        let integerField: Int32
    }

    let camera: SaveReaderCursor.Reference
    let movie: MovieRecord
    let textDialog: TextDialog
    package let variableSectionOffset: Int

    package init(state: Data, after graphicsKeys: SaveLegacyGraphicAndKeyState) throws {
        let start = graphicsKeys.nextDecodedOffset
        guard (0...state.count).contains(start), state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_presentation_state_bounds")
        }
        (camera, movie, textDialog, variableSectionOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: start)
            let camera = try input.reference(length: Self.cameraSize)
            let movie = try Self.readMovie(in: &input)
            let dialogOffset = input.offset
            let strings = try (0..<3).map { _ in try input.ansiString() }
            let dialog = TextDialog(offset: dialogOffset, strings: strings, integerField: try input.integer())
            let variableStart = input.offset
            let tag = try input.take(8)
            guard bytes[tag..<(tag + 8)].elementsEqual("CalVal\0\0".utf8), try input.integer() == 1 else {
                throw ResourceError.rejected("legacy_calval_header_mismatch")
            }
            _ = try input.take(4)
            return (camera, movie, dialog, variableStart)
        }
    }

    func bytes(in state: Data) throws -> Data {
        let start = camera.decodedOffset
        guard (0...state.count).contains(start), (start...state.count).contains(variableSectionOffset) else {
            throw ResourceError.rejected("legacy_presentation_record_bounds")
        }
        return state.subdata(in: start..<variableSectionOffset)
    }

    func replacing(in state: Data, with record: Data) throws -> Data {
        let previous = try bytes(in: state)
        guard record.count <= SaveEnvelope.maxFileBytes - (state.count - previous.count) else {
            throw ResourceError.rejected("legacy_presentation_replacement_size_limit")
        }
        var result = Data(state.prefix(camera.decodedOffset))
        result.append(record)
        result.append(state.suffix(from: variableSectionOffset))
        return result
    }

    private static func readMovie(in input: inout LegacyStateCursor) throws -> MovieRecord {
        let start = input.offset
        let signature = UInt32(bitPattern: try input.integer())
        // 0x53759c rewinds if the format marker is absent.
        let tagged = signature == taggedMovieMarker
        if !tagged { input.offset = start }
        let fixed = try input.reference(length: tagged ? taggedMovieSize : 0x9c)
        let filenameOffset = fixed.decodedOffset + (tagged ? 0x14 : 0x10)
        let filenameLength = Int(input.bytes[filenameOffset])
        guard filenameLength <= 127 else { throw ResourceError.rejected("legacy_movie_filename_length") }
        let filenameStart = filenameOffset + 1
        let filename = SaveReaderCursor.Reference(decodedOffset: filenameStart, length: filenameLength,
            sha256: Data(input.bytes[filenameStart..<(filenameStart + filenameLength)]).sha256Hex)
        let version = tagged ? Int32(littleEndian: input.bytes.loadUnaligned(
            fromByteOffset: fixed.decodedOffset + 0xa0, as: Int32.self)) : 0
        return .init(fixedRecord: fixed, marker: tagged ? signature : nil, version: version, filename: filename)
    }
}
