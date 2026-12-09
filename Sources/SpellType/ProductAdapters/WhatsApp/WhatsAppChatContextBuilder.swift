import SpellTypeSurfaceProductContracts

struct WhatsAppChatContextBuilder {
    private let contextResolver =
        ProductContextEvidenceResolver<WhatsAppTranscriptSnapshot>(
            scope: "whatsapp"
        )

    func writingContext(for surface: WhatsAppSurfaceProductContract) -> ChatContextWindow {
        let resolution = contextResolver.resolve(
            surfaceID: surface.surfaceID,
            evidence: surface.contextEvidence
        )
        let kind = WhatsAppChatProductSemantics.composeKind(
            for: surface
        )
        let configuration =
            WhatsAppChatContextPolicy.configuration(for: kind)
        let parsedBlocks =
            WhatsAppChatProductSemantics.contextBlocks(
                from: resolution.value
            )
        return ChatContextWindow.build(
            contextBlocks: WhatsAppChatContextPolicy.selectedContextBlocks(
                from: ChatContextBlockCleanup.cleanedContextTexts(
                    from: parsedBlocks ?? []
                ),
                for: kind,
                userDraft: surface.compose.draft
            ),
            userDraft: surface.compose.draft,
            configuration: configuration,
            ongoingRoleBoundary:
                WhatsAppChatContextPolicy.ongoingRoleBoundary,
            frameScopeID: resolution.frameScopeID
        )
    }
}
