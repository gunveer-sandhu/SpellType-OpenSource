import SpellTypeSurfaceProductContracts

struct MessagesChatContextBuilder {
    private let contextResolver =
        ProductContextEvidenceResolver<MessagesTranscriptSnapshot>(
            scope: "messages"
        )

    func writingContext(for surface: MessagesSurfaceProductContract) -> ChatContextWindow {
        let resolution = contextResolver.resolve(
            surfaceID: surface.surfaceID,
            evidence: surface.transcriptEvidence
        )
        let snapshot = resolution.value
        let kind = MessagesChatProductSemantics.composeKind(
            for: surface,
            transcript: snapshot
        )
        let configuration = MessagesChatContextPolicy.configuration(
            for: kind
        )
        let parsedBlocks =
            MessagesChatProductSemantics.contextBlocks(from: snapshot)
        return ChatContextWindow.build(
            contextBlocks: MessagesChatContextPolicy.selectedContextBlocks(
                from: ChatContextBlockCleanup.cleanedContextTexts(
                    from: parsedBlocks ?? []
                ),
                transcriptProvenance:
                    MessagesChatProductSemantics
                        .transcriptProvenance(snapshot),
                for: kind,
                userDraft: surface.compose.draft
            ),
            userDraft: surface.compose.draft,
            configuration: configuration,
            ongoingRoleBoundary:
                MessagesChatContextPolicy.ongoingRoleBoundary,
            frameScopeID: resolution.frameScopeID
        )
    }
}
