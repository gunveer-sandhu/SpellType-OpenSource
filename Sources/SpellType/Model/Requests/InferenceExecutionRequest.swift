import Foundation
import SpellTypeInferenceContracts

/// Opaque cache identity for one model-execution stream.
///
/// The executor owns cache mechanics. Callers own when a cache is valid and
/// pass only an opaque identity so Model does not learn app or surface shape.
public struct InferenceCacheScope: Sendable, Hashable {
    public let identifier: String

    public init(_ identifier: String) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        self.identifier = trimmed.isEmpty ? "unknown" : trimmed
    }
}

/// Opaque identity used to bind cancellation cache policy to one model execution.
public struct InferenceExecutionCancellationID: Sendable, Hashable, Equatable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Controls optional model-evidence work without changing generation.
///
/// Runtime autocomplete records the structural facts required to prove
/// vocabulary masking and token-healing behavior. Local quality evaluation may
/// opt into full vocabulary-wide probability, entropy, margin, and rank
/// measurements; those Debug-only reductions must not serialize interactive
/// token generation.
public enum InferenceEvidenceCollectionMode: String, Sendable, Equatable {
    case runtime
    case qualityEvaluation
}

/// A monotonically growing visible continuation prefix whose complete UTF-8
/// range is backed by cumulative, exact ModelRuntime token evidence.
///
/// This is suitable for evaluating already-decoded prefix text while generation
/// is still running. It is not a completed candidate: termination remains
/// unknown and is therefore always nil in `tokenDistributionFacts`.
public struct InferenceProvenPrefixProgress: Sendable, Equatable {
    public let visiblePrefix: String
    public let sampledTokenCount: Int
    public let tokenDistributionFacts: InferenceTokenDistributionFacts

    public var visibleTokenFacts: [InferenceVisibleTokenFact] {
        tokenDistributionFacts.visibleTokenFacts
    }

    init(
        visiblePrefix: String,
        sampledTokenCount: Int,
        tokenDistributionFacts: InferenceTokenDistributionFacts
    ) {
        self.visiblePrefix = visiblePrefix
        self.sampledTokenCount = sampledTokenCount
        self.tokenDistributionFacts = tokenDistributionFacts
    }
}

public enum InferenceMicroPrewarmStatus: String, Sendable, Equatable {
    case completed
    case cancelledForInteractiveExecution
    case skippedNotIdle
    case skippedAlreadyAttempted
    case skippedModelUnavailable
    case failed
}

/// Model-owned facts for an isolated idle micro-prewarm. The operation uses a
/// local KV cache and never participates in the persistent prompt cache.
public struct InferenceMicroPrewarmResult: Sendable, Equatable {
    public let status: InferenceMicroPrewarmStatus
    public let idleMilliseconds: Double
    public let durationMilliseconds: Double
    public let generatedTokenCount: Int
    public let reason: String?

    public init(
        status: InferenceMicroPrewarmStatus,
        idleMilliseconds: Double,
        durationMilliseconds: Double,
        generatedTokenCount: Int,
        reason: String? = nil
    ) {
        self.status = status
        self.idleMilliseconds = idleMilliseconds
        self.durationMilliseconds = durationMilliseconds
        self.generatedTokenCount = generatedTokenCount
        self.reason = reason
    }
}

public struct InferenceExecutionRequest: Sendable, Equatable {
    public let text: String
    /// Exact raw suffix shared by every caller-authorized prompt variant.
    /// ModelRuntime validates this invariant before it may select a smaller
    /// whole variant for the loaded model's context capacity.
    public let requiredTextSuffix: String?
    /// One completely serialized alternative authorized by the caller.
    /// Runtime never manufactures a truncated prompt from its bytes, and this
    /// singular boundary prevents one request from scheduling unbounded
    /// tokenizer work.
    public let capacityFallbackText: String?
    public let sampling: InferenceSamplingConfiguration
    public let cacheScope: InferenceCacheScope?
    public let cancellationID: InferenceExecutionCancellationID?
    public let evidenceCollectionMode: InferenceEvidenceCollectionMode

    public init(
        text: String,
        requiredTextSuffix: String? = nil,
        capacityFallbackText: String? = nil,
        sampling: InferenceSamplingConfiguration,
        cacheScope: InferenceCacheScope? = nil,
        cancellationID: InferenceExecutionCancellationID? = nil,
        evidenceCollectionMode: InferenceEvidenceCollectionMode = .runtime
    ) {
        self.text = text
        self.requiredTextSuffix = requiredTextSuffix
        self.capacityFallbackText =
            capacityFallbackText
        self.sampling = sampling
        self.cacheScope = cacheScope
        self.cancellationID = cancellationID
        self.evidenceCollectionMode = evidenceCollectionMode
    }

    public static func == (
        lhs: InferenceExecutionRequest,
        rhs: InferenceExecutionRequest
    ) -> Bool {
        exactTextEquals(lhs.text, rhs.text) &&
            exactOptionalTextEquals(
                lhs.requiredTextSuffix,
                rhs.requiredTextSuffix
            ) &&
            exactOptionalTextEquals(
                lhs.capacityFallbackText,
                rhs.capacityFallbackText
            ) &&
            lhs.sampling == rhs.sampling &&
            lhs.cacheScope == rhs.cacheScope &&
            lhs.cancellationID == rhs.cancellationID &&
            lhs.evidenceCollectionMode ==
                rhs.evidenceCollectionMode
    }

    private static func exactTextEquals(
        _ lhs: String,
        _ rhs: String
    ) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    private static func exactOptionalTextEquals(
        _ lhs: String?,
        _ rhs: String?
    ) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case (.some(let lhs), .some(let rhs)):
            return exactTextEquals(lhs, rhs)
        case (.none, .some), (.some, .none):
            return false
        }
    }
}
