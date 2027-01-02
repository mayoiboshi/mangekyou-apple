import SwiftUI
import MangekyouCore
import MangekyouMedia

enum FirstTitleSurface: String {
    case albumBack = "29825a0d18818182ad5987e6eeb29409afd806aa7f6cdd3e61c7c3d62009d861"
    case albumThumb = "c167f36cfd7b316883c36507124b3d4139a176654c071592211a01db890f7e9c"
    case albumView = "df47a864001f78ff80fb1e1d95a459e2205d3eca0b150a87cb12554d3af5cc66"
    case albumCounter = "9ef439c55412a293de3c3651dec55077eafa6eebc6b268c6701d898aaa707800"
    case memoryThumb = "49d93d3cb652ec0add476f4fa7bb04bffa93f58d6b8f326961cc5ddc55476b0b"
    case soundBack = "356b5c8db6841e8945f1933575f9b73b23879fa29d7e6c05322370b8b46f59ac"
    case soundTrack = "19f1e7e2d30b6ec988a7c00010f14a23f161a18f2100be4d1eab63ebdb08eefb"
    case soundPlay = "eacd535ed2516538f24d7e040f873e5bf6c31fb76b65f0e6d1aa8b16711de6e8"
    case soundPrevious = "9d5621a370cbb918d0d42c4a6cf1b7a178e3b5d2ec8ea6a89f3e6610e8481585"
    case soundNext = "36530ca22c42966814cb1c41a567f6c69fd86021ed7194023e80fcd0dfade34a"
    case soundLoop = "c623b8529af2cffe0476d24c645b8036004c0f725e3f65925d2a4aff900d3016"
    case upperButton = "fb2b39825a60370717f447cba91a1c08289c94f2d395cdf04f76020d552e3352"
    case logLine = "67d8c695ea0de7c2dda56b9cd0951158900ea09bbe3eb6e4ac9df09fa25cdfd0"
    case logBack = "ebc7b94267bd56f2fff8d5a214aa2fd024b8066c6bd02f29cfffc9fb401bd851"
    case logVoice = "96808f0906efa6ab513e452a5822bbbdf4cb38e79d29f19bb6ec4bad610b3f83"
    case settingButtonLarge = "22b15e24b4d0d3cf55644d5cd0d7f210338c4313569f3cbb54d3d83f8a2f8833"
    case settingButtonMedium = "bf8547f50008e98044460579a4441f2e964dd358ae5dc6c59fefcad1763e11e3"
    case titleButton = "30599b278280cbbd4e04133cdd2ec241b3ed8996051abad0fd922b1112bdbcae"
    case shake = "76d21a2f8345fe8c66c1ce1416ac5a4a7d7735fd08a020d0ba22ca5e9d3b7cd6"
    case shakeShort = "9731d5495c293f7103b788a237aeeddf0cd39b83a622517fb6aa34c2f394a3e8"
    case shakeLong = "9f6e6c5ff41ed1667c73a6570298f148b3f9a5392d6f51881fff0b652e1fbbe1"
    case speedLines = "d1a6d14983b67adda173010aea9f7c4c3138767fbf768dd5695ce6cd8baf1685"

    // Title 01 Button_Data.b has two 624 × 128 rasters with a (50, 50) anchor.
    case slotFrame = "f5d0f737188e3737d763e9c9a48ba38d96625e85c45d723c68d31fd457208f45"

    case slotPage = "6e3acebd1c0b2e1bb28c4c0d95c385de30fc7575bd464ebe46c34156ba96983b"
    case slotDelete = "56364220b5ae5097dbbb9bf189e60db7c0beaa4d4295f37aa2b7259d62500782"

    static func surface(for layer: ScriptMachine.StaticImageLayer, in machine: ScriptMachine) -> Self? {
        if let surface = Self(rawValue: layer.resource.sourceSHA256) { return surface }
        // The VM presents the bound OnCheck texture in place of Button_Page.b.
        if layer.resource == layer.boundTextureLocations[1],
           layer.resource.sourceFile.hasPrefix("data7.pack/script/saveload/"),
           machine.isLoadPageChecked(layer.id) { return .slotPage }
        return nil
    }

    // Clearing a slot drops the inline tags. Preserve each original template's
    // separate cell metrics and keep the red number/date out of MessageText.
    static func slotTextStyle(_ layer: ScriptMachine.MessageTextLayer) -> (width: Int32, height: Int32, color: UInt32?)? {
        guard layer.priority == 110,
              let bounds = layer.canvasBounds, bounds.count == 4 else { return nil }
        switch (bounds[2] - bounds[0], bounds[3] - bounds[1]) {
        case (400,32): return (16,14,0xffff0000)
        case (600,32), (400,80): return (18,18,nil)
        default: return nil
        }
    }

    static func isBackdrop(_ source: ScriptLocation) -> Bool {
        source.sourceSHA256 == "1c77971ab0c6952b111e0109919b93d4461fe8d9e623edf646845c3c82bc0606" &&
            ["config", "log", "albummode", "replaymode"].contains {
                source.sourceFile.hasPrefix("data7.pack/script/\($0)/")
            }
    }

    var sampleDuration: Int32? {
        switch self {
        case .titleButton: 750
        case .eyeCatch: 10_500
        case .speedLines: .max
        case .zoomIn, .zoomOut, .zoomInAlt, .zoomOutAlt: 1_000
        default: nil
        }
    }

    case dialogController = "43942e954fc9357daa0214005286eee19e7797e9b3d3fc07770f2c3b7eb8814f"
    case dialogSurface = "2c306a6587b2c1c198ee4c9d3f7617dd53607556e0da544bef527cda66ee0ff5"
    case dialogFrame = "19e885eaaa53732d1e8d64ef7d9c5914245c6f17b6fbccddd71c8efa556cebc0"
    case saveController = "b1d70fe5ee9ddc963693781d8edac332efb99e334a68d48f0eadecbcf7510453"
    case yes = "3f65d34a81b658b28f428ea118736e68609c62e35c910bfd202d576be5951722"
    case no = "15a43678ec9e43381633ed0b9f86ad77d4fd66d92eb49f96608718a8de92b113"
    case selectController = "3320538747b2ba8637717c1769e2a3c861d5ded2234324a1a4ffc348cd4a45e1"
    case selectBack = "45c31b56de9bd297fd3d5b0e86e332f95f7d2d4f787ae6343de350b787b6f09e"
    case selectButton = "ec604edf6b78849cd64ba9c856dd5554a9320551e65f1445dd8f843a2396fa68"
    case logo = "e7afa75d9b8dc1752d8cd0b91a216cc4745f9621239809134a00a85f1c3b02a5"
    case wander = "b4ec28f7e2be6205f71d4641f7cc122eaa1dd2f12bc8ad6e1c479ab83aa6c97b"
    case eyeCatch = "b534a0b0f0db384e65ab5096f635ec613477c1683a4b1cf46bf5bfc2c31d9d9e"
    case zoomOut = "fca87b607e0ebd2877c46b4fd65fc316187a8a5e32a5b753c8a0172f7deb6c43"
    case zoomOutAlt = "cd37d1e0c8c1f2c994255cf9936de8a5f895b95f1840aa54b565b365c3388819"
    case zoomIn = "ef02a315b705bc1a52d5d44101d52bfff9c7fbaebd7053d86828fde92e7069ea"
    case zoomInAlt = "9017be196d5a75f7d7e7a3e9a47f9a35cba921cfc92e48aac1c75811eeb664a7"
    case newSave = "cbccdb2b4e3bacb29761b3fd8c587672e04c4847805667f6ec2f60e1e8c3d6e3"
    static let portraits: Set<String> = [
        "4fb901ef913c23948e8a9d367bc7c57cfb0b2948a91bfdbb79b672b0940c6ad1",
        "5613fd4830941bfd46595299589de97a5a5fd2182f133c5e2f2375fd1299102d",
        "69ff50de5b06831cb341576bdb382af233b68435058ef2895943713fcdb438de",
        "7d7213ec22d4e35c71f4a57ff9d58a508b928623175b44ce875f9ecd71479292",
        "a6aa8e2eb9cd7f679e93d165f2f29758abd04dd458a9fe257bf15577b4b047dc",
        "d001f9acfe3bd8a28cbfdf61023e82e202f851f219d79a7a0add7eb594c1ca30",
        "e83a4524503f31bf42c7ed2a3fa8f18d8d94200ce9744f70b6d8b5e4101d5c5f",
    ]
    case intro = "d5db74a6f5fdbc0915e07159886373c55cff1e1a562748425c991bf8fbdf74c3"
    case petals = "66f34f1ab097713c8c5a7502690da4e35048d7c387260cdcec55650ba3f7573c"
    case illustration = "8816cf7e089371f20b6d7fb93d276d060d038009f1428f4c1d952c951622a5a2"
    case caution = "560889ae7f880c375c63b258ee5afa650f52e079e991ea0f94a38be8b7187721"
    case controller = "4521b6fd2f8f8336a8b6bdb0df1b4c097921d0fcc0298296ec9fdaea4d01a2ed"
    case face = "72c6d2b0195814681794e726b6015faf954a25705a5e169d9546877d6c487c0d"
    case window = "238d3fb23bf303ec88c99c8b690e9ba4af476a1f4132acc39393ae19f538367c"
    case upperBar = "5a5fefc836d3fe21cbedd8894500b6913bc4f9d2fb32d373229756a3dc241faf"
    case button = "5d6b0bb46f7cb15e04705d2fc00b50d716119fcf72874f244efcf41c9bec2778"
    case flash = "10841de559b1b3288f24798c4743302a898bfc49eb2aa08806e82715416d244a"
    case cursor = "8ebcf5053480aae6faf085abffa649b392304cba64da6a7f976ecf13ddd8419a"
}

/// The title starts these tracks before it exposes the menu. Continue
/// animating while the VM waits for a pointer event. Projection uses the
/// two authored rotation axes and an orthographic host approximation.
struct FirstTitlePetals: Sendable {
    private struct Path: Sendable {
        let image: CGImage
        let start, end: Double
        let a, b: [String: Int32]
        let fromAnchor, toAnchor: SIMD2<Double>
    }
    private let tracks: [Path]
    private let baseTime: Double
    private let received = ProcessInfo.processInfo.systemUptime

    init(source: ScriptLocation, ticks: Int32, recipe: ScriptImageRecipe,
         first: CGImage, second: CGImage) throws {
        baseTime = Double(ticks)
        tracks = try recipe.firstTitlePetalTracks(source).map { keys in
            guard keys.count == 2, let a = keys[0].transform_fields, let b = keys[1].transform_fields,
                  let start = keys[0].literalAnchorRatio, let end = keys[1].literalAnchorRatio,
                  let slot = keys[0].texture_numbers?.first, (1...2).contains(slot),
                  ["0x84","0x88","0x90","0x94","0x9c","0xa0","0xa4"].allSatisfy({
                      a[$0] != nil && b[$0] != nil
                  }) else { throw ResourceError.rejected("first_title_petal_transform") }
            return Path(image:slot == 1 ? first : second, start:Double(keys[0].time),
                        end:Double(keys[1].time), a:a, b:b, fromAnchor:SIMD2(start.x,start.y),
                        toAnchor:SIMD2(end.x,end.y))
        }
    }

    func draw(in base: GraphicsContext, uptime: TimeInterval,
              origin: CGPoint, scale: CGFloat, opacity: UInt8) {
        forEachPetal(at: uptime) { image, transform, rect in
            var target = base
            target.opacity = Double(opacity) / 255
            target.translateBy(x: origin.x, y: origin.y)
            target.scaleBy(x: scale, y: scale)
            target.concatenate(transform)
            target.draw(Image(decorative: image, scale: 1).interpolation(.medium), in: rect)
        }
    }

    func forEachPetal(at uptime: TimeInterval, draw: (CGImage, CGAffineTransform, CGRect) -> Void) {
        let time = baseTime + max(0, uptime - received) * 1000
        for track in tracks {
            let t = time.truncatingRemainder(dividingBy: track.end)
            guard t >= track.start else { continue }
            let progress = (t - track.start) / (track.end - track.start)
            func interpolate(_ field: String) -> Double {
                let a = Double(track.a[field]!), b = Double(track.b[field]!)
                return a + (b - a) * progress
            }
            let x = interpolate("0x84"), y = interpolate("0x88")
            let w = Double(track.image.width) * interpolate("0x90") / 100
            let h = Double(track.image.height) * interpolate("0x94") / 100
            let ax = interpolate("0x9c") * .pi / 180, ay = interpolate("0xa0") * .pi / 180
            let anchor = track.fromAnchor + (track.toAnchor - track.fromAnchor) * progress
            let transform = CGAffineTransform(translationX: x, y: y)
                .rotated(by: interpolate("0xa4") * .pi / 180)
                .concatenating(CGAffineTransform(a: cos(ay), b: 0, c: sin(ax)*sin(ay), d: cos(ax), tx: 0, ty: 0))
            draw(track.image, transform, CGRect(x: -w*anchor.x, y: -h*anchor.y, width: w, height: h))
        }
    }
}

extension ScriptMachine.FirstMenuKeys {
    func target(for key: Int32, from current: UInt64?, enabled: (UInt64) -> Bool) -> UInt64? {
        guard let step = movement[key] else { return nil }
        let targets = order.filter { enabled($0.key) }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        guard let current, let i = targets.firstIndex(where: { $0.key == current }) else {
            return step > 0 ? targets.first?.key : targets.last?.key
        }
        // SelectTab100 moves between rows. Keep the column when possible,
        // including when the next row contains locked gallery thumbnails.
        if abs(step) == 100 {
            let row = targets[i].value / 100
            let rows = Set(targets.map { $0.value / 100 }).sorted()
            if rows.count > 1, let r = rows.firstIndex(of: row) {
                let target = rows[(r + rows.count + step.signum()) % rows.count]
                let col = targets[i].value % 100
                return targets.filter { $0.value / 100 == target }
                    .min { abs($0.value % 100 - col) < abs($1.value % 100 - col) }?.key
            }
        }
        return targets[(i + targets.count + step.signum()) % targets.count].key
    }
}
