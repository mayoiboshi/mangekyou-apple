#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MangekyouCore
@testable import MangekyouMedia

final class AbmpRecipeParserTests: XCTestCase {
    private func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var encoded = value.littleEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }

    private func paddedTag(_ name: String) -> Data {
        var tag = Data(name.utf8)
        if tag.count < 16 {
            tag.append(Data(repeating: 0, count: 16 - tag.count))
        }
        return tag
    }

    private func makeTinyPNG(width: Int = 2, height: Int = 2) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let data = NSMutableData()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ),
        let image = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ResourceError.rejected("test_png_encode_failed")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ResourceError.rejected("test_png_finalize_failed")
        }
        return data as Data
    }

    private func buildAbmp12(
        dataTag: String,
        dataPayload: Data,
        images: [(tag: String, version: UInt32?, name: String, typeCode: UInt8, payload: Data)],
        includeEmptySoundTail: Bool = false
    ) -> Data {
        var out = paddedTag("abmp12")
        out.append(paddedTag(dataTag))
        appendLE(&out, UInt32(dataPayload.count))
        out.append(dataPayload)

        out.append(paddedTag("abimage10"))
        out.append(UInt8(images.count))
        for img in images {
            out.append(paddedTag(img.tag))
            if img.tag == "abimgdat15" {
                let ver = img.version ?? 1
                appendLE(&out, ver)
                let uni = img.name.data(using: .utf16LittleEndian) ?? Data()
                appendLE(&out, UInt16(uni.count / 2))
                out.append(uni)
                appendLE(&out, UInt16(0))
                out.append(img.typeCode)
                appendLE(&out, UInt32(0))
                appendLE(&out, UInt32(0))
                appendLE(&out, UInt32(0))
                if ver == 2 {
                    out.append(Data(repeating: 0, count: 12))
                }
                out.append(UInt8(1))
                appendLE(&out, UInt32(0))
            } else {
                let rawName = img.name.data(using: .utf8) ?? Data()
                appendLE(&out, UInt16(rawName.count))
                out.append(rawName)
                if img.tag != "abimgdat10" { appendLE(&out, UInt16(0)) }
                out.append(img.typeCode)
                if img.tag == "abimgdat13" {
                    appendLE(&out, UInt32(0))
                    appendLE(&out, UInt32(0))
                    appendLE(&out, UInt32(0))
                } else if img.tag == "abimgdat14" {
                    appendLE(&out, UInt32(0))
                    appendLE(&out, UInt32(0))
                    appendLE(&out, UInt32(0))
                    out.append(Data(repeating: 0, count: 64))
                }
            }
            appendLE(&out, UInt32(img.payload.count))
            out.append(img.payload)
        }

        out.append(paddedTag("absound10"))
        if includeEmptySoundTail {
            out.append(UInt8(2))
            let tail = Data([0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00])
            out.append(paddedTag("absnddat12"))
            out.append(tail)
            out.append(paddedTag("absnddat12"))
            out.append(tail)
        } else {
            out.append(UInt8(0))
        }
        return out
    }

    private func buildNarrowMetadata(motionName: String, memo: Data = Data(),
                                     layer: String = "ablayer18", keys: [Data]? = nil) -> Data {
        var out = Data([0x06, 0x00]) + Data("NoName".utf8)
        appendLE(&out, Int32(1))
        appendLE(&out, Int32(1280))
        appendLE(&out, Int32(720))
        appendLE(&out, Int32(1000))
        if layer != "ablayer16" {
            appendLE(&out, Int32(100))
            appendLE(&out, Int32(5))
        }
        appendLE(&out, UInt16(memo.count))
        out.append(memo)

        out.append(UInt8(1))
        out.append(paddedTag("abmotion10"))
        let mBytes = Data(motionName.utf8)
        appendLE(&out, UInt16(mBytes.count))
        out.append(mBytes)
        out.append(UInt8(1))

        let frames = keys ?? [Int32(0), 500].map { tick in
            var key = Data(repeating: 0, count: 162)
            let tickLE = tick.littleEndian
            withUnsafeBytes(of: tickLE) { key.replaceSubrange(0..<4, with: $0) }
            key[4] = tick == 0 ? 4 : 0
            key[0x35] = 255
            return key
        }
        out.append(paddedTag(layer))
        appendLE(&out, UInt16(0))
        out.append(contentsOf: [1, UInt8(frames.count), 0])
        for key in frames { out.append(key) }
        return out
    }

    private func buildAbdata15Metadata(motionName: String, scalars: String = "") -> Data {
        var out = Data()
        let rootName = "NoName".data(using: .utf16LittleEndian) ?? Data()
        appendLE(&out, UInt16(rootName.count / 2))
        out.append(rootName)
        appendLE(&out, Int32(2))
        appendLE(&out, Int32(1280))
        appendLE(&out, Int32(720))
        appendLE(&out, Int32(0))
        let meta = scalars.data(using: .utf16LittleEndian) ?? Data()
        appendLE(&out, UInt16(meta.count / 2))
        out.append(meta)

        out.append(UInt8(1))
        out.append(paddedTag("abmotion12"))
        out.append(Data(repeating: 0, count: 4))
        let mBytes = motionName.data(using: .utf16LittleEndian) ?? Data()
        appendLE(&out, UInt16(mBytes.count / 2))
        out.append(mBytes)
        out.append(Data(repeating: 0, count: 12))
        out.append(UInt8(1))

        out.append(paddedTag("ablayer25"))
        appendLE(&out, UInt16(0))
        out.append(UInt8(1))
        appendLE(&out, UInt32(2))
        out.append(UInt8(0))
        appendLE(&out, UInt32(0x1CC))
        for tick: Int32 in [0, 250] {
            var key = Data(repeating: 0, count: 0x1CC)
            let tickLE = tick.littleEndian
            withUnsafeBytes(of: tickLE) { key.replaceSubrange(0..<4, with: $0) }
            key[4] = 4
            key[0xC4] = 255
            out.append(key)
        }
        return out
    }

    func testFirstLegacyControlsUseTheirOwnKeyWidthsAndClockFields() throws {
        for (tag, version, stride, memo) in [("abdata12",15,92,24), ("abdata12",17,162,24), ("abdata13",17,162,32)] {
            var data = Data([6,0]) + Data("NoName".utf8)
            data.append(Data(repeating:0, count:memo - data.count))
            data.append(contentsOf:[2,0,65,66,1])
            data.append(paddedTag("abmotion10"))
            data.append(contentsOf:[4,0,84,101,115,116,1])
            data.append(paddedTag("ablayer\(version)"))
            data.append(contentsOf:[0,0,1,2,0])
            var key = Data(repeating:0,count:stride)
            key[4] = 6
            key[0x1c] = 102
            key[0x1e] = 24
            key[0x2c] = 208
            key[0x34] = 8
            key[0x35] = 1
            key[0x36] = 255
            if version == 17 { key[0x89] = 3 }
            data.append(key)
            let second = data.count
            key[0] = 250
            key[4] = 4
            key[0x24] = 32
            key[0x28] = 127
            key[0x29] = 127
            key[0x2a] = 127
            data.append(key)
            let result = try FirstLegacyMotion.decode(data,tag:tag)
            XCTAssertEqual(result.version,version)
            XCTAssertEqual(result.members.map(\.name),["Test"])
            let layer = try XCTUnwrap(result.members.first?.layers.first)
            XCTAssertEqual(layer.keys.map(\.time),[0,250])
            XCTAssertEqual(layer.keys.first?.width,102)
            XCTAssertEqual(layer.keys.first?.height,24)
            XCTAssertEqual(layer.keys.first?.alpha,208)
            XCTAssertEqual(layer.keys.first?.target,version == 15 ? 1 : 3)
            XCTAssertEqual(layer.keys.last?.add, 32)
            XCTAssertEqual(layer.keys.last?.multiplier, 0x7f7f7f)
            XCTAssertThrowsError(try FirstLegacyMotion.decode(data.dropLast(),tag:tag))
            XCTAssertThrowsError(try FirstLegacyMotion.decode(data + Data([0]),tag:tag))
            data[second] = 0
            XCTAssertThrowsError(try FirstLegacyMotion.decode(data,tag:tag))
        }
    }

    func testAbdata13WithImageSlotsAndEmptySoundTail() throws {
        let png = try makeTinyPNG(width: 4, height: 3)
        let meta = buildNarrowMetadata(motionName: "*Enable", memo: Data("*value[2]=42\n".utf8))
        let container = buildAbmp12(
            dataTag: "abdata13",
            dataPayload: meta,
            images: [
                (tag: "abimgdat11", version: nil, name: "bg", typeCode: 2, payload: png),
                (tag: "abimgdat13", version: nil, name: "fg", typeCode: 2, payload: png),
                (tag: "abimgdat14", version: nil, name: "empty", typeCode: 2, payload: Data()),
            ],
            includeEmptySoundTail: true
        )
        let recipes = try AbmpRecipeBuilder.buildRecipes(from: container)
        XCTAssertEqual(recipes.count, 2)
        let first = recipes[0]
        XCTAssertEqual(first.format, "PNG")
        XCTAssertEqual(first.name, "bg.png")
        XCTAssertEqual(first.width, 4)
        XCTAssertEqual(first.height, 3)
        XCTAssertEqual(first.image_slot, 0)
        XCTAssertEqual(first.image_anchor_words, [0, 0, 0])
        XCTAssertEqual(first.extended_scalar_values, [2: 42])
        XCTAssertEqual(first.memo_lines, ["*value[2]=42"])
        XCTAssertEqual(first.motion_name_candidates, ["*Enable"])
        XCTAssertEqual(first.motion_canvas_inputs?.width, 1280)
        XCTAssertEqual(first.motion_canvas_inputs?.height, 720)
        XCTAssertEqual(first.motion_duration_inputs?.duration, 1000)
        XCTAssertEqual(first.motion_duration_inputs?.loop_start, 100)
        XCTAssertEqual(first.motion_update_threshold?.effective_value, 5)
        XCTAssertEqual(first.motion_key_types?[0], [0, 4])
        XCTAssertEqual(first.motion_layer_flags?[0], [1])
        XCTAssertEqual(first.motion_timelines?[0]?.count, 1)
        XCTAssertEqual(first.motion_timelines?[0]?[0].count, 2)
        XCTAssertEqual(first.motion_clock_timelines?[0]?[0].count, 2)

        XCTAssertEqual(recipes[1].name, "fg.png")
        XCTAssertEqual(recipes[1].image_slot, 1)
        XCTAssertEqual(recipes[1].image_anchor_words, [0, 0, 0])
    }

    func testNarrowType4ColorsReachDynamicTimelinesAndTextureRaster() throws {
        let png = try makeTinyPNG()
        for layer in ["ablayer16", "ablayer18", "ablayer21"] {
            let is16 = layer == "ablayer16"
            let is21 = layer == "ablayer21"
            func frame(_ tick: UInt32, _ kind: UInt8, _ add: UInt32, _ mul: UInt32) -> Data {
                var key = Data(repeating: 0, count: is21 ? 440 : (is16 ? 145 : 162))
                func word(_ offset: Int, _ value: UInt32) {
                    withUnsafeBytes(of: value.littleEndian) { key.replaceSubrange(offset..<(offset + 4), with: $0) }
                }
                word(0, tick)
                key[4] = kind
                key[is21 ? 0x90 : 0x1c] = 100
                key[is21 ? 0x94 : 0x1e] = 100
                if !is16 { key[is21 ? 0x98 : 0x96] = 100 }
                key[is21 ? 0xc4 : (is16 ? 0x2c : 0x35)] = 255
                word(is21 ? 0xbc : 0x24, add)
                word(is21 ? 0xc0 : 0x28, mul)
                return key
            }
            var glow = frame(600, 4, 0, 0x7f7f7f)
            glow[is21 ? 8 : 5] = 7
            glow[is21 ? 0xc4 : (is16 ? 0x2c : 0x35)] = 127
            var neutral = frame(200, 4, 0, 0xffffff)
            if !is16 { neutral[is21 ? 12 : 0x91] = 2 }
            let meta = buildNarrowMetadata(motionName: "*OnLock", layer: layer, keys: [
                frame(0, 4, 0, 0xbfbfbf), frame(100, 4, 0x112233, 0xffffff),
                neutral, frame(300, 4, 0, 0),
                frame(400, 1, 0, 0xffffff), frame(500, 6, 0x010203, 0x040506), glow
            ])
            let bytes = buildAbmp12(dataTag: is16 ? "abdata12" : "abdata13", dataPayload: meta,
                images: [(is16 ? "abimgdat11" : "abimgdat13", nil, "bar", 2, png)])
            let source = ScriptModuleReference(logicalPath: "bar.b", sourceFile: "bar.b",
                sourceSHA256: bytes.sha256Hex).wholeFileLocation(byteLength: bytes.count)
            let recipe = ScriptImageRecipe(dynamicLoader: { _ in bytes })
            let lock = try XCTUnwrap(recipe.motionKeys(source, selectedMember: 0, time: 0)?.first)
            let keys = try XCTUnwrap(recipe.validTimelines[source.sourceSHA256]?[0]?.first)
            XCTAssertEqual(keys.map(\.type4_color_inputs),
                           [[0, 0xbfbfbf], [0x112233, 0xffffff], nil, [0, 0], nil, nil, [0, 0x7f7f7f]], layer)
            XCTAssertEqual(keys.compactMap(\.type1_color_inputs), [[0, 0xffffff]], layer)
            XCTAssertEqual(lock.type4_color_inputs, [0, 0xbfbfbf], layer)
            for bindings: [Int32: Data] in [[:], [0: png]] {
                var canvas = [[SIMD4<UInt8>.zero]]
                XCTAssertTrue(try recipe.drawFullTexturePreview(lock, container: bytes,
                    boundTextures: bindings, origin: .zero, canvas: &canvas), layer)
                XCTAssertEqual(canvas[0][0], SIMD4(191, 191, 191, 255), layer)
            }
            let highlight = try XCTUnwrap(recipe.motionKeys(source, selectedMember: 0, time: 600)?.first)
            var canvas = [[SIMD4<UInt8>(10, 20, 30, 255)]]
            XCTAssertTrue(try recipe.drawFullTexturePreview(highlight, container: bytes, origin: .zero,
                canvas: &canvas), layer)
            XCTAssertEqual(canvas[0][0], SIMD4(71, 81, 91, 255), layer)
            let original = canvas
            XCTAssertThrowsError(try recipe.drawFullTexturePreview(lock, container: bytes, origin: .zero,
                hostScale: SIMD2(2, 2), canvas: &canvas)) { error in
                XCTAssertEqual(String(describing: error), "type4_color_raster_geometry_unsupported")
            }
            XCTAssertEqual(canvas, original)
            let plain = try XCTUnwrap(recipe.motionKeys(source, selectedMember: 0, time: 200)?.first)
            XCTAssertTrue(try recipe.drawFullTexturePreview(plain, container: bytes, boundTextures: [0: png],
                origin: .zero, sampling2CandidateSlot: 0, canvas: &canvas), layer)
            XCTAssertEqual(canvas[0][0], SIMD4(repeating: 255), layer)
        }
    }

    func testImplicitZeroAnchorsOnlyForKnownLegacyImageHeaders() throws {
        let png = try makeTinyPNG()
        let bytes = buildAbmp12(dataTag: "abdata13", dataPayload: buildNarrowMetadata(motionName: "Idle"),
            images: [("abimgdat10", nil, "a", 2, png), ("abimgdat11", nil, "b", 2, png),
                     ("abimgdat12", nil, "c", 2, png)])
        let images = try AbmpRecipeBuilder.buildRecipes(from: bytes)
        XCTAssertEqual(images.map(\.image_anchor_words), [[0, 0, 0], [0, 0, 0], nil])
    }

    func testAbdata15V2AndAbimgdat15V2WithLazyRecipeCache() throws {
        let png = try makeTinyPNG(width: 5, height: 6)
        let meta = buildAbdata15Metadata(motionName: "*OffMouse", scalars: "*value[0]=-7\n")
        let container = buildAbmp12(
            dataTag: "abdata15",
            dataPayload: meta,
            images: [
                (tag: "abimgdat15", version: 2, name: "btn", typeCode: 2, payload: png),
            ]
        )
        let sha = ImageMemberRecipe.digest(container)
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var current: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let loadCount = Counter()
        let recipe = ScriptImageRecipe(dynamicLoader: { path in
            XCTAssertEqual(path, "data7.pack/btn.b")
            loadCount.increment()
            return container
        })

        let loc = ScriptLocation(
            sourceFile: "data7.pack/btn.b",
            sourceSHA256: sha,
            byteOffset: 0,
            byteLength: container.count,
            rangeSHA256: sha,
            lineNumber: 1
        )
        XCTAssertEqual(recipe.motionNames(loc), ["*OffMouse"])
        XCTAssertEqual(loadCount.current, 1)
        XCTAssertEqual(recipe.extendedValues(loc), [0: -7])
        XCTAssertEqual(recipe.motionLayerFlags(loc, selectedMember: 0), [1])
        XCTAssertEqual(loadCount.current, 1)
        let dims = try recipe.dimensions(container)
        XCTAssertEqual(dims.0, 5)
        XCTAssertEqual(dims.1, 6)
        XCTAssertEqual(dims.2, 1)
        XCTAssertEqual(try recipe.member(loc, "btn.png")?.length, png.count)
    }

    func testNarrowMemoCanBeTheFirstDynamicLookup() throws {
        // CP932 あ, an empty line, and a final line terminated by LF and NUL padding.
        let text = Data([0x82, 0xa0, 13, 10, 13, 10, 65, 10, 0, 0])
        for (memo, expected): (Data, [String]?) in [
            (text, ["あ", "", "A"]), (Data(), []), (Data(repeating: 65, count: 8193), nil)
        ] {
            let meta = buildNarrowMetadata(motionName: "Idle", memo: memo, layer: "ablayer16",
                keys: [Data(repeating: 0, count: 145)])
            let bytes = buildAbmp12(dataTag: "abdata12", dataPayload: meta, images: [])
            let source = ScriptModuleReference(logicalPath: "test.b", sourceFile: "test.b",
                sourceSHA256: bytes.sha256Hex).wholeFileLocation(byteLength: bytes.count)
            let recipe = ScriptImageRecipe(dynamicLoader: { _ in bytes })
            XCTAssertEqual(recipe.memoLines(source), expected)
        }
    }

    func testMotionOnlyContainer() throws {
        let meta = buildNarrowMetadata(motionName: "Idle")
        let compressed = try SaveBPE.encodeLiterals(meta)
        let container = buildAbmp12(dataTag: "abdata13", dataPayload: compressed, images: [])
        let recipes = try AbmpRecipeBuilder.buildRecipes(from: container)
        XCTAssertEqual(recipes.count, 1)
        XCTAssertEqual(recipes[0].format, "MotionOnly")
        XCTAssertEqual(recipes[0].memo_lines, [])
        XCTAssertEqual(recipes[0].motion_name_candidates, ["Idle"])

        let recipe = ScriptImageRecipe(dynamicLoader: nil)
        let dims = try recipe.dimensions(container)
        XCTAssertEqual(dims.0, 0)
        XCTAssertEqual(dims.1, 0)
        XCTAssertEqual(dims.2, 0)
    }

    private func makeTinyJPEG(width: Int = 4, height: Int = 4) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 128, count: width * height * 4)
        let data = NSMutableData()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ),
        let image = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw ResourceError.rejected("test_jpeg_encode_failed")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ResourceError.rejected("test_jpeg_finalize_failed")
        }
        return data as Data
    }

    func testFirstTitleHoldsOnlyRepeatACompletePreviousFrame() throws {
        let jpeg = try makeTinyJPEG(width: 4, height: 4)
        var bytes = Data(repeating: 0, count: 64)
        bytes.replaceSubrange(0..<6, with: "IMOAVI".utf8)
        bytes.replaceSubrange(12..<17, with: "SOUND".utf8)
        bytes.replaceSubrange(32..<37, with: "MOVIE".utf8)
        bytes[48] = 3
        bytes[52] = 4
        bytes[56] = 4
        func record(_ image: Data) -> Data {
            var data = Data()
            appendLE(&data, UInt32(28 + image.count))
            data.append(Data(repeating: 0, count: 16))
            appendLE(&data, UInt32(image.count))
            appendLE(&data, UInt32(0))
            data.append(image)
            return data
        }
        let frame = record(jpeg), hold = record(Data())
        let valid = bytes + frame + hold + frame
        XCTAssertThrowsError(try AbmpContainerParser.parseImoavi(valid))
        XCTAssertThrowsError(try AbmpContainerParser.parseImoavi(bytes + hold + frame + frame, allowFrameHolds: true))
        var short = hold
        short[0] = 27
        XCTAssertThrowsError(try AbmpContainerParser.parseImoavi(bytes + frame + short + frame, allowFrameHolds: true))
        let decoded = try AbmpContainerParser.parseImoavi(valid, allowFrameHolds: true)
        XCTAssertEqual(decoded.frames.map(\.offset), [92, 92 + frame.count + hold.count])
        XCTAssertEqual(decoded.frames.map(\.length), [jpeg.count, jpeg.count])
    }

    func testEmptyImageSlotPreservesMotionOnlyAndImoaviLastFrameZeroDelta() throws {
        // 1. Empty abimgdat13 slot must not prevent MotionOnly classification.
        let meta = buildNarrowMetadata(motionName: "Flash")
        let compressed = try SaveBPE.encodeLiterals(meta)
        let motionContainer = buildAbmp12(
            dataTag: "abdata13",
            dataPayload: compressed,
            images: [
                (tag: "abimgdat13", version: nil, name: "", typeCode: 3, payload: Data()),
            ]
        )
        let motionRecipes = try AbmpRecipeBuilder.buildRecipes(from: motionContainer)
        XCTAssertEqual(motionRecipes.count, 1)
        XCTAssertEqual(motionRecipes[0].format, "MotionOnly")
        XCTAssertEqual(motionRecipes[0].motion_name_candidates, ["Flash"])

        // 2. Empty slot followed by IMOAVI with recordSize == 0 on last frame preserves image_slot == 1.
        let jpeg = try makeTinyJPEG(width: 4, height: 4)
        var imoavi = Data("IMOAVI\0\0".utf8)
        appendLE(&imoavi, UInt32(100))
        imoavi.append(Data("SOUND\0\0\0".utf8))
        appendLE(&imoavi, UInt32(100))
        appendLE(&imoavi, UInt32(0))
        appendLE(&imoavi, UInt32(0))
        imoavi.append(Data("MOVIE\0\0\0".utf8))
        appendLE(&imoavi, UInt32(100))
        appendLE(&imoavi, UInt32(1000))
        appendLE(&imoavi, UInt32(2))
        appendLE(&imoavi, UInt32(4))
        appendLE(&imoavi, UInt32(4))
        appendLE(&imoavi, UInt32(0))
        for frameIndex in 0..<2 {
            let recordSize: UInt32 = frameIndex == 0 ? UInt32(28 + jpeg.count) : 0
            appendLE(&imoavi, recordSize)
            appendLE(&imoavi, UInt32(0))
            appendLE(&imoavi, UInt32(frameIndex))
            appendLE(&imoavi, UInt32(0))
            appendLE(&imoavi, UInt32(0))
            appendLE(&imoavi, UInt32(jpeg.count))
            appendLE(&imoavi, UInt32(0))
            imoavi.append(jpeg)
        }
        let container = buildAbmp12(
            dataTag: "abdata13",
            dataPayload: compressed,
            images: [
                (tag: "abimgdat13", version: nil, name: "", typeCode: 3, payload: Data()),
                (tag: "abimgdat13", version: nil, name: "noise", typeCode: 4, payload: imoavi),
            ]
        )
        let recipes = try AbmpRecipeBuilder.buildRecipes(from: container)
        XCTAssertEqual(recipes.count, 1)
        XCTAssertEqual(recipes[0].format, "IMOAVI")
        XCTAssertEqual(recipes[0].image_slot, 1)
        XCTAssertEqual(recipes[0].width, 4)
        XCTAssertEqual(recipes[0].height, 4)
        XCTAssertEqual(recipes[0].imoavi_frame_references?.count, 2)
    }
}
#endif
