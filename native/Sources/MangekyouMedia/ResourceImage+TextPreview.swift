import Foundation
import CoreGraphics
import CoreText
import ImageIO
import zlib
import MangekyouCore

extension ResourceImage {
    package struct TextLayoutAudit: Encodable {
        package struct Token: Encodable {
            let run: Int
            let units: [UInt16]
            let ruby: Bool
            let pen: Double
            let available: Int64
            let atStart: Bool
            let atEnd: Bool
            let breakBefore: Bool
            let advance: Double
        }
        package struct GlyphRun: Encodable {
            let range: [Int]
            let font: String?
            let glyphs: [UInt16]
            let indices: [Int]
            let positions: [[Double]]
        }
        package struct Line: Encodable {
            let range: [Int]
            let origin: [Double]
            let advance: Double
            let runs: [GlyphRun]
        }
        let tokens: [Token]
        let lines: [Line]
        let visibleRange: [Int]
        let truncated: Bool
    }
    package static func choiceLabelPreview(_ label: String, style: ScriptMachine.ChoiceTextStyle,
                                           width: Int, height: Int) throws -> Self {
        guard (1...4096).contains(width), (1...4096).contains(height),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ResourceError.rejected("unsupported_choice_label_surface")
        }
        let font = CTFontCreateWithName((style.fontName ?? "Hiragino Sans") as CFString, CGFloat(style.height), nil)
        func component(_ shift: Int) -> CGFloat { CGFloat((style.colorARGB >> shift) & 255) / 255 }
        let color = CGColor(red: component(16), green: component(8), blue: component(0), alpha: component(24))
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): color
        ]))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let advance = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.textPosition = CGPoint(x: (CGFloat(width) - advance) / 2,
                                       y: (CGFloat(height) - ascent + descent) / 2)
        CTLineDraw(line, context)
        guard let image = context.makeImage() else { throw ResourceError.rejected("choice_label_preview_image") }
        return Self(image: image, format: "CoreText", notes: ["native_font_metrics"])
    }

    package static func textPreview(_ layer: ScriptMachine.MessageTextLayer, width: Int, height: Int,
                                    audit: ((TextLayoutAudit) -> Void)? = nil) throws -> Self {
        let scaleX = CGFloat(layer.scaleXPercent) / 100
        let scaleY = CGFloat(layer.scaleYPercent) / 100
        let scaledWidth = CGFloat(width) * abs(scaleX)
        let scaledHeight = CGFloat(height) * abs(scaleY)
        let outputWidth = Int(ceil(scaledWidth))
        let outputHeight = Int(ceil(scaledHeight))
        guard (1...4096).contains(width), (1...4096).contains(height),
              (1...4096).contains(outputWidth), (1...4096).contains(outputHeight),
              let context = CGContext(data: nil, width: outputWidth, height: outputHeight, bitsPerComponent: 8,
                bytesPerRow: outputWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ResourceError.rejected("unsupported_text_preview_surface")
        }
        let text = NSMutableAttributedString()
        // Core Text metrics, ruby placement and line placement remain
        // approximations; the caller retains the unresolved-layout issue.
        let candidate = layer.runs.allSatisfy {
            Int64($0.width) + Int64($0.estimatedTracking) > 0 &&
            ($0.horizontalAdvance ?? 0) >= 0 &&
            ($0.ruby == nil || $0.text.rangeOfCharacter(from: .newlines) == nil)
        } && layer.runs.reduce(0, { $0 + $1.text.utf16.count }) <= 8192 ? layer.lineBreakCandidate : nil
        let lineStart = candidate.map { Array($0.prohibitedLineStart.utf16) } ?? []
        let lineEnd = candidate.map { Array($0.prohibitedLineEnd.utf16) } ?? []
        func annotationFont(_ run: ScriptMachine.MessageTextLayer.Run,
                            _ ruby: ScriptMachine.MessageTextLayer.Ruby) -> CTFont {
            messageTextFont(name: ruby.fontName ?? run.fontName,
                            width: ruby.width ?? max(1, run.width / 2),
                            height: ruby.height ?? max(1, run.height / 2))
        }
        func annotationFits(_ run: ScriptMachine.MessageTextLayer.Run) -> Bool {
            guard let ruby = run.ruby else { return true }
            guard ruby.width == nil, ruby.height == nil,
                  ruby.colorARGB == nil || ruby.colorARGB == run.colorARGB,
                  ruby.fontName == nil || ruby.fontName == run.fontName,
                  run.width > 0, run.height > 0,
                  run.text.utf16.count == run.text.count, ruby.text.utf16.count == ruby.text.count,
                  (1...16).contains(run.text.count), (1...32).contains(ruby.text.count) else { return false }
            let font = annotationFont(run, ruby)
            let units = Array(ruby.text.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count),
                  !glyphs.contains(0) else { return false }
            func advance(_ value: String, font: CTFont) -> Double {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: value,
                    attributes: [.init(kCTFontAttributeName as String): font]))
                return CTLineGetTypographicBounds(line, nil, nil, nil)
            }
            let base = advance(run.text, font: messageTextFont(name: run.fontName, width: run.width, height: run.height))
            let annotation = advance(ruby.text, font: font)
            guard base == Double(run.width) * Double(run.text.utf16.count),
                  annotation.isFinite, annotation > 0 else { return false }
            if annotation * 2 <= base * 3 { return true }
            // K17 also has a single full-width base with four half-size
            // annotations. Admit the measured two-cell case only.
            return run.text.utf16.count == 1 && units.count == 4 && annotation == 2 * base
        }
        func hasDeclaredGlyphAdvances(_ run: ScriptMachine.MessageTextLayer.Run, text: String? = nil) -> Bool {
            let units = Array((text ?? run.text).utf16)
            guard run.width > 0, run.height > 0, !units.isEmpty, units.count <= 8192 else { return false }
            let font = messageTextFont(name: run.fontName, width: run.width, height: run.height)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            var advances = [CGSize](repeating: .zero, count: units.count)
            guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count), !glyphs.contains(0) else { return false }
            _ = CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
            return advances.allSatisfy { $0.width == CGFloat(run.width) }
        }
        // Keep the measured annotation and its base in one layout token.
        let rubySpacingEligible: Bool = {
            guard layer.runs.contains(where: { $0.ruby != nil }),
                  let spacing = layer.returnSpacing, spacing.matching == -1, spacing.ordinary == -1,
                  let first = layer.runs.first, !first.text.isEmpty else { return false }
            if first.ruby != nil {
                // The K17 paragraph starts with one annotated base followed by
                // plain text. The ordinary indent is measured from the first
                // spacing word (0x6a0795–0x6a0810), independently of the ruby.
                guard layer.runs.count >= 2, layer.runs[1].ruby == nil, !layer.runs[1].text.isEmpty,
                      let opener = spacing.words.first, String(opener).utf16.count == 1,
                      !spacing.words.contains(first.text),
                      hasDeclaredGlyphAdvances(first, text: String(opener)) else { return false }
            }
            return layer.runs.allSatisfy {
                $0.width > 0 && $0.height > 0 && $0.horizontalAdvance == nil && $0.estimatedTracking == 0 &&
                $0.width == first.width && $0.height == first.height && $0.fontName == first.fontName &&
                $0.text.utf16.count == $0.text.count &&
                $0.text.rangeOfCharacter(from: .newlines) == nil && hasDeclaredGlyphAdvances($0) && annotationFits($0)
            }
        }()
        let plainSpacing = layer.returnSpacing.flatMap { spacing -> ScriptMachine.MessageTextLayer.ReturnSpacing? in
            guard let candidate, (0...32).contains(candidate.reserve),
                  (-1...8192).contains(spacing.matching), (-1...8192).contains(spacing.ordinary),
                  layer.runs.allSatisfy({ ($0.ruby == nil || rubySpacingEligible) && $0.horizontalAdvance == nil }) else { return nil }
            return spacing
        }
        let returnWords = plainSpacing.map { Array($0.words.utf16) } ?? []
        var candidatePen = 0.0
        var candidateBreaks = 0
        var candidateRubyRuns = 0
        var candidateIndentRuns = 0
        var rubyBreakSafe = true
        var explicitBreaks = 0
        var isFirstParagraphToken = true
        var continuationIndent = 0.0
        var auditTokens: [TextLayoutAudit.Token] = []
        func containsToken(_ token: [UInt16], in units: [UInt16]) -> Bool {
            guard !token.isEmpty, token.count <= units.count else { return false }
            return (0...(units.count - token.count)).contains { start in
                units[start..<(start + token.count)].elementsEqual(token)
            }
        }
        func appendAdvance(_ advance: Double) throws {
            guard advance > 0 else { return }
            var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateVersion1,
                dealloc: { $0.deallocate() }, getAscent: { _ in 0 }, getDescent: { _ in 0 },
                getWidth: { $0.load(as: CGFloat.self) })
            let width = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<CGFloat>.size,
                                                         alignment: MemoryLayout<CGFloat>.alignment)
            width.storeBytes(of: CGFloat(advance), as: CGFloat.self)
            guard let delegate = CTRunDelegateCreate(&callbacks, width) else {
                width.deallocate()
                throw ResourceError.rejected("text_preview_advance")
            }
            text.append(NSAttributedString(string: "\u{fffc}", attributes: [
                .init(kCTRunDelegateAttributeName as String): delegate
            ]))
        }
        func applyLineHead(_ run: ScriptMachine.MessageTextLayer.Run, units: [UInt16], advance: Double) throws {
            guard let spacing = plainSpacing, isFirstParagraphToken else { return }
            // Both ordinary and ruby paths check wrapping first, then call
            // the same line-head routine (0x69d679 and 0x69feca).
            if containsToken(units, in: returnWords) {
                continuationIndent = spacing.matching < 0 ? advance : Double(spacing.matching)
            } else {
                continuationIndent = spacing.ordinary < 0
                    ? Double(Int64(run.width) + Int64(run.estimatedTracking)) : Double(spacing.ordinary)
                try appendAdvance(continuationIndent)
                candidatePen += continuationIndent
            }
            isFirstParagraphToken = false
        }
        for (runIndex, run) in layer.runs.enumerated() {
            if let advance = run.horizontalAdvance {
                try appendAdvance(Double(advance))
                if candidate != nil {
                    candidatePen += Double(advance)
                    candidateIndentRuns += 1
                }
                continue
            }
            let font = messageTextFont(name: run.fontName, width: run.width, height: run.height)
            func color(_ argb: UInt32) -> CGColor {
                func component(_ shift: Int) -> CGFloat { CGFloat((argb >> shift) & 255) / 255 }
                return CGColor(red: component(16), green: component(8), blue: component(0), alpha: component(24))
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): color(run.colorARGB)
            ]
            if run.estimatedTracking != 0 {
                attributes[.init(kCTKernAttributeName as String)] = CGFloat(run.estimatedTracking)
            }
            if let ruby = run.ruby, !ruby.text.isEmpty {
                let rubyFont = annotationFont(run, ruby)
                attributes[.init(kCTRubyAnnotationAttributeName as String)] = CTRubyAnnotationCreateWithAttributes(
                    .center, rubySpacingEligible ? .none : .auto, .before, ruby.text as CFString,
                    [kCTFontAttributeName: rubyFont,
                     kCTForegroundColorAttributeName: color(ruby.colorARGB ?? run.colorARGB)] as CFDictionary)
            }
            if let candidate {
                if run.ruby != nil {
                    candidateRubyRuns += 1
                    // The audited ruby entry passes the force class to the
                    // native break check. Its width remains a Core Text estimate.
                    let available = Int64((Double(width) - candidatePen) /
                        Double(Int64(run.width) + Int64(run.estimatedTracking)))
                    // Treat the annotation and its base as one token. Near a
                    // wrap boundary the native ruby break remains unsupported.
                    let indentUnits: Int64 = isFirstParagraphToken && plainSpacing != nil ? 1 : 0
                    let extraCell = run.text.utf16.count == 1 && run.ruby?.text.utf16.count == 4
                    let tokenCells = Int64(run.text.utf16.count) + (extraCell ? 1 : 0)
                    if available < Int64(candidate.reserve) + 2 + tokenCells + indentUnits {
                        rubyBreakSafe = false
                    }
                    let priorPen = candidatePen
                    if available < 1 {
                        text.append(NSAttributedString(string: "\n", attributes: attributes))
                        candidatePen = 0
                        candidateBreaks += 1
                    }
                    let token = NSAttributedString(string: run.text, attributes: attributes)
                    let advance = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(token), nil, nil, nil)
                    if extraCell && advance != 2 * Double(run.width) {
                        rubyBreakSafe = false
                    }
                    if audit != nil, auditTokens.count < 2048 {
                        auditTokens.append(.init(run: runIndex, units: Array(run.text.utf16), ruby: true,
                            pen: priorPen, available: available, atStart: false, atEnd: false,
                            breakBefore: available < 1, advance: advance))
                    }
                    try applyLineHead(run, units: Array(run.text.utf16), advance: advance)
                    candidatePen += advance
                    text.append(token)
                    continue
                }
                for character in run.text {
                    let value = String(character)
                    if character.isNewline {
                        text.append(NSAttributedString(string: value, attributes: attributes))
                        candidatePen = 0
                        explicitBreaks += 1
                        continuationIndent = 0
                        isFirstParagraphToken = true
                        continue
                    }
                    let units = Array(value.utf16)
                    let available = Int64((Double(width) - candidatePen) /
                        Double(Int64(run.width) + Int64(run.estimatedTracking)))
                    let atStart = candidate.reserve != 0 && containsToken(units, in: lineStart)
                    let atEnd = candidate.reserve != 0 && containsToken(units, in: lineEnd)
                    let remaining = available - Int64(candidate.reserve)
                    let breakBefore = available < 1 || (!atStart && (atEnd ? remaining < 2 : remaining < 1))
                    let priorPen = candidatePen
                    if breakBefore {
                        text.append(NSAttributedString(string: "\n", attributes: attributes))
                        candidatePen = continuationIndent
                        try appendAdvance(continuationIndent)
                        isFirstParagraphToken = false
                        candidateBreaks += 1
                    }
                    let token = NSAttributedString(string: value, attributes: attributes)
                    let glyphAdvance = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(token), nil, nil, nil)
                    if audit != nil, auditTokens.count < 2048 {
                        auditTokens.append(.init(run: runIndex, units: units, ruby: false, pen: priorPen,
                            available: available, atStart: atStart, atEnd: atEnd,
                            breakBefore: breakBefore, advance: glyphAdvance))
                    }
                    try applyLineHead(run, units: units, advance: glyphAdvance)
                    candidatePen += glyphAdvance
                    text.append(token)
                }
            } else {
                text.append(NSAttributedString(string: run.text, attributes: attributes))
            }
        }
        let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil)
        context.clear(CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
        // Keep ceil padding on the bottom and right in the top-left canvas.
        context.translateBy(x: scaleX < 0 ? scaledWidth : 0,
                            y: scaleY < 0 ? CGFloat(outputHeight) : CGFloat(outputHeight) - scaledHeight)
        context.scaleBy(x: scaleX, y: scaleY)
        context.textMatrix = .identity
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(), path, nil)
        let lines = CTFrameGetLines(frame) as NSArray
        if let audit, lines.count <= 128 {
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            if !origins.isEmpty { CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins) }
            var inspected: [TextLayoutAudit.Line] = []
            for index in 0..<lines.count {
                let line = lines[index] as! CTLine
                let range = CTLineGetStringRange(line)
                let runs = CTLineGetGlyphRuns(line) as NSArray
                var glyphRuns: [TextLayoutAudit.GlyphRun] = []
                for runIndex in 0..<min(runs.count, 256) {
                    let run = runs[runIndex] as! CTRun
                    let count = CTRunGetGlyphCount(run)
                    guard count > 0, count <= 4096 else { continue }
                    var glyphs = [CGGlyph](repeating: 0, count: count)
                    var indices = [CFIndex](repeating: 0, count: count)
                    var positions = [CGPoint](repeating: .zero, count: count)
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                    CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                    CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                    let rr = CTRunGetStringRange(run)
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    let font = attrs[kCTFontAttributeName] as! CTFont?
                    glyphRuns.append(.init(range: [rr.location, rr.length],
                        font: font.map { CTFontCopyPostScriptName($0) as String }, glyphs: glyphs,
                        indices: indices, positions: positions.map { [Double($0.x), Double($0.y)] }))
                }
                inspected.append(.init(range: [range.location, range.length],
                    origin: [Double(origins[index].x), Double(origins[index].y)],
                    advance: CTLineGetTypographicBounds(line, nil, nil, nil), runs: glyphRuns))
            }
            let visible = CTFrameGetVisibleStringRange(frame)
            let truncated = visible.location < 0 || visible.length < 0 ||
                visible.location > text.length || visible.length < text.length - visible.location
            audit(.init(tokens: auditTokens, lines: inspected, visibleRange: [visible.location, visible.length],
                        truncated: truncated))
        }
        var missingGlyphCount = 0
        var textTruncated = false
        func inspectGlyphs(_ line: CTLine) {
            let runs = CTLineGetGlyphRuns(line) as NSArray
            for index in 0..<runs.count {
                let run = runs[index] as! CTRun
                let attributes = CTRunGetAttributes(run) as NSDictionary
                if attributes[kCTRunDelegateAttributeName] != nil { continue }
                let count = CTRunGetGlyphCount(run)
                guard count > 0 else { continue }
                if let font = attributes[kCTFontAttributeName] as! CTFont?,
                   (CTFontCopyPostScriptName(font) as String).lowercased().contains("lastresort") {
                    missingGlyphCount += count
                    continue
                }
                var glyphs = [CGGlyph](repeating: 0, count: count)
                glyphs.withUnsafeMutableBufferPointer { buffer in
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), buffer.baseAddress!)
                }
                missingGlyphCount += glyphs.count { $0 == 0 }
            }
        }
        if lines.count == 0, text.length > 0,
           text.string.rangeOfCharacter(from: .newlines) == nil {
            // A short surface can fit the glyphs while rejecting the font's
            // full line metrics. Draw one line within the original clip.
            let line = CTLineCreateWithAttributedString(text)
            inspectGlyphs(line)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let advance = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            textTruncated = advance > Double(width)
            context.clip(to: CGRect(x: 0, y: 0, width: width, height: height))
            context.textPosition = CGPoint(x: 0, y: (CGFloat(height) - ascent + descent) / 2)
            CTLineDraw(line, context)
        } else {
            for index in 0..<lines.count { inspectGlyphs(lines[index] as! CTLine) }
            let visible = CTFrameGetVisibleStringRange(frame)
            textTruncated = visible.location < 0 || visible.length < 0 ||
                visible.location > text.length || visible.length < text.length - visible.location
            CTFrameDraw(frame, context)
        }
        guard let image = context.makeImage() else { throw ResourceError.rejected("text_preview_image") }
        var notes = ["native_font_metrics", "missing_glyphs:\(missingGlyphCount)",
                     textTruncated ? "text_truncated" : "text_complete"]
        let fitsOnOneLine: Bool
        if let candidate, (0...32).contains(candidate.reserve), lines.count == 1,
           explicitBreaks == 0, candidateBreaks == 0, candidateRubyRuns == 0, candidateIndentRuns == 0,
           layer.returnSpacing == nil,
           Set(layer.unhandledDirectives).isSubset(of: ["kwb", "kwe", "kwl"]) {
            // Keep enough room for the native reserve and the stricter
            // line-end class before accepting a capture without a wrap.
            let declaredAdvance = layer.runs.map { Int64($0.width) + Int64($0.estimatedTracking) }.max() ?? 0
            fitsOnOneLine = candidatePen + Double(declaredAdvance * Int64(candidate.reserve + 2)) <= Double(width)
        } else {
            fitsOnOneLine = false
        }
        let rubyNoWrap: Bool
        if let candidate, rubySpacingEligible, rubyBreakSafe, plainSpacing != nil,
           (0...32).contains(candidate.reserve), candidateRubyRuns > 0, candidateBreaks == 0,
           explicitBreaks == 0, candidateIndentRuns == 0, lines.count == 1, !textTruncated {
            // Ruby tokens were checked at their own pen positions. Ordinary
            // tokens already passed the per-token prohibited-character check.
            // The final pen only needs to fit the actual surface.
            rubyNoWrap = candidatePen.isFinite && candidatePen <= Double(width)
        } else {
            rubyNoWrap = false
        }
        let rubyWrapped = rubySpacingEligible && rubyBreakSafe && plainSpacing != nil &&
            candidateRubyRuns > 0 && (1...8).contains(candidateBreaks) && explicitBreaks == 0 &&
            candidateIndentRuns == 0 && lines.count == candidateBreaks + 1 && !textTruncated
        if !textTruncated && (fitsOnOneLine || rubyNoWrap || rubyWrapped ||
            (plainSpacing != nil && lines.count <= explicitBreaks + candidateBreaks + 1)) {
            notes.append("plain_line_layout_applied")
        } else if let candidate,
           candidate.reserve != 0 || candidateBreaks > 0 || lines.count > 1 || candidateRubyRuns > 0 || candidateIndentRuns > 0 {
            notes.append("line_break_candidate:\(candidateBreaks)")
        }
        if rubyNoWrap { notes.append("ruby_no_wrap_layout_inferred") }
        else if rubyWrapped { notes.append("ruby_wrapped_layout_inferred") }
        else if candidateRubyRuns > 0 { notes.append("line_break_candidate_ruby:\(candidateRubyRuns)") }
        if candidateIndentRuns > 0 { notes.append("line_break_candidate_indent:\(candidateIndentRuns)") }
        return Self(image: image, format: "CoreText", notes: notes)
    }
}
