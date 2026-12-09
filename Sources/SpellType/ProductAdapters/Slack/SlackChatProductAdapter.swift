import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct SlackChatProductAdapter {
    private let contextBuilder = SlackChatContextBuilder()

    public init() {}

    public func chatContract(
        from surface: SlackSurfaceProductContract
    ) -> ChatProductWritingContract {
        let contextBuild =
            contextBuilder.writingContext(for: surface)
        let writingContext = contextBuild.window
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
                contextBuild.ongoingRoleBoundary,
            userContext: writingContext.userContext,
            userDraft: surface.compose.draft
        )
    }
}
