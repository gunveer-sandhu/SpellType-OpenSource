import SpellTypeSurfaceProductContracts

struct OutlookSurfaceProductContractBuilder {
    static func build(from facts: OutlookComposeFacts) -> OutlookSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              facts.draftBoundaryProof != nil,
              SurfaceAdapterTextSelection.isCollapsedAtUTF16End(
                  location: facts.selectedRange.location,
                  length: facts.selectedRange.length,
                  text: facts.userDraft
              ),
              let productEvidence = facts.productEvidence else {
            return nil
        }

        return OutlookSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            subjectFieldEvidence:
                productEvidence.subjectFieldEvidence,
            composerOwnershipProof:
                productEvidence.composerOwnershipProof,
            userDraft: facts.userDraft,
            priorMessageContextEvidence:
                productEvidence.priorMessageContextEvidence
        )
    }
}
