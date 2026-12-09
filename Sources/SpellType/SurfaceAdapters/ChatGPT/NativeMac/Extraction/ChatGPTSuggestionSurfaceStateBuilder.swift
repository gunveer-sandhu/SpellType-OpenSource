import SpellTypeSuggestionHandoff

struct ChatGPTSuggestionSurfaceStateBuilder {
    static func build(from facts: ChatGPTComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              ChatGPTComposeCurrentness.isCollapsedComposerSelection(facts) else {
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
