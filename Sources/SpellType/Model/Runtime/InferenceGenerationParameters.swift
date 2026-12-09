import MLX
import MLXLMCommon

/// Separates the caller's visible continuation budget from bounded hidden
/// token-healing replay. Non-healed requests retain the caller's exact limit.
struct InferenceGenerationBudget: Sendable, Equatable {
    let visibleTokenLimit: Int
    let replayHeadroomTokenLimit: Int
    let iteratorTokenLimit: Int

    init(
        requestedVisibleTokenLimit: Int,
        preparedPrompt: InferencePreparedPrompt
    ) {
        let visibleTokenLimit = max(1, requestedVisibleTokenLimit)
        let replayHeadroomTokenLimit: Int
        if let rawPrefix = preparedPrompt.healingRawPrefix, !rawPrefix.isEmpty {
            // Every compatible pure-replay token covers at least one raw BPE
            // character. The exact raw-prefix length is therefore the finite
            // upper bound required to prove replay completion. ModelRuntime's
            // positional-capacity gate rejects a prompt when this proof plus
            // visible generation cannot fit; it never runs a partial replay
            // behind an arbitrary latency cap.
            replayHeadroomTokenLimit = max(
                1,
                rawPrefix.count
            )
        } else {
            replayHeadroomTokenLimit = 0
        }

        self.visibleTokenLimit = visibleTokenLimit
        self.replayHeadroomTokenLimit = replayHeadroomTokenLimit
        let (iteratorTokenLimit, overflow) =
            visibleTokenLimit.addingReportingOverflow(
                replayHeadroomTokenLimit
            )
        self.iteratorTokenLimit = overflow
            ? Int.max
            : iteratorTokenLimit
    }
}

internal enum InferenceGenerationParameters {
    static func make(sampling: InferenceSamplingConfiguration) -> GenerateParameters {
        // `GenerateParameters` still models general stochastic generation. Map
        // SpellType's narrower semantic contract explicitly and leave every
        // probability filter and prompt-wide penalty disabled.
        let temperature: Float
        switch sampling.tokenSelectionStrategy {
        case .deterministicArgmax:
            temperature = 0
        }
        return GenerateParameters(
            maxTokens: sampling.maxGenerationTokens,
            temperature: temperature,
            topP: 1,
            topK: 0,
            minP: 0,
            repetitionPenalty: nil,
            repetitionContextSize: 0,
            prefillStepSize: sampling.prefillStepSize
        )
    }
}
