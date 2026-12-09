import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum NotesPipelineDiagnostics {
    static func productSurfaceHandoffFields(
        product: NotesSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: NotesSurfaceProductContract,
        productWriting: PlainTextProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func productFields(_ product: NotesSurfaceProductContract) -> [String: String] {
        [
            "product.surfaceID": product.surfaceID,
            "product.revisionId": String(product.revisionId),
            "product.userDraftLength": String(product.userDraft.count),
        ]
    }

    private static func productWritingFields(_ contract: PlainTextProductWritingContract) -> [String: String] {
        [
            "productWriting.surfaceID": contract.surfaceID,
            "productWriting.revisionId": String(contract.revisionId),
            "productWriting.contextLength": String(contract.context.count),
            "productWriting.contextBoundaryLength":
                String(contract.contextBoundary.count),
            "productWriting.contextFrameID": contract.contextFrameID ?? "nil",
            "productWriting.userContextLength": String(contract.userContext.count),
            "productWriting.userDraftLength": String(contract.userDraft.count),
        ]
    }
}
