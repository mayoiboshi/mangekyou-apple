import Foundation

/// V11 motion containers can own a named video in texture slot zero.
/// These observed bindings use the existing non-embedded reference form.
/// A video must retain its original name and cannot be flattened to JPEG.
package struct V11MotionVideoBinding {
    let ownerSHA256: String
    let ownerLength: Int
    let movieSHA256: String
    let movieLength: Int
    let filename: String

    private static let observed: [V11MotionVideoBinding] = [
        .init(ownerSHA256: "dc5e2eabcc43b02d418d77a9ec72cbeba59ce966a926269fddb05396a9a87221", ownerLength: 1295,
              movieSHA256: "13d8ef65ade4b41a1e5bbe618d76acc318e39445140d466ab43354d3318ee6cf", movieLength: 33_797_089,
              filename: "battle(demo1).ogv"),
        .init(ownerSHA256: "a5a0bf7e434e0d1a063d9f73bed99cffca03ac9301d2910580503accc9eceb07", ownerLength: 614,
              movieSHA256: "98f6feed442d47776e9b5e689ae05e731baf63395d3b0da1c2a3aca59d299d05", movieLength: 3_146_512,
              filename: "1_battle_right_s.ogv"),
        .init(ownerSHA256: "a5a0bf7e434e0d1a063d9f73bed99cffca03ac9301d2910580503accc9eceb07", ownerLength: 614,
              movieSHA256: "f91fc4412f1f80ca48e05fef9d0cba539aa87cf51daa2872cdf72baa55e625a0", movieLength: 3_168_152,
              filename: "1_battle_left_s.ogv"),
        .init(ownerSHA256: "8b07a4fd40ec2b7790a6a31b99f8c810caad39f9c4c5191944edaf049526c0a5", ownerLength: 624,
              movieSHA256: "0e4e9364c1b179729a6d0357e3b1c57910e36022c6dacdbd83d12a97dbc429fa", movieLength: 54_513_668,
              filename: "宇宙の輪廻.ogv")
    ]

    package static func resolve(owner: ScriptLocation?, name: String) -> Self? {
        guard let owner, owner.byteOffset == 0, owner.rangeSHA256 == owner.sourceSHA256 else { return nil }
        return observed.first {
            $0.ownerSHA256 == owner.sourceSHA256 && $0.ownerLength == owner.byteLength &&
                name == "画像\\movie\\" + $0.filename
        }
    }

    package func matches(_ movie: ScriptLocation) -> Bool {
        movie.sourceFile == "data3.pack/画像/movie/" + filename && movie.sourceSHA256 == movieSHA256 &&
            movie.rangeSHA256 == movieSHA256 && movie.byteOffset == 0 && movie.byteLength == movieLength
    }
}
