import SpellTypeProductWritingContracts
import SpellTypeProductAdapters
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

enum AgentChatPipelineSupport {
    static func makeWritingContract<Product: AgentChatSurfaceProduct>(
        appBundleId: String?,
        diagnosticNamespace: String,
        productWritingContract: @escaping (Product) -> ChatProductWritingContract,
        writingAdapter: ChatWritingAdapter,
        contextDiagnosticKeyPrefix: String,
        contextDiagnostics: AgentChatContextPolicyDiagnostics,
        contextRuntimeDiagnosticFields: @escaping (Product) -> [String: String] = { _ in [:] }
    ) -> (SurfaceContracts<Product>, SuggestionInteraction?) -> WritingAutocompleteContract {
        { contracts, interaction in
            let productWriting = productWritingContract(contracts.product)
            let writing = writingAdapter.autocompleteContract(from: productWriting)
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(diagnosticNamespace)Pipeline.productWritingReady",
                appBundleId: appBundleId,
                fields: productWritingHandoffFields(
                    product: contracts.product,
                    productWriting: productWriting
                )
            )
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(diagnosticNamespace)Pipeline.writingReady",
                appBundleId: appBundleId,
                fields: writingReadyFields(
                    writing: writing,
                    surface: contracts.suggestionSurface,
                    interaction: interaction,
                    contextDiagnosticFields: contextDiagnosticFields(
                        keyPrefix: contextDiagnosticKeyPrefix,
                        diagnostics: contextDiagnostics
                    )
                    .merging(contextRuntimeDiagnosticFields(contracts.product)) { existing, _ in existing }
                )
            )
            return writing
        }
    }

    static func productSurfaceHandoffFields<Product: AgentChatSurfaceProduct>(
        product: Product,
        surface: SuggestionSurfaceState
    ) -> [String: String] {
        productFields(product)
            .merging(RuntimePipelineDiagnostics.surfaceFields(surface)) { existing, _ in existing }
    }

    static func productWritingHandoffFields<Product: AgentChatSurfaceProduct>(
        product: Product,
        productWriting: ChatProductWritingContract
    ) -> [String: String] {
        productFields(product)
            .merging(productWritingFields(productWriting)) { existing, _ in existing }
    }

    private static func writingReadyFields(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        interaction: SuggestionInteraction?,
        contextDiagnosticFields: [String: String]
    ) -> [String: String] {
        RuntimePipelineDiagnostics.writingSurfaceHandoffFields(
            writing: writing,
            surface: surface
        )
        .merging([
            "hasInteraction": RuntimePipelineDiagnostics.bool(interaction != nil),
        ]) { existing, _ in existing }
        .merging(contextDiagnosticFields) { existing, _ in existing }
    }

    private static func contextDiagnosticFields(
        keyPrefix: String,
        diagnostics: AgentChatContextPolicyDiagnostics
    ) -> [String: String] {
        [
            "\(keyPrefix)ContextPolicy": diagnostics.contextPolicy,
            "\(keyPrefix)ContextProjectionStrategy":
                diagnostics.projectionStrategy,
            "\(keyPrefix)ContextWordBudget":
                String(diagnostics.contextWordBudget),
            "\(keyPrefix)ContextPromptWordCeiling": String(diagnostics.promptWordCeiling),
            "\(keyPrefix)ContextPromptTailWindowHeadroomWords": String(
                diagnostics.promptTailWindowHeadroomWordCount
            ),
            "\(keyPrefix)ContextPromptCharacterLimit": String(diagnostics.maxPromptContextCharacters),
            "\(keyPrefix)ContextPromptLineLimit": String(diagnostics.maxPromptContextLines),
            "\(keyPrefix)EarlierUserMaxWords": String(diagnostics.maxEarlierUserWords),
            "\(keyPrefix)EarlierAgentMaxWords": String(diagnostics.maxEarlierAgentWords),
            "\(keyPrefix)LastUserMaxWords": String(diagnostics.maxLastUserWords),
            "\(keyPrefix)LastAgentMaxWords": String(diagnostics.maxLastAgentWords),
        ]
    }

    private static func productFields(_ product: AgentChatSurfaceProduct) -> [String: String] {
        let observation =
            product.agentChatContextObservation
        let recent = observation.completedExchanges.last
        let earlier =
            observation.completedExchanges.count == 2
                ? observation.completedExchanges.first
                : nil
        return [
            "product.surfaceID": product.agentChatSurfaceID,
            "product.revisionId": String(product.agentChatRevisionId),
            "product.composeDraftLength": String(product.agentChatDraft.count),
            "product.hasEarlierUserMessage": RuntimePipelineDiagnostics.bool(
                earlier != nil
            ),
            "product.earlierUserMessageLength": String(
                earlier?.userMessage.count ?? 0
            ),
            "product.hasEarlierAgentMessage": RuntimePipelineDiagnostics.bool(
                earlier != nil
            ),
            "product.earlierAgentMessageLength": String(
                assistantMessageLength(
                    in: earlier
                )
            ),
            "product.hasLastUserMessage": RuntimePipelineDiagnostics.bool(
                recent != nil
            ),
            "product.lastUserMessageLength": String(
                recent?.userMessage.count ?? 0
            ),
            "product.hasLastAgentMessage": RuntimePipelineDiagnostics.bool(
                recent != nil
            ),
            "product.lastAgentMessageLength": String(
                assistantMessageLength(
                    in: recent
                )
            ),
        ]
    }

    private static func assistantMessageLength(
        in exchange: AgentChatSurfaceExchange?
    ) -> Int {
        exchange?.assistantMessageFragments.reduce(0) {
            $0 + $1.count
        } ?? 0
    }

    private static func productWritingFields(_ contract: ChatProductWritingContract) -> [String: String] {
        [
            "productWriting.surfaceID": contract.surfaceID,
            "productWriting.revisionId": String(contract.revisionId),
            "productWriting.contextLength": String(contract.context.count),
            "productWriting.contextFrameID": contract.contextFrameID ?? "nil",
            "productWriting.maximumPromptWordCount": optionalInt(
                contract.maximumPromptWordCount
            ),
            "productWriting.promptTailWindowHeadroomWordCount": optionalInt(
                contract.promptTailWindowPolicy?.headroomWordCount
            ),
            "productWriting.promptContextCharacterLimit": optionalInt(contract.promptContextCharacterLimit),
            "productWriting.promptContextLineLimit": optionalInt(contract.promptContextLineLimit),
            "productWriting.userContextLength": String(contract.userContext.count),
            "productWriting.userDraftLength": String(contract.userDraft.count),
        ]
    }

    private static func optionalInt(_ value: Int?) -> String {
        value.map { String($0) } ?? "nil"
    }
}
