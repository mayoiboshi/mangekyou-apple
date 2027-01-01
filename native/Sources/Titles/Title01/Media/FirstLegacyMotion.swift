import Foundation
import MangekyouCore

/// The first game also ships short ablayer15 and ablayer17 interface tracks.
/// Keep their literal fields separate from the later layout. For example,
/// offset 0x35 in a 92-byte record belongs to the clock, not image opacity.
package struct FirstLegacyMotion: Encodable, Sendable {
    package struct Key: Encodable, Sendable {
        package let time: Int32
        package let type, slot, blend: UInt8
        package let x, y, width, height: Int16
        package let alpha: UInt8
        package let add, multiplier: UInt32
        package let clock: UInt8
        package let target: Int16
    }

    package struct Layer: Encodable, Sendable {
        package let enabled: Bool
        package let keys: [Key]
    }

    package struct Member: Encodable, Sendable {
        package let name: String
        package let layers: [Layer]
    }

    package let version: Int
    package let members: [Member]

    package static func read(_ container: Data) throws -> FirstLegacyMotion {
        guard container.count <= 2 * 1024 * 1024 else { throw ResourceError.rejected("first_ui_size") }
        let file = try AbmpContainerParser.parse(container, includeExtendedValues: false)
        guard !file.hasErrors, let header = file.members.first, header.name == "data_000.bin" else {
            throw ResourceError.rejected("first_ui_data_member")
        }
        return try decode(header.decoded, tag: header.tag)
    }

    static func decode(_ data: Data, tag: String) throws -> FirstLegacyMotion {
        let memo: Int
        switch tag {
        case "abdata12": memo = 24
        case "abdata13": memo = 32
        default: throw ResourceError.rejected("first_ui_version")
        }
        guard data.count <= 512 * 1024, data.starts(with: [6, 0] + Array("NoName".utf8)) else {
            throw ResourceError.rejected("first_ui_header")
        }
        var cursor = memo
        func take(_ n: Int) throws -> Int {
            guard n >= 0, cursor <= data.count - n else { throw ResourceError.rejected("first_ui_range") }
            defer { cursor += n }
            return cursor
        }
        func stringBytes(limit: Int) throws -> Data {
            let size = Int(AbmpBytes.u16(data, try take(2)))
            guard size <= limit else { throw ResourceError.rejected("first_ui_string") }
            let start = data.startIndex + (try take(size))
            return data.subdata(in: start..<(start + size))
        }
        func readTag() throws -> String {
            let offset = try take(16)
            let name = AbmpBytes.tagString(data, offset)
            let index = data.startIndex + offset
            guard name.utf8.count <= 16,
                  data[index..<(index + 16)].elementsEqual(Array(name.utf8) + [UInt8](repeating: 0, count: 16 - name.utf8.count)) else {
                throw ResourceError.rejected("first_ui_layout")
            }
            return name
        }
        func byte(_ i: Int) -> UInt8 { data[data.startIndex + i] }
        _ = try stringBytes(limit: 8192)
        let memberCount = Int(byte(try take(1)))
        guard (1...128).contains(memberCount) else { throw ResourceError.rejected("first_ui_member_count") }
        var layerVersion: Int?
        var members: [Member] = []
        for _ in 0..<memberCount {
            guard try readTag() == "abmotion10" else { throw ResourceError.rejected("first_ui_layout") }
            guard let name = String(data: try stringBytes(limit: 256), encoding: AbmpContainerParser.cp932) else {
                throw ResourceError.rejected("first_ui_member_name")
            }
            let layerCount = Int(byte(try take(1)))
            guard (1...64).contains(layerCount) else { throw ResourceError.rejected("first_ui_layer_count") }
            var layers: [Layer] = []
            for _ in 0..<layerCount {
                // The maker logo uses ablayer17 inside an abdata12 container.
                let version: Int
                switch (tag, try readTag()) {
                case ("abdata12", "ablayer15"): version = 15
                case ("abdata12", "ablayer17"), ("abdata13", "ablayer17"): version = 17
                default: throw ResourceError.rejected("first_ui_layout")
                }
                guard layerVersion == nil || layerVersion == version else { throw ResourceError.rejected("first_ui_layout") }
                layerVersion = version
                let stride = version == 15 ? 92 : 162
                _ = try stringBytes(limit: 256)
                let flag = byte(try take(1))
                let count = Int(AbmpBytes.u16(data, try take(2)))
                guard flag <= 1, (1...255).contains(count) else { throw ResourceError.rejected("first_ui_keys") }
                var keys: [Key] = []
                for _ in 0..<count {
                    let i = try take(stride)
                    let time = AbmpBytes.i32(data, i)
                    let type = byte(i + 4)
                    guard time > (keys.last?.time ?? -1), [0,1,4,6].contains(type) else {
                        throw ResourceError.rejected("first_ui_key")
                    }
                    keys.append(Key(time: time, type: type, slot: byte(i + 6), blend: byte(i + 5),
                        x: AbmpBytes.i16(data, i + 0x18), y: AbmpBytes.i16(data, i + 0x1a),
                        width: AbmpBytes.i16(data, i + 0x1c), height: AbmpBytes.i16(data, i + 0x1e),
                        alpha: byte(i + 0x2c), add: AbmpBytes.u32(data, i + 0x24),
                        multiplier: AbmpBytes.u32(data, i + 0x28),
                        clock: byte(i + 0x34), target: version == 15 ? Int16(byte(i + 0x35)) : AbmpBytes.i16(data, i + 0x89)))
                }
                layers.append(Layer(enabled: flag == 1, keys: keys))
            }
            members.append(Member(name: name, layers: layers))
        }
        guard cursor == data.count, let version = layerVersion else { throw ResourceError.rejected("first_ui_trailing_data") }
        return FirstLegacyMotion(version: version, members: members)
    }
}
