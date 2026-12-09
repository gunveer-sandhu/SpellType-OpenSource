import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters

@MainActor
final class NotesPipeline: WritingAutocompleteRuntimePipeline<NotesSurfaceProductContract> {
    init(
        productAdapter: NotesPlainTextProductAdapter = NotesPlainTextProductAdapter(),
        writingAdapter: PlainTextWritingAdapter = PlainTextWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        super.init(
            autocomplete: autocomplete,
            appBundleId: NotesAppIdentity.bundleId,
            diagnosticNamespace: "notes",
            makeWritingContract: ProductWritingPipelineSupport.makeWritingContract(
                appBundleId: NotesAppIdentity.bundleId,
                eventNamespace: "notes",
                makeProductWriting: { productAdapter.plainTextContract(from: $0) },
                makeWriting: { writingAdapter.autocompleteContract(from: $0) },
                productWritingHandoffFields: { product, productWriting in
                    NotesPipelineDiagnostics.productWritingHandoffFields(
                        product: product,
                        productWriting: productWriting
                    )
                },
                additionalWritingReadyFields: {
                    PlainTextPipelineSupport.contextDiagnosticFields(
                        keyPrefix: "notes",
                        diagnostics: productAdapter.contextDiagnostics
                    )
                }
            )
        )
    }
}
