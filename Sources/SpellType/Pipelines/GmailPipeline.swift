import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class GmailPipeline: WritingAutocompleteRuntimePipeline<GmailSurfaceProductContract> {
    init(
        appBundleId: String,
        diagnosticNamespace: String,
        productAdapter: GmailEmailProductAdapter? = nil,
        writingAdapter: EmailWritingAdapter = EmailWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        let productAdapter = productAdapter ??
            GmailEmailProductAdapter(
                promptSerializationMeasurer: writingAdapter
            )
        super.init(
            autocomplete: autocomplete,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: appBundleId,
                eventNamespace: diagnosticNamespace,
                makeProductWriting: { productAdapter.emailContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    GmailPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                }
            )
        )
    }
}
