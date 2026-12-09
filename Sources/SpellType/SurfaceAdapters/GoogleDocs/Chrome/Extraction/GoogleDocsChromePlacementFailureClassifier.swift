enum GoogleDocsChromePlacementFailureClassifier {
    static func read(
        for rejection: GoogleDocsChromePlacementRejection?,
        toolbarStyleRead: GoogleDocsChromeToolbarTextStyleRead?,
        invalidatesStructuralCandidate: Bool
    ) -> GoogleDocsPlacementRead {
        let retryable = GoogleDocsPlacementRead.retryableUnavailable(
            invalidatesStructuralCandidate: invalidatesStructuralCandidate
        )
        let definitive = GoogleDocsPlacementRead.definitiveUnavailable(
            invalidatesStructuralCandidate: invalidatesStructuralCandidate
        )
        guard let rejection else { return retryable }

        switch rejection.reason {
        case .missingCaretGeometry,
             .caretOutsideComposeFrame,
             .missingVisualFontSize,
             .missingPageContentFrame,
             .missingHiddenDocumentFrame,
             .invalidHiddenDocumentInlineWidth,
             .missingNormalizedDocumentPrefix,
             .caretOutsideVisibleCanvas:
            return retryable

        case .toolbarStyleUnavailable:
            switch toolbarStyleRead?.rejectionReason {
            case .fontUnavailableToAppKit,
                 .invalidToolbarNumericValue:
                return definitive
            case .missingFontFamilyControl,
                 .missingFontSizeControl,
                 .missingDocsZoomControl,
                 .missingBoldControl,
                 .missingItalicControl,
                 .missingUnderlineControl,
                 .missingSelectedFontFamily,
                 .unreadableFontSize,
                 .unreadableDocsZoom,
                 .unreadableInlineStyle,
                 .none:
                return retryable
            }

        case .toolbarStyleDoesNotMatchCaretMetrics:
            return rejection.caretLineHeight.map { $0 <= 2 } == true
                ? retryable
                : definitive

        case .paragraphColumnProofRejected:
            guard let reason = rejection
                .paragraphColumnProofRejection?.reason else {
                return retryable
            }
            switch reason {
            case .focusedParagraphChildrenReadFailed,
                 .paragraphFrameUnavailable,
                 .paragraphRoleUnavailable,
                 .paragraphBlockQuoteUnavailable,
                 .paragraphSelectionUnavailable,
                 .paragraphSelectionLagging,
                 .lineFragmentsReadFailed,
                 .currentLineRoleUnavailable,
                 .currentLineSelectionUnavailable,
                 .currentLineSelectionLagging,
                 .currentLineFrameUnavailable,
                 .currentLineWidthLagging,
                 .priorLineRoleUnavailable,
                 .priorLineFrameUnavailable:
                return retryable
            case .invalidExpectedMetrics,
                 .focusedParagraphChildrenUnavailable,
                 .unsupportedParagraphColumnWidth,
                 .unsupportedParagraphRole,
                 .unsupportedParagraphBlockQuote,
                 .lineFragmentsUnavailable,
                 .unsupportedCurrentLineRole,
                 .unsupportedCurrentLineOrigin,
                 .priorLineDoesNotReachColumnEdge:
                return definitive
            }

        case .terminalParagraphPlacementProofRejected:
            guard let reason = rejection
                .terminalParagraphProofRejection?.reason else {
                return retryable
            }
            switch reason {
            case .documentChildrenReadFailed,
                 .markerGroupRoleUnavailable,
                 .markerChildrenReadFailed,
                 .markerLeafRoleUnavailable,
                 .markerLeafValueUnavailable,
                 .paragraphGroupRoleUnavailable,
                 .paragraphFragmentsReadFailed,
                 .paragraphFragmentRoleUnavailable,
                 .paragraphFragmentValueUnavailable,
                 .paragraphFragmentFrameUnavailable,
                 .paragraphAttributedFontUnavailable,
                 .paragraphSelectionUnavailable,
                 .paragraphSelectionLagging,
                 .currentFragmentSelectionUnavailable,
                 .currentFragmentSelectionLagging,
                 .paragraphSelectionRereadUnavailable,
                 .paragraphSelectionChanged,
                 .currentFragmentSelectionRereadUnavailable,
                 .currentFragmentSelectionChanged,
                 .documentChildrenRereadFailed,
                 .documentChildrenRereadUnavailable,
                 .terminalStructureChanged,
                 .markerChildrenRereadFailed,
                 .markerChildrenRereadUnavailable,
                 .markerStructureChanged,
                 .markerLeafValueChanged,
                 .paragraphFragmentsRereadFailed,
                 .paragraphFragmentsRereadUnavailable,
                 .paragraphFragmentStructureChanged,
                 .paragraphFragmentValueChanged,
                 .paragraphFragmentGeometryChanged,
                 .visibleCaretRereadUnavailable,
                 .visiblePageRereadUnavailable,
                 .visibleCaretGeometryChanged,
                 .visiblePageGeometryChanged,
                 .finalCaretOutsidePage:
                return retryable
            case .invalidCaretGeometry,
                 .invalidPageGeometry,
                 .caretOutsidePage,
                 .authorizedMarkerIdentifierInvalid,
                 .invalidRendererFontRequest,
                 .rendererFontUnavailable,
                 .rendererDefaultLineHeightUnavailable,
                 .rendererLineHeightMismatch,
                 .paragraphAttributedFontSizeMismatch,
                 .documentChildrenUnavailable,
                 .terminalDirectChildrenUnavailable,
                 .unsupportedMarkerGroupRole,
                 .markerChildrenUnavailable,
                 .markerChildCountUnsupported,
                 .unsupportedMarkerLeafRole,
                 .markerLeafValueMismatch,
                 .unsupportedParagraphGroupRole,
                 .paragraphFragmentsUnavailable,
                 .paragraphFragmentCountUnsupported,
                 .unsupportedParagraphFragmentRole,
                 .paragraphUTF16LengthOverflow,
                 .invalidParagraphFragmentFrame,
                 .currentFragmentTextEmpty,
                 .currentFragmentRendererWidthMismatch,
                 .currentFragmentRendererCaretMismatch,
                 .priorLongFragmentUnavailable,
                 .priorLongFragmentOriginMismatch,
                 .priorLongFragmentRendererWidthMismatch,
                 .inferredLineLeftOutsidePage,
                 .conservativeRightEdgeUnavailable,
                 .conservativeRightEdgeOutsidePage,
                 .remainingInlineWidthUnavailable:
                return definitive
            }

        case .invalidSelection,
             .terminalParagraphMetricAliasUnauthorized,
             .unsupportedChromePlacementProfile,
             .unsupportedChromeInlineStyle,
             .unprovenChromePhysicalScale,
             .unsupportedChromePageGeometry,
             .currentLineReflowFailed,
             .insufficientLineWidthForColumnProof,
             .textColumnOutsidePage,
             .currentLineExceedsInlineWidth:
            return definitive

        case .lineStartDoesNotMatchPhysicalProfile:
            return retryable
        }
    }

    static func invalidatesStructuralCandidate(
        placementRejection: GoogleDocsChromePlacementRejection?,
        toolbarStyleRead: GoogleDocsChromeToolbarTextStyleRead?
    ) -> Bool {
        let staleToolbarReasons: Set<
            GoogleDocsChromeToolbarTextStyleRejectionReason
        > = [
            .missingFontFamilyControl,
            .missingFontSizeControl,
            .missingDocsZoomControl,
            .missingBoldControl,
            .missingItalicControl,
            .missingUnderlineControl,
            .missingSelectedFontFamily,
            .unreadableFontSize,
            .unreadableDocsZoom,
            .unreadableInlineStyle,
        ]
        if let reason = toolbarStyleRead?.rejectionReason,
           staleToolbarReasons.contains(reason) {
            return true
        }
        let staleGeometryReasons: Set<GoogleDocsChromePlacementRejectionReason> = [
            .missingCaretGeometry,
            .caretOutsideComposeFrame,
            .missingPageContentFrame,
            .missingHiddenDocumentFrame,
            .invalidHiddenDocumentInlineWidth,
        ]
        return placementRejection.map {
            staleGeometryReasons.contains($0.reason)
        } ?? false
    }
}
