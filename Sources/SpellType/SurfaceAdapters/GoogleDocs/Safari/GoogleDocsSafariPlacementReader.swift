import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

final class GoogleDocsSafariPlacementReader: GoogleDocsPlacementReading {
    private let fontSizeCalibrator = GoogleDocsSafariFontSizeCalibrator()

    func read<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        documentText: String?,
        documentSelectedRange: GoogleDocsTextRange?,
        terminalBoundaryAuthorization _:
            GoogleDocsTerminalBoundaryAuthorization,
        surfaceID: String,
        reader: Reader
    ) -> GoogleDocsPlacementRead {
        var rejection: GoogleDocsNativePlacementRejection?
        guard let extraction = GoogleDocsNativePlacementExtractor.extract(
            from: candidate,
            selectedRange: selectedRange,
            documentText: documentText,
            documentSelectedRange: documentSelectedRange,
            rejection: &rejection,
            reader: reader
        ) else {
            let staleGeometryReasons: Set<
                GoogleDocsNativePlacementRejectionReason
            > = [
                .missingCaretGeometry,
                .caretOutsideComposeFrame,
                .caretOutsideVisibleCanvas,
            ]
            let invalidates = rejection.map {
                staleGeometryReasons.contains($0.reason)
            } ?? false
            return .retryableUnavailable(
                invalidatesStructuralCandidate: invalidates
            )
        }
        let resolved = fontSizeCalibrator.resolve(
            extraction,
            surfaceID: surfaceID,
            toolbarFontSize: GoogleDocsSafariToolbarFontSizeReader.read(
                from: candidate,
                reader: reader
            )
        )
        return .ready(resolved)
    }

    func recordFontSizeProof(
        surfaceID: String,
        text: String,
        beforePlacement: SuggestionPlacement,
        afterPlacement: SuggestionPlacement
    ) {
        let outcome = fontSizeCalibrator.recordPasteProof(
            surfaceID: surfaceID,
            text: text,
            beforePlacement: beforePlacement,
            afterPlacement: afterPlacement
        )
        GoogleDocsSurfaceDiagnostics.recordSafariFontSizeProof(
            outcome: outcome,
            surfaceID: surfaceID
        )
    }
}
