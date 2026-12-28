import AppKit
import MangekyouCore
import MangekyouMedia
import SwiftUI

/// Draw only the verified title-05 containers. Values are in the 1280 x 720
/// game coordinate space. Nested transition masks remain approximations.
enum FifthTitleScene {
    static let dialog = "7c0cb9495c6a551403d42832ee067caa42d31677cfcbbb4ef0f4e3489ab70c55"
    static let extraControl = "3b7d576e9f5b4b75b07a628e1cb9f453c48ca81616e3703313729a8e74a2896e"
    static let trackButton = "2629eeebb87d292ca77ec526ab9051e37ecc55e0e1f9247a39d8cb2334ff9625"
    static let trackPage = "f859e22e234c922a391c42a17430d517e0671d9da917dbf8855f62c5e2676aa4"
    static let option = "b1d163a42e502b5a3508f53fd1871c302da912b57f7656608776a75b7b11dfc7"
    static let voiceCheck = "4627b597fe38dc93a3d6124e3fec9683309426244a8d61bfeeb4ff916f9624d9"
    static let fontPreview = "bb2f0e86b62c7477f222aa6497026d42e18524f4eefdbaecc423063e9b6889b0"
    static let opacityPreview = "218cc14aa407a8618b2d9af569de97ea238840ef83114a0ad064a43cec8699e7"
    static let saveFooter = "2a1c539d8c32aecd153fab2b5c0758e649413c5271bb735f361886bb63cb4884"
    static let logExtend = "669c0a3f6931344b2cbb1484eed422516fb0ccfeaaf7e1196d5ca5e910c05894"
    static let yes = "1318d7a81bf11d4f5d0f4b8422c7496ce05387a8b4cae483a301eee1c5d888af"
    static let no = "478866beca49a4124346b4f5fc0e92a69bcad1385d06e5e3e10600157e7dd933"
    static let background = "5f4b9bacbe549982b734330d89648bb41bcdbadbbfb7ea136ad3eb59d1d47af0"
    static let frame = "720dde1efd7afac524f120ca7e8dd0ad0b02eaeffd94000c79236cfea86c37b5"
    static let button = "58bd2d68e4b06f345a22e8da63f45a2427beda0a40def5ac081f2f2feaf88435"
    static let quit = "e9485dfd2bba2398e5e5edac4c066f9c359b9e71b3a07a175a59f59fedee2fc8"
    static let caution = "21aecc464c87bd4fd1f4f8cfbe6d0efa3735e58ec447513ca22f5857192bf18e"
    static let music = "5ebcf8c924b57b75e92fdf74095812778a54d5f12f8e98f1156effded947f2aa"
    static let script = "90b4c2a8ab7a4c63c2579ebd779771655d85b7ff5b49f81b8d5813c64f8eaee3"
    static let film = "butterfly_screen_l.ogv"

    // The two menus use the same object at different positions. The motion
    // loops after its entrance, including the embedded ten-second movie.
    static func compose(at ticks: Int32, overlay: CGImage?,
                        texture: (String) throws -> CGImage) throws -> CGImage {
        let t = CGFloat(max(0, ticks))
        guard let context = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ResourceError.rejected("fifth_title_canvas")
        }
        context.interpolationQuality = .medium
        func fraction(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
            min(1, max(0, (t - a) / (b - a)))
        }
        func draw(_ image: CGImage, _ x: CGFloat = 640, _ y: CGFloat = 360,
                  scale: CGFloat = 1, opacity: CGFloat = 1, blend: CGBlendMode = .normal,
                  center: Bool = true) {
            guard opacity > 0 else { return }
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            context.setBlendMode(blend)
            context.setAlpha(opacity)
            context.draw(image, in: CGRect(x: center ? x - w/2 : x,
                y: 720 - y - (center ? h/2 : h), width: w, height: h))
        }
        if t < 4000 {
            let a = fraction(0, 3400), b = fraction(0, 3700)
            draw(try texture("背景.png"), 640 + 16 * a, 360, scale: 0.8 + 0.2 * a)
            draw(try texture("奥効果_T.png"), 643 - 13 * a, 398 + 8 * a, scale: 1 + 3 * a)
            draw(try texture("タイトル演出用データ.png"), 640 + 3 * b, 363 - 300 * b, scale: 0.5 + 3.25 * b)
        } else {
            draw(try texture("背景.png"))
        }
        if (2500..<8200).contains(t) {
            let a = fraction(2500, 3400)
            draw(try texture("背景塗りつぶし.png"), 641, 423, scale: 1 + 3*a,
                 opacity: a * (1 - fraction(4400, 8200)))
        }
        if (6600..<6900).contains(t) || (8400..<9000).contains(t) {
            if t < 6900 || t >= 8500 {
                draw(try texture("狐_T.png"), 635, 383, opacity: (t < 6900 ? 18 : 34) / 255)
            }
            if t < 8900 {
                draw(try texture("film.png"), 640, 360, scale: 2.1, opacity: (t < 6900 ? 95 : 127) / 255)
            }
        }
        if t >= 9000 {
            draw(try texture("狐_T.png"), 635, 383)
            if let overlay { draw(overlay, blend: .screen) }
        }
        if (8700..<10990).contains(t) {
            draw(try texture("color_白.png"), opacity: fraction(8700, 9000) * (1 - fraction(9400, 10990)))
        }
        if t >= 15000 {
            for (number, alpha) in [(1, fraction(15000, 17000)), (2, fraction(15000, 16000)),
                                     (3, fraction(16000, 18000))] {
                draw(try texture("理と迷宮の少女ロゴ-work0\(number).png"), 451, 56, opacity: alpha, center: false)
            }
        }
        guard let image = context.makeImage() else { throw ResourceError.rejected("fifth_title_frame") }
        return image
    }
}

struct FifthNameDialog: View {
    let request: ScriptMachine.TextInputRequest
    let respond: (String, Bool) -> Void
    @State private var text: String
    @FocusState private var editing: Bool

    init(request: ScriptMachine.TextInputRequest, respond: @escaping (String, Bool) -> Void) {
        self.request = request
        self.respond = respond
        _text = State(initialValue: request.initialText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let title = request.title, !title.isEmpty { Text(title).font(.headline) }
            Text(request.prompt)
            TextField("", text: $text)
                .accessibilityLabel(request.prompt)
                .focused($editing)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                if let cancel = request.cancelLabel {
                    Button(cancel) { respond(text, false) }.keyboardShortcut(.cancelAction)
                }
                Button(request.confirmLabel) { respond(text, true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.contains(where: { $0.isNewline || $0 == "\0" }) || text.utf8.count > 8192)
            }
        }
        .padding(22)
        .frame(width: 395)
        .onAppear { editing = true }
        .interactiveDismissDisabled()
    }
}
