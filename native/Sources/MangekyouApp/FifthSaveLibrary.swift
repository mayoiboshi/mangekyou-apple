import Foundation
import MangekyouCore
import MangekyouMedia

/// Two independent local banks. Never pass the original save directory
/// to the live game session or to the transaction recovery code.
struct FifthSaveLibrary: Sendable {
    enum Bank: Sendable { case local, imported, chinese }

    let game: URL
    let local: URL

    func select(_ bank: Bank, chinese: URL?) throws -> URL {
        switch bank {
        case .local:
            return try SafeDirectory(local).root
        case .imported:
            guard chinese == nil else { throw ResourceError.rejected("fifth_chinese_bank_invalid") }
            return try selectCopy()
        case .chinese:
            guard let chinese else { throw ResourceError.rejected("fifth_chinese_bank_invalid") }
            return try SafeDirectory(chinese).root
        }
    }

    var imported: URL {
        local.deletingLastPathComponent().appendingPathComponent("OriginalProgress", isDirectory: true)
    }

    private static let marker = ".title05-import-v1.json"
    private struct ImportReceipt: Codable {
        let profile: String
        let slots: [String: String]
    }

    func existingCopy() throws -> URL? {
        let parent = try SafeDirectory(local.deletingLastPathComponent())
        guard let entry = try parent.entries().first(where: { $0.name == imported.lastPathComponent })
        else { return nil }
        guard entry.kind == .directory else { throw ResourceError.rejected("fifth_save_copy_path_conflict") }
        let folder = try parent.subdirectory(entry.name)
        let data = try folder.read(Self.marker, limit: 65536)
        let receipt = try JSONDecoder().decode(ImportReceipt.self, from: data)
        guard receipt.profile == FifthTitle.profileID, !receipt.slots.isEmpty else {
            throw ResourceError.rejected("fifth_save_copy_unrecognized")
        }
        // The player is free to update this copy from here on. Its initial
        // receipt records provenance, not a constraint on future progress.
        return folder.root
    }

    func selectCopy() throws -> URL {
        let parent = local.deletingLastPathComponent()
        _ = try SafeDirectory(local)
        guard !parent.pathComponents.starts(with: game.pathComponents),
              !game.pathComponents.starts(with: parent.pathComponents),
              local.lastPathComponent != imported.lastPathComponent else {
            throw ResourceError.rejected("fifth_save_copy_overlaps_input")
        }
        if let existing = try existingCopy() { return existing }
        let root = try SafeDirectory(game)
        let bank = try root.subdirectory("SaveData")
        let systemTemplate = try SaveSystemData.headerTemplate(from: root, executable: FifthTitle.executable)
        let slotTemplate = try SaveEnvelope.slotHeaderTemplate(from: root, executable: FifthTitle.executable)
        let files = try bank.entries().filter {
            $0.name == "SystemData.dat" ||
                $0.name.range(of: #"^SaveData(?:0|[1-9][0-9]?|1[01][0-9])\.svd$"#, options: .regularExpression) != nil
        }
        guard !files.isEmpty, files.count <= 121, files.allSatisfy({
            $0.kind == .regular && $0.size > 0 && $0.size <= SaveEnvelope.maxFileBytes
        }), files.reduce(Int64(0), { $0 + $1.size }) <= 128 * 1024 * 1024 else {
            throw ResourceError.rejected("fifth_save_copy_inventory")
        }
        let tmp = parent.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? fm.removeItem(at: tmp) } }
        let staging = try SafeDirectory(tmp)
        var slots: [String: String] = [:]
        for entry in files {
            try Task.checkCancellation()
            let bytes = try bank.read(entry.name, limit: SaveEnvelope.maxFileBytes)
            guard bytes.count == entry.size else { throw ResourceError.rejected("fifth_save_copy_changed") }
            if entry.name == "SystemData.dat" {
                _ = try SaveSystemData(data: bytes, headerTemplate: systemTemplate)
            } else {
                guard try SaveEnvelope(bytes).slot?.headerVersion == 11 else {
                    throw ResourceError.rejected("fifth_save_copy_version")
                }
            }
            try staging.writeNew(entry.name, data: bytes, limit: SaveEnvelope.maxFileBytes)
            slots[entry.name] = bytes.sha256Hex
        }
        let checked = try SaveSlotInventory.scanForPlayback(staging, headerTemplate: slotTemplate,
            verifyUntransformedHeaders: false) { data in _ = try ResourceImage.decode(data) }
        guard checked.count == files.count, checked.allSatisfy({ $0.status == .verified }) else {
            throw ResourceError.rejected("fifth_save_copy_verification")
        }
        for (name, sha) in slots {
            try Task.checkCancellation()
            guard try bank.read(name, limit: SaveEnvelope.maxFileBytes).sha256Hex == sha,
                  try staging.read(name, limit: SaveEnvelope.maxFileBytes).sha256Hex == sha else {
                throw ResourceError.rejected("fifth_save_copy_changed")
            }
        }
        let receipt = ImportReceipt(profile: FifthTitle.profileID, slots: slots)
        try staging.writeNew(Self.marker, data: JSONEncoder().encode(receipt), limit: 65536)
        try Task.checkCancellation()
        try fm.moveItem(at: tmp, to: imported)
        published = true
        return imported
    }
}
