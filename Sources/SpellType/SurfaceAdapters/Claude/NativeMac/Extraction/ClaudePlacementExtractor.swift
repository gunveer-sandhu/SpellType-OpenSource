import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct ClaudePlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        draft: String,
        selectedRange: ClaudeTextRange,
        reader: Reader
    ) -> SuggestionPlacement? {
        guard selectedRange.length == 0 else { return nil }
        let markerRect = selectedTextMarkerPlacementRect(
            candidate: candidate,
            reader: reader
        )
        var cachedRawTextStyle: TextStyle?
        return firstAcceptedPlacement(
            markerRect: markerRect,
            rangeRect: {
                selectedTextRangePlacementRect(
                    candidate: candidate,
                    selectedRange: selectedRange,
                    reader: reader
                )
            },
            placement: { placementRect in
                let rawTextStyle: TextStyle
                if let cachedRawTextStyle {
                    rawTextStyle = cachedRawTextStyle
                } else {
                    rawTextStyle = resolvedTextStyle(
                        textStyle(from: candidate.element, reader: reader)
                    )
                    cachedRawTextStyle = rawTextStyle
                }
                return placement(
                    from: placementRect,
                    rawTextStyle: rawTextStyle,
                    candidate: candidate,
                    draft: draft,
                    selectedRange: selectedRange,
                    reader: reader
                )
            }
        )
    }

    fileprivate static func firstAcceptedPlacement(
        markerRect: CGRect?,
        rangeRect: () -> CGRect?,
        placement: (CGRect) -> SuggestionPlacement?
    ) -> SuggestionPlacement? {
        if let markerRect,
           let markerPlacement = placement(markerRect) {
            return markerPlacement
        }

        // Keep the range read lazy so the successful marker path retains its
        // existing AX read count and latency. A rejected marker, however, must
        // not suppress an ordinary range that already reflects the live caret.
        guard let rangeRect = rangeRect() else { return nil }
        return placement(rangeRect)
    }

    private static func placement<Reader: AXReading>(
        from placementRect: CGRect,
        rawTextStyle: TextStyle,
        candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        draft: String,
        selectedRange: ClaudeTextRange,
        reader: Reader
    ) -> SuggestionPlacement? {
        let textStyle = visualTextStyle(
            base: rawTextStyle,
            candidate: candidate,
            draft: draft,
            selectedRange: selectedRange,
            lineRect: placementRect,
            reader: reader
        )
        return placement(
            from: placementRect,
            composeFrame: candidate.frame,
            draft: draft,
            selectedRange: selectedRange,
            textStyle: textStyle
        )
    }

    fileprivate static func placement(
        from placementRect: CGRect,
        composeFrame: CGRect,
        draft: String,
        selectedRange: ClaudeTextRange,
        textStyle: TextStyle
    ) -> SuggestionPlacement? {
        guard let resolvedPlacement = resolvedPlacement(
            from: placementRect,
            composeFrame: composeFrame,
            draft: draft,
            selectedRange: selectedRange,
            textStyle: textStyle
        ) else {
            return nil
        }
        let caretRect = resolvedPlacement.caretRect
        guard acceptedCaretRect(
            caretRect,
            composeFrame: composeFrame,
            lineRect: resolvedPlacement.lineRect
        ), composeFrame.maxX > caretRect.maxX else {
            return nil
        }

        let lineHeight = SurfaceAdapterPlacementMetrics.normalizedLineHeight(
            caretRectHeight: caretRect.height
        )
        #if DEBUG
        return SuggestionPlacement(
            composeFrame: composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: max(0, composeFrame.maxX - caretRect.maxX),
            lineHeight: lineHeight,
            fontName: textStyle.fontName,
            fontSize: textStyle.fontSize,
            diagnosticFields: textStyle.diagnosticFields(prefix: "textStyle")
        )
        #else
        return SuggestionPlacement(
            composeFrame: composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: max(0, composeFrame.maxX - caretRect.maxX),
            lineHeight: lineHeight,
            fontName: textStyle.fontName,
            fontSize: textStyle.fontSize
        )
        #endif
    }

    private static func selectedTextMarkerPlacementRect<Reader: AXReading>(
        candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> CGRect? {
        reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: ClaudeExtractionDefaults.axGeometryTimeout
        )
    }

    private static func selectedTextRangePlacementRect<Reader: AXReading>(
        candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: ClaudeTextRange,
        reader: Reader
    ) -> CGRect? {
        let cfRange = CFRange(location: selectedRange.location, length: selectedRange.length)
        guard let rect = reader.boundsForTextRange(
            cfRange,
            from: candidate.element,
            timeout: ClaudeExtractionDefaults.axGeometryTimeout
        ),
              rect.isFiniteWithPositiveHeight else {
            return nil
        }
        return rect
    }

    private static func resolvedPlacement(
        from rect: CGRect,
        composeFrame: CGRect,
        draft: String,
        selectedRange: ClaudeTextRange,
        textStyle: TextStyle
    ) -> ResolvedPlacement? {
        guard rect.isFiniteWithPositiveHeight else { return nil }

        if rect.width == 0 {
            let caretRect = CGRect(
                x: rect.minX,
                y: rect.minY,
                width: 0,
                height: rect.height
            )
            guard acceptedCaretRect(caretRect, composeFrame: composeFrame, lineRect: caretRect) else {
                return nil
            }
            return ResolvedPlacement(caretRect: caretRect, lineRect: caretRect)
        }

        guard acceptedLineRect(rect, composeFrame: composeFrame) else { return nil }
        let font = resolvedFont(from: textStyle, lineHeight: rect.height)
        let currentLine = currentLinePrefix(draft: draft, selectedRange: selectedRange)
        let currentLineWidth = (currentLine as NSString).size(withAttributes: [.font: font]).width
        let caretX = min(
            max(rect.minX, rect.minX + currentLineWidth),
            composeFrame.maxX
        )
        let caretRect = CGRect(
            x: caretX,
            y: rect.minY,
            width: 0,
            height: rect.height
        )
        return ResolvedPlacement(caretRect: caretRect, lineRect: rect)
    }

    private static func currentLinePrefix(
        draft: String,
        selectedRange: ClaudeTextRange
    ) -> String {
        let location = max(0, min(selectedRange.location, draft.utf16.count))
        let prefix = utf16Prefix(draft, length: location)
        return String(prefix.split(whereSeparator: \.isNewline).last ?? "")
    }

    private static func utf16Prefix(_ text: String, length: Int) -> Substring {
        guard length > 0 else { return "" }
        let clampedLength = min(length, text.utf16.count)
        let endIndex = String.Index(
            utf16Offset: clampedLength,
            in: text
        )
        return text[..<endIndex]
    }

    private static func acceptedLineRect(_ rect: CGRect, composeFrame: CGRect) -> Bool {
        guard rect.isFiniteNonEmpty,
              rect.height > 0 else {
            return false
        }
        let tolerance = SurfaceAdapterPlacementMetrics.frameTolerance(
            composeFrame: composeFrame,
            rect: rect
        )
        return composeFrame.insetBy(dx: -tolerance, dy: -tolerance).intersects(rect)
    }

    private static func acceptedCaretRect(
        _ rect: CGRect,
        composeFrame: CGRect,
        lineRect: CGRect
    ) -> Bool {
        guard !rect.isNull,
              !rect.isInfinite,
              rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.size.width.isFinite,
              rect.size.height.isFinite,
              rect.height > 0,
              rect.width == 0 else {
            return false
        }
        let tolerance = SurfaceAdapterPlacementMetrics.frameTolerance(
            composeFrame: composeFrame,
            rect: lineRect
        )
        return composeFrame.insetBy(dx: -tolerance, dy: -tolerance).intersects(rect)
    }

    fileprivate typealias TextStyle = SurfaceAdapterTextStyle

    private struct ResolvedPlacement: Equatable {
        let caretRect: CGRect
        let lineRect: CGRect
    }

    private static func resolvedTextStyle(_ textStyle: TextStyle?) -> TextStyle {
        SurfaceAdapterVisualTextStyleResolver.resolvedTextStyle(textStyle)
    }

    private static func resolvedFont(from textStyle: TextStyle, lineHeight: CGFloat) -> NSFont {
        SurfaceAdapterVisualTextStyleResolver.resolvedFont(from: textStyle, lineHeight: lineHeight)
    }

    private static func visualTextStyle<Reader: AXReading>(
        base: TextStyle,
        candidate: ClaudeFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        draft: String,
        selectedRange: ClaudeTextRange,
        lineRect: CGRect,
        reader: Reader
    ) -> TextStyle {
        SurfaceAdapterVisualTextStyleResolver.visualTextStyle(
            base: base,
            currentLine: currentLinePrefix(draft: draft, selectedRange: selectedRange),
            element: candidate.element,
            lineRect: lineRect,
            reader: reader,
            timeout: ClaudeExtractionDefaults.axGeometryTimeout,
            maxDepth: ClaudeExtractionDefaults.visualTextSampleMaxDepth,
            childrenLimit: ClaudeExtractionDefaults.visualTextSampleChildrenLimit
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
        guard let selectedRange = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: ClaudeExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }
        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        guard let attributedString = reader.attributedString(
            for: CFRange(location: sampleLocation, length: 1),
            from: element,
            timeout: ClaudeExtractionDefaults.axGeometryTimeout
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
            timeout: ClaudeExtractionDefaults.axGeometryTimeout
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

#if DEBUG
@_spi(Validation) public struct ClaudePlacementValidationResult {
    public let placement: SuggestionPlacement?
    public let rangeRectReadCount: Int
}

@_spi(Validation) public enum ClaudePlacementValidation {
    public static func firstAcceptedPlacement(
        composeFrame: CGRect,
        draft: String,
        selectedRangeLocation: Int,
        selectedRangeLength: Int,
        markerRect: CGRect?,
        rangeRect: CGRect?,
        fontName: String? = nil,
        fontSize: CGFloat? = nil
    ) -> ClaudePlacementValidationResult {
        guard selectedRangeLength == 0 else {
            return ClaudePlacementValidationResult(
                placement: nil,
                rangeRectReadCount: 0
            )
        }
        let selectedRange = ClaudeTextRange(
            location: selectedRangeLocation,
            length: selectedRangeLength
        )
        let textStyle = SurfaceAdapterTextStyle(
            fontName: fontName,
            fontSize: fontSize
        )
        var rangeRectReadCount = 0
        let placement = ClaudePlacementExtractor.firstAcceptedPlacement(
            markerRect: markerRect,
            rangeRect: {
                rangeRectReadCount += 1
                return rangeRect
            },
            placement: { placementRect in
                ClaudePlacementExtractor.placement(
                    from: placementRect,
                    composeFrame: composeFrame,
                    draft: draft,
                    selectedRange: selectedRange,
                    textStyle: textStyle
                )
            }
        )
        return ClaudePlacementValidationResult(
            placement: placement,
            rangeRectReadCount: rangeRectReadCount
        )
    }
}
#endif

private extension CGRect {
    var isFiniteWithPositiveHeight: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width >= 0 &&
            height > 0
    }

    var isFiniteNonEmpty: Bool {
        isFiniteWithPositiveHeight &&
            width > 0 &&
            height > 0
    }
}
