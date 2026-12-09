import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

struct SlackChatContextBuildResult {
    let window: ChatContextWindow
    let ongoingRoleBoundary:
        ChatProductParticipantRole
}

struct SlackChatContextBuilder {
    private let contextResolver =
        ProductContextEvidenceResolver<
            SlackContextObservationEvidence
        >(
            scope: "slack"
        )

    func writingContext(
        for surface: SlackSurfaceProductContract
    ) -> SlackChatContextBuildResult {
        let kind = SlackChatProductSemantics.composeKind(
            for: surface
        )
        let configuration =
            SlackChatContextPolicy.configuration(for: kind)
        let resolution = contextResolver.resolve(
            surfaceID: surface.surfaceID,
            evidence: surface.contextEvidence
        )
        let parsedBlocks =
            SlackChatProductSemantics.contextBlocks(
                from: resolution.value
            )
        let ongoingRoleBoundary =
            SlackChatProductSemantics
                .ongoingRoleBoundary(
                    from: resolution.value
                )
        let window = ChatContextWindow.build(
            contextBlocks: SlackChatContextPolicy.selectedContextBlocks(
                from: ChatContextBlockCleanup.cleanedContextTexts(
                    from: parsedBlocks ?? []
                ),
                for: kind,
                userDraft: surface.compose.draft
            ),
            userDraft: surface.compose.draft,
            configuration: configuration,
            ongoingRoleBoundary:
                ongoingRoleBoundary,
            frameScopeID: resolution.frameScopeID
        )
        return SlackChatContextBuildResult(
            window: window,
            ongoingRoleBoundary:
                ongoingRoleBoundary
        )
    }
}
