import Foundation
import SpellTypeProductWritingContracts
@_spi(WritingAdapters) import SpellTypeWritingAutocompleteContracts

public struct ChatWritingAdapter:
    ChatPromptSerializationMeasuring,
    Equatable,
    Sendable
{
    public init() {}

    public func autocompleteContract(
        from contract: ChatProductWritingContract
    ) -> WritingAutocompleteContract {
        let promptPrefix = promptPrefix(
            contextTurns: contract.contextTurns,
            ongoingRoleBoundary:
                contract.ongoingRoleBoundary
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
                tailWindowPolicy:
                    contract.promptTailWindowPolicy.map {
                        WritingPromptTailWindowPolicy(
                            maximumPromptWordCount:
                                $0.maximumPromptWordCount,
                            headroomWordCount:
                                $0.headroomWordCount
                        )
                    }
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

    public func serializationMeasurement(
        contextTurns: [ChatProductContextTurn],
        ongoingRoleBoundary: ChatProductParticipantRole?,
        userContext: String
    ) -> ChatPromptSerializationMeasurement {
        let context = serializedContext(contextTurns)
        let prompt = promptPrefix(
            serializedContext: context,
            ongoingRoleBoundary: ongoingRoleBoundary
        ) + userContext
        return ChatPromptSerializationMeasurement(
            serializedContextCharacterCount: context.count,
            serializedContextWordCount: wordCount(in: context),
            serializedPromptCharacterCount: prompt.count,
            serializedPromptWordCount: wordCount(in: prompt)
        )
    }

    private func prompt(
        contextTurns: [ChatProductContextTurn],
        ongoingRoleBoundary: ChatProductParticipantRole?,
        userContext: String
    ) -> String {
        promptPrefix(
            contextTurns: contextTurns,
            ongoingRoleBoundary: ongoingRoleBoundary
        ) + userContext
    }

    private func promptPrefix(
        contextTurns: [ChatProductContextTurn],
        ongoingRoleBoundary: ChatProductParticipantRole?
    ) -> String {
        promptPrefix(
            serializedContext: serializedContext(contextTurns),
            ongoingRoleBoundary: ongoingRoleBoundary
        )
    }

    private func promptPrefix(
        serializedContext context: String,
        ongoingRoleBoundary: ChatProductParticipantRole?
    ) -> String {
        guard !context.isEmpty else { return "" }
        if let ongoingRoleBoundary {
            return "\(context)\n\n\(ongoingRoleBoundary.promptLabel): "
        }
        return "\(context)\n\n"
    }

    private func serializedContext(
        _ contextTurns: [ChatProductContextTurn]
    ) -> String {
        contextTurns.map { turn in
            guard let role = turn.role else {
                return turn.text
            }
            return "\(role.promptLabel): \(turn.text)"
        }
        .joined(separator: "\n")
    }

    private func wordCount(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}
