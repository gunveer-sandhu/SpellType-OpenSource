import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct WhatsAppChatProductAdapter {
    private let contextBuilder = WhatsAppChatContextBuilder()

    public init() {}

    public func chatContract(
        from surface: WhatsAppSurfaceProductContract
    ) -> ChatProductWritingContract {
        let writingContext = contextBuilder.writingContext(for: surface)
        return ChatProductWritingContract(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            contextTurns: writingContext.contextTurns,
            contextFrameID: writingContext.contextFrameID,
            promptTailWindowPolicy:
                writingContext.promptTailWindowPolicy,
            promptContextCharacterLimit: writingContext.promptContextCharacterLimit,
            promptContextLineLimit: writingContext.promptContextLineLimit,
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            ongoingRoleBoundary:
                WhatsAppChatContextPolicy.ongoingRoleBoundary,
            userContext: writingContext.userContext,
            userDraft: surface.compose.draft
        )
    }
}
