import SpellTypeSuggestionHandoff

struct WhatsAppSuggestionSurfaceStateBuilder {
    static func build(from facts: WhatsAppComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              WhatsAppComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        return SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            draft: facts.rawDraft,
            placement: facts.placement,
            canInject: true
        )
    }
}
