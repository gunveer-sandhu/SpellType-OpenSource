enum WhatsAppComposeCurrentness {
    static func isRenderableAtDraftEnd(_ facts: WhatsAppComposeFacts) -> Bool {
        SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
            location: facts.selectedRange.location,
            length: facts.selectedRange.length,
            text: facts.rawDraft
        )
    }
}
