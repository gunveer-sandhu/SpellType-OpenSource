import SpellTypeSurfaceProductContracts

struct GmailSurfaceProductContractBuilder {
    static func build(from facts: GmailComposeFacts) -> GmailSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              GmailComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        return GmailSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            surroundingContextObservationRevision:
                facts.surroundingContextObservationRevision,
            subject: facts.subject,
            userDraft: facts.userDraft,
            priorMessageContextEvidence:
                facts.priorMessageContextEvidence,
            responseModeProof: facts.responseModeProof,
            composerPresentation: facts.composerPresentation,
            composerOwnershipProof:
                facts.composerOwnershipProof
        )
    }
}
