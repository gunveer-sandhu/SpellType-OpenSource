import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct SlackGhostPlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: SlackFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: SlackComposeTextRange,
        reader: Reader
    ) -> SuggestionPlacement? {
        var diagnostics = PlacementExtractionDiagnostics()
        var fallbackEdgeCandidate: (rect: CGRect, source: String)?
        guard selectedRange.length == 0 else {
            diagnostics.appendAttempt(
                source: "selectedTextRange",
                inputRange: selectedRange,
                rect: nil,
                rejectionReason: "selectionNotCollapsed"
            )
            diagnostics.recordFailure(
                selectedRange: selectedRange,
                composeFrame: candidate.frame
            )
            return nil
        }

        let markerRect = reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: SlackExtractionDefaults.axGeometryTimeout
        )
        if let markerRect {
            if let rejectionReason = caretRectRejectionReason(markerRect, composeFrame: candidate.frame) {
                diagnostics.appendAttempt(
                    source: "selectedTextMarkerRange",
                    inputRange: selectedRange,
                    rect: markerRect,
                    rejectionReason: rejectionReason
                )
                if rejectionReason == "notCollapsedCaret",
                   let edgeCaretRect = edgeCaretRect(from: markerRect, selectedRange: selectedRange),
                   caretRectRejectionReason(edgeCaretRect, composeFrame: candidate.frame) == nil {
                    if selectedRange.location == 0 {
                        return recordAndBuildPlacement(
                            caretRect: edgeCaretRect,
                            source: "selectedTextMarkerRangeEdge",
                            selectedRange: selectedRange,
                            composeFrame: candidate.frame,
                            diagnostics: diagnostics,
                            element: candidate.element,
                            reader: reader
                        )
                    }
                    fallbackEdgeCandidate = (edgeCaretRect, "selectedTextMarkerRangeEdge")
                }
            } else {
                return recordAndBuildPlacement(
                    caretRect: markerRect,
                    source: "selectedTextMarkerRange",
                    selectedRange: selectedRange,
                    composeFrame: candidate.frame,
                    diagnostics: diagnostics,
                    element: candidate.element,
                    reader: reader
                )
            }
        } else {
            diagnostics.appendAttempt(
                source: "selectedTextMarkerRange",
                inputRange: selectedRange,
                rect: nil,
                rejectionReason: "missing"
            )
        }

        let range = CFRange(location: selectedRange.location, length: selectedRange.length)
        let rangeRect = reader.boundsForTextRange(
            range,
            from: candidate.element,
            timeout: SlackExtractionDefaults.axGeometryTimeout
        )
        if let rangeRect {
            if let rejectionReason = caretRectRejectionReason(rangeRect, composeFrame: candidate.frame) {
                diagnostics.appendAttempt(
                    source: "selectedTextRange",
                    inputRange: selectedRange,
                    rect: rangeRect,
                    rejectionReason: rejectionReason
                )
                if rejectionReason == "notCollapsedCaret",
                   let edgeCaretRect = edgeCaretRect(from: rangeRect, selectedRange: selectedRange),
                   caretRectRejectionReason(edgeCaretRect, composeFrame: candidate.frame) == nil {
                    if selectedRange.location == 0 {
                        return recordAndBuildPlacement(
                            caretRect: edgeCaretRect,
                            source: "selectedTextRangeEdge",
                            selectedRange: selectedRange,
                            composeFrame: candidate.frame,
                            diagnostics: diagnostics,
                            element: candidate.element,
                            reader: reader
                        )
                    }
                    if fallbackEdgeCandidate == nil {
                        fallbackEdgeCandidate = (edgeCaretRect, "selectedTextRangeEdge")
                    }
                }
            } else {
                return recordAndBuildPlacement(
                    caretRect: rangeRect,
                    source: "selectedTextRange",
                    selectedRange: selectedRange,
                    composeFrame: candidate.frame,
                    diagnostics: diagnostics,
                    element: candidate.element,
                    reader: reader
                )
            }
        } else {
            diagnostics.appendAttempt(
                source: "selectedTextRange",
                inputRange: selectedRange,
                rect: nil,
                rejectionReason: "missing"
            )
        }

        if selectedRange.location > 0 {
            let previousCharacterRange = SlackComposeTextRange(
                location: selectedRange.location - 1,
                length: 1
            )
            let previousRect = reader.boundsForTextRange(
                CFRange(location: previousCharacterRange.location, length: previousCharacterRange.length),
                from: candidate.element,
                timeout: SlackExtractionDefaults.axGeometryTimeout
            )
            if let previousRect {
                let caretRect = trailingCaretRect(from: previousRect)
                if let rejectionReason = caretRectRejectionReason(caretRect, composeFrame: candidate.frame) {
                    diagnostics.appendAttempt(
                        source: "previousCharacterRange",
                        inputRange: previousCharacterRange,
                        rect: caretRect,
                        rejectionReason: rejectionReason
                    )
                } else {
                    return recordAndBuildPlacement(
                        caretRect: caretRect,
                        source: "previousCharacterRange",
                        selectedRange: selectedRange,
                        composeFrame: candidate.frame,
                        diagnostics: diagnostics,
                        element: candidate.element,
                        reader: reader
                    )
                }
            } else {
                diagnostics.appendAttempt(
                    source: "previousCharacterRange",
                    inputRange: previousCharacterRange,
                    rect: nil,
                    rejectionReason: "missing"
                )
            }
        }

        if let fallbackEdgeCandidate {
            return recordAndBuildPlacement(
                caretRect: fallbackEdgeCandidate.rect,
                source: fallbackEdgeCandidate.source,
                selectedRange: selectedRange,
                composeFrame: candidate.frame,
                diagnostics: diagnostics,
                element: candidate.element,
                reader: reader
            )
        }

        diagnostics.recordFailure(
            selectedRange: selectedRange,
            composeFrame: candidate.frame
        )
        return nil
    }

    private static func recordAndBuildPlacement<Reader: AXReading>(
        caretRect: CGRect,
        source: String,
        selectedRange: SlackComposeTextRange,
        composeFrame: CGRect,
        diagnostics: PlacementExtractionDiagnostics,
        element: Reader.Element,
        reader: Reader
    ) -> SuggestionPlacement {
        let textStyle = resolvedTextStyle(
            textStyle(from: element, reader: reader),
            observedLineHeight: caretRect.height
        )

        let lineHeight = SlackExtractionDefaults.normalizedLineHeightResolution(
            caretRectHeight: caretRect.height,
            fontSize: textStyle.fontSize
        )
        let placement = SuggestionPlacement(
            composeFrame: composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: max(0, composeFrame.maxX - caretRect.maxX),
            lineHeight: lineHeight.resolvedLineHeight,
            fontName: textStyle.fontName,
            fontSize: textStyle.fontSize
        )
        diagnostics.recordReady(
            selectedRange: selectedRange,
            composeFrame: composeFrame,
            source: source,
            placement: placement,
            textStyle: textStyle.report,
            lineHeight: lineHeight
        )
        return placement
    }

    private struct PlacementExtractionDiagnostics {
        #if DEBUG
        private var attempts: [SlackPlacementExtractionAttemptReport] = []

        mutating func appendAttempt(
            source: String,
            inputRange: SlackComposeTextRange,
            rect: CGRect?,
            rejectionReason: String?
        ) {
            attempts.append(SlackPlacementExtractionAttemptReport(
                source: source,
                inputRange: inputRange,
                rect: rect,
                rejectionReason: rejectionReason
            ))
        }

        func recordReady(
            selectedRange: SlackComposeTextRange,
            composeFrame: CGRect,
            source: String,
            placement: SuggestionPlacement,
            textStyle: SlackTextStyleResolutionReport,
            lineHeight: SlackLineHeightResolution
        ) {
            SlackSurfaceDiagnostics.recordPlacementExtraction(SlackPlacementExtractionReport(
                selectedRange: selectedRange,
                composeFrame: composeFrame,
                outcome: "ready",
                source: source,
                placement: placement,
                textStyle: textStyle,
                lineHeight: lineHeight,
                attempts: attempts
            ))
        }

        func recordFailure(
            selectedRange: SlackComposeTextRange,
            composeFrame: CGRect
        ) {
            SlackSurfaceDiagnostics.recordPlacementExtraction(SlackPlacementExtractionReport(
                selectedRange: selectedRange,
                composeFrame: composeFrame,
                outcome: "failed",
                source: nil,
                placement: nil,
                textStyle: nil,
                lineHeight: nil,
                attempts: attempts
            ))
        }
        #else
        mutating func appendAttempt(
            source: String,
            inputRange: SlackComposeTextRange,
            rect: CGRect?,
            rejectionReason: String?
        ) {
            _ = source
            _ = inputRange
            _ = rect
            _ = rejectionReason
        }

        func recordReady(
            selectedRange: SlackComposeTextRange,
            composeFrame: CGRect,
            source: String,
            placement: SuggestionPlacement,
            textStyle: SlackTextStyleResolutionReport,
            lineHeight: SlackLineHeightResolution
        ) {
            _ = selectedRange
            _ = composeFrame
            _ = source
            _ = placement
            _ = textStyle
            _ = lineHeight
        }

        func recordFailure(
            selectedRange: SlackComposeTextRange,
            composeFrame: CGRect
        ) {
            _ = selectedRange
            _ = composeFrame
        }
        #endif
    }

    private struct TextStyle: Equatable {
        let fontName: String?
        let fontSize: CGFloat?
        let source: String
    }

    private struct ResolvedTextStyle: Equatable {
        let fontName: String?
        let fontSize: CGFloat?
        let report: SlackTextStyleResolutionReport
    }

    private static func resolvedTextStyle(
        _ textStyle: TextStyle?,
        observedLineHeight: CGFloat
    ) -> ResolvedTextStyle {
        let inferredFontSize = AppKitSuggestionFontResolver.pointSizeFittingDefaultLineHeight(
            fontName: textStyle?.fontName,
            lineHeight: observedLineHeight
        )
        let fontSize = textStyle?.fontSize ?? inferredFontSize ?? NSFont.systemFontSize
        let fontName = textStyle?.fontName ?? NSFont.systemFont(ofSize: fontSize).fontName
        let extractionSource = textStyle?.source ?? "fallback.systemFont"
        let fontSizeSource: String
        if textStyle?.fontSize != nil {
            fontSizeSource = extractionSource
        } else if inferredFontSize != nil {
            fontSizeSource = "observedCaretLineHeight"
        } else {
            fontSizeSource = "fallback.systemFontSize"
        }
        return ResolvedTextStyle(
            fontName: fontName,
            fontSize: fontSize,
            report: SlackTextStyleResolutionReport(
                extractionSource: extractionSource,
                rawFontName: textStyle?.fontName,
                rawFontSize: textStyle?.fontSize,
                resolvedFontName: fontName,
                resolvedFontSize: fontSize,
                fontNameSource: textStyle?.fontName == nil ? "fallback.systemFontName" : extractionSource,
                fontSizeSource: fontSizeSource
            )
        )
    }

    private static func caretRectRejectionReason(_ rect: CGRect, composeFrame: CGRect) -> String? {
        guard !rect.isNull,
              !rect.isInfinite,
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

    private static func trailingCaretRect(from characterRect: CGRect) -> CGRect {
        CGRect(
            x: characterRect.maxX,
            y: characterRect.minY,
            width: 0,
            height: characterRect.height
        )
    }

    private static func edgeCaretRect(
        from rangeRect: CGRect,
        selectedRange: SlackComposeTextRange
    ) -> CGRect? {
        guard selectedRange.length == 0 else { return nil }
        let x = selectedRange.location == 0 ? rangeRect.minX : rangeRect.maxX
        return CGRect(
            x: x,
            y: rangeRect.minY,
            width: 0,
            height: rangeRect.height
        )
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
        guard let attributedString = attributedStringNearCaret(element, reader: reader),
              attributedString.length > 0 else {
            return nil
        }

        if let font = attributedString.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
            return textStyle(
                fontName: font.fontName,
                fontSize: font.pointSize,
                source: "attributedString.font"
            )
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
        return textStyle(
            fromFontDictionary: fontDictionary,
            source: "attributedString.AXFont"
        )
    }

    private static func attributedStringNearCaret<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> NSAttributedString? {
        guard let selectedRange = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: SlackExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }

        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        let sampleRange = CFRange(location: sampleLocation, length: 1)
        return reader.attributedString(
            for: sampleRange,
            from: element,
            timeout: SlackExtractionDefaults.axGeometryTimeout
        )
    }

    private static func textStyleFromFontAttribute<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> TextStyle? {
        guard let fontDictionary = reader.fontDictionary(
            from: element,
            timeout: SlackExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }

        return textStyle(
            fromFontDictionary: fontDictionary,
            source: "element.AXFont"
        )
    }

    private static func textStyle(
        fromFontDictionary fontDictionary: NSDictionary,
        source: String
    ) -> TextStyle? {
        let fontName = fontDictionary["AXFontName"] as? String
        let fontSize = (fontDictionary["AXFontSize"] as? NSNumber).map { CGFloat(truncating: $0) }
        return textStyle(fontName: fontName, fontSize: fontSize, source: source)
    }

    private static func textStyle(
        fontName: String?,
        fontSize: CGFloat?,
        source: String
    ) -> TextStyle? {
        let trimmedFontName = fontName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedFontName = trimmedFontName?.isEmpty == false ? trimmedFontName : nil
        let normalizedFontSize = fontSize.flatMap { size -> CGFloat? in
            guard size.isFinite, size > 0 else { return nil }
            return size
        }
        guard normalizedFontName != nil || normalizedFontSize != nil else { return nil }
        return TextStyle(
            fontName: normalizedFontName,
            fontSize: normalizedFontSize,
            source: source
        )
    }
}

#if DEBUG
@_spi(Validation) public enum SlackPlacementExtractionProbe {
    public static func extract(
        composeFrame: CGRect,
        selectedRangeLocation: Int,
        selectedRangeLength: Int,
        selectedMarkerRangeBounds: CGRect?,
        selectedTextRangeBounds: CGRect?,
        previousCharacterBounds: CGRect?
    ) -> SuggestionPlacement? {
        let selectedRange = SlackComposeTextRange(
            location: selectedRangeLocation,
            length: selectedRangeLength
        )
        let reader = ProbeReader(
            selectedRange: CFRange(
                location: selectedRangeLocation,
                length: selectedRangeLength
            ),
            selectedMarkerRangeBounds: selectedMarkerRangeBounds,
            selectedTextRangeBounds: selectedTextRangeBounds,
            previousCharacterBounds: previousCharacterBounds
        )
        let candidate = SlackFocusedEditableFinder.FocusedEditableCandidate(
            element: ProbeReader.element,
            role: "AXTextArea",
            description: "Message to validation",
            frame: composeFrame,
            chromeAXNodeID: "validation-compose"
        )
        return SlackGhostPlacementExtractor.extract(
            from: candidate,
            selectedRange: selectedRange,
            reader: reader
        )
    }

    private struct ProbeReader: AXReading {
        typealias Element = Int

        static let element = 1

        let selectedRange: CFRange
        let selectedMarkerRangeBounds: CGRect?
        let selectedTextRangeBounds: CGRect?
        let previousCharacterBounds: CGRect?

        func children(of element: Int, timeout: Float) -> [Int]? {
            _ = element
            _ = timeout
            return nil
        }

        func elementAttribute(_ attribute: String, from element: Int, timeout: Float) -> Int? {
            _ = attribute
            _ = element
            _ = timeout
            return nil
        }

        func stringAttribute(_ attribute: String, from element: Int, timeout: Float) -> String? {
            _ = attribute
            _ = element
            _ = timeout
            return nil
        }

        func stringListAttribute(_ attribute: String, from element: Int, timeout: Float) -> [String]? {
            _ = attribute
            _ = element
            _ = timeout
            return nil
        }

        func boolAttribute(_ attribute: String, from element: Int, timeout: Float) -> Bool? {
            _ = attribute
            _ = element
            _ = timeout
            return nil
        }

        func frame(of element: Int, timeout: Float) -> CGRect? {
            _ = element
            _ = timeout
            return nil
        }

        func textRangeAttribute(_ attribute: String, from element: Int, timeout: Float) -> CFRange? {
            _ = element
            _ = timeout
            guard attribute == kAXSelectedTextRangeAttribute as String else { return nil }
            return selectedRange
        }

        func selectedTextMarkerRangeBounds(from element: Int, timeout: Float) -> CGRect? {
            _ = element
            _ = timeout
            return selectedMarkerRangeBounds
        }

        func boundsForTextRange(_ range: CFRange, from element: Int, timeout: Float) -> CGRect? {
            _ = element
            _ = timeout
            if range.location == selectedRange.location,
               range.length == selectedRange.length {
                return selectedTextRangeBounds
            }
            if range.location == selectedRange.location - 1,
               range.length == 1 {
                return previousCharacterBounds
            }
            return nil
        }

        func attributedString(for range: CFRange, from element: Int, timeout: Float) -> NSAttributedString? {
            _ = range
            _ = element
            _ = timeout
            return nil
        }

        func fontDictionary(from element: Int, timeout: Float) -> NSDictionary? {
            _ = element
            _ = timeout
            return nil
        }
    }
}
#endif
