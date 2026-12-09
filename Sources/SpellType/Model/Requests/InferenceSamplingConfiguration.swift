import Foundation

/// How ModelRuntime selects the next token after applying generation-valid
/// vocabulary and optional token-healing constraints.
public enum InferenceTokenSelectionStrategy: String, Sendable, Equatable {
    case deterministicArgmax
}

/// Fully resolved generation behavior for one model execution.
///
/// The production autocomplete contract is semantic rather than a bag of
/// sampler knobs: select the highest-logit valid token and do not rewrite the
/// base model distribution with a prompt-wide repetition penalty.
public struct InferenceSamplingConfiguration: Sendable, Equatable {
    /// Maximum visible continuation tokens returned to the caller. Hidden
    /// token-healing replay receives a separate bounded runtime allowance and
    /// does not spend this budget.
    public let maxGenerationTokens: Int
    public let tokenSelectionStrategy: InferenceTokenSelectionStrategy
    public let prefillStepSize: Int

    public init(
        maxGenerationTokens: Int,
        tokenSelectionStrategy: InferenceTokenSelectionStrategy = .deterministicArgmax,
        prefillStepSize: Int = 512
    ) {
        self.maxGenerationTokens = max(1, maxGenerationTokens)
        self.tokenSelectionStrategy = tokenSelectionStrategy
        self.prefillStepSize = max(1, prefillStepSize)
    }
}
