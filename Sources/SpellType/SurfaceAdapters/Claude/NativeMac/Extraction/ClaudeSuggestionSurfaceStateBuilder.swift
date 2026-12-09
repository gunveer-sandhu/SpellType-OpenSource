import SpellTypeSuggestionHandoff

struct ClaudeSuggestionSurfaceStateBuilder {
    static func build(from facts: ClaudeComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              ClaudeComposeCurrentness.isCollapsedComposerSelection(facts) else {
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
