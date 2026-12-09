import CoreFoundation
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSurfaceProductContracts
import SpellTypeSuggestionHandoff

enum GoogleDocsChromeVisualLineBoundaryProofReader {
    static func read<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        rawAXDocumentText: String,
        placement: SuggestionPlacement?,
        reader: Reader
    ) -> GoogleDocsVisualBoundaryProof {
        guard let placement else {
            return GoogleDocsVisualBoundaryProof(
                boundaryKind: nil,
                reason: "missingPlacement",
                nextRange: nil,
                nextTextRect: nil,
                nextTextBoundsSource: nil,
                caretRect: nil,
                verticalDelta: nil,
                horizontalDelta: nil
            )
        }

        let caretRect = placement.caretRect
        guard let nextRange = nextVisibleTextRange(
            after: selectedRange.location,
            in: rawAXDocumentText
        ) else {
            return GoogleDocsVisualBoundaryProof(
                boundaryKind: nil,
                reason: "missingNextVisibleText",
                nextRange: nil,
                nextTextRect: nil,
                nextTextBoundsSource: nil,
                caretRect: caretRect,
                verticalDelta: nil,
                horizontalDelta: nil
            )
        }
        let nextTextRange = GoogleDocsTextRange(
            location: nextRange.location,
            length: nextRange.length
        )
        let nextTextBounds = nextTextBounds(
            nextRange,
            from: candidate,
            placement: placement,
            reader: reader
        )
        guard let nextTextRect = nextTextBounds.rect else {
            let failureVerticalDelta: CGFloat?
            let failureHorizontalDelta: CGFloat?
            if let failureRect = nextTextBounds.failureRect,
               isFiniteNonEmpty(failureRect) {
                failureVerticalDelta = abs(failureRect.midY - caretRect.midY)
                failureHorizontalDelta = failureRect.minX - caretRect.minX
            } else {
                failureVerticalDelta = nil
                failureHorizontalDelta = nil
            }
            return GoogleDocsVisualBoundaryProof(
                boundaryKind: nil,
                reason: nextTextBounds.failureReason ?? "missingNextTextBounds",
                nextRange: nextTextRange,
                nextTextRect: nextTextBounds.failureRect,
                nextTextBoundsSource: nextTextBounds.source,
                caretRect: caretRect,
                verticalDelta: failureVerticalDelta,
                horizontalDelta: failureHorizontalDelta
            )
        }

        let lineHeight = resolvedLineHeight(
            caretRect: caretRect,
            textRect: nextTextRect,
            placementLineHeight: placement.lineHeight
        )
        let verticalDelta = abs(nextTextRect.midY - caretRect.midY)
        let verticalTolerance = max(2, lineHeight * 0.35)
        let horizontalDelta = nextTextRect.minX - caretRect.minX
        let horizontalTolerance = max(2, lineHeight * 0.25)
        let isSameVerticalBand = verticalDelta <= verticalTolerance
        let textContinuesAfterCaret = nextTextRect.minX >= caretRect.minX - horizontalTolerance
        let boundaryKind: GoogleDocsComposeBoundaryKind =
            isSameVerticalBand && textContinuesAfterCaret
            ? .midLine
            : .visualLineEnd
        let reason: String = {
            if !isSameVerticalBand {
                return "nextTextOnDifferentLine"
            }
            if !textContinuesAfterCaret {
                return "nextTextResetsLeft"
            }
            return "nextTextContinuesOnSameLine"
        }()
        return GoogleDocsVisualBoundaryProof(
            boundaryKind: boundaryKind,
            reason: reason,
            nextRange: nextTextRange,
            nextTextRect: nextTextRect,
            nextTextBoundsSource: nextTextBounds.source,
            caretRect: caretRect,
            verticalDelta: verticalDelta,
            horizontalDelta: horizontalDelta
        )
    }

    private static func nextTextBounds<Reader: AXReading>(
        _ range: CFRange,
        from candidate: GoogleDocsFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        placement: SuggestionPlacement,
        reader: Reader
    ) -> (rect: CGRect?, failureRect: CGRect?, source: String?, failureReason: String?) {
        let candidates: [(source: String, element: Reader.Element?)] = [
            ("focusedTextArea", Optional(candidate.element)),
            ("pageContent", candidate.pageContentElement),
            ("editor", Optional(candidate.editorElement)),
            ("webArea", Optional(candidate.webArea)),
        ]
        var firstEmptyFailure: (rect: CGRect, source: String, reason: String)?
        var firstFiniteFailure: (rect: CGRect, source: String, reason: String)?
        for candidate in candidates {
            guard let element = candidate.element,
                  let rect = reader.boundsForTextRange(
                    range,
                    from: element,
                    timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
                  ) else {
                continue
            }
            guard isFiniteNonEmpty(rect) else {
                if firstEmptyFailure == nil {
                    firstEmptyFailure = (rect, candidate.source, "emptyNextTextBounds")
                }
                continue
            }
            guard isPlausibleNextTextRect(rect, placement: placement) else {
                if firstFiniteFailure == nil {
                    firstFiniteFailure = (rect, candidate.source, "implausibleNextTextBounds")
                }
                continue
            }
            return (rect, nil, candidate.source, nil)
        }
        let failure = firstFiniteFailure ?? firstEmptyFailure
        return (nil, failure?.rect, failure?.source, failure?.reason)
    }

    private static func nextVisibleTextRange(
        after selectedLocation: Int,
        in text: String
    ) -> CFRange? {
        guard selectedLocation >= 0,
              selectedLocation < text.utf16.count else {
            return nil
        }

        var index = text.startIndex
        while index < text.endIndex {
            let nextIndex = text.index(after: index)
            let location = index.utf16Offset(in: text)
            let nextLocation = nextIndex.utf16Offset(in: text)
            defer { index = nextIndex }
            guard nextLocation > selectedLocation else {
                continue
            }
            guard location >= selectedLocation else {
                continue
            }
            let character = text[index..<nextIndex]
            guard character.unicodeScalars.contains(where: { !isBoundaryWhitespace($0) }) else {
                continue
            }
            let length = max(1, nextLocation - location)
            return CFRange(location: location, length: length)
        }
        return nil
    }

    private static func resolvedLineHeight(
        caretRect: CGRect,
        textRect: CGRect,
        placementLineHeight: CGFloat?
    ) -> CGFloat {
        if let placementLineHeight,
           placementLineHeight.isFinite,
           placementLineHeight > 0 {
            return placementLineHeight
        }
        return max(1, caretRect.height, textRect.height)
    }

    private static func isPlausibleNextTextRect(
        _ rect: CGRect,
        placement: SuggestionPlacement
    ) -> Bool {
        let lineHeight = resolvedLineHeight(
            caretRect: placement.caretRect,
            textRect: rect,
            placementLineHeight: placement.lineHeight
        )
        let verticalDelta = abs(rect.midY - placement.caretRect.midY)
        return verticalDelta <= max(4, lineHeight * 1.75)
    }

    private static func isBoundaryWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace ||
            scalar.value == 0x00A0 ||
            scalar.value == 0x200B ||
            scalar.value == 0xFEFF
    }

    private static func isFiniteNonEmpty(_ rect: CGRect) -> Bool {
        !rect.isNull &&
            !rect.isInfinite &&
            rect.origin.x.isFinite &&
            rect.origin.y.isFinite &&
            rect.size.width.isFinite &&
            rect.size.height.isFinite &&
            rect.width > 0 &&
            rect.height > 0
    }

}
