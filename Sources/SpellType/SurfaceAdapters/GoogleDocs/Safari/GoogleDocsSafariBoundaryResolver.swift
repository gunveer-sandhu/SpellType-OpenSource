import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

struct GoogleDocsSafariBoundaryResolver: GoogleDocsBoundaryResolving {
    func resolvesWhitespaceTailAsDocumentEnd(
        rawDocumentText: String,
        selectedRange: GoogleDocsTextRange
    ) -> Bool {
        GoogleDocsAXTextAnchor.hasWhitespaceOnlyTail(
            in: rawDocumentText,
            selectedRange: selectedRange
        )
    }

    func resolveBoundary(
        textBoundary: GoogleDocsComposeBoundaryKind,
        visualProof _: GoogleDocsVisualBoundaryProof?
    ) -> GoogleDocsBoundaryResolution {
        GoogleDocsBoundaryResolution(
            boundaryKind: textBoundary,
            visualProof: nil
        )
    }

    func visualBoundaryProof<Reader: AXReading>(
        from _: GoogleDocsFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        selectedRange _: GoogleDocsTextRange,
        rawAXDocumentText _: String,
        placement _: SuggestionPlacement?,
        reader _: Reader
    ) -> GoogleDocsVisualBoundaryProof? {
        nil
    }
}
