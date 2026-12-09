import Foundation
import SpellTypeSurfaceProductContracts

struct TeamsChatContextBuilder {
    private let contextResolver =
        ProductContextEvidenceResolver<
            [TeamsTranscriptMessageEvidence]
        >(
            scope: "teams"
    )

    func writingContext(for surface: TeamsSurfaceProductContract) -> ChatContextWindow {
        let kind = TeamsChatProductSemantics.composeKind(
            for: surface
        )
        let configuration =
            TeamsChatContextPolicy.configuration(for: kind)
        let resolution = contextResolver.resolve(
            surfaceID: surface.surfaceID,
            evidence: surface.contextEvidence
        )
        let parsedBlocks =
            TeamsChatProductSemantics.contextBlocks(
                from: resolution.value
            )
        return ChatContextWindow.build(
            contextBlocks: TeamsChatContextPolicy.selectedContextBlocks(
                from: ChatContextBlockCleanup.cleanedContextTexts(
                    from: parsedBlocks ?? []
                ),
                quotedReplyContext:
                    TeamsChatProductSemantics
                    .quotedReplyContextBlock(for: surface)
                    .flatMap(
                    ChatContextBlockCleanup.cleanedContextText
                ),
                for: kind,
                userDraft: surface.compose.draft
            ),
            userDraft: surface.compose.draft,
            configuration: configuration,
            ongoingRoleBoundary:
                TeamsChatContextPolicy.ongoingRoleBoundary,
            frameScopeID: resolution.frameScopeID
        )
    }
}
