import SpellTypeProductAdapters
import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum SlackPipelineDiagnostics {
    static func productFields(_ product: SlackSurfaceProductContract) -> [String: String] {
        let contextEvidence =
            product.contextEvidence.provenValue?
                .blocks ?? []
        let kind = SlackChatProductSemantics.composeKind(
            for: product
        )
        return [
            "surfaceID": product.surfaceID,
            "revisionId": String(product.revisionId),
            "kind": kindDescription(kind),
            "draftLength": String(product.compose.draft.count),
            "draft": RuntimePipelineDiagnostics.text(product.compose.draft),
            "contextBlockCount":
                String(contextEvidence.count),
            "contextRawFragmentCount": String(
                contextEvidence.reduce(0) {
                    $0 + $1.rawTextFragments.count
                }
            ),
        ]
        .merging(SurfaceContextEvidenceDiagnostics.fields(
            product.contextEvidence,
            prefix: "context"
        )) { existing, _ in existing }
    }

    static func productSurfaceHandoffFields(
        product: SlackSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        RuntimePipelineDiagnostics.prefixed(productFields(product), prefix: "product")
            .merging(
                RuntimePipelineDiagnostics.prefixed(
                    RuntimePipelineDiagnostics.surfaceFields(surface),
                    prefix: "surface"
                )
            ) { existing, _ in existing }
            .merging([
                "handoff.surfaceIDMatches": RuntimePipelineDiagnostics.bool(product.surfaceID == surface.surfaceID),
                "handoff.revisionIdMatches": RuntimePipelineDiagnostics.bool(product.revisionId == surface.revisionId),
            ]) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: SlackSurfaceProductContract,
        productWriting: ChatProductWritingContract
    ) -> [String: String] {
        RuntimePipelineDiagnostics.prefixed(productFields(product), prefix: "product")
            .merging(
                RuntimePipelineDiagnostics.prefixed(
                    productWritingFields(productWriting),
                    prefix: "productWriting"
                )
            ) { existing, _ in existing }
            .merging([
                "handoff.surfaceIDMatches": RuntimePipelineDiagnostics.bool(product.surfaceID == productWriting.surfaceID),
                "handoff.revisionIdMatches": RuntimePipelineDiagnostics.bool(product.revisionId == productWriting.revisionId),
            ]) { existing, _ in existing }
    }

    private static func productWritingFields(_ contract: ChatProductWritingContract) -> [String: String] {
        [
            "surfaceID": contract.surfaceID,
            "revisionId": String(contract.revisionId),
            "contextLength": String(contract.context.count),
            "contextTurnCount": String(contract.contextTurns.count),
            "contextSpeakerLabelCount": String(
                contract.contextTurns.filter { $0.speakerLabel != nil }.count
            ),
            "contextFrameID": contract.contextFrameID ?? "nil",
            "maximumPromptWordCount": optionalInt(
                contract.maximumPromptWordCount
            ),
            "promptContextCharacterLimit": optionalInt(contract.promptContextCharacterLimit),
            "promptContextLineLimit": optionalInt(contract.promptContextLineLimit),
            "userContextLength": String(contract.userContext.count),
            "userDraftLength": String(contract.userDraft.count),
            "context": RuntimePipelineDiagnostics.text(contract.context),
            "userContext": RuntimePipelineDiagnostics.text(contract.userContext),
            "userDraft": RuntimePipelineDiagnostics.text(contract.userDraft),
        ]
    }

    private static func optionalInt(_ value: Int?) -> String {
        value.map { String($0) } ?? "nil"
    }

    private static func kindDescription(
        _ kind: SlackComposeProductKind
    ) -> String {
        switch kind {
        case .channel:
            return "channel"
        case .directMessage:
            return "directMessage"
        case .groupDirectMessage:
            return "groupDirectMessage"
        case .threadReply:
            return "threadReply"
        case .messageEdit:
            return "messageEdit"
        case .newMessageModal:
            return "newMessageModal"
        case .unknown:
            return "unknown"
        }
    }
}
