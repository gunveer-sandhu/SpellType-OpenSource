import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct GmailPlacementExtractor {
    struct Extraction {
        let placement: SuggestionPlacement
        let source: String
    }

    static func extract<Reader: AXReading>(
        from candidate: GmailFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        browserKind: GmailBrowserKind,
        selectedRange: GmailTextRange,
        userDraft: String,
        chromeDirectChildren: inout
            GmailComposeStructureExtractor
                .ChromeDirectChildrenRead<
                    Reader.Element
                >?,
        chromeAuthoredStructure: inout
            GmailComposeStructureExtractor
                .ChromeAuthoredStructureRead<
                    Reader.Element
                >?,
        reader: Reader
    ) -> Extraction? {
        guard selectedRange.length == 0 else { return nil }

        switch browserKind {
        case .safari:
            return safariPlacement(
                from: candidate,
                selectedRange: selectedRange,
                reader: reader
            )
        case .chrome:
            return chromePlacement(
                from: candidate,
                selectedRange: selectedRange,
                userDraft: userDraft,
                chromeDirectChildren:
                    &chromeDirectChildren,
                chromeAuthoredStructure:
                    &chromeAuthoredStructure,
                reader: reader
            )
        }
    }

    private static func safariPlacement<Reader: AXReading>(
        from candidate: GmailFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GmailTextRange,
        reader: Reader
    ) -> Extraction? {
        let lineZeroRect = reader.boundsForTextRange(
            CFRange(location: 0, length: 1),
            from: candidate.element,
            timeout: GmailExtractionDefaults.axGeometryTimeout
        )

        if selectedRange.location > 0,
           let previousRect = reader.boundsForTextRange(
                CFRange(location: selectedRange.location - 1, length: 1),
                from: candidate.element,
                timeout: GmailExtractionDefaults.axGeometryTimeout
           ),
           let caretRect = safariCaretRect(
                from: previousRect,
                edge: .maxX,
                lineZeroRect: lineZeroRect,
                composeFrame: candidate.frame
           ) {
            return buildExtraction(
                caretRect: caretRect,
                composeFrame: candidate.frame,
                element: candidate.element,
                reader: reader,
                source: "safariPreviousCharacterRange"
            )
        }

        if let insertionRect = reader.boundsForTextRange(
            CFRange(location: selectedRange.location, length: 0),
            from: candidate.element,
            timeout: GmailExtractionDefaults.axGeometryTimeout
        ),
           let caretRect = safariCaretRect(
                from: insertionRect,
                edge: .minX,
                lineZeroRect: lineZeroRect,
                composeFrame: candidate.frame
           ) {
            return buildExtraction(
                caretRect: caretRect,
                composeFrame: candidate.frame,
                element: candidate.element,
                reader: reader,
                source: "safariInsertionRange"
            )
        }
        return nil
    }

    private static func chromePlacement<Reader: AXReading>(
        from candidate: GmailFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GmailTextRange,
        userDraft: String,
        chromeDirectChildren: inout
            GmailComposeStructureExtractor
                .ChromeDirectChildrenRead<
                    Reader.Element
                >?,
        chromeAuthoredStructure: inout
            GmailComposeStructureExtractor
                .ChromeAuthoredStructureRead<
                    Reader.Element
                >?,
        reader: Reader
    ) -> Extraction? {
        let markerRect = reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: GmailExtractionDefaults.axGeometryTimeout
        )
        var markerOutcome = "markerUnavailable"
        if let markerRect {
            if !SurfaceAdapterPlacementMetrics.acceptsCaretProxyWidth(
                width: markerRect.width,
                lineHeight: markerRect.height
            ) {
                markerOutcome = "markerProxyTooWide"
            } else if let caretRect = acceptedCaretRect(
                markerRect,
                composeFrame: candidate.frame
            ) {
                if let extraction = buildExtraction(
                    caretRect: caretRect,
                    composeFrame: candidate.frame,
                    element: candidate.element,
                    reader: reader,
                    source: "chromeSelectedTextMarkerRange"
                ) {
                    return extraction
                }
                markerOutcome = "markerNoInlineCapacity"
            } else {
                markerOutcome = caretRectRejectionReason(
                    markerRect,
                    composeFrame: candidate.frame
                ) ?? "markerRejected"
            }
        }

        if chromeDirectChildren == nil {
            chromeDirectChildren =
                GmailComposeStructureExtractor
                    .chromeDirectChildren(
                        from: candidate.element,
                        reader: reader
                    )
        }
        guard let chromeDirectChildren else {
            return nil
        }
        let childResolution = chromeDirectChildCaretResolution(
            from: candidate.element,
            composeFrame: candidate.frame,
            userDraft: userDraft,
            directChildren: chromeDirectChildren,
            authoredStructure:
                &chromeAuthoredStructure,
            reader: reader
        )
        guard let childCaretRect = childResolution.caretRect,
              let source = childResolution.source else {
            #if DEBUG
            GmailSurfaceDiagnostics.recordPlacementResolution(
                browser: GmailBrowserKind.chrome.rawValue,
                outcome: childResolution.outcome,
                fields: childResolution.diagnosticFields.merging([
                    "markerOutcome": markerOutcome,
                    "source": "nil",
                ]) { current, _ in current }
            )
            #endif
            return nil
        }
        guard let extraction = buildExtraction(
            caretRect: childCaretRect,
            composeFrame: candidate.frame,
            element: candidate.element,
            reader: reader,
            source: source
        ) else {
            #if DEBUG
            GmailSurfaceDiagnostics.recordPlacementResolution(
                browser: GmailBrowserKind.chrome.rawValue,
                outcome: "childNoInlineCapacity",
                fields: childResolution.diagnosticFields.merging([
                    "markerOutcome": markerOutcome,
                    "source": source,
                ]) { current, _ in current }
            )
            #endif
            return nil
        }
        return extraction
    }

    fileprivate struct ChromeChildCaretResolution {
        let caretRect: CGRect?
        let source: String?
        let outcome: String
        #if DEBUG
        let diagnosticFields: [String: String]
        #endif

        init(caretRect: CGRect?, source: String?, outcome: String) {
            self.caretRect = caretRect
            self.source = source
            self.outcome = outcome
            #if DEBUG
            self.diagnosticFields = [:]
            #endif
        }

        #if DEBUG
        init(
            caretRect: CGRect?,
            source: String?,
            outcome: String,
            diagnosticFields: [String: String]
        ) {
            self.caretRect = caretRect
            self.source = source
            self.outcome = outcome
            self.diagnosticFields = diagnosticFields
        }
        #endif
    }

    fileprivate struct ChromeNodeEvidence {
        let terminalTextLeaves: [ChromeTextLeaf]
        let isQuotedBoundary: Bool
    }

    fileprivate struct ChromeTextLeaf {
        let role: String
        let text: String
        let frame: CGRect
    }

    // Chrome's captured Gmail compose surfaces place the first text glyph two
    // screen points below the editable container in new, reply, and forward
    // composers. Keep this host-specific inset beside the fallback that uses it.
    private static let chromeComposeTextTopInset: CGFloat = 2

    private static func chromeDirectChildCaretResolution<Reader: AXReading>(
        from element: Reader.Element,
        composeFrame: CGRect,
        userDraft: String,
        directChildren:
            GmailComposeStructureExtractor
                .ChromeDirectChildrenRead<
                    Reader.Element
                >,
        authoredStructure: inout
            GmailComposeStructureExtractor
                .ChromeAuthoredStructureRead<
                    Reader.Element
                >?,
        reader: Reader
    ) -> ChromeChildCaretResolution {
        let textStyle = resolvedTextStyle(textStyle(from: element, reader: reader), observedLineHeight: nil)
        let defaultHeight = textStyle.fontSize ?? NSFont.systemFontSize
        guard !userDraft.isEmpty else {
            return ChromeChildCaretResolution(
                caretRect: chromeEmptyComposeCaretRect(
                    composeFrame: composeFrame,
                    defaultHeight: defaultHeight
                ),
                source: "chromeEmptyComposeOrigin",
                outcome: "emptyComposeOrigin"
            )
        }

        guard directChildren.availability == .available else {
            return ChromeChildCaretResolution(
                caretRect: nil,
                source: nil,
                outcome: "childrenUnavailable"
            )
        }
        guard !directChildren.hitEvidenceLimit else {
            return ChromeChildCaretResolution(
                caretRect: nil,
                source: nil,
                outcome: "directChildEvidenceLimitReached"
            )
        }

        if authoredStructure == nil {
            authoredStructure =
                GmailComposeStructureExtractor
                    .chromeAuthoredStructure(
                        from: directChildren,
                        reader: reader
                    )
        }
        guard let authoredStructure,
              authoredStructure.availability ==
                .available else {
            return ChromeChildCaretResolution(
                caretRect: nil,
                source: nil,
                outcome:
                    "authoredStructureUnavailable"
            )
        }

        var evidence: [ChromeNodeEvidence] = []
        for node in
            authoredStructure.directNodeEvidence {
            if node.isQuotedBoundary {
                evidence.append(
                    ChromeNodeEvidence(
                        terminalTextLeaves: [],
                        isQuotedBoundary: true
                    )
                )
                break
            }
            let terminalTextLeaves =
                node.terminalTextLeaves.compactMap {
                    leaf -> ChromeTextLeaf? in
                    guard let frame = reader.frame(
                        of: leaf.element,
                        timeout:
                            GmailExtractionDefaults
                                .axGeometryTimeout
                    ),
                          frame.isFiniteNonEmpty else {
                        return nil
                    }
                    return ChromeTextLeaf(
                        role: leaf.role,
                        text: leaf.text,
                        frame: frame
                    )
                }
            evidence.append(
                ChromeNodeEvidence(
                    terminalTextLeaves:
                        terminalTextLeaves,
                    isQuotedBoundary: false
                )
            )
        }
        return resolveChromeNodeEvidence(
            evidence,
            composeFrame: composeFrame,
            userDraft: userDraft,
            defaultHeight: defaultHeight,
            directChildCount:
                directChildren.totalChildCount ??
                directChildren.evidence.count,
            visitedNodeCount:
                authoredStructure.visitedNodeCount,
            exhaustedNodeBudget: false
        )
    }

    fileprivate static func resolveChromeNodeEvidence(
        _ evidence: [ChromeNodeEvidence],
        composeFrame: CGRect,
        userDraft: String,
        defaultHeight: CGFloat,
        directChildCount: Int,
        visitedNodeCount: Int,
        exhaustedNodeBudget: Bool
    ) -> ChromeChildCaretResolution {
        let lastDraftLine = lastLogicalLine(in: userDraft)
        let trailingLineBreakCount = userDraft.reversed().prefix(while: \.isNewline).count
        let lineRequiringGeometry: String
        if trailingLineBreakCount == 1 {
            lineRequiringGeometry = lastLogicalLine(in: String(userDraft.dropLast()))
        } else {
            lineRequiringGeometry = lastDraftLine
        }
        let comparableLineRequiringGeometry = comparableChromeText(lineRequiringGeometry)
        let maxSingleLineHeight = max(defaultHeight * 1.8, defaultHeight + 6)
        var eligibleLeaves: [ChromeTextLeaf] = []
        var lastMatchingLeafIndex: Int?
        var sawMultilineMatchingLeaf = false
        #if DEBUG
        var stoppedAtQuotedBoundary = false
        #endif

        for child in evidence {
            if child.isQuotedBoundary {
                #if DEBUG
                stoppedAtQuotedBoundary = true
                #endif
                break
            }
            for leaf in child.terminalTextLeaves {
                eligibleLeaves.append(leaf)
                guard chromeLeafText(
                    leaf.text,
                    matchesLastDraftLine: comparableLineRequiringGeometry
                ) else {
                    continue
                }
                guard leaf.frame.height <= maxSingleLineHeight else {
                    sawMultilineMatchingLeaf = true
                    continue
                }
                lastMatchingLeafIndex = eligibleLeaves.index(before: eligibleLeaves.endIndex)
            }
        }

        #if DEBUG
        let commonFields: [String: String] = [
            "directChildCount": String(directChildCount),
            "visitedNodeCount": String(visitedNodeCount),
            "nodeBudgetExhausted": exhaustedNodeBudget ? "true" : "false",
            "stoppedAtQuotedBoundary": stoppedAtQuotedBoundary
                ? "true"
                : "false",
            "lastDraftLineLength": String(lastDraftLine.count),
            "trailingLineBreakCount": String(trailingLineBreakCount),
        ]
        #endif
        let candidateRect: CGRect
        let source: String
        #if DEBUG
        var fields = commonFields
        #endif
        if trailingLineBreakCount == 1,
           !comparableLineRequiringGeometry.isEmpty,
           let lastMatchingLeafIndex,
           lastMatchingLeafIndex == eligibleLeaves.indices.last,
           let terminalLeaf = eligibleLeaves.last {
            let lineAdvance = chromeCapturedLineAdvance(
                terminalLeafHeight: terminalLeaf.frame.height,
                defaultHeight: defaultHeight
            )
            candidateRect = CGRect(
                x: composeFrame.minX,
                y: terminalLeaf.frame.minY + lineAdvance,
                width: 0,
                height: terminalLeaf.frame.height
            )
            source = "chromeTrailingLineBreakFromTerminalLeaf"
            #if DEBUG
            fields["candidateRole"] = terminalLeaf.role
            fields["lineAdvance"] = String(format: "%.3f", lineAdvance)
            #endif
        } else if trailingLineBreakCount == 0,
                  let lastMatchingLeafIndex,
                  lastMatchingLeafIndex == eligibleLeaves.indices.last,
                  let lastMatchingLeaf = eligibleLeaves.last {
            candidateRect = CGRect(
                x: lastMatchingLeaf.frame.maxX,
                y: lastMatchingLeaf.frame.minY,
                width: 0,
                height: lastMatchingLeaf.frame.height
            )
            source = "chromeTerminalTextLeaf"
            #if DEBUG
            fields["candidateRole"] = lastMatchingLeaf.role
            fields["candidateTextLength"] = String(lastMatchingLeaf.text.count)
            #endif
        } else {
            let outcome = trailingLineBreakCount > 1
                ? "multipleTrailingLineBreaksUnsupported"
                : sawMultilineMatchingLeaf
                    ? "multilineLeafRejected"
                    : trailingLineBreakCount == 1
                        ? "terminalPrecedingLineProofMissing"
                        : "matchingLeafMissing"
            #if DEBUG
            return ChromeChildCaretResolution(
                caretRect: nil,
                source: nil,
                outcome: outcome,
                diagnosticFields: commonFields
            )
            #else
            return ChromeChildCaretResolution(
                caretRect: nil,
                source: nil,
                outcome: outcome
            )
            #endif
        }

        guard let caretRect = acceptedCaretRect(
            candidateRect,
            composeFrame: composeFrame
        ) else {
            #if DEBUG
            fields["caretRejection"] = caretRectRejectionReason(
                candidateRect,
                composeFrame: composeFrame
            ) ?? "rejected"
            return ChromeChildCaretResolution(
                caretRect: nil,
                source: nil,
                outcome: "candidateCaretRejected",
                diagnosticFields: fields
            )
            #else
            return ChromeChildCaretResolution(
                caretRect: nil,
                source: nil,
                outcome: "candidateCaretRejected"
            )
            #endif
        }
        #if DEBUG
        return ChromeChildCaretResolution(
            caretRect: caretRect,
            source: source,
            outcome: "accepted",
            diagnosticFields: fields
        )
        #else
        return ChromeChildCaretResolution(
            caretRect: caretRect,
            source: source,
            outcome: "accepted"
        )
        #endif
    }

    private static func lastLogicalLine(in draft: String) -> String {
        guard let newlineIndex = draft.lastIndex(where: \.isNewline) else {
            return draft
        }
        return String(draft[draft.index(after: newlineIndex)...])
    }

    private static func comparableChromeText(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func chromeLeafText(
        _ leafText: String,
        matchesLastDraftLine lastDraftLine: String
    ) -> Bool {
        let leaf = comparableChromeText(leafText)
        guard !leaf.isEmpty,
              !lastDraftLine.isEmpty else {
            return false
        }
        return SuggestionTextBytes.equals(
            leaf,
            lastDraftLine
        ) ||
            SuggestionTextBytes.hasSuffix(
                leaf,
                lastDraftLine
            ) ||
            SuggestionTextBytes.hasSuffix(
                lastDraftLine,
                leaf
            )
    }

    private static func chromeCapturedLineAdvance(
        terminalLeafHeight: CGFloat,
        defaultHeight: CGFloat
    ) -> CGFloat {
        let glyphHeight = max(terminalLeafHeight, defaultHeight)
        // The Gmail Chrome encyclopedia captures show 15–16 point glyph
        // frames advancing by 19–20 points across hard line breaks. Scaling
        // the captured interline gap from the live glyph height preserves the
        // relationship without trusting an unrelated empty AXGroup.
        let interlineGap = max(4, (glyphHeight * 0.25).rounded())
        return glyphHeight + interlineGap
    }

    fileprivate static func chromeEmptyComposeCaretRect(
        composeFrame: CGRect,
        defaultHeight: CGFloat
    ) -> CGRect {
        CGRect(
            x: composeFrame.minX,
            y: composeFrame.minY + chromeComposeTextTopInset,
            width: 0,
            height: defaultHeight
        )
    }

    private static func acceptedCaretRect(_ rect: CGRect, composeFrame: CGRect) -> CGRect? {
        if caretRectRejectionReason(rect, composeFrame: composeFrame) == nil {
            return rect
        }
        guard rect.isFiniteNonEmpty else {
            return nil
        }
        let edgeCaretRect = CGRect(
            x: rect.width == 0 ? rect.maxX : rect.minX,
            y: rect.minY,
            width: 0,
            height: rect.height
        )
        return caretRectRejectionReason(edgeCaretRect, composeFrame: composeFrame) == nil
            ? edgeCaretRect
            : nil
    }

    private static func buildPlacement<Reader: AXReading>(
        caretRect: CGRect,
        composeFrame: CGRect,
        element: Reader.Element,
        reader: Reader
    ) -> SuggestionPlacement? {
        guard composeFrame.maxX > caretRect.maxX else { return nil }

        let textStyle = resolvedTextStyle(
            textStyle(from: element, reader: reader),
            observedLineHeight: caretRect.height
        )
        let lineHeight = SurfaceAdapterPlacementMetrics.normalizedLineHeight(caretRectHeight: caretRect.height)
        return SuggestionPlacement(
            composeFrame: composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: max(0, composeFrame.maxX - caretRect.maxX),
            lineHeight: lineHeight,
            fontName: textStyle.fontName,
            fontSize: textStyle.fontSize
        )
    }

    private static func buildExtraction<Reader: AXReading>(
        caretRect: CGRect,
        composeFrame: CGRect,
        element: Reader.Element,
        reader: Reader,
        source: String
    ) -> Extraction? {
        guard let placement = buildPlacement(
            caretRect: caretRect,
            composeFrame: composeFrame,
            element: element,
            reader: reader
        ) else {
            return nil
        }
        return Extraction(placement: placement, source: source)
    }

    private enum SafariRangeEdge {
        case minX
        case maxX
    }

    private static func safariCaretRect(
        from rangeRect: CGRect,
        edge: SafariRangeEdge,
        lineZeroRect: CGRect?,
        composeFrame: CGRect
    ) -> CGRect? {
        let cursorX = edge == .minX ? rangeRect.minX : rangeRect.maxX
        guard let glyphRect = bottomAnchoredGlyphFrame(
            anchorRect: rangeRect,
            lineZeroRect: lineZeroRect,
            cursorX: cursorX
        ) else {
            return nil
        }
        return acceptedCaretRect(glyphRect, composeFrame: composeFrame)
    }

    private static func bottomAnchoredGlyphFrame(
        anchorRect: CGRect,
        lineZeroRect: CGRect?,
        cursorX: CGFloat
    ) -> CGRect? {
        guard anchorRect.height > 0,
              anchorRect.maxY.isFinite,
              cursorX.isFinite else {
            return nil
        }

        let canonicalGlyphHeight: CGFloat
        if let lineZeroRect,
           lineZeroRect.height > 0,
           lineZeroRect.height.isFinite {
            canonicalGlyphHeight = lineZeroRect.height
        } else {
            canonicalGlyphHeight = anchorRect.height
        }
        guard canonicalGlyphHeight > 0 else { return nil }

        let glyphTop = anchorRect.maxY - canonicalGlyphHeight
        guard glyphTop.isFinite else { return nil }
        return CGRect(x: cursorX, y: glyphTop, width: 0, height: canonicalGlyphHeight)
    }

    private static func caretRectRejectionReason(_ rect: CGRect, composeFrame: CGRect) -> String? {
        guard !rect.isNull,
              !rect.isInfinite,
              rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.size.width.isFinite,
              rect.size.height.isFinite,
              rect.height > 0,
              rect.width >= 0 else {
            return "invalidRect"
        }

        let maximumCaretWidth = SurfaceAdapterPlacementMetrics.maximumCaretProxyWidth(
            lineHeight: rect.height
        )
        guard rect.width <= maximumCaretWidth else {
            return "notCollapsedCaret"
        }

        let tolerance = SurfaceAdapterPlacementMetrics.frameTolerance(
            composeFrame: composeFrame,
            rect: rect
        )
        let expandedFrame = composeFrame.insetBy(dx: -tolerance, dy: -tolerance)
        return expandedFrame.intersects(rect) ? nil : "outsideComposeFrame"
    }

    private struct TextStyle: Equatable {
        let fontName: String?
        let fontSize: CGFloat?
    }

    private static func resolvedTextStyle(
        _ textStyle: TextStyle?,
        observedLineHeight: CGFloat?
    ) -> TextStyle {
        let fontSize = textStyle?.fontSize ??
            observedLineHeight.flatMap {
                AppKitSuggestionFontResolver.pointSizeFittingDefaultLineHeight(
                    fontName: textStyle?.fontName ?? GmailExtractionDefaults.defaultFontName,
                    lineHeight: $0
                )
            }
        let fontName = textStyle?.fontName ?? GmailExtractionDefaults.defaultFontName
        return TextStyle(fontName: fontName, fontSize: fontSize)
    }

    private static func textStyle<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> TextStyle? {
        textStyleFromAttributedString(element, reader: reader)
            ?? textStyleFromFontAttribute(element, reader: reader)
    }

    private static func textStyleFromAttributedString<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> TextStyle? {
        guard let selectedRange = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: GmailExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }
        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        guard let attributedString = reader.attributedString(
            for: CFRange(location: sampleLocation, length: 1),
            from: element,
            timeout: GmailExtractionDefaults.axGeometryTimeout
        ),
              attributedString.length > 0 else {
            return nil
        }

        if let font = attributedString.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            return textStyle(fontName: font.fontName, fontSize: font.pointSize)
        }

        var fontDictionary: NSDictionary?
        attributedString.enumerateAttributes(
            in: NSRange(location: 0, length: attributedString.length)
        ) { attributes, _, stop in
            for (key, value) in attributes where key.rawValue == "AXFont" {
                if let dictionary = value as? NSDictionary {
                    fontDictionary = dictionary
                    stop.pointee = true
                }
            }
        }
        guard let fontDictionary else { return nil }
        return textStyle(fromFontDictionary: fontDictionary)
    }

    private static func textStyleFromFontAttribute<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> TextStyle? {
        guard let fontDictionary = reader.fontDictionary(
            from: element,
            timeout: GmailExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }
        return textStyle(fromFontDictionary: fontDictionary)
    }

    private static func textStyle(fromFontDictionary fontDictionary: NSDictionary) -> TextStyle? {
        textStyle(
            fontName: fontDictionary["AXFontName"] as? String,
            fontSize: (fontDictionary["AXFontSize"] as? NSNumber).map { CGFloat(truncating: $0) }
        )
    }

    private static func textStyle(fontName: String?, fontSize: CGFloat?) -> TextStyle? {
        let trimmedFontName = fontName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedFontName = trimmedFontName?.isEmpty == false ? trimmedFontName : nil
        let normalizedFontSize = fontSize.flatMap { size -> CGFloat? in
            guard size.isFinite, size > 0 else { return nil }
            return size
        }
        guard normalizedFontName != nil || normalizedFontSize != nil else { return nil }
        return TextStyle(fontName: normalizedFontName, fontSize: normalizedFontSize)
    }
}

@_spi(Validation) public struct GmailChromePlacementLeafEvidence: Equatable, Sendable {
    public let role: String
    public let text: String
    public let frame: CGRect

    public init(role: String, text: String, frame: CGRect) {
        self.role = role
        self.text = text
        self.frame = frame
    }
}

@_spi(Validation) public struct GmailChromePlacementNodeEvidence: Equatable, Sendable {
    public let role: String
    public let text: String
    public let frame: CGRect?
    public let leaves: [GmailChromePlacementLeafEvidence]
    public let isQuotedBoundary: Bool

    public init(
        role: String,
        text: String,
        frame: CGRect?,
        leaves: [GmailChromePlacementLeafEvidence],
        isQuotedBoundary: Bool = false
    ) {
        self.role = role
        self.text = text
        self.frame = frame
        self.leaves = leaves
        self.isQuotedBoundary = isQuotedBoundary
    }
}

@_spi(Validation) public struct GmailChromePlacementValidationResult: Equatable, Sendable {
    public let caretRect: CGRect?
    public let source: String?
    public let outcome: String
}

@_spi(Validation) public enum GmailChromePlacementValidation {
    public static func emptyComposeCaretRect(
        composeFrame: CGRect,
        defaultHeight: CGFloat = 14
    ) -> CGRect {
        GmailPlacementExtractor.chromeEmptyComposeCaretRect(
            composeFrame: composeFrame,
            defaultHeight: defaultHeight
        )
    }

    public static func resolve(
        evidence: [GmailChromePlacementNodeEvidence],
        composeFrame: CGRect,
        userDraft: String,
        defaultHeight: CGFloat = 14
    ) -> GmailChromePlacementValidationResult {
        let resolved = GmailPlacementExtractor.resolveChromeNodeEvidence(
            evidence.map { node in
                GmailPlacementExtractor.ChromeNodeEvidence(
                    terminalTextLeaves: node.leaves.map { leaf in
                        GmailPlacementExtractor.ChromeTextLeaf(
                            role: leaf.role,
                            text: leaf.text,
                            frame: leaf.frame
                        )
                    },
                    isQuotedBoundary: node.isQuotedBoundary
                )
            },
            composeFrame: composeFrame,
            userDraft: userDraft,
            defaultHeight: defaultHeight,
            directChildCount: evidence.count,
            visitedNodeCount: evidence.count + evidence.reduce(0) { $0 + $1.leaves.count },
            exhaustedNodeBudget: false
        )
        return GmailChromePlacementValidationResult(
            caretRect: resolved.caretRect,
            source: resolved.source,
            outcome: resolved.outcome
        )
    }
}

private extension CGRect {
    var isFiniteNonEmpty: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width > 0 &&
            height > 0
    }
}
