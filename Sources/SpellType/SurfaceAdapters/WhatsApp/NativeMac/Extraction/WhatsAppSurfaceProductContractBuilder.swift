import SpellTypeSurfaceProductContracts

struct WhatsAppSurfaceProductContractBuilder {
    static func build(from facts: WhatsAppComposeFacts) -> WhatsAppSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              WhatsAppComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        return WhatsAppSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            compose: WhatsAppComposeSnapshot(
                draft: facts.rawDraft,
                transcriptIdentityEvidence:
                    facts.transcriptIdentityEvidence
            ),
            contextEvidence: facts.contextEvidence.map { blocks in
                WhatsAppTranscriptSnapshot(
                    identityEvidence:
                        facts.transcriptIdentityEvidence,
                    bubbles: blocks.map { block in
                        WhatsAppBubbleEvidence(
                            rawText: block.rawText,
                            proximityRank: block.proximityRank
                        )
                    }
                )
            }
        )
    }
}
