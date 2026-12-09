import SpellTypeSurfaceProductContracts

struct CodexSurfaceProductContractBuilder {
    static func build(from facts: CodexComposeFacts) -> CodexSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              CodexComposeCurrentness.isCollapsedComposerSelection(facts) else {
            return nil
        }

        return CodexSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            compose: CodexComposeSnapshot(
                draft: facts.draft,
                writingTarget: facts.writingTarget
            ),
            transcriptEvidence: facts.transcriptEvidence
        )
    }
}
