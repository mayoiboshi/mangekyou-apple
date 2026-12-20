import Foundation

extension ScriptMachine {
    /// Saved execution only allows operations whose dependencies have been restored.
    /// A normal dispatch case alone does not establish support for a saved state.
    struct SavedReplayProfile {
        let initialStorage: ScriptStorage
        let savedStopLabel: String?
        let hasImageLoader: Bool
        let canDrawScene: Bool

        enum Admission {
            case accepted
            case outsideProfile
            case stop(String)
        }

        func admission(of record: ScriptRecord, in probe: ScriptMachine,
                       movieDecoded: Bool, scenePresented: Bool) -> Admission {
            let program = probe.program
            let supported: Bool
            switch record.kind {
            case .bom, .layout, .label, .comment:
                supported = true
            case .include:
                supported = program.includesExpanded
            case .lineTag:
                supported = record.command.map {
                    probe.storage.replacementRules[Data(asciiLower("^" + $0).utf8)] != nil
                } ?? false
            case .empty:
                // The interpreter validates the configured sentence handler before dispatch.
                supported = true
            case .text, .sound:
                supported = probe.storage.exceptTextPrefix?.isEmpty == false
            case .command:
                let scope = probe.storage.frames.last?.tableScope ?? []
                let movieScope = scope.count == 1 && probe.storage.movies[scope[0]] != nil
                let streamScope = scope.count == 1 && scope.allSatisfy(ScriptStorage.isStreamHandle)
                let buttonScope = scope.count == 1 && scope.allSatisfy { probe.storage.buttons.contains($0) }
                let messageScope = scope.count == 1 && scope.allSatisfy { probe.storage.messages[$0] != nil }
                let imageScope = scope.count == 1 && scope.allSatisfy { probe.storage.images[$0] != nil }
                let cameraScope = scope == [ScriptStorage.cameraHandle]
                let listScope = scope.count == 1 && scope.allSatisfy { probe.storage.lists[$0] != nil }
                let tableScope = scope.count == 1 && scope.allSatisfy { probe.storage.tables[$0] != nil }
                switch record.command.map(asciiLower) {
                case "cal", "if", "for", "case", "scp", "fmt", "vexs", "jmp", "sub", "subp", "wait", "clk", "draw", "zero":
                    supported = true
                case "var", "gvar", "svar":
                    let type = record.fields.first.map { asciiLower($0.raw) }
                    supported = type == "int" || type == "str" || type == "table" || type == "list" || type == "obj" || type == "img" || type == "msg" || type == "sbtn" || type == "simg" || type == "btn" ||
                        (record.command.map(asciiLower) == "gvar" && type == "theora")
                case "rep", "div", "garr", "pos": supported = true
                case "d":
                    // A saved drawable identity supports the disable endpoint,
                    // even though its previous drawable state is not staged.
                    supported = (scope == [ScriptStorage.systemKeyHandle] && record.fields.count == 1) ||
                        (scope == [ScriptStorage.fileLogHandle] && record.fields.count == 1) ||
                        (record.fields.isEmpty && scope.count == 1 &&
                         scope.allSatisfy { probe.storage.buttons.contains($0) || probe.storage.images[$0] != nil || probe.storage.messages[$0] != nil })
                case "c" where probe.storage.frames.last?.tableScope == [ScriptStorage.effectHandle]:
                    // Mode 1 bypasses replacement even when the host flag is unknown.
                    guard (probe.storage.effectCapturePriority != nil && probe.storage.fadeInDuration == nil) ||
                          (canDrawScene && record.fields.count == 1) else {
                        return .stop("saved_effect_capture_requires_restored_state")
                    }
                    supported = true
                case "stid": supported = record.fields.count == 2
                case "fdm", "fdp": supported = scope == [ScriptStorage.effectHandle]
                case "fdi": supported = scope == [ScriptStorage.effectHandle] && probe.replayEffectSurface != nil
                case "dc", "bg":
                    supported = record.fields.count == 1 &&
                        (scope == [ScriptStorage.effectHandle] || (record.command.map(asciiLower) == "dc" && (imageScope || messageScope)))
                case "in", "out": supported = (imageScope || messageScope || buttonScope) && record.fields.count == 1
                case "o": supported = messageScope || (buttonScope && scope.allSatisfy { probe.storage.buttonTextBounds[$0] != nil })
                case "ap" where scope == [ScriptStorage.systemHandle]: supported = record.fields.count == 1
                case "cc" where scope == [ScriptStorage.imagePoolHandle]:
                    supported = record.fields.count <= 1
                case "cc": supported = messageScope || scope == [ScriptStorage.fileLogHandle] || scope == [ScriptStorage.lineLogHandle]
                case "ap", "as", "nsw", "kwl", "kwb", "kwe", "ns": supported = messageScope
                case "?c" where scope == [ScriptStorage.effectHandle] || scope == [ScriptStorage.dialogueLogHandle]:
                    supported = probe.storage.effectCapturePriority != nil || probe.replayEffectSurface != nil
                case "fexs": supported = probe.repositoryForPreparation != nil
                case "?v": supported = streamScope || (try? probe.storage.scopedTables()) != nil
                case "g" where scope == [ScriptStorage.saveDataHandle],
                     "?g" where scope == [ScriptStorage.saveDataHandle],
                     "?gd" where scope == [ScriptStorage.saveDataHandle]:
                    supported = record.fields.count == 1
                case "g" where scope == [ScriptStorage.lineLogHandle]:
                    // Snow title scripts query llog with g and branch on the -1 sentinel.
                    supported = record.fields.count == 1
                case "?g":
                    supported = scope == [ScriptStorage.fileLogHandle] || scope == [ScriptStorage.lineLogHandle] ||
                        scope == [ScriptStorage.dialogueLogHandle]
                case "?k2": supported = scope == [ScriptStorage.lineLogHandle] && record.fields.isEmpty
                case "lim": supported = scope == [ScriptStorage.temporaryDataHandle] && record.fields.count == 1
                case "s" where scope == [ScriptStorage.temporaryDataHandle]:
                    supported = record.fields.count == 3
                case "s": supported = streamScope || scope == [ScriptStorage.fileLogHandle]
                case "swap": supported = record.fields.count == 2
                case "mge":
                    let scope = probe.storage.frames.last?.tableScope
                    supported = scope == [ScriptStorage.inputHandle] ||
                        (scope == [ScriptStorage.configHandle] && record.fields.count == 1)
                case "swe":
                    supported = probe.storage.frames.last?.tableScope == [ScriptStorage.inputHandle]
                case "bsv":
                    supported = scope == [ScriptStorage.inputHandle] && record.fields.count == 2
                case "?bsv":
                    supported = scope == [ScriptStorage.inputHandle] && record.fields.isEmpty
                case "eve", "tz", "?mrd", "?mt": supported = scope == [ScriptStorage.systemHandle]
                case "prm": supported = scope == [ScriptStorage.miscHandle] && record.fields.isEmpty
                case "?cv", "?cvv", "?cvm", "?vtv", "?vtm":
                    supported = scope == [ScriptStorage.configHandle] && record.fields.count == 1
                case "?mcw": supported = scope == [ScriptStorage.configHandle] && record.fields.isEmpty
                case "?ap": supported = scope == [ScriptStorage.systemHandle] && record.fields.isEmpty
                case "lk" where scope == [ScriptStorage.systemKeyHandle] ||
                    scope == [ScriptStorage.fileLogHandle] || scope == [ScriptStorage.lineLogHandle]:
                    supported = record.fields.count == 1
                case "lk" where !scope.isEmpty && scope.allSatisfy(probe.storage.buttons.contains):
                    supported = record.fields.count == 1
                case "?lk", "?lkc", "lk", "lkc":
                    supported = scope == [ScriptStorage.systemHandle] ||
                        (record.command.map(asciiLower) == "?lk" &&
                         (scope == [ScriptStorage.fileLogHandle] || scope == [ScriptStorage.lineLogHandle]) &&
                         probe.storage.fileLogLocked != nil) ||
                        ((record.command.map(asciiLower) == "lk" || record.command.map(asciiLower) == "?lk") && scope.count == 1 &&
                         scope.first.map { probe.storage.bars[$0] != nil } == true)
                case "i" where movieDecoded && scope == [ScriptStorage.effectHandle]:
                    supported = true
                case "stop":
                    supported = (movieDecoded && record.fields.count == 1 &&
                        record.fields.first?.raw == "@@!Avg_MovieOnStopEvent") ||
                        (savedStopLabel != nil && record.fields.count == 1 &&
                         record.fields.first?.raw == savedStopLabel) ||
                        (scenePresented && record.fields.count == 3 &&
                         record.fields.first?.raw == "@@!Imo_ClickWait") ||
                        (scenePresented && record.fields.count == 1 &&
                         record.fields.first.map { ["@@!Imo_MesWaitTextOnStop", "@@!Imo_MesWaitAutoOnStop"].contains($0.raw) } == true) ||
                        (savedStopLabel == "@@!Imo_MesWaitAutoOnStop" && record.fields.count == 1 &&
                         record.fields.first?.raw == "@@!Imo_MesWaitTextOnStop")
                case "sc":
                    supported = (movieDecoded || savedStopLabel != nil) && probe.stopCallbackFrameDepth != nil &&
                        scope == [ScriptStorage.inputHandle]
                case "?sc":
                    supported = scope == [ScriptStorage.inputHandle] && record.fields.isEmpty
                case "play":
                    supported = (movieDecoded || savedStopLabel != nil) && probe.stopCallbackFrameDepth != nil
                case "?p" where imageScope || buttonScope || messageScope:
                    supported = record.fields.isEmpty
                case "?p" where streamScope: supported = record.fields.isEmpty
                case "?l" where streamScope, "?fo" where streamScope: supported = record.fields.isEmpty
                case "?p" where movieScope:
                    supported = movieDecoded
                case "del":
                    let names = record.fields.map { asciiLower($0.raw) }
                    // The movie and play-state cleanup routines delete these temporary scalars.
                    let cleanup = ["avg_moviesystemlockvalue", "misc_keepplaystate",
                                   "avg_movieclicklock", "avg_movieforcewait", "avg_moviefadetime",
                                   "avg_moviefadefile"]
                    supported = movieDecoded && (names == ["avg_theoramovie"] ||
                        (!names.isEmpty && names.allSatisfy { name in
                            guard cleanup.contains(name) else { return false }
                            let key = Data(name.utf8)
                            guard probe.storage.frames.last?.locals[key] == nil else { return false }
                            switch probe.storage.global[key]?.first {
                            case .integer, .string: return true
                            case .object: return false
                            case nil: return probe.storage.lookupCategory(name) == 0
                            }
                        }))
                case "e":
                    supported = movieScope || messageScope || (scope.count == 1 && scope.allSatisfy { handle in
                        probe.storage.buttons.contains(handle) ||
                            probe.storage.buttonResources[handle] != nil ||
                            probe.storage.images[handle]?.resource != nil ||
                            (probe.storage.images[handle] != nil && initialStorage.images[handle] == nil)
                    })
                case "fo":
                    supported = (imageScope && record.fields.count == 2) || (streamScope && record.fields.count == 1)
                case "sk": supported = streamScope && record.fields.count == 1
                case "m": supported = imageScope || messageScope || buttonScope
                case "exr": supported = imageScope || messageScope
                case "l":
                    supported = movieScope || (probe.repositoryForPreparation != nil &&
                        (streamScope || ((imageScope || messageScope || buttonScope) && hasImageLoader) ||
                         (try? probe.storage.scopedTables()) != nil))
                case "i" where scope == [ScriptStorage.systemKeyHandle],
                     "a" where scope == [ScriptStorage.systemKeyHandle]:
                    supported = true
                case "i":
                    supported = movieScope || listScope || tableScope ||
                        ((streamScope || scope == [ScriptStorage.cameraHandle]) && record.fields.isEmpty)
                case "?r": supported = scope == [ScriptStorage.replacementHandle] && record.fields.count == 1
                case "copy", "cpy", "exop", "trim": supported = true
                case "et", "nt":
                    supported = scope == [ScriptStorage.replacementHandle] && record.fields.count == 1
                case "a" where scope == [ScriptStorage.replacementHandle]:
                    supported = record.fields.count == 2
                case "comb": supported = tableScope && record.fields.count == 1
                case "asn": supported = (listScope || tableScope) && record.fields.count == 1
                case "sw": supported = listScope && record.fields.count == 2
                case "sort": supported = tableScope && record.fields.isEmpty
                case "a" where scope == [ScriptStorage.dialogueLogHandle]:
                    supported = (3...4).contains(record.fields.count)
                case "a": supported = (listScope || scope == [ScriptStorage.fileLogHandle]) && record.fields.count == 1
                case "ad": supported = listScope && (2...5).contains(record.fields.count)
                case "?n": supported = tableScope
                case "bpos": supported = tableScope && record.fields.count == 1
                case "brep": supported = tableScope && record.fields.count == 1
                case "?c", "?s": supported = listScope || tableScope
                case "v2": supported = streamScope && record.fields.count == 3
                case "v": supported = movieScope || listScope || tableScope || imageScope || streamScope
                case "pan", "p2": supported = streamScope
                case "pri": supported = cameraScope || imageScope
                case "?pri": supported = imageScope
                case "anc", "?anc": supported = imageScope || buttonScope || messageScope
                case "mi", "?mi": supported = imageScope || buttonScope
                case "p4", "alg2": supported = imageScope || messageScope
                case "ts": supported = messageScope || (buttonScope && scope.allSatisfy { probe.storage.buttonResources[$0] != nil })
                case "tmg": supported = messageScope
                case "?tmg", "?tp", "?tda": supported = messageScope && record.fields.isEmpty
                case "?mc": supported = messageScope
                case "mc": supported = messageScope && record.fields.isEmpty
                case "mm", "bm": supported = cameraScope || imageScope
                case "ps", "?dc", "?e": supported = imageScope
                case "midx": supported = imageScope && record.fields.count == 1
                case "?m": supported = imageScope && record.fields.isEmpty
                case "exv": supported = (imageScope || buttonScope) && (1...2).contains(record.fields.count)
                case "?exv": supported = (imageScope || buttonScope) && record.fields.count == 1
                case "col":
                    supported = (cameraScope && (3...4).contains(record.fields.count)) ||
                        (imageScope && (4...5).contains(record.fields.count)) ||
                        (scope == [ScriptStorage.mathHandle] && record.fields.count == 4)
                case "g": supported = (cameraScope || imageScope) && record.fields.count == 10
                case "g2": supported = (cameraScope || imageScope || messageScope) && record.fields.count == 2
                case "tf": supported = movieScope || cameraScope || imageScope
                case "vtn": supported = movieScope || imageScope || streamScope || messageScope || buttonScope
                case "tab", "sp": supported = imageScope || buttonScope
                case "us", "ui": supported = buttonScope
                case "ds": supported = buttonScope || imageScope
                case "li": supported = (buttonScope || imageScope || messageScope) && probe.repositoryForPreparation != nil
                case "ls": supported = buttonScope && probe.repositoryForPreparation != nil
                case "pp", "ss":
                    supported = movieScope
                case "p" where movieScope || cameraScope || imageScope || buttonScope || messageScope || streamScope:
                    supported = true
                case "?skp", "dskp", "?p", "p":
                    // Successful native load resets both values through 0x6b9c54.
                    supported = probe.storage.restoredSystemSkip != nil &&
                        probe.storage.frames.last?.tableScope == [ScriptStorage.systemHandle]
                case "ret":
                    guard probe.storage.frames.count > 1 else {
                        return .stop("saved_return_requires_caller_frame")
                    }
                    supported = true
                case "of", "ans":
                    supported = program.startsByMarker[probe.pc].flatMap { program.blocks[$0]?.family } == "case"
                case "then":
                    supported = program.startsByMarker[probe.pc].flatMap { program.blocks[$0]?.family } == "if"
                case "else":
                    let family = program.startsByMarker[probe.pc].flatMap { program.blocks[$0]?.family }
                    supported = family == "if" || family == "case"
                case "brk", "cnt":
                    supported = program.startsByMarker[probe.pc].flatMap { program.blocks[$0]?.family } == "for"
                case "end":
                    let family = program.startsByEnd[probe.pc].flatMap { program.blocks[$0]?.family }
                    supported = family == "if" || family == "for" || family == "case"
                default: supported = false
                }
            default:
                supported = false
            }
            return supported ? .accepted : .outsideProfile
        }
    }
}
