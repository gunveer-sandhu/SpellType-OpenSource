import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum OutlookPipelineDiagnostics {
    static func productSurfaceHandoffFields(
        product: OutlookSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: OutlookSurfaceProductContract,
        productWriting: EmailProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func productFields(_ product: OutlookSurfaceProductContract) -> [String: String] {
        [
            "product.surfaceID": product.surfaceID,
            "product.revisionId": String(product.revisionId),
            "product.userDraftLength": String(product.userDraft.count),
            "product.subjectLength":
                String(
                    product
                        .subjectFieldEvidence.text.count
                ),
            "product.composerOwnershipProof":
                product
                    .composerOwnershipProof.rawValue,
            "product.priorMessageReadState":
                priorMessageReadState(
                    product
                        .priorMessageContextEvidence
                ),
        ]
    }

    private static func productWritingFields(_ contract: EmailProductWritingContract) -> [String: String] {
        [
            "productWriting.surfaceID": contract.surfaceID,
            "productWriting.revisionId": String(contract.revisionId),
            "productWriting.subjectLength": String(contract.subject.count),
            "productWriting.contextLength": String(contract.context.count),
            "productWriting.userContextLength": String(contract.userContext.count),
            "productWriting.userDraftLength": String(contract.userDraft.count),
        ]
    }

    private static func priorMessageReadState(
        _ evidence:
            SurfaceContextEvidence<[ContextTextBlock]>
    ) -> String {
        switch evidence {
        case .notRead:
            return "notRead"
        case .provenEmpty:
            return "provenEmpty"
        case .proven:
            return "proven"
        case .partial:
            return "partial"
        case .unavailable:
            return "unavailable"
        }
    }
}
