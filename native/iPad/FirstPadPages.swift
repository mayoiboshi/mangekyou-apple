import Foundation
import MangekyouCore
import MangekyouMedia

extension FirstPadRuntime {
    func frame(interactive: Bool = false, snapshot: Bool = false) throws -> FirstPadFrame {
        let primary = snapshot || menu == nil
        var output = FirstPadFrame()
        output.step = vm.playbackStatus.steps
        output.page = snapshot ? (vm.titleButtons.isEmpty ? .story : .title) : page
        output.confirmation = !snapshot && vm.isWaitingForLoadConfirmation
        output.waitingForTap = interactive && output.page == .story && !output.confirmation && textPresentation == nil
        output.canLog = output.waitingForTap && vm.canDispatchDialogueLogShortcut(keyCode: 0x10009)
        output.chinese = patch != nil
        output.fontName = vm.firstDialogueFont
        if !snapshot {
            lastQuality = vm.takeFirstRenderQuality()
            if let config = vm.displayConfigurationHostRequest {
                if let wide = config.fullScreen { lastWide = wide == 1 }
                output.displayRequest = (config.revision, config.fullScreen)
            }
        }
        output.reducedQuality = lastQuality
        output.wide = lastWide
        let album = output.page == .album || output.page == .viewer
        if output.page != .music { renderer.leaveMusicPage() }
        if primary && vm.canStartFromTitle && titleCheckpoint == nil && !snapshot { titleCheckpoint = vm }
        let input = interactive ? PadInputMap(vm, page: output.page, confirmation: output.confirmation) : nil
        for layer in vm.firstTitleDisplayLayers {
            try Task.checkCancellation()
            if album && !vm.isVisibleInActiveOutputMask(layer.id) { continue }
            if snapshot && layer.priority >= 3000 { continue }
            do {
                guard let image = try render(layer) else { continue }
                if layer.isTheoraResource { output.sceneLoop = sceneLoop }
                output.layers.append(image)
                if let index = vm.loadPageIndex(layer.id), vm.isLoadPageChecked(layer.id) {
                    output.slotPage = Int(index) + 1
                }
                if let control = input?.control(for: image, source: layer, machine: vm) {
                    output.controls.append(control)
                    if control.action == .choice, let index = vm.visibleStoryChoiceButtons[layer.id] ?? vm.storyChoiceButtons[layer.id],
                       let text = vm.storyChoiceText(index) {
                        output.choices.append(.init(index: index, text: text, handle: layer.id,
                                                    style: vm.storyChoiceTextStyle(layer.id)))
                    }
                }
            } catch {
                if error is CancellationError { throw CancellationError() }
                output.failures.append(String(layer.resource.sourceSHA256.prefix(8)) + " " + String(describing: error))
            }
        }
        if primary && !snapshot {
            do {
                let overlay = try transition.layers(machine: vm, recipe: recipe, white: white, raster: raster, resolve: render)
                output.layers += overlay
                output.transitioning = !overlay.isEmpty
            } catch {
                output.failures.append("transition " + String(describing: error))
            }
        }
        do { try appendBars(&output) }
        catch { output.failures.append("menu_bar " + String(describing: error)) }
        if !snapshot, output.sceneLoop == nil, let loop = sceneLoop,
           !vm.theoraObjectSnapshots.contains(where: { $0.id == loop.handle && $0.playing }) {
            sceneLoop = nil
        }
        output.layers.sort { $0.priority < $1.priority }
        let speaker = vm.firstSpeakerOutline
        let body = vm.firstDialogueOutline
        let previewEdge = vm.firstSettingsEdge
        var messages = vm.firstDisplayMessages
        if primary && !snapshot, let projection = textPresentation {
            messages = projection.text.display(over: messages, elapsed: projection.elapsed)
            output.mode = vm.isDialogueAutoActive ? .automatic : .manual
        }
        let raw = messages.filter {
            $0.isVisible && !$0.text.isEmpty && (!album || vm.isVisibleInActiveOutputMask($0.id))
        }
        output.messages = raw.map { layer in
            let name = primary && layer.id == speaker?.handle
            let outline: UInt32?
            if layer.backgroundResource?.sourceSHA256 == ScriptMachine.firstDialogSurface { outline = nil }
            else if output.page == .config { outline = previewEdge }
            else if name { outline = speaker?.argb ?? 0xffffffff }
            else if output.page == .story { outline = body?.argb ?? 0xff000000 }
            else { outline = nil }
            return .init(layer: layer, outline: outline, isName: name)
        }.sorted { ($0.layer.priority ?? 0, $0.layer.id) < ($1.layer.priority ?? 0, $1.layer.id) }
        if !snapshot && interactive && menu != nil {
            if output.confirmation, let prior = menu?.pageText, !prior.isEmpty {
                output.messages = prior + output.messages.filter { $0.layer.backgroundResource?.sourceSHA256 == ScriptMachine.firstDialogSurface }
            } else if !output.confirmation {
                menu?.pageText = output.messages
            }
        }
        if !snapshot && interactive, let notice = pendingNotice {
            output.hostDialog = try hostDialog(.notice, text: notice)
            pendingNotice = nil
        }
        return output
    }
}

private struct PadInputMap {
    typealias Action = FirstPadFrame.Action
    typealias Control = FirstPadFrame.Control
    let page: PadPage
    let confirmation: Bool
    let answers: [UInt64: Bool]
    let menu: Set<UInt64>
    let labels: [UInt64: String]
    let bindings: [UInt64: ScriptMachine.StopCallbackButton]
    let save: UInt64?
    let load: UInt64?
    let choices: [UInt64: Int32]

    init(_ machine: ScriptMachine, page: PadPage, confirmation: Bool) {
        self.page = page
        self.confirmation = confirmation
        answers = machine.loadConfirmationButtons
        menu = machine.systemTaskMenuButtons
        labels = machine.systemTaskSlotAccessibilityLabels
        bindings = machine.stopCallbackButtons.merging(machine.stopCallbackUserInputButtons) { a, _ in a }
        save = page == .story ? machine.windowSaveButton : nil
        load = page == .story ? machine.windowLoadButton : nil
        choices = machine.visibleStoryChoiceButtons
    }

    func control(for image: PlayerLayer, source: ScriptMachine.StaticImageLayer,
                 machine vm: ScriptMachine) -> Control? {
        let id = image.id
        let hit = image.firstLocalHit?.offsetBy(dx: CGFloat(image.x), dy: CGFloat(image.y)) ?? image.bounds
        func control(_ action: Action, _ label: String, _ identifier: String? = nil,
                     rect: CGRect? = nil, enabled: Bool = true, upper: Bool = false) -> Control {
            Control(id: id, action: action, frame: rect ?? hit,
                    enabled: enabled && source.researchButtonLocked != true && image.opacity > 0,
                    label: label, identifier: identifier ?? "game." + action.rawValue, upper: upper)
        }
        if confirmation {
            guard let yes = answers[id] else { return nil }
            return control(yes ? .yes : .no, yes ? "确定" : "取消", yes ? "dialog.yes" : "dialog.no")
        }
        if page == .choice {
            guard let index = choices[id], let text = vm.storyChoiceText(index) else { return nil }
            return control(.choice, text, "choice.\(index)", enabled: vm.storyChoiceButtons[id] != nil)
        }
        if page == .title || page == .extras {
            guard vm.titleButtons[id] != nil, let target = vm.titleButtonTarget(id) else { return nil }
            let values: (Action, String, String)
            switch target {
            case "@@!start": values = (.start, "开始游戏", "game.start")
            case "@@!load": values = (.resume, "读取存档", "game.resume")
            case "@@!album_mode": values = (.album, "鉴赏", "game.album")
            case "@@!config": values = (.settings, "设置", "game.settings")
            case "@@!quit": values = (.exit, "退出游戏", "game.exit")
            case "@@!album": values = (.script, "CG 鉴赏", "extras.album")
            case "@@!replay": values = (.script, "回想", "extras.replay")
            case "@@!sound": values = (.script, "音乐鉴赏", "extras.music")
            case "@@!back_title", "@@!back": values = (.back, "返回", "game.back")
            default: return nil
            }
            let box = CGRect(x: Int(source.x) - 126, y: Int(source.y) - 30, width: 252, height: 60)
            return control(values.0, values.1, values.2, rect: box, enabled: !image.firstTitleEntering)
        }
        if page == .story {
            if id == save { return control(.save, "保存存档") }
            if id == load { return control(.resume, "读取存档") }
            guard let input = bindings[id] else { return nil }
            switch (input.array.lowercased(), input.index) {
            case ("sysbutton", 0): return control(.settings, "设置")
            case ("sysbutton", 1): return control(.auto, "自动播放")
            case ("sysbutton", 2): return control(.skip, "快进")
            case ("uppermenu_button", 0): return control(.exit, "退出游戏", "upper.exit", upper: true)
            case ("uppermenu_button", 1): return control(.reset, "返回标题", "upper.reset", upper: true)
            case ("uppermenu_button", 2): return control(.screen, "切换画面", "upper.screen", upper: true)
            default: return nil
            }
        }
        let target = vm.titleButtonTarget(id)
        if page.files || page == .log {
            guard menu.contains(id) else { return nil }
            if let index = vm.loadPageIndex(id) {
                return control(.script, "第 \(index + 1) 页", "page.\(index + 1)")
            }
            if let label = labels[id] {
                let number = label.split(separator: " ").last.flatMap { Int($0) }
                let action = source.resource.sourceSHA256 == FirstTitleSurface.slotDelete.rawValue ? "delete" : "slot"
                if let number { return control(.script, label, "\(action).\(number)") }
                let tag = source.resource.sourceSHA256 == FirstTitleSurface.logVoice.rawValue ? "voice" : "jump"
                return control(.script, label, "log.\(tag).\(id)")
            }
        }
        if target == "@@!cancel" { return control(.back, "返回", "game.back") }
        guard let input = bindings[id] else { return nil }
        let command = String((target ?? input.array).replacingOccurrences(of: "@@!", with: ""))
        let index = input.index
        if page == .viewer && input.array.lowercased() == "viewbutton" {
            if index == 0 { return control(.script, "上一张", "viewer.prev") }
            if index == 3 { return control(.script, "下一张", "viewer.next") }
        }
        let identifier = "\(page.rawValue).\(command).\(index)"
        switch command {
        case "font": return control(.font, "字体", identifier)
        case "systeminfo": return control(.info, "系统信息", identifier)
        default: break
        }
        let names = ["init": "恢复默认设置", "screen": "屏幕显示", "quality": "画质",
                     "clickvoicestop": "点击停止语音", "autoplayvoicewait": "自动播放等待语音",
                     "testplay": "试听", "sound": "曲目", "playpause": "播放或暂停", "prev": "上一首",
                     "next": "下一首", "loop": "循环", "thum": "缩略图", "pagechange": "切换页面",
                     "view_next": "下一张", "view_prev": "上一张", "view_quit": "退出查看"]
        let enabled = source.researchButtonLocked != true
        return control(.script, "\(names[command] ?? command) \(index + 1)", identifier, enabled: enabled)
    }
}
