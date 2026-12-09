import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct NotesPlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: NotesFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: NotesTextRange,
        reader: Reader
    ) -> SuggestionPlacement? {
        guard selectedRange.length == 0 else { return nil }
        let cfRange = CFRange(location: selectedRange.location, length: selectedRange.length)
        guard let rangeRect = reader.boundsForTextRange(
            cfRange,
            from: candidate.element,
            timeout: NotesExtractionDefaults.axGeometryTimeout
        ),
              let rangeBackedCaretRect = acceptedCaretRect(rangeRect, composeFrame: candidate.frame) else {
            return nil
        }
        let caretRect = lineAnchoredCaretRect(
            rangeBackedCaretRect,
            selectedRange: selectedRange,
            candidate: candidate,
            reader: reader
        ) ?? rangeBackedCaretRect
        return buildPlacement(
            caretRect: caretRect,
            composeFrame: candidate.frame,
            element: candidate.element,
            reader: reader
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

    private static func lineAnchoredCaretRect<Reader: AXReading>(
        _ caretRect: CGRect,
        selectedRange: NotesTextRange,
        candidate: NotesFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> CGRect? {
        guard let lineNumber = reader.intAttribute(
                  kAXInsertionPointLineNumberAttribute,
                  from: candidate.element,
                  timeout: NotesExtractionDefaults.axGeometryTimeout
              ),
              let lineRange = reader.rangeForLine(
                  lineNumber,
                  from: candidate.element,
                  timeout: NotesExtractionDefaults.axGeometryTimeout
              ),
              lineRange.location <= selectedRange.location,
              selectedRange.location <= lineRange.location + lineRange.length,
              let lineRect = reader.boundsForTextRange(
                  lineRange,
                  from: candidate.element,
                  timeout: NotesExtractionDefaults.axGeometryTimeout
              ),
              lineRect.isFiniteNonEmpty else {
            return nil
        }

        let anchoredRect = CGRect(
            x: caretRect.minX,
            y: lineRect.minY,
            width: caretRect.width,
            height: lineRect.height
        )
        return caretRectRejectionReason(anchoredRect, composeFrame: candidate.frame) == nil
            ? anchoredRect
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
        observedLineHeight: CGFloat
    ) -> TextStyle {
        let fontSize = textStyle?.fontSize ??
            AppKitSuggestionFontResolver.pointSizeFittingDefaultLineHeight(
                fontName: textStyle?.fontName,
                lineHeight: observedLineHeight
            )
        let fontName = textStyle?.fontName ?? fontSize.map { NSFont.systemFont(ofSize: $0).fontName }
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
            timeout: NotesExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }
        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        guard let attributedString = reader.attributedString(
            for: CFRange(location: sampleLocation, length: 1),
            from: element,
            timeout: NotesExtractionDefaults.axGeometryTimeout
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
            timeout: NotesExtractionDefaults.axGeometryTimeout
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
