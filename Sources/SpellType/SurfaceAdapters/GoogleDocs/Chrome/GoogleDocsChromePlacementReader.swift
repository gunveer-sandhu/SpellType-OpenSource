import SpellTypeAccessibility

final class GoogleDocsChromePlacementReader: GoogleDocsPlacementReading {
    private let selectionResolver: GoogleDocsChromeSelectionResolver

    init(selectionResolver: GoogleDocsChromeSelectionResolver) {
        self.selectionResolver = selectionResolver
    }

    func read<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String?,
        documentSelectedRange: GoogleDocsTextRange?,
        terminalBoundaryAuthorization:
            GoogleDocsTerminalBoundaryAuthorization,
        surfaceID: String,
        reader: Reader
    ) -> GoogleDocsPlacementRead {
        var resolvedDocumentText = documentText
        var resolvedDocumentSelectedRange = documentSelectedRange
        var resolvedTerminalAuthorization = terminalBoundaryAuthorization
        if resolvedDocumentText == nil ||
            !resolvedTerminalAuthorization.isResolved {
            let selectionResolution = selectionResolver.resolve(
                from: candidate,
                reportedSelectedRange: selectedRange,
                reader: reader
            )
            if !resolvedTerminalAuthorization.isResolved {
                resolvedTerminalAuthorization = .resolved(
                    selectionResolution.terminalBoundaryProof?
                        .markerIdentifier
                )
            }
            if resolvedDocumentText == nil,
               case .verifiedDocument(
                let text,
                let selectedRange,
                _
               ) = selectionResolution.placementDocumentContext {
                resolvedDocumentText = text
                resolvedDocumentSelectedRange = selectedRange
            }
        }

        let toolbarStyleRead = GoogleDocsChromeToolbarTextStyleReader.read(
            from: candidate,
            reader: reader
        )
        var rejection: GoogleDocsChromePlacementRejection?
        guard let extraction = GoogleDocsChromePlacementExtractor.extract(
            from: candidate,
            selectedRange: selectedRange,
            documentText: resolvedDocumentText,
            documentSelectedRange: resolvedDocumentSelectedRange,
            toolbarTextStyle: toolbarStyleRead.style,
            authorizedTerminalMarkerIdentifier:
                resolvedTerminalAuthorization.markerIdentifier,
            rejection: &rejection,
            reader: reader
        ) else {
            GoogleDocsSurfaceDiagnostics.recordChromePlacementResolutionRejected(
                browserKind: .chrome,
                surfaceID: surfaceID,
                placementRejection: rejection,
                toolbarStyleRead: toolbarStyleRead
            )
            let invalidates = GoogleDocsChromePlacementFailureClassifier
                .invalidatesStructuralCandidate(
                    placementRejection: rejection,
                    toolbarStyleRead: toolbarStyleRead
                )
            return GoogleDocsChromePlacementFailureClassifier.read(
                for: rejection,
                toolbarStyleRead: toolbarStyleRead,
                invalidatesStructuralCandidate: invalidates
            )
        }
        return .ready(extraction)
    }
}
