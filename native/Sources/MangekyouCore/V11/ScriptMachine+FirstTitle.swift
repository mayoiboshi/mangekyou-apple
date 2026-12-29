import Foundation

extension ScriptMachine {
    /// The five controls of the first title use different indices. Bind the
    /// layout to the startup identity and keep per-button target checks.
    package var usesFirstTitleWindow: Bool {
        repository?.catalog.reference(forPhysical: "data0.pack/startup.s")?.sourceSHA256 ==
            "754a343bd5dd17442d38ad8d5ad358af026eceb87d0d8205e825834edfa55c7c"
    }

    package static let firstConfigurationFontPreview =
        "427c9c751aca19b3d1ff8cf3094b906fc2ac08518dd93b5db46b805a964cbbbc"
    package static let firstConfigurationOpacityPreview =
        "13d6339cce23637a3ede2a590102125a0ed53de6022b6ab495451d5468d771a9"

    var windowAutoIndex: Int32 { usesFirstTitleWindow ? 1 : 2 }
    var windowSkipIndex: Int32 { usesFirstTitleWindow ? 2 : 3 }
    var windowLoadIndex: Int32 { usesFirstTitleWindow ? 3 : 5 }
    var windowConfigurationIndex: Int32 { usesFirstTitleWindow ? 0 : 8 }
    var windowCallbackModule: String {
        usesFirstTitleWindow ? "library/avg/avgsystem_custom.s" : "avg/avgsystem_custom.s"
    }

    /// The first title enables the background and petal objects without
    /// issuing a placement command. Only supply the origin for those assets
    /// in the presentation copy. Save and replay state must not change.
    package var firstTitleDisplayLayers: [StaticImageLayer] {
        var presentation = self
        for (id, image) in storage.images where image.isDrawable && image.placement == nil {
            guard let source = image.resource else { continue }
            switch source.sourceSHA256 {
            case "d5db74a6f5fdbc0915e07159886373c55cff1e1a562748425c991bf8fbdf74c3",
                 "8816cf7e089371f20b6d7fb93d276d060d038009f1428f4c1d952c951622a5a2",
                 "66f34f1ab097713c8c5a7502690da4e35048d7c387260cdcec55650ba3f7573c":
                presentation.storage.images[id]?.placement = [0, 0, 0]
            default: continue
            }
        }
        return presentation.staticImageLayers
    }
}
