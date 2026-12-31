import Foundation
import AVFoundation
import SwiftUI
import MangekyouCore
import MangekyouMedia

extension PlayerWindow {
    private func thirdTitleInput(_ frame: PlayerState, label: String) throws -> PlayerSession.Input {
        guard let button = frame.titleButtonLabels.first(where: { $0.value == label }),
              let index = frame.titleButtons[button.key],
              let view = frame.layers.first(where: { $0.id == button.key }),
              !view.bounds.isEmpty && view.bounds.intersects(CGRect(x: 0, y: 0, width: 1280, height: 720)) else {
            throw ResourceError.rejected("third_menu_label_unavailable")
        }
        return .canvasClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY), titleButton: index)
    }

    private func checkThirdMusic(_ frame: PlayerState) throws -> PlayerSession.Input? {
        let bars = frame.soundmodeBarControls
        guard let seek = bars.first(where: { $0.callbackName == "@@!seek" }),
              let volume = bars.first(where: { $0.callbackName == "@@!volume" }),
              volume.maximum == 100, !volume.locked,
              [seek, volume].allSatisfy({ bar in frame.layers.contains { $0.id == bar.handle } }) else {
            throw ResourceError.rejected("third_music_controls_missing_\(bars.count)")
        }
        func click(_ name: String, _ index: Int32) throws -> PlayerSession.Input {
            guard let button = frame.stopCallbackButtons.first(where: {
                $0.value.array == name && $0.value.index == index
            }), let view = frame.layers.first(where: { $0.id == button.key }), view.opacity > 0,
                CGRect(x: 0, y: 0, width: 1280, height: 720).contains(CGPoint(x: view.bounds.midX, y: view.bounds.midY))
            else { throw ResourceError.rejected("third_music_button_\(name)_\(index)") }
            return .scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY), array: name, index: index)
        }
        defer { thirdMusicStage += 1 }
        if thirdMusicStage == 0 {
            guard seek.locked else { throw ResourceError.rejected("third_music_initial_seek") }
            thirdMusicVolume = volume.value
            return try click("soundbutton", 0)
        }
        guard let (channel, _) = channelTypes.first(where: { $0.value == 5 }),
              let player = audio[channel], player.isPlaying, player.volume == 0,
              let source = audioSources[channel], let original = thirdMusicVolume, !seek.locked,
              seek.maximum > 5000 else { throw ResourceError.rejected("third_music_playback_\(thirdMusicStage)") }
        let position = try sampledStreamPosition(player).milliseconds
        let level = busLevels[5] ?? -1
        let event = "third_music_test=\(thirdMusicStage) source=\(source.rangeSHA256) position=\(position) seek=\(seek.value) duration=\(seek.maximum) level=\(level) slider=\(volume.value)\n"
        FileHandle.standardError.write(Data(event.utf8))
        switch thirdMusicStage {
        case 1:
            thirdMusicFirst = source.rangeSHA256
            return .scriptBarValueChange(handle: volume.handle, value: original == 50 ? 40 : 50)
        case 2:
            guard volume.value != original else { throw ResourceError.rejected("third_music_volume_unchanged") }
            return .scriptBarValueChange(handle: volume.handle, value: original)
        case 3:
            guard volume.value == original else { throw ResourceError.rejected("third_music_volume_restore") }
            return .scriptBarValueChange(handle: seek.handle, value: seek.maximum / 2)
        case 4...7:
            let bounds = PlayerBarLayout(seek).hitRect
            return .thirdMusicClock(x: Int32(bounds.midX), y: Int32(bounds.midY))
        case 8:
            guard abs(Int64(position) - Int64(seek.maximum / 2)) < 4000,
                  abs(Int64(seek.value) - Int64(position)) < 1800 else {
                throw ResourceError.rejected("third_music_playhead_difference")
            }
            return try click("controlbutton", 2)
        case 9:
            guard source.rangeSHA256 != thirdMusicFirst else { throw ResourceError.rejected("third_music_next") }
            return try click("controlbutton", 0)
        case 10:
            guard source.rangeSHA256 == thirdMusicFirst else { throw ResourceError.rejected("third_music_previous") }
            return nil
        default: throw ResourceError.rejected("third_music_navigation_limit")
        }
    }

    func checkExtraInput(_ frame: PlayerState, mode: String, label: String) throws -> PlayerSession.Input? {
        if mode == "sound", thirdTestStage == 2, let input = try checkThirdMusic(frame) { return input }
        if mode != "sound", thirdTestStage == 2 {
            let pages = frame.stopCallbackButtons.filter { $0.value.array == "pagebutton" }
            let count = mode == "album" ? 3 : 2
            let expected = thirdExtraPage % count
            guard pages.count == count, let current = pages.first(where: { $0.value.index == Int32(expected) }),
                  frame.checkedLoadPageButtons.contains(current.key) else {
                throw ResourceError.rejected("third_extra_page_\(expected)_available_\(pages.count)")
            }
            FileHandle.standardError.write(Data("third_page=\(mode) index=\(expected) buttons=\(pages.count)\n".utf8))
            if thirdExtraPage < count {
                let index = Int32((thirdExtraPage+1) % count)
                guard let key = pages.first(where: { $0.value.index == index })?.key,
                      let view = frame.layers.first(where: { $0.id == key && $0.opacity > 0 }) else {
                    throw ResourceError.rejected("third_extra_page_not_visible")
                }
                thirdExtraPage += 1
                return .scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY),
                                          array: "pagebutton", index: index)
            }
        }
        defer { thirdTestStage += 1 }
        guard thirdTestStage <= 4 else { throw ResourceError.rejected("third_extra_navigation_limit") }
        switch thirdTestStage {
        case 0: return try thirdTitleInput(frame, label: "相册")
        case 1:
            guard Set(frame.titleButtonLabels.values).isSuperset(of: Set(ThirdDesktop.extraChecks.values)) else {
                throw ResourceError.rejected("third_extra_modes_missing")
            }
            return try thirdTitleInput(frame, label: label)
        case 2:
            guard let location = frame.status.currentLocation,
                  location.sourceFile.lowercased().contains("/\(mode)mode/"),
                  let back = frame.stopCallbackButtons.first(where: { $0.value.array.lowercased() == "button" && $0.value.index == 0 }),
                  let view = frame.layers.first(where: { $0.id == back.key }),
                  view.containsInteractivePoint(CGPoint(x: 1210, y: 695)) else {
                throw ResourceError.rejected("third_extra_return_unavailable")
            }
            let visible = NSApp.windows.contains { $0.isVisible && $0.frame.width > 500 }
            let event = "third_extra=\(mode) layers=\(frame.layers.count) buttons=\(frame.stopCallbackButtons.count) visible=\(visible)\n"
            FileHandle.standardError.write(Data(event.utf8))
            return .scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY),
                                      array: back.value.array, index: back.value.index)
        case 3 where !frame.canStartFromTitle:
            return try thirdTitleInput(frame, label: "返回")
        default:
            guard frame.canStartFromTitle else { throw ResourceError.rejected("third_extra_return_failed") }
            FileHandle.standardError.write(Data("third_extra_returned=1\n".utf8))
            thirdCheckFinishing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
            return nil
        }
    }

    func checkThirdConfiguration(_ frame: PlayerState, session: PlayerSession) async throws {
        thirdCheckFinishing = true
        let bars = frame.soundmodeBarControls
        FileHandle.standardError.write(Data("third_config_bars=\(bars.count)\n".utf8))
        try await Task.sleep(for: .milliseconds(550))
        ThirdDesktop.inspectWindow("config")
        let originalMusic = frame.buses.levels[0]
        guard bars.count == 9, Set(bars.map(\.callbackName)).count == 9 else {
            throw ResourceError.rejected("third_config_slider_missing")
        }
        for control in bars {
            let layout = PlayerBarLayout(control)
            guard !control.locked, control.maximum == 20, control.knob != nil else {
                throw ResourceError.rejected("third_config_slider_profile")
            }
            for value in 0...control.maximum {
                let x = CGFloat(layout.knob(at: value).x + 16) - layout.hitRect.minX
                guard layout.value(at: x / layout.hitRect.width) == value else {
                    throw ResourceError.rejected("third_config_slider_geometry")
                }
            }
            let temporary = control.value == 0 ? 1 : control.value - 1
            for value in [temporary, control.value] {
                try await drive(session, input: .scriptBarValueChange(handle: control.handle, value: value))
                guard let current = state, current.isSystemLoadFrame,
                      current.soundmodeBarControls.first(where: { $0.handle == control.handle })?.value == value else {
                    throw ResourceError.rejected("third_config_slider_mismatch")
                }
                if control.callbackName == "@@!bgmvolume" {
                    let changed = current.buses.levels[0] ?? -1
                    let record = "third_music_slider=\(value) initial=\(originalMusic ?? -1) script=\(changed) host=\(busLevels[0] ?? -1)\n"
                    FileHandle.standardError.write(Data(record.utf8))
                }
                if control.callbackName == "@@!windowalpha" {
                    let alpha = UInt8(value * 255 / control.maximum)
                    let matches = current.layers.filter { layer in
                        guard let textures = layer.dialogueFrameTextures, textures.count == 3,
                              layer.messageSurfaceOrigin != nil else { return false }
                        return textures[0].alpha == 255 && textures[1].alpha == alpha && textures[2].alpha == 255
                    }
                    guard matches.count == 2 else { throw ResourceError.rejected("third_config_preview_alpha") }
                    FileHandle.standardError.write(Data("third_config_preview=\(alpha) surfaces=\(matches.count)\n".utf8))
                }
            }
            FileHandle.standardError.write(Data("third_config_checked=\(control.callbackName) positions=21 restored=\(control.value)\n".utf8))
        }
        guard state?.soundmodeBarControls.map(\.value) == bars.map(\.value) else {
            throw ResourceError.rejected("third_config_slider_restore_mismatch")
        }
        FileHandle.standardError.write(Data("third_config_slider_restored=1\n".utf8))
        // The original Return button is centered in the lower right. Match
        // a rendered and interactable script control before sending a click.
        let point = CGPoint(x: 1210, y: 695)
        guard let current = state, let layer = current.layers.last(where: {
            current.stopCallbackButtons[$0.id] != nil && $0.containsInteractivePoint(point)
        }), let target = current.stopCallbackButtons[layer.id] else {
            throw ResourceError.rejected("third_config_return_missing")
        }
        try await drive(session, input: .scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                                          array: target.array, index: target.index))
        guard let title = state, !title.isSystemLoadFrame, title.canStartFromTitle else {
            throw ResourceError.rejected("third_config_return_failed")
        }
        FileHandle.standardError.write(Data("third_config_returned=1\n".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }
}
