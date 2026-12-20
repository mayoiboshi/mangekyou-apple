import Foundation

public struct ScriptControlBlock: Sendable {
    let start: Int
    let end: Int
    let family: String
    let markers: [Int]
    let conditionalElse: Int?
    let conditionalShapeSupported: Bool
}

public struct ScriptProgram: Sendable {
    public let document: ScriptDocument
    let sources: [Data: ScriptSource]
    let includesExpanded: Bool
    let labels: [Data: [Int]]
    let labelProgressAnchors: [Int?]
    let labelHistorySimpleSpans: [Bool]
    let blocks: [Int: ScriptControlBlock]
    let startsByEnd: [Int: Int]
    let startsByMarker: [Int: Int]
    let ancestors: [[Int]]
    let traceCommands: [Data: (safe: String?, sha256: String)]

    public init(_ document: ScriptDocument) throws {
        try self.init(document,sources: [:],includesExpanded: false)
    }
    init(_ originalDocument: ScriptDocument, sources: [Data: ScriptSource], includesExpanded: Bool) throws {
        var allSources = sources
        allSources[Data(originalDocument.source.relativePath.utf8)] = originalDocument.source
        let document = try Self.individualEmptyLines(originalDocument, sources: allSources)
        self.document = document
        self.sources = allSources; self.includesExpanded = includesExpanded
        var labels: [Data: [Int]] = [:], stack: [(start: Int, family: String, markers: [Int])] = []
        var blocks: [Int: ScriptControlBlock] = [:], ends: [Int: Int] = [:], markers: [Int: Int] = [:], ancestors: [[Int]] = []
        var traceCommands: [Data: (safe: String?, sha256: String)] = [:]
        for (i,record) in document.records.enumerated() {
            if let raw = record.command {
                let key = Data(raw.utf8)
                if traceCommands[key] == nil {
                    let safe = raw.range(of: #"^[A-Za-z?][A-Za-z_0-9?]{0,15}$"#, options: .regularExpression) == nil ? nil : raw
                    traceCommands[key] = (safe, key.sha256Hex)
                }
            }
            ancestors.append(stack.map(\.start))
            if record.kind == .label, let name = record.identifier { labels[Data(asciiLower(name).utf8),default: []].append(i) }
            guard record.kind == .command, let command = record.command else { continue }
            let token = asciiLower(command)
            if ["if","for","case"].contains(token) {
                stack.append((i,token,[]))
                guard stack.count <= 64 else { throw ResourceError.rejected("control_nesting_limit") }
            } else if token == "end" {
                guard let block = stack.popLast() else { throw ResourceError.rejected("unmatched_control_end_at_byte_\(record.location.byteOffset)") }
                var conditionalElse: Int?
                var conditionalShapeSupported = false
                if block.family == "if" {
                    let thenMarkers = block.markers.filter { asciiLower(document.records[$0].command ?? "") == "then" }
                    let elseMarkers = block.markers.filter { asciiLower(document.records[$0].command ?? "") == "else" }
                    let significant = ((block.start + 1)..<i).first {
                        ![ScriptRecordKind.bom, .layout, .empty].contains(document.records[$0].kind)
                    }
                    conditionalElse = elseMarkers.first
                    conditionalShapeSupported = thenMarkers.count <= 1 &&
                        (thenMarkers.isEmpty || significant == thenMarkers.first) && elseMarkers.count <= 1 &&
                        block.markers.count == thenMarkers.count + elseMarkers.count &&
                        block.markers.allSatisfy { document.records[$0].fields.isEmpty }
                }
                blocks[block.start] = ScriptControlBlock(start: block.start, end: i, family: block.family,
                    markers: block.markers, conditionalElse: conditionalElse,
                    conditionalShapeSupported: conditionalShapeSupported)
                ends[i] = block.start
            } else if ["brk", "cnt"].contains(token), let loop = stack.lastIndex(where: { $0.family == "for" }) {
                stack[loop].markers.append(i); markers[i] = stack[loop].start
            } else if ["then","else","of","ans","brk","cnt"].contains(token) {
                guard !stack.isEmpty else { throw ResourceError.rejected("unmatched_control_marker_at_byte_\(record.location.byteOffset)") }
                stack[stack.count-1].markers.append(i); markers[i] = stack.last!.start
            }
        }
        guard stack.isEmpty else { throw ResourceError.rejected("unterminated_control_block") }
        var progressAnchors: [Int?] = []
        var simpleSpans: [Bool] = []
        var currentAnchor: Int?
        var segmentHasInclude = false
        var segmentHasForeign = false
        for (index, record) in document.records.enumerated() {
            if record.kind == .label {
                currentAnchor = index
                segmentHasInclude = false
                segmentHasForeign = false
            } else if record.kind == .include {
                segmentHasInclude = true
            }
            progressAnchors.append(currentAnchor)
            if let anchor = currentAnchor {
                if record.location.sourceFile != document.records[anchor].location.sourceFile ||
                    record.location.sourceSHA256 != document.records[anchor].location.sourceSHA256 {
                    segmentHasForeign = true
                }
                simpleSpans.append(!segmentHasInclude && !segmentHasForeign)
            } else { simpleSpans.append(false) }
        }
        labelProgressAnchors = progressAnchors
        labelHistorySimpleSpans = simpleSpans
        self.traceCommands = traceCommands
        self.labels = labels; self.blocks = blocks; startsByEnd = ends; startsByMarker = markers; self.ancestors = ancestors
    }

    /// Lexical reports may group adjacent blank lines, but the reader advances
    /// one physical line at a time. Keep each execution record byte-pinned.
    private static func individualEmptyLines(_ document: ScriptDocument,
                                             sources: [Data: ScriptSource]) throws -> ScriptDocument {
        guard document.records.contains(where: { $0.kind == .empty && $0.lineCount > 1 }) else { return document }
        var records: [ScriptRecord] = []
        records.reserveCapacity(document.records.count)
        let clock = ContinuousClock(), started = ContinuousClock.now
        for record in document.records {
            guard !Task.isCancelled, clock.now - started < .seconds(15) else {
                throw ResourceError.rejected("script_empty_line_expansion_time_or_cancel_limit")
            }
            guard record.kind == .empty, record.lineCount > 1 else {
                records.append(record)
                continue
            }
            guard let source = sources[Data(record.location.sourceFile.utf8)],
                  source.sha256 == record.location.sourceSHA256 else {
                throw ResourceError.rejected("script_empty_line_source_unavailable")
            }
            let start = record.location.byteOffset, end = start + record.location.byteLength
            guard start >= 0, end <= source.data.count else {
                throw ResourceError.rejected("script_empty_line_range_outside_source")
            }
            var lo = 0, hi = source.scalars.count
            while lo < hi {
                let middle = lo + (hi - lo) / 2
                if source.scalars[middle].bytes.lowerBound < start { lo = middle + 1 } else { hi = middle }
            }
            var cursor = start, line = record.location.lineNumber, count = 0
            func appendLine(_ endOffset: Int) throws {
                guard cursor < endOffset, records.count < 200_000 else {
                    throw ResourceError.rejected("script_execution_record_limit")
                }
                records.append(ScriptRecord(kind: .empty, command: nil, identifier: nil, fields: [],
                    location: source.location(cursor..<endOffset, line: line), lineCount: 1))
                cursor = endOffset; line += 1; count += 1
            }
            while lo < source.scalars.count, source.scalars[lo].bytes.lowerBound < end {
                let scalar = source.scalars[lo]
                guard scalar.bytes.upperBound <= end else {
                    throw ResourceError.rejected("script_empty_line_scalar_boundary")
                }
                if scalar.value.value == 10 { try appendLine(scalar.bytes.upperBound) }
                lo += 1
            }
            if cursor < end { try appendLine(end) }
            guard cursor == end, count == record.lineCount else {
                throw ResourceError.rejected("script_empty_line_count_mismatch")
            }
        }
        guard records.count <= 200_000 else { throw ResourceError.rejected("script_execution_record_limit") }
        return ScriptDocument(expandedSource: document.source, records: records)
    }

    func label(_ raw: String) throws -> Int {
        guard raw.hasPrefix("@@"), !raw.hasPrefix("@@@"), raw.count > 2 else { throw ResourceError.rejected("dynamic_or_nonliteral_target") }
        let matches = labels[Data(asciiLower(String(raw.dropFirst(2))).utf8)] ?? []
        guard matches.count == 1 else { throw ResourceError.rejected(matches.isEmpty ? "unresolved_same_file_target" : "ambiguous_same_file_target") }
        return matches[0]
    }

    // The reader replaces each include directive with the lines of its child.
    // Accept sibling includes in a single label span when their source records
    // are ordered and no included label or nested directive changes the anchor.
    func candidateLabelRelativeLine(anchor: Int, position: Int) -> Int? {
        let records = document.records
        guard records.indices.contains(anchor), records.indices.contains(position), anchor <= position else { return nil }
        let base = records[anchor].location
        let location = records[position].location
        if labelProgressAnchors[position] == anchor && labelHistorySimpleSpans[position] {
            let relative = location.lineNumber - base.lineNumber
            return relative >= 0 ? relative : nil
        }
        guard includesExpanded, labelProgressAnchors[position] == anchor else { return nil }

        func sameSource(_ lhs: ScriptLocation, _ rhs: ScriptLocation) -> Bool {
            lhs.sourceSHA256 == rhs.sourceSHA256 && lhs.sourceFile.utf8.elementsEqual(rhs.sourceFile.utf8)
        }
        var includeLine: Int?
        var lastChildLine: ScriptLocation?
        var replacementDelta = 0
        for record in records[anchor...position] where record.kind != .layout && record.kind != .bom {
            let line = record.location
            if sameSource(line, base) {
                guard line.lineNumber >= base.lineNumber else { return nil }
                if let opening = includeLine {
                    guard line.lineNumber > opening else { return nil }
                    replacementDelta += (lastChildLine?.lineNumber ?? 0) - 1
                    includeLine = nil
                    lastChildLine = nil
                }
                if record.kind == .include { includeLine = line.lineNumber }
            } else {
                guard includeLine != nil, record.kind != .include, record.kind != .label else { return nil }
                if let previous = lastChildLine {
                    guard sameSource(line, previous),
                          (previous.lineNumber...previous.lineNumber + 1).contains(line.lineNumber) else { return nil }
                } else {
                    guard line.lineNumber == 1 else { return nil }
                }
                lastChildLine = line
            }
        }
        let relative: Int
        if sameSource(location, base) {
            if let opening = includeLine {
                guard location.lineNumber > opening else { return nil }
                replacementDelta += (lastChildLine?.lineNumber ?? 0) - 1
            }
            relative = location.lineNumber - base.lineNumber + replacementDelta
        } else {
            guard let opening = includeLine, let lastChildLine, sameSource(location, lastChildLine),
                  location.lineNumber == lastChildLine.lineNumber else { return nil }
            relative = opening - base.lineNumber + replacementDelta + location.lineNumber - 1
        }
        return relative >= 0 ? relative : nil
    }
}
