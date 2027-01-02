import Foundation

extension ScriptMachine {
    mutating func dispatch(_ command: String, step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        switch command {
        case "tsub":
            try resumeLinkedLog(&step)
        case "srct":
            try selectScriptSource(&step)
        case "exop":
            try runDynamicOperation(&step)
        case "init":
            step.action = try record.resetBindings(to: &step.storage)
        case "var", "gvar", "svar":
            step.action = try record.declareBindings(command, to: &step.storage)
        case "scp":
            try selectScope(&step)
        case "col":
            step.action = try record.setColor(to: &step.storage)
        case "pri":
            step.action = try record.setPriority(to: &step.storage)
        case "?pri":
            step.action = try record.queryPriority(to: &step.storage)
        case "anc", "?anc":
            step.action = try record.visualAnchor(command, to: &step.storage)
        case "?e":
            step.action = try record.queryImageEnabled(to: &step.storage)
        case "?dc":
            step.action = try record.queryDrawChannel(to: &step.storage)
        case "ds":
            step.action = try record.setDrawableRectangle(to: &step.storage)
        case "ts", "tmg":
            step.action = try record.configureMessageBounds(command, to: &step.storage)
        case "?l", "?fo":
            step.action = try record.queryMessage(command, to: &step.storage)
        case "?tp":
            step.action = try record.queryTextPosition(to: &step.storage)
        case "?tda":
            step.action = try record.queryDrawnTextArea(to: &step.storage)
        case "?tmg":
            step.action = try record.queryTextMargins(to: &step.storage)
        case "nsw", "kwl", "kwb", "kwe", "ns":
            step.action = try record.configureLineBreaking(command, to: &step.storage)
        case "ap", "as":
            step.action = try record.configureMessageAppearance(command, to: &step.storage)
        case "cc" where entryScope == [ScriptStorage.imagePoolHandle]:
            try clearImagePool(&step)
        case "cc":
            try clearLog(&step)
        case "?mc":
            step.action = try record.queryMessageOutput(to: &step.storage)
        case "mc":
            step.action = try record.flushMessageOutput(to: &step.storage)
        case "o" where entryScope == [ScriptStorage.dialogueLogHandle]:
            try initializeObject(&step, command: command)
        case "o", "n":
            step.action = try record.outputMessage(command, to: &step.storage, chinese: step.repository?.catalog.firstChinese)
        case "?in", "?out", "dc", "bg", "in", "out", "ps":
            step.action = try record.configureDrawing(command, to: &step.storage)
        case "fdi", "fdo", "fdm", "fdp":
            try configureFade(&step, command: command)
        case "c":
            try captureEffect(&step)
        case "del":
            try deleteBinding(&step)
        case "draw":
            try requestDraw(&step)
        case "stop":
            try waitForCallback(&step)
        case "clk", "wait":
            try waitForInput(&step, command: command)
        case "mge", "swe":
            try configureGesture(&step, command: command)
        case "swap":
            try swapChannels(&step)
        case "lim":
            try setCheckpointLimit(&step)
        case "s" where entryScope == [ScriptStorage.saveDataHandle]:
            try requestSlotWrite(&step)
        case "s" where entryScope != [ScriptStorage.saveDataHandle],
             "?g" where entryScope != [ScriptStorage.saveDataHandle],
             "?o" where entryScope == [ScriptStorage.dialogueLogHandle]:
            try storeScopedValue(&step, command: command)
        case "?k2":
            try queryLabelRead(&step)
        case "?md" where step.storage.isTitle02:
            try queryMovieDecoder(&step)
        case "?mcw", "?ap":
            try queryAutoPlay(&step, command: command)
        case "?cv", "?cvv", "?cvm", "cvv", "cvm":
            try configureVoice(&step, command: command)
        case "prm":
            try queryLaunchParameters(&step)
        case "sr", "?sr":
            try releaseArgument(&step, command: command)
        case "?mrd":
            try queryReader(&step)
        case "?gs":
            try queryGameSize(&step)
        case "n2":
            try setNameSlot(&step)
        case "tz":
            try setThumbnailPriority(&step)
        case "tef":
            try clearThumbnailFilter(&step)
        case "eve":
            try registerFrameEvent(&step)
        case "lkc":
            try setCustomLock(&step)
        case "?lk", "?lkc":
            try queryLock(&step, command: command)
        case "?ver":
            try queryEngineVersion(&step)
        case "?mt":
            try queryFrameTime(&step)
        case "?skp", "dskp":
            try querySkip(&step, command: command)
        case "rnd":
            try randomNumber(&step)
        case "max":
            try aggregateMath(&step)
        case "zero":
            try writeClockField(&step)
        case "skip":
            try accumulateSkipTime(&step)
        case "sc":
            try consumeClick(&step)
        case "k2":
            try readInput(&step)
        case "swp":
            try resetSwipe(&step)
        case "?mw":
            try queryWheel(&step)
        case "gsc":
            try queryBarChange(&step)
        case "gbc":
            try queryButtonEvent(&step)
        case "play":
            try resumeCallback(&step)
        case "?wh":
            try queryDimensions(&step)
        case "?mp", "mp":
            try queryPointer(&step)
        case "?swp":
            try queryWindowPosition(&step)
        case "mm", "tf", "bm", "alg", "alg2":
            step.action = try record.setMotionMode(command, to: &step.storage)
        case "?p":
            step.action = try record.queryPlacementOrPlayback(to: &step.storage)
        case "d":
            try removeObject(&step)
        case "l2":
            try loadBarResources(&step)
        case "e":
            try updateEnabledOrExit(&step)
        case "skp":
            try advanceImage(&step)
        case "sk":
            try seekSound(&step)
        case "?sk":
            try querySoundPosition(&step)
        case "ck", "?ck":
            step.action = try record.buttonCheck(command, to: &step.storage)
        case "mi", "?mi":
            step.action = try record.updateMIFlag(command, to: &step.storage)
        case "mv", "vt":
            step.action = try record.configureBar(command, to: &step.storage)
        case "vtn", "v", "vi", "pan":
            step.action = try record.setVolumeOrValue(command, to: &step.storage, listNameLocale: listNameLocale)
        case "ss":
            step.action = try record.setMovieSize(to: &step.storage)
        case "sp", "pp":
            step.action = try record.applyPlaybackParameters(command, to: &step.storage)
        case "?t":
            step.action = try record.queryTimerInterval(to: &step.storage)
        case "?tt":
            step.action = try record.queryDuration(to: &step.storage)
        case "p4":
            try placeExtended(&step)
        case "?p4" where step.storage.isTitle02:
            try queryExtendedPlacement(&step)
        case "p2":
            try placeScaled(&step)
        case "p", "m":
            try placeOrPlay(&step, command: command)
        case "garr":
            step.action = try record.queryArrayCount(to: &step.storage)
        case "sarr":
            step.action = try record.resizeVisualArrays(to: &step.storage)
        case "lk":
            try changeLock(&step)
        case "?sp":
            step.action = try record.queryButtonSP(to: &step.storage)
        case "?c", "?s", "?n":
            step.action = try record.queryCollection(command, to: &step.storage)
        case "ad":
            try appendList(&step)
        case "i", "a":
            try initializeObject(&step, command: command)
        case "stid":
            step.action = try record.parseInteger(to: &step.storage)
        case "fexs":
            try queryResource(&step)
        case "g2":
            step.action = try record.setGeneratorFilter(to: &step.storage)
        case "g", "?g":
            try updateGenerator(&step, command: command)
        case "?gd":
            step.action = try record.querySaveDisplayMetadata(to: &step.storage)
        case "et", "nt":
            step.action = try record.setTextPrefix(command, to: &step.storage)
        case "bmat":
            try matchText(&step)
        case "bsub":
            step.action = try record.substitutePattern(to: &step.storage)
        case "zenc":
            step.action = try record.convertCharacters(to: &step.storage)
        case "rep", "div":
            step.action = try record.replaceOrSplit(command, to: &step.storage, saveWriteHeaderVersion: saveWriteHeaderVersion)
        case "efn", "efe", "cfe":
            step.action = try record.transformFileName(command, to: &step.storage)
        case "brep":
            step.action = try record.replaceTableKeys(to: &step.storage)
        case "?r":
            step.action = try record.replaceRegisteredKeys(to: &step.storage)
        case "len":
            step.action = try record.stringLength(to: &step.storage)
        case "trim":
            step.action = try record.trimString(to: &step.storage)
        case "copy", "cpy":
            step.action = try record.copyString(to: &step.storage)
        case "pos":
            step.action = try record.findString(to: &step.storage)
        case "bpos":
            step.action = try record.lookupLastTableMatch(to: &step.storage)
        case "sort":
            step.action = try record.sortTable(to: &step.storage)
        case "asn", "comb":
            step.action = try record.assignCollection(command, to: &step.storage)
        case "smr":
            step.action = try record.requestDisplayRefresh(to: &step.storage)
        case "fs", "il":
            step.action = try record.setDisplayOption(command, to: &step.storage)
        case "?fs", "?il":
            step.action = try record.queryDisplayOption(command, to: &step.storage)
        case "?fcs":
            step.action = try record.queryCloseSave(to: &step.storage)
        case "fcs":
            step.action = try record.setCloseSave(to: &step.storage)
        case "ma", "ma2":
            step.action = try record.configureMessageAlpha(command, to: &step.storage)
        case "ms", "mtw", "mcw":
            step.action = try record.configureMessageTiming(command, to: &step.storage)
        case "?ma", "?ms", "?mtw":
            step.action = try record.queryMessageSetting(command, to: &step.storage)
        case "fn2", "faa2", "fst2", "fsc2":
            step.action = try record.setFontOption(command, to: &step.storage)
        case "?fn", "?faa", "?fst", "?fsc":
            step.action = try record.queryFontOption(command, to: &step.storage)
        case "?vtv", "?vtm":
            step.action = try record.queryVoiceOption(command, to: &step.storage)
        case "vtv", "vtm":
            step.action = try record.setVoiceOption(command, to: &step.storage)
        case "tab":
            step.action = try record.setDrawOrder(to: &step.storage)
        case "ui":
            step.action = try record.writeUserInteger(to: &step.storage)
        case "?ui":
            step.action = try record.readUserInteger(to: &step.storage)
        case "us":
            try writeUserString(&step)
        case "?us":
            step.action = try record.readUserString(to: &step.storage)
        case "?m":
            try queryMemberName(&step)
        case "midx":
            try selectMember(&step)
        case "mem":
            try loadImageMemo(&step)
        case "exv":
            try writeExtendedValue(&step)
        case "exr":
            try resetExtendedValues(&step)
        case "fo":
            try configureSoundFilter(&step)
        case "li", "ls":
            try loadBinding(&step, command: command)
        case "t":
            try requestText(&step)
        case "?vtn":
            try queryVolumeType(&step)
        case "?mv":
            let scope = try step.storage.requireTableScope()
            guard isLinkedLogTask, usesFirstTitleWindow, record.location.sourceSHA256 == Self.firstLogScript,
                  record.location.lineNumber == 78, scope.count == 1,
                  let id = scope.first, let bar = step.storage.bars[id] else {
                throw ResourceError.rejected("bar_maximum_query_outside_profile")
            }
            try record.arity(0)
            step.storage.clearResultBindings()
            try step.storage.resultInteger(bar.maximum)
            step.action = "first_log_bar_maximum"
        case "?vi":
            try queryBarValue(&step)
        case "l", "?v":
            try loadScopedValue(&step, command: command)
        case "fmt":
            step.action = try record.formatString(to: &step.storage)
        case "vexs":
            try queryVariable(&step)
        case "sat":
            try calculateMedian(&step)
        case "cal", "if":
            try evaluateCondition(&step, command: command)
        case "case":
            try selectCase(&step)
        case "for":
            try beginLoop(&step)
        case "brk", "cnt":
            try controlLoop(&step, command: command)
        case "then":
            try enterThen(&step)
        case "of", "ans", "else":
            try skipRemainingBranch(&step, command: command)
        case "end":
            try endBlock(&step)
        case "r":
            try resetScript(&step)
        case "thrd":
            try transitionSystemTask(&step)
        case "go":
            try enterModule(&step)
        case "sub", "subp", "jmp":
            try callOrJump(&step, command: command)
        case "vget":
            try readVariable(&step)
        case "vset":
            try writeVariable(&step)
        case "dbrk":
            try debugBreak(&step)
        case "ddlg":
            try debugDialog(&step)
        case "sl" where entryScope == [ScriptStorage.dialogHandle] && usesFirstTitleWindow:
            try presentFirstSlotDeletionError(&step)
        case "dthm":
            try debugTheme(&step)
        case "derr":
            try raiseScriptError(&step)
        case "ret":
            try returnFromCall(&step)
        default: throw ResourceError.rejected("unsupported_command")
        }
    }
}
