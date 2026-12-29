import AppKit
import Foundation
import SwiftUI
import MangekyouCore

struct ThirdSlot: Identifiable, Sendable {
    let id: Int
    let time: Date?
    let thumbnail: Data?
    let expected: String?
    let damaged: Bool

    private struct File: Codable {
        let version: Int
        let profile: String
        let savedAt: Date
        let checkpoint: Data
        let digest: String
        let preview: Data
    }

    static let count = 6
    static let byteLimit = 16 * 1024 * 1024

    private static func name(_ index: Int) -> String { "Mac-03-\(index).mklocal" }
    private static func decode(_ bytes: Data) throws -> File {
        let record = try PropertyListDecoder().decode(File.self, from: bytes)
        guard record.version == 1, record.profile == ThirdDesktop.manifestSHA,
              record.checkpoint.sha256Hex == record.digest, record.preview.count <= 512 * 1024,
              record.savedAt.timeIntervalSince1970.isFinite else {
            throw ResourceError.rejected("third_local_save_profile")
        }
        return record
    }

    static func inventory(_ directory: SafeDirectory) throws -> [Self] {
        let names = Set(try directory.entries().map(\.name))
        return (1...count).map { index in
            guard names.contains(name(index)) else {
                return Self(id: index, time: nil, thumbnail: nil, expected: nil, damaged: false)
            }
            do {
                let bytes = try directory.read(name(index), limit: byteLimit)
                let file = try decode(bytes)
                return Self(id: index, time: file.savedAt, thumbnail: file.preview,
                            expected: bytes.sha256Hex, damaged: false)
            } catch {
                return Self(id: index, time: nil, thumbnail: nil, expected: nil, damaged: true)
            }
        }
    }

    func read(_ directory: SafeDirectory) throws -> Data {
        guard (1...Self.count).contains(id), !damaged, let expected else {
            throw ResourceError.rejected("third_save_slot_unavailable")
        }
        let data = try directory.read(Self.name(id), limit: Self.byteLimit)
        guard data.sha256Hex == expected else { throw ResourceError.rejected("third_save_slot_changed") }
        return try Self.decode(data).checkpoint
    }

    func publish(_ bytes: Data, preview: Data, directory: SafeDirectory) throws {
        guard (1...Self.count).contains(id), !damaged, !bytes.isEmpty, !preview.isEmpty else {
            throw ResourceError.rejected("third_save_slot_unavailable")
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let record = File(version: 1, profile: ThirdDesktop.manifestSHA, savedAt: Date(), checkpoint: bytes,
                          digest: bytes.sha256Hex, preview: preview)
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

struct ThirdShelf: Identifiable {
    let id = UUID()
    let writing: Bool
    let slots: [ThirdSlot]
    let identity: UUID
    let steps: Int
}

struct ThirdSlotsView: View {
    let shelf: ThirdShelf
    let pick: (ThirdSlot) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var overwrite: ThirdSlot?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(shelf.writing ? "保存进度" : "读取进度")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 16) {
                ForEach(shelf.slots) { slot in
                    Button {
                        if shelf.writing && slot.expected != nil { overwrite = slot }
                        else { pick(slot) }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack {
                                Color(nsColor: .controlBackgroundColor)
                                if let data = slot.thumbnail, let image = NSImage(data: data) {
                                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                                } else {
                                    Image(systemName: slot.damaged ? "exclamationmark.triangle" : "bookmark")
                                        .font(.title2).foregroundStyle(.secondary)
                                }
                            }
                            .aspectRatio(16/9,contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6))
                            HStack {
                                Text(String(format: "%02d", slot.id)).font(.body.monospacedDigit().bold())
                                if let time = slot.time {
                                    Text(time, format: .dateTime.month().day().hour().minute()).font(.caption)
                                } else {
                                    Text(slot.damaged ? "无法读取" : "空白").font(.caption)
                                }
                            }
                            .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .padding(7).background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("存档 \(slot.id)")
                    .disabled(slot.damaged || (!shelf.writing && slot.expected == nil))
                }
            }
            Text("进度仅存放在本机第三作目录中。").font(.caption).foregroundStyle(.secondary)
        }
        .padding(24).frame(width: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("覆盖存档 \(overwrite?.id ?? 0)？", isPresented: Binding(get: { overwrite != nil }, set: {
            if !$0 { overwrite = nil }
        }), presenting: overwrite) { slot in
            Button("覆盖", role: .destructive) { pick(slot) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("覆盖后无法恢复原进度。") }
    }
}
