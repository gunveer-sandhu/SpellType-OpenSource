import SpellTypeSurfaceProductContracts

struct SlackSurfaceProductContractBuilder {
    static func build(from facts: SlackComposeFacts) -> SlackSurfaceProductContract? {
        guard let surfaceID = SurfaceAdapterSurfaceID.normalized(facts.surfaceID) else { return nil }

        let draft = SlackComposeCurrentness
            .normalizedNativeDraft(facts.rawDraft)
        guard SlackComposeCurrentness.isCollapsedAtDraftEnd(
            facts.selectedRange,
            rawDraft: facts.rawDraft,
            normalizedDraft: draft
        ) else {
            return nil
        }

        return SlackSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: facts.revisionId,
            compose: ComposeSnapshot(
                draft: draft,
                hostEvidence: SlackComposeHostEvidence(
                    description: facts.description,
                    windowTitle: facts.windowTitle
                )
            ),
            contextEvidence: facts.contextEvidence.map(
                productContextObservation
            )
        )
    }

    private static func productContextObservation(
        from observation: SlackContextObservation
    ) -> SlackContextObservationEvidence {
        SlackContextObservationEvidence(
            blocks: observation.blocks.map { block in
                SlackContextBlockEvidence(
                    rawTextFragments:
                        block.rawTextFragments,
                    authorEvidence:
                        block.authorEvidence,
                    proximityRank:
                        block.proximityRank
                )
            },
            currentUserIdentity:
                observation.currentUserIdentity
        )
    }
}
