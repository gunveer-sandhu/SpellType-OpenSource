import Foundation

/// Shared currentness policy for a composed Google Docs surface read.
enum GoogleDocsComposeCurrentness {
    static func isRenderable(_ facts: GoogleDocsComposeFacts) -> Bool {
        guard facts.accessibilityProof.hasRequiredEditorAccessibility,
              SurfaceAdapterTextSelection.isCollapsed(length: facts.selectedRange.length),
              facts.selectedRange.location >= 0 else {
            return false
        }

        return facts.boundaryKind.isSupported
    }

    static func textBoundaryKind(
        rawAXDocumentText: String,
        selectedRange: GoogleDocsTextRange,
        allowsMissingDocumentText: Bool
    ) -> GoogleDocsComposeBoundaryKind {
        guard SurfaceAdapterTextSelection.isCollapsed(length: selectedRange.length),
              selectedRange.location >= 0 else {
            return .invalidSelection
        }
        guard !rawAXDocumentText.isEmpty else {
            return allowsMissingDocumentText &&
                isAtMissingDocumentTextBoundary(selectedRange)
                ? .inputBufferFallback
                : .unreadableDocumentText
        }
        return isAtSupportedDocumentEnd(
            rawAXDocumentText: rawAXDocumentText,
            selectedRange: selectedRange,
            allowsMissingDocumentText: false
        ) ? .hardTextEnd : .midLine
    }

    static func isAtSupportedDocumentEnd(
        rawAXDocumentText: String,
        selectedRange: GoogleDocsTextRange,
        allowsMissingDocumentText: Bool
    ) -> Bool {
        guard selectedRange.location >= 0 else {
            return false
        }
        guard !rawAXDocumentText.isEmpty else {
            return allowsMissingDocumentText &&
                isAtMissingDocumentTextBoundary(selectedRange)
        }

        // Host-owned boundary sentinels are resolved before this generic path.
        // Any remaining raw text after the collapsed selection—including
        // whitespace, a paragraph break, or later document content—means the
        // caret is not at the logical document end.
        return selectedRange.location == rawAXDocumentText.utf16.count
    }

    private static func isAtMissingDocumentTextBoundary(
        _ selectedRange: GoogleDocsTextRange
    ) -> Bool {
        SurfaceAdapterTextSelection.isCollapsed(length: selectedRange.length) &&
            selectedRange.location >= 0 &&
            selectedRange.location <= GoogleDocsExtractionDefaults.caretTextOffsetTolerance
    }

}
