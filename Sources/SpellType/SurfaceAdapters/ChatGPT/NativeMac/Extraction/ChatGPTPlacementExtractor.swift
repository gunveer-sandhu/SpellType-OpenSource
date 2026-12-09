import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct ChatGPTPlacementRead {
    let placement: SuggestionPlacement?
    let caretBoundaryProof: ChatGPTCaretBoundaryProof?
}

struct ChatGPTPlacementExtractor {
    static func extract<Reader: AXReading>(
        from candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        draft: String,
        selectedRange: ChatGPTTextRange,
        revisionId: UInt64,
        diagnosticBrowser: String? = nil,
        diagnosticAppBundleId: String? = nil,
        reader: Reader
    ) -> ChatGPTPlacementRead {
        guard selectedRange.length == 0 else {
            recordPlacementFailure(
                phase: "selectionNotCollapsed",
                candidate: candidate,
                draft: draft,
                selectedRange: selectedRange,
                revisionId: revisionId,
                diagnosticBrowser: diagnosticBrowser,
                diagnosticAppBundleId: diagnosticAppBundleId
            )
            return ChatGPTPlacementRead(
                placement: nil,
                caretBoundaryProof: nil
            )
        }
        let selectedRangeIsAtDraftEnd =
            SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
                location: selectedRange.location,
                length: selectedRange.length,
                text: draft
            )
        let needsEndGeometryProof =
            ChatGPTComposeCurrentness
                .needsChromeProseMirrorEndGeometryProof(
                    selectedRange: selectedRange,
                    draft: draft,
                    role: candidate.role,
                    description: candidate.description,
                    domClasses: candidate.domClasses
                )
        guard selectedRangeIsAtDraftEnd || needsEndGeometryProof else {
            recordPlacementFailure(
                phase: "caretNotAtDraftEnd",
                candidate: candidate,
                draft: draft,
                selectedRange: selectedRange,
                revisionId: revisionId,
                diagnosticBrowser: diagnosticBrowser,
                diagnosticAppBundleId: diagnosticAppBundleId
            )
            return ChatGPTPlacementRead(
                placement: nil,
                caretBoundaryProof: nil
            )
        }

        let placementRange = selectedRangeIsAtDraftEnd
            ? selectedRange
            : ChatGPTTextRange(
                location: draft.utf16.count,
                length: 0
            )
        let textMarkerRect = selectedTextMarkerPlacementRect(
            candidate: candidate,
            reader: reader
        )
        let textRangeRect = selectedTextRangePlacementRect(
            candidate: candidate,
            selectedRange: placementRange,
            reader: reader
        )
        if needsEndGeometryProof,
           textMarkerRect.map(selectedMarkerCarriesCaretGeometry) != true {
            recordPlacementFailure(
                phase: "chromeZeroRangeSelectedMarkerUnproven",
                candidate: candidate,
                draft: draft,
                selectedRange: selectedRange,
                revisionId: revisionId,
                diagnosticBrowser: diagnosticBrowser,
                diagnosticAppBundleId: diagnosticAppBundleId
            )
            return ChatGPTPlacementRead(
                placement: nil,
                caretBoundaryProof: nil
            )
        }
        guard textMarkerRect != nil || textRangeRect != nil else {
            recordPlacementFailure(
                phase: "placementRectMissing",
                candidate: candidate,
                draft: draft,
                selectedRange: selectedRange,
                revisionId: revisionId,
                diagnosticBrowser: diagnosticBrowser,
                diagnosticAppBundleId: diagnosticAppBundleId,
                fields: [
                    "hasTextMarkerRect": String(textMarkerRect != nil),
                    "hasTextRangeRect": String(textRangeRect != nil),
                ]
            )
            return ChatGPTPlacementRead(
                placement: nil,
                caretBoundaryProof:
                    selectedRangeIsAtDraftEnd
                        ? .selectedRangeAtDraftEnd
                        : nil
            )
        }
        let insertionRect = insertionLineRect(
            candidate: candidate,
            selectedRange: placementRange,
            reader: reader
        )

        let extractedTextStyle = textStyle(from: candidate.element, reader: reader)
        let rawTextStyle = resolvedTextStyle(extractedTextStyle)
        var rejectedCandidateCount = 0
        var resolvedCandidates: [ResolvedPlacementCandidate] = []
        for sourceAndRect in [
            textMarkerRect.map {
                (PlacementRectSource.selectedTextMarker, $0)
            },
            textRangeRect.map {
                (PlacementRectSource.draftEndTextRange, $0)
            },
        ].compactMap({ $0 }) {
            let source = sourceAndRect.0
            let placementRect = sourceAndRect.1
            let lineRect = insertionRect ?? placementRect
            let textStyle = visualTextStyle(
                base: rawTextStyle,
                candidate: candidate,
                draft: draft,
                selectedRange: placementRange,
                lineRect: lineRect,
                reader: reader
            )
            guard let resolvedPlacement = resolvedPlacement(
                from: placementRect,
                lineRect: lineRect,
                composeFrame: candidate.frame,
                draft: draft,
                selectedRange: placementRange,
                textStyle: textStyle
            ) else {
                rejectedCandidateCount += 1
                continue
            }
            let caretRect = resolvedPlacement.caretRect
            guard acceptedCaretRect(
                caretRect,
                composeFrame: candidate.frame,
                lineRect: resolvedPlacement.lineRect
            ), candidate.frame.maxX > caretRect.maxX else {
                rejectedCandidateCount += 1
                continue
            }
            resolvedCandidates.append(
                ResolvedPlacementCandidate(
                    source: source,
                    placement: resolvedPlacement,
                    textStyle: textStyle
                )
            )
        }

        let caretBoundaryProof: ChatGPTCaretBoundaryProof?
        if selectedRangeIsAtDraftEnd {
            caretBoundaryProof = .selectedRangeAtDraftEnd
        } else if let markerPlacement = resolvedCandidates.first(where: {
            $0.source == .selectedTextMarker
        })?.placement,
                  let rangePlacement = resolvedCandidates.first(where: {
                      $0.source == .draftEndTextRange
                  })?.placement,
                  caretRectsProveSameBoundary(
                      markerPlacement.caretRect,
                      rangePlacement.caretRect
                  ) {
            caretBoundaryProof = .selectedTextMarkerMatchesDraftEnd
        } else {
            recordPlacementFailure(
                phase: "chromeZeroRangeEndGeometryUnproven",
                candidate: candidate,
                draft: draft,
                selectedRange: selectedRange,
                revisionId: revisionId,
                diagnosticBrowser: diagnosticBrowser,
                diagnosticAppBundleId: diagnosticAppBundleId,
                fields: [
                    "hasResolvedTextMarker":
                        String(resolvedCandidates.contains {
                            $0.source == .selectedTextMarker
                        }),
                    "hasResolvedDraftEndRange":
                        String(resolvedCandidates.contains {
                            $0.source == .draftEndTextRange
                        }),
                ]
            )
            return ChatGPTPlacementRead(
                placement: nil,
                caretBoundaryProof: nil
            )
        }

        if let resolvedCandidate = resolvedCandidates.first {
            return ChatGPTPlacementRead(
                placement: suggestionPlacement(
                    from: resolvedCandidate,
                    composeFrame: candidate.frame
                ),
                caretBoundaryProof: caretBoundaryProof
            )
        }

        recordPlacementFailure(
            phase: "placementCandidatesRejected",
            candidate: candidate,
            draft: draft,
            selectedRange: selectedRange,
            revisionId: revisionId,
            diagnosticBrowser: diagnosticBrowser,
            diagnosticAppBundleId: diagnosticAppBundleId,
            fields: [
                "hasTextMarkerRect": String(textMarkerRect != nil),
                "hasTextRangeRect": String(textRangeRect != nil),
                "textMarkerRect": textMarkerRect.map(rectDescription) ?? "nil",
                "textRangeRect": textRangeRect.map(rectDescription) ?? "nil",
                "insertionLineRect": insertionRect.map(rectDescription) ?? "nil",
                "composeFrame": rectDescription(candidate.frame),
                "effectiveSelectedRangeLocation": String(placementRange.location),
                "effectiveSelectedRangeLength": String(placementRange.length),
                "rejectedCandidateCount": String(rejectedCandidateCount),
            ]
        )
        return ChatGPTPlacementRead(
            placement: nil,
            caretBoundaryProof: caretBoundaryProof
        )
    }

    private static func selectedTextMarkerPlacementRect<Reader: AXReading>(
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> CGRect? {
        reader.selectedTextMarkerRangeBounds(
            from: candidate.element,
            timeout: ChatGPTExtractionDefaults.axGeometryTimeout
        )
    }

    private static func selectedTextRangePlacementRect<Reader: AXReading>(
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: ChatGPTTextRange,
        reader: Reader
    ) -> CGRect? {
        let cfRange = CFRange(location: selectedRange.location, length: selectedRange.length)
        guard let rect = reader.boundsForTextRange(
            cfRange,
            from: candidate.element,
            timeout: ChatGPTExtractionDefaults.axGeometryTimeout
        ),
              rect.isFiniteWithPositiveHeight else {
            return nil
        }
        return rect
    }

    private static func insertionLineRect<Reader: AXReading>(
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        selectedRange: ChatGPTTextRange,
        reader: Reader
    ) -> CGRect? {
        guard let lineNumber = reader.intAttribute(
                  kAXInsertionPointLineNumberAttribute,
                  from: candidate.element,
                  timeout: ChatGPTExtractionDefaults.axGeometryTimeout
              ),
              let lineRange = reader.rangeForLine(
                  lineNumber,
                  from: candidate.element,
                  timeout: ChatGPTExtractionDefaults.axGeometryTimeout
              ),
              lineRange.location <= selectedRange.location,
              selectedRange.location <= lineRange.location + lineRange.length,
              let lineRect = reader.boundsForTextRange(
                  lineRange,
                  from: candidate.element,
                  timeout: ChatGPTExtractionDefaults.axGeometryTimeout
              ),
              acceptedLineRect(lineRect, composeFrame: candidate.frame) else {
            return nil
        }
        return lineRect
    }

    private static func resolvedPlacement(
        from rect: CGRect,
        lineRect: CGRect,
        composeFrame: CGRect,
        draft: String,
        selectedRange: ChatGPTTextRange,
        textStyle: TextStyle
    ) -> ResolvedPlacement? {
        guard rect.isFiniteWithPositiveHeight else { return nil }

        if rect.width == 0 || isCollapsedCaretProxyRect(rect, lineRect: lineRect, selectedRange: selectedRange) {
            let caretRect = CGRect(
                x: rect.minX,
                y: lineRect.minY,
                width: 0,
                height: lineRect.height
            )
            guard acceptedCaretRect(caretRect, composeFrame: composeFrame, lineRect: lineRect) else {
                return nil
            }
            return ResolvedPlacement(caretRect: caretRect, lineRect: lineRect)
        }

        guard acceptedLineRect(lineRect, composeFrame: composeFrame) else { return nil }
        let font = resolvedFont(from: textStyle, lineHeight: lineRect.height)
        let currentLine = currentLinePrefix(draft: draft, selectedRange: selectedRange)
        let currentLineWidth = (currentLine as NSString).size(withAttributes: [.font: font]).width
        let caretX = min(
            max(lineRect.minX, lineRect.minX + currentLineWidth),
            composeFrame.maxX
        )
        let caretRect = CGRect(
            x: caretX,
            y: lineRect.minY,
            width: 0,
            height: lineRect.height
        )
        return ResolvedPlacement(caretRect: caretRect, lineRect: lineRect)
    }

    private static func isCollapsedCaretProxyRect(
        _ rect: CGRect,
        lineRect: CGRect,
        selectedRange: ChatGPTTextRange
    ) -> Bool {
        guard selectedRange.length == 0,
              rect.width > 0,
              rect.height > 0 else {
            return false
        }
        return SurfaceAdapterPlacementMetrics.acceptsCaretProxyWidth(
            width: rect.width,
            lineHeight: lineRect.height
        )
    }

    private static func currentLinePrefix(
        draft: String,
        selectedRange: ChatGPTTextRange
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

    private typealias TextStyle = SurfaceAdapterTextStyle

    private enum PlacementRectSource: Equatable {
        case selectedTextMarker
        case draftEndTextRange
    }

    private struct ResolvedPlacement: Equatable {
        let caretRect: CGRect
        let lineRect: CGRect
    }

    private struct ResolvedPlacementCandidate {
        let source: PlacementRectSource
        let placement: ResolvedPlacement
        let textStyle: TextStyle
    }

    private static func caretRectsProveSameBoundary(
        _ selectedMarkerCaret: CGRect,
        _ draftEndCaret: CGRect
    ) -> Bool {
        guard selectedMarkerCaret.width == 0,
              draftEndCaret.width == 0,
              selectedMarkerCaret.height > 0,
              draftEndCaret.height > 0 else {
            return false
        }
        let verticalTolerance = max(
            1,
            min(selectedMarkerCaret.height, draftEndCaret.height) / 2
        )
        return abs(selectedMarkerCaret.minX - draftEndCaret.minX) <= 0.75 &&
            abs(selectedMarkerCaret.midY - draftEndCaret.midY) <=
                verticalTolerance
    }

    private static func selectedMarkerCarriesCaretGeometry(
        _ rect: CGRect
    ) -> Bool {
        guard rect.isFiniteWithPositiveHeight else {
            return false
        }
        return rect.width == 0 ||
            SurfaceAdapterPlacementMetrics.acceptsCaretProxyWidth(
                width: rect.width,
                lineHeight: rect.height
            )
    }

    private static func suggestionPlacement(
        from candidate: ResolvedPlacementCandidate,
        composeFrame: CGRect
    ) -> SuggestionPlacement {
        let caretRect = candidate.placement.caretRect
        let lineHeight = SurfaceAdapterPlacementMetrics.normalizedLineHeight(
            caretRectHeight: caretRect.height
        )
        #if DEBUG
        return SuggestionPlacement(
            composeFrame: composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: max(0, composeFrame.maxX - caretRect.maxX),
            lineHeight: lineHeight,
            fontName: candidate.textStyle.fontName,
            fontSize: candidate.textStyle.fontSize,
            diagnosticFields:
                candidate.textStyle.diagnosticFields(prefix: "textStyle")
        )
        #else
        return SuggestionPlacement(
            composeFrame: composeFrame,
            caretRect: caretRect,
            remainingInlineWidth: max(0, composeFrame.maxX - caretRect.maxX),
            lineHeight: lineHeight,
            fontName: candidate.textStyle.fontName,
            fontSize: candidate.textStyle.fontSize
        )
        #endif
    }

    private static func resolvedTextStyle(_ textStyle: TextStyle?) -> TextStyle {
        SurfaceAdapterVisualTextStyleResolver.resolvedTextStyle(textStyle)
    }

    private static func resolvedFont(from textStyle: TextStyle, lineHeight: CGFloat) -> NSFont {
        SurfaceAdapterVisualTextStyleResolver.resolvedFont(from: textStyle, lineHeight: lineHeight)
    }

    private static func visualTextStyle<Reader: AXReading>(
        base: TextStyle,
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Reader.Element>,
        draft: String,
        selectedRange: ChatGPTTextRange,
        lineRect: CGRect,
        reader: Reader
    ) -> TextStyle {
        SurfaceAdapterVisualTextStyleResolver.visualTextStyle(
            base: base,
            currentLine: currentLinePrefix(draft: draft, selectedRange: selectedRange),
            element: candidate.element,
            lineRect: lineRect,
            reader: reader,
            timeout: ChatGPTExtractionDefaults.axGeometryTimeout,
            maxDepth: ChatGPTExtractionDefaults.visualTextSampleMaxDepth,
            childrenLimit: ChatGPTExtractionDefaults.visualTextSampleChildrenLimit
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
            timeout: ChatGPTExtractionDefaults.axGeometryTimeout
        ) else {
            return nil
        }
        let sampleLocation = selectedRange.length > 0
            ? selectedRange.location
            : max(0, selectedRange.location - 1)
        guard let attributedString = reader.attributedString(
            for: CFRange(location: sampleLocation, length: 1),
            from: element,
            timeout: ChatGPTExtractionDefaults.axGeometryTimeout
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
            timeout: ChatGPTExtractionDefaults.axGeometryTimeout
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

    private static func recordPlacementFailure<Element>(
        phase: String,
        candidate: ChatGPTFocusedEditableFinder.FocusedEditableCandidate<Element>,
        draft: String,
        selectedRange: ChatGPTTextRange,
        revisionId: UInt64,
        diagnosticBrowser: String?,
        diagnosticAppBundleId: String?,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        ChatGPTSurfaceDiagnostics.recordExtractionFailure(
            browser: diagnosticBrowser,
            appBundleIdOverride: diagnosticAppBundleId,
            source: "nativeMac",
            phase: phase,
            revisionId: revisionId,
            fields: fields().merging([
                "role": candidate.role,
                "title": candidate.title,
                "description": candidate.description,
                "draftLength": String(draft.count),
                "selectedRangeLocation": String(selectedRange.location),
                "selectedRangeLength": String(selectedRange.length),
                "composeFrame": rectDescription(candidate.frame),
            ]) { existing, _ in existing }
        )
    }

    private static func rectDescription(_ rect: CGRect) -> String {
        [
            rect.origin.x,
            rect.origin.y,
            rect.size.width,
            rect.size.height,
        ].map { String(format: "%.1f", $0) }.joined(separator: ",")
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
