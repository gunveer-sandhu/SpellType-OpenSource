import ApplicationServices
import CoreGraphics
import SpellTypeAccessibility

struct GoogleDocsChromeParagraphColumnProof: Equatable {
    let inlineWidth: CGFloat
    let currentLineObservedWidth: CGFloat
    let priorLineRightEdgeError: CGFloat
    let usedPriorLineRightEdge: Bool
}

enum GoogleDocsChromeParagraphColumnProofRejectionReason: String, Equatable {
    case invalidExpectedMetrics
    case focusedParagraphChildrenReadFailed
    case focusedParagraphChildrenUnavailable
    case paragraphFrameUnavailable
    case unsupportedParagraphColumnWidth
    case paragraphRoleUnavailable
    case unsupportedParagraphRole
    case paragraphBlockQuoteUnavailable
    case unsupportedParagraphBlockQuote
    case paragraphSelectionUnavailable
    case paragraphSelectionLagging
    case lineFragmentsReadFailed
    case lineFragmentsUnavailable
    case currentLineRoleUnavailable
    case unsupportedCurrentLineRole
    case currentLineSelectionUnavailable
    case currentLineSelectionLagging
    case currentLineFrameUnavailable
    case unsupportedCurrentLineOrigin
    case currentLineWidthLagging
    case priorLineRoleUnavailable
    case priorLineFrameUnavailable
    case priorLineDoesNotReachColumnEdge
}

struct GoogleDocsChromeParagraphColumnProofRejection: Equatable {
    let reason: GoogleDocsChromeParagraphColumnProofRejectionReason
    let paragraphChildCount: Int?
    let expectedParagraphSelectionLocation: Int
    let observedParagraphSelectionLocation: Int?
    let observedParagraphColumnWidth: CGFloat?
    let lineFragmentCount: Int?
    let expectedCurrentLineSelectionLocation: Int
    let observedCurrentLineSelectionLocation: Int?
    let expectedCurrentLineWidth: CGFloat
    let observedCurrentLineWidth: CGFloat?
    let priorLineRightEdgeError: CGFloat?
}

enum GoogleDocsChromeParagraphColumnProofRead: Equatable {
    case proven(GoogleDocsChromeParagraphColumnProof)
    case rejected(GoogleDocsChromeParagraphColumnProofRejection)
}

/// Reads only the focused Docs text area's bounded, direct paragraph fragments.
/// The hidden text area width alone is not a paragraph right-edge contract:
/// tables and paragraph indentation can narrow the live writing column. Docs'
/// focused paragraph group exposes that column directly, while its final AX
/// fragment anchors the group to the same current line reflowed by AppKit.
enum GoogleDocsChromeParagraphColumnProofReader {
    private struct Observation {
        var paragraphChildCount: Int?
        var observedParagraphSelectionLocation: Int?
        var observedParagraphColumnWidth: CGFloat?
        var lineFragmentCount: Int?
        var observedCurrentLineSelectionLocation: Int?
        var observedCurrentLineWidth: CGFloat?
        var priorLineRightEdgeError: CGFloat?
    }

    private static let paragraphCandidateLimit = 12
    private static let lineFragmentLimit = 12
    private static let inlineWidthTolerance: CGFloat = 0.25
    private static let lineOriginTolerance: CGFloat = 0.25
    private static let observedLineWidthTolerance: CGFloat = 1.25
    // Live Chrome AX rounds the final fragment edge to whole screen points.
    // The current verified 625 pt paragraph reports a 1 pt edge delta while
    // its CoreText/current-fragment width delta is 0.853 pt. Keep this inside
    // the same 1.25 pt rounding envelope used for the AX/CoreText line start.
    // Independent paragraph width, blockquote, and 0.25 pt fragment-origin
    // gates still reject indented or narrowed writing columns.
    private static let priorLineRightEdgeTolerance: CGFloat = 1.25

    static func read<Reader: AXReading>(
        from focusedDocumentElement: Reader.Element,
        expectedInlineWidth: CGFloat,
        expectedParagraphCaretUTF16Location: Int,
        expectedCurrentLineUTF16Length: Int,
        expectedCurrentLineWidth: CGFloat,
        reader: Reader
    ) -> GoogleDocsChromeParagraphColumnProofRead {
        var observation = Observation()
        func reject(
            _ reason: GoogleDocsChromeParagraphColumnProofRejectionReason
        ) -> GoogleDocsChromeParagraphColumnProofRead {
            .rejected(GoogleDocsChromeParagraphColumnProofRejection(
                reason: reason,
                paragraphChildCount: observation.paragraphChildCount,
                expectedParagraphSelectionLocation:
                    expectedParagraphCaretUTF16Location,
                observedParagraphSelectionLocation:
                    observation.observedParagraphSelectionLocation,
                observedParagraphColumnWidth:
                    observation.observedParagraphColumnWidth,
                lineFragmentCount: observation.lineFragmentCount,
                expectedCurrentLineSelectionLocation:
                    expectedCurrentLineUTF16Length,
                observedCurrentLineSelectionLocation:
                    observation.observedCurrentLineSelectionLocation,
                expectedCurrentLineWidth: expectedCurrentLineWidth,
                observedCurrentLineWidth:
                    observation.observedCurrentLineWidth,
                priorLineRightEdgeError:
                    observation.priorLineRightEdgeError
            ))
        }

        guard expectedInlineWidth.isFinite,
              expectedInlineWidth > 0,
              expectedParagraphCaretUTF16Location > 0,
              expectedCurrentLineUTF16Length > 0,
              expectedCurrentLineWidth.isFinite,
              expectedCurrentLineWidth > 0 else {
            return reject(.invalidExpectedMetrics)
        }

        let paragraphChildren: [Reader.Element]
        switch reader.childrenResult(
            of: focusedDocumentElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            paragraphChildren = children
            observation.paragraphChildCount = children.count
        case .failure:
            return reject(.focusedParagraphChildrenReadFailed)
        case .noValue:
            return reject(.focusedParagraphChildrenUnavailable)
        }

        var sawUnreadableParagraphFrame = false
        var paragraph: (element: Reader.Element, frame: CGRect)?
        for child in paragraphChildren.suffix(paragraphCandidateLimit).reversed() {
            guard let frame = reader.frame(
                of: child,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
            ) else {
                sawUnreadableParagraphFrame = true
                continue
            }
            guard frame.width.isFinite else { continue }
            if observation.observedParagraphColumnWidth.map({
                abs(frame.width - expectedInlineWidth) <
                    abs($0 - expectedInlineWidth)
            }) ?? true {
                observation.observedParagraphColumnWidth = frame.width
            }
            guard abs(frame.width - expectedInlineWidth) <=
                    inlineWidthTolerance else {
                continue
            }
            guard let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: child,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.paragraphRoleUnavailable)
            }
            guard role == kAXGroupRole as String else {
                return reject(.unsupportedParagraphRole)
            }
            guard let blockQuoteLevel = reader.intAttribute(
                "AXBlockQuoteLevel",
                from: child,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.paragraphBlockQuoteUnavailable)
            }
            guard blockQuoteLevel == 0 else {
                return reject(.unsupportedParagraphBlockQuote)
            }
            guard let selectedRange = reader.textRangeAttribute(
                kAXSelectedTextRangeAttribute,
                from: child,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.paragraphSelectionUnavailable)
            }
            observation.observedParagraphSelectionLocation =
                selectedRange.location
            guard selectedRange.location ==
                    expectedParagraphCaretUTF16Location,
                  selectedRange.length == 0 else {
                return reject(.paragraphSelectionLagging)
            }
            paragraph = (child, frame)
            break
        }

        guard let paragraph else {
            return reject(
                sawUnreadableParagraphFrame
                    ? .paragraphFrameUnavailable
                    : .unsupportedParagraphColumnWidth
            )
        }

        let fragments: [Reader.Element]
        switch reader.childrenResult(
            of: paragraph.element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            fragments = Array(children.suffix(lineFragmentLimit))
            observation.lineFragmentCount = children.count
        case .failure:
            return reject(.lineFragmentsReadFailed)
        case .noValue:
            return reject(.lineFragmentsUnavailable)
        }

        var sawStaticText = false
        var sawUnreadableCurrentRole = false
        var sawUnreadableCurrentSelection = false
        var currentFragment: (index: Int, frame: CGRect)?
        for index in fragments.indices.reversed() {
            let fragment = fragments[index]
            guard let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: fragment,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                sawUnreadableCurrentRole = true
                continue
            }
            guard role == kAXStaticTextRole as String else { continue }
            sawStaticText = true
            guard let selectedRange = reader.textRangeAttribute(
                kAXSelectedTextRangeAttribute,
                from: fragment,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                sawUnreadableCurrentSelection = true
                continue
            }
            if observation.observedCurrentLineSelectionLocation == nil ||
                selectedRange.location > 0 {
                observation.observedCurrentLineSelectionLocation =
                    selectedRange.location
            }
            guard selectedRange.location == expectedCurrentLineUTF16Length,
                  selectedRange.length == 0 else {
                continue
            }
            guard let frame = reader.frame(
                of: fragment,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
            ) else {
                return reject(.currentLineFrameUnavailable)
            }
            observation.observedCurrentLineWidth = frame.width
            guard abs(frame.minX - paragraph.frame.minX) <=
                    lineOriginTolerance else {
                return reject(.unsupportedCurrentLineOrigin)
            }
            guard abs(frame.width - expectedCurrentLineWidth) <=
                    observedLineWidthTolerance else {
                return reject(.currentLineWidthLagging)
            }
            currentFragment = (index, frame)
            break
        }

        guard let currentFragment else {
            if sawUnreadableCurrentRole {
                return reject(.currentLineRoleUnavailable)
            }
            if !sawStaticText {
                return reject(.unsupportedCurrentLineRole)
            }
            if sawUnreadableCurrentSelection {
                return reject(.currentLineSelectionUnavailable)
            }
            return reject(.currentLineSelectionLagging)
        }
        if currentFragment.index == fragments.startIndex {
            // A first visual line has no prior fragment to corroborate the
            // right edge. The focused paragraph itself is still a complete
            // column proof here: width, group role, blockquote level, caret
            // selection, current-fragment origin, and CoreText width were all
            // independently verified above.
            return .proven(GoogleDocsChromeParagraphColumnProof(
                inlineWidth: paragraph.frame.width,
                currentLineObservedWidth: currentFragment.frame.width,
                priorLineRightEdgeError: 0,
                usedPriorLineRightEdge: false
            ))
        }

        var sawUnreadablePriorRole = false
        var sawUnreadablePriorFrame = false
        var nearestPriorLineRightEdgeError: CGFloat?
        for index in fragments.indices where index < currentFragment.index {
            let fragment = fragments[index]
            guard let role = reader.stringAttribute(
                    kAXRoleAttribute,
                    from: fragment,
                    timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
                  ) else {
                sawUnreadablePriorRole = true
                continue
            }
            guard role == kAXStaticTextRole as String else {
                continue
            }
            guard let frame = reader.frame(
                of: fragment,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
            ) else {
                sawUnreadablePriorFrame = true
                continue
            }
            let error = abs(frame.maxX - paragraph.frame.maxX)
            nearestPriorLineRightEdgeError = min(
                nearestPriorLineRightEdgeError ?? error,
                error
            )
            if error <= priorLineRightEdgeTolerance {
                observation.priorLineRightEdgeError = error
                return .proven(GoogleDocsChromeParagraphColumnProof(
                    inlineWidth: paragraph.frame.width,
                    currentLineObservedWidth: currentFragment.frame.width,
                    priorLineRightEdgeError: error,
                    usedPriorLineRightEdge: true
                ))
            }
        }

        observation.priorLineRightEdgeError = nearestPriorLineRightEdgeError
        if sawUnreadablePriorRole {
            return reject(.priorLineRoleUnavailable)
        }
        return reject(
            sawUnreadablePriorFrame
                ? .priorLineFrameUnavailable
                : .priorLineDoesNotReachColumnEdge
        )
    }
}
