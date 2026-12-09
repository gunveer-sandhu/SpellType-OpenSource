import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class GoogleDocsPipeline: WritingAutocompleteRuntimePipeline<GoogleDocsSurfaceProductContract> {
    init(
        appBundleId: String,
        diagnosticNamespace: String,
        productAdapter: GoogleDocsPlainTextProductAdapter = GoogleDocsPlainTextProductAdapter(),
        writingAdapter: PlainTextWritingAdapter = PlainTextWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        super.init(
            autocomplete: autocomplete,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: appBundleId,
                eventNamespace: diagnosticNamespace,
                makeProductWriting: { productAdapter.plainTextContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    GoogleDocsPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                },
                additionalWritingReadyFields: {
                    PlainTextPipelineSupport.contextDiagnosticFields(
                        keyPrefix: "googleDocs",
                        diagnostics: productAdapter.contextDiagnostics
                    )
                }
            )
        )
    }
}
