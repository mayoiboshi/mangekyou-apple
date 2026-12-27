import Foundation
import CoreGraphics
import MangekyouCore

extension ScriptImageRecipe {
    public static let fifthTitleChoiceButtonSHA256 =
        "7cbf1ca856c1e8718daed56cebd044adf3e3b132b440130a638462565510d401"

    /// The fifth title's choice button has centered 576×64 textures and a
    /// centered 570×50 type-6 region. Check the source and all interactive
    /// actions before using either rectangle.
    public func fifthTitleChoiceButtonGeometry(_ container: ScriptLocation, origin: SIMD2<Int32>,
                                                scale: SIMD2<Int32>) -> (texture: SIMD4<Int32>, hit: SIMD4<Int32>)? {
        guard container.sourceSHA256 == Self.fifthTitleChoiceButtonSHA256,
              container.rangeSHA256 == container.sourceSHA256, container.byteOffset == 0,
              scale == SIMD2(100, 100), (-32768...32767).contains(origin.x), (-32768...32767).contains(origin.y),
              let off = embeddedTexture(container, slot: 0), off.name == "選択肢_off.png",
              off.hasZeroAnchorOffset, off.size == CGSize(width: 576, height: 64),
              off.location.rangeSHA256 == "3b355475801cacfbc44c61009251f927856bec797619f89f2c1f160aa0604c5a",
              let on = embeddedTexture(container, slot: 1), on.name == "選択肢_on.png",
              hasTinyAnchorOffsetCandidate(container, slot: 1), on.size == CGSize(width: 576, height: 64),
              on.location.rangeSHA256 == "bb210e352de6f44fa62ae324dc4110da7e68fa2fe32860a7a0a465e2a56dd4d7" else { return nil }
        for member: Int32 in 0..<5 {
            guard let keys = motionKeys(container, selectedMember: member, time: 0) else { return nil }
            let hit = keys.filter { $0.type == 6 }
            guard hit.count == 1, let key = hit.first, key.time == 0, !key.translationUnsupported,
                  key.position_mode_input == 0, key.time_control_inputs == [0, 0, 0, 0],
                  key.dual_texture_raw_inputs?.output_b2 == 0,
                  let anchor = key.literalAnchorRatio, anchor.x == 0.5, anchor.y == 0.5,
                  let f = key.transform_fields, f["0x84"] == 0, f["0x88"] == 0, f["0x8c"] == 0,
                  f["0x90"] == 570, f["0x94"] == 50, f["0x98"] == 100,
                  ["0x9c", "0xa0", "0xa4", "0xa8"].allSatisfy({ f[$0] == 0 }),
                  keys.contains(where: {
                      $0.type == 4 && $0.time == 0 && !$0.translationUnsupported &&
                      $0.literalAnchorRatio?.x == 0.5 && $0.literalAnchorRatio?.y == 0.5 &&
                      ($0.texture_numbers?.first == 0 || $0.texture_numbers?.first == 1)
                  }) else { return nil }
        }
        return (SIMD4(origin.x - 288, origin.y - 32, 576, 64),
                SIMD4(origin.x - 285, origin.y - 25, 570, 50))
    }
    /// The named hover action still draws the off texture. The on texture
    /// belongs to the mouse-down and click actions in this container.
    public func fifthTitleChoiceButtonTextureSlot(_ container: ScriptLocation, member: Int32) -> Int32? {
        let names = ["*Enable", "*OffMouse", "*OnMouse", "*OnMouseDown", "*OnClick", "*OnLock"]
        guard container.sourceSHA256 == Self.fifthTitleChoiceButtonSHA256,
              container.rangeSHA256 == container.sourceSHA256, container.byteOffset == 0,
              (0..<5).contains(member), motionNames(container) == names,
              let keys = motionKeys(container, selectedMember: member, time: 0),
              let key = keys.first(where: { $0.type == 4 && $0.time == 0 &&
                  $0.literalAnchorRatio?.x == 0.5 && $0.literalAnchorRatio?.y == 0.5 }),
              !key.translationUnsupported, key.literal_opacity_input == 255,
              let slot = key.texture_numbers?.first,
              slot == (member >= 3 ? 1 : 0) else { return nil }
        return slot
    }

}
