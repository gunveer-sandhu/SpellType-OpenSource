import SpellTypeSuggestionHandoff

struct SlackSuggestionSurfaceStateBuilder {
    static func build(from facts: SlackComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID) else { return nil }

        let draft = SlackComposeCurrentness
            .normalizedNativeDraft(facts.rawDraft)
        guard SlackComposeCurrentness.isCollapsedAtDraftEnd(
            facts.selectedRange,
            rawDraft: facts.rawDraft,
            normalizedDraft: draft
        ) else {
            return nil
        }

        return SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            draft: draft,
            placement: facts.ghostPlacementArea,
            canInject: true
        )
    }
}
