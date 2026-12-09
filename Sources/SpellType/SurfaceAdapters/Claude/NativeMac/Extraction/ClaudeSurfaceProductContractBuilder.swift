import SpellTypeSurfaceProductContracts

struct ClaudeSurfaceProductContractBuilder {
    static func build(from facts: ClaudeComposeFacts) -> ClaudeSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              ClaudeComposeCurrentness.isCollapsedComposerSelection(facts) else {
            return nil
        }

        return ClaudeSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            compose: ClaudeComposeSnapshot(draft: facts.draft),
            transcriptEvidence: facts.transcriptEvidence
        )
    }
}
