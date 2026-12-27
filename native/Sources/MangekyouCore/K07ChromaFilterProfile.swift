import Foundation

/// The K07 standalone JPEGs use four equal, independently stored filter
/// descriptors. The single-raster slot selects one descriptor. Native
/// renderer equivalence remains an inferred candidate.
package enum K07ChromaFilterProfile {
    package static let descriptor = "chroma,-100\\"
    private static let resources: [String: (path: String, length: Int)] = [
        "ec3316ad14aee7b0a43bf2bbec4de5529fca5a5bff3225bb5fb21dfead8cf907":
            ("data3.pack/画像/cutin/c_白昼夢5.jpg", 449542),
        "fca93c26d51187cc4d066f4e62cab551facdf97b007e00980bdae396497c04cc":
            ("data3.pack/画像/cutin/c_狐の面をかぶった蓮華.jpg", 340454)
    ]

    package static func matchesSource(_ source: ScriptLocation) -> Bool {
        guard let pin = resources[source.sourceSHA256] else { return false }
        return source.sourceFile == pin.path && source.byteOffset == 0 &&
            source.byteLength == pin.length && source.rangeSHA256 == source.sourceSHA256
    }

    package static func matches(source: ScriptLocation?, member: Int32?,
                                bindings: [Int32: ScriptLocation], filters: [Int32: String]) -> Bool {
        guard let source, matchesSource(source), member == 0, bindings.isEmpty,
              filters.count == 4 else { return false }
        return (0..<4).allSatisfy { filters[Int32($0)] == descriptor }
    }
}
