import AppKit
import Foundation
import SwiftUI
import MangekyouCore
import MangekyouMedia

struct ThirdSlot: Identifiable, Sendable {
    let id: Int
    let time: Date?
    let thumbnail: Data?
    let expected: String?
    let damaged: Bool

    var caption: String? = nil

    private struct File: Codable {
        let version: Int
        let profile: String
        let savedAt: Date
        let checkpoint: Data
        let digest: String
        let preview: Data
        var caption: String?
    }

    static let pageSize = 8
    static let pages = 15
    static let count = pageSize * pages
    static let byteLimit = 16 * 1024 * 1024

    private static func name(_ index: Int) -> String { "Mac-03-\(index).mklocal" }
    private static func decode(_ bytes: Data) throws -> File {
        let record = try PropertyListDecoder().decode(File.self, from: bytes)
        guard record.version == 1, record.profile == ThirdDesktop.manifestSHA,
              record.checkpoint.sha256Hex == record.digest, record.preview.count <= 512 * 1024, (record.caption?.utf8.count ?? 0) <= 1024,
              record.savedAt.timeIntervalSince1970.isFinite else {
            throw ResourceError.rejected("third_local_save_profile")
        }
        return record
    }

    static func inventory(_ directory: SafeDirectory, page: Int = 0) throws -> [Self] {
        guard (0..<pages).contains(page) else { throw ResourceError.rejected("third_page_index") }
        let names = Set(try directory.entries().map(\.name))
        return (1...pageSize).map { row in
            let index = page * pageSize + row
            guard names.contains(name(index)) else {
                return Self(id: index, time: nil, thumbnail: nil, expected: nil, damaged: false)
            }
            do {
                let bytes = try directory.read(name(index), limit: byteLimit)
                let file = try decode(bytes)
                return Self(id: index, time: file.savedAt, thumbnail: file.preview,
                            expected: bytes.sha256Hex, damaged: false, caption: file.caption)
            } catch {
                return Self(id: index, time: nil, thumbnail: nil, expected: nil, damaged: true)
            }
        }
    }

    static var testIndex: Int {
        guard ThirdDesktop.check != nil,
              let raw = ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_SLOT"],
              let number = Int(raw), (1...count).contains(number) else { return 1 }
        return number
    }

    static func testSelection(_ directory: SafeDirectory) throws -> Self {
        let zero = testIndex - 1
        return try inventory(directory, page: zero / pageSize)[zero % pageSize]
    }

    func read(_ directory: SafeDirectory) throws -> Data {
        guard (1...Self.count).contains(id), !damaged, let expected else {
            throw ResourceError.rejected("third_save_slot_unavailable")
        }
        let data = try directory.read(Self.name(id), limit: Self.byteLimit)
        guard data.sha256Hex == expected else { throw ResourceError.rejected("third_save_slot_changed") }
        return try Self.decode(data).checkpoint
    }

    func publish(_ bytes: Data, preview: Data, caption: String, directory: SafeDirectory) throws {
        guard (1...Self.count).contains(id), !damaged, !bytes.isEmpty, !preview.isEmpty else {
            throw ResourceError.rejected("third_save_slot_unavailable")
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let record = File(version: 1, profile: ThirdDesktop.manifestSHA, savedAt: Date(), checkpoint: bytes,
                          digest: bytes.sha256Hex, preview: preview,
                          caption: String(caption.prefix(100)).utf8.count <= 1024 ? String(caption.prefix(100)) : nil)
        let data = try encoder.encode(record)
        _ = try Self.decode(data)
        let destination = expected.map(SafeDirectory.AtomicDestinationExpectation.sha256) ?? .absent
        let stored = try directory.replaceAtomically(Self.name(id), data: data,
            limit: Self.byteLimit, expectedDestination: destination)
        guard stored.cleanupIssue == nil, stored.directorySyncError == nil,
              try directory.read(Self.name(id), limit: Self.byteLimit) == data else {
            throw ResourceError.rejected("third_save_write_unconfirmed")
        }
    }
}

/// The mounted edition's main_save.s and main_load.s both set PageCount
/// to 15 and DispCount to 8. Keep the local Mac slot names unchanged.
struct ThirdMenuArt: Sendable {
    let images: [String: CGImage]
    let click, hover, back: ScriptLocation

    static func pageKey(_ index: Int) -> String {
        String(format: "ページ_%02d", index + 1)
    }

    init(assets: SafeDirectory, receipts: [Data: ScriptModuleReference]) throws {
        let names = ["背景", "アッパーフレーム_セーブ", "アッパーフレーム_ロード", "アンダーフレーム",
                     "サムネイル_no_data", "サムネイル_エフェクト"]
        let pairs = ["戻る", "セーブファイル"] + (0..<ThirdSlot.pages).map(Self.pageKey)
        func resource(_ path: String) throws -> (Data, ScriptLocation) {
            guard let ref = receipts[try ScriptModuleCatalog.key(path)] else {
                throw ResourceError.rejected("third_menu_entry_missing:\(path)")
            }
            let bytes = try assets.read(ref.sourceFile, limit: 8 * 1024 * 1024)
            guard bytes.sha256Hex == ref.sourceSHA256 else {
                throw ResourceError.rejected("third_menu_asset_changed")
            }
            return (bytes, ref.wholeFileLocation(byteLength: bytes.count))
        }
        var rows: [String: CGImage] = [:]
        for name in names + pairs.flatMap({ [$0 + "_off", $0 + "_on"] }) {
            let (data, _) = try resource("script/saveload/" + name + ".png")
            rows[name] = try ResourceImage.decode(data).image
        }
        images = rows
        hover = try resource("misc/sys_onmouse.wav").1
        click = try resource("misc/sys_onclick.wav").1
        back = try resource("misc/sys_cancel.wav").1
    }
}

struct ThirdShelf: Identifiable {
    let id = UUID()
    let writing: Bool
    let directory: SafeDirectory
    let art: ThirdMenuArt
    let identity: UUID
    let steps: Int
    var page: Int
    var slots: [ThirdSlot]
}

struct ThirdSlotsView: View {
    let shelf: ThirdShelf
    let pick: (ThirdSlot) -> Void
    let page: (Int) -> Void
    let sound: (ScriptLocation?) -> Void
    let dismiss: () -> Void
    @State private var overwrite: ThirdSlot?
    @State private var hover: Int?

    private func bitmap(_ key: String) -> some View {
        Group {
            if let image = shelf.art.images[key] {
                Image(decorative: image, scale: 1, orientation: .up)
                    .interpolation(.high)
            }
        }
    }

    private func point(_ key: Int, _ active: Bool) {
        if active {
            if hover != key { sound(shelf.art.hover) }
            hover = key
        } else if hover == key {
            hover = nil
        }
    }

    private func back() {
        sound(shelf.art.back)
        dismiss()
    }

    private func selectPage(_ index: Int) {
        guard index != shelf.page else { return }
        sound(shelf.art.click)
        hover = nil
        page(index)
    }

    private func pageButton(_ index: Int) -> some View {
        let key = -1 - index
        let selected = index == shelf.page
        return Button { selectPage(index) } label: {
            bitmap(ThirdMenuArt.pageKey(index) + (selected || hover == key ? "_on" : "_off"))
                .frame(width: 32, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("third.page.\(index + 1)")
        .accessibilityLabel("第 \(index + 1) 页")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { point(key, $0) }
        .position(x: CGFloat(694 + 40 * index), y: 90)
    }

    // Coordinates follow the top-left 1280 × 720 game plane. The right
    // column moves one pixel between rows 2 and 3 in the source layout.
    private func entry(_ slot: ThirdSlot) -> some View {
        let i = (slot.id - 1) % ThirdSlot.pageSize
        let row = i % 4
        let x: CGFloat = i < 4 ? 323 : (row < 2 ? 956 : 957)
        let y = CGFloat(182 + row * 135)
        let caption = slot.damaged ? "无法读取" :
            (slot.time == nil ? "データなし" : (slot.caption?.isEmpty == false ? slot.caption ?? "" : "セーブデータ"))
        let enabled = !slot.damaged && (shelf.writing || slot.expected != nil)
        return Button {
            sound(shelf.art.click)
            if shelf.writing && slot.expected != nil { overwrite = slot }
            else { pick(slot) }
        } label: {
            ZStack(alignment: .topLeading) {
                bitmap("セーブファイル" + (hover == slot.id && enabled ? "_on" : "_off"))
                Group {
                    if let data = slot.thumbnail, let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    } else {
                        bitmap("サムネイル_no_data")
                    }
                }
                .frame(width: 160, height: 90).clipped().offset(x: 16, y: 19)
                bitmap("サムネイル_エフェクト").blendMode(.plusLighter).offset(x: 8, y: 11)
                HStack(spacing: 30) {
                    Text("No.\(slot.id)").foregroundStyle(.red)
                    if let time = slot.time {
                        Text(time, format: .dateTime.year().month(.twoDigits).day(.twoDigits)
                            .hour(.twoDigits(amPM: .omitted)).minute().second())
                            .foregroundStyle(.white)
                    }
                }
                .font(.custom("HiraMinProN-W6", fixedSize: 15)).shadow(color: .black, radius: 1)
                .offset(x: i < 4 ? 187 : 185, y: 17)
                Text(caption).font(.custom("HiraMinProN-W3", fixedSize: 18)).foregroundStyle(.white)
                    .shadow(color: .black, radius: 1).lineLimit(3)
                    .frame(width: 400, height: 77, alignment: .topLeading)
                    .offset(x: i < 4 ? 187 : 190, y: 38)
            }
            .frame(width: 624, height: 128, alignment: .topLeading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("third.slot.\(slot.id)")
        .accessibilityLabel("存档 \(slot.id)，\(caption)")
        .onHover { if enabled { point(slot.id, $0) } }
        .disabled(!enabled)
        .position(x: x, y: y)
    }

    private var canvas: some View {
        ZStack(alignment: .topLeading) {
            bitmap("背景")
            bitmap("アッパーフレーム_" + (shelf.writing ? "セーブ" : "ロード"))
            bitmap("アンダーフレーム").offset(x: shelf.writing ? 1 : 0, y: 656)
            ForEach(0..<ThirdSlot.pages, id: \.self) { pageButton($0) }
            ForEach(shelf.slots) { entry($0) }
            Button(action: back) {
                bitmap(hover == 0 ? "戻る_on" : "戻る_off")
                    .frame(width: 128, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回游戏")
            .onHover { point(0, $0) }
            .keyboardShortcut(.cancelAction)
            .position(x: 1211, y: 695)
        }
        .frame(width: 1280, height: 720, alignment: .topLeading)
        .clipped()
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            canvas.scaleEffect(min(size.width / 1280, size.height / 720))
                .position(x: size.width / 2, y: size.height / 2)
        }
        .contentShape(Rectangle())
        .onMoveCommand { direction in
            if direction == .left && shelf.page > 0 { selectPage(shelf.page - 1) }
            if direction == .right && shelf.page + 1 < ThirdSlot.pages { selectPage(shelf.page + 1) }
        }
        .alert("覆盖存档 \(overwrite?.id ?? 0)？", isPresented: Binding(get: { overwrite != nil }, set: {
            if !$0 { overwrite = nil }
        }), presenting: overwrite) { slot in
            Button("覆盖", role: .destructive) { pick(slot) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("覆盖后无法恢复原进度。") }
    }
}
