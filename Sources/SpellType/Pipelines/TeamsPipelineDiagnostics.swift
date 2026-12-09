import SpellTypeProductAdapters
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts
import SpellTypeSuggestionHandoff

enum TeamsPipelineDiagnostics {
    static func productSurfaceHandoffFields(
        product: TeamsSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: TeamsSurfaceProductContract,
        productWriting: ChatProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func productFields(_ product: TeamsSurfaceProductContract) -> [String: String] {
        let transcriptEvidence =
            product.contextEvidence.provenValue ?? []
        let kind = TeamsChatProductSemantics.composeKind(
            for: product
        )
        return [
            "product.surfaceID": product.surfaceID,
            "product.revisionId": String(product.revisionId),
            "product.compose.kind": kindDescription(kind),
            "product.compose.draftLength": String(product.compose.draft.count),
            "product.compose.hasQuotedPrefixEvidence":
                RuntimePipelineDiagnostics.bool(
                    product.compose.quotedPrefixEvidence != nil
                ),
            "product.transcript.messageCount":
                String(transcriptEvidence.count),
            "product.transcript.authoredCount": String(
                transcriptEvidence.filter {
                    $0.kind == .authored
                }.count
            ),
            "product.transcript.hostControlCount": String(
                transcriptEvidence.filter {
                    $0.kind == .hostControl
                }.count
            ),
        ]
        .merging(SurfaceContextEvidenceDiagnostics.fields(
            product.contextEvidence,
            prefix: "product.context"
        )) { existing, _ in existing }
    }

    private static func productWritingFields(_ contract: ChatProductWritingContract) -> [String: String] {
        [
            "productWriting.surfaceID": contract.surfaceID,
            "productWriting.revisionId": String(contract.revisionId),
            "productWriting.contextLength": String(contract.context.count),
            "productWriting.contextTurnCount": String(
                contract.contextTurns.count
            ),
            "productWriting.contextSpeakerLabelCount": String(
                contract.contextTurns.filter { $0.speakerLabel != nil }.count
            ),
            "productWriting.contextFrameID": contract.contextFrameID ?? "nil",
            "productWriting.maximumPromptWordCount": optionalInt(
                contract.maximumPromptWordCount
            ),
            "productWriting.promptContextCharacterLimit": optionalInt(contract.promptContextCharacterLimit),
            "productWriting.promptContextLineLimit": optionalInt(contract.promptContextLineLimit),
            "productWriting.userContextLength": String(contract.userContext.count),
            "productWriting.userDraftLength": String(contract.userDraft.count),
            "productWriting.context": RuntimePipelineDiagnostics.text(contract.context),
            "productWriting.userContext": RuntimePipelineDiagnostics.text(contract.userContext),
            "productWriting.userDraft": RuntimePipelineDiagnostics.text(contract.userDraft),
        ]
    }

    private static func optionalInt(_ value: Int?) -> String {
        value.map { String($0) } ?? "nil"
    }

    private static func kindDescription(
        _ kind: TeamsComposeProductKind
    ) -> String {
        switch kind {
        case .directChat:
            return "directChat"
        case .groupChat:
            return "groupChat"
        case .channel:
            return "channel"
        case .quotedReply(let base):
            return "quotedReply:\(baseDescription(base))"
        case .unknown:
            return "unknown"
        }
    }

    private static func baseDescription(
        _ base: TeamsQuotedReplyBaseProductKind
    ) -> String {
        switch base {
        case .directChat:
            return "directChat"
        case .groupChat:
            return "groupChat"
        case .channel:
            return "channel"
        case .unknown:
            return "unknown"
        }
    }
}
