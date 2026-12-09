import Foundation
import SpellTypeSurfaceProductContracts

struct MessagesSurfaceProductContractBuilder {
    static func build(from facts: MessagesComposeFacts) -> MessagesSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              MessagesComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        let transcriptEvidence = facts.transcriptEvidence.map { context in
            MessagesTranscriptSnapshot(
                containerDescription: context.description,
                blocks: context.blocks.map { block in
                    MessagesTranscriptBlockEvidence(
                        kind: block.kind,
                        rawDescription: block.rawDescription,
                        proximityRank: block.proximityRank
                    )
                }
            )
        }

        return MessagesSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            compose: MessagesComposeSnapshot(
                draft: facts.rawDraft,
                placeholder: facts.placeholder
            ),
            transcriptEvidence: transcriptEvidence
        )
    }
}
