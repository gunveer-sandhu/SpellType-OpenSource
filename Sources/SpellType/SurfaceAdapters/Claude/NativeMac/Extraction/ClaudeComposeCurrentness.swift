enum ClaudeComposeCurrentness {
    static func isCollapsedComposerSelection(_ facts: ClaudeComposeFacts) -> Bool {
        SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
            location: facts.selectedRange.location,
            length: facts.selectedRange.length,
            text: facts.draft
        )
    }
}
