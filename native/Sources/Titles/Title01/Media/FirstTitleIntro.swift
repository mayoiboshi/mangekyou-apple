import Foundation
import MangekyouCore

/// Bounded index for the supplied title screen. The 4,875 ms track has
/// 117 display slots at 24 Hz. Five empty records hold the preceding frame.
package struct FirstTitleIntro: Sendable {
    package static let digest = "d5db74a6f5fdbc0915e07159886373c55cff1e1a562748425c991bf8fbdf74c3"
    private let data: Data
    private let frames: [ImageMemberRecipe.FrameReference]

    package init(recipe: ScriptImageRecipe, source: ScriptLocation, container: Data) throws {
        guard source.sourceSHA256 == Self.digest, source.rangeSHA256 == Self.digest,
              container.sha256Hex == Self.digest, source.byteOffset == 0, source.byteLength == container.count else {
            throw ResourceError.rejected("first_title_intro_identity")
        }
        recipe.ensureParsed(data: container, digest: Self.digest)
        guard let member = recipe.texturesByContainer[Self.digest]?[0], member.format == "IMOAVI",
              let index = member.imoavi_frame_references, index.count == 112 else {
            throw ResourceError.rejected("first_title_intro_identity")
        }
        let bytes = try member.payload(container)
        guard bytes.count == 7_398_924, bytes.starts(with: Data("IMOAVI".utf8)) else {
            throw ResourceError.rejected("first_title_intro_header")
        }
        func word(_ at: Int) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
        }
        guard word(44) == 4875, word(48) == 117, word(52) == 1280, word(56) == 720 else {
            throw ResourceError.rejected("first_title_intro_geometry")
        }
        var offset = 64, next = 0
        var slots: [ImageMemberRecipe.FrameReference] = []
        while slots.count < 117 {
            guard offset <= bytes.count - 28 else { throw ResourceError.rejected("first_title_intro_range") }
            let span = Int(word(offset)), size = Int(word(offset + 20))
            offset += 28
            if span == 24 { continue }
            if size == 0 {
                guard span == 28, let prior = slots.last else {
                    throw ResourceError.rejected("first_title_intro_repeat")
                }
                slots.append(prior)
            } else {
                guard next < index.count, index[next].offset == offset, index[next].length == size,
                      size <= bytes.count - offset, span == 28 + size || (span == 0 && slots.count == 116)
                else { throw ResourceError.rejected("first_title_intro_frame") }
                slots.append(index[next])
                offset += size
                next += 1
            }
        }
        guard next == index.count else { throw ResourceError.rejected("first_title_intro_count") }
        frames = slots
        data = bytes
    }

    package func jpeg(at milliseconds: Int32) throws -> Data {
        let slot = min(frames.count - 1, max(0, Int(milliseconds)) * 24 / 1000)
        let reference = frames[slot]
        let payload = data.subdata(in: reference.offset..<(reference.offset + reference.length))
        guard payload.sha256Hex == reference.sha256 else { throw ResourceError.rejected("first_title_intro_digest") }
        return payload
    }
}

extension ScriptImageRecipe {
    /// ablayer18 stores opacity strength separately from position strength.
    /// Only these source/key pairs have had the byte at key + 0x3b checked.
    /// Keep other games, variable transforms and unknown curves unresolved.
    static func sampleFirstTitleRaster(_ key: inout MotionKey, next: MotionKey, source: String, time: Double) {
        guard next.time > key.time, time >= Double(key.time), time < Double(next.time) else { return }
        let strength: Int32?
        switch source {
        case "560889ae7f880c375c63b258ee5afa650f52e079e991ea0f94a38be8b7187721":
            guard (key.offset == 886 && key.opacity_mode_input == 4) ||
                  (key.offset == 1210 && key.opacity_mode_input == 3) else { return }
            strength = 100
        case "d001f9acfe3bd8a28cbfdf61023e82e202f851f219d79a7a0add7eb594c1ca30",
             "e83a4524503f31bf42c7ed2a3fa8f18d8d94200ce9744f70b6d8b5e4101d5c5f",
             "69ff50de5b06831cb341576bdb382af233b68435058ef2895943713fcdb438de":
            guard key.offset == 97, key.opacity_mode_input == 3 else { return }
            strength = 200
        case "7d7213ec22d4e35c71f4a57ff9d58a508b928623175b44ce875f9ecd71479292":
            guard key.offset == 98, key.opacity_mode_input == 4 else { return }
            strength = 200
        case "b534a0b0f0db384e65ab5096f635ec613477c1683a4b1cf46bf5bfc2c31d9d9e":
            guard [1435, 2785, 17537, 17888].contains(key.offset) else { return }
            strength = key.opacity_mode_input == 3 ? 100 : nil
        case "ef02a315b705bc1a52d5d44101d52bfff9c7fbaebd7053d86828fde92e7069ea",
             "fca87b607e0ebd2877c46b4fd65fc316187a8a5e32a5b753c8a0172f7deb6c43":
            guard key.offset == 210 || key.offset == 211 else { return }
            strength = nil
        default: return
        }
        let t = Float((time - Double(key.time)) / Double(Int64(next.time) - Int64(key.time)))
        if let strength, let mode = key.opacity_mode_input,
           let a = key.literal_opacity_input, let b = next.literal_opacity_input,
           let weight = interpolationProgress(mode, fraction: t, strength: strength) {
            let value = Float(a) * (1 - weight) + Float(b) * weight
            key.sampledOpacity = UInt8(clamping: Int(value.rounded(.toNearestOrAwayFromZero)))
        }
        guard let position = key.position_mode_input,
              let weight = interpolationProgress(position, fraction: t, strength: key.position_strength_input),
              let a = key.transform_fields, let b = next.transform_fields,
              let x = a["0x90"], let y = a["0x94"], let u = b["0x90"], let v = b["0x94"],
              [x, y, u, v].allSatisfy({ (1...300).contains($0) }) else { return }
        key.sampledMaskScale = SIMD2(Double(Float(x) * (1 - weight) + Float(u) * weight),
                                     Double(Float(y) * (1 - weight) + Float(v) * weight))
        if key.offset == 210, a["0xa4"] == 90, b["0xa4"] == 0, position == 1 {
            key.sampledRotationZ = Double(90 * (1 - weight))
            key.rotationUnsupported = false
        }
    }

    /// Compute the unrotated destination for the first game's centered zoom.
    /// The window applies the sampled rotation around its center.
    package func firstZoomRectangle(_ key: MotionKey, source: ScriptLocation,
                                    size: CGSize, host: CGAffineTransform) -> CGRect? {
        guard source.sourceSHA256 == "ef02a315b705bc1a52d5d44101d52bfff9c7fbaebd7053d86828fde92e7069ea",
              key.offset == 210, key.type == 4, !key.rotationUnsupported,
              let angle = key.sampledRotationZ, (0...90).contains(angle),
              key.literalAnchorRatio.map({ $0.x == 0.5 && $0.y == 0.5 }) == true else { return nil }
        var plain = key
        plain.sampledRotationZ = 0
        return fullTextureRectangle(plain, size: size, host: host)
    }

    /// Return the two original endpoints for each enabled petal track.
    /// Index zero is a disabled background. Index one has no draw keys.
    package func firstTitlePetalTracks(_ source: ScriptLocation) throws -> [[MotionKey]] {
        if source.sourceSHA256 == "b534a0b0f0db384e65ab5096f635ec613477c1683a4b1cf46bf5bfc2c31d9d9e",
           source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
           let layers = validTimelines[source.sourceSHA256]?[0], layers.count == 24,
           let flags = motionLayerFlags(source, selectedMember: 0), flags.count == layers.count {
            return try (6..<20).map { index in
                let layer = layers[index]
                guard flags[index] == 1, layer.count >= 3, layer[0].type == 0,
                      layer[1].type == 4, layer[2].type == 4, layer[1].time < layer[2].time,
                      layer[1].position_mode_input == 1, layer[2].time_control_inputs == [1, 0, 0, 0],
                      let slot = layer[1].texture_numbers?.first, (1...2).contains(slot) else {
                    throw ResourceError.rejected("first_interlude_petal_track")
                }
                return [layer[1], layer[2]]
            }
        }
        guard source.sourceSHA256 == "66f34f1ab097713c8c5a7502690da4e35048d7c387260cdcec55650ba3f7573c",
              source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
              let layers = validTimelines[source.sourceSHA256]?[0], layers.count == 16,
              let flags = motionLayerFlags(source, selectedMember: 0), flags.count == layers.count,
              flags[0] == 0 else { throw ResourceError.rejected("first_title_petal_source") }
        return try layers.indices.dropFirst(2).map { index in
            let layer = layers[index]
            guard flags[index] == 1, layer.count >= 3, layer[0].type == 0,
                  layer[1].type == 4, layer[2].type == 4, layer[1].time < layer[2].time,
                  layer[2].time_control_inputs == [1, 0, 0, 0],
                  let texture = layer[1].texture_numbers?.first, (1...2).contains(texture)
            else { throw ResourceError.rejected("first_title_petal_track") }
            return [layer[1], layer[2]]
        }
    }
}
