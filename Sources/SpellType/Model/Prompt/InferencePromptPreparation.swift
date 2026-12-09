import Foundation
import MLXLMCommon

struct InferencePreparedPrompt: Sendable {
    let promptTokens: [Int]
    let encodedTokenCount: Int
    let healingDecodedPrefix: String?
    let healingVisiblePrefix: String?
    let healingRawPrefix: String?
    let tokenHealingMode: String
    let tokenHealingRolledBackTokens: Int
    let syntheticAnchorTokenCount: Int
    let capacityFacts: InferencePromptCapacityFacts?
}

struct InferencePromptPreparationFailure {
    let status: InferenceExecutionResult.Status
    let reason: String
    let capacityFacts: InferencePromptCapacityFacts?

    init(
        status: InferenceExecutionResult.Status,
        reason: String,
        capacityFacts: InferencePromptCapacityFacts? = nil
    ) {
        self.status = status
        self.reason = reason
        self.capacityFacts = capacityFacts
    }
}

enum InferencePromptPreparation {
    case success(InferencePreparedPrompt)
    case failure(InferencePromptPreparationFailure)
}

extension InferenceEngineWorker {
    func preparePrompt(
        text: String,
        modelContext: ModelContext,
        vocabularyIdentifier: String
    ) async -> InferencePromptPreparation {
        guard !Task.isCancelled else {
            return Self.cancelledPromptPreparation()
        }
        let tokens: [Int]
        switch await encodedTokens(
            for: text,
            modelContext: modelContext,
            vocabularyIdentifier:
                vocabularyIdentifier
        ) {
        case .tokens(let encoded):
            tokens = encoded
        case .cancelled:
            return Self.cancelledPromptPreparation()
        }
        guard !Task.isCancelled else {
            return Self.cancelledPromptPreparation()
        }

        guard !tokens.isEmpty else {
            return .failure(InferencePromptPreparationFailure(
                status: .skipped,
                reason: "emptyTokenizedPrompt"
            ))
        }

        var promptTokens = tokens
        var healingDecodedPrefix: String? = nil
        var healingVisiblePrefix: String? = nil
        var healingRawPrefix: String? = nil
        var tokenHealingMode = "none"
        var tokenHealingRolledBackTokens = 0
        var syntheticAnchorTokenCount = 0

        if let partialStartIndex = InferencePromptTextBoundary.trailingWordFragmentStart(in: text) {
            guard !Task.isCancelled else {
                return Self.cancelledPromptPreparation()
            }
            let prefixText = String(text[..<partialStartIndex])
            let prefixTokens: [Int]
            switch await encodedTokens(
                for: prefixText,
                modelContext: modelContext,
                vocabularyIdentifier:
                    vocabularyIdentifier
            ) {
            case .tokens(let encoded):
                prefixTokens = encoded
            case .cancelled:
                return Self.cancelledPromptPreparation()
            }
            guard !Task.isCancelled else {
                return Self.cancelledPromptPreparation()
            }
            let promptTokenCount = InferencePromptCache.commonPrefixLength(tokens, prefixTokens)

            let retainedTokens: [Int]
            let healingTokens: [Int]
            let healingMode: String
            let usesSyntheticAnchor: Bool
            if promptTokenCount > 0, promptTokenCount < tokens.count {
                retainedTokens = Array(tokens.prefix(promptTokenCount))
                healingTokens = Array(tokens.dropFirst(promptTokenCount))
                healingMode = healingTokens.count == 1 ? "single-token" : "multi-token"
                usesSyntheticAnchor = false
            } else if promptTokenCount == 0,
                      let beginningOfSequenceToken = modelContext.tokenizer.bosTokenId {
                // The shipped OLMo tokenizer has no post-processor, so raw text
                // encoding does not insert a BOS token. A first lexical fragment
                // can also merge with leading whitespace or punctuation, leaving
                // zero reusable raw-prefix tokens even when the fragment does not
                // begin at String.startIndex. Its configured BOS token is the
                // model-valid, non-visible anchor; the complete encoded text is
                // replayed under healing so stable leading text remains hidden.
                retainedTokens = [beginningOfSequenceToken]
                healingTokens = tokens
                healingMode = partialStartIndex == text.startIndex
                    ? "prompt-start-bos"
                    : "zero-prefix-bos"
                usesSyntheticAnchor = true
            } else {
                retainedTokens = []
                healingTokens = []
                healingMode = "none"
                usesSyntheticAnchor = false
            }

            var rawHealingTokens: [String] = []
            rawHealingTokens.reserveCapacity(healingTokens.count)
            for tokenID in healingTokens {
                guard !Task.isCancelled else {
                    return Self.cancelledPromptPreparation()
                }
                if let rawToken =
                    modelContext.tokenizer
                        .convertIdToToken(tokenID) {
                    rawHealingTokens.append(rawToken)
                }
            }
            let rawPrefix = rawHealingTokens.joined()
            guard !Task.isCancelled else {
                return Self.cancelledPromptPreparation()
            }
            let decodedPrefix = modelContext.tokenizer.decode(tokens: healingTokens)
            guard !Task.isCancelled else {
                return Self.cancelledPromptPreparation()
            }
            let visiblePrefix = String(text[partialStartIndex...])
            if !retainedTokens.isEmpty,
               !healingTokens.isEmpty,
               rawHealingTokens.count == healingTokens.count,
               !rawPrefix.isEmpty,
               !decodedPrefix.isEmpty {
                promptTokens = retainedTokens
                healingDecodedPrefix = decodedPrefix
                healingVisiblePrefix = visiblePrefix.isEmpty ? decodedPrefix : visiblePrefix
                healingRawPrefix = rawPrefix
                tokenHealingMode = healingMode
                tokenHealingRolledBackTokens = healingTokens.count
                syntheticAnchorTokenCount = usesSyntheticAnchor ? 1 : 0
            }
        }

        guard !promptTokens.isEmpty else {
            return .failure(InferencePromptPreparationFailure(
                status: .skipped,
                reason: "emptyPreparedPrompt"
            ))
        }
        guard !Task.isCancelled else {
            return Self.cancelledPromptPreparation()
        }

        return .success(InferencePreparedPrompt(
            promptTokens: promptTokens,
            encodedTokenCount: tokens.count,
            healingDecodedPrefix: healingDecodedPrefix,
            healingVisiblePrefix: healingVisiblePrefix,
            healingRawPrefix: healingRawPrefix,
            tokenHealingMode: tokenHealingMode,
            tokenHealingRolledBackTokens: tokenHealingRolledBackTokens,
            syntheticAnchorTokenCount: syntheticAnchorTokenCount,
            capacityFacts: nil
        ))
    }

    func preparePromptForExecution(
        text: String,
        requiredTextSuffix: String?,
        capacityFallbackText: String?,
        sampling: InferenceSamplingConfiguration,
        modelContext: ModelContext,
        runtimeLimits: ModelRuntimeLimits,
        vocabularyIdentifier: String
    ) async -> InferencePromptPreparation {
        guard !Task.isCancelled else {
            return Self.cancelledPromptPreparation()
        }
        var variants = [text]
        if let fallback = capacityFallbackText,
           !text.utf8.elementsEqual(fallback.utf8) {
            variants.append(fallback)
        }

        guard !Task.isCancelled else {
            return Self.cancelledPromptPreparation()
        }
        if let requiredTextSuffix,
           variants.contains(where: {
               !Self.hasExactUTF8Suffix(
                   $0,
                   suffix: requiredTextSuffix
               )
           }) {
            return .failure(
                InferencePromptPreparationFailure(
                    status: .failed,
                    reason:
                        "promptCapacityVariantSuffixMismatch"
                )
            )
        }

        var submittedPromptTokenCount: Int?
        var submittedPromptExceededByteCeiling =
            false
        var rejectedVariantCount = 0
        var tokenizedVariantCount = 0
        var preTokenizationRejectedVariantCount =
            0
        var smallestMeasuredModelPromptTokenCount:
            Int?
        var largestReservedGenerationTokenCount:
            Int?
        var lastFailure:
            InferencePromptPreparationFailure?

        for (index, variant) in variants.enumerated() {
            guard !Task.isCancelled else {
                return Self.cancelledPromptPreparation()
            }
            guard variant.utf8.count <=
                    runtimeLimits
                        .maximumPromptUTF8ByteCount
            else {
                if index == 0 {
                    submittedPromptExceededByteCeiling =
                        true
                }
                rejectedVariantCount += 1
                preTokenizationRejectedVariantCount +=
                    1
                continue
            }

            let prepared: InferencePreparedPrompt
            switch await preparePrompt(
                text: variant,
                modelContext: modelContext,
                vocabularyIdentifier:
                    vocabularyIdentifier
            ) {
            case .success(let value):
                prepared = value
            case .failure(let failure):
                if failure.status == .cancelled {
                    return .failure(failure)
                }
                lastFailure = failure
                rejectedVariantCount += 1
                continue
            }
            guard !Task.isCancelled else {
                return Self.cancelledPromptPreparation()
            }
            tokenizedVariantCount += 1
            if index == 0 {
                submittedPromptTokenCount =
                    prepared.encodedTokenCount
            }

            let generationBudget =
                InferenceGenerationBudget(
                    requestedVisibleTokenLimit:
                        sampling.maxGenerationTokens,
                    preparedPrompt: prepared
                )
            smallestMeasuredModelPromptTokenCount =
                min(
                    smallestMeasuredModelPromptTokenCount ??
                        prepared.promptTokens.count,
                    prepared.promptTokens.count
                )
            largestReservedGenerationTokenCount =
                max(
                    largestReservedGenerationTokenCount ??
                        generationBudget
                            .iteratorTokenLimit,
                    generationBudget
                        .iteratorTokenLimit
                )
            guard runtimeLimits.canFit(
                promptTokenCount:
                    prepared.promptTokens.count,
                reservedGenerationTokenCount:
                    generationBudget
                        .iteratorTokenLimit
            )
            else {
                rejectedVariantCount += 1
                continue
            }
            guard !Task.isCancelled else {
                return Self.cancelledPromptPreparation()
            }

            let capacityFacts =
                InferencePromptCapacityFacts.selected(
                    .init(
                        submittedPromptTokenCount:
                            submittedPromptTokenCount,
                        capacitySource: index == 0
                            ? .submittedPrompt
                            : .callerAuthorizedFallback,
                        selectedVariantTokenCount:
                            prepared.encodedTokenCount,
                        modelPromptTokenCount:
                            prepared.promptTokens.count,
                        reservedGenerationTokenCount:
                            generationBudget
                                .iteratorTokenLimit,
                        maximumContextTokenCount:
                            runtimeLimits
                                .maximumContextTokenCount,
                        rejectedLargerVariantCount:
                            rejectedVariantCount
                    )
                )
            return .success(
                InferencePreparedPrompt(
                    promptTokens:
                        prepared.promptTokens,
                    encodedTokenCount:
                        prepared.encodedTokenCount,
                    healingDecodedPrefix:
                        prepared.healingDecodedPrefix,
                    healingVisiblePrefix:
                        prepared.healingVisiblePrefix,
                    healingRawPrefix:
                        prepared.healingRawPrefix,
                    tokenHealingMode:
                        prepared.tokenHealingMode,
                    tokenHealingRolledBackTokens:
                        prepared
                            .tokenHealingRolledBackTokens,
                    syntheticAnchorTokenCount:
                        prepared
                            .syntheticAnchorTokenCount,
                    capacityFacts: capacityFacts
                )
            )
        }

        if let lastFailure,
           variants.count == 1 {
            return .failure(lastFailure)
        }
        guard !Task.isCancelled else {
            return Self.cancelledPromptPreparation()
        }
        return .failure(
            InferencePromptPreparationFailure(
                status: .skipped,
                reason:
                    "promptContextCapacityExceeded",
                capacityFacts:
                    .rejected(
                        .init(
                            submittedPromptTokenCount:
                                submittedPromptTokenCount,
                            submittedPromptExceededPreTokenizationByteCeiling:
                                submittedPromptExceededByteCeiling,
                            authorizedVariantCount:
                                variants.count,
                            tokenizedVariantCount:
                                tokenizedVariantCount,
                            preTokenizationRejectedVariantCount:
                                preTokenizationRejectedVariantCount,
                            smallestMeasuredModelPromptTokenCount:
                                smallestMeasuredModelPromptTokenCount,
                            largestReservedGenerationTokenCount:
                                largestReservedGenerationTokenCount,
                            maximumContextTokenCount:
                                runtimeLimits
                                    .maximumContextTokenCount
                        )
                    )
            )
        )
    }

    private static func hasExactUTF8Suffix(
        _ text: String,
        suffix: String
    ) -> Bool {
        let textUTF8 = text.utf8
        let suffixUTF8 = suffix.utf8
        guard suffixUTF8.count <= textUTF8.count else {
            return false
        }
        let suffixStart = textUTF8.index(
            textUTF8.endIndex,
            offsetBy: -suffixUTF8.count
        )
        return textUTF8[suffixStart...]
            .elementsEqual(suffixUTF8)
    }

    private func encodedTokens(
        for text: String,
        modelContext: ModelContext,
        vocabularyIdentifier: String
    ) async -> InferencePromptTokenizationResult {
        await promptTokenizationCoordinator
            .encodedTokens(
                for: text,
                vocabularyIdentifier:
                    vocabularyIdentifier,
                tokenizer:
                    modelContext.tokenizer
            )
    }

    private static func cancelledPromptPreparation()
        -> InferencePromptPreparation {
        .failure(InferencePromptPreparationFailure(
            status: .cancelled,
            reason: "promptPreparationCancelled"
        ))
    }
}

private enum InferencePromptTextBoundary {
    static func trailingWordFragmentStart(in text: String) -> String.Index? {
        guard let last = text.last, last.isLetter || last.isNumber else { return nil }

        var length = 0
        var containsLetter = false
        for character in text.reversed() {
            guard !Task.isCancelled else {
                return nil
            }
            guard isWordFragmentCharacter(character) else { break }
            if character.isLetter {
                containsLetter = true
            }
            length += 1
        }
        guard containsLetter else { return nil }
        let start = text.index(text.endIndex, offsetBy: -length)
        return start
    }

    private static func isWordFragmentCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "'" || character == "\u{2019}"
    }
}
