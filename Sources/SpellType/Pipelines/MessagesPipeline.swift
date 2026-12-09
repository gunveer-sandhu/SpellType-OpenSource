import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class MessagesPipeline: WritingAutocompleteRuntimePipeline<MessagesSurfaceProductContract> {
    init(
        productAdapter: MessagesChatProductAdapter = MessagesChatProductAdapter(),
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        super.init(
            autocomplete: autocomplete,
            appBundleId: MessagesAppIdentity.bundleId,
            diagnosticNamespace: "messages",
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: MessagesAppIdentity.bundleId,
                eventNamespace: "messages",
                makeProductWriting: { productAdapter.chatContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    MessagesPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                }
            )
        )
    }
}
