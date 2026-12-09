import Foundation
import SpellTypeSuggestionHandoff

/// Builds the browser-neutral autocomplete surface state.
enum GoogleDocsSuggestionSurfaceStateBuilder {
    static func build(from facts: GoogleDocsComposeFacts) -> SuggestionSurfaceState? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              !facts.userDraft.isEmpty,
              GoogleDocsComposeCurrentness.isRenderable(facts) else {
            return nil
        }

        let proofKind: SuggestionSurfaceProofKind = facts.draftSource ==
            .verifiedAXDocumentText ? .live : .projected
        return SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            draft: facts.userDraft,
            placementReadiness: facts.placementReadiness,
            canInject: true,
            proofKind: proofKind,
            projectionBaseDraft: proofKind == .projected
                ? projectionBaseDraft(from: facts)
                : nil
        )
    }

    private static func projectionBaseDraft(from facts: GoogleDocsComposeFacts) -> String {
        if let verifiedProjectionBaseDraft = facts.verifiedProjectionBaseDraft,
           !verifiedProjectionBaseDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           SuggestionTextBytes.hasPrefix(
            facts.userDraft,
            verifiedProjectionBaseDraft
           ) {
            return verifiedProjectionBaseDraft
        }
        if let inputBase = facts.inputBufferBaseDraft,
           !inputBase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           SuggestionTextBytes.hasPrefix(facts.userDraft, inputBase) {
            return inputBase
        }
        return facts.userDraft
    }
}
