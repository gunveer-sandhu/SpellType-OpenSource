import SpellTypeInferenceContracts

/// Development-only monotonic wall-clock measurements for inference stages that
/// actually ran. A partial outcome leaves stages it never reached as nil.
/// Model prompt time ends when the prepared first sample is materialized.
/// Model generation time accumulates only MLX work for explicitly demanded
/// successor samples, so a one-token demand reports exactly zero. Release
/// execution never constructs timing facts.
public struct InferenceExecutionTimingFacts: Sendable, Equatable {
    public let promptPreparationMilliseconds: Double?
    public let cachePreparationMilliseconds: Double?
    public let iteratorPreparationMilliseconds: Double?
    public let generationMilliseconds: Double?
    public let cacheFinalizationMilliseconds: Double?
    public let totalMilliseconds: Double?
    public let modelPromptMilliseconds: Double?
    public let modelGenerationMilliseconds: Double?

    init(
        promptPreparationMilliseconds: Double? = nil,
        cachePreparationMilliseconds: Double? = nil,
        iteratorPreparationMilliseconds: Double? = nil,
        generationMilliseconds: Double? = nil,
        cacheFinalizationMilliseconds: Double? = nil,
        totalMilliseconds: Double? = nil,
        modelPromptMilliseconds: Double?,
        modelGenerationMilliseconds: Double?
    ) {
        self.promptPreparationMilliseconds = promptPreparationMilliseconds
        self.cachePreparationMilliseconds = cachePreparationMilliseconds
        self.iteratorPreparationMilliseconds = iteratorPreparationMilliseconds
        self.generationMilliseconds = generationMilliseconds
        self.cacheFinalizationMilliseconds = cacheFinalizationMilliseconds
        self.totalMilliseconds = totalMilliseconds
        self.modelPromptMilliseconds = modelPromptMilliseconds
        self.modelGenerationMilliseconds = modelGenerationMilliseconds
    }
}

public struct InferenceExecutionResult: Sendable {
    public enum Status: String, Sendable {
        case success
        case skipped
        case cancelled
        case failed
    }

    public let status: Status
    public let continuation: String?
    public let rawContinuation: String?
    public let tokenDistributionFacts: InferenceTokenDistributionFacts?
    public let reason: String?
    public let tokenHealing: InferenceTokenHealingMetadata?
    public let promptCapacityFacts:
        InferencePromptCapacityFacts?
    public let cacheFacts: InferenceExecutionCacheFacts?
    public let timingFacts: InferenceExecutionTimingFacts?
    public let modelReleaseDescriptor: ModelReleaseDescriptor?

    init(
        status: Status,
        continuation: String? = nil,
        rawContinuation: String? = nil,
        tokenDistributionFacts: InferenceTokenDistributionFacts? = nil,
        reason: String? = nil,
        tokenHealing: InferenceTokenHealingMetadata? = nil,
        promptCapacityFacts:
            InferencePromptCapacityFacts? = nil,
        cacheFacts: InferenceExecutionCacheFacts? = nil,
        timingFacts: InferenceExecutionTimingFacts? = nil,
        modelReleaseDescriptor: ModelReleaseDescriptor? = nil
    ) {
        self.status = status
        self.continuation = continuation
        self.rawContinuation = rawContinuation
        self.tokenDistributionFacts = tokenDistributionFacts
        self.reason = reason
        self.tokenHealing = tokenHealing
        self.promptCapacityFacts =
            promptCapacityFacts
        self.cacheFacts = cacheFacts
        self.timingFacts = timingFacts
        self.modelReleaseDescriptor = modelReleaseDescriptor
    }

}
