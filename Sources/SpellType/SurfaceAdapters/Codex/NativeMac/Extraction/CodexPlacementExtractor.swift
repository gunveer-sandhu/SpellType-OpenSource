import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct CodexPlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: CodexFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        draft: String,
        selectedRange: CodexTextRange,
        reader: Reader
    ) -> SuggestionPlacement? {
        guard selectedRange.length == 0 else { return nil }
        let markerRect = selectedTextMarkerPlacementRect(
            candidate: candidate,
            reader: reader
        )
        let rangeRect = selectedTextRangePlacementRect(
            candidate: candidate,
            selectedRange: selectedRange,
            reader: reader
        )
        let extractedTextStyle = textStyle(
            from: candidate.element,
            selectedRange: selectedRange,
            reader: reader
        )
        let rawTextStyle = resolvedTextStyle(extractedTextStyle)

        // Chromium can expose a stale marker rect while the ordinary range
        // bounds already describe the live caret. Validate candidates in
        // preference order so an unusable non-nil marker cannot suppress a
        // valid range fallback.
        for sourceAndRect in [
            markerRect.map {
                (PlacementRectSource.selectedTextMarker, $0)
            },
            rangeRect.map {
                (PlacementRectSource.selectedTextRange, $0)
            },
        ].compactMap({ $0 }) {
            let source = sourceAndRect.0
            let placementRect = sourceAndRect.1
            if source == .selectedTextMarker,
               !SurfaceAdapterPlacementMetrics
                    .acceptsCollapsedTextMarkerRect(
                        placementRect,
                        composeFrame: candidate.frame
                    ) {
                continue
            }
            let textStyle = visualTextStyle(
                base: rawTextStyle,
                candidate: candidate,
                draft: draft,
                selectedRange: selectedRange,
                lineRect: placementRect,
                reader: reader
            )
            guard let resolvedPlacement = resolvedPlacement(
                from: placementRect,
                source: source,
                composeFrame: candidate.frame,
                draft: draft,
                selectedRange: selectedRange,
                textStyle: textStyle
            ) else {
                continue
            }
            let caretRect = resolvedPlacement.caretRect
            guard acceptedCaretRect(
                caretRect,
                composeFrame: candidate.frame,
                lineRect: resolvedPlacement.lineRect
            ), candidate.frame.maxX > caretRect.maxX else {
                continue
            }

            let lineHeight = SurfaceAdapterPlacementMetrics.normalizedLineHeight(
                caretRectHeight: caretRect.height
            )
            #if DEBUG
            return SuggestionPlacement(
                composeFrame: candidate.frame,
                caretRect: caretRect,
                remainingInlineWidth: max(0, candidate.frame.maxX - caretRect.maxX),
                lineHeight: lineHeight,
                fontName: textStyle.fontName,
                fontSize: textStyle.fontSize,
                diagnosticFields: textStyle.diagnosticFields(prefix: "textStyle")
            )
            #else
            return SuggestionPlacement(
                composeFrame: candidate.frame,
                caretRect: caretRect,
                remainingInlineWidth: max(0, candidate.frame.maxX - caretRect.maxX),
                lineHeight: lineHeight,
                fontName: textStyle.fontName,
                fontSize: textStyle.fontSize
            )
            #endif
        }
        return nil
    }

    private static func selectedTextMarkerPlacementRect<Reader: AXReading>(
        candidate: CodexFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> CGRect? {
        reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: CodexExtractionDefaults.axGeometryTimeout
        )
    }

    private static func selectedTextRangePlacementRect<Reader: AXReading>(
        candidate: CodexFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: CodexTextRange,
        reader: Reader
    ) -> CGRect? {
        let cfRange = CFRange(location: selectedRange.location, length: selectedRange.length)
        guard let rect = reader.boundsForTextRange(
            cfRange,
            from: candidate.element,
            timeout: CodexExtractionDefaults.axGeometryTimeout
        ),
              rect.isFiniteWithPositiveHeight else {
            return nil
        }
        return rect
    }

    private static func resolvedPlacement(
        from rect: CGRect,
        source: PlacementRectSource,
        composeFrame: CGRect,
        draft: String,
        selectedRange: CodexTextRange,
        textStyle: TextStyle
    ) -> ResolvedPlacement? {
        guard rect.isFiniteWithPositiveHeight else { return nil }

        if source == .selectedTextMarker ||
            rect.width == 0 {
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
        selectedRange: CodexTextRange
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
        SurfaceAdapterPlacementMetrics.acceptsInlineLineRect(
            rect,
            composeFrame: composeFrame
        )
    }

    private static func acceptedCaretRect(
        _ rect: CGRect,
        composeFrame: CGRect,
        lineRect: CGRect
    ) -> Bool {
        SurfaceAdapterPlacementMetrics.acceptsCollapsedCaretRect(
            rect,
            composeFrame: composeFrame,
            lineRect: lineRect
        )
    }

    private typealias TextStyle = SurfaceAdapterTextStyle

    private struct ResolvedPlacement: Equatable {
        let caretRect: CGRect
        let lineRect: CGRect
    }

    private enum PlacementRectSource: Equatable {
        case selectedTextMarker
        case selectedTextRange
    }

    private static func resolvedTextStyle(_ textStyle: TextStyle?) -> TextStyle {
        SurfaceAdapterVisualTextStyleResolver.resolvedTextStyle(textStyle)
    }

    private static func resolvedFont(from textStyle: TextStyle, lineHeight: CGFloat) -> NSFont {
        SurfaceAdapterVisualTextStyleResolver.resolvedFont(from: textStyle, lineHeight: lineHeight)
    }

    private static func visualTextStyle<Reader: AXReading>(
        base: TextStyle,
        candidate: CodexFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        draft: String,
        selectedRange: CodexTextRange,
        lineRect: CGRect,
        reader: Reader
    ) -> TextStyle {
        SurfaceAdapterVisualTextStyleResolver.visualTextStyle(
            base: base,
            currentLine: currentLinePrefix(draft: draft, selectedRange: selectedRange),
            element: candidate.element,
            lineRect: lineRect,
            reader: reader,
            timeout: CodexExtractionDefaults.axGeometryTimeout,
            maxDepth: CodexExtractionDefaults.visualTextSampleMaxDepth,
            childrenLimit: CodexExtractionDefaults.visualTextSampleChildrenLimit,
            sampleOverridePolicy: .lineHeightConfirmed
        )
    }

    private static func textStyle<Reader: AXReading>(
        from element: Reader.Element,
        selectedRange: CodexTextRange,
        reader: Reader
    ) -> TextStyle? {
        textStyleFromAttributedString(
            element,
            selectedRange: selectedRange,
            reader: reader
        )
            ?? textStyleFromFontAttribute(element, reader: reader)
    }

    private static func textStyleFromAttributedString<Reader: AXReading>(
        _ element: Reader.Element,
        selectedRange: CodexTextRange,
        reader: Reader
    ) -> TextStyle? {
        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        guard let attributedString = reader.attributedString(
            for: CFRange(location: sampleLocation, length: 1),
            from: element,
            timeout: CodexExtractionDefaults.axGeometryTimeout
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
            timeout: CodexExtractionDefaults.axGeometryTimeout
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
