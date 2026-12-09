import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct WhatsAppPlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: WhatsAppFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: WhatsAppTextRange,
        rawDraft: String,
        reader: Reader
    ) -> SuggestionPlacement? {
        guard selectedRange.length == 0 else { return nil }

        let lineReferenceRect = boundsForCharacter(
            at: 0,
            from: candidate.element,
            reader: reader
        )
        let cursorIsAtStart = selectedRange.location == 0
        let cursorIsAfterNewline = precedingCharacterIsNewline(
            rawDraft,
            cursorLocationUTF16: selectedRange.location
        )

        if selectedRange.location > 0,
           selectedRange.location <= rawDraft.utf16.count,
           !cursorIsAfterNewline {
            if let previousGlyphRect = boundsForCharacter(
                at: selectedRange.location - 1,
                from: candidate.element,
                reader: reader
            ),
               let caretRect = caretRectFromPreviousGlyph(
                   previousGlyphRect,
                   lineReferenceRect: lineReferenceRect,
                   composeFrame: candidate.frame
               ) {
                return buildPlacement(
                    caretRect: caretRect,
                    composeFrame: candidate.frame,
                    element: candidate.element,
                    reader: reader
                )
            }

            if let insertionFragment = boundsForCharacter(
                at: selectedRange.location,
                from: candidate.element,
                reader: reader
            ),
               let caretRect = caretRectFromLineFragmentStart(
                   insertionFragment,
                   lineReferenceRect: lineReferenceRect,
                   composeFrame: candidate.frame
               ) {
                return buildPlacement(
                    caretRect: caretRect,
                    composeFrame: candidate.frame,
                    element: candidate.element,
                    reader: reader
                )
            }
        }

        let insertionRange = CFRange(location: selectedRange.location, length: 0)
        guard let insertionRect = reader.boundsForTextRange(
            insertionRange,
            from: candidate.element,
            timeout: WhatsAppExtractionDefaults.axGeometryTimeout
        ),
              let caretRect = caretRectFromInsertionRect(
                  insertionRect,
                  composeFrame: candidate.frame
              ) ?? lineFragmentStartCaretRect(
                  insertionRect,
                  lineReferenceRect: lineReferenceRect,
                  composeFrame: candidate.frame,
                  enabled: cursorIsAtStart || cursorIsAfterNewline
              ) else {
            return nil
        }
        return buildPlacement(
            caretRect: caretRect,
            composeFrame: candidate.frame,
            element: candidate.element,
            reader: reader
        )
    }

    private static func lineFragmentStartCaretRect(
        _ fragmentRect: CGRect,
        lineReferenceRect: CGRect?,
        composeFrame: CGRect,
        enabled: Bool
    ) -> CGRect? {
        guard enabled else { return nil }
        return caretRectFromLineFragmentStart(
            fragmentRect,
            lineReferenceRect: lineReferenceRect,
            composeFrame: composeFrame
        )
    }

    private static func boundsForCharacter<Reader: AXReading>(
        at location: Int,
        from element: Reader.Element,
        reader: Reader
    ) -> CGRect? {
        guard location >= 0 else { return nil }
        return reader.boundsForTextRange(
            CFRange(location: location, length: 1),
            from: element,
            timeout: WhatsAppExtractionDefaults.axGeometryTimeout
        )
    }

    private static func caretRectFromPreviousGlyph(
        _ glyphRect: CGRect,
        lineReferenceRect: CGRect?,
        composeFrame: CGRect
    ) -> CGRect? {
        guard !isLineFragmentRect(glyphRect, lineReferenceRect: lineReferenceRect) else {
            return nil
        }

        return bottomAnchoredCaretRect(
            anchorRect: glyphRect,
            lineReferenceRect: lineReferenceRect,
            cursorX: glyphRect.maxX,
            composeFrame: composeFrame
        )
    }

    private static func caretRectFromLineFragmentStart(
        _ fragmentRect: CGRect,
        lineReferenceRect: CGRect?,
        composeFrame: CGRect
    ) -> CGRect? {
        guard isLineFragmentRect(fragmentRect, lineReferenceRect: lineReferenceRect) else {
            return nil
        }

        return bottomAnchoredCaretRect(
            anchorRect: fragmentRect,
            lineReferenceRect: lineReferenceRect,
            cursorX: fragmentRect.minX,
            composeFrame: composeFrame
        )
    }

    private static func caretRectFromInsertionRect(_ rect: CGRect, composeFrame: CGRect) -> CGRect? {
        let caretRect = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: 0,
            height: rect.height
        )
        return SurfaceAdapterPlacementMetrics.acceptsCaretProxyWidth(
            width: rect.width,
            lineHeight: rect.height
        ) &&
            caretRectRejectionReason(caretRect, composeFrame: composeFrame) == nil
            ? caretRect
            : nil
    }

    private static func bottomAnchoredCaretRect(
        anchorRect: CGRect,
        lineReferenceRect: CGRect?,
        cursorX: CGFloat,
        composeFrame: CGRect
    ) -> CGRect? {
        guard anchorRect.isUsableRangeRect,
              cursorX.isFinite else {
            return nil
        }
        let lineHeight = lineReferenceRect?.isUsableRangeRect == true
            ? lineReferenceRect?.height ?? anchorRect.height
            : anchorRect.height
        let caretTop = anchorRect.maxY - lineHeight
        guard lineHeight > 0,
              caretTop.isFinite else {
            return nil
        }

        let caretRect = CGRect(x: cursorX, y: caretTop, width: 0, height: lineHeight)
        return caretRectRejectionReason(caretRect, composeFrame: composeFrame) == nil
            ? caretRect
            : nil
    }

    private static func isLineFragmentRect(_ rect: CGRect, lineReferenceRect: CGRect?) -> Bool {
        guard rect.isUsableRangeRect else { return false }
        let referenceWidth = lineReferenceRect?.isUsableRangeRect == true
            ? lineReferenceRect?.width ?? 0
            : 0
        let wideRelativeToGlyph = referenceWidth > 0 && rect.width > referenceWidth + referenceWidth
        let wideRelativeToCaret = !SurfaceAdapterPlacementMetrics.acceptsCaretProxyWidth(
            width: rect.width,
            lineHeight: rect.height
        )
        return wideRelativeToGlyph || wideRelativeToCaret
    }

    private static func precedingCharacterIsNewline(
        _ textValue: String,
        cursorLocationUTF16: Int
    ) -> Bool {
        guard cursorLocationUTF16 > 0,
              cursorLocationUTF16 <= textValue.utf16.count else {
            return false
        }
        let index = textValue.utf16.index(
            textValue.utf16.startIndex,
            offsetBy: cursorLocationUTF16 - 1
        )
        let unit = textValue.utf16[index]
        let character = String(decoding: CollectionOfOne(unit), as: UTF16.self)
        return character.rangeOfCharacter(from: .newlines) != nil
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
            timeout: WhatsAppExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }
        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        guard let attributedString = reader.attributedString(
            for: CFRange(location: sampleLocation, length: 1),
            from: element,
            timeout: WhatsAppExtractionDefaults.axGeometryTimeout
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
            timeout: WhatsAppExtractionDefaults.axGeometryTimeout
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
    var isUsableRangeRect: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width >= 0 &&
            height > 0
    }
}
