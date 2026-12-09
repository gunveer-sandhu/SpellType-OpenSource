import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

@MainActor
final class ChatGPTPipeline: WritingAutocompleteRuntimePipeline<ChatGPTSurfaceProductContract> {
    init(
        appBundleId: String = OpenAIDesktopAppIdentity.bundleId,
        diagnosticNamespace: String = "chatgpt.unifiedDesktop",
        productAdapter: ChatGPTChatProductAdapter? = nil,
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        let productAdapter = productAdapter ??
            ChatGPTChatProductAdapter(
                promptSerializationMeasurer: writingAdapter
            )
        super.init(
            autocomplete: autocomplete,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            makeWritingContract: AgentChatPipelineSupport.makeWritingContract(
                appBundleId: appBundleId,
                diagnosticNamespace: diagnosticNamespace,
                productWritingContract: { productAdapter.chatContract(from: $0) },
                writingAdapter: writingAdapter,
                contextDiagnosticKeyPrefix: "chatgpt",
                contextDiagnostics: productAdapter.contextDiagnostics,
                contextRuntimeDiagnosticFields: {
                    productAdapter.contextRuntimeDiagnosticFields(from: $0)
                }
            )
        )
    }
}
