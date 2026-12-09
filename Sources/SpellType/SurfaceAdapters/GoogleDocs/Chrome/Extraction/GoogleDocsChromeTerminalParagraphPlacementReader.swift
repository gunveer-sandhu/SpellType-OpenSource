import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct GoogleDocsChromeTerminalParagraphFragmentMetrics: Equatable {
    let utf16Length: Int
    /// Chrome exposes these line fragments in a hidden coordinate space. Only
    /// the width and relative origin are used; the frame never places UI.
    let hostFrame: CGRect
    let rendererWidth: CGFloat
    let widthError: CGFloat
}

struct GoogleDocsChromeTerminalParagraphPlacementProof: Equatable {
    let rendererFontName: String
    let rendererFontSize: CGFloat
    let rendererDefaultLineHeight: CGFloat
    let rendererCaretLineHeightError: CGFloat
    let hostAttributedFontSize: CGFloat
    let hostAttributedFontSizeError: CGFloat
    let pageFrame: CGRect
    let paragraphFrame: CGRect?
    let paragraphUTF16Length: Int
    let paragraphSelectedRange: GoogleDocsTextRange

    let currentFragmentMetrics: GoogleDocsChromeTerminalParagraphFragmentMetrics
    let currentFragmentSelectedRange: GoogleDocsTextRange
    let hiddenToVisibleX: CGFloat
    let currentCaretAdvanceError: CGFloat
    let currentRendererCaretError: CGFloat

    let priorCandidateFragmentCount: Int
    let priorLongFragmentMetrics: [GoogleDocsChromeTerminalParagraphFragmentMetrics]
    let excludedPriorOriginMismatchCount: Int
    let maximumPriorOriginDelta: CGFloat
    let maximumPriorWidthError: CGFloat
    let priorRightEdgeSpread: CGFloat
    let conservativePriorRightEdge: CGFloat

    let inferredLineLeft: CGFloat
    let inferredLineRight: CGFloat
    let remainingInlineWidth: CGFloat
    let maximumFinalGeometryDelta: CGFloat
    let maximumFinalVisibleGeometryDelta: CGFloat
}

enum GoogleDocsChromeTerminalParagraphPlacementRejectionReason: String, Equatable {
    case invalidCaretGeometry
    case invalidPageGeometry
    case caretOutsidePage
    case authorizedMarkerIdentifierInvalid
    case invalidRendererFontRequest
    case rendererFontUnavailable
    case rendererDefaultLineHeightUnavailable
    case rendererLineHeightMismatch
    case paragraphAttributedFontUnavailable
    case paragraphAttributedFontSizeMismatch

    case documentChildrenReadFailed
    case documentChildrenUnavailable
    case terminalDirectChildrenUnavailable
    case markerGroupRoleUnavailable
    case unsupportedMarkerGroupRole
    case markerChildrenReadFailed
    case markerChildrenUnavailable
    case markerChildCountUnsupported
    case markerLeafRoleUnavailable
    case unsupportedMarkerLeafRole
    case markerLeafValueUnavailable
    case markerLeafValueMismatch
    case markerChildrenRereadFailed
    case markerChildrenRereadUnavailable
    case markerStructureChanged
    case markerLeafValueChanged

    case paragraphGroupRoleUnavailable
    case unsupportedParagraphGroupRole
    case paragraphFragmentsReadFailed
    case paragraphFragmentsUnavailable
    case paragraphFragmentCountUnsupported
    case paragraphFragmentRoleUnavailable
    case unsupportedParagraphFragmentRole
    case paragraphFragmentValueUnavailable
    case paragraphUTF16LengthOverflow
    case paragraphFragmentFrameUnavailable
    case invalidParagraphFragmentFrame

    case currentFragmentTextEmpty
    case paragraphSelectionUnavailable
    case paragraphSelectionLagging
    case currentFragmentSelectionUnavailable
    case currentFragmentSelectionLagging
    case currentFragmentRendererWidthMismatch
    case currentFragmentRendererCaretMismatch

    case priorLongFragmentUnavailable
    case priorLongFragmentOriginMismatch
    case priorLongFragmentRendererWidthMismatch
    case inferredLineLeftOutsidePage
    case conservativeRightEdgeUnavailable
    case conservativeRightEdgeOutsidePage
    case remainingInlineWidthUnavailable

    case paragraphSelectionRereadUnavailable
    case paragraphSelectionChanged
    case currentFragmentSelectionRereadUnavailable
    case currentFragmentSelectionChanged
    case documentChildrenRereadFailed
    case documentChildrenRereadUnavailable
    case terminalStructureChanged
    case paragraphFragmentsRereadFailed
    case paragraphFragmentsRereadUnavailable
    case paragraphFragmentStructureChanged
    case paragraphFragmentValueChanged
    case paragraphFragmentGeometryChanged
    case visibleCaretRereadUnavailable
    case visiblePageRereadUnavailable
    case visibleCaretGeometryChanged
    case visiblePageGeometryChanged
    case finalCaretOutsidePage
}

struct GoogleDocsChromeTerminalParagraphPlacementRejection: Equatable {
    let reason: GoogleDocsChromeTerminalParagraphPlacementRejectionReason
    let requestedRendererFontName: String
    let requestedRendererFontSize: CGFloat
    let resolvedRendererFontName: String?
    let resolvedRendererFontSize: CGFloat?
    let rendererDefaultLineHeight: CGFloat?
    let rendererCaretLineHeightError: CGFloat?
    let hostAttributedFontSize: CGFloat?
    let hostAttributedFontSizeError: CGFloat?
    let caretRect: CGRect
    let pageFrame: CGRect

    let documentDirectChildCount: Int?
    let markerChildCount: Int?
    let paragraphFragmentCount: Int?
    let paragraphUTF16Length: Int?
    let paragraphSelectedRange: GoogleDocsTextRange?
    let paragraphFrame: CGRect?

    let currentFragmentUTF16Length: Int?
    let currentFragmentSelectedRange: GoogleDocsTextRange?
    let currentFragmentFrame: CGRect?
    let currentHostWidth: CGFloat?
    let currentRendererWidth: CGFloat?
    let currentWidthError: CGFloat?
    let hiddenToVisibleX: CGFloat?
    let currentCaretAdvanceError: CGFloat?
    let currentRendererCaretError: CGFloat?

    let priorLongFragmentCount: Int?
    let priorValidatedFragmentCount: Int?
    let excludedPriorOriginMismatchCount: Int?
    let maximumPriorOriginDelta: CGFloat?
    let maximumPriorWidthError: CGFloat?
    let conservativePriorRightEdge: CGFloat?
    let inferredLineLeft: CGFloat?
    let inferredLineRight: CGFloat?
    let remainingInlineWidth: CGFloat?
    let maximumFinalGeometryDelta: CGFloat?
    let maximumFinalVisibleGeometryDelta: CGFloat?
}

enum GoogleDocsChromeTerminalParagraphPlacementRead: Equatable {
    case proven(GoogleDocsChromeTerminalParagraphPlacementProof)
    case rejected(GoogleDocsChromeTerminalParagraphPlacementRejection)
}

/// Proves a renderer and conservative inline width from the terminal Docs
/// paragraph without trusting Chrome's hidden absolute fragment coordinates.
///
/// Chrome exposes the visible caret and page in screen coordinates, while the
/// paragraph fragments remain at a hidden 1-point-high text-area origin. Their
/// text, selections, widths, and origin cohorts are coherent. The reader
/// therefore validates renderer metrics in that hidden space, selects only
/// prior fragments in the current fragment's origin cohort, then translates
/// each admitted hidden right edge into visible space by anchoring the current
/// hidden right edge to the independently visible caret. Other origin cohorts
/// are not evidence for the current writing column, but they also do not
/// invalidate valid evidence from the matching cohort.
enum GoogleDocsChromeTerminalParagraphPlacementReader {
    private struct Fragment<Element> {
        let element: Element
        let value: String
        let utf16Length: Int
        let frame: CGRect

        var isSubstantive: Bool {
            !value.isEmpty &&
                !GoogleDocsWhitespace.isCollapsibleSpaceOnly(value)
        }
    }

    private struct Observation {
        var resolvedRendererFontName: String?
        var resolvedRendererFontSize: CGFloat?
        var rendererDefaultLineHeight: CGFloat?
        var rendererCaretLineHeightError: CGFloat?
        var hostAttributedFontSize: CGFloat?
        var hostAttributedFontSizeError: CGFloat?
        var documentDirectChildCount: Int?
        var markerChildCount: Int?
        var paragraphFragmentCount: Int?
        var paragraphUTF16Length: Int?
        var paragraphSelectedRange: GoogleDocsTextRange?
        var paragraphFrame: CGRect?
        var currentFragmentUTF16Length: Int?
        var currentFragmentSelectedRange: GoogleDocsTextRange?
        var currentFragmentFrame: CGRect?
        var currentHostWidth: CGFloat?
        var currentRendererWidth: CGFloat?
        var currentWidthError: CGFloat?
        var hiddenToVisibleX: CGFloat?
        var currentCaretAdvanceError: CGFloat?
        var currentRendererCaretError: CGFloat?
        var priorLongFragmentCount: Int?
        var priorValidatedFragmentCount: Int?
        var excludedPriorOriginMismatchCount: Int?
        var maximumPriorOriginDelta: CGFloat?
        var maximumPriorWidthError: CGFloat?
        var conservativePriorRightEdge: CGFloat?
        var inferredLineLeft: CGFloat?
        var inferredLineRight: CGFloat?
        var remainingInlineWidth: CGFloat?
        var maximumFinalGeometryDelta: CGFloat?
        var maximumFinalVisibleGeometryDelta: CGFloat?
    }

    private static let paragraphFragmentLimit = 64
    private static let minimumPriorLongFragmentUTF16Length = 24
    private static let frameContainmentTolerance: CGFloat = 1.25
    private static let hiddenOriginTolerance: CGFloat = 1.25
    private static let rendererWidthTolerance: CGFloat = 1.25
    private static let rendererLineHeightTolerance: CGFloat = 2
    private static let attributedFontSizeTolerance: CGFloat = 0.05
    private static let conservativeRightEdgeInset: CGFloat = 0.5
    private static let maximumCaretWidth: CGFloat = 3
    private static let geometryStabilityTolerance: CGFloat = 0.25

    static func read<Reader: AXReading>(
        from focusedDocumentElement: Reader.Element,
        caretRect: CGRect,
        pageFrame: CGRect,
        authorizedMarkerIdentifier: String,
        rendererFontName: String,
        rendererFontSize: CGFloat,
        rereadCaretRect: () -> CGRect?,
        rereadPageFrame: () -> CGRect?,
        reader: Reader
    ) -> GoogleDocsChromeTerminalParagraphPlacementRead {
        var observation = Observation()

        func reject(
            _ reason: GoogleDocsChromeTerminalParagraphPlacementRejectionReason
        ) -> GoogleDocsChromeTerminalParagraphPlacementRead {
            .rejected(GoogleDocsChromeTerminalParagraphPlacementRejection(
                reason: reason,
                requestedRendererFontName: rendererFontName,
                requestedRendererFontSize: rendererFontSize,
                resolvedRendererFontName: observation.resolvedRendererFontName,
                resolvedRendererFontSize: observation.resolvedRendererFontSize,
                rendererDefaultLineHeight: observation.rendererDefaultLineHeight,
                rendererCaretLineHeightError:
                    observation.rendererCaretLineHeightError,
                hostAttributedFontSize:
                    observation.hostAttributedFontSize,
                hostAttributedFontSizeError:
                    observation.hostAttributedFontSizeError,
                caretRect: caretRect,
                pageFrame: pageFrame,
                documentDirectChildCount: observation.documentDirectChildCount,
                markerChildCount: observation.markerChildCount,
                paragraphFragmentCount: observation.paragraphFragmentCount,
                paragraphUTF16Length: observation.paragraphUTF16Length,
                paragraphSelectedRange: observation.paragraphSelectedRange,
                paragraphFrame: observation.paragraphFrame,
                currentFragmentUTF16Length:
                    observation.currentFragmentUTF16Length,
                currentFragmentSelectedRange:
                    observation.currentFragmentSelectedRange,
                currentFragmentFrame: observation.currentFragmentFrame,
                currentHostWidth: observation.currentHostWidth,
                currentRendererWidth: observation.currentRendererWidth,
                currentWidthError: observation.currentWidthError,
                hiddenToVisibleX: observation.hiddenToVisibleX,
                currentCaretAdvanceError:
                    observation.currentCaretAdvanceError,
                currentRendererCaretError:
                    observation.currentRendererCaretError,
                priorLongFragmentCount: observation.priorLongFragmentCount,
                priorValidatedFragmentCount:
                    observation.priorValidatedFragmentCount,
                excludedPriorOriginMismatchCount:
                    observation.excludedPriorOriginMismatchCount,
                maximumPriorOriginDelta:
                    observation.maximumPriorOriginDelta,
                maximumPriorWidthError:
                    observation.maximumPriorWidthError,
                conservativePriorRightEdge:
                    observation.conservativePriorRightEdge,
                inferredLineLeft: observation.inferredLineLeft,
                inferredLineRight: observation.inferredLineRight,
                remainingInlineWidth: observation.remainingInlineWidth,
                maximumFinalGeometryDelta:
                    observation.maximumFinalGeometryDelta,
                maximumFinalVisibleGeometryDelta:
                    observation.maximumFinalVisibleGeometryDelta
            ))
        }

        guard isFiniteRect(caretRect, allowsZeroWidth: true),
              caretRect.height > 0,
              caretRect.width <= maximumCaretWidth else {
            return reject(.invalidCaretGeometry)
        }
        guard isFiniteRect(pageFrame, allowsZeroWidth: false) else {
            return reject(.invalidPageGeometry)
        }
        guard contains(caretRect, in: pageFrame) else {
            return reject(.caretOutsidePage)
        }
        guard authorizedMarkerIdentifier.utf16.count == 36,
              UUID(uuidString: authorizedMarkerIdentifier) != nil else {
            return reject(.authorizedMarkerIdentifierInvalid)
        }

        let requestedFontName = rendererFontName.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !requestedFontName.isEmpty,
              rendererFontSize.isFinite,
              rendererFontSize > 0 else {
            return reject(.invalidRendererFontRequest)
        }
        guard let rendererFont = NSFont(
            name: requestedFontName,
            size: rendererFontSize
        ) else {
            return reject(.rendererFontUnavailable)
        }
        observation.resolvedRendererFontName = rendererFont.fontName
        observation.resolvedRendererFontSize = rendererFont.pointSize
        let rendererDefaultLineHeight = NSLayoutManager()
            .defaultLineHeight(for: rendererFont)
        observation.rendererDefaultLineHeight = rendererDefaultLineHeight
        guard rendererDefaultLineHeight.isFinite,
              rendererDefaultLineHeight > 0 else {
            return reject(.rendererDefaultLineHeightUnavailable)
        }
        let rendererCaretLineHeightError = abs(
            rendererDefaultLineHeight - caretRect.height
        )
        observation.rendererCaretLineHeightError =
            rendererCaretLineHeightError
        guard rendererCaretLineHeightError <=
                rendererLineHeightTolerance else {
            return reject(.rendererLineHeightMismatch)
        }

        let documentChildren: [Reader.Element]
        switch reader.childrenResult(
            of: focusedDocumentElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            documentChildren = children
            observation.documentDirectChildCount = children.count
        case .failure:
            return reject(.documentChildrenReadFailed)
        case .noValue:
            return reject(.documentChildrenUnavailable)
        }
        guard documentChildren.count >= 2 else {
            return reject(.terminalDirectChildrenUnavailable)
        }
        let paragraphGroup = documentChildren[documentChildren.index(
            documentChildren.endIndex,
            offsetBy: -2
        )]
        let markerGroup = documentChildren[documentChildren.index(
            before: documentChildren.endIndex
        )]

        guard let markerGroupRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: markerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.markerGroupRoleUnavailable)
        }
        guard markerGroupRole == kAXGroupRole as String else {
            return reject(.unsupportedMarkerGroupRole)
        }
        let markerChildren: [Reader.Element]
        switch reader.childrenResult(
            of: markerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            markerChildren = children
            observation.markerChildCount = children.count
        case .failure:
            return reject(.markerChildrenReadFailed)
        case .noValue:
            return reject(.markerChildrenUnavailable)
        }
        guard markerChildren.count == 1,
              let markerLeaf = markerChildren.first else {
            return reject(.markerChildCountUnsupported)
        }
        guard let markerLeafRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: markerLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.markerLeafRoleUnavailable)
        }
        guard markerLeafRole == kAXStaticTextRole as String else {
            return reject(.unsupportedMarkerLeafRole)
        }
        guard let markerLeafValue = reader.stringAttribute(
            kAXValueAttribute,
            from: markerLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.markerLeafValueUnavailable)
        }
        guard markerLeafValue == authorizedMarkerIdentifier else {
            return reject(.markerLeafValueMismatch)
        }

        guard let paragraphRole = reader.stringAttribute(
            kAXRoleAttribute,
            from: paragraphGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) else {
            return reject(.paragraphGroupRoleUnavailable)
        }
        guard paragraphRole == kAXGroupRole as String else {
            return reject(.unsupportedParagraphGroupRole)
        }
        observation.paragraphFrame = reader.frame(
            of: paragraphGroup,
            timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
        )

        let fragmentElements: [Reader.Element]
        switch reader.childrenResult(
            of: paragraphGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            fragmentElements = children
            observation.paragraphFragmentCount = children.count
        case .failure:
            return reject(.paragraphFragmentsReadFailed)
        case .noValue:
            return reject(.paragraphFragmentsUnavailable)
        }
        guard !fragmentElements.isEmpty,
              fragmentElements.count <= paragraphFragmentLimit else {
            return reject(.paragraphFragmentCountUnsupported)
        }

        var fragments: [Fragment<Reader.Element>] = []
        fragments.reserveCapacity(fragmentElements.count)
        var paragraphUTF16Length = 0
        for fragmentElement in fragmentElements {
            guard let role = reader.stringAttribute(
                kAXRoleAttribute,
                from: fragmentElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.paragraphFragmentRoleUnavailable)
            }
            guard role == kAXStaticTextRole as String else {
                return reject(.unsupportedParagraphFragmentRole)
            }
            guard let value = reader.stringAttribute(
                kAXValueAttribute,
                from: fragmentElement,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
            ) else {
                return reject(.paragraphFragmentValueUnavailable)
            }
            let utf16Length = value.utf16.count
            let (nextLength, overflow) = paragraphUTF16Length
                .addingReportingOverflow(utf16Length)
            guard !overflow else {
                return reject(.paragraphUTF16LengthOverflow)
            }
            paragraphUTF16Length = nextLength
            guard let frame = reader.frame(
                of: fragmentElement,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
            ) else {
                return reject(.paragraphFragmentFrameUnavailable)
            }
            guard isFiniteHiddenFragmentFrame(frame) else {
                return reject(.invalidParagraphFragmentFrame)
            }
            fragments.append(Fragment(
                element: fragmentElement,
                value: value,
                utf16Length: utf16Length,
                frame: frame
            ))
        }
        observation.paragraphUTF16Length = paragraphUTF16Length

        guard let currentFragment = fragments.last,
              currentFragment.isSubstantive,
              currentFragment.utf16Length > 0,
              currentFragment.frame.width > 0 else {
            return reject(.currentFragmentTextEmpty)
        }
        observation.currentFragmentUTF16Length =
            currentFragment.utf16Length
        observation.currentFragmentFrame = currentFragment.frame
        observation.currentHostWidth = currentFragment.frame.width

        guard let paragraphSelection = selectedRange(
            of: paragraphGroup,
            reader: reader
        ) else {
            return reject(.paragraphSelectionUnavailable)
        }
        observation.paragraphSelectedRange = paragraphSelection
        guard paragraphSelection == GoogleDocsTextRange(
            location: paragraphUTF16Length,
            length: 0
        ) else {
            return reject(.paragraphSelectionLagging)
        }
        guard let currentSelection = selectedRange(
            of: currentFragment.element,
            reader: reader
        ) else {
            return reject(.currentFragmentSelectionUnavailable)
        }
        observation.currentFragmentSelectedRange = currentSelection
        guard currentSelection == GoogleDocsTextRange(
            location: currentFragment.utf16Length,
            length: 0
        ) else {
            return reject(.currentFragmentSelectionLagging)
        }

        let attributedSampleRange = CFRange(
            location: paragraphUTF16Length - 1,
            length: 1
        )
        guard let attributedSample = reader.attributedString(
                for: attributedSampleRange,
                from: paragraphGroup,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ),
              let hostAttributedFontSize = attributedFontSize(
                in: attributedSample
              ) else {
            return reject(.paragraphAttributedFontUnavailable)
        }
        observation.hostAttributedFontSize = hostAttributedFontSize
        let hostAttributedFontSizeError = abs(
            hostAttributedFontSize - rendererFont.pointSize
        )
        observation.hostAttributedFontSizeError =
            hostAttributedFontSizeError
        guard hostAttributedFontSizeError <= attributedFontSizeTolerance else {
            return reject(.paragraphAttributedFontSizeMismatch)
        }

        let currentRendererWidth = measuredWidth(
            currentFragment.value,
            font: rendererFont
        )
        observation.currentRendererWidth = currentRendererWidth
        let currentWidthError = abs(
            currentRendererWidth - currentFragment.frame.width
        )
        observation.currentWidthError = currentWidthError
        guard currentWidthError <= rendererWidthTolerance else {
            return reject(.currentFragmentRendererWidthMismatch)
        }

        let hiddenToVisibleX =
            caretRect.minX - currentFragment.frame.maxX
        observation.hiddenToVisibleX = hiddenToVisibleX
        let inferredLineLeft =
            currentFragment.frame.minX + hiddenToVisibleX
        observation.inferredLineLeft = inferredLineLeft
        guard hiddenToVisibleX.isFinite,
              inferredLineLeft.isFinite,
              inferredLineLeft >= pageFrame.minX - frameContainmentTolerance,
              inferredLineLeft < caretRect.minX else {
            return reject(.inferredLineLeftOutsidePage)
        }
        let currentCaretAdvanceError = abs(
            currentFragment.frame.maxX + hiddenToVisibleX - caretRect.minX
        )
        observation.currentCaretAdvanceError = currentCaretAdvanceError
        let currentRendererCaretError = abs(
            currentFragment.frame.minX + hiddenToVisibleX +
                currentRendererWidth - caretRect.minX
        )
        observation.currentRendererCaretError = currentRendererCaretError
        guard currentRendererCaretError <= rendererWidthTolerance else {
            return reject(.currentFragmentRendererCaretMismatch)
        }

        let priorLongFragments = fragments.dropLast().filter {
            $0.isSubstantive &&
                $0.utf16Length >= minimumPriorLongFragmentUTF16Length &&
                $0.frame.width > 0
        }
        observation.priorLongFragmentCount = priorLongFragments.count
        guard !priorLongFragments.isEmpty else {
            return reject(.priorLongFragmentUnavailable)
        }

        var priorMetrics: [GoogleDocsChromeTerminalParagraphFragmentMetrics] = []
        priorMetrics.reserveCapacity(priorLongFragments.count)
        var excludedPriorOriginMismatchCount = 0
        var maximumPriorOriginDelta: CGFloat = 0
        var maximumPriorWidthError: CGFloat = 0
        for priorFragment in priorLongFragments {
            let originDelta = abs(
                priorFragment.frame.minX - currentFragment.frame.minX
            )
            maximumPriorOriginDelta = max(
                maximumPriorOriginDelta,
                originDelta
            )
            observation.maximumPriorOriginDelta = maximumPriorOriginDelta
            guard originDelta <= hiddenOriginTolerance else {
                excludedPriorOriginMismatchCount += 1
                observation.excludedPriorOriginMismatchCount =
                    excludedPriorOriginMismatchCount
                continue
            }
            let rendererWidth = measuredWidth(
                priorFragment.value,
                font: rendererFont
            )
            let widthError = abs(rendererWidth - priorFragment.frame.width)
            maximumPriorWidthError = max(maximumPriorWidthError, widthError)
            observation.maximumPriorWidthError = maximumPriorWidthError
            guard widthError <= rendererWidthTolerance else {
                return reject(.priorLongFragmentRendererWidthMismatch)
            }
            priorMetrics.append(
                GoogleDocsChromeTerminalParagraphFragmentMetrics(
                    utf16Length: priorFragment.utf16Length,
                    hostFrame: priorFragment.frame,
                    rendererWidth: rendererWidth,
                    widthError: widthError
                )
            )
            observation.priorValidatedFragmentCount = priorMetrics.count
        }
        guard !priorMetrics.isEmpty else {
            return reject(.priorLongFragmentOriginMismatch)
        }
        observation.excludedPriorOriginMismatchCount =
            excludedPriorOriginMismatchCount
        observation.maximumPriorOriginDelta = maximumPriorOriginDelta

        let projectedPriorRightEdges = priorMetrics.map {
            $0.hostFrame.maxX + hiddenToVisibleX
        }
        guard let minimumPriorRightEdge = projectedPriorRightEdges.min(),
              let maximumPriorRightEdge = projectedPriorRightEdges.max() else {
            return reject(.conservativeRightEdgeUnavailable)
        }
        let conservativePriorRightEdge = minimumPriorRightEdge
        observation.conservativePriorRightEdge =
            conservativePriorRightEdge
        let inferredLineRight = min(
            conservativePriorRightEdge - conservativeRightEdgeInset,
            pageFrame.maxX - conservativeRightEdgeInset
        )
        observation.inferredLineRight = inferredLineRight
        guard inferredLineRight.isFinite,
              inferredLineRight > caretRect.maxX,
              inferredLineRight <=
                pageFrame.maxX + frameContainmentTolerance else {
            return reject(.conservativeRightEdgeOutsidePage)
        }
        let remainingInlineWidth = inferredLineRight - caretRect.maxX
        observation.remainingInlineWidth = remainingInlineWidth
        guard remainingInlineWidth.isFinite,
              remainingInlineWidth > 0 else {
            return reject(.remainingInlineWidthUnavailable)
        }

        guard let finalParagraphSelection = selectedRange(
            of: paragraphGroup,
            reader: reader
        ) else {
            return reject(.paragraphSelectionRereadUnavailable)
        }
        observation.paragraphSelectedRange = finalParagraphSelection
        guard finalParagraphSelection == paragraphSelection else {
            return reject(.paragraphSelectionChanged)
        }
        guard let finalCurrentSelection = selectedRange(
            of: currentFragment.element,
            reader: reader
        ) else {
            return reject(.currentFragmentSelectionRereadUnavailable)
        }
        observation.currentFragmentSelectedRange = finalCurrentSelection
        guard finalCurrentSelection == currentSelection else {
            return reject(.currentFragmentSelectionChanged)
        }

        let finalDocumentChildren: [Reader.Element]
        switch reader.childrenResult(
            of: focusedDocumentElement,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalDocumentChildren = children
        case .failure:
            return reject(.documentChildrenRereadFailed)
        case .noValue:
            return reject(.documentChildrenRereadUnavailable)
        }
        guard finalDocumentChildren.count == documentChildren.count,
              let finalParagraphGroup = finalDocumentChildren.dropLast().last,
              let finalMarkerGroup = finalDocumentChildren.last,
              reader.elementsEqual(finalParagraphGroup, paragraphGroup),
              reader.elementsEqual(finalMarkerGroup, markerGroup) else {
            return reject(.terminalStructureChanged)
        }

        let finalMarkerChildren: [Reader.Element]
        switch reader.childrenResult(
            of: finalMarkerGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalMarkerChildren = children
        case .failure:
            return reject(.markerChildrenRereadFailed)
        case .noValue:
            return reject(.markerChildrenRereadUnavailable)
        }
        guard finalMarkerChildren.count == 1,
              let finalMarkerLeaf = finalMarkerChildren.first,
              reader.elementsEqual(finalMarkerLeaf, markerLeaf),
              reader.stringAttribute(
                kAXRoleAttribute,
                from: finalMarkerLeaf,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ) == kAXStaticTextRole as String else {
            return reject(.markerStructureChanged)
        }
        guard reader.stringAttribute(
            kAXValueAttribute,
            from: finalMarkerLeaf,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) == authorizedMarkerIdentifier else {
            return reject(.markerLeafValueChanged)
        }

        let finalFragmentElements: [Reader.Element]
        switch reader.childrenResult(
            of: paragraphGroup,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ) {
        case .available(let children):
            finalFragmentElements = children
        case .failure:
            return reject(.paragraphFragmentsRereadFailed)
        case .noValue:
            return reject(.paragraphFragmentsRereadUnavailable)
        }
        guard finalFragmentElements.count == fragments.count else {
            return reject(.paragraphFragmentStructureChanged)
        }
        var maximumFinalGeometryDelta: CGFloat = 0
        for (fragment, finalElement) in zip(
            fragments,
            finalFragmentElements
        ) {
            guard reader.elementsEqual(fragment.element, finalElement) else {
                return reject(.paragraphFragmentStructureChanged)
            }
            guard SuggestionTextBytes.equals(
                reader.stringAttribute(
                    kAXValueAttribute,
                    from: finalElement,
                    timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
                ),
                Optional(fragment.value)
            ) else {
                return reject(.paragraphFragmentValueChanged)
            }
            guard let finalFrame = reader.frame(
                of: finalElement,
                timeout: GoogleDocsExtractionDefaults.axGeometryTimeout
            ), isFiniteHiddenFragmentFrame(finalFrame) else {
                return reject(.paragraphFragmentFrameUnavailable)
            }
            let delta = max(
                abs(finalFrame.minX - fragment.frame.minX),
                abs(finalFrame.width - fragment.frame.width)
            )
            maximumFinalGeometryDelta = max(
                maximumFinalGeometryDelta,
                delta
            )
            guard delta <= geometryStabilityTolerance else {
                return reject(.paragraphFragmentGeometryChanged)
            }
        }
        observation.maximumFinalGeometryDelta = maximumFinalGeometryDelta
        guard let finalAttributedSample = reader.attributedString(
                for: attributedSampleRange,
                from: paragraphGroup,
                timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
              ),
              let finalAttributedFontSize = attributedFontSize(
                in: finalAttributedSample
              ) else {
            return reject(.paragraphAttributedFontUnavailable)
        }
        guard abs(finalAttributedFontSize - hostAttributedFontSize) <=
                attributedFontSizeTolerance else {
            return reject(.paragraphAttributedFontSizeMismatch)
        }

        guard let finalCaretRect = rereadCaretRect(),
              isFiniteRect(finalCaretRect, allowsZeroWidth: true),
              finalCaretRect.width <= maximumCaretWidth else {
            return reject(.visibleCaretRereadUnavailable)
        }
        guard let finalPageFrame = rereadPageFrame(),
              isFiniteRect(finalPageFrame, allowsZeroWidth: false) else {
            return reject(.visiblePageRereadUnavailable)
        }
        let finalCaretGeometryDelta = geometryDelta(
            caretRect,
            finalCaretRect
        )
        let finalPageGeometryDelta = geometryDelta(
            pageFrame,
            finalPageFrame
        )
        observation.maximumFinalVisibleGeometryDelta = max(
            finalCaretGeometryDelta,
            finalPageGeometryDelta
        )
        guard finalCaretGeometryDelta <= geometryStabilityTolerance else {
            return reject(.visibleCaretGeometryChanged)
        }
        guard finalPageGeometryDelta <= geometryStabilityTolerance else {
            return reject(.visiblePageGeometryChanged)
        }
        guard contains(finalCaretRect, in: finalPageFrame) else {
            return reject(.finalCaretOutsidePage)
        }

        return .proven(GoogleDocsChromeTerminalParagraphPlacementProof(
            rendererFontName: rendererFont.fontName,
            rendererFontSize: rendererFont.pointSize,
            rendererDefaultLineHeight: rendererDefaultLineHeight,
            rendererCaretLineHeightError: rendererCaretLineHeightError,
            hostAttributedFontSize: hostAttributedFontSize,
            hostAttributedFontSizeError: hostAttributedFontSizeError,
            pageFrame: pageFrame,
            paragraphFrame: observation.paragraphFrame,
            paragraphUTF16Length: paragraphUTF16Length,
            paragraphSelectedRange: paragraphSelection,
            currentFragmentMetrics:
                GoogleDocsChromeTerminalParagraphFragmentMetrics(
                    utf16Length: currentFragment.utf16Length,
                    hostFrame: currentFragment.frame,
                    rendererWidth: currentRendererWidth,
                    widthError: currentWidthError
                ),
            currentFragmentSelectedRange: currentSelection,
            hiddenToVisibleX: hiddenToVisibleX,
            currentCaretAdvanceError: currentCaretAdvanceError,
            currentRendererCaretError: currentRendererCaretError,
            priorCandidateFragmentCount: priorLongFragments.count,
            priorLongFragmentMetrics: priorMetrics,
            excludedPriorOriginMismatchCount:
                excludedPriorOriginMismatchCount,
            maximumPriorOriginDelta: maximumPriorOriginDelta,
            maximumPriorWidthError: maximumPriorWidthError,
            priorRightEdgeSpread:
                maximumPriorRightEdge - minimumPriorRightEdge,
            conservativePriorRightEdge: conservativePriorRightEdge,
            inferredLineLeft: inferredLineLeft,
            inferredLineRight: inferredLineRight,
            remainingInlineWidth: remainingInlineWidth,
            maximumFinalGeometryDelta: maximumFinalGeometryDelta,
            maximumFinalVisibleGeometryDelta: max(
                finalCaretGeometryDelta,
                finalPageGeometryDelta
            )
        ))
    }

    private static func selectedRange<Reader: AXReading>(
        of element: Reader.Element,
        reader: Reader
    ) -> GoogleDocsTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout: GoogleDocsExtractionDefaults.axTraversalTimeout
        ), range.location >= 0, range.length >= 0 else {
            return nil
        }
        return GoogleDocsTextRange(
            location: range.location,
            length: range.length
        )
    }

    private static func measuredWidth(_ text: String, font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private static func attributedFontSize(
        in attributedString: NSAttributedString
    ) -> CGFloat? {
        guard attributedString.length > 0 else { return nil }
        let attributes = attributedString.attributes(
            at: 0,
            effectiveRange: nil
        )
        if let font = attributes[.font] as? NSFont,
           font.pointSize.isFinite,
           font.pointSize > 0 {
            return font.pointSize
        }
        let axFontKey = NSAttributedString.Key("AXFont")
        guard let dictionary = attributes[axFontKey] as? NSDictionary else {
            return nil
        }
        for key in ["AXFontSize", "FontSize", "Size"] {
            if let number = dictionary[key] as? NSNumber {
                let size = CGFloat(number.doubleValue)
                if size.isFinite, size > 0 { return size }
            }
            if let string = dictionary[key] as? String,
               let value = Double(string) {
                let size = CGFloat(value)
                if size.isFinite, size > 0 { return size }
            }
        }
        return nil
    }

    private static func isFiniteHiddenFragmentFrame(_ rect: CGRect) -> Bool {
        !rect.isNull &&
            !rect.isInfinite &&
            rect.origin.x.isFinite &&
            rect.size.width.isFinite &&
            rect.width >= 0
    }

    private static func isFiniteRect(
        _ rect: CGRect,
        allowsZeroWidth: Bool
    ) -> Bool {
        !rect.isNull &&
            !rect.isInfinite &&
            rect.origin.x.isFinite &&
            rect.origin.y.isFinite &&
            rect.size.width.isFinite &&
            rect.size.height.isFinite &&
            (allowsZeroWidth ? rect.width >= 0 : rect.width > 0) &&
            rect.height > 0
    }

    private static func contains(_ rect: CGRect, in bounds: CGRect) -> Bool {
        rect.minX >= bounds.minX - frameContainmentTolerance &&
            rect.maxX <= bounds.maxX + frameContainmentTolerance &&
            rect.minY >= bounds.minY - frameContainmentTolerance &&
            rect.maxY <= bounds.maxY + frameContainmentTolerance
    }

    private static func geometryDelta(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        max(
            max(
                abs(lhs.minX - rhs.minX),
                abs(lhs.minY - rhs.minY)
            ),
            max(
                abs(lhs.width - rhs.width),
                abs(lhs.height - rhs.height)
            )
        )
    }
}
