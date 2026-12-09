import SpellTypeSuggestionHandoff

struct GmailSuggestionSurfaceStateBuilder {
    static func build(from facts: GmailComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              GmailComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        return SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            surroundingContextObservationRevision:
                facts.surroundingContextObservationRevision,
            draft: facts.userDraft,
            placement: facts.placement,
            canInject: true
        )
    }
}
