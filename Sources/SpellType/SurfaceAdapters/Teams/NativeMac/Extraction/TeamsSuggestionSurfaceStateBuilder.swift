import SpellTypeSuggestionHandoff

struct TeamsSuggestionSurfaceStateBuilder {
    static func build(from facts: TeamsComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              TeamsComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        return SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            draft: facts.draft,
            placement: facts.placement,
            canInject: true
        )
    }
}
