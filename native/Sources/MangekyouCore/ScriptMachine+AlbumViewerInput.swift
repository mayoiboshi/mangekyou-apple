import Foundation

extension ScriptMachine {
    /// Only the pinned album viewer's stop callback accepts these host key events.
    /// The script consumes the key and chooses its own destination.
    package mutating func dispatchAlbumViewerKey(_ key: Int32) throws {
        if key == 0x1001b, isFirstAlbumViewer {
            try dispatchStopCallback()
            pendingLoadEscape = true
            return
        }
        let sha = "bd2f6bd7af440ce72de0a34f11f1b6495279ca138dd1a246aa58f52e2bb84ad8"
        guard [0x1001b, 0x400f0, 0x400f1].contains(key), pendingAlbumViewerKey == nil,
              let site = playbackStatus.currentLocation, let callback = researchStopCallbackLocation,
              callback.sourceSHA256 == site.sourceSHA256,
              (site.sourceSHA256 == sha && site.lineNumber == 199 && callback.lineNumber == 285) ||
                (storage.isTitle02 && site.sourceSHA256 == SecondTitleProfile.viewerSHA &&
                    site.lineNumber == 183 && callback.lineNumber == 269) else {
            throw ResourceError.rejected("album_viewer_key_outside_profile")
        }
        try dispatchStopCallback()
        pendingAlbumViewerKey = key
    }

    package var isFirstAlbumViewer: Bool {
        guard usesFirstTitleWindow, phase == .waitingForEvent,
              let callback = researchStopCallbackLocation else { return false }
        return callback.sourceSHA256 == Self.firstAlbumPage && callback.lineNumber == 162
    }

    /// Resolve the callback string from an available, unambiguous button binding.
    package func researchStopButtonTarget(_ handle: UInt64) -> String? {
        guard stopCallbackButtons[handle] != nil else { return nil }
        return stopCallbackTarget(handle).map(asciiLower)
    }
}
