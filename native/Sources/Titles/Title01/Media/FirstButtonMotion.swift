import Foundation
import MangekyouCore

/// Literal texture and additive-color keys of the first title's controls.
/// Labels, hints, captions and thumbnails are separate draw layers.
package struct FirstButtonMotion: Equatable, Sendable {
    package struct Paint: Equatable, Sendable {
        package let slot: Int32
        package let duration: Int32
        let from, to: UInt32
        let startAlpha, endAlpha: UInt8
        package let multiplier: UInt32

        private func progress(_ seconds: TimeInterval) -> Double {
            duration > 0 ? min(1, max(0, seconds * 1000 / Double(duration))) : 1
        }

        package func opacity(at seconds: TimeInterval) -> Double {
            (Double(startAlpha) + (Double(endAlpha) - Double(startAlpha)) * progress(seconds)) / 255
        }

        package func additive(at seconds: TimeInterval) -> SIMD3<Double> {
            let fraction = progress(seconds)
            func channel(_ shift: Int) -> Double {
                let a = Double((from >> shift) & 255)
                let b = Double((to >> shift) & 255)
                return (a + (b - a) * fraction) / 255
            }
            return SIMD3(channel(16), channel(8), channel(0))
        }
    }

    package let idle, hover, down: Paint
    package let locked: Paint?
    package let hitSize: CGSize?
    /// Offset from script placement, for a hit key with an explicit anchor.
    package let hitOffset: CGPoint?

    private struct Key {
        let time, kind, slot: Int32
        let color: UInt32
        let width, height: Int32
        let alpha: UInt8
        var multiplier: UInt32 = 0xffffff
        var anchor: CGPoint?
    }

    private init?(checked: Bool, tracks: (String) -> [[Key]]?) {
        func paint(_ name: String) -> Paint? {
            guard let layer = tracks(name)?.first(where: { $0.first?.kind == 4 }),
                  let a = layer.first, a.time == 0, (0...3).contains(a.slot) else { return nil }
            let next = layer.dropFirst().first
            let end = next.flatMap { key in
                key.kind == 4 && key.slot == a.slot && (1...1000).contains(key.time) ? key : nil
            } ?? a
            return Paint(slot:a.slot, duration:end.time, from:a.color, to:end.color,
                         startAlpha:a.alpha, endAlpha:end.alpha, multiplier:a.multiplier)
        }
        func hit(_ name: String) -> Key? {
            guard let layers = tracks(name) else { return nil }
            let keys = layers.compactMap { $0.first }.filter { $0.kind == 6 }
            guard keys.count == 1, let k = keys.first, k.time == 0,
                  (1...1280).contains(k.width), (1...720).contains(k.height) else { return nil }
            return k
        }
        let prefix = checked ? "*OnCheck" : "*"
        guard let idle = paint(prefix + "OffMouse"), let hover = paint(prefix + "OnMouse"),
              let down = paint(prefix + "OnMouseDown") else { return nil }
        self.idle = idle
        self.hover = hover
        self.down = down
        locked = paint("*OnLock")
        if let a = hit("*OffMouse"), let b = hit("*OnMouse"),
           a.width == b.width, a.height == b.height, a.anchor == b.anchor {
            let size = CGSize(width:Int(a.width), height:Int(a.height))
            hitSize = size
            hitOffset = a.anchor.map {
                CGPoint(x:-(size.width * $0.x).rounded(), y:-(size.height * $0.y).rounded())
            }
        } else {
            hitSize = nil
            hitOffset = nil
        }
    }

    package init?(legacy: FirstLegacyMotion) {
        self.init(checked:false) { name in
            guard let member = legacy.members.first(where: { $0.name == name }) else { return nil }
            return member.layers.filter(\.enabled).map { layer in
                layer.keys.prefix(2).map { k in
                    Key(time:k.time, kind:Int32(k.type), slot:Int32(k.slot),
                        color:k.add, width:Int32(k.width), height:Int32(k.height), alpha:k.alpha,
                        multiplier:k.multiplier)
                }
            }
        }
    }

    package init?(recipe: ScriptImageRecipe, source: ScriptLocation, checked: Bool) {
        guard source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
              let names = recipe.motionNames(source),
              let members = recipe.validTimelines[source.sourceSHA256] else { return nil }
        self.init(checked:checked) { name in
            guard let index = names.firstIndex(of:name), let tracks = members[index],
                  let flags = recipe.motionLayerFlags(source, selectedMember:Int32(index)),
                  flags.count == tracks.count else { return nil }
            return zip(tracks,flags).compactMap { layer, flag in
                guard flag == 1 else { return nil }
                return layer.prefix(2).map { k in
                    Key(time:k.time, kind:k.type, slot:k.texture_numbers?.first ?? -1,
                        color:k.type4_color_inputs?.first ?? 0,
                        width:k.transform_fields?["0x90"] ?? 0, height:k.transform_fields?["0x94"] ?? 0,
                        alpha:k.literal_opacity_input ?? 255,
                        multiplier:k.type4_color_inputs?.dropFirst().first ?? 0xffffff,
                        anchor:k.type == 6 && k.transform_fields?["0x84"] == 0 &&
                            k.transform_fields?["0x88"] == 0 && k.transform_fields?["0xa4"] == 0
                            ? k.literalAnchorRatio.map { CGPoint(x:$0.x,y:$0.y) } : nil)
                }
            }
        }
    }
}
