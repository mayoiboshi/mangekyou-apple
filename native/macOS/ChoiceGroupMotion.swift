import CoreGraphics
import Foundation
import MangekyouCore

/// The selection animation carries a sample Frame.jpg texture. The live
/// buttons are separate script objects. The observed state keys provide a
/// 200 ms scale/opacity curve for the group, centered in the game viewport.
struct ChoiceGroupMotion: Sendable {
    static let source = "fb5447fa373ecc9aef1718d2cb2ff5f4b44f77c5e302bf88ac526cadb38208bb"
    let scale: CGFloat
    let alpha: UInt8

    init?(_ layer: ScriptMachine.StaticImageLayer, second: Bool) {
        // Both scripts use this exact group transition, at different priorities.
        guard layer.resource.sourceSHA256 == Self.source, layer.resource.rangeSHA256 == Self.source,
              layer.priority == (second ? 1500 : 2000), layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
              let member = layer.selectedMember, (0...1).contains(member),
              let clock = layer.motionElapsedTicks, clock >= 0 else { return nil }
        let fraction = Double(min(200,clock)) / 200
        let remaining = member == 0 ? 1 - fraction : fraction
        scale = 1 - 0.2 * pow(remaining,3.1)
        alpha = UInt8(clamping:Int((255 * (1 - remaining)).rounded(.toNearestOrEven)) * Int(layer.opacity) / 255)
    }

    func transform(_ rect: CGRect) -> CGRect {
        CGRect(x:640 + (rect.minX - 640) * scale, y:360 + (rect.minY - 360) * scale,
            width:rect.width * scale, height:rect.height * scale)
    }
}
