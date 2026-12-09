import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class TeamsPipeline: WritingAutocompleteRuntimePipeline<TeamsSurfaceProductContract> {
    init(
        productAdapter: TeamsChatProductAdapter = TeamsChatProductAdapter(),
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        super.init(
            autocomplete: autocomplete,
            appBundleId: TeamsAppIdentity.bundleId,
            diagnosticNamespace: "teams",
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: TeamsAppIdentity.bundleId,
                eventNamespace: "teams",
                makeProductWriting: { productAdapter.chatContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    TeamsPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                }
            )
        )
    }
}
