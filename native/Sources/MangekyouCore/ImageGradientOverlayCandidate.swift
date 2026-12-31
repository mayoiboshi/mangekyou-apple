import Foundation

/// The K05 preset is a spatial bitmap filter. It has no independent clock.
/// Other descriptors and containers remain outside this profile.
package enum ImageGradientOverlayCandidate {
    package static let containerSHA256 = "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"
    package static let descriptorSHA256 = "839fccdd62795019ec32ddec7043ecd75281d36bf8e1d53d5ed0d0c9ce199628"

    package static func supports(_ descriptor: String) -> Bool {
        guard descriptor.utf8.count <= 128, Data(descriptor.utf8).sha256Hex == descriptorSHA256 else { return false }
        let fields = descriptor.split(separator: ",", omittingEmptySubsequences: false)
        // Direction, three black stops, positions, normal blend and full opacity.
        return fields.count == 13 && fields[0] == "goverlay" && fields[1] == "vertical" &&
            fields[2] == "255" && fields[3] == "$000000" && fields[4] == "255" &&
            fields[5] == "$000000" && fields[6] == "0" && fields[7] == "$000000" &&
            fields[8] == "0" && fields[9] == "0" && fields[10] == "0" &&
            fields[11] == "normal" && fields[12] == "255"
    }

    package static func matchesContainer(_ container: ScriptLocation, descriptor: String) -> Bool {
        supports(descriptor) && container.byteOffset == 0 &&
            container.sourceSHA256 == containerSHA256 && container.rangeSHA256 == containerSHA256
    }

    package static func matches(container: ScriptLocation, descriptor: String, slot: Int32,
                                bound: ScriptLocation, name: String?) -> Bool {
        matchesContainer(container, descriptor: descriptor) &&
            slot == 0 && bound.byteOffset == 0 && bound.byteLength > 0 &&
            bound.rangeSHA256 == bound.sourceSHA256 && name?.isEmpty == false
    }

    /// The normal-blend branch at 0x55dd64 preserves the original alpha.
    /// For the three black color stops, the background RGB is zero. The
    /// native 7-bit weight is (original alpha + 1) >> 1.
    package static func blackChannel(_ channel: UInt8, alpha: UInt8) -> UInt8 {
        let weight = (Int(alpha) + 1) >> 1
        return UInt8((Int(channel) * weight) >> 7)
    }
}
