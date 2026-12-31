import Foundation
import MangekyouCore
import MangekyouMedia

/// The local player uses the same story selection and V11 save contract as
/// the verified host. Its supplementary directory holds menu art and the
/// verified settings preview sound.
struct FifthTitle: Sendable {
    static let displayName = "美少女万華鏡―理と迷宮の少女―"
    static let profileID = "mangekyou.title05.v11"
    static let testSound = "data7.pack/script/config/soundtest.ogg"
    static let testSoundSHA = "e2b894389ffa44c1acc6a0ea17299a4eb20b48c5d73916e6d57c08e53fbee183"
    static let executable = "美少女万華鏡.exe"
    static let decoderSHA = "7283bdb248f1665e216d483667405b916a0eb67e798198d3b8b9c3920f364f24"
    let supplemental: SafeDirectory?
    private let index: ScriptModuleCatalog

    init(replay: SafeDirectory, game: SafeDirectory, catalog: Data, summary: Data, recipe: Data,
         decoder: URL, index: inout ScriptModuleCatalog, assets: SafeDirectory,
         simplifiedChinese: Bool) throws {
        try FifthMediaTools.verify(decoder)
        guard catalog.sha256Hex == "41f814feca927968db6394e5aeeee5031213e9501a594af92df4816451d68432",
              summary.sha256Hex == "13ff8e6886aeab1da60b84c07da3d7a266045b6809952eeae5bb6d95d56e8900",
              recipe.sha256Hex == "d506099e1779a6f348f55be8c8387e25aae4cbfd599c25c04ac8b1ec921d9f3b",
              try SaveEnvelope.slotHeaderProfile(from: game, executable: Self.executable).version == 11,
              try game.read(Self.executable, limit: 16 * 1024 * 1024).sha256Hex ==
                "769b434e98c99ae559a143014fdfad84a1a0a51c9f6e9c54e6945beaace4fa10"
        else { throw ResourceError.rejected("fifth_title_profile_mismatch") }
        if simplifiedChinese {
            try Self.selectChineseStory(in: &index, assets: assets)
        }
        supplemental = try SafeDirectory(replay.root.appendingPathComponent("additional", isDirectory: true))
        self.index = index
    }

    init(directGame game: SafeDirectory, index: ScriptModuleCatalog) throws {
        guard try SaveEnvelope.slotHeaderProfile(from: game, executable: Self.executable).version == 11 else {
            throw ResourceError.rejected("fifth_title_profile_mismatch")
        }
        supplemental = nil
        self.index = index
    }

    // Only change the paired main-story modules in this pinned V11 catalogue.
    // Preserve the dispatcher, menu, media and original route selections.
    private static func selectChineseStory(in index: inout ScriptModuleCatalog, assets: SafeDirectory) throws {
        let originals = index.entries.filter {
            $0.sourceFile.hasPrefix("data8.pack/scenario/本編/") && $0.sourceFile.hasSuffix(".s")
        }
        guard originals.count == 61, FifthRoute.selected == nil else {
            throw ResourceError.rejected("fifth_chinese_story_profile")
        }
        var selected = index
        for original in originals {
            try Task.checkCancellation()
            let path = original.logicalPath
            guard try index.resolve(path) == original,
                  let translation = index.reference(forPhysical: "data9.pack/" + path),
                  translation.logicalPath == path,
                  let bytes = try? assets.read(translation.sourceFile, limit: 4 * 1024 * 1024),
                  bytes.sha256Hex == translation.sourceSHA256 else {
                throw ResourceError.rejected("fifth_chinese_story_unavailable")
            }
            try selected.select(sourceFile: translation.sourceFile)
        }
        index = selected
    }

    /// K20 changes its window namespace to avg2. The selected resources
    /// retain their own paths in the catalog, saves and byte verification.
    /// Use the same display recipe only for equal full-container digests.
    func displayRecipePath(_ asset: ScriptLocation) -> String {
        let original = asset.sourceFile
        guard original.contains("/avg2/"), original.hasSuffix(".b"),
              asset.byteOffset == 0, asset.rangeSHA256 == asset.sourceSHA256,
              index.reference(forPhysical:original)?.sourceSHA256 == asset.sourceSHA256 else { return original }
        let first = original.replacingOccurrences(of:"/avg2/",with:"/avg/")
        guard index.reference(forPhysical:first)?.sourceSHA256 == asset.sourceSHA256 else { return original }
        return first
    }

    func additional(_ name: String, sha256: String) throws -> Data {
        let preview = name == Self.testSound && sha256 == Self.testSoundSHA
        guard preview || name.hasSuffix(".png") || name.hasSuffix(".b") else {
            throw ResourceError.missingLocalResource(relativePath: name, expectedSHA256: sha256)
        }
        guard let supplemental else {
            throw ResourceError.missingLocalResource(relativePath: name, expectedSHA256: sha256)
        }
        let data = try supplemental.read(name, limit: 2*1024*1024)
        guard data.sha256Hex == sha256 else { throw ResourceError.rejected("fifth_menu_asset_changed") }
        return data
    }

    func configure(_ m: inout ScriptMachine, assets: SafeDirectory) throws {
        m.listNameLocale = Locale(identifier: "ja_JP")
        m.allowLabelHistoryCandidate = true
        m.useFifthTitlePlacementSampling = true
        m.allowResearchVideoImageDimensions = true
        m.allowResearchSkipFrameCandidate = true
        m.allowLabelProgressCandidate = true
        m.allowImageFileLogCandidate = true
        m.allowAudioFileLogCandidate = true
        m.allowLiveSoundFilterHandoff = true
        m.allowLiveSoundFilterChainHandoff = true
        m.enableDeterministicSaveTextureCache()
        try m.supplyInitialPointerSample((x: 640, y: 360))
        m.saveImageResourceIdentityValidator = { ref in
            let data = try self.read(ref, from: assets)
            guard ref.byteOffset == 0, ref.byteLength == data.count,
                  ref.rangeSHA256 == ref.sourceSHA256, data.sha256Hex == ref.sourceSHA256 else {
                throw ResourceError.rejected("saved_inactive_overlay_resource_identity")
            }
        }
        m.saveImageFilterValidator = { ref, descriptor in
            let data = try self.read(ref, from: assets)
            if K07SepiaFilterProfile.matchesRaster(ref), descriptor == K07SepiaFilterProfile.descriptor {
                _ = try ResourceImage.savedK07SepiaRaster(data, source: ref, descriptor: descriptor)
            } else if K18SepiaFilterProfile.height(for: ref) != nil, descriptor == K18SepiaFilterProfile.descriptor {
                _ = try ResourceImage.savedK18SepiaRaster(data, source: ref, descriptor: descriptor)
            } else if K07ChromaFilterProfile.matchesSource(ref), descriptor == K07ChromaFilterProfile.descriptor {
                _ = try ResourceImage.savedK07ChromaRaster(data, source: ref, descriptor: descriptor)
            } else if FifthImageFilters.verticalStops(descriptor) != nil {
                _ = try FifthImageFilters.render(data,source:ref,descriptor:descriptor)
            } else if ImageGradientOverlayCandidate.supports(descriptor) {
                _ = try ResourceImage.savedK05GradientRaster(data, source: ref, descriptor: descriptor)
            } else {
                _ = try ResourceImage.savedBlurRaster(data, source: ref, descriptor: descriptor)
            }
        }
    }

    func read(_ source: ScriptLocation, from assets: SafeDirectory) throws -> Data {
        do { return try assets.read(source.sourceFile, limit: 32*1024*1024) }
        catch ResourceError.system("open_component", ENOENT) {
            return try additional(source.sourceFile, sha256: source.sourceSHA256)
        }
    }
}

extension FifthTitle {
    /// A nil result leaves an unrecognized request to the script host.
    static func menuSoundIsVoice(_ task: ScriptMachine, source: ScriptLocation,
                                 index: Int32, entry: String?) throws -> Bool? {
        switch entry?.lowercased() {
        case "@@!config" where index == 14 && source.sourceSHA256 == FifthTitle.testSoundSHA:
            return false
        case "@@!log" where task.isLinkedLogTask:
            guard task.playbackStatus.currentLocation?.sourceSHA256 ==
                    "c987b389b77b6931152bebd17b5d4ad5c9f43c3bfaa2fee04068a7d024c999b3",
                  try task.value(named: "#VoicePlaySoundChannel").integer == index,
                  task.soundPlaybackRepeatCount == 0, !task.soundPlaybackPreservesPosition,
                  !task.researchSoundPlaybackHasPendingSeek else {
                throw ResourceError.rejected("fifth_log_voice_outside_profile")
            }
            return true
        default: return nil
        }
    }
}
