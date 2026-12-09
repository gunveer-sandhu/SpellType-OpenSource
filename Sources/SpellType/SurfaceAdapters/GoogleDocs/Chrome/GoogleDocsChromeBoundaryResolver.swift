import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct GoogleDocsChromeBoundaryResolver: GoogleDocsBoundaryResolving {
    func resolvesWhitespaceTailAsDocumentEnd(
        rawDocumentText _: String,
        selectedRange _: GoogleDocsTextRange
    ) -> Bool {
        false
    }

    func resolveBoundary(
        textBoundary: GoogleDocsComposeBoundaryKind,
        visualProof: GoogleDocsVisualBoundaryProof?
    ) -> GoogleDocsBoundaryResolution {
        guard !textBoundary.isSupported,
              let visualProof else {
            return GoogleDocsBoundaryResolution(
                boundaryKind: textBoundary,
                visualProof: nil
            )
        }
        return GoogleDocsBoundaryResolution(
            boundaryKind: visualProof.boundaryKind ?? textBoundary,
            visualProof: visualProof
        )
    }

    func visualBoundaryProof<Reader: AXReading>(
        from candidate: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        selectedRange: GoogleDocsTextRange,
        rawAXDocumentText: String,
        placement: SuggestionPlacement?,
        reader: Reader
    ) -> GoogleDocsVisualBoundaryProof? {
        GoogleDocsChromeVisualLineBoundaryProofReader.read(
            from: candidate,
            selectedRange: selectedRange,
            rawAXDocumentText: rawAXDocumentText,
            placement: placement,
            reader: reader
        )
    }
}
