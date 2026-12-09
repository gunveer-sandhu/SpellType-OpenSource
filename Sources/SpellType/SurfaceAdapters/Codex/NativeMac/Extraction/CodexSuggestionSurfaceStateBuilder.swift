import SpellTypeSuggestionHandoff

struct CodexSuggestionSurfaceStateBuilder {
    static func build(from facts: CodexComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              CodexComposeCurrentness.isCollapsedComposerSelection(facts) else {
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
