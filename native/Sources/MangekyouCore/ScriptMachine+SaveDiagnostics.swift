import Foundation

extension ScriptMachine {
    package struct ResearchMessagePrimaryProbe: Encodable {
        let status: EvidenceStatus
        let scope = "isolated_primary_text_and_layout_not_full_message_or_slot"
        let templateSHA256: String
        let messageCount: Int
        let attempted: Int
        let completed: Int
        let failures: Int
        let firstIssue: String?
        let layoutAttempted: Int
        let layoutCompleted: Int
        let layoutSkippedWithoutExplicitKwl: Int
        let layoutBoundsWritten: Int
        let layoutMarginsWritten: Int
        let layoutFailures: Int
        let layoutFirstIssue: String?
        let layoutStatus: EvidenceStatus
    }

    package func probeMessagePrimaryWrites(templateState: Data) throws -> ResearchMessagePrimaryProbe {
        guard liveSaveWait != nil, templateState.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("message_primary_probe_requires_live_wait")
        }
        let reader = try SaveReaderCursor(threadState: templateState)
        let prefix = try SaveStatePrefix(state: templateState, after: reader)
        let calVal = try prefix.locateCalVal(in: templateState)
        let arrays = try SaveVariableArrays.readCalVal(state: templateState, at: calVal)
        guard let recordIndex = arrays.records.firstIndex(where: { record in
            guard asciiLower(record.textFields[1]) == "msg", case .objectText(let elements) = record.values else { return false }
            return elements.contains { $0.messagePayload != nil }
        }), case .objectText(let elements) = arrays.records[recordIndex].values,
              let elementIndex = elements.firstIndex(where: { $0.messagePayload != nil }) else {
            throw ResourceError.rejected("message_primary_probe_template_missing")
        }
        let handles = storage.messages.keys.sorted()
        guard handles.count <= 64 else { throw ResourceError.rejected("message_primary_probe_count_limit") }
        var attempted = 0, completed = 0, firstIssue: String?
        var layoutAttempted = 0, layoutCompleted = 0, layoutFirstIssue: String?
        var layoutBoundsWritten = 0, layoutMarginsWritten = 0
        for handle in handles {
            guard let message = storage.messages[handle] else { continue }
            attempted += 1
            var primaryState: Data?
            do {
                primaryState = try SaveVariableArrays.replacingMessagePrimaryCandidate(in: templateState,
                    decodedOffset: calVal + 16, recordIndex: recordIndex, elementIndex: elementIndex, message: message)
                completed += 1
            } catch {
                if firstIssue == nil { firstIssue = String(describing: error) }
            }
            if message.kinsokuWordLength != nil {
                layoutAttempted += 1
                do {
                    guard let primaryState else { throw ResourceError.rejected("saved_message_layout_primary_write_failed") }
                    _ = try SaveVariableArrays.replacingMessageLayoutCandidate(in: primaryState,
                        decodedOffset: calVal + 16, recordIndex: recordIndex, elementIndex: elementIndex, message: message)
                    layoutCompleted += 1
                    if message.textBounds != nil { layoutBoundsWritten += 1 }
                    if message.textMargins != nil { layoutMarginsWritten += 1 }
                } catch {
                    if layoutFirstIssue == nil { layoutFirstIssue = String(describing: error) }
                }
            }
        }
        return .init(status: attempted == 0 ? .notTested :
                        (attempted == completed && layoutAttempted == layoutCompleted ? .inferred : .unsupported),
                     templateSHA256: templateState.sha256Hex, messageCount: handles.count,
                     attempted: attempted, completed: completed, failures: attempted - completed, firstIssue: firstIssue,
                     layoutAttempted: layoutAttempted, layoutCompleted: layoutCompleted,
                     layoutSkippedWithoutExplicitKwl: handles.count - layoutAttempted,
                     layoutBoundsWritten: layoutBoundsWritten, layoutMarginsWritten: layoutMarginsWritten,
                     layoutFailures: layoutAttempted - layoutCompleted, layoutFirstIssue: layoutFirstIssue,
                     layoutStatus: layoutAttempted == 0 ? .notTested :
                        (layoutAttempted == layoutCompleted ? .inferred : .unsupported))
    }

    package struct ResearchImagePlacementProbe: Encodable {
        let status: EvidenceStatus
        let scope = "isolated_static_placement_and_user_integers_not_full_image_or_slot"
        let templateSHA256: String
        let imageCount: Int
        let attempted: Int
        let completed: Int
        let skipped: Int
        let skipReasons: [String: Int]
        let failures: Int
        let firstIssue: String?
        let userIntegerAttempted: Int
        let userIntegerCompleted: Int
        let userIntegerFirstIssue: String?
    }

    package func probeImagePlacementWrites(templateState: Data) throws -> ResearchImagePlacementProbe {
        guard liveSaveWait != nil, templateState.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("image_placement_probe_requires_live_wait")
        }
        let reader = try SaveReaderCursor(threadState: templateState)
        let prefix = try SaveStatePrefix(state: templateState, after: reader)
        let calVal = try prefix.locateCalVal(in: templateState)
        let arrays = try SaveVariableArrays.readCalVal(state: templateState, at: calVal)
        guard let recordIndex = arrays.records.firstIndex(where: { record in
            guard ["img", "simg"].contains(asciiLower(record.textFields[1])),
                  case .objectText(let elements) = record.values else { return false }
            return elements.contains { $0.imagePayload != nil }
        }), case .objectText(let elements) = arrays.records[recordIndex].values,
              let elementIndex = elements.firstIndex(where: { $0.imagePayload != nil }) else {
            throw ResourceError.rejected("image_placement_probe_template_missing")
        }
        let handles = storage.images.keys.sorted()
        guard handles.count <= 256 else { throw ResourceError.rejected("image_placement_probe_count_limit") }
        var attempted = 0, completed = 0, skipped = 0, firstIssue: String?
        var userIntegerAttempted = 0, userIntegerCompleted = 0, userIntegerFirstIssue: String?
        var skipReasons: [String: Int] = [:]
        for handle in handles {
            guard let image = storage.images[handle] else { skipped += 1; skipReasons["missing_image", default: 0] += 1; continue }
            userIntegerAttempted += 1
            do {
                let values = storage.buttonUserIntegers[handle] ?? [:]
                _ = try SaveVariableArrays.replacingImageUserIntegersCandidate(in: templateState,
                    decodedOffset: calVal + 16, recordIndex: recordIndex, elementIndex: elementIndex,
                    values: (0..<4).map { values[$0] ?? 0 })
                userIntegerCompleted += 1
            } catch {
                if userIntegerFirstIssue == nil { userIntegerFirstIssue = String(describing: error) }
            }
            guard let p = image.placement, p.count == 3 else { skipped += 1; skipReasons["placement_unavailable", default: 0] += 1; continue }
            guard let transform = image.transform, transform.scale.count == 3 else { skipped += 1; skipReasons["transform_unavailable", default: 0] += 1; continue }
            guard transform.rotation == [0, 0, 0], transform.depth == 0, transform.loop == 0 else {
                skipped += 1; skipReasons["transform_outside_profile", default: 0] += 1; continue
            }
            guard storage.placementTransitions[handle] == nil else { skipped += 1; skipReasons["active_placement_transition", default: 0] += 1; continue }
            attempted += 1
            do {
                _ = try SaveVariableArrays.replacingImagePlacementCandidate(in: templateState,
                    decodedOffset: calVal + 16, recordIndex: recordIndex, elementIndex: elementIndex,
                    placement: SIMD3(p[0], p[1], p[2]),
                    scale: SIMD3(transform.scale[0], transform.scale[1], transform.scale[2]))
                completed += 1
            } catch {
                if firstIssue == nil { firstIssue = String(describing: error) }
            }
        }
        return .init(status: attempted == 0 && userIntegerAttempted == 0 ? .notTested :
                        (attempted == completed && userIntegerAttempted == userIntegerCompleted ? .inferred : .unsupported),
                     templateSHA256: templateState.sha256Hex, imageCount: handles.count,
                     attempted: attempted, completed: completed, skipped: skipped, skipReasons: skipReasons,
                     failures: attempted - completed, firstIssue: firstIssue,
                     userIntegerAttempted: userIntegerAttempted, userIntegerCompleted: userIntegerCompleted,
                     userIntegerFirstIssue: userIntegerFirstIssue)
    }
}
