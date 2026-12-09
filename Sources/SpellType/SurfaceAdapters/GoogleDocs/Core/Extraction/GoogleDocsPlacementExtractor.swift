import AppKit
import ApplicationServices
import CoreText
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

struct GoogleDocsPlacementExtraction: Equatable {
    let placement: SuggestionPlacement
    let source: String
    let fontSizeSource: GoogleDocsPlacementFontSizeSource
    #if DEBUG
    let metricsProof: GoogleDocsPlacementMetricsProof?
    let terminalParagraphEvidence:
        GoogleDocsTerminalParagraphPlacementEvidence?
    #endif

    init(
        placement: SuggestionPlacement,
        source: String,
        fontSizeSource: GoogleDocsPlacementFontSizeSource
    ) {
        self.placement = placement
        self.source = source
        self.fontSizeSource = fontSizeSource
        #if DEBUG
        self.metricsProof = nil
        self.terminalParagraphEvidence = nil
        #endif
    }

    #if DEBUG
    init(
        placement: SuggestionPlacement,
        source: String,
        fontSizeSource: GoogleDocsPlacementFontSizeSource,
        metricsProof: GoogleDocsPlacementMetricsProof?,
        terminalParagraphEvidence:
            GoogleDocsTerminalParagraphPlacementEvidence? = nil
    ) {
        self.placement = placement
        self.source = source
        self.fontSizeSource = fontSizeSource
        self.metricsProof = metricsProof
        self.terminalParagraphEvidence = terminalParagraphEvidence
    }
    #endif
}

struct GoogleDocsPlacementMetricsProof: Equatable {
    let physicalProfile: String
    let hiddenInlineWidth: CGFloat
    let expectedHiddenInlineWidth: CGFloat
    let currentLineWidth: CGFloat
    let inferredLineLeft: CGFloat
    let inferredLineRight: CGFloat
    let standardLineLeft: CGFloat
    let standardLineRight: CGFloat
    let lineLeftError: CGFloat
    let paragraphColumnWidth: CGFloat
    let paragraphCurrentLineObservedWidth: CGFloat
    let paragraphPriorLineRightEdgeError: CGFloat
    let paragraphUsedPriorLineRightEdge: Bool
    let pageFrame: CGRect
    let remainingInlineWidth: CGFloat
}

struct GoogleDocsTerminalParagraphPlacementEvidence: Equatable {
    let rendererFontName: String
    let rendererFontSize: CGFloat
    let rendererDefaultLineHeight: CGFloat
    let rendererCaretLineHeightError: CGFloat
    let hostAttributedFontSize: CGFloat
    let hostAttributedFontSizeError: CGFloat
    let currentHostWidth: CGFloat
    let currentRendererWidth: CGFloat
    let currentWidthError: CGFloat
    let currentHiddenOriginX: CGFloat
    let hiddenToVisibleX: CGFloat
    let priorCandidateFragmentCount: Int
    let priorValidatedFragmentCount: Int
    let excludedPriorOriginMismatchCount: Int
    let maximumPriorOriginDelta: CGFloat
    let maximumPriorWidthError: CGFloat
    let priorRightEdgeSpread: CGFloat
    let inferredLineRight: CGFloat
    let maximumFinalVisibleGeometryDelta: CGFloat
    let remainingInlineWidth: CGFloat
}

enum GoogleDocsNativePlacementRejectionReason: String, Equatable {
    case invalidSelection
    case missingCaretGeometry
    case caretOutsideComposeFrame
    case caretOutsideVisibleCanvas
}

struct GoogleDocsNativePlacementRejection {
    let reason: GoogleDocsNativePlacementRejectionReason
    let caretLineHeight: CGFloat?
    let caretRect: CGRect?

    init(
        reason: GoogleDocsNativePlacementRejectionReason,
        caretLineHeight: CGFloat?,
        caretRect: CGRect?
    ) {
        self.reason = reason
        self.caretLineHeight = caretLineHeight
        self.caretRect = caretRect
    }
}

@_spi(Validation) public enum GoogleDocsPlacementFontSizeSource: String, Sendable {
    case widthCalibration
    case toolbarSelection
    case toolbarStyle
    case hostTerminalParagraphMetric
    case pasteProofCache
    case provisionalVisualSize
    case unresolved
}

private struct GoogleDocsFontCalibrationCandidate {
    let suffixIndex: Int
    let startsAtParagraphStart: Bool
    let fontSize: CGFloat
    let defaultLineHeight: CGFloat
    let lineHeightError: CGFloat
}

private struct GoogleDocsFontCalibrationSuffixes {
    let values: [GoogleDocsFontCalibrationSuffix]
    let currentTokenStartIndex: Int?
    let hasExactSuffixWindow: Bool
}

private struct GoogleDocsFontCalibrationSuffix {
    let text: String
    let startsAtParagraphStart: Bool
}

/// Produces placement from a host's native caret geometry.
enum GoogleDocsNativePlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String? = nil,
        documentSelectedRange: GoogleDocsTextRange? = nil,
        rejection: inout GoogleDocsNativePlacementRejection?,
        reader: Reader
    ) -> GoogleDocsPlacementExtraction? {
        guard selectedRange.length == 0,
              selectedRange.location >= 0 else {
            rejection = GoogleDocsNativePlacementRejection(
                reason: .invalidSelection,
                caretLineHeight: nil,
                caretRect: nil
            )
            return nil
        }

        if let caretElement = candidate.caretElement,
           let caretFrame = reader.frame(
                of: caretElement,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
           ),
           let caretRect = acceptedCaretRect(caretFrame, composeFrame: candidate.composeFrame) {
            return buildExtraction(
                caretRect: caretRect,
                candidate: candidate,
                selectedRange: documentSelectedRange ?? selectedRange,
                documentText: documentText,
                rejection: &rejection,
                reader: reader,
                source: "kixCurrentUserCursorCaret"
            )
        }

        if let markerRect = reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
        ),
           let caretRect = acceptedCaretRect(markerRect, composeFrame: candidate.composeFrame) {
            return buildExtraction(
                caretRect: caretRect,
                candidate: candidate,
                selectedRange: documentSelectedRange ?? selectedRange,
                documentText: documentText,
                rejection: &rejection,
                reader: reader,
                source: "selectedTextMarkerRange"
            )
        }

        rejection = GoogleDocsNativePlacementRejection(
            reason: .missingCaretGeometry,
            caretLineHeight: nil,
            caretRect: nil
        )
        return nil
    }

    private static func buildExtraction<Reader: AXReading>(
        caretRect: CGRect,
        candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String?,
        rejection: inout GoogleDocsNativePlacementRejection?,
        reader: Reader,
        source: String
    ) -> GoogleDocsPlacementExtraction? {
        func reject(_ reason: GoogleDocsNativePlacementRejectionReason) {
            rejection = GoogleDocsNativePlacementRejection(
                reason: reason,
                caretLineHeight: caretRect.height,
                caretRect: caretRect
            )
        }

        guard candidate.composeFrame.maxX > caretRect.maxX else {
            reject(.caretOutsideComposeFrame)
            return nil
        }

        let pageFrame = pageContentFrame(candidate: candidate, reader: reader)
        let visibleCanvasRightEdge =
            pageFrame?.maxX ?? candidate.composeFrame.maxX
        let lineLeftEdge = pageFrame?.minX ?? candidate.composeFrame.minX
        guard visibleCanvasRightEdge > caretRect.maxX else {
            reject(.caretOutsideVisibleCanvas)
            return nil
        }

        let lineHeight = caretRect.height
        let fontName = GoogleDocsExtractionDefaults.fallbackFontName
        let fontSize = calibratedFontSize(
            documentText: documentText,
            selectedRange: selectedRange,
            caretRect: caretRect,
            lineLeftEdge: lineLeftEdge,
            lineWidth: visibleCanvasRightEdge - lineLeftEdge,
            lineHeight: lineHeight,
            fontName: fontName,
            allowsRecentSuffixWindow: true
        )
        return GoogleDocsPlacementExtraction(
            placement: SuggestionPlacement(
                composeFrame: candidate.composeFrame,
                caretRect: caretRect,
                remainingInlineWidth: max(
                    0,
                    visibleCanvasRightEdge - caretRect.maxX
                ),
                lineHeight: lineHeight,
                fontName: fontName,
                fontSize: fontSize
            ),
            source: source,
            fontSizeSource: fontSize == nil ? .unresolved : .widthCalibration
        )
    }

    private static func pageContentFrame<Reader: AXReading>(
        candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> CGRect? {
        guard let pageContentElement = candidate.pageContentElement,
              let pageFrame = reader.frame(
                of: pageContentElement,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
              ),
              pageFrame.isFiniteNonEmpty else {
            return nil
        }
        return pageFrame
    }

    private static func calibratedFontSize(
        documentText: String?,
        selectedRange: GoogleDocsTextRange,
        caretRect: CGRect,
        lineLeftEdge: CGFloat,
        lineWidth: CGFloat,
        lineHeight: CGFloat,
        fontName: String,
        allowsRecentSuffixWindow: Bool
    ) -> CGFloat? {
        guard let documentText,
              selectedRange.length == 0,
              lineHeight.isFinite,
              lineHeight > 0 else {
            return nil
        }
        let targetWidth = caretRect.minX - lineLeftEdge
        guard targetWidth.isFinite,
              targetWidth > 0,
              lineWidth.isFinite,
              lineWidth > 0,
              let paragraphPrefix = paragraphPrefixBeforeCaret(
                in: documentText,
                selectedRange: selectedRange
              ),
              !paragraphPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        var provisionalCandidates: [GoogleDocsFontCalibrationCandidate] = []
        let suffixes = calibrationSuffixes(
            from: paragraphPrefix,
            allowsRecentSuffixWindow: allowsRecentSuffixWindow
        )
        for (suffixIndex, suffix) in suffixes.values.enumerated() {
            guard let fontSize = fontSizeMatchingWidth(
                suffix.text,
                targetWidth: targetWidth,
                fontName: fontName,
                lineHeight: lineHeight
            ),
                  let font = NSFont(name: fontName, size: fontSize) else {
                continue
            }
            let defaultLineHeight = NSLayoutManager().defaultLineHeight(for: font)
            guard defaultLineHeight.isFinite,
                  defaultLineHeight > 0,
                  isPlausibleCalibratedFont(
                    defaultLineHeight: defaultLineHeight,
                    observedLineHeight: lineHeight
                  ) else {
                continue
            }
            guard SuggestionTextBytes.equals(
                wrappedLineSuffix(
                    in: paragraphPrefix,
                    fontName: fontName,
                    fontSize: fontSize,
                    lineWidth: lineWidth
                ),
                suffix.text
            ) else {
                continue
            }
            let lineHeightError = abs(defaultLineHeight - lineHeight)
            provisionalCandidates.append(
                GoogleDocsFontCalibrationCandidate(
                    suffixIndex: suffixIndex,
                    startsAtParagraphStart: suffix.startsAtParagraphStart,
                    fontSize: fontSize,
                    defaultLineHeight: defaultLineHeight,
                    lineHeightError: lineHeightError
                )
            )
        }
        guard !provisionalCandidates.isEmpty else {
            return nil
        }
        if let first = provisionalCandidates.first,
           first.startsAtParagraphStart,
           measuredWidth(paragraphPrefix, fontName: fontName, fontSize: first.fontSize) <= lineWidth {
            return first.fontSize
        }
        return selectedCalibrationFontSize(
            from: provisionalCandidates,
            currentTokenStartIndex: suffixes.currentTokenStartIndex,
            hasExactSuffixWindow: suffixes.hasExactSuffixWindow,
            observedLineHeight: lineHeight
        )
    }

    private static func selectedCalibrationFontSize(
        from candidates: [GoogleDocsFontCalibrationCandidate],
        currentTokenStartIndex: Int?,
        hasExactSuffixWindow: Bool,
        observedLineHeight: CGFloat
    ) -> CGFloat? {
        guard !candidates.isEmpty else {
            return nil
        }
        if hasExactSuffixWindow,
           let exactWindowFontSize = selectedExactWindowCalibrationFontSize(
            from: candidates,
            currentTokenStartIndex: currentTokenStartIndex,
            observedLineHeight: observedLineHeight
           ) {
            return exactWindowFontSize
        }
        var selected = candidates[0]
        for candidate in candidates.dropFirst() {
            let improvesOrTiesLineHeight = candidate.lineHeightError < selected.lineHeightError ||
                abs(candidate.lineHeightError - selected.lineHeightError) <= 0.25
            let allowedFontJump = max(1, selected.fontSize * 0.15)
            guard improvesOrTiesLineHeight,
                  candidate.fontSize - selected.fontSize <= allowedFontJump else {
                break
            }
            selected = candidate
        }
        return selected.fontSize
    }

    private static func wrappedLineSuffix(
        in text: String,
        fontName: String,
        fontSize: CGFloat,
        lineWidth: CGFloat
    ) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var currentLine = ""
        for word in words {
            let proposedLine = currentLine.isEmpty ? word : currentLine + " " + word
            if !currentLine.isEmpty,
               measuredWidth(proposedLine, fontName: fontName, fontSize: fontSize) > lineWidth {
                currentLine = word
            } else {
                currentLine = proposedLine
            }
            currentLine = characterWrappedLineSuffix(
                currentLine,
                fontName: fontName,
                fontSize: fontSize,
                lineWidth: lineWidth
            )
        }
        return currentLine
    }

    private static func characterWrappedLineSuffix(
        _ text: String,
        fontName: String,
        fontSize: CGFloat,
        lineWidth: CGFloat
    ) -> String {
        var currentLine = ""
        for character in text {
            let proposedLine = currentLine + String(character)
            if !currentLine.isEmpty,
               measuredWidth(proposedLine, fontName: fontName, fontSize: fontSize) > lineWidth {
                currentLine = String(character)
            } else {
                currentLine = proposedLine
            }
        }
        return currentLine
    }

    private static func selectedExactWindowCalibrationFontSize(
        from candidates: [GoogleDocsFontCalibrationCandidate],
        currentTokenStartIndex: Int?,
        observedLineHeight: CGFloat
    ) -> CGFloat? {
        let first = candidates[0]
        guard first.suffixIndex == 0 else {
            return isStrongPrefixCalibratedFont(
                defaultLineHeight: first.defaultLineHeight,
                observedLineHeight: observedLineHeight
            ) ? first.fontSize : nil
        }
        if currentTokenStartIndex == 0,
           isStrongPrefixCalibratedFont(
            defaultLineHeight: first.defaultLineHeight,
            observedLineHeight: observedLineHeight
           ) {
            return first.fontSize
        }
        guard candidates.count > 1 else {
            return isStrongPrefixCalibratedFont(
                defaultLineHeight: first.defaultLineHeight,
                observedLineHeight: observedLineHeight
            ) ? first.fontSize : nil
        }
        guard let second = candidates.first(where: { $0.suffixIndex > first.suffixIndex }) else {
            return isStrongPrefixCalibratedFont(
                defaultLineHeight: first.defaultLineHeight,
                observedLineHeight: observedLineHeight
            ) ? first.fontSize : nil
        }
        let allowedFontJump = max(1, first.fontSize * 0.15)
        if second.fontSize - first.fontSize <= allowedFontJump,
           isStrongPrefixCalibratedFont(
            defaultLineHeight: second.defaultLineHeight,
            observedLineHeight: observedLineHeight
           ) {
            return second.fontSize
        }
        return isStrongPrefixCalibratedFont(
            defaultLineHeight: first.defaultLineHeight,
            observedLineHeight: observedLineHeight
        ) ? first.fontSize : nil
    }

    private static func isPlausibleCalibratedFont(
        defaultLineHeight: CGFloat,
        observedLineHeight: CGFloat
    ) -> Bool {
        guard observedLineHeight.isFinite,
              observedLineHeight > 0 else {
            return false
        }
        let floatingPointTolerance = max(defaultLineHeight.ulp, observedLineHeight.ulp) * 8
        guard defaultLineHeight <= observedLineHeight + floatingPointTolerance else {
            return false
        }
        let lineHeightError = abs(observedLineHeight - defaultLineHeight)
        return lineHeightError <= min(observedLineHeight, defaultLineHeight)
    }

    private static func isStrongPrefixCalibratedFont(
        defaultLineHeight: CGFloat,
        observedLineHeight: CGFloat
    ) -> Bool {
        defaultLineHeight > observedLineHeight - defaultLineHeight
    }

    private static func paragraphPrefixBeforeCaret(
        in documentText: String,
        selectedRange: GoogleDocsTextRange
    ) -> String? {
        guard selectedRange.location >= 0,
              selectedRange.location <= documentText.utf16.count else {
            return nil
        }
        let caretIndex = String.Index(utf16Offset: selectedRange.location, in: documentText)
        let prefix = String(documentText[..<caretIndex])
        guard let lineStart = prefix.lastIndex(where: { $0.isNewline }).map({
            prefix.index(after: $0)
        }) else {
            return prefix
        }
        return String(prefix[lineStart...])
    }

    private static func calibrationSuffixes(
        from paragraphPrefix: String,
        allowsRecentSuffixWindow: Bool
    ) -> GoogleDocsFontCalibrationSuffixes {
        let nonEmptyPrefix = paragraphPrefix.trimmingCharacters(in: .newlines)
        guard !nonEmptyPrefix.isEmpty else {
            return GoogleDocsFontCalibrationSuffixes(
                values: [],
                currentTokenStartIndex: nil,
                hasExactSuffixWindow: false
            )
        }

        var starts = [String.Index]()
        appendCalibrationStart(nonEmptyPrefix.startIndex, to: &starts)
        var index = nonEmptyPrefix.startIndex
        while index < nonEmptyPrefix.endIndex {
            let next = nonEmptyPrefix.index(after: index)
            if nonEmptyPrefix[index].isWhitespace,
               next < nonEmptyPrefix.endIndex {
                appendCalibrationStart(next, to: &starts)
            }
            index = next
        }

        let lastTokenStart: String.Index
        if let lastWhitespaceIndex = nonEmptyPrefix.indices.reversed().first(where: {
            nonEmptyPrefix[$0].isWhitespace
        }) {
            lastTokenStart = nonEmptyPrefix.index(after: lastWhitespaceIndex)
        } else {
            lastTokenStart = nonEmptyPrefix.startIndex
        }
        var tokenStartCount = starts.contains(lastTokenStart) ? 1 : 0
        index = lastTokenStart
        while index < nonEmptyPrefix.endIndex {
            if appendCalibrationStart(index, to: &starts) {
                tokenStartCount += 1
            }
            index = nonEmptyPrefix.index(after: index)
        }
        guard tokenStartCount <= GoogleDocsExtractionDefaults.fontCalibrationCandidateLimit else {
            return GoogleDocsFontCalibrationSuffixes(
                values: [],
                currentTokenStartIndex: nil,
                hasExactSuffixWindow: false
            )
        }
        guard starts.count <= GoogleDocsExtractionDefaults.fontCalibrationCandidateLimit ||
            allowsRecentSuffixWindow else {
            return GoogleDocsFontCalibrationSuffixes(
                values: [],
                currentTokenStartIndex: nil,
                hasExactSuffixWindow: false
            )
        }

        let hasExactSuffixWindow = starts.count ==
            GoogleDocsExtractionDefaults.fontCalibrationCandidateLimit
        if starts.count > GoogleDocsExtractionDefaults.fontCalibrationCandidateLimit {
            starts = Array(starts.suffix(GoogleDocsExtractionDefaults.fontCalibrationCandidateLimit))
        }

        var seen: [String] = []
        var currentTokenStartIndex: Int?
        var suffixes: [GoogleDocsFontCalibrationSuffix] = []
        for start in starts {
            let suffix = String(nonEmptyPrefix[start...])
            guard !suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !seen.contains(where: {
                    SuggestionTextBytes.equals($0, suffix)
                  }) else {
                continue
            }
            seen.append(suffix)
            if start == lastTokenStart {
                currentTokenStartIndex = suffixes.count
            }
            suffixes.append(
                GoogleDocsFontCalibrationSuffix(
                    text: suffix,
                    startsAtParagraphStart: start == nonEmptyPrefix.startIndex
                )
            )
        }
        return GoogleDocsFontCalibrationSuffixes(
            values: suffixes,
            currentTokenStartIndex: currentTokenStartIndex,
            hasExactSuffixWindow: hasExactSuffixWindow
        )
    }

    @discardableResult
    private static func appendCalibrationStart(
        _ index: String.Index,
        to starts: inout [String.Index]
    ) -> Bool {
        guard !starts.contains(index) else {
            return false
        }
        starts.append(index)
        return true
    }

    private static func fontSizeMatchingWidth(
        _ text: String,
        targetWidth: CGFloat,
        fontName: String,
        lineHeight: CGFloat
    ) -> CGFloat? {
        var low: CGFloat = 1
        var high = max(lineHeight, low)
        var expansionCount = 0
        while measuredWidth(text, fontName: fontName, fontSize: high) < targetWidth,
              expansionCount < GoogleDocsExtractionDefaults.fontCalibrationExpansionLimit {
            low = high
            high *= 2
            expansionCount += 1
        }
        guard measuredWidth(text, fontName: fontName, fontSize: high) >= targetWidth else {
            return nil
        }
        for _ in 0..<GoogleDocsExtractionDefaults.fontCalibrationBinarySearchIterations {
            let mid = (low + high) / 2
            if measuredWidth(text, fontName: fontName, fontSize: mid) < targetWidth {
                low = mid
            } else {
                high = mid
            }
        }
        return high.isFinite && high > 0 ? high : nil
    }

    private static func defaultLineHeight(
        fontName: String,
        fontSize: CGFloat
    ) -> CGFloat? {
        guard fontSize.isFinite,
              fontSize > 0 else {
            return nil
        }
        let font = NSFont(name: fontName, size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        return lineHeight.isFinite && lineHeight > 0 ? lineHeight : nil
    }

    private static func measuredWidth(
        _ text: String,
        fontName: String,
        fontSize: CGFloat
    ) -> CGFloat {
        let font = NSFont(name: fontName, size: fontSize) ?? NSFont.systemFont(ofSize: fontSize)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    private static func acceptedCaretRect(_ rect: CGRect, composeFrame: CGRect) -> CGRect? {
        guard caretRectRejectionReason(
            rect,
            composeFrame: composeFrame
        ) == nil else {
            return nil
        }
        return CGRect(
            x: rect.minX,
            y: rect.minY,
            width: 0,
            height: rect.height
        )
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
        guard rect.minY >= composeFrame.minY - rect.height,
              rect.maxY <= composeFrame.maxY + rect.height else {
            return "outsideVerticalBounds"
        }
        guard rect.minX >= composeFrame.minX - rect.height,
              rect.minX <= composeFrame.maxX + rect.height else {
            return "outsideHorizontalBounds"
        }
        // Saved host captures prove a 2 px kix caret. A collapsed text
        // marker may be zero-width; anything wider than the one-pixel capture
        // tolerance is a fragment/selection rectangle, not a caret.
        guard rect.width <= 3 else {
            return "notCollapsedCaret"
        }
        return nil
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
