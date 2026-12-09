import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

enum GoogleDocsPipelineDiagnostics {
    static func productSurfaceHandoffFields(
        product: GoogleDocsSurfaceProductContract,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields(
        product: GoogleDocsSurfaceProductContract,
        productWriting: PlainTextProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func productFields(_ product: GoogleDocsSurfaceProductContract) -> [String: String] {
        [
            "product.surfaceID": product.surfaceID,
            "product.revisionId": String(product.revisionId),
            "product.browserKind": product.browserKind.rawValue,
            "product.pageURLLength": String(product.pageURL.count),
            "product.userDraftLength": String(product.userDraft.count),
            "product.draftSource": product.draftSource.rawValue,
        ]
    }

    private static func productWritingFields(_ contract: PlainTextProductWritingContract) -> [String: String] {
        [
            "productWriting.surfaceID": contract.surfaceID,
            "productWriting.revisionId": String(contract.revisionId),
            "productWriting.contextLength": String(contract.context.count),
            "productWriting.contextFrameID": contract.contextFrameID ?? "nil",
            "productWriting.userContextLength": String(contract.userContext.count),
            "productWriting.userDraftLength": String(contract.userDraft.count),
        ]
    }
}
