import SpellTypeAutoComplete
import SpellTypeProductAdapters
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

@MainActor
final class CodexPipeline: WritingAutocompleteRuntimePipeline<CodexSurfaceProductContract> {
    private let productAdapter: CodexChatProductAdapter

    init(
        productAdapter: CodexChatProductAdapter? = nil,
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        autocomplete: AutocompletePipeline
    ) {
        let resolvedProductAdapter = productAdapter ??
            CodexChatProductAdapter(
                promptSerializationMeasurer: writingAdapter
            )
        self.productAdapter = resolvedProductAdapter
        super.init(
            autocomplete: autocomplete,
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            diagnosticNamespace: "codex",
            makeWritingContract: AgentChatPipelineSupport.makeWritingContract(
                appBundleId: OpenAIDesktopAppIdentity.bundleId,
                diagnosticNamespace: "codex",
                productWritingContract: {
                    resolvedProductAdapter.chatContract(from: $0)
                },
                writingAdapter: writingAdapter,
                contextDiagnosticKeyPrefix: "codex",
                contextDiagnostics: resolvedProductAdapter.contextDiagnostics,
                contextRuntimeDiagnosticFields: {
                    resolvedProductAdapter.contextRuntimeDiagnosticFields(
                        from: $0
                    )
                }
            )
        )
    }

    override func update(
        _ contracts: SurfaceContracts<CodexSurfaceProductContract>,
        interaction: SuggestionInteraction?,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult {
        let availability =
            productAdapter.autocompleteContractAvailability(
                from: contracts.product
            )
        guard case .transcriptUnavailable = availability else {
            return await super.update(
                contracts,
                interaction: interaction,
                commitFence: commitFence,
                shouldApply: shouldApply
            )
        }
        let reason =
            "codexTaskComposerTranscriptContextUnavailable"
        record(
            "productWritingUnavailable",
            fields: RuntimePipelineDiagnostics.surfaceFields(
                contracts.suggestionSurface
            )
            .merging(
                productAdapter.contextRuntimeDiagnosticFields(
                    from: contracts.product
                )
            ) { surface, _ in surface }
            .merging([
                "reason": reason,
                "contextUnavailableReason":
                    availability.diagnosticReason ?? "unknown",
                "hasInteraction": RuntimePipelineDiagnostics.bool(
                    interaction != nil
                ),
            ]) { existing, _ in existing }
        )
        return await handleProductWritingContractUnavailable(
            surfaceID: contracts.suggestionSurface.surfaceID,
            reason: reason,
            commitFence: commitFence,
            shouldApply: shouldApply
        )
    }
}
