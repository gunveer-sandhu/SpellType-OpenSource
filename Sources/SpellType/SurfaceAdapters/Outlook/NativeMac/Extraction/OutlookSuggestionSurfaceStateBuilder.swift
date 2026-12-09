import SpellTypeSuggestionHandoff

struct OutlookSuggestionSurfaceStateBuilder {
    static func build(from facts: OutlookComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              facts.draftBoundaryProof != nil,
              SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
                  location: facts.selectedRange.location,
                  length: facts.selectedRange.length,
                  text: facts.userDraft
              ) else {
            return nil
        }

        return SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            draft: facts.userDraft,
            placement: facts.placement,
            canInject: true
        )
    }
}
