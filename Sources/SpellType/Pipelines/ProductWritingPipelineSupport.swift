import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeWritingAutocompleteContracts

enum ProductWritingPipelineSupport {
    static func makeWritingContract<Product: Equatable & Sendable, ProductWriting>(
        appBundleId: String?,
        eventNamespace: String,
        makeProductWriting: @escaping (Product) -> ProductWriting,
        makeWriting: @escaping (ProductWriting) -> WritingAutocompleteContract,
        productWritingHandoffFields: @escaping (Product, ProductWriting) -> [String: String],
        additionalWritingReadyFields: @escaping () -> [String: String] = { [:] }
    ) -> (SurfaceContracts<Product>, SuggestionInteraction?) -> WritingAutocompleteContract {
        { contracts, interaction in
            let productWriting = makeProductWriting(contracts.product)
            let writing = makeWriting(productWriting)
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(eventNamespace)Pipeline.productWritingReady",
                appBundleId: appBundleId,
                fields: productWritingHandoffFields(contracts.product, productWriting)
            )
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(eventNamespace)Pipeline.writingReady",
                appBundleId: appBundleId,
                fields: writingReadyFields(
                    writing: writing,
                    surface: contracts.suggestionSurface,
                    interaction: interaction,
                    additionalFields: additionalWritingReadyFields()
                )
            )
            return writing
        }
    }

    private static func writingReadyFields(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        interaction: SuggestionInteraction?,
        additionalFields: [String: String]
    ) -> [String: String] {
        RuntimePipelineDiagnostics.writingSurfaceHandoffFields(
            writing: writing,
            surface: surface
        )
        .merging([
            "hasInteraction": RuntimePipelineDiagnostics.bool(interaction != nil),
        ]) { existing, _ in existing }
        .merging(additionalFields) { existing, _ in existing }
    }
}
