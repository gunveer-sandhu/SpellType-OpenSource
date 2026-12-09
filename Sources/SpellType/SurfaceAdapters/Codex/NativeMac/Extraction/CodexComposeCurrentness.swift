enum CodexComposeCurrentness {
    static func isCollapsedComposerSelection(_ facts: CodexComposeFacts) -> Bool {
        SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
            location: facts.selectedRange.location,
            length: facts.selectedRange.length,
            text: facts.draft
        )
    }
}
