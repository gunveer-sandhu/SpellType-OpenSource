import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct OutlookPlacementExtraction {
    let placement: SuggestionPlacement?
    let outcome: Outcome

    enum Outcome: String {
        case marker
        case range
        case selectionNotCollapsed
        case invalidPlacementBounds
        case geometryUnavailable
        case invalidRect
        case notCollapsedCaret
        case outsideComposeFrame
        case outsideWindowFrame
        case noRemainingInlineWidth
    }
}

struct OutlookPlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: OutlookFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: OutlookTextRange,
        reader: Reader
    ) -> OutlookPlacementExtraction {
        guard selectedRange.length == 0 else {
            return OutlookPlacementExtraction(
                placement: nil,
                outcome: .selectionNotCollapsed
            )
        }
        let boundsResolution = placementBoundsResolution(
            composeFrame: candidate.frame,
            windowFrame: candidate.windowFrame
        )
        guard let placementBounds = boundsResolution.placementBounds else {
            return OutlookPlacementExtraction(
                placement: nil,
                outcome: boundsResolution.rejectionOutcome ?? .invalidPlacementBounds
            )
        }

        let markerRect = reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: OutlookExtractionDefaults.axGeometryTimeout
        )
        let resolution = firstAcceptedPlacement(
            markerRect: markerRect,
            rangeRect: {
                let cfRange = CFRange(location: selectedRange.location, length: selectedRange.length)
                return reader.boundsForTextRange(
                    cfRange,
                    from: candidate.element,
                    timeout: OutlookExtractionDefaults.axGeometryTimeout
                )
            },
            placementBounds: placementBounds,
            placement: { caretRect in
                buildPlacement(
                    caretRect: caretRect,
                    composeFrame: placementBounds.visibleComposeFrame,
                    element: candidate.element,
                    reader: reader
                )
            }
        )
        return OutlookPlacementExtraction(
            placement: resolution.placement,
            outcome: resolution.outcome
        )
    }

    fileprivate static func firstAcceptedPlacement<Placement>(
        markerRect: CGRect?,
        rangeRect: () -> CGRect?,
        placementBounds: PlacementBounds,
        placement: (CGRect) -> Placement?
    ) -> PlacementResolution<Placement> {
        var markerRejectionOutcome: OutlookPlacementExtraction.Outcome?
        if let markerRect {
            let markerResolution = caretResolution(
                markerRect,
                placementBounds: placementBounds
            )
            if let caretRect = markerResolution.caretRect {
                guard let placement = placement(caretRect) else {
                    return PlacementResolution(
                        placement: nil,
                        outcome: .noRemainingInlineWidth
                    )
                }
                return PlacementResolution(
                    placement: placement,
                    outcome: .marker
                )
            }
            markerRejectionOutcome = markerResolution.rejectionOutcome
        }

        // The ordinary-range read is a fallback for absent or rejected marker
        // geometry. A validated marker remains authoritative even when the
        // visible compose/window intersection has no inline capacity.
        guard let rangeRect = rangeRect() else {
            return PlacementResolution(
                placement: nil,
                outcome: markerRejectionOutcome ?? .geometryUnavailable
            )
        }
        let rangeResolution = caretResolution(
            rangeRect,
            placementBounds: placementBounds
        )
        guard let caretRect = rangeResolution.caretRect else {
            return PlacementResolution(
                placement: nil,
                outcome: rangeResolution.rejectionOutcome ?? .geometryUnavailable
            )
        }
        guard let placement = placement(caretRect) else {
            return PlacementResolution(
                placement: nil,
                outcome: .noRemainingInlineWidth
            )
        }
        return PlacementResolution(
            placement: placement,
            outcome: .range
        )
    }

    fileprivate static func placementBounds(
        composeFrame: CGRect,
        windowFrame: CGRect?
    ) -> PlacementBounds? {
        placementBoundsResolution(
            composeFrame: composeFrame,
            windowFrame: windowFrame
        ).placementBounds
    }

    private static func placementBoundsResolution(
        composeFrame: CGRect,
        windowFrame: CGRect?
    ) -> PlacementBoundsResolution {
        guard composeFrame.isFiniteNonEmpty else {
            return PlacementBoundsResolution(
                placementBounds: nil,
                rejectionOutcome: .invalidPlacementBounds
            )
        }
        guard let windowFrame else {
            return PlacementBoundsResolution(
                placementBounds: PlacementBounds(
                    composeFrame: composeFrame,
                    visibleComposeFrame: composeFrame,
                    windowFrame: nil
                ),
                rejectionOutcome: nil
            )
        }
        guard windowFrame.isFiniteNonEmpty else {
            return PlacementBoundsResolution(
                placementBounds: nil,
                rejectionOutcome: .invalidPlacementBounds
            )
        }

        let visibleComposeFrame = composeFrame.intersection(windowFrame)
        guard visibleComposeFrame.isFiniteNonEmpty else {
            return PlacementBoundsResolution(
                placementBounds: nil,
                rejectionOutcome: .outsideWindowFrame
            )
        }
        return PlacementBoundsResolution(
            placementBounds: PlacementBounds(
                composeFrame: composeFrame,
                visibleComposeFrame: visibleComposeFrame,
                windowFrame: windowFrame
            ),
            rejectionOutcome: nil
        )
    }

    fileprivate static func acceptedCaretRect(
        _ rect: CGRect,
        placementBounds: PlacementBounds
    ) -> CGRect? {
        caretResolution(rect, placementBounds: placementBounds).caretRect
    }

    fileprivate static func caretResolution(
        _ rect: CGRect,
        placementBounds: PlacementBounds
    ) -> CaretResolution {
        let initialRejection = caretRectRejectionReason(
            rect,
            placementBounds: placementBounds
        )
        if initialRejection == nil {
            return CaretResolution(caretRect: rect, rejectionOutcome: nil)
        }
        guard rect.isFiniteNonEmpty else {
            return CaretResolution(
                caretRect: nil,
                rejectionOutcome: initialRejection ?? .invalidRect
            )
        }
        let edgeCaretRect = CGRect(
            x: rect.width == 0 ? rect.maxX : rect.minX,
            y: rect.minY,
            width: 0,
            height: rect.height
        )
        let edgeRejection = caretRectRejectionReason(
            edgeCaretRect,
            placementBounds: placementBounds
        )
        return CaretResolution(
            caretRect: edgeRejection == nil ? edgeCaretRect : nil,
            rejectionOutcome: edgeRejection
        )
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

    private static func caretRectRejectionReason(
        _ rect: CGRect,
        placementBounds: PlacementBounds
    ) -> OutlookPlacementExtraction.Outcome? {
        guard !rect.isNull,
              !rect.isInfinite,
              rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.size.width.isFinite,
              rect.size.height.isFinite,
              rect.height > 0,
              rect.width >= 0 else {
            return .invalidRect
        }

        let maximumCaretWidth = SurfaceAdapterPlacementMetrics.maximumCaretProxyWidth(
            lineHeight: rect.height
        )
        guard rect.width <= maximumCaretWidth else {
            return .notCollapsedCaret
        }

        let tolerance = SurfaceAdapterPlacementMetrics.frameTolerance(
            composeFrame: placementBounds.composeFrame,
            rect: rect
        )
        let expandedFrame = placementBounds.composeFrame.insetBy(
            dx: -tolerance,
            dy: -tolerance
        )
        guard expandedFrame.intersects(rect) else {
            return .outsideComposeFrame
        }
        if let windowFrame = placementBounds.windowFrame,
           !windowFrame.fullyContains(rect) {
            return .outsideWindowFrame
        }
        return nil
    }

    fileprivate struct PlacementBounds: Equatable {
        let composeFrame: CGRect
        let visibleComposeFrame: CGRect
        let windowFrame: CGRect?
    }

    fileprivate struct CaretResolution {
        let caretRect: CGRect?
        let rejectionOutcome: OutlookPlacementExtraction.Outcome?
    }

    fileprivate struct PlacementResolution<Placement> {
        let placement: Placement?
        let outcome: OutlookPlacementExtraction.Outcome
    }

    private struct PlacementBoundsResolution {
        let placementBounds: PlacementBounds?
        let rejectionOutcome: OutlookPlacementExtraction.Outcome?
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
            timeout: OutlookExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }
        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        guard let attributedString = reader.attributedString(
            for: CFRange(location: sampleLocation, length: 1),
            from: element,
            timeout: OutlookExtractionDefaults.axGeometryTimeout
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
            timeout: OutlookExtractionDefaults.axGeometryTimeout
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
@_spi(Validation) public struct OutlookPlacementSelectionValidationResult {
    public let outcome: String
    public let rangeRectReadCount: Int
}

@_spi(Validation) public enum OutlookPlacementValidation {
    public static func visibleComposeFrame(
        composeFrame: CGRect,
        windowFrame: CGRect?
    ) -> CGRect? {
        OutlookPlacementExtractor.placementBounds(
            composeFrame: composeFrame,
            windowFrame: windowFrame
        )?.visibleComposeFrame
    }

    public static func acceptedCaretRect(
        _ rect: CGRect,
        composeFrame: CGRect,
        windowFrame: CGRect?
    ) -> CGRect? {
        guard let placementBounds = OutlookPlacementExtractor.placementBounds(
            composeFrame: composeFrame,
            windowFrame: windowFrame
        ) else {
            return nil
        }
        return OutlookPlacementExtractor.acceptedCaretRect(
            rect,
            placementBounds: placementBounds
        )
    }

    public static func caretRejectionOutcome(
        _ rect: CGRect,
        composeFrame: CGRect,
        windowFrame: CGRect?
    ) -> String? {
        guard let placementBounds = OutlookPlacementExtractor.placementBounds(
            composeFrame: composeFrame,
            windowFrame: windowFrame
        ) else {
            return OutlookPlacementExtraction.Outcome.invalidPlacementBounds.rawValue
        }
        return OutlookPlacementExtractor.caretResolution(
            rect,
            placementBounds: placementBounds
        ).rejectionOutcome?.rawValue
    }

    public static func remainingInlineWidth(
        caretRect: CGRect,
        composeFrame: CGRect,
        windowFrame: CGRect?
    ) -> CGFloat? {
        guard let placementBounds = OutlookPlacementExtractor.placementBounds(
            composeFrame: composeFrame,
            windowFrame: windowFrame
        ), let acceptedCaretRect = OutlookPlacementExtractor.acceptedCaretRect(
            caretRect,
            placementBounds: placementBounds
        ), placementBounds.visibleComposeFrame.maxX > acceptedCaretRect.maxX else {
            return nil
        }
        return placementBounds.visibleComposeFrame.maxX - acceptedCaretRect.maxX
    }

    public static func firstAcceptedPlacement(
        composeFrame: CGRect,
        windowFrame: CGRect?,
        markerRect: CGRect?,
        rangeRect: CGRect?
    ) -> OutlookPlacementSelectionValidationResult {
        guard let placementBounds = OutlookPlacementExtractor.placementBounds(
            composeFrame: composeFrame,
            windowFrame: windowFrame
        ) else {
            return OutlookPlacementSelectionValidationResult(
                outcome: OutlookPlacementExtraction.Outcome.invalidPlacementBounds.rawValue,
                rangeRectReadCount: 0
            )
        }
        var rangeRectReadCount = 0
        let resolution: OutlookPlacementExtractor.PlacementResolution<CGRect> =
            OutlookPlacementExtractor.firstAcceptedPlacement(
                markerRect: markerRect,
                rangeRect: {
                    rangeRectReadCount += 1
                    return rangeRect
                },
                placementBounds: placementBounds,
                placement: { caretRect in
                    guard placementBounds.visibleComposeFrame.maxX > caretRect.maxX else {
                        return nil
                    }
                    return caretRect
                }
            )
        return OutlookPlacementSelectionValidationResult(
            outcome: resolution.outcome.rawValue,
            rangeRectReadCount: rangeRectReadCount
        )
    }
}
#endif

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

    func fullyContains(_ rect: CGRect) -> Bool {
        rect.minX >= minX &&
            rect.maxX <= maxX &&
            rect.minY >= minY &&
            rect.maxY <= maxY
    }
}
