import SpellTypeProductAdapters
import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum WhatsAppPipelineDiagnostics {
    static func productSurfaceHandoffFields(
        product: WhatsAppSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: WhatsAppSurfaceProductContract,
        productWriting: ChatProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func productFields(_ product: WhatsAppSurfaceProductContract) -> [String: String] {
        let transcript = product.contextEvidence.provenValue
        let kind = WhatsAppChatProductSemantics.composeKind(
            for: product
        )
        return [
            "product.surfaceID": product.surfaceID,
            "product.revisionId": String(product.revisionId),
            "product.compose.kind": kindDescription(kind),
            "product.compose.transcriptIdentityLength": String(
                product.compose.transcriptIdentityEvidence
                    .rawDescription.count
            ),
            "product.compose.draftLength": String(product.compose.draft.count),
            "product.transcript.rawBubbleCount": String(
                transcript?.bubbles.count ?? 0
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
        _ kind: WhatsAppComposeProductKind
    ) -> String {
        switch kind {
        case .directChat:
            return "directChat"
        case .groupChat:
            return "groupChat"
        case .unknown:
            return "unknown"
        }
    }
}
