import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class OutlookPipeline: WritingAutocompleteRuntimePipeline<OutlookSurfaceProductContract> {
    init(
        productAdapter: OutlookEmailProductAdapter? = nil,
        writingAdapter: EmailWritingAdapter = EmailWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        let productAdapter =
            productAdapter ??
            OutlookEmailProductAdapter(
                promptSerializationMeasurer:
                    writingAdapter
            )
        super.init(
            autocomplete: autocomplete,
            appBundleId: OutlookAppIdentity.bundleId,
            diagnosticNamespace: "outlook",
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: OutlookAppIdentity.bundleId,
                eventNamespace: "outlook",
                makeProductWriting: { productAdapter.emailContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    OutlookPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                }
            )
        )
    }
}
