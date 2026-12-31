import Foundation

/// Restricted V5 TGenerator state used by image and camera filter lists.
enum LegacyV5GeneratorStateCandidate {
    private static let validStartOffsets: ClosedRange<Int32> = 0...0x0fff_ffff
    static let emptyTGeneratorRecord = Data([UInt8(3), 0, 0, 0] + [UInt8](repeating: 0, count: 44))
    /// FUN_0050f160's default TGenerator state used by the four camera slots.
    static let defaultCameraTGeneratorRecord = makeRecord(
        flags: [0, 0, 2],
        wordsAt04: [1, 1, 0, 0, 0, 0], wordsAt24: [0, 0, 0], byteAt1F: 0, wordAt20: 0)
    static let defaultFilterRecord = makeRecord(
        flags: [0, 0, 0],
        wordsAt04: [1, 1, 100, 0, 0, 0], wordsAt24: [0, 0, 0], byteAt1F: 0, wordAt20: 0)

    static func supportsTGeneratorRequests(
        _ requests: [Int32: ScriptStorage.GeneratorRequest]
    ) -> Bool {
        requests.count <= 4
            && requests.allSatisfy { index, request in
                (0..<4).contains(index) && request.index == index && supportsTGeneratorRequest(request)
            }
    }

    static func supportsTGeneratorRequest(_ request: ScriptStorage.GeneratorRequest) -> Bool {
        let args = request.arguments
        guard args.count == 8, (0...12).contains(args[0]), (0...2).contains(args[6]),
            (0...6).contains(args[7]), request.currentTime <= 0x0fff_ffff,
            validStartOffsets.contains(request.startOffset)
        else { return false }
        let elapsed = Int64(request.currentTime) - Int64(request.startOffset)
        let zeroOrMissing =
            request.nativeOutputValues.map {
                $0.count == 3 && $0.allSatisfy { $0 == 0 }
            } ?? true
        if zeroOrMissing {
            if args[0] == 0 && request.nativeScaledValues.allSatisfy({ $0 == 0 }) { return true }
            if !request.active && args[1] >= 0 && elapsed >= Int64(request.nativeDuration) { return true }
            if isInitialPositionFilter(request, elapsed: elapsed) { return true }
        }
        return hasBoundedRandomOutput(request)
    }

    private static func hasBoundedRandomOutput(_ request: ScriptStorage.GeneratorRequest) -> Bool {
        let args = request.arguments
        guard args.count == 8, args[0] == 1, args[1] > 0, args[2] > 0, args[7] == 2,
            let outputs = request.nativeOutputValues, outputs.count == 3
        else { return false }
        return zip(outputs, request.nativeScaledValues).allSatisfy { output, input in
            output.isFinite && abs(output) <= abs(input) + 0.0001
        }
    }

    // R639: finite position filters have zero output before their first tick.
    // Never infer values for a running filter whose samples are missing.
    private static func isInitialPositionFilter(
        _ request: ScriptStorage.GeneratorRequest, elapsed: Int64
    ) -> Bool {
        let args = request.arguments
        guard args.count == 8, !request.active, elapsed <= 0 else { return false }
        let supportedMode = args[0] == 1 || args[0] == 7
        return supportedMode && args[1] > 0 && args[2] > 0 && args[6] == 0 && args[7] == 2
    }

    static func tGeneratorOutputValues(
        _ request: ScriptStorage.GeneratorRequest, randomTable: [UInt32]
    ) -> [Float]? {
        let args = request.arguments
        guard args.count == 8, request.startOffset >= 0, randomTable.count == 1024 else { return nil }
        if args[0] == 0 { return [0, 0, 0] }
        guard args[0] == 1, args[2] > 0, args[7] == 2 else { return nil }
        guard args[1] > 0 else { return nil }

        let elapsed = Int64(request.currentTime) - Int64(request.startOffset)
        guard elapsed >= 0 else { return [0, 0, 0] }
        let duration = Int64(args[1])
        let timeProgress = Float(Double(min(elapsed, duration)) / Double(duration))
        let gain: Float
        if elapsed >= duration {
            gain = request.active ? 1 : 0
        } else {
            // FUN_0050fd38 selector 2 interpolates from 1 to 0 over duration.
            gain = Float(1 - Double(timeProgress))
        }
        guard gain != 0 else { return [0, 0, 0] }

        let cycle = Int64(args[2])
        let cycleIndex = elapsed / cycle
        let axisBias: [Int64] = [0, 0x159, 0x238]
        let inputs = request.nativeScaledValues
        guard inputs.count == 3 else { return nil }
        return inputs.enumerated().map { axis, input in
            let index = Int((cycleIndex + axisBias[axis] + 0x111) & 0x3ff)
            let random24 = randomTable[index] & 0x00ff_ffff
            let unit = Double(random24) / 16_777_216.0
            let scaledInput = Float(Double(input) * Double(gain))
            return Float((Double(scaledInput) * 2 * unit) - Double(scaledInput))
        }
    }

    static func updatingTGeneratorOutputValues(
        _ request: ScriptStorage.GeneratorRequest, randomTable: [UInt32]
    ) -> ScriptStorage.GeneratorRequest? {
        guard let outputs = tGeneratorOutputValues(request, randomTable: randomTable) else { return nil }
        var updated = request
        updated.nativeOutputValues = outputs
        return updated
    }

    static func cameraFilterGeneratorRequest(_ descriptor: String, index: Int32)
        -> ScriptStorage.GeneratorRequest?
    {
        guard !descriptor.isEmpty, descriptor.utf8.count <= 8192,
            descriptor.unicodeScalars.allSatisfy({ (0x20...0x7e).contains($0.value) }),
            !descriptor.contains("\\")
        else { return nil }
        if !descriptor.contains(":") {
            guard supportsPlainFilterRequests([descriptor]) else { return nil }
            return .init(
                index: index, arguments: [0, 0, 100, 0, 0, 0, 0, 0],
                active: false, currentTime: 1)
        }
        var values: [String: String] = [:]
        for field in descriptor.split(separator: ",", omittingEmptySubsequences: false) {
            let pair = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { return nil }
            let key = asciiLower(String(pair[0]))
            guard !key.isEmpty, values[key] == nil else { return nil }
            values[key] = String(pair[1])
        }
        let mode: Int32
        switch values["mode"] {
        case "sin": mode = 7
        case "random": mode = 1
        default: return nil
        }
        guard values["target"] == "position" else { return nil }
        func integer(_ key: String, default fallback: Int32) -> Int32? {
            guard let value = values[key] else { return fallback }
            return Int32(value)
        }
        let cycle = integer("cycle", default: 100)
        let duration = integer("time", default: 0)
        let delay = integer("delay", default: 0)
        let x = integer("x", default: 0)
        let y = integer("y", default: 0)
        let z = integer("z", default: 0)
        let allowedKeys: Set<String> = [
            "mode", "cycle", "fade", "time", "infinity", "target", "delay", "x", "y", "z",
        ]
        guard let cycle, let duration, let delay, let x, let y, let z, delay >= 0,
            values["fade"] == "out", values["infinity"] == "false" || values["infinity"] == "true",
            Set(values.keys).isSubset(of: allowedKeys)
        else { return nil }
        return .init(
            index: index, arguments: [mode, duration, cycle, x, y, z, 0, 2],
            active: values["infinity"] == "true" || duration < 0,
            currentTime: duration <= 0 ? 1 : 0, startOffset: delay)
    }

    static func isParameterizedCameraFilter(_ descriptor: String) -> Bool {
        descriptor.contains(":")
    }

    static func supportsCameraGeneratorFilters(
        _ filters: [(descriptor: String, request: ScriptStorage.GeneratorRequest)]
    ) -> Bool {
        filters.count <= 64
            && filters.enumerated().allSatisfy { index, filter in
                guard let parsed = cameraFilterGeneratorRequest(filter.descriptor, index: Int32(index)),
                    parsed.arguments == filter.request.arguments, parsed.active == filter.request.active,
                    parsed.startOffset == filter.request.startOffset, filter.request.index == Int32(index)
                else {
                    return false
                }
                return supportsTGeneratorRequest(filter.request)
            }
    }

    static func tGeneratorRecord(
        _ request: ScriptStorage.GeneratorRequest
    ) throws -> Data {
        let args = request.arguments
        guard supportsTGeneratorRequest(request) else {
            throw ResourceError.rejected("legacy_image_generator_request_outside_profile")
        }
        let rawDuration = args[1]
        let inputs = request.nativeScaledValues.map { Int32(bitPattern: $0.bitPattern) }
        let outputs = request.nativeOutputValues ?? [0, 0, 0]
        guard outputs.count == 3, outputs.allSatisfy(\.isFinite) else {
            throw ResourceError.rejected("legacy_image_generator_outputs_outside_profile")
        }
        let record = makeRecord(
            flags: [UInt8(args[0]), UInt8(args[6]), UInt8(args[7])],
            wordsAt04: [Int32(bitPattern: request.currentTime), request.nativeDuration, args[2]] + inputs,
            wordsAt24: outputs.map { Int32(bitPattern: $0.bitPattern) },
            byteAt1F: request.active || rawDuration < 0 ? 1 : 0,
            wordAt20: request.startOffset)
        guard record.count == 48 else {
            throw ResourceError.rejected("legacy_image_generator_record_length")
        }
        return record
    }

    static func restoredTGeneratorRequest(
        from data: Data, index: Int32
    ) throws -> ScriptStorage.GeneratorRequest? {
        guard data.count == 48 else {
            throw ResourceError.rejected("legacy_image_generator_record_length_unrestored")
        }
        func word(_ data: Data, _ offset: Int) -> UInt32 {
            UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(
                data[offset + 3]) << 24
        }
        if data == emptyTGeneratorRecord || data == defaultCameraTGeneratorRecord { return nil }
        let version = word(data, 0)
        let mode = data[4], scaleMode = data[5], ease = data[6]
        let currentTime = word(data, 7)
        let duration = Int32(bitPattern: word(data, 11))
        let rawValue = Int32(bitPattern: word(data, 15))
        let contributionWords = [19, 23, 27].map { word(data, $0) }
        let outputValues = [31, 35, 39].map { Float(bitPattern: word(data, $0)) }
        let active = data[43]
        let startOffset = Int32(bitPattern: word(data, 44))
        guard version == 3, (0...12).contains(mode), (0...2).contains(scaleMode), (0...6).contains(ease),
            currentTime <= 0x0fff_ffff, duration >= 1,
            outputValues.allSatisfy(\.isFinite),
            validStartOffsets.contains(startOffset), active <= 1
        else {
            throw ResourceError.rejected("legacy_image_generator_state_unrestored")
        }
        let unit = ScriptStorage.GeneratorRequest.nativeUnitScale(Int32(scaleMode))
        let operands = try contributionWords.map { bits in
            let input = Float(bitPattern: bits)
            guard input.isFinite else {
                throw ResourceError.rejected("legacy_image_generator_input_unrestored")
            }
            let estimate = (Double(input) / Double(unit)).rounded()
            let operand = Int32(min(Double(Int32.max), max(Double(Int32.min), estimate)))
            guard ScriptStorage.GeneratorRequest.scaledNativeOperand(operand, unit: unit).bitPattern == bits else {
                throw ResourceError.rejected("legacy_image_generator_input_unrestored")
            }
            return operand
        }
        let request = ScriptStorage.GeneratorRequest(
            index: index,
            arguments: [Int32(mode), duration, rawValue] + operands + [Int32(scaleMode), Int32(ease)],
            active: active == 1,
            nativeOutputValues: outputValues,
            currentTime: currentTime, startOffset: startOffset)
        guard supportsTGeneratorRequest(request) else {
            throw ResourceError.rejected("legacy_image_generator_state_unrestored")
        }
        return request
    }

    static func restoredTGeneratorRequests(
        from records: [Data]
    ) throws -> [Int32: ScriptStorage.GeneratorRequest] {
        guard records.count == 4 else {
            throw ResourceError.rejected("legacy_image_generator_slot_count_unrestored")
        }
        var requests: [Int32: ScriptStorage.GeneratorRequest] = [:]
        for (slot, data) in records.enumerated() {
            if let request = try restoredTGeneratorRequest(from: data, index: Int32(slot)) {
                requests[Int32(slot)] = request
            }
        }
        return requests
    }

    static func supportsPlainFilterRequests(_ requests: [String]) -> Bool {
        !requests.isEmpty && requests.count <= 64 && Set(requests.map { $0.lowercased() }).count == requests.count
            && requests.allSatisfy { value in
                !value.isEmpty && value.lowercased() != "mode" && value.utf8.count <= 8192
                    && value.unicodeScalars.allSatisfy { (0x20...0x7e).contains($0.value) } && !value.contains(",")
                    && !value.contains(":") && !value.contains("\\")
            }
    }

    static func unsupportedFilterShapeReasons(_ requests: [String]) -> [String] {
        var reasons: [String] = []
        for (index, value) in requests.enumerated() {
            let prefix = "g2_filter_\(index)"
            if value.isEmpty { reasons.append("\(prefix)_empty") }
            if !value.utf8.allSatisfy({ $0 < 0x80 }) { reasons.append("\(prefix)_non_ascii") }
            if value.contains(",") { reasons.append("\(prefix)_contains_comma_parameters") }
            if value.contains(":") { reasons.append("\(prefix)_contains_colon_parameters") }
            if value.contains("\\") { reasons.append("\(prefix)_contains_group_separator") }
            if value.lowercased() == "mode" { reasons.append("\(prefix)_mode_clock_unmapped") }
        }
        if requests.count > 64 { reasons.append("g2_filter_count_over_limit") }
        if Set(requests.map { $0.lowercased() }).count != requests.count {
            reasons.append("g2_filter_names_duplicate")
        }
        return reasons.isEmpty ? ["g2_filter_shape_outside_profile"] : reasons
    }

    static func makeRecord(
        flags: [UInt8], wordsAt04: [Int32], wordsAt24: [Int32],
        byteAt1F: UInt8, wordAt20: Int32
    ) -> Data {
        var output = Data()
        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        append(Int32(3), to: &output)
        output.append(contentsOf: flags)
        for value in wordsAt04 { append(value, to: &output) }
        for value in wordsAt24 { append(value, to: &output) }
        output.append(byteAt1F)
        append(wordAt20, to: &output)
        return output
    }
}
