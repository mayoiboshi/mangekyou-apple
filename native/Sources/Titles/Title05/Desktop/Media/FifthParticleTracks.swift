import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    // The three legacy presets use the same rectangular distribution.
    // Use the engine's seeded distribution and the child sprite's 1 s cycle.
    // Child phase is a display candidate; no original timing oracle was supplied.
    package func fifthParticleLayout(_ resource: ScriptLocation, table data: Data?)
        throws -> [(x: CGFloat, y: CGFloat, phase: Int32, alpha: UInt8, action:Int32)] {
        let seed: UInt32
        let sparkle = resource.sourceSHA256 == "bb297c92506e370c3863b5b4b29f3648cfc396c6edfc860ff8a392cbe02cc879"
        switch resource.sourceSHA256 {
        case "459451f2941056c8f1bbd09bc3bdb4f9fc503ee756074cbf150b9393a7babb24": seed = 107
        case "32b2975574e41d3438cb984d75c0538c2a544569d4219732f005f23163ccd6e2": seed = 138
        case _ where sparkle: seed = 150
        default: throw ResourceError.rejected("particle_profile_unrecognized")
        }
        let count: Int32 = sparkle ? 80 : 25
        let width: Int32 = sparkle ? 1200 : 1400
        let height: Int32 = sparkle ? 700 : 900
        let depth: Int32 = sparkle ? 600 : 400
        guard resource.byteOffset == 0, resource.sourceSHA256 == resource.rangeSHA256,
              let key = motionKeys(resource, selectedMember: 0,time: 0)?.first(where: { $0.type == 20 }),
              key.source_areas?.first == [count,5,0,0], key.transform_fields?["0x90"] == width,
              key.transform_fields?["0x94"] == height, key.transform_fields?["0x98"] == depth,
              key.dual_texture_raw_inputs?.key_cc == Int32(seed) else {
            throw ResourceError.rejected("particle_emitter_inputs")
        }
        let table = try Type20Motion.RandomTable(data)
        let input = Type20Motion.Input(first_area:[Float(count),5,0,0],second_area:[0,0,0,0],
            first_area_interpolates:false, second_area_interpolates:false,
            volume:[Float(width),Float(height),Float(depth)],seed:seed,clock_interpolates:false,clock_range:[0,1000])
        let particles = try Type20Motion.instances(input, table:table, actionCount:sparkle ? 2 : 1, childSize:.zero, opacity:255)
        let dx = CGFloat(1280-width)/2, dy = CGFloat(720-height)/2
        return particles.map { (CGFloat($0.offset[0])+dx,CGFloat($0.offset[1])+dy,$0.clock,$0.opacity,$0.action) }
    }
}
