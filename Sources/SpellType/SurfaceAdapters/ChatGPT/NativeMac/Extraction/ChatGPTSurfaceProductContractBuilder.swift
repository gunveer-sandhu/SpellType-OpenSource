import SpellTypeSurfaceProductContracts

struct ChatGPTSurfaceProductContractBuilder {
    static func build(from facts: ChatGPTComposeFacts) -> ChatGPTSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              ChatGPTComposeCurrentness.isCollapsedComposerSelection(facts) else {
            return nil
        }

        return ChatGPTSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            compose: ChatGPTComposeSnapshot(draft: facts.draft),
            transcriptEvidence: facts.transcriptEvidence
        )
    }
}
