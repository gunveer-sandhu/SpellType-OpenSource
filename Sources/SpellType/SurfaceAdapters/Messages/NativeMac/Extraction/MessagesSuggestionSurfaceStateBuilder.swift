import SpellTypeSuggestionHandoff

struct MessagesSuggestionSurfaceStateBuilder {
    static func build(from facts: MessagesComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              MessagesComposeCurrentness.isRenderableAtDraftEnd(facts) else {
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
