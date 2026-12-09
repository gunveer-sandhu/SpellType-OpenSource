import SpellTypeProductWritingContracts
@_spi(WritingAdapters) import SpellTypeWritingAutocompleteContracts

public struct PlainTextWritingAdapter: Equatable {
    public init() {}

    public func autocompleteContract(
        from contract: PlainTextProductWritingContract
    ) -> WritingAutocompleteContract {
        let promptPrefix = promptPrefix(
            context: contract.context,
            contextBoundary:
                contract.contextBoundary
        )
        return WritingAutocompleteContract(
            surfaceID: contract.surfaceID,
            revisionId: contract.revisionId,
            surroundingContextObservationRevision:
                contract.surroundingContextObservationRevision,
            promptPrefix: promptPrefix,
            promptContextFrameID: contract.contextFrameID,
            promptCapacityFallback:
                capacityFallback(
                    for: contract
                        .capacityFallbackPolicy
                ),
            promptProjectionConstraints: WritingPromptProjectionConstraints(
                maximumPromptWordCount: contract.maximumPromptWordCount,
                invalidatesOnNewline:
                    contract.invalidatesPromptProjectionOnNewline
            ),
            promptUserDraft: contract.userContext,
            userDraft: contract.userDraft
        )
    }

    private func capacityFallback(
        for policy: ProductPromptCapacityFallbackPolicy
    ) -> WritingPromptCapacityFallback?
    {
        switch policy {
        case .preserveContextOrSkip:
            return nil
        case .nonemptyUserContextOnly:
            return WritingPromptCapacityFallback(
                serializedPromptPrefix: "",
                requiresNonemptyPromptUserDraft: true
            )
        }
    }

    private func promptPrefix(
        context: String,
        contextBoundary: String
    ) -> String {
        guard !context.isEmpty else { return "" }
        return context + contextBoundary
    }
}
