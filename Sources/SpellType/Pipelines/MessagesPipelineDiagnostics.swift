import SpellTypeProductAdapters
import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum MessagesPipelineDiagnostics {
    static func productSurfaceHandoffFields(
        product: MessagesSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: MessagesSurfaceProductContract,
        productWriting: ChatProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func productFields(_ product: MessagesSurfaceProductContract) -> [String: String] {
        let transcript = product.transcriptEvidence.provenValue
        let rawBlocks = transcript?.blocks ?? []
        let kind = MessagesChatProductSemantics.composeKind(
            for: product,
            transcript: transcript
        )
        let provenance =
            MessagesChatProductSemantics
            .transcriptProvenance(transcript)
        return [
            "product.surfaceID": product.surfaceID,
            "product.revisionId": String(product.revisionId),
            "product.compose.kind": kindDescription(kind),
            "product.compose.draftLength": String(product.compose.draft.count),
            "product.transcript.provenance":
                provenanceDescription(provenance),
            "product.transcript.rawBlockCount":
                String(rawBlocks.count),
            "product.transcript.messageContainerCount": String(
                rawBlocks.filter {
                    $0.kind == .messageContainer
                }.count
            ),
            "product.hasReplyTranscriptEvidence":
                RuntimePipelineDiagnostics.bool(
                kind == .reply &&
                    provenance == .reply &&
                    !rawBlocks.isEmpty
            ),
        ]
        .merging(SurfaceContextEvidenceDiagnostics.fields(
            product.transcriptEvidence,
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
        _ kind: MessagesComposeProductKind
    ) -> String {
        switch kind {
        case .conversation:
            return "conversation"
        case .reply:
            return "reply"
        case .unknown:
            return "unknown"
        }
    }

    private static func provenanceDescription(
        _ provenance: MessagesTranscriptProductProvenance
    ) -> String {
        switch provenance {
        case .conversation:
            return "conversation"
        case .reply:
            return "reply"
        case .unknown:
            return "unknown"
        }
    }
}
