import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum GmailPipelineDiagnostics {
    static func productSurfaceHandoffFields(
        product: GmailSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: GmailSurfaceProductContract,
        productWriting: EmailProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func productFields(_ product: GmailSurfaceProductContract) -> [String: String] {
        [
            "product.surfaceID": product.surfaceID,
            "product.revisionId": String(product.revisionId),
            "product.composerPresentation": product.composerPresentation.rawValue,
            "product.composerOwnershipProof":
                product.composerOwnershipProof.rawValue,
            "product.subjectLength": String(product.subject.count),
            "product.userDraftLength": String(product.userDraft.count),
            "product.priorMessageContextReadState":
                contextReadState(
                    product.priorMessageContextEvidence.readState
                ),
            "product.priorMessageEvidenceCount": String(
                product.priorMessageContextEvidence
                    .provenValue?.count ?? 0
            ),
            "product.rawPriorMessageEvidenceLength": String(
                product.priorMessageContextEvidence
                    .provenValue?
                    .reduce(0) {
                        $0 + $1.text.count
                    } ?? 0
            ),
            "product.responseModeProof":
                product.responseModeProof.rawValue,
        ]
    }

    private static func productWritingFields(_ contract: EmailProductWritingContract) -> [String: String] {
        [
            "productWriting.surfaceID": contract.surfaceID,
            "productWriting.revisionId": String(contract.revisionId),
            "productWriting.contextKind": contextKind(contract.writingContext),
            "productWriting.subjectLength": String(contract.subject.count),
            "productWriting.contextLength": String(contract.context.count),
            "productWriting.contextSenderLabelLength": String(
                contract.contextMessage?.senderLabel?.count ?? 0
            ),
            "productWriting.contextFrameID":
                contract.contextFrameID ?? "nil",
            "productWriting.maximumPromptWordCount":
                contract.maximumPromptWordCount.map(String.init) ?? "nil",
            "productWriting.userContextLength": String(contract.userContext.count),
            "productWriting.userDraftLength": String(contract.userDraft.count),
        ]
    }

    private static func contextKind(
        _ context: EmailProductWritingContext
    ) -> String {
        switch context {
        case .none:
            return "none"
        case .newMessage:
            return "newMessage"
        case .response:
            return "response"
        case .reply:
            return "reply"
        case .forward:
            return "forward"
        }
    }

    private static func contextReadState(
        _ state: SurfaceContextReadState
    ) -> String {
        switch state {
        case .notRead:
            return "notRead"
        case .provenEmpty:
            return "provenEmpty"
        case .proven:
            return "proven"
        case .partial:
            return "partial"
        case .unavailable(let unavailability):
            switch unavailability.reason {
            case .sourceMissing:
                return "unavailable.sourceMissing"
            case .readFailed:
                return "unavailable.readFailed"
            case .unsupportedStructure:
                return "unavailable.unsupportedStructure"
            }
        }
    }
}
