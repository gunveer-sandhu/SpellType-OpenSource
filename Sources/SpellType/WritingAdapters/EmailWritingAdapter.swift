import Foundation
import SpellTypeProductWritingContracts
@_spi(WritingAdapters) import SpellTypeWritingAutocompleteContracts

public struct EmailWritingAdapter:
    EmailPromptSerializationMeasuring,
    Equatable,
    Sendable
{
    public init() {}

    public func autocompleteContract(
        from contract: EmailProductWritingContract
    ) -> WritingAutocompleteContract {
        let promptPrefix = promptPrefix(
            writingContext: contract.writingContext,
            contextMessage: contract.contextMessage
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
            promptProjectionConstraints:
                WritingPromptProjectionConstraints(
                    maximumPromptWordCount:
                        contract.maximumPromptWordCount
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
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?,
        userContext: String
    ) -> EmailPromptSerializationMeasurement {
        EmailPromptSerializationMeasurement(
            serializedPromptWordCount: prompt(
                writingContext: writingContext,
                contextMessage: contextMessage,
                userContext: userContext
            )
            .split(whereSeparator: \.isWhitespace)
            .count
        )
    }

    private func prompt(
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?,
        userContext: String
    ) -> String {
        promptPrefix(
            writingContext: writingContext,
            contextMessage: contextMessage
        ) + userContext
    }

    private func promptPrefix(
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?
    ) -> String {
        switch writingContext {
        case .none:
            return ""

        case .newMessage(let subject):
            guard !subject.isEmpty else {
                return ""
            }
            return [
                "Subject: \(subject)",
                "Message:\n",
            ].joined(separator: "\n\n")

        case .response(let subject):
            var promptBlocks: [String] = []
            if !subject.isEmpty {
                promptBlocks.append(
                    "Subject: \(subject)"
                )
            }
            if let serializedContext =
                serializedContextMessage(
                    contextMessage
                ) {
                promptBlocks.append(serializedContext)
            }
            promptBlocks.append(
                "Response:\n"
            )
            return promptBlocks.joined(
                separator: "\n\n"
            )

        case .reply(let subject):
            var promptBlocks: [String] = []
            if !subject.isEmpty {
                promptBlocks.append("Subject: \(subject)")
            }
            if let serializedContext = serializedContextMessage(
                contextMessage
            ) {
                promptBlocks.append(serializedContext)
            }
            promptBlocks.append("Reply:\n")
            return promptBlocks.joined(separator: "\n\n")

        case .forward(let subject):
            var promptBlocks: [String] = []
            if !subject.isEmpty {
                promptBlocks.append("Subject: \(subject)")
            }
            if let serializedContext = serializedContextMessage(
                contextMessage
            ) {
                promptBlocks.append(serializedContext)
            }
            promptBlocks.append("Forward:\n")
            return promptBlocks.joined(separator: "\n\n")
        }
    }

    private func serializedContextMessage(
        _ contextMessage: EmailProductContextMessage?
    ) -> String? {
        guard let contextMessage,
              !contextMessage.body.isEmpty else {
            return nil
        }

        var lines: [String] = []
        if let senderLabel =
            contextMessage.senderLabel {
            if !senderLabel.isEmpty {
                lines.append("From: \(senderLabel)")
            }
        }
        lines.append(
            "Message:\n\(contextMessage.body)"
        )
        return lines.joined(separator: "\n")
    }
}
