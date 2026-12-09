import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class SlackPipeline: WritingAutocompleteRuntimePipeline<SlackSurfaceProductContract> {
    init(
        productAdapter: SlackChatProductAdapter = SlackChatProductAdapter(),
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        super.init(
            autocomplete: autocomplete,
            appBundleId: SlackAppIdentity.bundleId,
            diagnosticNamespace: "slack",
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: SlackAppIdentity.bundleId,
                eventNamespace: "slack",
                makeProductWriting: { productAdapter.chatContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    SlackPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                }
            )
        )
    }
}
