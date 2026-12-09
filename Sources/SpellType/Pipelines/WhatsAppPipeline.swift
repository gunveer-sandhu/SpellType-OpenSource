import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class WhatsAppPipeline: WritingAutocompleteRuntimePipeline<WhatsAppSurfaceProductContract> {
    init(
        productAdapter: WhatsAppChatProductAdapter = WhatsAppChatProductAdapter(),
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        super.init(
            autocomplete: autocomplete,
            appBundleId: WhatsAppAppIdentity.bundleId,
            diagnosticNamespace: "whatsapp",
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: WhatsAppAppIdentity.bundleId,
                eventNamespace: "whatsApp",
                makeProductWriting: { productAdapter.chatContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    WhatsAppPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                }
            )
        )
    }
}
