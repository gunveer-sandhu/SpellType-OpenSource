import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct TeamsChatProductAdapter {
    private let contextBuilder = TeamsChatContextBuilder()

    public init() {}

    public func chatContract(
        from surface: TeamsSurfaceProductContract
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
                TeamsChatContextPolicy.ongoingRoleBoundary,
            userContext: writingContext.userContext,
            userDraft: surface.compose.draft
        )
    }
}
