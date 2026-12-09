import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff

/// Content-free causal identity for autocomplete work triggered by one
/// physical text-mutation input.
///
/// The timestamp uses the same monotonic uptime clock as `CGEvent.timestamp`.
/// It is carried only in memory so Application can measure the exact interval
/// from physical input to the first committed visible render.
public struct SuggestionOpportunity: Equatable, Sendable {
    public struct ID: Hashable, Sendable {
        private let rawValue: UUID

        public init() {
            self.rawValue = UUID()
        }

        var diagnosticDescription: String {
            rawValue.uuidString
        }
    }

    public let id: ID
    public let physicalInputTimestampUptimeNanoseconds: UInt64

    public init(
        id: ID = ID(),
        physicalInputTimestampUptimeNanoseconds: UInt64
    ) {
        self.id = id
        self.physicalInputTimestampUptimeNanoseconds =
            physicalInputTimestampUptimeNanoseconds
    }
}

public struct AutocompleteSessionConfiguration: Equatable, Sendable {
    public let defaultGenerationPolicy: AutocompleteGenerationPolicy
    public let maxVisibleAcceptanceUnits: Int
    public let surfaceSettlementPolicy: AutocompleteSurfaceSettlementPolicy
    public var maxChunkTokens: Int { defaultGenerationPolicy.maxChunkTokens }

    public init(
        maxChunkTokens: Int = 5,
        maxVisibleAcceptanceUnits: Int = 4,
        defaultGenerationPolicy: AutocompleteGenerationPolicy? = nil
    ) {
        self.defaultGenerationPolicy = defaultGenerationPolicy ??
            Self.defaultGenerationPolicy(maxChunkTokens: maxChunkTokens)
        self.maxVisibleAcceptanceUnits = max(1, maxVisibleAcceptanceUnits)
        self.surfaceSettlementPolicy = .premium
    }

    public static func defaultGenerationPolicy(
        maxChunkTokens: Int = 5
    ) -> AutocompleteGenerationPolicy {
        AutocompleteGenerationPolicy(
            maxChunkTokens: maxChunkTokens,
            decodingStrategy: .deterministicArgmax
        )
    }
}

public struct AutocompleteModelRequest: Equatable, Sendable {
    public let id: UInt64
    public let surfaceID: String
    public let revisionId: UInt64
    /// Content-free surrounding-context revision that owns this request.
    /// Completion admission must not cross a changed nonnil observation.
    public let surroundingContextObservationRevision: UInt64?
    public let prompt: String
    /// Exact authored/model-anchor suffix that must survive a model-context
    /// capacity projection. It is raw continuation text, not product metadata.
    public let requiredPromptSuffix: String?
    /// One fully serialized alternative authorized by the writing contract.
    /// ModelRuntime may choose this whole prompt but may not truncate its
    /// serialized bytes.
    public let capacityFallbackPrompt: String?
    public let generationPolicy: AutocompleteGenerationPolicy
    public var maxTokens: Int { generationPolicy.maxChunkTokens }

    public init(
        id: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        prompt: String,
        requiredPromptSuffix: String? = nil,
        capacityFallbackPrompt: String? = nil,
        generationPolicy: AutocompleteGenerationPolicy
    ) {
        self.id = id
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.surroundingContextObservationRevision =
            surroundingContextObservationRevision
        self.prompt = prompt
        self.requiredPromptSuffix = requiredPromptSuffix
        self.capacityFallbackPrompt =
            capacityFallbackPrompt
        self.generationPolicy = generationPolicy
    }

    public init(
        id: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        prompt: String,
        requiredPromptSuffix: String? = nil,
        capacityFallbackPrompt: String? = nil,
        maxTokens: Int
    ) {
        self.init(
            id: id,
            surfaceID: surfaceID,
            revisionId: revisionId,
            surroundingContextObservationRevision:
                surroundingContextObservationRevision,
            prompt: prompt,
            requiredPromptSuffix: requiredPromptSuffix,
            capacityFallbackPrompt:
                capacityFallbackPrompt,
            generationPolicy: AutocompleteSessionConfiguration.defaultGenerationPolicy(maxChunkTokens: maxTokens)
        )
    }

    public static func == (
        lhs: AutocompleteModelRequest,
        rhs: AutocompleteModelRequest
    ) -> Bool {
        lhs.id == rhs.id &&
            lhs.surfaceID == rhs.surfaceID &&
            lhs.revisionId == rhs.revisionId &&
            lhs.surroundingContextObservationRevision ==
                rhs.surroundingContextObservationRevision &&
            AutocompleteUTF8Text.equals(lhs.prompt, rhs.prompt) &&
            AutocompleteUTF8Text.equals(
                lhs.requiredPromptSuffix,
                rhs.requiredPromptSuffix
            ) &&
            AutocompleteUTF8Text.equals(
                lhs.capacityFallbackPrompt,
                rhs.capacityFallbackPrompt
            ) &&
            lhs.generationPolicy == rhs.generationPolicy
    }
}

public struct AutocompleteModelChunk: Equatable, Sendable {
    public let requestID: UInt64
    public let text: String
    public let facts: InferenceTokenDistributionFacts?

    public init(
        requestID: UInt64,
        text: String,
        facts: InferenceTokenDistributionFacts? = nil
    ) {
        self.requestID = requestID
        self.text = text
        self.facts = facts
    }

    public static func == (
        lhs: AutocompleteModelChunk,
        rhs: AutocompleteModelChunk
    ) -> Bool {
        lhs.requestID == rhs.requestID &&
            AutocompleteUTF8Text.equals(lhs.text, rhs.text) &&
            lhs.facts == rhs.facts
    }
}

/// A monotonically growing in-flight continuation prefix with exact cumulative
/// token-fact coverage. Only proven prefixes cross the Application →
/// AutoComplete boundary; the completed result remains authoritative for the
/// full chunk.
public struct AutocompleteProvenModelPrefix: Equatable, Sendable {
    public let requestID: UInt64
    public let generatedPrefix: String
    public let sampledTokenCount: Int
    public let facts: InferenceTokenDistributionFacts

    public init(
        requestID: UInt64,
        generatedPrefix: String,
        sampledTokenCount: Int,
        facts: InferenceTokenDistributionFacts
    ) {
        self.requestID = requestID
        self.generatedPrefix = generatedPrefix
        self.sampledTokenCount = sampledTokenCount
        self.facts = facts
    }

    public static func == (
        lhs: AutocompleteProvenModelPrefix,
        rhs: AutocompleteProvenModelPrefix
    ) -> Bool {
        lhs.requestID == rhs.requestID &&
            AutocompleteUTF8Text.equals(
                lhs.generatedPrefix,
                rhs.generatedPrefix
            ) &&
            lhs.sampledTokenCount == rhs.sampledTokenCount &&
            lhs.facts == rhs.facts
    }
}

public struct AutocompletePreparedAcceptance: Equatable, Sendable {
    public let interaction: SuggestionInteraction
    public let authorizedInjection: SuggestionAuthorizedInjection

    public init(
        interaction: SuggestionInteraction,
        authorizedInjection: SuggestionAuthorizedInjection
    ) {
        self.interaction = interaction
        self.authorizedInjection = authorizedInjection
    }

    public var textToInject: String {
        authorizedInjection.textToInject
    }

    public var acceptedText: String {
        authorizedInjection.acceptedText
    }
}

public enum AutocompleteReadScope: String, Sendable {
    case surfaceOnly
    case fullContext
}

/// Stable identity for one outstanding requirement to reacquire the complete
/// product-writing contract.
///
/// Runtime may observe the same obligation through many surface-only placement
/// updates. The opaque identifier lets it coalesce those observations without
/// treating a later, distinct context loss on the same surface as duplicate
/// work.
public struct AutocompleteFullContextRecoveryObligation:
    Equatable,
    Hashable,
    Sendable
{
    public let id: UInt64
    public let surfaceID: String

    init(id: UInt64, surfaceID: String) {
        self.id = id
        self.surfaceID = surfaceID
    }
}

public enum AutocompleteDisplayUpdate: Equatable, Sendable {
    case unchanged
    case show(SuggestionDisplayPlan)
    case clear
}

public enum AutocompleteTabCaptureUpdate: Equatable, Sendable {
    case unchanged
    case available(SuggestionAcceptanceCaptureContract)
    case settleExactPhysicalAcceptance(
        SuggestionAcceptanceCaptureContract
    )
    case swallowUntilNextState
    case prepareReplacementAndSwallowUntilNextState
    case revokeAndSwallowUntilNextState
    case unavailable
}

/// A live host proof may settle the exact acceptance token already visible on
/// screen while AutoComplete simultaneously needs to redraw that suggestion
/// against fresher placement. Keep that readiness transition separate from the
/// incoming display's atomic Tab publication so a buffered physical Tab stays
/// bound to the offer the user actually saw.
public enum AutocompleteExactPhysicalAcceptanceSettlement: Equatable, Sendable {
    case unchanged
    case ready(SuggestionAcceptanceCaptureContract)
}

public enum AutocompleteModelSchedulingPolicy: Equatable, Sendable {
    case preserveActiveRequest
    case cancelActiveRequest
    case replaceActiveRequest
}

/// AC's decision about what should happen to the model's KV cache
/// when an active request is cancelled or replaced.
///
/// AC owns this decision because it knows the semantic context:
/// same surface (cache useful for shared prefix) vs different
/// surface (cache stale).
public enum AutocompleteCancellationCachePolicy: String, Equatable, Sendable {
    /// Same surface, user still typing — preserve KV cache for reuse.
    /// The next request on this surface will reuse the common prefix.
    case preserveCache

    /// Surface changed, dismiss, field switch — invalidate KV cache.
    case invalidateCache
}

public struct AutocompleteSessionDecision: Equatable, Sendable {
    public let name: String
    /// Development-only diagnostic payload. Release keeps the typed decision
    /// name while leaving fields empty and does not evaluate the field builder.
    public let fields: [String: String]

    public init(
        name: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        self.name = name
        #if DEBUG
        self.fields = fields()
        #else
        self.fields = [:]
        #endif
    }
}

public enum AutocompleteSessionRoutingOutcome: String, Equatable, Sendable {
    case standard
    case projectedIdleKeystroke
    case idleNonEmptySurfaceRecheck
    case surfaceOnlyDraftDiverged
}

/// The semantic reason a quality-approved candidate leaves the session.
/// Only contradiction or supersession is a product-health drop; successful
/// acceptance and an explicit user dismissal are intentional terminal paths.
enum AutocompleteCandidateTerminalReason: Equatable, Sendable {
    case staleOrSuperseded
    case accepted
    case explicitDismissal
}

public struct AutocompleteSessionUpdate: Equatable, Sendable {
    public let display: AutocompleteDisplayUpdate
    public let modelRequest: AutocompleteModelRequest?
    public let modelSchedulingPolicy: AutocompleteModelSchedulingPolicy
    public let cancellationCachePolicy: AutocompleteCancellationCachePolicy
    public let surfaceProof: SuggestionSurfaceState?
    public let clearSurfaceID: String?
    public let requiredReadScope: AutocompleteReadScope
    public let tabCapture: AutocompleteTabCaptureUpdate
    public let exactPhysicalAcceptanceSettlement:
        AutocompleteExactPhysicalAcceptanceSettlement
    public let routingOutcome: AutocompleteSessionRoutingOutcome
    public let newlyOfferedAcceptanceUnitCount: Int
    public let decisions: [AutocompleteSessionDecision]

    public init(
        display: AutocompleteDisplayUpdate,
        modelRequest: AutocompleteModelRequest? = nil,
        modelSchedulingPolicy: AutocompleteModelSchedulingPolicy = .preserveActiveRequest,
        cancellationCachePolicy: AutocompleteCancellationCachePolicy = .invalidateCache,
        surfaceProof: SuggestionSurfaceState? = nil,
        clearSurfaceID: String? = nil,
        requiredReadScope: AutocompleteReadScope,
        tabCapture: AutocompleteTabCaptureUpdate? = nil,
        exactPhysicalAcceptanceSettlement:
            AutocompleteExactPhysicalAcceptanceSettlement = .unchanged,
        routingOutcome: AutocompleteSessionRoutingOutcome = .standard,
        newlyOfferedAcceptanceUnitCount: Int = 0,
        decisions: [AutocompleteSessionDecision] = []
    ) {
        self.display = display
        self.modelRequest = modelRequest
        self.modelSchedulingPolicy = modelSchedulingPolicy
        self.cancellationCachePolicy = cancellationCachePolicy
        self.surfaceProof = surfaceProof
        self.clearSurfaceID = clearSurfaceID
        self.requiredReadScope = requiredReadScope
        self.tabCapture = tabCapture ?? Self.defaultTabCapture(for: display)
        self.exactPhysicalAcceptanceSettlement =
            exactPhysicalAcceptanceSettlement
        self.routingOutcome = routingOutcome
        self.newlyOfferedAcceptanceUnitCount = max(
            0,
            newlyOfferedAcceptanceUnitCount
        )
        self.decisions = decisions
    }

    private static func defaultTabCapture(for display: AutocompleteDisplayUpdate) -> AutocompleteTabCaptureUpdate {
        switch display {
        case .unchanged:
            return .unchanged
        case .show, .clear:
            return .unavailable
        }
    }

    public static let unchanged = AutocompleteSessionUpdate(
        display: .unchanged,
        requiredReadScope: .surfaceOnly
    )
    /// Soft clear — cancel model but preserve KV cache.
    /// Use when the user is still in the same surface/field and
    /// the cache has a useful common prompt prefix.
    public static let clear = AutocompleteSessionUpdate(
        display: .clear,
        modelSchedulingPolicy: .cancelActiveRequest,
        cancellationCachePolicy: .preserveCache,
        requiredReadScope: .surfaceOnly
    )

    /// Hard clear — cancel model and invalidate KV cache.
    /// Use when the surface/field/context has fundamentally changed
    /// (different surface, dismiss, empty draft, app switch).
    public static let clearHard = AutocompleteSessionUpdate(
        display: .clear,
        modelSchedulingPolicy: .cancelActiveRequest,
        cancellationCachePolicy: .invalidateCache,
        requiredReadScope: .fullContext
    )
}
