enum MessagesComposeCurrentness {
    static func isRenderableAtDraftEnd(_ facts: MessagesComposeFacts) -> Bool {
        SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
            location: facts.selectedRange.location,
            length: facts.selectedRange.length,
            text: facts.rawDraft
        )
    }
}
