import SwiftUI
import AppKit
import ImageIO
import MangekyouCore

/// Attach the original pointer to the game view. AppKit restores the system
/// cursor when the pointer leaves the window or passes over the title bar.
struct FirstGameCursor: NSViewRepresentable {
    let game: URL

    func makeNSView(context: Context) -> Region { Region(frame: .zero) }
    func updateNSView(_ view: Region, context: Context) { view.configure(game) }

    final class Region: NSView {
        private var game: URL?
        private var pointer: NSCursor?

        func configure(_ root: URL) {
            guard root != game else { return }
            game = root
            pointer = FirstGameCursor.load(from: root)
            window?.invalidateCursorRects(for: self)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        var cursorArea: CGRect { bounds.intersection(visibleRect) }

        override func resetCursorRects() {
            super.resetCursorRects()
            if let pointer, !cursorArea.isEmpty { addCursorRect(cursorArea, cursor: pointer) }
        }
    }

    // The single 32 x 32 CUR entry has its hot spot at the upper left.
    // Missing or unrecognized optional artwork leaves the system cursor intact.
    static func load(from root: URL) -> NSCursor? {
        guard let data = try? SafeDirectory(root).read("DLL/cursor.cur", limit: 2238),
              data.sha256Hex == "6cda3ab845507c2c7695bb062e5cfcf95ec77e150a42aed9dfe2a6d6f90e37da",
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 32, image.height == 32 else { return nil }
        return NSCursor(image: NSImage(cgImage: image, size: CGSize(width: 32, height: 32)), hotSpot: .zero)
    }
}
