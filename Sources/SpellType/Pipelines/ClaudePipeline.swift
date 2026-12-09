import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

@MainActor
final class ClaudePipeline: WritingAutocompleteRuntimePipeline<ClaudeSurfaceProductContract> {
    init(
        productAdapter: ClaudeChatProductAdapter? = nil,
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        let productAdapter = productAdapter ??
            ClaudeChatProductAdapter(
                promptSerializationMeasurer: writingAdapter
            )
        super.init(
            autocomplete: autocomplete,
            appBundleId: ClaudeAppIdentity.bundleId,
            diagnosticNamespace: "claude",
            makeWritingContract: AgentChatPipelineSupport.makeWritingContract(
                appBundleId: ClaudeAppIdentity.bundleId,
                diagnosticNamespace: "claude",
                productWritingContract: { productAdapter.chatContract(from: $0) },
                writingAdapter: writingAdapter,
                contextDiagnosticKeyPrefix: "claude",
                contextDiagnostics: productAdapter.contextDiagnostics,
                contextRuntimeDiagnosticFields: {
                    productAdapter.contextRuntimeDiagnosticFields(from: $0)
                }
            )
        )
    }
}
