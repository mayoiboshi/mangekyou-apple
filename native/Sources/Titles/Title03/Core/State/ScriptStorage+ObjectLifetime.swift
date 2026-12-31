import Foundation

extension ScriptStorage {
    mutating func deleteGlobalBinding(_ name: String) throws {
        let key = Data(asciiLower(name).utf8)
        // 0x69f03a returns without deleting when lookup finds no binding.
        if lookupCategory(name) == 0 { return }
        if let local = frames.last?.locals[key] {
            let frame = frames.count - 1
            if local.elements.contains(where: { $0.typeName == "object" }) {
                // The native local-frame deletion path (0x69f074) also handles the
                // temporary image allocated by the log jump's load transition.
                guard local.elements.count == 1, !local.explicitArray,
                      case .object(let handle) = local.first, images[handle] != nil,
                      !frames[frame].objectAliases.contains(key),
                      !global.values.contains(where: { $0.elements.contains(.object(handle)) }),
                      !frames.contains(where: { scope in
                          scope.objectParameterNames.values.contains(handle) || scope.objectAliases.contains {
                              scope.locals[$0]?.elements.contains(.object(handle)) == true
                          }
                      }) else {
                    throw ResourceError.rejected("delete_local_object_outside_profile")
                }
                removeOwnedObjects([handle])
            }
            frames[frame].locals.removeValue(forKey: key)
            return
        }
        guard frames.last?.locals[key] == nil, let binding = global[key] else {
            throw ResourceError.rejected("delete_requires_global_binding")
        }
        if globalObjectAliases.remove(key) != nil {
            globalAliasReferences.removeValue(forKey: key)
            legacySingletonGlobalObjectAliasArrayDeclarations.removeValue(forKey: key)
            global.removeValue(forKey: key)
            deletedGlobalBindings.insert(key)
            return
        }
        let handles = binding.elements.compactMap { value -> UInt64? in
            if case .object(let handle) = value { return handle }
            return nil
        }
        guard handles.allSatisfy({ images[$0] != nil || movies[$0] != nil || buttons.contains($0)
            || messages[$0] != nil || timers[$0] != nil || tables[$0] != nil || lists[$0] != nil || bars[$0] != nil }) else {
            throw ResourceError.rejected("delete_object_type_outside_profile")
        }
        global.removeValue(forKey: key)
        legacySingletonGlobalObjectAliasArrayDeclarations.removeValue(forKey: key)
        deletedGlobalBindings.insert(key)
        removeOwnedObjects(Set(handles))
    }

    mutating func removeOwnedObjects(_ removed: Set<UInt64>) {
        for handle in removed {
            legacyObjectInstanceNamesByHandle.removeValue(forKey: handle)
            legacyUnresolvedInstanceBasesByHandle.removeValue(forKey: handle)
            legacyArrayOwnerNameCandidatesByHandle.removeValue(forKey: handle)
            placementTransitions.removeValue(forKey: handle)
            images.removeValue(forKey: handle)
            bars.removeValue(forKey: handle)
            visualObjectTypes.removeValue(forKey: handle)
            savedObjectBaseWords.removeValue(forKey: handle)
            visualAnchorNames.removeValue(forKey: handle)
            movies.removeValue(forKey: handle)
            messages.removeValue(forKey: handle)
            timers.removeValue(forKey: handle)
            tables.removeValue(forKey: handle)
            lists.removeValue(forKey: handle)
            buttons.remove(handle)
            enabledButtons.remove(handle)
            buttonDrawGates.removeValue(forKey: handle)
            buttonLegacyClickCountdowns.removeValue(forKey: handle)
            buttonLegacyTailUnknown.remove(handle)
            buttonResources.removeValue(forKey: handle)
            buttonResourceNameSources.removeValue(forKey: handle)
            buttonResourceMemberCounts.removeValue(forKey: handle)
            buttonHasExtendedContainerMetadata.remove(handle)
            buttonSelectedMembers.removeValue(forKey: handle)
            buttonMotionStartTicks.removeValue(forKey: handle)
            buttonLayerAuxiliaryFlags.removeValue(forKey: handle)
            buttonSavedLayerTimeSnapshots.removeValue(forKey: handle)
            buttonActionSelectionUnknown.remove(handle)
            buttonImages.removeValue(forKey: handle)
            buttonImageNames.removeValue(forKey: handle)
            buttonSounds.removeValue(forKey: handle)
            buttonSoundNames.removeValue(forKey: handle)
            buttonSoundNameSources.removeValue(forKey: handle)
            buttonLegacySerializedSoundNames.removeValue(forKey: handle)
            buttonMotion.removeValue(forKey: handle)
            buttonPlacement.removeValue(forKey: handle)
            buttonSP.removeValue(forKey: handle)
            savedButtonPlacementScale.removeValue(forKey: handle)
            buttonUserIntegers.removeValue(forKey: handle)
            buttonText.removeValue(forKey: handle)
            drawableRectangles.removeValue(forKey: handle)
            buttonExtendedScalarValues.removeValue(forKey: handle)
            buttonTextBounds.removeValue(forKey: handle)
            unknownSavedButtonText.remove(handle)
            savedButtonTextOpaque.removeValue(forKey: handle)
            dirtySavedButtonText.remove(handle)
            buttonCheckVisual.removeValue(forKey: handle)
            buttonMI.remove(handle)
            buttonTabOrder.removeValue(forKey: handle)
            buttonInputMasks.removeValue(forKey: handle)
            buttonOutputMasks.removeValue(forKey: handle)
            buttonLocks.removeValue(forKey: handle)
            unknownSavedButtonLocks.remove(handle)
            unknownSavedButtonChecks.remove(handle)
            buttonVolumeType.removeValue(forKey: handle)
            buttonResourceNames.removeValue(forKey: handle)
            buttonLegacySerializedResourceNames.removeValue(forKey: handle)
            buttonUserStrings.removeValue(forKey: handle)
            buttonScriptTargets.removeValue(forKey: handle)
        }
        for index in frames.indices {
            frames[index].tableScope.removeAll { removed.contains($0) }
        }
    }
}
