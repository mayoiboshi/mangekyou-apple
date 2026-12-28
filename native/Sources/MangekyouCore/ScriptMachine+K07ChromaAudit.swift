import Foundation

extension ScriptMachine {
    mutating func recordK07ChromaFilterWrite(location: ScriptLocation, handle: UInt64, index: Int32,
                                            descriptor: String, prior: [Int32: String],
                                            image: ScriptStorage.ImageObject) {
        if ProcessInfo.processInfo.environment["MANGEKYOU_K07_CHROMA_AUDIT"] == "1",
           location.sourceSHA256 == "5be822a96f31a33a04106ab700bad9bcfab689ac532edf95c97196714cc9e185",
           [444, 446, 475].contains(location.lineNumber),
           index == 0, image.resource == nil, !image.enabled, !image.isDrawable, image.boundImages.isEmpty,
           (descriptor == "chroma,-100" || (descriptor.isEmpty && prior[0] == "chroma,-100")),
           k07ChromaAuditWrites < 64 {
            k07ChromaAuditWrites += 1
            struct InactiveWrite: Encodable {
                let step: Int
                let location: ScriptLocation
                let handle: UInt64
                let clearing: Bool
                let priorSHA256: String?
                let afterSHA256: String?
            }
            let receipt = InactiveWrite(step: executedSteps + 1, location: location, handle: handle,
                clearing: descriptor.isEmpty, priorSHA256: prior[0].map { Data($0.utf8).sha256Hex },
                afterSHA256: image.filterOverrides[0].map { Data($0.utf8).sha256Hex })
            if let data = try? JSONEncoder().encode(receipt) {
                FileHandle.standardError.write(Data("k07_inactive_chroma_write=".utf8) + data + Data([10]))
            }
            return
        }
        guard ProcessInfo.processInfo.environment["MANGEKYOU_K07_CHROMA_AUDIT"] == "1",
              location.sourceSHA256 == "826542755a4356b7475ce6afd9dd4557e57aa5f9c1f253580e932f8dfb30afb9",
              ((399...401).contains(location.lineNumber) || (413...416).contains(location.lineNumber)),
              (0..<4).contains(index),
              descriptor == K07ChromaFilterProfile.descriptor || k07ChromaAuditHandle == handle,
              k07ChromaAuditWrites < 64 else { return }
        if descriptor == K07ChromaFilterProfile.descriptor { k07ChromaAuditHandle = handle }
        k07ChromaAuditWrites += 1
        func entries(_ filters: [Int32: String]) -> [String] {
            filters.keys.sorted().compactMap { key in filters[key].map { "\(key):" + Data($0.utf8).sha256Hex } }
        }
        struct Receipt: Encodable {
            let step: Int
            let location: ScriptLocation
            let handle: UInt64
            let index: Int32
            let descriptorSHA256: String
            let descriptorEmpty: Bool
            let prior: [String]
            let after: [String]
            let resource: ScriptLocation?
            let member: Int32?
            let boundSlots: [Int32]
        }
        let receipt = Receipt(step: executedSteps + 1, location: location, handle: handle, index: index,
            descriptorSHA256: Data(descriptor.utf8).sha256Hex, descriptorEmpty: descriptor.isEmpty,
            prior: entries(prior),
            after: entries(image.filterOverrides), resource: image.resource, member: image.selectedMember,
            boundSlots: image.boundImages.keys.sorted())
        if let data = try? JSONEncoder().encode(receipt) {
            FileHandle.standardError.write(Data("k07_chroma_write=".utf8) + data + Data([10]))
        }
    }
}

extension ScriptMachine {
    func recordK07ChromaBoundary(_ label: String, image supplied: ScriptStorage.ImageObject? = nil) {
        guard ProcessInfo.processInfo.environment["MANGEKYOU_K07_CHROMA_AUDIT"] == "1",
              let handle = k07ChromaAuditHandle, let image = supplied ?? storage.images[handle] else { return }
        let filters = image.filterOverrides.sorted { $0.key < $1.key }.map {
            "\($0.key):" + Data($0.value.utf8).sha256Hex
        }
        let receipt: [String: Any] = ["label": label, "handle": handle, "filters": filters,
            "resourceSHA256": image.resource?.sourceSHA256 ?? "none",
            "member": image.selectedMember.map { $0 as Any } ?? NSNull()]
        if let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
            FileHandle.standardError.write(Data("k07_chroma_boundary=".utf8) + data + Data([10]))
        }
    }
}
