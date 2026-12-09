import SpellTypeSurfaceProductContracts

struct TeamsSurfaceProductContractBuilder {
    static func build(from facts: TeamsComposeFacts) -> TeamsSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID),
              TeamsComposeCurrentness.isRenderableAtDraftEnd(facts) else {
            return nil
        }

        let contextEvidence = productContextEvidence(
            from: facts.contextEvidence
        )
        return TeamsSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            compose: TeamsComposeSnapshot(
                draft: facts.draft,
                windowTitle: facts.windowTitle,
                quotedPrefixEvidence:
                    facts.quotedPrefixEvidence
            ),
            contextEvidence: contextEvidence
        )
    }

    private static func productContextEvidence(
        from evidence:
            SurfaceContextEvidence<[TeamsContextTextBlock]>
    ) -> SurfaceContextEvidence<
        [TeamsTranscriptMessageEvidence]
    > {
        switch evidence {
        case .notRead(let continuityProof):
            return .notRead(continuityProof: continuityProof)
        case .provenEmpty(let proof):
            return .provenEmpty(proof: proof)
        case .proven(let blocks, let proof):
            return .proven(
                blocks.map { productContextBlock(from: $0) },
                proof: proof
            )
        case .partial(let blocks, let proof, let omission):
            return .partial(
                blocks.map { productContextBlock(from: $0) },
                proof: proof,
                omission: omission
            )
        case .unavailable(let unavailability):
            return .unavailable(unavailability)
        }
    }

    private static func productContextBlock(
        from block: TeamsContextTextBlock
    ) -> TeamsTranscriptMessageEvidence {
        TeamsTranscriptMessageEvidence(
            kind: block.kind,
            rawAuthorFragments:
                block.rawAuthorFragments,
            rawContentFragments:
                block.rawContentFragments,
            proximityRank: block.proximityRank,
        )
    }
}
