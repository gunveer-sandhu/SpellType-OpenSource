enum NotesComposeCurrentness {
    static func isRenderableAtDraftEnd(_ facts: NotesComposeFacts) -> Bool {
        SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
            location: facts.selectedRange.location,
            length: facts.selectedRange.length,
            text: facts.draft
        )
    }
}
