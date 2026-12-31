import Foundation

extension SaveLegacyVariableArrays.GlobalObjectWriter {
    func validate(_ output: Data, savedGlobalKeys: Set<Data>, deletedRecordCount: Int,
                  allowUnsupportedNewObjectsForResearchProbe: Bool = false) throws {
        let checked = try SaveLegacyVariableArrays(state: output, at: arrays.globalSectionOffset)
        let expectedGlobalKeys = savedGlobalKeys.subtracting(storage.deletedGlobalBindings)
            .union(newImageBindings.map(\.key))
            .union(newTextBindings.map(\.key))
            .union(newMessageBindings.map(\.key))
            .union(newButtonBindings.map(\.key))
            .union(newAliasBindings.map(\.key))
        let checkedGlobalKeys = try Set(checked.globals.records.map {
            Data(asciiLower(try $0.name.cp932Text(in: output)).utf8)
        })
        guard checked.globals.records.count == globals.records.count - deletedRecordCount +
              newImageBindings.count + newTextBindings.count + newMessageBindings.count +
              newButtonBindings.count + newAliasBindings.count,
              checkedGlobalKeys == expectedGlobalKeys else {
            throw ResourceError.rejected("legacy_calval_object_write_roundtrip_shape")
        }
        for imageBinding in newImageBindings {
            let expectedDimensions = [Int32(imageBinding.scenes.count), 1, 1, 1]
            guard let record = checked.globals.records.first(where: { record in
                      (try? record.name.cp932Text(in: output)).map { Data(asciiLower($0).utf8) } == imageBinding.key
                  }), record.dimensions == expectedDimensions,
                  (try? record.descriptor.cp932Text(in: output)) == imageBinding.objectType,
                  case .objects(let objects) = record.values,
                  objects.count == imageBinding.scenes.count,
                  zip(objects, imageBinding.scenes.indices).allSatisfy({ object, index in
                      (try? object.name.cp932Text(in: output)) == imageBinding.ownerNames[index] &&
                          ({
                              guard case .scene(let scene)? = object.payload else { return false }
                              let start = scene.fixedRecord.decodedOffset
                              return start >= 0 && scene.nextDecodedOffset <= output.count &&
                                  Data(output[start..<scene.nextDecodedOffset]) == imageBinding.scenes[index] &&
                                  ((try? scene.inlineInputs.first?.cp932Text(in: output)) ?? nil) == imageBinding.resourceNames[index]
                          })()
                  }) else {
                throw ResourceError.rejected("legacy_calval_new_image_roundtrip_mismatch")
            }
        }
        for textBinding in newTextBindings {
            guard let record = checked.globals.records.first(where: { candidate in
                      (try? candidate.name.cp932Text(in: output)).map { Data(asciiLower($0).utf8) } == textBinding.key
                  }), asciiLower(try record.descriptor.cp932Text(in: output)) == textBinding.objectType,
                  case .objects(let objects) = record.values,
                  objects.count == textBinding.ownerNames.count,
                  zip(objects, textBinding.ownerNames.indices).allSatisfy({ object, index in
                      guard let ownerName = try? object.name.cp932Text(in: output),
                            ownerName == textBinding.ownerNames[index],
                            case .textItems(let refs)? = object.payload,
                            let actual = try? refs.map({ try $0.cp932Text(in: output) }) else { return false }
                      return actual == textBinding.items[index]
                  }) else {
                throw ResourceError.rejected("legacy_calval_new_text_object_roundtrip_mismatch")
            }
        }
        for messageBinding in newMessageBindings + rewrittenMessageBindings {
            guard let record = checked.globals.records.first(where: { candidate in
                      (try? candidate.name.cp932Text(in: output)).map { Data(asciiLower($0).utf8) } == messageBinding.key
                  }), record.dimensions == messageBinding.dimensions,
                  (try? record.descriptor.cp932Text(in: output)) == "msg",
                  case .objects(let objects) = record.values,
                  objects.count == messageBinding.payloads.count,
                  zip(objects, messageBinding.payloads.indices).allSatisfy({ object, index in
                      guard (try? object.name.cp932Text(in: output)) == messageBinding.ownerNames[index],
                            case .message(let message)? = object.payload else { return false }
                      return matchesMessagePayload(message, messageBinding.payloads[index], in: output)
                  }) else {
                throw ResourceError.rejected("legacy_calval_message_roundtrip_mismatch")
            }
        }
        for buttonBinding in newButtonBindings + rewrittenButtonBindings {
            guard let record = checked.globals.records.first(where: { candidate in
                      (try? candidate.name.cp932Text(in: output)).map { Data(asciiLower($0).utf8) } == buttonBinding.key
                  }), record.dimensions == buttonBinding.dimensions,
                  (try? record.descriptor.cp932Text(in: output)) == buttonBinding.objectType,
                  case .objects(let objects) = record.values,
                  objects.count == buttonBinding.payloads.count,
                  zip(objects, buttonBinding.payloads.indices).allSatisfy({ object, index in
                      let expected = buttonBinding.payloads[index]
                      guard (try? object.name.cp932Text(in: output)) == buttonBinding.ownerNames[index],
                            case .button(let message, let tailReference)? = object.payload,
                            (try? tailReference.verifiedBytes(in: output)) == expected.tail else {
                          return false
                      }
                      return matchesMessagePayload(message, expected.message, in: output) &&
                          (try? message.scene.layerNameGroups[0].map { try $0.cp932Text(in: output) }) ==
                              expected.soundNames
                  }) else {
                throw ResourceError.rejected("legacy_calval_button_roundtrip_mismatch")
            }
        }
        let expectedAliases = newAliasBindings.map { (key: $0.key, references: $0.references) } + rewrittenSoundAliases
        for (key, references) in expectedAliases {
            guard let record = checked.globals.records.first(where: { candidate in
                      (try? candidate.name.cp932Text(in: output)).map { Data(asciiLower($0).utf8) } == key
                  }), record.rawObjectFlag == 1,
                  asciiLower(try record.descriptor.cp932Text(in: output)) == "obj",
                  case .objects(let objects) = record.values,
                  objects.allSatisfy({ $0.payload == nil }),
                  (try? objects.map({ try $0.name.cp932Text(in: output) })) == references else {
                throw ResourceError.rejected("legacy_calval_alias_roundtrip_mismatch")
            }
        }
        if !unsupportedNewObjects.isEmpty && !allowUnsupportedNewObjectsForResearchProbe {
            let kinds = Dictionary(grouping: unsupportedNewObjects.values, by: { $0 })
                .map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ",")
            let sortedUnsupportedKeys = unsupportedNewObjects.keys.sorted { $0.lexicographicallyPrecedes($1) }
            let hashes = sortedUnsupportedKeys.map(\.sha256Hex).joined(separator: ",")
            let reasonByHash = sortedUnsupportedKeys.map { key in
                "\(key.sha256Hex)=\(unsupportedNewObjects[key] ?? "unknown")"
            }.joined(separator: ",")
            throw ResourceError.rejected(
                "legacy_calval_new_object_bindings_outside_profile:count=\(unsupportedNewObjects.count):" +
                "roundtripped_img=\(newImageBindings.count):roundtripped_text=\(newTextBindings.count):" +
                "roundtripped_msg=\(newMessageBindings.count):" +
                "roundtripped_button=\(newButtonBindings.count):" +
                "roundtripped_alias=\(newAliasBindings.count):" +
                "inferred_array_owner_names=\(inferredArrayOwnerNameHandles.count):" +
                "inferred_extended_image_actions=\(inferredExtendedImageActionHandles.count):" +
                "kinds=\(kinds):reason_by_sha256=\(reasonByHash):sha256=\(hashes)")
        }
    }

    private func matchesMessagePayload(_ stored: SaveLegacyVariableArrays.Message, _ live: MessagePayload, in output: Data) -> Bool {
        let start = stored.scene.fixedRecord.decodedOffset
        return start >= 0 && start <= stored.scene.nextDecodedOffset &&
            stored.scene.nextDecodedOffset <= output.count &&
            Data(output[start..<stored.scene.nextDecodedOffset]) == live.scene &&
            (try? stored.fixedRecord.verifiedBytes(in: output)) == live.fixedRecord &&
            (try? stored.strings.map({ try $0.cp932Text(in: output) })) == live.strings
    }
}
