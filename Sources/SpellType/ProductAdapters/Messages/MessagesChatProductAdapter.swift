import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct MessagesChatProductAdapter {
    private let contextBuilder = MessagesChatContextBuilder()

    public init() {}

    public func chatContract(
        from surface: MessagesSurfaceProductContract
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
                MessagesChatContextPolicy.ongoingRoleBoundary,
            userContext: writingContext.userContext,
            userDraft: surface.compose.draft
        )
    }
}
