import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

extension ScriptImageRecipe {
    static func hasSupportedLiteralClocks(_ layers: [[MotionKey]]) -> Bool {
        (1...256).contains(layers.count) && layers.allSatisfy { layer in
            guard (1...255).contains(layer.count), (layer.first?.time ?? -1) >= 0,
                  zip(layer, layer.dropFirst()).allSatisfy({ $0.time < $1.time }),
                  layer.allSatisfy({ $0.time_control_inputs?.count == 4 }) else { return false }
            let controls = layer.filter { $0.time_control_inputs?.first != 0 }
            guard let control = controls.first else { return true }
            guard controls.count == 1, let input = control.time_control_inputs,
                  input[0] == 1, input[2] == 0, input[3] == 0,
                  layer.indices.contains(Int(input[1])) else { return false }
            return layer[Int(input[1])].time < control.time
        }
    }

    static func interpolationProgress(_ mode: UInt8, fraction: Float, strength: Int32?) -> Float? {
        switch mode {
        case 1: return fraction
        case 3, 4, 8:
            guard let strength, (0...255).contains(strength) else { return nil }
            let exponent = Float(1 + 1.4 * Double(strength) / 100)
            if mode == 8 {
                // 0x50bb9c applies the two power curves on either side of the midpoint.
                return fraction < 0.5 ? 0.5 * pow(fraction * 2, exponent)
                    : 1 - 0.5 * pow((1 - fraction) * 2, exponent)
            }
            return mode == 3 ? 1 - pow(1 - fraction, exponent) : pow(fraction, exponent)
        default: return nil
        }
    }

    private static func interpolatePackedColor(_ first: UInt32, _ second: UInt32, progress: Float) -> UInt32 {
        // 0x58ad0f rounds a byte weight; 0x4e09a0 divides each packed lane by 255.
        let weight = Int((progress * 255).rounded(.toNearestOrEven))
        var color: UInt32 = 0
        for shift in [0, 8, 16] {
            let a = Int((first >> shift) & 255), b = Int((second >> shift) & 255)
            color |= UInt32((a * (255 - weight) + b * weight) / 255) << shift
        }
        return color
    }

    private static let legacySaveMenuLoopDigests: Set<String> = [
        "95d1f278b398031e26ae93d5a7c40774979a79ce2012010e9708b99bc455c60d",
        "56364220b5ae5097dbbb9bf189e60db7c0beaa4d4295f37aa2b7259d62500782",
        "63334e09b3d483502b03de401134abc5f9c70f9e4fe1ab8e5936de2d6a6a9872",
        "6e3acebd1c0b2e1bb28c4c0d95c385de30fc7575bd464ebe46c34156ba96983b",
        "223df70710c923c12451f1e4a17681dd285147eb2e07c40d95ec26499005e62d",
    ]

    func sampleMotion(_ layers: [[MotionKey]], container: ScriptLocation,
                              selectedMember: Int32, time: Double,
                              savedLayerTimes: [Double]? = nil) -> [MotionKey]? {
        guard time >= 0 else { return nil }
        let layerFlags = motionLayerFlags(container, selectedMember: selectedMember)
        if let savedLayerTimes, layers.count > 2, layers[2].count == 4, savedLayerTimes.count > 2,
           savedLayerTimes[2] >= Double(layers[2][2].time),
           let clocks = validClockTimelines[container.sourceSHA256]?[Int(selectedMember)], clocks.count > 2,
           Self.auditedClickRotation(container: container, member: selectedMember, layerIndex: 2,
                                     keys: layers[2], clock: clocks[2]) != nil {
            // Saved layer clocks must already include the backward jump.
            return nil
        }
        return layers.enumerated().compactMap { entry -> MotionKey? in
            let (layerIndex, layer) = entry
            if let layerFlags, layerFlags.indices.contains(layerIndex), layerFlags[layerIndex] == 0 {
                return nil
            }
            let time = savedLayerTimes.map { $0[layerIndex] } ?? time
            let clockLayers = validClockTimelines[container.sourceSHA256]?[Int(selectedMember)]
            let clickClock = clockLayers.flatMap { $0.indices.contains(layerIndex) ? $0[layerIndex] : nil }
            let clickCurve = Self.auditedClickRotation(container: container, member: selectedMember,
                                                       layerIndex: layerIndex, keys: layer, clock: clickClock)
            let sampleTime: Double
            if savedLayerTimes != nil {
                // Saved values already represent each layer's selected time;
                // applying the global-clock loop candidate again would change them.
                sampleTime = time
            } else if container.sourceSHA256 == K07SepiaFilterProfile.containerSHA, selectedMember == 0,
                      layerIndex == 1, layer.count == 4, let clock = clickClock, clock.count == 4,
                      zip(layer, clock).allSatisfy({ $0.time == $1.time }),
                      layer[0].type == 4, layer[0].offset == 2492, layer[0].time == 0,
                      layer[1].type == 0, layer[1].offset == 2952, layer[1].time == 1000,
                      clock[0].time_control_inputs == [0, 0, 0, 0],
                      clock[1].time_control_inputs == [1, 0, 0, 0],
                      clock[2].time_control_inputs == [0, 0, 0, 0],
                      clock[3].time_control_inputs == [0, 0, 0, 0] {
                // The retained ablayer21 recipe stores clock controls separately.
                // At 1000 this character track jumps to key zero, carrying excess.
                sampleTime = time < 1000 ? time : (time - 1000).truncatingRemainder(dividingBy: 1000)
            } else if layer.allSatisfy({ $0.time_control_inputs?.count == 4 }),
               let control = layer.first(where: { ($0.time_control_inputs?.first ?? 0) != 0 }),
               let inputs = control.time_control_inputs,
               inputs[0] == 1, inputs[2] == 0, inputs[3] == 0,
               layer.indices.contains(Int(inputs[1])),
               case let start = layer[Int(inputs[1])].time, start < control.time {
                // Zero disables both variable lookups. The literal target is
                // +0xd4, and the jump carries excess time (0x57f7c7–0x57f8cf).
                let period = Double(control.time) - Double(start)
                sampleTime = time < Double(control.time) ? time : Double(start) + (time - Double(control.time)).truncatingRemainder(dividingBy: period)
            } else if let clickCurve {
                // The retained click recipe stores the raw clock in a separate table.
                // Its third key jumps to key zero at 2000, carrying the excess.
                let end = Double(layer[2].time)
                sampleTime = time < end ? time : (time - end).truncatingRemainder(dividingBy: end)
                _ = clickCurve // The complete key/clock identity was checked above.
            } else if Self.legacySaveMenuLoopDigests.contains(container.sourceSHA256),
                      layer.allSatisfy({ $0.time_control_inputs == nil }),
                      layer.first?.time == 0,
                      let jump = layer.firstIndex(where: { $0.time == 1000 && $0.type == 0 }),
                      (1...2).contains(jump), layer[jump - 1].time < 1000,
                      layer[..<jump].allSatisfy({ [4, 6, 11].contains($0.type) }) {
                // The audited legacy menu tracks jump to the preceding raster
                // or hit-region key, carrying excess time across the endpoint.
                let start = Double(layer[jump - 1].time)
                sampleTime = time < 1000 ? time : start + (time - 1000).truncatingRemainder(dividingBy: 1000 - start)
            } else if container.sourceSHA256 == "5b0f2bc31cc6b14311642df53590c1efd3edec3b6a032e13b90424ce70e99b03",
               selectedMember == 0, layer.first?.offset == 2133,
               layer.count == 4, layer[1].offset == 2573, layer[1].time == 1000 {
                // Older recipes omit the audited default action's control.
                sampleTime = time.truncatingRemainder(dividingBy: 1000)
            } else {
                sampleTime = time
            }
            // 0x58d685–0x58d698 clears only the current layer before its first key.
            var low = 0
            var high = layer.count
            while low < high {
                let middle = (low + high) / 2
                if Double(layer[middle].time) <= sampleTime {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            guard low > 0 else { return nil }
            let index = low - 1
            var key = layer[index]
            key.auditedClickRotation = clickCurve != nil
            if key.type == 4, let angle = key.transform_fields?["0xa4"] {
                let next = index + 1 < layer.count ? layer[index + 1] : nil
                let nextAngle = next?.transform_fields?["0xa4"]
                if let clickCurve, index < 2, let next, let nextAngle {
                    let fraction = Float(sampleTime - Double(key.time)) / Float(Int64(next.time) - Int64(key.time))
                    if let progress = Self.interpolationProgress(clickCurve[index], fraction: fraction, strength: 100) {
                        key.sampledRotationZ = Double(Float(angle) * (1 - progress) + Float(nextAngle) * progress)
                    } else { key.rotationUnsupported = true }
                } else if (-32768...32767).contains(angle),
                          sampleTime == Double(key.time) || key.position_mode_input == 0 ||
                          next == nil || nextAngle == angle {
                    key.sampledRotationZ = Double(angle)
                } else if angle != 0 || (nextAngle ?? 0) != 0 {
                    // A missing curve cannot establish the intermediate angle.
                    key.rotationUnsupported = true
                }
            }
            key.sampledNestedDrawStateIsLiteral = key.nested_literal_draw_state == true ||
                (sampleTime == Double(key.time) && key.nested_literal_draw_state_at_key == true)
            if let input = key.type20_input {
                let next = index < layer.count - 1 ? layer[index + 1] : nil
                let fraction = next.map { Float((sampleTime - Double(key.time)) / Double($0.time - key.time)) } ?? 0
                key.sampledType20Input = input.sampled(fraction: fraction, next: next?.type20_input)
            }
            if let mode = key.particle_raster_mode, mode.mode == 0 || mode.mode == 1,
               let fields = key.transform_fields, fields["0x8c"] == 0,
               let pitch = fields["0x9c"], let yaw = fields["0xa0"],
               mode.rotation_order == nil && pitch == 0 && yaw == 0 ||
                   mode.rotation_order == 0 && key.type == 20 && key.blend == 7 && mode.mode == 0 &&
                   (-360...360).contains(pitch) && (-360...360).contains(yaw),
               key.type == 20 || fields["0x98"] == 100,
               let anchor = key.literalAnchorRatio {
                let next = index < layer.count - 1 ? layer[index + 1] : nil
                let fraction = next.map { Float((sampleTime - Double(key.time)) / Double($0.time - key.time)) } ?? 0
                func field(_ name: String, flag: UInt8) -> Float? {
                    guard let start = fields[name], (-32768...32767).contains(start) else { return nil }
                    guard mode.mode == 1, mode.flags & flag != 0, fraction > 0 else { return Float(start) }
                    guard let end = next?.transform_fields?[name], (-32768...32767).contains(end),
                          next?.particle_raster_mode != nil else { return nil }
                    return Float(Double(start) * Double(1 - fraction) + Double(end) * Double(fraction))
                }
                if mode.mode == 0 || fraction == 0 || mode.flags & 1 == 0,
                   let x = field("0x84", flag: 2), let y = field("0x88", flag: 2),
                   let sx = field("0x90", flag: 4), let sy = field("0x94", flag: 4),
                   let angle = field("0xa4", flag: 8),
                   let depth = field("0xa8", flag: 32).flatMap(Int64.init(exactly:)),
                   sx > 0, sy > 0 {
                    key.sampledParticlePose = .init(translation: SIMD2(x, y),
                        scale: SIMD2(Float(Double(sx) * 0.01), Float(Double(sy) * 0.01)),
                        anchor: SIMD2(Float(anchor.x), Float(anchor.y)), angle: angle, depth: depth,
                        tilt: mode.rotation_order.map { _ in SIMD2(Float(pitch), Float(yaw)) })
                }
            }
            if let input = key.nested_motion_input, input.isLiteralTime {
                // 0x58bf24 uses mode 0 or linear mode 1 from 0x589ca0.
                // 0x404aa8 converts the sampled Float by truncating toward zero.
                if input.mode == 0 || input.mode == 1 && (index == layer.count - 1 || sampleTime == Double(key.time)) {
                    key.sampledNestedMotionTick = Int32(Float(input.value))
                } else if input.mode == 1, let next = layer[index + 1].nested_motion_input, next.isLiteralTime {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                    let value = Float(Double(Float(input.value)) * Double(1 - fraction) +
                                      Double(Float(next.value)) * Double(fraction))
                    key.sampledNestedMotionTick = Int32(value)
                }
            }
            if let input = key.dual_texture_raw_inputs, input.layout == "ablayer18",
               (0...255).contains(input.key_c8) {
                if sampleTime == Double(key.time) || key.opacity_mode_input == 0 || index == layer.count - 1 {
                    key.sampledDualTransferValue = input.key_c8
                } else if key.opacity_mode_input == 1,
                          let next = layer[index + 1].dual_texture_raw_inputs,
                          next.layout == input.layout, (0...255).contains(next.key_c8) {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float(sampleTime - Double(key.time)) / Float(duration)
                    let sampled = Float(input.key_c8) * (1 - fraction) + Float(next.key_c8) * fraction
                    key.sampledDualTransferValue = Int32(sampled.rounded(.toNearestOrEven))
                }
            }
            if sampleTime == Double(key.time) || key.opacity_mode_input == 0 || index == layer.count - 1 {
                key.sampledOpacity = key.literal_opacity_input
            } else if key.opacity_mode_input == 1, let start = key.literal_opacity_input,
                      let end = layer[index + 1].literal_opacity_input {
                let duration = Int64(layer[index + 1].time) - Int64(key.time)
                let fraction = Float(sampleTime - Double(key.time)) / Float(duration)
                // 0x50b9e4 followed by 0x50a840 with the default rounding mode.
                let opacity = Float(start) * (1 - fraction) + Float(end) * fraction
                key.sampledOpacity = UInt8(clamping: Int(opacity.rounded(.toNearestOrEven)))
            } else if container.sourceSHA256 == "10841de559b1b3288f24798c4743302a898bfc49eb2aa08806e82715416d244a",
                      key.offset == 804, key.opacity_mode_input == 4,
                      let start = key.literal_opacity_input,
                      let end = layer[index + 1].literal_opacity_input {
                // Title 01 EXE ablayer18 @804 (0x4f1006 raw+0x3b=50 -> 0.5 -> exp 1.7; 0x4ef8fe/0x4a24e0 mode 4; 0x4a2b84 -> 0x403828 trunc(x+0.5f)).
                let duration = Int64(layer[index + 1].time) - Int64(key.time)
                let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                if let progress = Self.interpolationProgress(4, fraction: fraction, strength: 50) {
                    let opacity = Float(start) * (1 - progress) + Float(end) * progress
                    key.sampledOpacity = UInt8(clamping: Int(opacity.rounded(.toNearestOrAwayFromZero)))
                }
            }
            if let color = key.nested_color_curve, color.additive <= 0xffffff, color.multiplier <= 0xffffff {
                if color.mode == 0 || (sampleTime == Double(key.time) && [1, 3, 4].contains(color.mode)) {
                    key.sampledNestedColors = (color.additive, color.multiplier)
                } else if index < layer.count - 1, let next = layer[index + 1].nested_color_curve,
                          next.additive <= 0xffffff, next.multiplier <= 0xffffff {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                    if let progress = Self.interpolationProgress(color.mode, fraction: fraction, strength: color.strength) {
                        key.sampledNestedColors = (
                            Self.interpolatePackedColor(color.additive, next.additive, progress: progress),
                            Self.interpolatePackedColor(color.multiplier, next.multiplier, progress: progress))
                    }
                }
                if key.sampledOpacity == nil, let mode = key.opacity_mode_input, index < layer.count - 1,
                   let start = key.literal_opacity_input, let end = layer[index + 1].literal_opacity_input {
                    let duration = Int64(layer[index + 1].time) - Int64(key.time)
                    let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                    if let progress = Self.interpolationProgress(mode, fraction: fraction, strength: color.strength) {
                        let alpha = Float(start) * (1 - progress) + Float(end) * progress
                        key.sampledOpacity = UInt8(clamping: Int(alpha.rounded(.toNearestOrEven)))
                    }
                }
                if key.nested_mask_mode != nil, let transfer = color.transfer, (0...255).contains(transfer),
                   let mode = key.opacity_mode_input {
                    // +0xc8 follows the same byte interpolation as opacity.
                    if mode == 0 || (sampleTime == Double(key.time) && [1, 3, 4].contains(mode)) {
                        key.sampledDualTransferValue = transfer
                    } else if index < layer.count - 1, let target = layer[index + 1].nested_color_curve?.transfer,
                              (0...255).contains(target) {
                        let duration = Int64(layer[index + 1].time) - Int64(key.time)
                        let fraction = Float((sampleTime - Double(key.time)) / Double(duration))
                        if let progress = Self.interpolationProgress(mode, fraction: fraction, strength: color.strength) {
                            let value = Float(transfer) * (1 - progress) + Float(target) * progress
                            key.sampledDualTransferValue = Int32(value.rounded(.toNearestOrEven))
                        }
                    }
                }
            }
            if sampleTime > Double(key.time), index < layer.count - 1, let mode = key.position_mode_input, mode != 0 {
                let next = layer[index + 1]
                let fraction = Float(sampleTime - Double(key.time)) / Float(Int64(next.time) - Int64(key.time))
                let progress = Self.interpolationProgress(mode, fraction: fraction, strength: key.position_strength_input)
                if let progress, let x0 = key.transform_fields?["0x84"], let y0 = key.transform_fields?["0x88"],
                   let x1 = next.transform_fields?["0x84"], let y1 = next.transform_fields?["0x88"],
                   [x0, y0, x1, y1].allSatisfy({ (-32768...32767).contains($0) }) {
                    key.sampledTranslation = (Double(Float(x0) * (1 - progress) + Float(x1) * progress),
                                              Double(Float(y0) * (1 - progress) + Float(y1) * progress))
                    if let z0 = key.transform_fields?["0x8c"], let z1 = next.transform_fields?["0x8c"],
                       (-32768...32767).contains(z0), (-32768...32767).contains(z1) {
                        key.sampledTranslationZ = Double(Float(z0) * (1 - progress) + Float(z1) * progress)
                    }
                    let titleMaskScale = key.type == 10 && mode == 8 && key.offset == 3510
                    let titleLampScale = key.type == 4 && (mode == 3 || mode == 4) &&
                        [843, 845, 1283, 1285].contains(key.offset) && key.nested_color_curve != nil
                    if titleMaskScale || titleLampScale,
                       let sx0 = key.transform_fields?["0x90"], let sy0 = key.transform_fields?["0x94"],
                       let sx1 = next.transform_fields?["0x90"], let sy1 = next.transform_fields?["0x94"],
                       [sx0, sy0, sx1, sy1].allSatisfy({ (50...100).contains($0) }) {
                        key.sampledMaskScale = SIMD2(Double(Float(sx0) * (1 - progress) + Float(sx1) * progress),
                                                     Double(Float(sy0) * (1 - progress) + Float(sy1) * progress))
                    }
                } else {
                    key.translationUnsupported = true
                }
            }
            if key.type == 4, key.dual_texture_raw_inputs?.layout == "ablayer18",
               selectedMember == 0, index + 1 < layer.count {
                Self.sampleFirstTitleRaster(&key, next: layer[index + 1], source: container.sourceSHA256,
                                            time: sampleTime)
            }
            if let mode = key.source_area_mode_input, let flag = key.source_area_interpolation_flag,
               let source = key.source_areas?.first, source.count == 4,
               source.allSatisfy({ (-32768...32767).contains($0) }) {
                // The special modes take a separate branch before the flag test (0x58ad97).
                if mode == 0 || (!flag && ![2, 5, 9, 10, 11].contains(mode)) {
                    key.sampledFirstSourceArea = source.map(Float.init)
                } else if mode == 1, flag {
                    let next = index + 1 < layer.count ? layer[index + 1] : key
                    if let target = next.source_areas?.first, target.count == 4,
                       target.allSatisfy({ (-32768...32767).contains($0) }) {
                        let fraction: Float = next.time == key.time ? 0 :
                            Float(sampleTime - Double(key.time)) / Float(Int64(next.time) - Int64(key.time))
                        key.sampledFirstSourceArea = zip(source, target).map {
                            Float($0) * (1 - fraction) + Float($1) * fraction
                        }
                    }
                }
            }
            return key
        }
    }
}
