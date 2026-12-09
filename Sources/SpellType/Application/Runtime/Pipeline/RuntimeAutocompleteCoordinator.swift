import Darwin
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters

enum StableWritingProjectionRefreshPolicy: String, Equatable, Sendable {
    /// The refresh is the authoritative settlement of a locally projected
    /// text mutation. A still-usable anchor may advance with that exact live
    /// surface after all projection and mutation-fence checks pass.
    case useIfProven

    /// The refresh changes only surface proof or display geometry. Preserve a
    /// frame-backed anchor as revalidation state, but never expose it for draft
    /// projection until a new full product contract proves the context frame.
    case suspendIfFrameBacked

    /// The refresh crosses a product, focus, surface, or host-state boundary
    /// that cannot preserve the prior writing context.
    case invalidate

    var allowsImmediateUse: Bool {
        self == .useIfProven
    }
}

@MainActor
protocol RuntimeAutocompletePipeline: AnyObject {
    associatedtype ProductContract: Equatable & Sendable

    var preferredReadScope: AutocompleteReadScope { get }
    var fullContextReadRequestGeneration: UInt64 { get }
    var fullContextRecoveryObligation:
        AutocompleteFullContextRecoveryObligation? { get }
    var currentSurfaceProof: SuggestionSurfaceState? { get }
    var hasPendingSurfaceTextMutationRead: Bool { get }

    func noteSuggestionOpportunity(
        _ opportunity: SuggestionOpportunity
    )
    func setWritingProjectionLeaseExpirationHandler(
        _ handler: @escaping @MainActor (
            WritingProjectionLeaseRevalidationRequirement
        ) -> Void
    )
    func writingProjectionLeaseRevalidationIsRequired(
        _ requirement: WritingProjectionLeaseRevalidationRequirement
    ) -> Bool
    func update(
        _ contracts: SurfaceContracts<ProductContract>,
        interaction: SuggestionInteraction?,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult
    func refreshSurface(
        _ surface: SuggestionSurfaceState,
        stableWritingProjectionPolicy:
            StableWritingProjectionRefreshPolicy,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult
    func shouldDeferSurfaceProofRefreshForPendingTextMutation() -> Bool
    func beginSurfaceProofRefresh(
        shouldApply: @escaping @MainActor () -> Bool
    ) async
    func textMutationSurfaceReadDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand?
    func surfaceReadMissingDecision(
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand?
    func placementReadinessDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand?
    func geometryStabilityDecision(
        previous: SuggestionSurfaceState?,
        current: SuggestionSurfaceState,
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand?
}

enum DisplaySettlementRetryKind: String {
    case placement
    case geometry
}

/// Typed product intent for a runtime read. Diagnostic labels remain strings,
/// but no autocomplete behavior is selected by comparing those labels.
enum RuntimeAutocompleteRefreshPurpose: Equatable {
    case textMutation
    case acceptance
    case surfaceProof
    case textSettlement(preservesStableWritingProjection: Bool)
    case placementSettlement(beginsEpisode: Bool)
    case geometrySettlement(beginsEpisode: Bool)
    case fullContextRecovery
    case retry

    var diagnosticDescription: String {
        switch self {
        case .textMutation:
            return "textMutation"
        case .acceptance:
            return "acceptance"
        case .surfaceProof:
            return "surfaceProof"
        case .textSettlement:
            return "textSettlement"
        case .placementSettlement(let beginsEpisode):
            return beginsEpisode
                ? "placementSettlementStart"
                : "placementSettlementContinuation"
        case .geometrySettlement(let beginsEpisode):
            return beginsEpisode
                ? "geometrySettlementStart"
                : "geometrySettlementContinuation"
        case .fullContextRecovery:
            return "fullContextRecovery"
        case .retry:
            return "retry"
        }
    }

    var priority: RuntimeAutocompleteRefreshPriority {
        switch self {
        case .textMutation:
            return .textMutation
        case .acceptance:
            return .acceptance
        case .surfaceProof:
            return .surfaceProof
        case .textSettlement,
             .placementSettlement,
             .geometrySettlement,
             .fullContextRecovery,
             .retry:
            return .retry
        }
    }

    var displaySettlementKind: DisplaySettlementRetryKind? {
        switch self {
        case .placementSettlement:
            return .placement
        case .geometrySettlement:
            return .geometry
        case .textMutation,
             .acceptance,
             .surfaceProof,
             .textSettlement,
             .fullContextRecovery,
             .retry:
            return nil
        }
    }

    var beginsDisplaySettlementEpisode: Bool {
        switch self {
        case .placementSettlement(let beginsEpisode),
             .geometrySettlement(let beginsEpisode):
            return beginsEpisode
        case .textMutation,
             .acceptance,
             .surfaceProof,
             .textSettlement,
             .fullContextRecovery,
             .retry:
            return false
        }
    }

    var isDisplaySettlement: Bool {
        displaySettlementKind != nil
    }

    var preservesStableWritingProjection: Bool {
        switch self {
        case .textMutation:
            return true
        case .textSettlement(let preservesStableWritingProjection):
            return preservesStableWritingProjection
        case .acceptance,
             .surfaceProof,
             .placementSettlement,
             .geometrySettlement,
             .fullContextRecovery,
             .retry:
            return false
        }
    }

    func stableWritingProjectionRefreshPolicy(
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?
    ) -> StableWritingProjectionRefreshPolicy {
        if let surfaceProofReason {
            switch surfaceProofReason {
            case .viewportChanged:
                break
            case .appSwitch,
                 .mouseFocusChanged,
                 .caretMoved,
                 .nonTextKeyCommand,
                 .hostTextSettled:
                return .invalidate
            }
        }

        switch self {
        case .textMutation,
             .textSettlement(preservesStableWritingProjection: true):
            return .useIfProven

        case .surfaceProof:
            return surfaceProofReason == .viewportChanged
                ? .suspendIfFrameBacked
                : .invalidate

        case .placementSettlement,
             .geometrySettlement:
            return .suspendIfFrameBacked

        case .acceptance,
             .textSettlement(preservesStableWritingProjection: false),
             .fullContextRecovery,
             .retry:
            return .invalidate
        }
    }

    var usesImmediateInitialTiming: Bool {
        switch self {
        case .textMutation, .acceptance, .fullContextRecovery:
            return true
        case .surfaceProof,
             .textSettlement,
             .placementSettlement,
             .geometrySettlement,
             .retry:
            return false
        }
    }
}

private struct PendingRuntimeAutocompleteRefresh {
    let id: UInt64
    let processIdentifier: pid_t
    let reason: String
    let purpose: RuntimeAutocompleteRefreshPurpose
    let timing: AutocompleteSurfaceRefreshRetryTiming
    let delayNanoseconds: UInt64
    let priority: RuntimeAutocompleteRefreshPriority
    let generation: UInt64
    let surfaceProofReason: RuntimeSurfaceProofRefreshReason?
    var readIntent: RuntimeAutocompleteRefreshReadIntent
    let firstSurfaceAcquisitionRetryCount: Int
    let hostTextMutationReadRetryState:
        RuntimeHostTextMutationReadRetryState?
    var fullContextRecoveryObligation:
        AutocompleteFullContextRecoveryObligation?
    var writingProjectionLeaseRevalidationRequirement:
        WritingProjectionLeaseRevalidationRequirement?
    let task: Task<Void, Never>
    var isExecuting: Bool
    var deferredRefresh: DeferredRuntimeAutocompleteRefresh?
}

private struct DeferredRuntimeAutocompleteRefresh {
    let processIdentifier: pid_t
    let reason: String
    let purpose: RuntimeAutocompleteRefreshPurpose
    let timing: AutocompleteSurfaceRefreshRetryTiming
    let surfaceProofReason: RuntimeSurfaceProofRefreshReason?
    let readIntent: RuntimeAutocompleteRefreshReadIntent
    let firstSurfaceAcquisitionRetryCount: Int
    let hostTextMutationReadRetryState:
        RuntimeHostTextMutationReadRetryState?
    let fullContextRecoveryObligation:
        AutocompleteFullContextRecoveryObligation?
    let writingProjectionLeaseRevalidationRequirement:
        WritingProjectionLeaseRevalidationRequirement?
}

private struct PendingViewportFullContextRecovery {
    let obligation: AutocompleteFullContextRecoveryObligation
    let processIdentifier: pid_t
    let task: Task<Void, Never>
}

private struct PendingWritingProjectionLeaseRevalidation: Equatable {
    let requirement: WritingProjectionLeaseRevalidationRequirement
    let processIdentifier: pid_t
    var firstSurfaceAcquisitionRetryCount: Int

    func hasSameIdentity(
        requirement: WritingProjectionLeaseRevalidationRequirement,
        processIdentifier: pid_t
    ) -> Bool {
        self.requirement == requirement &&
            self.processIdentifier == processIdentifier
    }
}

private struct PendingWritingProjectionLeaseActiveProcessRecheck {
    let requirement: WritingProjectionLeaseRevalidationRequirement
    let firstSurfaceAcquisitionRetryCount: Int
    let task: Task<Void, Never>
}

private enum HostTextMutationRetryReason {
    case surfaceProofRead
    case surfaceProofCommit
    case hostRead
    case hostCommit
    case surfaceProofMissingDecision
    case surfaceProofTextDecision
    case surfaceProofPlacementDecision
    case surfaceProofGeometryDecision
    case contractsMissingDecision
    case surfaceOnlyMissingDecision
    case surfaceDecision
    case surfaceProofApply
    case contractsSurfaceDecision
    case surfaceApply

    var diagnosticDescription: String {
        switch self {
        case .surfaceProofRead:
            return "surfaceProofHostTextMutationReadRetry"
        case .surfaceProofCommit:
            return "surfaceProofHostTextMutationCommitRetry"
        case .hostRead:
            return "hostTextMutationReadRetry"
        case .hostCommit:
            return "hostTextMutationCommitRetry"
        case .surfaceProofMissingDecision:
            return "surfaceProofMissingDecisionHostTextMutationCommitRetry"
        case .surfaceProofTextDecision:
            return "surfaceProofTextDecisionHostTextMutationCommitRetry"
        case .surfaceProofPlacementDecision:
            return "surfaceProofPlacementDecisionHostTextMutationCommitRetry"
        case .surfaceProofGeometryDecision:
            return "surfaceProofGeometryDecisionHostTextMutationCommitRetry"
        case .contractsMissingDecision:
            return "contractsMissingDecisionHostTextMutationCommitRetry"
        case .surfaceOnlyMissingDecision:
            return "surfaceOnlyMissingDecisionHostTextMutationCommitRetry"
        case .surfaceDecision:
            return "surfaceDecisionHostTextMutationCommitRetry"
        case .surfaceProofApply:
            return "surfaceProofApplyHostTextMutationCommitRetry"
        case .contractsSurfaceDecision:
            return "contractsSurfaceDecisionHostTextMutationCommitRetry"
        case .surfaceApply:
            return "surfaceApplyHostTextMutationCommitRetry"
        }
    }
}

private struct HostTextMutationCommitRetryContext {
    let currentRetryState: RuntimeHostTextMutationReadRetryState?
    let reason: HostTextMutationRetryReason
    let purpose: RuntimeAutocompleteRefreshPurpose
    let readIntent: RuntimeAutocompleteRefreshReadIntent
    let firstSurfaceAcquisitionRetryCount: Int
    let fullContextRecoveryObligation:
        AutocompleteFullContextRecoveryObligation?
    let writingProjectionLeaseRevalidationRequirement:
        WritingProjectionLeaseRevalidationRequirement?
}

enum RuntimeAutocompleteRefreshReadIntent: String {
    case pipelinePreferred
    case surfaceOnly
    case fullContext

    func resolvedScope(preferred: AutocompleteReadScope) -> AutocompleteReadScope {
        switch self {
        case .pipelinePreferred:
            return preferred
        case .surfaceOnly:
            return .surfaceOnly
        case .fullContext:
            return .fullContext
        }
    }

    func effectiveScope(
        preferred: AutocompleteReadScope,
        hasPreviousSurface: Bool
    ) -> AutocompleteReadScope {
        let requested = resolvedScope(preferred: preferred)
        return !hasPreviousSurface && requested == .surfaceOnly
            ? .fullContext
            : requested
    }
}

enum RuntimeAutocompleteRefreshPriority: Int {
    case retry = 0
    case surfaceProof = 1
    case acceptance = 2
    case textMutation = 3

    var diagnosticDescription: String {
        switch self {
        case .retry:
            return "retry"
        case .surfaceProof:
            return "surfaceProof"
        case .acceptance:
            return "acceptance"
        case .textMutation:
            return "textMutation"
        }
    }
}

enum RuntimeAutocompleteRefreshMetadataSelection: Equatable {
    case existing
    case incoming
}

enum RuntimeAutocompleteRefreshMergePolicy {
    static func mergedReadIntent(
        existing: RuntimeAutocompleteRefreshReadIntent,
        incoming: RuntimeAutocompleteRefreshReadIntent
    ) -> RuntimeAutocompleteRefreshReadIntent {
        if existing == .fullContext || incoming == .fullContext {
            return .fullContext
        }
        if existing == .pipelinePreferred || incoming == .pipelinePreferred {
            return .pipelinePreferred
        }
        return .surfaceOnly
    }

    static func pendingMetadataSelection(
        existingPriority: RuntimeAutocompleteRefreshPriority,
        incomingPriority: RuntimeAutocompleteRefreshPriority,
        existingSurfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        incomingSurfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        hasEquivalentRequestIdentity: Bool,
        existingDelayNanoseconds: UInt64,
        incomingDelayNanoseconds: UInt64
    ) -> RuntimeAutocompleteRefreshMetadataSelection {
        if existingPriority != incomingPriority {
            return existingPriority.rawValue > incomingPriority.rawValue
                ? .existing
                : .incoming
        }
        guard existingSurfaceProofReason == incomingSurfaceProofReason else {
            return .incoming
        }
        if hasEquivalentRequestIdentity {
            return .existing
        }
        return existingDelayNanoseconds <= incomingDelayNanoseconds
            ? .existing
            : .incoming
    }

    static func deferredMetadataSelection(
        existingPriority: RuntimeAutocompleteRefreshPriority,
        incomingPriority: RuntimeAutocompleteRefreshPriority
    ) -> RuntimeAutocompleteRefreshMetadataSelection {
        incomingPriority.rawValue >= existingPriority.rawValue
            ? .incoming
            : .existing
    }
}

private enum SurfaceProofPendingRefreshDecision {
    case skip(reason: String)
    case deferAfterPending(reason: String)
    case preempt(reason: String)
}

private enum SurfaceOnlyContractRecoveryResult {
    case notRecovered
    case readDeferred(capturedGeneration: UInt64?)
    case handledNoApply
    case appliedProof
}

private enum SurfaceOnlyFullContextEscalationDecision {
    case request(reason: String)
    case skip(reason: String)
}

struct DisplaySettlementRetryState: Equatable {
    let processIdentifier: pid_t
    let kind: DisplaySettlementRetryKind
    let attempt: Int
}

struct RuntimeAutocompleteRefreshDelayDecision: Equatable {
    let delayNanoseconds: UInt64
    let previousDisplaySettlementState: DisplaySettlementRetryState?
    let nextDisplaySettlementState: DisplaySettlementRetryState?
}

enum RuntimeAutocompleteRefreshDelayPolicy {
    static func decision(
        currentDisplaySettlementState: DisplaySettlementRetryState?,
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming,
        processIdentifier: pid_t,
        defaultDelayNanoseconds: UInt64
    ) -> RuntimeAutocompleteRefreshDelayDecision {
        guard let settlementKind = purpose.displaySettlementKind else {
            return RuntimeAutocompleteRefreshDelayDecision(
                delayNanoseconds: nonDisplayDelay(
                    purpose: purpose,
                    timing: timing,
                    defaultDelayNanoseconds: defaultDelayNanoseconds
                ),
                previousDisplaySettlementState:
                    currentDisplaySettlementState,
                nextDisplaySettlementState: nil
            )
        }

        let attempt: Int
        if !purpose.beginsDisplaySettlementEpisode,
           let currentDisplaySettlementState,
           currentDisplaySettlementState.processIdentifier ==
                processIdentifier,
           currentDisplaySettlementState.kind == settlementKind {
            attempt = currentDisplaySettlementState.attempt + 1
        } else {
            attempt = 1
        }
        let nextState = DisplaySettlementRetryState(
            processIdentifier: processIdentifier,
            kind: settlementKind,
            attempt: attempt
        )
        return RuntimeAutocompleteRefreshDelayDecision(
            delayNanoseconds: displaySettlementDelay(
                attempt: attempt,
                timing: timing,
                defaultDelayNanoseconds: defaultDelayNanoseconds
            ),
            previousDisplaySettlementState: currentDisplaySettlementState,
            nextDisplaySettlementState: nextState
        )
    }

    private static func nonDisplayDelay(
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming,
        defaultDelayNanoseconds: UInt64
    ) -> UInt64 {
        if timing == .typingFlow {
            return 0
        }
        return purpose.usesImmediateInitialTiming
            ? 0
            : defaultDelayNanoseconds
    }

    private static func displaySettlementDelay(
        attempt: Int,
        timing: AutocompleteSurfaceRefreshRetryTiming,
        defaultDelayNanoseconds: UInt64
    ) -> UInt64 {
        if timing == .typingFlow {
            return 0
        }
        let multiplier: UInt64
        switch attempt {
        case 1...4:
            multiplier = 1
        case 5...12:
            multiplier = 3
        default:
            multiplier = 6
        }
        let (delay, overflow) =
            defaultDelayNanoseconds.multipliedReportingOverflow(
                by: multiplier
            )
        return overflow ? UInt64.max : delay
    }
}

private struct SurfaceOnlyFullContextEscalationContext {
    let previous: SuggestionSurfaceState
    let originalReason: String
    let originalPurpose: RuntimeAutocompleteRefreshPurpose
    let fullContextRefreshReason: String
    let fullContextRefreshPurpose: RuntimeAutocompleteRefreshPurpose
    let fullContextReadRequestGenerationBeforeApply: UInt64
    let allowsEscalation: Bool
}

private struct AcceptedSurfaceReadDecisionStage {
    let reason: String
    let retryReason: String
    let retryPurpose: RuntimeAutocompleteRefreshPurpose
    let diagnosticEvent: String
}

private struct AcceptedSurfaceReadDecisionContext {
    let clearSurfaceID: String?
    let textMutation: AcceptedSurfaceReadDecisionStage
    let placement: AcceptedSurfaceReadDecisionStage
    let previousSurface: SuggestionSurfaceState?
    let geometry: AcceptedSurfaceReadDecisionStage
    let diagnosticReason: String?
}

private enum AcceptedSurfaceReadPlan {
    case apply
    case applyAndRetry(
        decision: AutocompleteSurfaceRefreshCommand,
        retryReason: String,
        retryPurpose: RuntimeAutocompleteRefreshPurpose,
        diagnostic: SurfaceReadPlanDiagnostic
    )
    case retry(
        decision: AutocompleteSurfaceRefreshCommand,
        retryReason: String,
        retryPurpose: RuntimeAutocompleteRefreshPurpose,
        diagnostic: SurfaceReadPlanDiagnostic
    )
    case holdCurrent(
        decision: AutocompleteSurfaceRefreshCommand,
        diagnostic: SurfaceReadPlanDiagnostic
    )
    case unavailable(
        decision: AutocompleteSurfaceRefreshCommand,
        diagnostic: SurfaceReadPlanDiagnostic
    )

    var diagnosticDescription: String {
        switch self {
        case .apply:
            return "apply"
        case .applyAndRetry:
            return "applyAndRetry"
        case .retry:
            return "retry"
        case .holdCurrent:
            return "holdCurrent"
        case .unavailable:
            return "unavailable"
        }
    }

    var decision: AutocompleteSurfaceRefreshCommand? {
        switch self {
        case .apply:
            return nil
        case .applyAndRetry(let decision, _, _, _),
             .retry(let decision, _, _, _),
             .holdCurrent(let decision, _),
             .unavailable(let decision, _):
            return decision
        }
    }

    var retryReason: String? {
        switch self {
        case .apply,
             .holdCurrent,
             .unavailable:
            return nil
        case .applyAndRetry(_, let retryReason, _, _),
             .retry(_, let retryReason, _, _):
            return retryReason
        }
    }

    var retryPurpose: RuntimeAutocompleteRefreshPurpose? {
        switch self {
        case .apply,
             .holdCurrent,
             .unavailable:
            return nil
        case .applyAndRetry(_, _, let retryPurpose, _),
             .retry(_, _, let retryPurpose, _):
            return retryPurpose
        }
    }

    var applyBeforeRetry: Bool {
        switch self {
        case .applyAndRetry:
            return true
        case .apply,
             .retry,
             .holdCurrent,
             .unavailable:
            return false
        }
    }

    var diagnostic: SurfaceReadPlanDiagnostic? {
        switch self {
        case .apply:
            return nil
        case .applyAndRetry(_, _, _, let diagnostic),
             .retry(_, _, _, let diagnostic),
             .holdCurrent(_, let diagnostic),
             .unavailable(_, let diagnostic):
            return diagnostic
        }
    }
}

private struct SurfaceReadPlanDiagnostic {
    let kind: SurfaceReadPlanDiagnosticKind
    let event: String
    let surface: SuggestionSurfaceState
    let previousSurface: SuggestionSurfaceState?
    let reason: String?
}

private enum SurfaceReadPlanDiagnosticKind {
    case surfaceDecision
    case geometryDecision
    case surfaceProofPlacement
    case surfaceProofGeometry
}

enum RuntimeSurfaceContractsReadResult<Contracts> {
    case available(Contracts)
    case unavailable(
        allowsFirstSurfaceAcquisitionRetry: Bool,
        reason: String
    )
}

@MainActor
final class RuntimeAutocompleteCoordinator<Root, Pipeline: RuntimeAutocompletePipeline> {
    typealias Contracts = SurfaceContracts<Pipeline.ProductContract>

    private let pipeline: Pipeline
    private let diagnosticNamespace: String
    private let appBundleId: String?
    private let appBundleIdProvider: (@MainActor () -> String?)?
    private let rootProvider: @MainActor (pid_t) -> Root?
    private let activeProcessIdentifier: @MainActor () -> pid_t?
    private let hostObservationIsCurrent:
        @MainActor (pid_t) -> Bool
    private let contractsReader:
        @MainActor (Root?, UInt64) async -> RuntimeSurfaceContractsReadResult<Contracts>
    private let suggestionSurfaceReader: @MainActor (Root?, UInt64) -> SuggestionSurfaceState?
    private let contractsDiagnosticFields: (Contracts) -> [String: String]
    private let makeRevisionId: @MainActor () -> UInt64
    private let resetRuntime: @MainActor (String?, String) async -> Void
    private let refreshDidComplete: @MainActor (pid_t, String) async -> Void
    /// Host adapters may report a larger proven observation interval, but they
    /// cannot select a less patient autocomplete experience than the common
    /// settlement policy.
    private let defaultRefreshDelayNanoseconds: UInt64
    private let firstSurfaceAcquisitionRetryLimit: Int
    private let viewportFullContextRecoveryQuietPeriodNanoseconds:
        UInt64

    private var pendingRefresh: PendingRuntimeAutocompleteRefresh?
    private var pendingViewportFullContextRecovery:
        PendingViewportFullContextRecovery?
    private var pendingWritingProjectionLeaseRevalidation:
        PendingWritingProjectionLeaseRevalidation?
    private var writingProjectionLeaseHostObservationRecheckTask:
        Task<Void, Never>?
    private var writingProjectionLeaseActiveProcessRecheck:
        PendingWritingProjectionLeaseActiveProcessRecheck?
    private var nextPendingRefreshId: UInt64
    private var refreshGeneration: UInt64
    private var displaySettlementRetryState: DisplaySettlementRetryState?
    private var pretypingWritingContextValidation:
        (
            processIdentifier: pid_t,
            validate: @MainActor () -> Bool
        )?

    init(
        pipeline: Pipeline,
        diagnosticNamespace: String,
        appBundleId: String?,
        appBundleIdProvider: (@MainActor () -> String?)? = nil,
        rootProvider: @escaping @MainActor (pid_t) -> Root?,
        activeProcessIdentifier: @escaping @MainActor () -> pid_t?,
        hostObservationIsCurrent:
            @escaping @MainActor (pid_t) -> Bool = {
                _ in true
            },
        contractsReader:
            @escaping @MainActor (Root?, UInt64) async -> RuntimeSurfaceContractsReadResult<Contracts>,
        suggestionSurfaceReader: @escaping @MainActor (Root?, UInt64) -> SuggestionSurfaceState?,
        contractsDiagnosticFields: @escaping (Contracts) -> [String: String],
        makeRevisionId: @escaping @MainActor () -> UInt64,
        resetRuntime: @escaping @MainActor (String?, String) async -> Void,
        refreshDidComplete: @escaping @MainActor (pid_t, String) async -> Void = { _, _ in },
        defaultRefreshDelayNanoseconds: UInt64,
        firstSurfaceAcquisitionRetryLimit: Int = 0
    ) {
        self.pipeline = pipeline
        self.diagnosticNamespace = diagnosticNamespace
        self.appBundleId = appBundleId
        self.appBundleIdProvider = appBundleIdProvider
        self.rootProvider = rootProvider
        self.activeProcessIdentifier = activeProcessIdentifier
        self.hostObservationIsCurrent =
            hostObservationIsCurrent
        self.contractsReader = contractsReader
        self.suggestionSurfaceReader = suggestionSurfaceReader
        self.contractsDiagnosticFields = contractsDiagnosticFields
        self.makeRevisionId = makeRevisionId
        self.resetRuntime = resetRuntime
        self.refreshDidComplete = refreshDidComplete
        let commonSettlementPolicy = AutocompleteSurfaceSettlementPolicy.premium
        self.defaultRefreshDelayNanoseconds = max(
            defaultRefreshDelayNanoseconds,
            commonSettlementPolicy.minimumRetryDelayNanoseconds
        )
        self.firstSurfaceAcquisitionRetryLimit = max(
            max(0, firstSurfaceAcquisitionRetryLimit),
            commonSettlementPolicy.firstSurfaceAcquisitionRetryLimit
        )
        self.viewportFullContextRecoveryQuietPeriodNanoseconds =
            commonSettlementPolicy
                .viewportFullContextRecoveryQuietPeriodNanoseconds
        self.pendingViewportFullContextRecovery = nil
        self.pendingWritingProjectionLeaseRevalidation = nil
        self.writingProjectionLeaseHostObservationRecheckTask = nil
        self.writingProjectionLeaseActiveProcessRecheck = nil
        self.nextPendingRefreshId = 1
        self.refreshGeneration = 1
        self.displaySettlementRetryState = nil
        self.pretypingWritingContextValidation = nil
        pipeline.setWritingProjectionLeaseExpirationHandler {
            [weak self] requirement in
            self?.writingProjectionLeaseDidExpire(
                requirement: requirement
            )
        }
    }

    var currentSurfaceProof: SuggestionSurfaceState? {
        pipeline.currentSurfaceProof
    }

    #if DEBUG
    var displaySettlementRetryStateForValidation:
        DisplaySettlementRetryState? {
        displaySettlementRetryState
    }
    #endif

    func cancelPendingRefresh() {
        cancelPendingViewportFullContextRecovery()
        advanceRefreshGeneration()
        pendingRefresh?.task.cancel()
        pendingRefresh = nil
        displaySettlementRetryState = nil
    }

    private func writingProjectionLeaseDidExpire(
        requirement: WritingProjectionLeaseRevalidationRequirement
    ) {
        guard pipeline.writingProjectionLeaseRevalidationIsRequired(
                  requirement
              ) else {
            record(
                "\(refreshEventPrefix).stableWritingProjectionLeaseExpirationSkipped",
                fields: [
                    "surfaceID": requirement.surfaceID,
                    "activeProcessIdentifier": activeProcessIdentifier().map(String.init) ?? "nil",
                    "currentSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                    "preferredReadScope": pipeline.preferredReadScope.rawValue,
                    "requirementGeneration":
                        String(requirement.generation),
                ]
            )
            return
        }

        guard let processIdentifier = activeProcessIdentifier() else {
            scheduleWritingProjectionLeaseFailClosedWithoutProcess(
                requirement,
                firstSurfaceAcquisitionRetryCount: 0
            )
            return
        }

        writingProjectionLeaseActiveProcessRecheck?.task.cancel()
        writingProjectionLeaseActiveProcessRecheck = nil
        let preservedRetryCount: Int
        if let pending = pendingWritingProjectionLeaseRevalidation,
           pending.hasSameIdentity(
               requirement: requirement,
               processIdentifier: processIdentifier
           ) {
            preservedRetryCount =
                pending.firstSurfaceAcquisitionRetryCount
        } else {
            preservedRetryCount = 0
        }
        pendingWritingProjectionLeaseRevalidation =
            PendingWritingProjectionLeaseRevalidation(
                requirement: requirement,
                processIdentifier: processIdentifier,
                firstSurfaceAcquisitionRetryCount:
                    preservedRetryCount
            )
        writingProjectionLeaseHostObservationRecheckTask?.cancel()
        writingProjectionLeaseHostObservationRecheckTask = nil
        resumePendingWritingProjectionLeaseRevalidationIfNeeded()
    }

    func resumePendingWritingProjectionLeaseRevalidationIfNeeded(
        processIdentifier: pid_t
    ) {
        guard let pendingWritingProjectionLeaseRevalidation else {
            return
        }
        guard pendingWritingProjectionLeaseRevalidation
            .processIdentifier == processIdentifier else {
            if activeProcessIdentifier() !=
                pendingWritingProjectionLeaseRevalidation
                    .processIdentifier {
                clearPendingWritingProjectionLeaseRevalidation(
                    ifMatching:
                        pendingWritingProjectionLeaseRevalidation
                )
            }
            return
        }
        resumePendingWritingProjectionLeaseRevalidationIfNeeded()
    }

    private func resumePendingWritingProjectionLeaseRevalidationIfNeeded() {
        guard let pending =
                pendingWritingProjectionLeaseRevalidation else {
            return
        }
        guard pipeline.writingProjectionLeaseRevalidationIsRequired(
                  pending.requirement
              ),
              activeProcessIdentifier() == pending.processIdentifier else {
            clearPendingWritingProjectionLeaseRevalidation(
                ifMatching: pending
            )
            return
        }
        guard hostObservationIsCurrent(pending.processIdentifier) else {
            scheduleWritingProjectionLeaseHostObservationRecheck(
                pending
            )
            return
        }

        writingProjectionLeaseHostObservationRecheckTask?.cancel()
        writingProjectionLeaseHostObservationRecheckTask = nil
        if let pendingRefresh,
           pendingRefresh.isExecuting,
           pendingRefresh.processIdentifier == pending.processIdentifier {
            record(
                "\(refreshEventPrefix).stableWritingProjectionLeaseRevalidationHeld",
                fields: [
                    "surfaceID": pending.requirement.surfaceID,
                    "processIdentifier":
                        String(pending.processIdentifier),
                    "requirementGeneration":
                        String(pending.requirement.generation),
                    "executingRefreshID": String(pendingRefresh.id),
                    "executingReadIntent":
                        pendingRefresh.readIntent.rawValue,
                ]
            )
            return
        }

        record(
            "\(refreshEventPrefix).stableWritingProjectionLeaseRevalidationRequested",
            fields: [
                "surfaceID": pending.requirement.surfaceID,
                "processIdentifier":
                    String(pending.processIdentifier),
                "requirementGeneration":
                    String(pending.requirement.generation),
            ]
        )
        scheduleRefresh(
            processIdentifier: pending.processIdentifier,
            reason: "stableWritingProjectionLeaseExpired",
            purpose: .fullContextRecovery,
            readIntent: .fullContext,
            writingProjectionLeaseRevalidationRequirement:
                pending.requirement
        )
    }

    private func scheduleWritingProjectionLeaseHostObservationRecheck(
        _ pending: PendingWritingProjectionLeaseRevalidation
    ) {
        guard writingProjectionLeaseHostObservationRecheckTask == nil else {
            return
        }
        writingProjectionLeaseHostObservationRecheckTask = Task {
            @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled,
                  let self,
                  self.pendingWritingProjectionLeaseRevalidation ==
                      pending else {
                return
            }
            self.writingProjectionLeaseHostObservationRecheckTask = nil
            guard self.pipeline
                .writingProjectionLeaseRevalidationIsRequired(
                    pending.requirement
                ),
                self.activeProcessIdentifier() ==
                    pending.processIdentifier else {
                self.clearPendingWritingProjectionLeaseRevalidation(
                    ifMatching: pending
                )
                return
            }
            if self.hostObservationIsCurrent(
                pending.processIdentifier
            ) {
                self.resumePendingWritingProjectionLeaseRevalidationIfNeeded()
                return
            }

            self.clearPendingWritingProjectionLeaseRevalidation(
                ifMatching: pending
            )
            self.record(
                "\(self.refreshEventPrefix).stableWritingProjectionLeaseExpiredSurfaceCleared",
                fields: [
                    "surfaceID": pending.requirement.surfaceID,
                    "processIdentifier":
                        String(pending.processIdentifier),
                    "requirementGeneration":
                        String(pending.requirement.generation),
                    "reason": "hostObservationNotCurrent",
                ]
            )
            await self.resetRuntime(
                pending.requirement.surfaceID,
                "stableWritingProjectionLeaseExpiredHostObservationNotCurrent"
            )
            self.restoreWritingProjectionLeaseRevalidationOwnershipIfNeeded(
                pending.requirement,
                firstSurfaceAcquisitionRetryCount:
                    pending.firstSurfaceAcquisitionRetryCount
            )
        }
    }

    private func scheduleWritingProjectionLeaseFailClosedWithoutProcess(
        _ requirement: WritingProjectionLeaseRevalidationRequirement,
        firstSurfaceAcquisitionRetryCount: Int
    ) {
        if let pending = pendingWritingProjectionLeaseRevalidation {
            clearPendingWritingProjectionLeaseRevalidation(
                ifMatching: pending
            )
        }
        writingProjectionLeaseActiveProcessRecheck?.task.cancel()
        let task = Task {
            @MainActor [weak self] in
            await Task.yield()
            guard let self,
                  self.writingProjectionLeaseActiveProcessRecheck?
                    .requirement == requirement else {
                return
            }
            guard !Task.isCancelled,
                  self.pipeline
                    .writingProjectionLeaseRevalidationIsRequired(
                        requirement
                    ) else {
                self.writingProjectionLeaseActiveProcessRecheck = nil
                return
            }
            self.writingProjectionLeaseActiveProcessRecheck = nil
            if let processIdentifier = self.activeProcessIdentifier() {
                self.pendingWritingProjectionLeaseRevalidation =
                    PendingWritingProjectionLeaseRevalidation(
                        requirement: requirement,
                        processIdentifier: processIdentifier,
                        firstSurfaceAcquisitionRetryCount:
                            firstSurfaceAcquisitionRetryCount
                    )
                self.resumePendingWritingProjectionLeaseRevalidationIfNeeded()
                return
            }
            self.record(
                "\(self.refreshEventPrefix).stableWritingProjectionLeaseExpiredSurfaceCleared",
                fields: [
                    "surfaceID": requirement.surfaceID,
                    "processIdentifier": "nil",
                    "requirementGeneration":
                        String(requirement.generation),
                    "reason": "activeProcessUnavailable",
                ]
            )
            await self.resetRuntime(
                requirement.surfaceID,
                "stableWritingProjectionLeaseExpiredActiveProcessUnavailable"
            )
            self.restoreWritingProjectionLeaseRevalidationOwnershipIfNeeded(
                requirement,
                firstSurfaceAcquisitionRetryCount:
                    firstSurfaceAcquisitionRetryCount
            )
        }
        writingProjectionLeaseActiveProcessRecheck =
            PendingWritingProjectionLeaseActiveProcessRecheck(
                requirement: requirement,
                firstSurfaceAcquisitionRetryCount:
                    firstSurfaceAcquisitionRetryCount,
                task: task
            )
    }

    private func clearPendingWritingProjectionLeaseRevalidation(
        ifMatching pending:
            PendingWritingProjectionLeaseRevalidation
    ) {
        guard pendingWritingProjectionLeaseRevalidation == pending else {
            return
        }
        pendingWritingProjectionLeaseRevalidation = nil
        writingProjectionLeaseHostObservationRecheckTask?.cancel()
        writingProjectionLeaseHostObservationRecheckTask = nil
    }

    private func restoreWritingProjectionLeaseRevalidationOwnershipIfNeeded(
        _ requirement: WritingProjectionLeaseRevalidationRequirement,
        firstSurfaceAcquisitionRetryCount: Int
    ) {
        guard pipeline.writingProjectionLeaseRevalidationIsRequired(
            requirement
        ) else {
            return
        }
        guard let processIdentifier = activeProcessIdentifier() else {
            scheduleWritingProjectionLeaseFailClosedWithoutProcess(
                requirement,
                firstSurfaceAcquisitionRetryCount:
                    firstSurfaceAcquisitionRetryCount
            )
            return
        }
        pendingWritingProjectionLeaseRevalidation =
            PendingWritingProjectionLeaseRevalidation(
                requirement: requirement,
                processIdentifier: processIdentifier,
                firstSurfaceAcquisitionRetryCount:
                    firstSurfaceAcquisitionRetryCount
            )
        resumePendingWritingProjectionLeaseRevalidationIfNeeded()
    }

    private func effectiveWritingProjectionLeaseRevalidationRequirement(
        explicitRequirement:
            WritingProjectionLeaseRevalidationRequirement?,
        processIdentifier: pid_t,
        readScope: AutocompleteReadScope
    ) -> WritingProjectionLeaseRevalidationRequirement? {
        guard readScope == .fullContext else { return nil }
        if let explicitRequirement {
            return explicitRequirement
        }
        guard let pending = pendingWritingProjectionLeaseRevalidation,
              pending.processIdentifier == processIdentifier,
              pipeline.writingProjectionLeaseRevalidationIsRequired(
                pending.requirement
              ) else {
            return nil
        }
        return pending.requirement
    }

    /// First-surface recovery progress belongs to the exact lease obligation,
    /// not to whichever refresh reason happens to carry it. Generic refreshes
    /// that inherit an obligation therefore inherit its canonical progress,
    /// while an explicit different obligation can never borrow that count.
    private func effectiveFirstSurfaceAcquisitionRetryCount(
        requestedCount: Int,
        requestedRequirement:
            WritingProjectionLeaseRevalidationRequirement?,
        effectiveRequirement:
            WritingProjectionLeaseRevalidationRequirement?,
        processIdentifier: pid_t
    ) -> Int {
        guard let effectiveRequirement else {
            return requestedCount
        }
        if let pending = pendingWritingProjectionLeaseRevalidation,
           pending.hasSameIdentity(
               requirement: effectiveRequirement,
               processIdentifier: processIdentifier
           ),
           pipeline.writingProjectionLeaseRevalidationIsRequired(
               effectiveRequirement
           ) {
            return pending.firstSurfaceAcquisitionRetryCount
        }
        return requestedRequirement == effectiveRequirement
            ? requestedCount
            : 0
    }

    @discardableResult
    private func preserveFirstSurfaceAcquisitionRetryProgress(
        _ count: Int,
        requirement:
            WritingProjectionLeaseRevalidationRequirement?,
        processIdentifier: pid_t
    ) -> Int {
        guard let requirement,
              var pending =
                pendingWritingProjectionLeaseRevalidation,
              pending.hasSameIdentity(
                  requirement: requirement,
                  processIdentifier: processIdentifier
              ),
              pipeline.writingProjectionLeaseRevalidationIsRequired(
                  requirement
              ) else {
            return count
        }
        pending.firstSurfaceAcquisitionRetryCount = max(
            pending.firstSurfaceAcquisitionRetryCount,
            count
        )
        pendingWritingProjectionLeaseRevalidation = pending
        return pending.firstSurfaceAcquisitionRetryCount
    }

    func scheduleRefresh(
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming = .normal,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason? = nil,
        readIntent: RuntimeAutocompleteRefreshReadIntent = .pipelinePreferred,
        firstSurfaceAcquisitionRetryCount: Int = 0,
        hostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState? = nil,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        writingProjectionLeaseRevalidationRequirement:
            WritingProjectionLeaseRevalidationRequirement? = nil
    ) {
        if fullContextRecoveryObligation == nil {
            switch purpose {
            case .textMutation, .acceptance:
                cancelPendingViewportFullContextRecovery()
            case .surfaceProof,
                 .textSettlement,
                 .placementSettlement,
                 .geometrySettlement,
                 .fullContextRecovery,
                 .retry:
                break
            }
        }
        if fullContextRecoveryObligation != nil,
           let pendingRefresh,
           !pendingRefresh.isExecuting,
           pendingRefresh.processIdentifier == processIdentifier,
           pendingRefresh.surfaceProofReason == .viewportChanged,
           pendingRefresh.readIntent == .surfaceOnly {
            record(
                "\(refreshEventPrefix).viewportFullContextRecoveryHeld",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "pendingRefreshID": String(pendingRefresh.id),
                    "obligationID":
                        fullContextRecoveryObligation.map {
                            String($0.id)
                        } ?? "nil",
                    "heldReason":
                        "newerViewportPlacementReadPending",
                ]
            )
            return
        }
        let incomingEffectiveReadScope = readIntent.effectiveScope(
            preferred: pipeline.preferredReadScope,
            hasPreviousSurface: pipeline.currentSurfaceProof != nil
        )
        let incomingWritingProjectionLeaseRevalidationRequirement =
            self.effectiveWritingProjectionLeaseRevalidationRequirement(
                explicitRequirement:
                    writingProjectionLeaseRevalidationRequirement,
                processIdentifier: processIdentifier,
                readScope: incomingEffectiveReadScope
            )
        let pairedDeferredIncomingFirstSurfaceAcquisitionRetryCount =
            effectiveFirstSurfaceAcquisitionRetryCount(
                requestedCount: firstSurfaceAcquisitionRetryCount,
                requestedRequirement:
                    writingProjectionLeaseRevalidationRequirement,
                effectiveRequirement:
                    incomingWritingProjectionLeaseRevalidationRequirement,
                processIdentifier: processIdentifier
            )
        let pairedDeferredIncomingHostTextMutationReadRetryState =
            writingProjectionLeaseRevalidationRequirement ==
                incomingWritingProjectionLeaseRevalidationRequirement
                ? hostTextMutationReadRetryState
                : nil
        let delayDecision = RuntimeAutocompleteRefreshDelayPolicy.decision(
            currentDisplaySettlementState:
                displaySettlementRetryState,
            purpose: purpose,
            timing: timing,
            processIdentifier: processIdentifier,
            defaultDelayNanoseconds:
                defaultRefreshDelayNanoseconds
        )
        let delayNanoseconds = max(
            delayDecision.delayNanoseconds,
            hostTextMutationReadRetryState != nil
                ? defaultRefreshDelayNanoseconds
                : 0
        )
        let displaySettlementRetryAttempt =
            delayDecision.nextDisplaySettlementState?.attempt
        let uncommittedSettlementDiagnosticFields =
            displaySettlementSchedulingDiagnosticFields(
                delayDecision,
                committed: false
            )
        let priority = purpose.priority
        if let pendingRefresh,
           shouldDeferUntilExecutingFirstSurfaceAcquisitionCompletes(
            pendingRefresh,
            processIdentifier: processIdentifier,
            purpose: purpose
           ) {
            let incomingDeferredRefresh = DeferredRuntimeAutocompleteRefresh(
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                timing: timing,
                surfaceProofReason: surfaceProofReason,
                readIntent: readIntent,
                firstSurfaceAcquisitionRetryCount:
                    pairedDeferredIncomingFirstSurfaceAcquisitionRetryCount,
                hostTextMutationReadRetryState:
                    pairedDeferredIncomingHostTextMutationReadRetryState,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation,
                writingProjectionLeaseRevalidationRequirement:
                    incomingWritingProjectionLeaseRevalidationRequirement
            )
            let mergedDeferredRefresh = mergeDeferredRefresh(
                existing: pendingRefresh.deferredRefresh,
                incoming: incomingDeferredRefresh
            )
            self.pendingRefresh?.deferredRefresh = mergedDeferredRefresh
            recordRefreshCoalesced(
                pendingRefresh,
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                timing: timing,
                delayNanoseconds: delayNanoseconds,
                priority: priority,
                surfaceProofReason: surfaceProofReason,
                firstSurfaceAcquisitionRetryCount:
                    pairedDeferredIncomingFirstSurfaceAcquisitionRetryCount,
                extraFields: [
                    "deferredUntilCurrentCompletes": RuntimePipelineDiagnostics.bool(true),
                    "incomingReadIntent": readIntent.rawValue,
                    "effectiveReadIntent": mergedDeferredRefresh.readIntent.rawValue,
                ].merging(
                    uncommittedSettlementDiagnosticFields
                ) { fields, _ in fields }
            )
            return
        }
        let mergedReadIntent: RuntimeAutocompleteRefreshReadIntent
        if let pendingRefresh,
           pendingRefresh.processIdentifier == processIdentifier {
            mergedReadIntent = RuntimeAutocompleteRefreshMergePolicy.mergedReadIntent(
                existing: pendingRefresh.readIntent,
                incoming: readIntent
            )
        } else {
            mergedReadIntent = readIntent
        }
        let effectiveReadScope = mergedReadIntent.effectiveScope(
            preferred: pipeline.preferredReadScope,
            hasPreviousSurface: pipeline.currentSurfaceProof != nil
        )
        let effectiveWritingProjectionLeaseRevalidationRequirement =
            self.effectiveWritingProjectionLeaseRevalidationRequirement(
                explicitRequirement:
                    writingProjectionLeaseRevalidationRequirement,
                processIdentifier: processIdentifier,
                readScope: effectiveReadScope
            )
        let effectiveFirstSurfaceAcquisitionRetryCount =
            self.effectiveFirstSurfaceAcquisitionRetryCount(
                requestedCount: firstSurfaceAcquisitionRetryCount,
                requestedRequirement:
                    writingProjectionLeaseRevalidationRequirement,
                effectiveRequirement:
                    effectiveWritingProjectionLeaseRevalidationRequirement,
                processIdentifier: processIdentifier
            )
        let pairedIncomingHostTextMutationReadRetryState =
            writingProjectionLeaseRevalidationRequirement ==
                effectiveWritingProjectionLeaseRevalidationRequirement
                ? hostTextMutationReadRetryState
                : nil
        let mergedHostTextMutationReadRetryState =
            mergeHostTextMutationReadRetryState(
                existing: pendingRefresh?.processIdentifier ==
                    processIdentifier &&
                    pendingRefresh?
                        .writingProjectionLeaseRevalidationRequirement ==
                        effectiveWritingProjectionLeaseRevalidationRequirement
                    ? pendingRefresh?.hostTextMutationReadRetryState
                    : nil,
                incoming: pairedIncomingHostTextMutationReadRetryState
            )
        if let pendingRefresh,
            shouldPreservePendingRefresh(
            pendingRefresh,
            processIdentifier: processIdentifier,
            reason: reason,
            purpose: purpose,
            timing: timing,
            delayNanoseconds: delayNanoseconds,
            priority: priority,
            surfaceProofReason: surfaceProofReason,
            firstSurfaceAcquisitionRetryCount:
                effectiveFirstSurfaceAcquisitionRetryCount,
            hostTextMutationReadRetryState:
                mergedHostTextMutationReadRetryState,
            fullContextRecoveryObligation:
                fullContextRecoveryObligation,
            writingProjectionLeaseRevalidationRequirement:
                effectiveWritingProjectionLeaseRevalidationRequirement
           ) {
            self.pendingRefresh?.readIntent = mergedReadIntent
            self.pendingRefresh?
                .writingProjectionLeaseRevalidationRequirement =
                    effectiveWritingProjectionLeaseRevalidationRequirement
            if let fullContextRecoveryObligation {
                switch pendingRefresh.purpose {
                case .surfaceProof,
                     .textSettlement,
                     .placementSettlement,
                     .geometrySettlement,
                     .fullContextRecovery,
                     .retry:
                    self.pendingRefresh?
                        .fullContextRecoveryObligation =
                            fullContextRecoveryObligation
                case .textMutation, .acceptance:
                    break
                }
            }
            recordRefreshCoalesced(
                pendingRefresh,
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                timing: timing,
                delayNanoseconds: delayNanoseconds,
                priority: priority,
                surfaceProofReason: surfaceProofReason,
                firstSurfaceAcquisitionRetryCount:
                    effectiveFirstSurfaceAcquisitionRetryCount,
                extraFields: [
                    "deferredUntilCurrentCompletes": RuntimePipelineDiagnostics.bool(false),
                    "incomingReadIntent": readIntent.rawValue,
                    "effectiveReadIntent": mergedReadIntent.rawValue,
                    "effectiveFullContextRecoveryObligationID":
                        self.pendingRefresh?
                            .fullContextRecoveryObligation.map {
                                String($0.id)
                            } ?? "nil",
                ].merging(
                    uncommittedSettlementDiagnosticFields
                ) { fields, _ in fields }
            )
            return
        }

        let replacedRefresh = pendingRefresh
        replacedRefresh?.task.cancel()
        advanceRefreshGeneration()
        // Delay selection is prospective. Commit its settlement transition
        // only after this request has won pending-refresh selection and will
        // receive a distinct scheduled execution.
        displaySettlementRetryState =
            delayDecision.nextDisplaySettlementState
        let committedSettlementDiagnosticFields =
            displaySettlementSchedulingDiagnosticFields(
                delayDecision,
                committed: true
            )
        let generation = refreshGeneration
        let refreshId = nextPendingRefreshId
        nextPendingRefreshId += 1
        let task = Task { [weak self] in
            guard let self else { return }
            let effectiveFullContextRecoveryObligation =
                self.pendingRefresh?.id == refreshId
                    ? self.pendingRefresh?
                        .fullContextRecoveryObligation
                    : nil
            let hostTextMutationReadRetryGeneration =
                mergedHostTextMutationReadRetryState.map {
                    String($0.capturedGeneration)
                } ?? "nil"
            let hostTextMutationReadRetryAttempt =
                mergedHostTextMutationReadRetryState.map {
                    String($0.attempt)
                } ?? "nil"
            let displaySettlementRetryAttemptDescription =
                displaySettlementRetryAttempt.map {
                    String($0)
                } ?? "nil"
            var scheduledFields: [String: String] = [
                "processIdentifier": String(processIdentifier),
                "reason": reason,
                "purpose": purpose.diagnosticDescription,
                "delayMs": String(Double(delayNanoseconds) / 1_000_000),
                "waitMode": delayNanoseconds == 0 ? "nextTurn" : "wallClock",
                "timing": timing.rawValue,
                "priority": priority.diagnosticDescription,
                "generation": String(generation),
                "surfaceProofReason": surfaceProofReason?.rawValue ?? "nil",
                "readIntent": mergedReadIntent.rawValue,
                "firstSurfaceAcquisitionRetryCount":
                    String(effectiveFirstSurfaceAcquisitionRetryCount),
                "firstSurfaceAcquisitionRetryLimit":
                    String(firstSurfaceAcquisitionRetryLimit),
                "hostTextMutationReadRetryGeneration":
                    hostTextMutationReadRetryGeneration,
                "hostTextMutationReadRetryAttempt":
                    hostTextMutationReadRetryAttempt,
                "displaySettlementRetryAttempt":
                    displaySettlementRetryAttemptDescription,
                "fullContextRecoveryObligationID":
                    effectiveFullContextRecoveryObligation.map {
                        String($0.id)
                    } ?? "nil",
            ]
            scheduledFields.merge(
                committedSettlementDiagnosticFields
            ) { fields, _ in fields }
            record(
                "\(refreshEventPrefix).scheduled",
                fields: scheduledFields
            )
            if delayNanoseconds == 0 {
                await Task.yield()
            } else {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled else { return }
            await self.runScheduledRefresh(
                id: refreshId,
                generation: generation,
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                firstSurfaceAcquisitionRetryCount:
                    effectiveFirstSurfaceAcquisitionRetryCount,
                hostTextMutationReadRetryState:
                    mergedHostTextMutationReadRetryState
            )
        }
        if let replacedRefresh {
            recordRefreshReplaced(
                replacedRefresh,
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                timing: timing,
                delayNanoseconds: delayNanoseconds,
                priority: priority,
                generation: generation,
                surfaceProofReason: surfaceProofReason,
                firstSurfaceAcquisitionRetryCount:
                    effectiveFirstSurfaceAcquisitionRetryCount,
                extraFields:
                    committedSettlementDiagnosticFields
            )
        }
        pendingRefresh = PendingRuntimeAutocompleteRefresh(
            id: refreshId,
            processIdentifier: processIdentifier,
            reason: reason,
            purpose: purpose,
            timing: timing,
            delayNanoseconds: delayNanoseconds,
            priority: priority,
            generation: generation,
            surfaceProofReason: surfaceProofReason,
            readIntent: mergedReadIntent,
            firstSurfaceAcquisitionRetryCount:
                effectiveFirstSurfaceAcquisitionRetryCount,
            hostTextMutationReadRetryState:
                mergedHostTextMutationReadRetryState,
            fullContextRecoveryObligation:
                fullContextRecoveryObligation,
            writingProjectionLeaseRevalidationRequirement:
                effectiveWritingProjectionLeaseRevalidationRequirement,
            task: task,
            isExecuting: false,
            deferredRefresh: nil
        )
    }

    func refreshVisibleSurfaceProof(
        processIdentifier: pid_t,
        reason: RuntimeSurfaceProofRefreshReason,
        shouldContinue callerShouldContinue:
            @escaping @MainActor () -> Bool = {
                true
            }
    ) async {
        let shouldContinue:
            @MainActor () -> Bool = {
            callerShouldContinue()
        }
        guard shouldContinue(),
              hostObservationIsCurrent(
                  processIdentifier
              ) else {
            return
        }
        if reason != .viewportChanged {
            cancelPendingViewportFullContextRecovery()
        }
        var preemptedPendingRefresh = false
        if let pendingRefresh {
            switch surfaceProofPendingRefreshDecision(
                for: pendingRefresh,
                processIdentifier: processIdentifier,
                reason: reason
            ) {
            case .skip(let skipReason):
                recordSurfaceProofPendingRefreshSkipped(
                    pendingRefresh,
                    processIdentifier: processIdentifier,
                    reason: reason,
                    skipReason: skipReason
                )
                return

            case .deferAfterPending(let deferReason):
                deferSurfaceProofRefreshAfterPending(
                    pendingRefresh,
                    processIdentifier: processIdentifier,
                    reason: reason,
                    deferReason: deferReason
                )
                return

            case .preempt(let preemptReason):
                recordSurfaceProofPendingRefreshPreempted(
                    pendingRefresh,
                    processIdentifier: processIdentifier,
                    reason: reason,
                    preemptReason: preemptReason
                )
                cancelPendingRefresh()
                preemptedPendingRefresh = true
            }
        }

        if pipeline.shouldDeferSurfaceProofRefreshForPendingTextMutation(),
           !shouldBypassPendingTextMutationDefer(
            reason: reason,
            preemptedPendingRefresh: preemptedPendingRefresh
           ) {
            record(
                "\(surfaceProofRefreshEventPrefix).skipped",
                fields: [
                    "reason": reason.rawValue,
                    "processIdentifier": String(processIdentifier),
                    "skippedReason": "pendingTextMutationRefresh",
                    "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                ]
            )
            return
        }
        if pipeline.shouldDeferSurfaceProofRefreshForPendingTextMutation() {
            record(
                "\(surfaceProofRefreshEventPrefix).pendingTextMutationDeferBypassed",
                fields: [
                    "reason": reason.rawValue,
                    "processIdentifier": String(processIdentifier),
                    "preemptedPendingRefresh": RuntimePipelineDiagnostics.bool(preemptedPendingRefresh),
                    "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                ]
            )
        }

        guard shouldContinue() else { return }
        await pipeline.beginSurfaceProofRefresh(
            shouldApply: shouldContinue
        )
        guard !Task.isCancelled, shouldContinue() else { return }

        guard let previousSurface = pipeline.currentSurfaceProof else {
            record(
                "\(surfaceProofRefreshEventPrefix).firstAcquisition",
                fields: [
                    "reason": reason.rawValue,
                    "processIdentifier": String(processIdentifier),
                ]
            )
            await refresh(
                processIdentifier: processIdentifier,
                reason: "surfaceProofRefreshFirstAcquisition",
                purpose: .surfaceProof,
                firstSurfaceAcquisitionRetryCount: 0,
                surfaceProofReason: reason,
                shouldContinue: shouldContinue
            )
            return
        }

        guard activeProcessIdentifier() == processIdentifier,
              let root = rootProvider(processIdentifier) else {
            record(
                "\(surfaceProofRefreshEventPrefix).rootMissing",
                fields: [
                    "reason": reason.rawValue,
                    "previousSurfaceID": previousSurface.surfaceID,
                    "activeProcessIdentifier": activeProcessIdentifier().map(String.init) ?? "nil",
                    "requestedProcessIdentifier": String(processIdentifier),
                ]
            )
            guard shouldContinue() else { return }
            await resetRuntime(previousSurface.surfaceID, "surfaceProofRefreshRootMissing")
            return
        }

        let nextRevisionId = makeRevisionId()
        let surfaceRead = readSuggestionSurface(
            from: root,
            revisionId: nextRevisionId,
            processIdentifier: processIdentifier,
            context: "surfaceProofRefresh"
        )
        guard !Task.isCancelled,
              shouldContinue(),
              hostObservationIsCurrent(
                  processIdentifier
              ) else {
            return
        }
        let surface: SuggestionSurfaceState?
        let surfaceCommitFence: RuntimeHostTextMutationCommitFence
        switch surfaceRead {
        case .completed(
            let completedSurface,
            let completedCommitFence
        ):
            surface = completedSurface
            surfaceCommitFence = completedCommitFence
        case .deferred(let deferral):
            scheduleHostTextMutationReadRetryIfNeeded(
                processIdentifier: processIdentifier,
                capturedGeneration:
                    deferral.capturedGeneration,
                currentRetryState: nil,
                reason: .surfaceProofRead,
                purpose: .surfaceProof,
                surfaceProofReason: reason
            )
            return
        }
        guard let surface else {
            record(
                "\(surfaceProofRefreshEventPrefix).surfaceMissing",
                fields: [
                    "reason": reason.rawValue,
                    "previousSurfaceID": previousSurface.surfaceID,
                    "revisionId": String(nextRevisionId),
                ]
            )
            let fullContextReadRequestGenerationBeforeMissingDecision = pipeline.fullContextReadRequestGeneration
            guard let decision = committedSurfaceRefreshDecision(
                await pipeline.surfaceReadMissingDecision(
                    clearSurfaceID: previousSurface.surfaceID,
                    reason: "surfaceProofRefreshSurfaceMissing",
                    commitFence: surfaceCommitFence,
                    shouldApply: shouldContinue
                ),
                processIdentifier: processIdentifier,
                commitFence: surfaceCommitFence,
                reason: .surfaceProofMissingDecision,
                purpose: .surfaceProof,
                surfaceProofReason: reason,
                shouldContinue: shouldContinue
            ) else {
                return
            }
            guard shouldContinue() else { return }
            if decision.action == .retry {
                guard shouldContinue() else { return }
                scheduleRefresh(
                    processIdentifier: processIdentifier,
                    reason: "surfaceProofRefreshSurfaceMissingRetry",
                    purpose: .textSettlement(
                        preservesStableWritingProjection: false
                    ),
                    timing: decision.retryTiming,
                    surfaceProofReason: reason
                )
            } else if decision.action == .surfaceProofUnavailable,
                      pipeline.fullContextReadRequestGeneration > fullContextReadRequestGenerationBeforeMissingDecision {
                record(
                    "\(surfaceProofRefreshEventPrefix).surfaceMissingFullContextEscalationRequested",
                    fields: [
                        "reason": reason.rawValue,
                        "previousSurfaceID": previousSurface.surfaceID,
                        "revisionId": String(nextRevisionId),
                        "escalationReason": "surfaceReadMissingRequestedFullContext",
                    ]
                )
                guard !Task.isCancelled else {
                    record(
                        "\(surfaceProofRefreshEventPrefix).surfaceMissingFullContextEscalationSkipped",
                        fields: [
                            "reason": reason.rawValue,
                            "previousSurfaceID": previousSurface.surfaceID,
                            "revisionId": String(nextRevisionId),
                            "skippedReason": "taskCancelledAfterRequest",
                        ]
                    )
                    return
                }
                guard shouldContinue() else {
                    record(
                        "\(surfaceProofRefreshEventPrefix).surfaceMissingFullContextEscalationSkipped",
                        fields: [
                            "reason": reason.rawValue,
                            "previousSurfaceID": previousSurface.surfaceID,
                            "revisionId": String(nextRevisionId),
                            "skippedReason": "staleGenerationAfterRequest",
                        ]
                    )
                    return
                }
                _ = await refresh(
                    processIdentifier: processIdentifier,
                    reason: "surfaceProofRefreshFullContextEscalation",
                    purpose: .fullContextRecovery,
                    firstSurfaceAcquisitionRetryCount: 0,
                    surfaceProofReason: reason,
                    allowsSurfaceOnlyFullContextEscalation: false,
                    fullContextRecoveryObligation:
                        pipeline.fullContextRecoveryObligation,
                    shouldContinue: shouldContinue
                )
            }
            return
        }

        if surface.surfaceID == previousSurface.surfaceID,
           surface.revisionId < previousSurface.revisionId {
            record(
                "\(surfaceProofRefreshEventPrefix).staleIgnored",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging([
                        "reason": reason.rawValue,
                        "currentRevisionId": String(previousSurface.revisionId),
                        "incomingRevisionId": String(surface.revisionId),
                    ]) { surface, _ in surface }
            )
            return
        }

        record(
            "\(surfaceProofRefreshEventPrefix).surfaceRead",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging([
                    "reason": reason.rawValue,
                    "previousSurfaceID": previousSurface.surfaceID,
                    "surfaceIDChanged": RuntimePipelineDiagnostics.bool(previousSurface.surfaceID != surface.surfaceID),
                    "draftChanged": RuntimePipelineDiagnostics.bool(
                        !SuggestionTextBytes.equals(
                            previousSurface.draft,
                            surface.draft
                        )
                    ),
                    "placementChanged": RuntimePipelineDiagnostics.bool(previousSurface.placement != surface.placement),
                ]) { surface, _ in surface }
        )

        let fullContextReadRequestGenerationBeforeTextMutationDecision =
            pipeline.fullContextReadRequestGeneration
        guard let textMutationDecision = committedSurfaceRefreshDecision(
            await pipeline.textMutationSurfaceReadDecision(
                for: surface,
                clearSurfaceID: previousSurface.surfaceID,
                reason: "surfaceProofTextMutationRead",
                commitFence: surfaceCommitFence,
                shouldApply: shouldContinue
            ),
            processIdentifier: processIdentifier,
            commitFence: surfaceCommitFence,
            reason: .surfaceProofTextDecision,
            purpose: .surfaceProof,
            surfaceProofReason: reason,
            shouldContinue: shouldContinue
        ) else {
            return
        }
        guard shouldContinue() else { return }
        guard await executeAcceptedSurfaceReadPlan(
            acceptedSurfaceReadPlan(
                for: textMutationDecision,
                retryReason: "surfaceProofTextMutationStaleRetry",
                retryPurpose: .textSettlement(
                    preservesStableWritingProjection: false
                ),
                applyBeforeRetry: false,
                diagnostic: SurfaceReadPlanDiagnostic(
                    kind: .surfaceDecision,
                    event: "textMutationStale",
                    surface: surface,
                    previousSurface: previousSurface,
                    reason: reason.rawValue
                )
            ),
            processIdentifier: processIdentifier,
            surfaceProofReason: reason,
            surfaceOnlyFullContextEscalationContext: SurfaceOnlyFullContextEscalationContext(
                previous: previousSurface,
                originalReason: reason.rawValue,
                originalPurpose: .surfaceProof,
                fullContextRefreshReason: "surfaceProofRefreshFullContextEscalation",
                fullContextRefreshPurpose: .fullContextRecovery,
                fullContextReadRequestGenerationBeforeApply:
                    fullContextReadRequestGenerationBeforeTextMutationDecision,
                allowsEscalation: true
            ),
            commitFence: surfaceCommitFence,
            hostTextMutationCommitRetryContext:
                HostTextMutationCommitRetryContext(
                    currentRetryState: nil,
                    reason: .surfaceProofApply,
                    purpose: .surfaceProof,
                    readIntent: .surfaceOnly,
                    firstSurfaceAcquisitionRetryCount: 0,
                    fullContextRecoveryObligation: nil,
                    writingProjectionLeaseRevalidationRequirement: nil
                ),
            shouldContinue: shouldContinue
        ) else {
            return
        }

        let fullContextReadRequestGenerationBeforePlacementDecision = pipeline.fullContextReadRequestGeneration
        guard let placementDecision = committedSurfaceRefreshDecision(
            await pipeline.placementReadinessDecision(
                for: surface,
                clearSurfaceID: previousSurface.surfaceID,
                reason: "surfaceProofPlacementReadiness",
                commitFence: surfaceCommitFence,
                shouldApply: shouldContinue
            ),
            processIdentifier: processIdentifier,
            commitFence: surfaceCommitFence,
            reason: .surfaceProofPlacementDecision,
            purpose: .surfaceProof,
            surfaceProofReason: reason,
            shouldContinue: shouldContinue
        ) else {
            return
        }
        guard shouldContinue() else { return }
        guard await executeAcceptedSurfaceReadPlan(
            acceptedSurfaceReadPlan(
                for: placementDecision,
                retryReason: "surfaceProofPlacementNotReadyRetry",
                retryPurpose:
                    .placementSettlement(beginsEpisode: true),
                applyBeforeRetry: true,
                diagnostic: SurfaceReadPlanDiagnostic(
                    kind: .surfaceProofPlacement,
                    event: "placementNotReady",
                    surface: surface,
                    previousSurface: previousSurface,
                    reason: nil
                )
            ),
            processIdentifier: processIdentifier,
            surfaceProofReason: reason,
            surfaceOnlyFullContextEscalationContext: SurfaceOnlyFullContextEscalationContext(
                previous: previousSurface,
                originalReason: reason.rawValue,
                originalPurpose: .surfaceProof,
                fullContextRefreshReason: "surfaceProofRefreshFullContextEscalation",
                fullContextRefreshPurpose: .fullContextRecovery,
                fullContextReadRequestGenerationBeforeApply: fullContextReadRequestGenerationBeforePlacementDecision,
                allowsEscalation: true
            ),
            commitFence: surfaceCommitFence,
            hostTextMutationCommitRetryContext:
                HostTextMutationCommitRetryContext(
                    currentRetryState: nil,
                    reason: .surfaceProofApply,
                    purpose: .surfaceProof,
                    readIntent: .surfaceOnly,
                    firstSurfaceAcquisitionRetryCount: 0,
                    fullContextRecoveryObligation: nil,
                    writingProjectionLeaseRevalidationRequirement: nil
                ),
            shouldContinue: shouldContinue
        ) else {
            return
        }

        let fullContextReadRequestGenerationBeforeGeometryDecision = pipeline.fullContextReadRequestGeneration
        guard let geometryDecision = committedSurfaceRefreshDecision(
            await pipeline.geometryStabilityDecision(
                previous: previousSurface,
                current: surface,
                clearSurfaceID: previousSurface.surfaceID,
                reason: "surfaceProofGeometryUnstable",
                commitFence: surfaceCommitFence,
                shouldApply: shouldContinue
            ),
            processIdentifier: processIdentifier,
            commitFence: surfaceCommitFence,
            reason: .surfaceProofGeometryDecision,
            purpose: .surfaceProof,
            surfaceProofReason: reason,
            shouldContinue: shouldContinue
        ) else {
            return
        }
        guard shouldContinue() else { return }
        guard await executeAcceptedSurfaceReadPlan(
            acceptedSurfaceReadPlan(
                for: geometryDecision,
                retryReason: "surfaceProofGeometryUnstableRetry",
                retryPurpose:
                    .geometrySettlement(beginsEpisode: true),
                applyBeforeRetry: false,
                diagnostic: SurfaceReadPlanDiagnostic(
                    kind: .surfaceProofGeometry,
                    event: "geometryUnstable",
                    surface: surface,
                    previousSurface: previousSurface,
                    reason: nil
                )
            ),
            processIdentifier: processIdentifier,
            surfaceProofReason: reason,
            surfaceOnlyFullContextEscalationContext: SurfaceOnlyFullContextEscalationContext(
                previous: previousSurface,
                originalReason: reason.rawValue,
                originalPurpose: .surfaceProof,
                fullContextRefreshReason: "surfaceProofRefreshFullContextEscalation",
                fullContextRefreshPurpose: .fullContextRecovery,
                fullContextReadRequestGenerationBeforeApply: fullContextReadRequestGenerationBeforeGeometryDecision,
                allowsEscalation: true
            ),
            commitFence: surfaceCommitFence,
            hostTextMutationCommitRetryContext:
                HostTextMutationCommitRetryContext(
                    currentRetryState: nil,
                    reason: .surfaceProofApply,
                    purpose: .surfaceProof,
                    readIntent: .surfaceOnly,
                    firstSurfaceAcquisitionRetryCount: 0,
                    fullContextRecoveryObligation: nil,
                    writingProjectionLeaseRevalidationRequirement: nil
                ),
            shouldContinue: shouldContinue
        ) else {
            return
        }

        guard shouldContinue() else { return }
        let fullContextReadRequestGenerationBeforeApply = pipeline.fullContextReadRequestGeneration
        let surfaceCommitted = await pipeline.refreshSurface(
            surface,
            stableWritingProjectionPolicy:
                RuntimeAutocompleteRefreshPurpose.surfaceProof
                    .stableWritingProjectionRefreshPolicy(
                        surfaceProofReason: reason
                    ),
            commitFence: surfaceCommitFence,
            shouldApply: shouldContinue
        )
        switch surfaceCommitted {
        case .committed:
            break
        case .hostTextMutationDeferred:
            guard !Task.isCancelled, shouldContinue() else {
                return
            }
            scheduleHostTextMutationReadRetryIfNeeded(
                processIdentifier: processIdentifier,
                capturedGeneration:
                    HostTextMutationCaptureFence.latestGeneration(
                        for: processIdentifier
                    ),
                currentRetryState: nil,
                reason: .surfaceProofCommit,
                purpose: .surfaceProof,
                surfaceProofReason: reason
            )
            return
        case .staleRuntimeGeneration:
            return
        }
        await requestSurfaceOnlyFullContextEscalationIfNeeded(
            after: surface,
            previous: previousSurface,
            fullContextReadRequestGenerationBeforeApply: fullContextReadRequestGenerationBeforeApply,
            processIdentifier: processIdentifier,
            originalReason: reason.rawValue,
            originalPurpose: .surfaceProof,
            fullContextRefreshReason: "surfaceProofRefreshFullContextEscalation",
            fullContextRefreshPurpose: .fullContextRecovery,
            surfaceProofReason: reason,
            allowsEscalation: true,
            shouldContinue: shouldContinue
        )
    }

    /// A host-specific focus transition can become provable only after the
    /// common mouse-focus acquisition has read the previous editor. Refresh
    /// the complete writing contract at that proven boundary so the first
    /// character never projects from another surface's context.
    @discardableResult
    func refreshPretypingWritingContext(
        processIdentifier: pid_t,
        reason: String,
        validateBeforeApply:
            @escaping @MainActor () -> Bool,
        shouldContinue: @escaping @MainActor () -> Bool = { true }
    ) async -> Bool {
        guard shouldContinue(),
              activeProcessIdentifier() == processIdentifier else {
            record(
                "\(refreshEventPrefix).pretypingWritingContextSkipped",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "reason": reason,
                    "skippedReason": "staleProcessOrGeneration",
                ]
            )
            return false
        }

        pretypingWritingContextValidation = (
            processIdentifier: processIdentifier,
            validate: validateBeforeApply
        )
        cancelPendingRefresh()
        let priorSurface = pipeline.currentSurfaceProof
        record(
            "\(refreshEventPrefix).pretypingWritingContextStarted",
            fields: [
                "processIdentifier": String(processIdentifier),
                "reason": reason,
                "hadPriorSurface":
                    RuntimePipelineDiagnostics.bool(priorSurface != nil),
                "priorDraftLength":
                    priorSurface.map { String($0.draft.count) } ?? "nil",
                "priorProofKind":
                    priorSurface.map { String(describing: $0.proofKind) } ??
                    "nil",
            ]
        )
        let applied = await refresh(
            processIdentifier: processIdentifier,
            reason: reason,
            purpose: .surfaceProof,
            firstSurfaceAcquisitionRetryCount: 0,
            readIntent: .fullContext,
            allowsSurfaceOnlyFullContextEscalation: false,
            shouldContinue: shouldContinue
        )
        let currentSurface = pipeline.currentSurfaceProof
        record(
            "\(refreshEventPrefix).pretypingWritingContextCompleted",
            fields: [
                "processIdentifier": String(processIdentifier),
                "reason": reason,
                "applied": RuntimePipelineDiagnostics.bool(applied),
                "hasCurrentSurface":
                    RuntimePipelineDiagnostics.bool(currentSurface != nil),
                "currentDraftLength":
                    currentSurface.map { String($0.draft.count) } ?? "nil",
                "currentProofKind":
                    currentSurface.map {
                        String(describing: $0.proofKind)
                    } ?? "nil",
            ]
        )
        return applied
    }

    func clearPretypingWritingContextValidation(
        processIdentifier: pid_t
    ) {
        guard pretypingWritingContextValidation?
            .processIdentifier == processIdentifier else {
            return
        }
        pretypingWritingContextValidation = nil
    }

    private func validatePretypingWritingContextBeforeApply(
        processIdentifier: pid_t,
        reason: String
    ) -> Bool {
        guard let validation = pretypingWritingContextValidation,
              validation.processIdentifier == processIdentifier else {
            return true
        }
        let isValid = validation.validate()
        if !isValid {
            record(
                "\(refreshEventPrefix).pretypingWritingContextValidationRejected",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "reason": reason,
                ]
            )
        }
        return isValid
    }

    func suggestionSurfaceForAcceptance(
        processIdentifier: pid_t
    ) -> SuggestionSurfaceState? {
        guard hostObservationIsCurrent(
            processIdentifier
        ) else {
            return nil
        }
        if let currentSurface = pipeline.currentSurfaceProof,
           canUseCurrentSurfaceForAcceptance(currentSurface) {
            return currentSurface
        }
        guard activeProcessIdentifier() == processIdentifier,
              let root = rootProvider(processIdentifier) else {
            return nil
        }
        return suggestionSurfaceForAcceptance(
            processIdentifier: processIdentifier,
            root: root
        )
    }

    func suggestionSurfaceForAcceptance(
        processIdentifier: pid_t,
        root: Root?
    ) -> SuggestionSurfaceState? {
        guard hostObservationIsCurrent(
            processIdentifier
        ) else {
            return nil
        }
        if let currentSurface = pipeline.currentSurfaceProof,
           canUseCurrentSurfaceForAcceptance(currentSurface) {
            return currentSurface
        }
        guard activeProcessIdentifier() == processIdentifier,
              let root else {
            return nil
        }
        let readResult = readSuggestionSurface(
            from: root,
            revisionId: makeRevisionId(),
            processIdentifier: processIdentifier,
            context: "acceptance"
        )
        guard hostObservationIsCurrent(
            processIdentifier
        ) else {
            return nil
        }
        switch readResult {
        case .completed(let surface, _):
            return surface
        case .deferred:
            return nil
        }
    }

    private func canUseCurrentSurfaceForAcceptance(
        _ surface: SuggestionSurfaceState
    ) -> Bool {
        switch surface.proofKind {
        case .projected:
            return true
        case .live:
            return surface.canInject && surface.placement != nil
        }
    }

    private var refreshEventPrefix: String {
        "runtimePipeline.\(diagnosticNamespace)Refresh"
    }

    private var surfaceProofRefreshEventPrefix: String {
        "runtimePipeline.\(diagnosticNamespace)SurfaceProofRefresh"
    }

    private func runScheduledRefresh(
        id refreshId: UInt64,
        generation: UInt64,
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        firstSurfaceAcquisitionRetryCount: Int,
        hostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState?
    ) async {
        guard let pendingRefresh,
              pendingRefresh.id == refreshId else {
            return
        }
        let readIntent = pendingRefresh.readIntent
        let fullContextRecoveryObligation =
            pendingRefresh.fullContextRecoveryObligation
        let writingProjectionLeaseRevalidationRequirement =
            pendingRefresh
                .writingProjectionLeaseRevalidationRequirement
        if let requirement =
                writingProjectionLeaseRevalidationRequirement,
           !pipeline.writingProjectionLeaseRevalidationIsRequired(
                requirement
           ) {
            record(
                "\(refreshEventPrefix).stableWritingProjectionLeaseRevalidationSkipped",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "reason": reason,
                    "surfaceID": requirement.surfaceID,
                    "requirementGeneration":
                        String(requirement.generation),
                    "skippedReason": "requirementNoLongerCurrent",
                ]
            )
            finishPendingRefresh(id: refreshId)
            return
        }
        if let obligation = fullContextRecoveryObligation,
           pipeline.fullContextRecoveryObligation != obligation {
            record(
                "\(refreshEventPrefix).fullContextRecoveryObligationSkipped",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "reason": reason,
                    "obligationID": String(obligation.id),
                    "obligationSurfaceID": obligation.surfaceID,
                    "skippedReason": "obligationNoLongerCurrent",
                ]
            )
            finishPendingRefresh(id: refreshId)
            return
        }
        self.pendingRefresh?.isExecuting = true
        // Keep this gate lifecycle-only. Browser currentness performs direct
        // AX reads at the host-read and publication boundaries inside
        // `refresh`; putting it in this widely reused closure multiplies the
        // same validation throughout one phase.
        let shouldContinue: @MainActor () -> Bool = { [weak self] in
            guard let self else { return false }
            return refreshGeneration == generation &&
                activeProcessIdentifier() == processIdentifier
        }
        let didApplySurfaceProof = await refresh(
            processIdentifier: processIdentifier,
            reason: reason,
            purpose: purpose,
            firstSurfaceAcquisitionRetryCount: firstSurfaceAcquisitionRetryCount,
            surfaceProofReason: surfaceProofReason,
            readIntent: readIntent,
            hostTextMutationReadRetryState:
                hostTextMutationReadRetryState,
            fullContextRecoveryObligation:
                fullContextRecoveryObligation,
            writingProjectionLeaseRevalidationRequirement:
                writingProjectionLeaseRevalidationRequirement,
            shouldContinue: shouldContinue
        )
        guard shouldContinue() else {
            record(
                "\(refreshEventPrefix).completionSkipped",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "reason": reason,
                    "skippedReason": "staleRefreshGeneration",
                    "generation": String(generation),
                    "currentGeneration": String(refreshGeneration),
                ]
            )
            finishPendingRefresh(id: refreshId)
            return
        }
        if didApplySurfaceProof {
            await refreshDidComplete(processIdentifier, reason)
        } else {
            record(
                "\(refreshEventPrefix).completionSkipped",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "reason": reason,
                    "skippedReason": "noAppliedSurfaceProof",
                    "generation": String(generation),
                ]
            )
        }
        finishPendingRefresh(id: refreshId)
    }

    @discardableResult
    private func refresh(
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        firstSurfaceAcquisitionRetryCount: Int,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason? = nil,
        readIntent: RuntimeAutocompleteRefreshReadIntent = .pipelinePreferred,
        allowsSurfaceOnlyFullContextEscalation: Bool = true,
        hostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState? = nil,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        writingProjectionLeaseRevalidationRequirement:
            WritingProjectionLeaseRevalidationRequirement? = nil,
        shouldContinue callerShouldContinue:
            @escaping @MainActor () -> Bool = {
                true
            }
    ) async -> Bool {
        // `rootProvider` is the pre-read host fence. The explicit currentness
        // check immediately after each host read is the publication fence.
        // Everything between those boundaries uses cheap lifecycle checks.
        let shouldContinue:
            @MainActor () -> Bool = {
            callerShouldContinue()
        }
        guard !Task.isCancelled else { return false }
        guard shouldContinue() else { return false }
        if let fullContextRecoveryObligation,
           pipeline.fullContextRecoveryObligation !=
                fullContextRecoveryObligation {
            record(
                "\(refreshEventPrefix).fullContextRecoveryObligationSkipped",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "reason": reason,
                    "obligationID":
                        String(fullContextRecoveryObligation.id),
                    "obligationSurfaceID":
                        fullContextRecoveryObligation.surfaceID,
                    "skippedReason":
                        "obligationNoLongerCurrentBeforeRead",
                ]
            )
            return false
        }
        let previousSuggestionSurface = pipeline.currentSurfaceProof
        let preferredReadScope = pipeline.preferredReadScope
        let requestedReadScope = readIntent.resolvedScope(preferred: preferredReadScope)
        let effectiveReadScope = readIntent.effectiveScope(
            preferred: preferredReadScope,
            hasPreviousSurface: previousSuggestionSurface != nil
        )
        let effectiveWritingProjectionLeaseRevalidationRequirement =
            self.effectiveWritingProjectionLeaseRevalidationRequirement(
                explicitRequirement:
                    writingProjectionLeaseRevalidationRequirement,
                processIdentifier: processIdentifier,
                readScope: effectiveReadScope
            )
        let effectiveFirstSurfaceAcquisitionRetryCount =
            self.effectiveFirstSurfaceAcquisitionRetryCount(
                requestedCount: firstSurfaceAcquisitionRetryCount,
                requestedRequirement:
                    writingProjectionLeaseRevalidationRequirement,
                effectiveRequirement:
                    effectiveWritingProjectionLeaseRevalidationRequirement,
                processIdentifier: processIdentifier
            )
        let effectiveHostTextMutationReadRetryState =
            writingProjectionLeaseRevalidationRequirement ==
                effectiveWritingProjectionLeaseRevalidationRequirement
                ? hostTextMutationReadRetryState
                : nil
        #if DEBUG
        var refreshSpanStatus = "notApplied"
        let refreshSpan = RuntimePipelineDiagnostics.beginSpan(
            "\(diagnosticNamespace)Refresh.read",
            appBundleId: currentAppBundleId,
            budgetMs: effectiveReadScope == .surfaceOnly ? 18 : 120,
            fields: [
                "processIdentifier": String(processIdentifier),
                "reason": reason,
                "purpose": purpose.diagnosticDescription,
                "readScope": effectiveReadScope.rawValue,
                "preferredReadScope": preferredReadScope.rawValue,
                "requestedReadScope": requestedReadScope.rawValue,
                "readIntent": readIntent.rawValue,
                "hasPreviousSurface": RuntimePipelineDiagnostics.bool(previousSuggestionSurface != nil),
                "firstSurfaceAcquisitionRetryCount": String(
                    effectiveFirstSurfaceAcquisitionRetryCount
                ),
                "fullContextRecoveryObligationID":
                    fullContextRecoveryObligation.map {
                        String($0.id)
                    } ?? "nil",
            ]
        )
        defer {
            refreshSpan.end(
                status: refreshSpanStatus,
                fields: [
                    "result": refreshSpanStatus,
                    "hasCurrentSurface": RuntimePipelineDiagnostics.bool(pipeline.currentSurfaceProof != nil),
                    "currentSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                ]
            )
        }
        #endif
        record(
            "\(refreshEventPrefix).started",
            fields: [
                "processIdentifier": String(processIdentifier),
                "reason": reason,
                "purpose": purpose.diagnosticDescription,
                "readScope": effectiveReadScope.rawValue,
                "preferredReadScope": preferredReadScope.rawValue,
                "requestedReadScope": requestedReadScope.rawValue,
                "readIntent": readIntent.rawValue,
                "hasPreviousSurface": RuntimePipelineDiagnostics.bool(previousSuggestionSurface != nil),
                "fullContextRecoveryObligationID":
                    fullContextRecoveryObligation.map {
                        String($0.id)
                    } ?? "nil",
            ]
        )
        guard activeProcessIdentifier() == processIdentifier,
              let root = rootProvider(processIdentifier) else {
            #if DEBUG
            refreshSpanStatus = "rootMissing"
            #endif
            record(
                "\(refreshEventPrefix).rootMissing",
                fields: [
                    "activeProcessIdentifier": activeProcessIdentifier().map { String($0) } ?? "nil",
                    "requestedProcessIdentifier": String(processIdentifier),
                ]
            )
            guard shouldContinue() else { return false }
            await resetRuntime(pipeline.currentSurfaceProof?.surfaceID, "\(diagnosticNamespace)RefreshRootMissing")
            return false
        }

        let nextRevisionId = makeRevisionId()
        guard !Task.isCancelled else { return false }
        guard shouldContinue() else { return false }
        if previousSuggestionSurface != nil,
           effectiveReadScope == .surfaceOnly {
            let applied = await refreshSurfaceOnly(
                processIdentifier: processIdentifier,
                root: root,
                revisionId: nextRevisionId,
                previousSuggestionSurface: previousSuggestionSurface,
                reason: reason,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                // Display retries suppress escalation while they are still
                // settling inside `executeAcceptedSurfaceReadPlan`. Once a
                // stable surface commits, recovery must remain eligible so
                // the next keystroke does not inherit a deferred host read.
                allowsFullContextEscalation:
                    allowsSurfaceOnlyFullContextEscalation,
                hostTextMutationReadRetryState:
                    effectiveHostTextMutationReadRetryState,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation ??
                        (
                            surfaceProofReason == .viewportChanged
                                ? pipeline
                                    .fullContextRecoveryObligation
                                : nil
                        ),
                shouldContinue: shouldContinue
            )
            #if DEBUG
            refreshSpanStatus = applied ? "appliedSurfaceOnly" : "notAppliedSurfaceOnly"
            #endif
            return applied
        }

        let fencedContractsRead = await readContracts(
            from: root,
            revisionId: nextRevisionId,
            processIdentifier: processIdentifier,
            context: "fullContext"
        )
        guard !Task.isCancelled,
              shouldContinue(),
              hostObservationIsCurrent(
                  processIdentifier
              ) else {
            return false
        }
        let contractsRead: RuntimeSurfaceContractsReadResult<Contracts>
        let contractsCommitFence: RuntimeHostTextMutationCommitFence
        switch fencedContractsRead {
        case .completed(
            let completedContractsRead,
            let completedCommitFence
        ):
            contractsRead = completedContractsRead
            contractsCommitFence = completedCommitFence
        case .deferred(let deferral):
            #if DEBUG
            refreshSpanStatus = "hostTextMutationReadDeferred"
            #endif
            scheduleHostTextMutationReadRetryIfNeeded(
                processIdentifier: processIdentifier,
                capturedGeneration:
                    deferral.capturedGeneration,
                currentRetryState:
                    effectiveHostTextMutationReadRetryState,
                reason: .hostRead,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                readIntent: readIntent,
                firstSurfaceAcquisitionRetryCount:
                    effectiveFirstSurfaceAcquisitionRetryCount,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation,
                writingProjectionLeaseRevalidationRequirement:
                    effectiveWritingProjectionLeaseRevalidationRequirement
            )
            return false
        }
        guard !Task.isCancelled, shouldContinue() else {
            return false
        }
        guard case .available(let contracts) = contractsRead else {
            let missingRead: (allowsFirstSurfaceAcquisitionRetry: Bool, reason: String)
            switch contractsRead {
            case .available:
                preconditionFailure("available contracts were handled by the guard")
            case .unavailable(let allowsFirstSurfaceAcquisitionRetry, let reason):
                missingRead = (allowsFirstSurfaceAcquisitionRetry, reason)
            }
            guard !Task.isCancelled else { return false }
            if missingRead.allowsFirstSurfaceAcquisitionRetry,
               shouldRetryFirstSurfaceAcquisition(
                previousSurface: previousSuggestionSurface,
                readScope: effectiveReadScope,
                purpose: purpose,
                retryCount: effectiveFirstSurfaceAcquisitionRetryCount
            ) {
                #if DEBUG
                refreshSpanStatus = "contractsMissingRetry"
                #endif
                let nextRetryCount =
                    preserveFirstSurfaceAcquisitionRetryProgress(
                        effectiveFirstSurfaceAcquisitionRetryCount + 1,
                        requirement:
                            effectiveWritingProjectionLeaseRevalidationRequirement,
                        processIdentifier: processIdentifier
                    )
                record(
                    "\(refreshEventPrefix).contractsMissing",
                    fields: [
                        "revisionId": String(nextRevisionId),
                        "decision": AutocompleteSurfaceRefreshAction.retry.diagnosticDescription,
                        "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                        "hasPendingTextMutationRead": RuntimePipelineDiagnostics.bool(
                            pipeline.hasPendingSurfaceTextMutationRead
                        ),
                        "retryReason": "firstSurfaceAcquisitionMissing",
                        "contractsReadReason": missingRead.reason,
                        "contractsReadDisposition": "retryableUnavailable",
                        "allowsFirstSurfaceAcquisitionRetry": "true",
                        "firstSurfaceAcquisitionRetryCount": String(
                            effectiveFirstSurfaceAcquisitionRetryCount
                        ),
                        "firstSurfaceAcquisitionRetryLimit": String(firstSurfaceAcquisitionRetryLimit),
                    ]
                )
                guard shouldContinue() else { return false }
                scheduleRefresh(
                    processIdentifier: processIdentifier,
                    reason: "firstSurfaceAcquisitionContractsMissingRetry",
                    purpose: .surfaceProof,
                    timing: .normal,
                    surfaceProofReason: surfaceProofReason,
                    readIntent: readIntent,
                    firstSurfaceAcquisitionRetryCount:
                        nextRetryCount,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation,
                    writingProjectionLeaseRevalidationRequirement:
                        effectiveWritingProjectionLeaseRevalidationRequirement
                )
                return false
            }
            if let requirement =
                    effectiveWritingProjectionLeaseRevalidationRequirement,
               firstSurfaceAcquisitionRetryIsExhausted(
                   previousSurface: previousSuggestionSurface,
                   readScope: effectiveReadScope,
                   retryCount: effectiveFirstSurfaceAcquisitionRetryCount
               ) {
                record(
                    "\(refreshEventPrefix).firstSurfaceAcquisitionRetryExhausted",
                    fields: [
                        "processIdentifier": String(processIdentifier),
                        "surfaceID": requirement.surfaceID,
                        "requirementGeneration":
                            String(requirement.generation),
                        "purpose": purpose.diagnosticDescription,
                        "readIntent": readIntent.rawValue,
                        "firstSurfaceAcquisitionRetryCount":
                            String(
                                effectiveFirstSurfaceAcquisitionRetryCount
                            ),
                        "firstSurfaceAcquisitionRetryLimit":
                            String(firstSurfaceAcquisitionRetryLimit),
                        "contractsReadReason": missingRead.reason,
                    ]
                )
                failClosedWritingProjectionLeaseRevalidationAfterFirstSurfaceAcquisitionRetry(
                    processIdentifier: processIdentifier,
                    requirement: requirement
                )
                return false
            }
            guard let decision = committedSurfaceRefreshDecision(
                await pipeline.surfaceReadMissingDecision(
                    clearSurfaceID:
                        pipeline.currentSurfaceProof?.surfaceID,
                    reason: "contractsMissing",
                    commitFence: contractsCommitFence,
                    shouldApply: shouldContinue
                ),
                processIdentifier: processIdentifier,
                commitFence: contractsCommitFence,
                currentRetryState:
                    effectiveHostTextMutationReadRetryState,
                reason: .contractsMissingDecision,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                readIntent: readIntent,
                firstSurfaceAcquisitionRetryCount:
                    effectiveFirstSurfaceAcquisitionRetryCount,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation,
                writingProjectionLeaseRevalidationRequirement:
                    effectiveWritingProjectionLeaseRevalidationRequirement,
                shouldContinue: shouldContinue
            ) else {
                return false
            }
            guard !Task.isCancelled else { return false }
            guard shouldContinue() else { return false }
            record(
                "\(refreshEventPrefix).contractsMissing",
                fields: [
                    "revisionId": String(nextRevisionId),
                    "decision": decision.diagnosticDescription,
                    "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                    "hasPendingTextMutationRead": RuntimePipelineDiagnostics.bool(
                        pipeline.hasPendingSurfaceTextMutationRead
                    ),
                    "firstSurfaceAcquisitionRetryCount": String(
                        effectiveFirstSurfaceAcquisitionRetryCount
                    ),
                    "firstSurfaceAcquisitionRetryLimit": String(firstSurfaceAcquisitionRetryLimit),
                    "contractsReadReason": missingRead.reason,
                    "contractsReadDisposition": missingRead
                        .allowsFirstSurfaceAcquisitionRetry
                        ? "retryableUnavailable"
                        : "definitiveUnavailable",
                    "allowsFirstSurfaceAcquisitionRetry": RuntimePipelineDiagnostics.bool(
                        missingRead.allowsFirstSurfaceAcquisitionRetry
                    ),
                ]
            )
            switch decision.action {
            case .proceed:
                #if DEBUG
                refreshSpanStatus = "contractsMissingProceedNoContracts"
                #endif
                break
            case .retry:
                #if DEBUG
                refreshSpanStatus = "contractsMissingRetry"
                #endif
                guard shouldContinue() else { return false }
                scheduleRefresh(
                    processIdentifier: processIdentifier,
                    reason: "contractsMissingRetry",
                    purpose: .textSettlement(
                        preservesStableWritingProjection:
                            purpose.preservesStableWritingProjection
                    ),
                    timing: decision.retryTiming,
                    surfaceProofReason: surfaceProofReason,
                    readIntent: readIntent,
                    firstSurfaceAcquisitionRetryCount:
                        effectiveFirstSurfaceAcquisitionRetryCount,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation,
                    writingProjectionLeaseRevalidationRequirement:
                        effectiveWritingProjectionLeaseRevalidationRequirement
                )
            case .holdCurrent:
                #if DEBUG
                refreshSpanStatus = "contractsMissingHoldCurrent"
                #endif
                break
            case .surfaceProofUnavailable:
                #if DEBUG
                refreshSpanStatus = "contractsMissingSurfaceProofUnavailable"
                #endif
                break
            }
            return false
        }

        record(
            "\(refreshEventPrefix).contractsRead",
            fields: contractsDiagnosticFields(contracts)
        )
        let contractsShouldApply: @MainActor () -> Bool = {
            shouldContinue() &&
                self.validatePretypingWritingContextBeforeApply(
                    processIdentifier: processIdentifier,
                    reason: reason
                )
        }
        guard contractsShouldApply() else {
            #if DEBUG
            refreshSpanStatus =
                "pretypingWritingContextValidationRejected"
            #endif
            return false
        }

        guard let surfaceReadPlan = await acceptedFullContractsSurfaceReadPlan(
            contracts.suggestionSurface,
            processIdentifier: processIdentifier,
            clearSurfaceID: pipeline.currentSurfaceProof?.surfaceID,
            previousSurface: previousSuggestionSurface,
            preservesStableWritingProjection:
                purpose.preservesStableWritingProjection,
            surfaceProofReason: surfaceProofReason,
            commitFence: contractsCommitFence,
            hostTextMutationCommitRetryContext:
                HostTextMutationCommitRetryContext(
                    currentRetryState:
                        effectiveHostTextMutationReadRetryState,
                    reason: .contractsSurfaceDecision,
                    purpose: purpose,
                    readIntent: readIntent,
                    firstSurfaceAcquisitionRetryCount:
                        effectiveFirstSurfaceAcquisitionRetryCount,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation,
                    writingProjectionLeaseRevalidationRequirement:
                        effectiveWritingProjectionLeaseRevalidationRequirement
                ),
            shouldContinue: contractsShouldApply
        ) else {
            #if DEBUG
            refreshSpanStatus = "surfaceReadRejected"
            #endif
            return false
        }

        let interaction = surfaceTextChangeInteraction(
            before: previousSuggestionSurface,
            after: contracts.suggestionSurface
        )
        if interaction != nil {
            record(
                "\(refreshEventPrefix).surfaceTextChanged",
                fields: RuntimePipelineDiagnostics.surfaceFields(contracts.suggestionSurface)
            )
        }
        if shouldDeferModelBearingFirstSurfaceAcquisition(
            previousSurface: previousSuggestionSurface,
            purpose: purpose
        ) {
            record(
                "\(refreshEventPrefix).modelBearingUpdateDeferred",
                fields: RuntimePipelineDiagnostics.surfaceFields(contracts.suggestionSurface)
                    .merging([
                        "reason": reason,
                        "deferredReason": pendingRefresh?.deferredRefresh?.reason ?? "nil",
                        "pendingRefreshID": pendingRefresh.map { String($0.id) } ?? "nil",
                    ]) { surface, _ in surface }
            )
            #if DEBUG
            refreshSpanStatus = "modelBearingUpdateDeferred"
            #endif
            // The executing first-acquisition read already owns a deferred,
            // newer refresh (normally the latest text mutation). Let
            // finishPendingRefresh run that higher-priority work. Scheduling a
            // placement retry here would replace the executing record and drop
            // its deferred refresh.
            return false
        }
        guard !Task.isCancelled else { return false }
        guard contractsShouldApply() else {
            #if DEBUG
            refreshSpanStatus =
                "pretypingWritingContextValidationRejected"
            #endif
            return false
        }
        record(
            "\(refreshEventPrefix).forwarded",
            fields: RuntimePipelineDiagnostics.surfaceFields(contracts.suggestionSurface)
                .merging([
                    "hasInteraction": RuntimePipelineDiagnostics.bool(interaction != nil),
                ]) { surface, _ in surface }
        )
        let contractsCommitted = await pipeline.update(
            contracts,
            interaction: interaction,
            commitFence: contractsCommitFence,
            shouldApply: contractsShouldApply
        )
        switch contractsCommitted {
        case .committed:
            break
        case .hostTextMutationDeferred:
            guard !Task.isCancelled, contractsShouldApply() else {
                return false
            }
            #if DEBUG
            refreshSpanStatus = "hostTextMutationCommitDeferred"
            #endif
            scheduleHostTextMutationReadRetryIfNeeded(
                processIdentifier: processIdentifier,
                capturedGeneration:
                    HostTextMutationCaptureFence.latestGeneration(
                        for: processIdentifier
                    ),
                currentRetryState:
                    effectiveHostTextMutationReadRetryState,
                reason: .hostCommit,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                readIntent: readIntent,
                firstSurfaceAcquisitionRetryCount:
                    effectiveFirstSurfaceAcquisitionRetryCount,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation,
                writingProjectionLeaseRevalidationRequirement:
                    effectiveWritingProjectionLeaseRevalidationRequirement
            )
            return false
        case .staleRuntimeGeneration:
            #if DEBUG
            refreshSpanStatus = "staleRuntimeGeneration"
            #endif
            return false
        }
        scheduleFullContractsSurfaceReadRetryIfNeeded(
            surfaceReadPlan,
            processIdentifier: processIdentifier,
            surfaceProofReason: surfaceProofReason,
            shouldContinue: contractsShouldApply
        )
        #if DEBUG
        refreshSpanStatus = "appliedFullContext"
        #endif
        return true
    }

    private func refreshSurfaceOnly(
        processIdentifier: pid_t,
        root: Root?,
        revisionId: UInt64,
        previousSuggestionSurface: SuggestionSurfaceState?,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason? = nil,
        allowsFullContextEscalation: Bool = true,
        hostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState? = nil,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        shouldContinue: @escaping @MainActor () -> Bool = { true }
    ) async -> Bool {
        guard shouldContinue() else { return false }
        guard let previousSuggestionSurface else {
            record(
                "\(refreshEventPrefix).surfaceOnlySkipped",
                fields: [
                    "reason": reason,
                    "revisionId": String(revisionId),
                    "skippedReason": "noPreviousSurface",
                ]
            )
            return false
        }

        let fencedSurfaceRead = readSuggestionSurface(
            from: root,
            revisionId: revisionId,
            processIdentifier: processIdentifier,
            context: "surfaceOnly"
        )
        guard !Task.isCancelled,
              shouldContinue(),
              hostObservationIsCurrent(
                  processIdentifier
              ) else {
            return false
        }
        let surface: SuggestionSurfaceState?
        let surfaceCommitFence: RuntimeHostTextMutationCommitFence
        switch fencedSurfaceRead {
        case .completed(
            let completedSurface,
            let completedCommitFence
        ):
            surface = completedSurface
            surfaceCommitFence = completedCommitFence
        case .deferred(let deferral):
            scheduleHostTextMutationReadRetryIfNeeded(
                processIdentifier: processIdentifier,
                capturedGeneration:
                    deferral.capturedGeneration,
                currentRetryState:
                    hostTextMutationReadRetryState,
                reason: .hostRead,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                readIntent: .surfaceOnly,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation
            )
            return false
        }
        guard let surface else {
            switch await recoverSurfaceOnlyWithContracts(
                processIdentifier: processIdentifier,
                root: root,
                revisionId: revisionId,
                previousSuggestionSurface: previousSuggestionSurface,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                hostTextMutationReadRetryState:
                    hostTextMutationReadRetryState,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation,
                shouldContinue: shouldContinue
            ) {
            case .appliedProof:
                return true
            case .readDeferred(let capturedGeneration):
                guard !Task.isCancelled, shouldContinue() else {
                    return false
                }
                scheduleHostTextMutationReadRetryIfNeeded(
                    processIdentifier: processIdentifier,
                    capturedGeneration: capturedGeneration,
                    currentRetryState:
                        hostTextMutationReadRetryState,
                    reason: .hostRead,
                    purpose: purpose,
                    surfaceProofReason: surfaceProofReason,
                    readIntent: .surfaceOnly,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation
                )
                return false
            case .handledNoApply:
                return false
            case .notRecovered:
                break
            }
            guard shouldContinue() else { return false }

            guard let decision = committedSurfaceRefreshDecision(
                await pipeline.surfaceReadMissingDecision(
                    clearSurfaceID:
                        previousSuggestionSurface.surfaceID,
                    reason: "surfaceOnlyMissing",
                    commitFence: surfaceCommitFence,
                    shouldApply: shouldContinue
                ),
                processIdentifier: processIdentifier,
                commitFence: surfaceCommitFence,
                currentRetryState:
                    hostTextMutationReadRetryState,
                reason: .surfaceOnlyMissingDecision,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                readIntent: .surfaceOnly,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation,
                shouldContinue: shouldContinue
            ) else {
                return false
            }
            guard shouldContinue() else { return false }
            record(
                "\(refreshEventPrefix).surfaceOnlyMissing",
                fields: [
                    "reason": reason,
                    "revisionId": String(revisionId),
                    "previousSurfaceID": previousSuggestionSurface.surfaceID,
                    "decision": decision.diagnosticDescription,
                    "hasPendingTextMutationRead": RuntimePipelineDiagnostics.bool(
                        pipeline.hasPendingSurfaceTextMutationRead
                    ),
                ]
            )
            switch decision.action {
            case .proceed:
                break
            case .retry:
                guard shouldContinue() else { return false }
                scheduleRefresh(
                    processIdentifier: processIdentifier,
                    reason: reason,
                    purpose: purpose,
                    timing: decision.retryTiming,
                    surfaceProofReason: surfaceProofReason,
                    readIntent: .surfaceOnly,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation
                )
            case .holdCurrent:
                break
            case .surfaceProofUnavailable:
                break
            }
            return false
        }

        record(
            "\(refreshEventPrefix).surfaceOnlyRead",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging([
                    "reason": reason,
                    "previousSurfaceID": previousSuggestionSurface.surfaceID,
                    "surfaceIDChanged": RuntimePipelineDiagnostics.bool(
                        previousSuggestionSurface.surfaceID != surface.surfaceID
                    ),
                    "draftChanged": RuntimePipelineDiagnostics.bool(
                        !SuggestionTextBytes.equals(
                            previousSuggestionSurface.draft,
                            surface.draft
                        )
                    ),
                    "placementChanged": RuntimePipelineDiagnostics.bool(
                        previousSuggestionSurface.placement != surface.placement
                    ),
                ]) { surface, _ in surface }
        )

        let fullContextReadRequestGenerationBeforeAccept = pipeline.fullContextReadRequestGeneration
        guard await acceptSurfaceRead(
            surface,
            processIdentifier: processIdentifier,
            decisionContext: AcceptedSurfaceReadDecisionContext(
                clearSurfaceID: previousSuggestionSurface.surfaceID,
                textMutation: AcceptedSurfaceReadDecisionStage(
                    reason: "surfaceOnlyTextMutationRead",
                    retryReason: reason,
                    retryPurpose: .textSettlement(
                        preservesStableWritingProjection:
                            purpose.preservesStableWritingProjection
                    ),
                    diagnosticEvent: "surfaceOnlyStale"
                ),
                placement: AcceptedSurfaceReadDecisionStage(
                    reason: "surfaceOnlyPlacementReadiness",
                    retryReason: "surfaceOnlyPlacementNotReadyRetry",
                    retryPurpose:
                        .placementSettlement(beginsEpisode: false),
                    diagnosticEvent: "surfaceOnlyPlacementNotReady"
                ),
                previousSurface: previousSuggestionSurface,
                geometry: AcceptedSurfaceReadDecisionStage(
                    reason: "surfaceOnlyGeometryStability",
                    retryReason: "surfaceOnlyGeometryUnstableRetry",
                    retryPurpose:
                        .geometrySettlement(beginsEpisode: false),
                    diagnosticEvent: "surfaceOnlyGeometryUnstable"
                ),
                diagnosticReason: reason
            ),
            surfaceProofReason: surfaceProofReason,
            surfaceOnlyFullContextEscalationContext: SurfaceOnlyFullContextEscalationContext(
                previous: previousSuggestionSurface,
                originalReason: reason,
                originalPurpose: purpose,
                fullContextRefreshReason: reason,
                fullContextRefreshPurpose: .fullContextRecovery,
                fullContextReadRequestGenerationBeforeApply: fullContextReadRequestGenerationBeforeAccept,
                allowsEscalation: allowsFullContextEscalation
            ),
            commitFence: surfaceCommitFence,
            hostTextMutationReadRetryState:
                hostTextMutationReadRetryState,
            hostTextMutationCommitRetryPurpose: purpose,
            fullContextRecoveryObligation:
                fullContextRecoveryObligation,
            shouldContinue: shouldContinue
        ) else {
            return false
        }

        let fullContextReadRequestGenerationBeforeApply = pipeline.fullContextReadRequestGeneration
        guard shouldContinue() else { return false }
        let surfaceCommitted = await pipeline.refreshSurface(
            surface,
            stableWritingProjectionPolicy:
                purpose.stableWritingProjectionRefreshPolicy(
                    surfaceProofReason: surfaceProofReason
                ),
            commitFence: surfaceCommitFence,
            shouldApply: shouldContinue
        )
        switch surfaceCommitted {
        case .committed:
            break
        case .hostTextMutationDeferred:
            guard !Task.isCancelled, shouldContinue() else {
                return false
            }
            scheduleHostTextMutationReadRetryIfNeeded(
                processIdentifier: processIdentifier,
                capturedGeneration:
                    HostTextMutationCaptureFence.latestGeneration(
                        for: processIdentifier
                    ),
                currentRetryState:
                    hostTextMutationReadRetryState,
                reason: .hostCommit,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                readIntent: .surfaceOnly,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation
            )
            return false
        case .staleRuntimeGeneration:
            return false
        }
        await requestSurfaceOnlyFullContextEscalationIfNeeded(
            after: surface,
            previous: previousSuggestionSurface,
            fullContextReadRequestGenerationBeforeApply: fullContextReadRequestGenerationBeforeApply,
            processIdentifier: processIdentifier,
            originalReason: reason,
            originalPurpose: purpose,
            fullContextRefreshReason: reason,
            fullContextRefreshPurpose: .fullContextRecovery,
            surfaceProofReason: surfaceProofReason,
            allowsEscalation: allowsFullContextEscalation,
            shouldContinue: shouldContinue
        )
        return true
    }

    private func requestSurfaceOnlyFullContextEscalationIfNeeded(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        fullContextReadRequestGenerationBeforeApply: UInt64,
        processIdentifier: pid_t,
        originalReason: String,
        originalPurpose: RuntimeAutocompleteRefreshPurpose,
        fullContextRefreshReason: String,
        fullContextRefreshPurpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        allowsEscalation: Bool,
        shouldContinue: @escaping @MainActor () -> Bool
    ) async {
        let escalationDecision = surfaceOnlyFullContextEscalationDecision(
            after: surface,
            previous: previous,
            originalPurpose: originalPurpose,
            fullContextReadRequestGenerationBeforeApply: fullContextReadRequestGenerationBeforeApply,
            allowsEscalation: allowsEscalation,
            shouldContinue: shouldContinue
        )
        switch escalationDecision {
        case .request(let escalationReason):
            recordSurfaceOnlyFullContextEscalationRequested(
                after: surface,
                previous: previous,
                reason: originalReason,
                surfaceProofReason: surfaceProofReason,
                escalationReason: escalationReason
            )
            guard !Task.isCancelled else {
                recordSurfaceOnlyFullContextEscalationSkipped(
                    after: surface,
                    previous: previous,
                    reason: originalReason,
                    surfaceProofReason: surfaceProofReason,
                    skippedReason: "taskCancelledAfterRequest"
                )
                return
            }
            guard shouldContinue() else {
                recordSurfaceOnlyFullContextEscalationSkipped(
                    after: surface,
                    previous: previous,
                    reason: originalReason,
                    surfaceProofReason: surfaceProofReason,
                    skippedReason: "staleGenerationAfterRequest"
                )
                return
            }
            scheduleSurfaceOnlyFullContextEscalation(
                after: surface,
                previous: previous,
                processIdentifier: processIdentifier,
                reason: fullContextRefreshReason,
                purpose: fullContextRefreshPurpose,
                surfaceProofReason: surfaceProofReason,
                escalationReason: escalationReason
            )

        case .skip(let skippedReason):
            recordSurfaceOnlyFullContextEscalationSkipped(
                after: surface,
                previous: previous,
                reason: originalReason,
                surfaceProofReason: surfaceProofReason,
                skippedReason: skippedReason
            )
        }
    }

    private func scheduleSurfaceOnlyFullContextEscalation(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        escalationReason: String
    ) {
        guard activeProcessIdentifier() == processIdentifier else {
            recordSurfaceOnlyFullContextEscalationSkipped(
                after: surface,
                previous: previous,
                reason: reason,
                surfaceProofReason: surfaceProofReason,
                skippedReason: "processChangedBeforeSchedule"
            )
            return
        }
        if surfaceProofReason == .viewportChanged,
           let obligation = pipeline.fullContextRecoveryObligation,
           obligation.surfaceID == surface.surfaceID {
            scheduleViewportFullContextRecovery(
                obligation: obligation,
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                surface: surface,
                previous: previous,
                escalationReason: escalationReason
            )
            return
        }
        let deferredRefresh = DeferredRuntimeAutocompleteRefresh(
            processIdentifier: processIdentifier,
            reason: reason,
            purpose: purpose,
            timing: .typingFlow,
            surfaceProofReason: surfaceProofReason,
            readIntent: .pipelinePreferred,
            firstSurfaceAcquisitionRetryCount: 0,
            hostTextMutationReadRetryState: nil,
            fullContextRecoveryObligation: nil,
            writingProjectionLeaseRevalidationRequirement:
                self.effectiveWritingProjectionLeaseRevalidationRequirement(
                    explicitRequirement: nil,
                    processIdentifier: processIdentifier,
                    readScope: .fullContext
                )
        )
        if let pendingRefresh,
           pendingRefresh.isExecuting,
           pendingRefresh.processIdentifier == processIdentifier {
            self.pendingRefresh?.deferredRefresh = mergeDeferredRefresh(
                existing: pendingRefresh.deferredRefresh,
                incoming: deferredRefresh
            )
            recordSurfaceOnlyFullContextEscalationDeferred(
                after: surface,
                previous: previous,
                reason: reason,
                surfaceProofReason: surfaceProofReason,
                escalationReason: escalationReason
            )
            return
        }
        recordSurfaceOnlyFullContextEscalationScheduled(
            after: surface,
            previous: previous,
            reason: reason,
            surfaceProofReason: surfaceProofReason,
            escalationReason: escalationReason
        )
        scheduleRefresh(
            processIdentifier: processIdentifier,
            reason: reason,
            purpose: purpose,
            timing: .typingFlow,
            surfaceProofReason: surfaceProofReason
        )
    }

    private func scheduleViewportFullContextRecovery(
        obligation: AutocompleteFullContextRecoveryObligation,
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        escalationReason: String
    ) {
        let prior = pendingViewportFullContextRecovery
        prior?.task.cancel()
        let quietPeriodNanoseconds =
            viewportFullContextRecoveryQuietPeriodNanoseconds
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(
                    nanoseconds: quietPeriodNanoseconds
                )
            } catch {
                return
            }
            guard let pending =
                    pendingViewportFullContextRecovery,
                  pending.obligation == obligation,
                  pending.processIdentifier == processIdentifier else {
                return
            }
            pendingViewportFullContextRecovery = nil
            guard activeProcessIdentifier() == processIdentifier,
                  pipeline.fullContextRecoveryObligation == obligation else {
                record(
                    "\(refreshEventPrefix).viewportFullContextRecoverySkipped",
                    fields: [
                        "processIdentifier": String(processIdentifier),
                        "obligationID": String(obligation.id),
                        "obligationSurfaceID": obligation.surfaceID,
                        "skippedReason":
                            "processOrObligationChangedDuringQuietPeriod",
                    ]
                )
                return
            }
            record(
                "\(refreshEventPrefix).viewportFullContextRecoveryReleased",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "obligationID": String(obligation.id),
                    "obligationSurfaceID": obligation.surfaceID,
                    "quietPeriodMs":
                        String(Double(quietPeriodNanoseconds) / 1_000_000),
                ]
            )
            if let activeRefresh = pendingRefresh,
               activeRefresh.isExecuting,
               activeRefresh.processIdentifier == processIdentifier {
                let deferredRefresh =
                    DeferredRuntimeAutocompleteRefresh(
                        processIdentifier: processIdentifier,
                        reason: reason,
                        purpose: purpose,
                        timing: .typingFlow,
                        surfaceProofReason: surfaceProofReason,
                        readIntent: .fullContext,
                        firstSurfaceAcquisitionRetryCount: 0,
                        hostTextMutationReadRetryState: nil,
                        fullContextRecoveryObligation: obligation,
                        writingProjectionLeaseRevalidationRequirement:
                            self.effectiveWritingProjectionLeaseRevalidationRequirement(
                                explicitRequirement: nil,
                                processIdentifier: processIdentifier,
                                readScope: .fullContext
                            )
                    )
                self.pendingRefresh?.deferredRefresh =
                    mergeDeferredRefresh(
                        existing: activeRefresh.deferredRefresh,
                        incoming: deferredRefresh
                    )
                record(
                    "\(refreshEventPrefix).viewportFullContextRecoveryQueued",
                    fields: [
                        "processIdentifier": String(processIdentifier),
                        "obligationID": String(obligation.id),
                        "obligationSurfaceID": obligation.surfaceID,
                        "queuedBehindRefreshID":
                            String(activeRefresh.id),
                    ]
                )
                return
            }
            scheduleRefresh(
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                timing: .typingFlow,
                surfaceProofReason: surfaceProofReason,
                readIntent: .fullContext,
                fullContextRecoveryObligation: obligation
            )
        }
        pendingViewportFullContextRecovery =
            PendingViewportFullContextRecovery(
                obligation: obligation,
                processIdentifier: processIdentifier,
                task: task
            )
        record(
            "\(refreshEventPrefix).viewportFullContextRecoveryDeferred",
            fields: surfaceOnlyFullContextEscalationDiagnosticFields(
                after: surface,
                previous: previous,
                reason: reason,
                surfaceProofReason: surfaceProofReason,
                escalationReason: escalationReason
            ).merging([
                "obligationID": String(obligation.id),
                "obligationSurfaceID": obligation.surfaceID,
                "quietPeriodMs":
                    String(Double(quietPeriodNanoseconds) / 1_000_000),
                "coalescedExistingObligation":
                    RuntimePipelineDiagnostics.bool(
                        prior?.obligation == obligation &&
                            prior?.processIdentifier == processIdentifier
                    ),
            ]) { fields, _ in fields }
        )
    }

    private func cancelPendingViewportFullContextRecovery() {
        pendingViewportFullContextRecovery?.task.cancel()
        pendingViewportFullContextRecovery = nil
    }

    private func surfaceOnlyFullContextEscalationDecision(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        originalPurpose: RuntimeAutocompleteRefreshPurpose,
        fullContextReadRequestGenerationBeforeApply: UInt64,
        allowsEscalation: Bool,
        shouldContinue: @escaping @MainActor () -> Bool
    ) -> SurfaceOnlyFullContextEscalationDecision {
        guard !Task.isCancelled else {
            return .skip(reason: "taskCancelled")
        }
        guard shouldContinue() else {
            return .skip(reason: "staleGenerationOrProcess")
        }
        guard allowsEscalation else {
            return .skip(reason: "recursiveGuard")
        }
        guard pipeline.preferredReadScope == .fullContext else {
            return .skip(reason: "preferredScopeStillSurfaceOnly")
        }
        guard let currentSurface = pipeline.currentSurfaceProof else {
            return .request(reason: "missingCurrentSurfaceProof")
        }
        guard currentSurface.surfaceID == surface.surfaceID else {
            return .request(reason: "currentProofSurfaceMismatch")
        }
        guard SuggestionTextBytes.equals(
            currentSurface.draft,
            surface.draft
        ) else {
            return .request(reason: "currentProofDraftMismatch")
        }
        guard currentSurface.revisionId >= surface.revisionId else {
            return .request(reason: "currentProofStaleRevision")
        }
        guard canUseCurrentSurfaceForAcceptance(currentSurface) else {
            return .request(reason: "currentProofCannotProduceSuggestions")
        }
        guard shouldRequestFullContextForValidSurfaceOnlyRead(
            originalPurpose: originalPurpose,
            fullContextReadRequestGenerationBeforeApply: fullContextReadRequestGenerationBeforeApply,
            previous: previous,
            surface: surface
        ) else {
            return .skip(reason: "validSurfaceOnlyReadKeepsStableContext")
        }
        return .request(reason: "preferredFullContextWithValidSurfaceProof")
    }

    private func shouldRequestFullContextForValidSurfaceOnlyRead(
        originalPurpose: RuntimeAutocompleteRefreshPurpose,
        fullContextReadRequestGenerationBeforeApply: UInt64,
        previous: SuggestionSurfaceState,
        surface: SuggestionSurfaceState
    ) -> Bool {
        guard previous.surfaceID == surface.surfaceID else { return true }
        switch originalPurpose {
        case .textMutation,
             .textSettlement(preservesStableWritingProjection: true):
            return pipeline.fullContextReadRequestGeneration > fullContextReadRequestGenerationBeforeApply
        case .acceptance,
             .surfaceProof,
             .textSettlement(preservesStableWritingProjection: false),
             .placementSettlement,
             .geometrySettlement,
             .fullContextRecovery,
             .retry:
            return true
        }
    }

    private func recordSurfaceOnlyFullContextEscalationRequested(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        reason: String,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        escalationReason: String
    ) {
        record(
            "\(refreshEventPrefix).surfaceOnlyFullContextEscalationRequested",
            fields: surfaceOnlyFullContextEscalationDiagnosticFields(
                after: surface,
                previous: previous,
                reason: reason,
                surfaceProofReason: surfaceProofReason,
                escalationReason: escalationReason
            )
        )
    }

    private func recordSurfaceOnlyFullContextEscalationDeferred(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        reason: String,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        escalationReason: String
    ) {
        record(
            "\(refreshEventPrefix).surfaceOnlyFullContextEscalationDeferred",
            fields: surfaceOnlyFullContextEscalationDiagnosticFields(
                after: surface,
                previous: previous,
                reason: reason,
                surfaceProofReason: surfaceProofReason,
                escalationReason: escalationReason
            )
        )
    }

    private func recordSurfaceOnlyFullContextEscalationScheduled(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        reason: String,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        escalationReason: String
    ) {
        record(
            "\(refreshEventPrefix).surfaceOnlyFullContextEscalationScheduled",
            fields: surfaceOnlyFullContextEscalationDiagnosticFields(
                after: surface,
                previous: previous,
                reason: reason,
                surfaceProofReason: surfaceProofReason,
                escalationReason: escalationReason
            )
        )
    }

    private func recordSurfaceOnlyFullContextEscalationSkipped(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        reason: String,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        skippedReason: String
    ) {
        record(
            "\(refreshEventPrefix).surfaceOnlyFullContextEscalationSkipped",
            fields: surfaceOnlyFullContextEscalationDiagnosticFields(
                after: surface,
                previous: previous,
                reason: reason,
                surfaceProofReason: surfaceProofReason,
                skippedReason: skippedReason
            )
        )
    }

    private func surfaceOnlyFullContextEscalationDiagnosticFields(
        after surface: SuggestionSurfaceState,
        previous: SuggestionSurfaceState,
        reason: String,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        escalationReason: String? = nil,
        skippedReason: String? = nil
    ) -> [String: String] {
        let currentSurface = pipeline.currentSurfaceProof
        var fields = RuntimePipelineDiagnostics.surfaceFields(surface)
            .merging([
                "originalReason": reason,
                "surfaceProofReason": surfaceProofReason?.rawValue ?? "nil",
                "previousSurfaceID": previous.surfaceID,
                "newSurfaceID": surface.surfaceID,
                "newDraftLength": String(surface.draft.count),
                "preferredReadScope": pipeline.preferredReadScope.rawValue,
                "hasCurrentSurfaceProof": RuntimePipelineDiagnostics.bool(currentSurface != nil),
                "currentSurfaceID": currentSurface?.surfaceID ?? "nil",
                "currentRevisionId": currentSurface.map { String($0.revisionId) } ?? "nil",
                "currentDraftLength": currentSurface.map { String($0.draft.count) } ?? "nil",
                "currentCanProduceSuggestions": currentSurface
                    .map { RuntimePipelineDiagnostics.bool(canUseCurrentSurfaceForAcceptance($0)) } ?? "nil",
            ]) { surface, _ in surface }
        if let escalationReason {
            fields["escalationReason"] = escalationReason
        }
        if let skippedReason {
            fields["skippedReason"] = skippedReason
        }
        return fields
    }

    private func recoverSurfaceOnlyWithContracts(
        processIdentifier: pid_t,
        root: Root?,
        revisionId: UInt64,
        previousSuggestionSurface: SuggestionSurfaceState,
        purpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason? = nil,
        hostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState? = nil,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        shouldContinue: @escaping @MainActor () -> Bool = { true }
    ) async -> SurfaceOnlyContractRecoveryResult {
        guard shouldContinue() else { return .handledNoApply }
        let fencedContractsRead = await readContracts(
            from: root,
            revisionId: revisionId,
            processIdentifier: processIdentifier,
            context: "surfaceOnlyRecovery"
        )
        guard !Task.isCancelled,
              shouldContinue(),
              hostObservationIsCurrent(
                  processIdentifier
              ) else {
            return .handledNoApply
        }
        let contractsRead: RuntimeSurfaceContractsReadResult<Contracts>
        let contractsCommitFence: RuntimeHostTextMutationCommitFence
        switch fencedContractsRead {
        case .completed(
            let completedContractsRead,
            let completedCommitFence
        ):
            contractsRead = completedContractsRead
            contractsCommitFence = completedCommitFence
        case .deferred(let deferral):
            return .readDeferred(
                capturedGeneration:
                    deferral.capturedGeneration
            )
        }
        guard !Task.isCancelled, shouldContinue() else {
            return .handledNoApply
        }
        guard case .available(let contracts) = contractsRead else {
            return .notRecovered
        }

        record(
            "\(refreshEventPrefix).contractsRead",
            fields: contractsDiagnosticFields(contracts)
        )
        let contractsShouldApply: @MainActor () -> Bool = {
            shouldContinue() &&
                self.validatePretypingWritingContextBeforeApply(
                    processIdentifier: processIdentifier,
                    reason: "surfaceOnlyContractRecovery"
                )
        }
        guard contractsShouldApply() else {
            return .handledNoApply
        }

        guard let surfaceReadPlan = await acceptedFullContractsSurfaceReadPlan(
            contracts.suggestionSurface,
            processIdentifier: processIdentifier,
            clearSurfaceID: previousSuggestionSurface.surfaceID,
            previousSurface: previousSuggestionSurface,
            preservesStableWritingProjection: false,
            surfaceProofReason: surfaceProofReason,
            commitFence: contractsCommitFence,
            hostTextMutationCommitRetryContext:
                HostTextMutationCommitRetryContext(
                    currentRetryState:
                        hostTextMutationReadRetryState,
                    reason: .contractsSurfaceDecision,
                    purpose: purpose,
                    readIntent: .surfaceOnly,
                    firstSurfaceAcquisitionRetryCount: 0,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation,
                    writingProjectionLeaseRevalidationRequirement: nil
                ),
            shouldContinue: contractsShouldApply
        ) else {
            return .handledNoApply
        }

        let interaction = surfaceTextChangeInteraction(
            before: previousSuggestionSurface,
            after: contracts.suggestionSurface
        )
        if interaction != nil {
            record(
                "\(refreshEventPrefix).surfaceTextChanged",
                fields: RuntimePipelineDiagnostics.surfaceFields(contracts.suggestionSurface)
            )
        }
        guard !Task.isCancelled else { return .handledNoApply }
        guard contractsShouldApply() else {
            return .handledNoApply
        }
        record(
            "\(refreshEventPrefix).forwarded",
            fields: RuntimePipelineDiagnostics.surfaceFields(contracts.suggestionSurface)
                .merging([
                    "hasInteraction": RuntimePipelineDiagnostics.bool(interaction != nil),
                ]) { surface, _ in surface }
        )
        let contractsCommitted = await pipeline.update(
            contracts,
            interaction: interaction,
            commitFence: contractsCommitFence,
            shouldApply: contractsShouldApply
        )
        switch contractsCommitted {
        case .committed:
            break
        case .hostTextMutationDeferred:
            guard !Task.isCancelled, contractsShouldApply() else {
                return .handledNoApply
            }
            return .readDeferred(
                capturedGeneration:
                    HostTextMutationCaptureFence.latestGeneration(
                        for: processIdentifier
                    )
            )
        case .staleRuntimeGeneration:
            return .handledNoApply
        }
        scheduleFullContractsSurfaceReadRetryIfNeeded(
            surfaceReadPlan,
            processIdentifier: processIdentifier,
            surfaceProofReason: surfaceProofReason,
            shouldContinue: contractsShouldApply
        )
        return .appliedProof
    }

    /// Full product-writing contracts remain useful while inline placement is
    /// settling. Forwarding a placement-less live surface lets AutoComplete
    /// begin the current model request in its existing display-suspended state;
    /// a surface-only retry can then promote the candidate as soon as geometry
    /// is proven. Text/revision failures and unstable non-nil geometry remain
    /// hard gates.
    private func acceptedFullContractsSurfaceReadPlan(
        _ surface: SuggestionSurfaceState,
        processIdentifier: pid_t,
        clearSurfaceID: String?,
        previousSurface: SuggestionSurfaceState?,
        preservesStableWritingProjection: Bool,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        commitFence: RuntimeHostTextMutationCommitFence,
        hostTextMutationCommitRetryContext:
            HostTextMutationCommitRetryContext,
        shouldContinue: @escaping @MainActor () -> Bool
    ) async -> AcceptedSurfaceReadPlan? {
        guard let plan = await acceptedSurfaceReadPlan(
            surface,
            decisionContext: AcceptedSurfaceReadDecisionContext(
                clearSurfaceID: clearSurfaceID,
                textMutation: AcceptedSurfaceReadDecisionStage(
                    reason: "contractsTextMutationRead",
                    retryReason: "textMutationStaleRetry",
                    retryPurpose: .textSettlement(
                        preservesStableWritingProjection:
                            preservesStableWritingProjection
                    ),
                    diagnosticEvent: "contractsStale"
                ),
                placement: AcceptedSurfaceReadDecisionStage(
                    reason: "contractsPlacementReadiness",
                    retryReason: "placementNotReadyRetry",
                    retryPurpose:
                        .placementSettlement(beginsEpisode: true),
                    diagnosticEvent: "placementNotReady"
                ),
                previousSurface: previousSurface,
                geometry: AcceptedSurfaceReadDecisionStage(
                    reason: "contractsGeometryStability",
                    retryReason: "geometryUnstableRetry",
                    retryPurpose:
                        .geometrySettlement(beginsEpisode: true),
                    diagnosticEvent: "geometryUnstable"
                ),
                diagnosticReason: nil
            ),
            commitFence: commitFence,
            shouldContinue: shouldContinue
        ) else {
            if !Task.isCancelled, shouldContinue() {
                _ = committedSurfaceRefreshDecision(
                    nil,
                    processIdentifier: processIdentifier,
                    commitFence: commitFence,
                    currentRetryState:
                        hostTextMutationCommitRetryContext
                            .currentRetryState,
                    reason:
                        hostTextMutationCommitRetryContext.reason,
                    purpose:
                        hostTextMutationCommitRetryContext.purpose,
                    surfaceProofReason: surfaceProofReason,
                    readIntent:
                        hostTextMutationCommitRetryContext.readIntent,
                    firstSurfaceAcquisitionRetryCount:
                        hostTextMutationCommitRetryContext
                            .firstSurfaceAcquisitionRetryCount,
                    fullContextRecoveryObligation:
                        hostTextMutationCommitRetryContext
                            .fullContextRecoveryObligation,
                    shouldContinue: shouldContinue
                )
            }
            return nil
        }
        guard !Task.isCancelled, shouldContinue() else { return nil }
        switch plan {
        case .apply:
            return plan
        case .applyAndRetry:
            recordAcceptedSurfaceReadPlan(plan)
            return plan
        case .retry, .holdCurrent, .unavailable:
            _ = await executeAcceptedSurfaceReadPlan(
                plan,
                processIdentifier: processIdentifier,
                surfaceProofReason: surfaceProofReason,
                fullContextRecoveryObligation:
                    hostTextMutationCommitRetryContext
                        .fullContextRecoveryObligation,
                shouldContinue: shouldContinue
            )
            return nil
        }
    }

    private func scheduleFullContractsSurfaceReadRetryIfNeeded(
        _ plan: AcceptedSurfaceReadPlan,
        processIdentifier: pid_t,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        shouldContinue: @escaping @MainActor () -> Bool
    ) {
        guard case .applyAndRetry(
            let decision,
            let retryReason,
            let retryPurpose,
            _
        ) = plan,
        !Task.isCancelled,
        shouldContinue() else {
            return
        }
        scheduleRefresh(
            processIdentifier: processIdentifier,
            reason: retryReason,
            purpose: retryPurpose,
            timing: decision.retryTiming,
            surfaceProofReason: surfaceProofReason,
            readIntent: .surfaceOnly
        )
    }

    private func acceptSurfaceRead(
        _ surface: SuggestionSurfaceState,
        processIdentifier: pid_t,
        decisionContext: AcceptedSurfaceReadDecisionContext,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason? = nil,
        surfaceOnlyFullContextEscalationContext: SurfaceOnlyFullContextEscalationContext? = nil,
        commitFence: RuntimeHostTextMutationCommitFence? = nil,
        hostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState? = nil,
        hostTextMutationCommitRetryPurpose:
            RuntimeAutocompleteRefreshPurpose,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        shouldContinue: @escaping @MainActor () -> Bool = { true }
    ) async -> Bool {
        guard let plan = await acceptedSurfaceReadPlan(
            surface,
            decisionContext: decisionContext,
            commitFence: commitFence,
            shouldContinue: shouldContinue
        ) else {
            if !Task.isCancelled,
               shouldContinue(),
               let commitFence {
                _ = committedSurfaceRefreshDecision(
                    nil,
                    processIdentifier: processIdentifier,
                    commitFence: commitFence,
                    currentRetryState:
                        hostTextMutationReadRetryState,
                    reason: .surfaceDecision,
                    purpose:
                        hostTextMutationCommitRetryPurpose,
                    surfaceProofReason: surfaceProofReason,
                    readIntent: .surfaceOnly,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation,
                    shouldContinue: shouldContinue
                )
            }
            return false
        }
        guard !Task.isCancelled else { return false }
        guard shouldContinue() else { return false }
        let hostTextMutationCommitRetryContext:
            HostTextMutationCommitRetryContext?
        if commitFence == nil {
            hostTextMutationCommitRetryContext = nil
        } else {
            hostTextMutationCommitRetryContext =
                HostTextMutationCommitRetryContext(
                    currentRetryState:
                        hostTextMutationReadRetryState,
                    reason: .surfaceApply,
                    purpose:
                        hostTextMutationCommitRetryPurpose,
                    readIntent: .surfaceOnly,
                    firstSurfaceAcquisitionRetryCount: 0,
                    fullContextRecoveryObligation:
                        fullContextRecoveryObligation,
                    writingProjectionLeaseRevalidationRequirement: nil
                )
        }
        return await executeAcceptedSurfaceReadPlan(
            plan,
            processIdentifier: processIdentifier,
            surfaceProofReason: surfaceProofReason,
            surfaceOnlyFullContextEscalationContext: surfaceOnlyFullContextEscalationContext,
            commitFence: commitFence,
            hostTextMutationCommitRetryContext:
                hostTextMutationCommitRetryContext,
            fullContextRecoveryObligation:
                fullContextRecoveryObligation,
            shouldContinue: shouldContinue
        )
    }

    private func acceptedSurfaceReadPlan(
        _ surface: SuggestionSurfaceState,
        decisionContext: AcceptedSurfaceReadDecisionContext,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldContinue: @escaping @MainActor () -> Bool
    ) async -> AcceptedSurfaceReadPlan? {
        guard shouldContinue() else { return nil }
        if let previousSurface = decisionContext.previousSurface,
           previousSurface.surfaceID == surface.surfaceID,
           surface.revisionId < previousSurface.revisionId {
            return .holdCurrent(
                decision: AutocompleteSurfaceRefreshCommand(action: .holdCurrent),
                diagnostic: SurfaceReadPlanDiagnostic(
                    kind: .surfaceDecision,
                    event: decisionContext.textMutation.diagnosticEvent,
                    surface: surface,
                    previousSurface: previousSurface,
                    reason: "staleSameSurfaceRevision"
                )
            )
        }
        guard let textMutationDecision =
                await pipeline.textMutationSurfaceReadDecision(
                    for: surface,
                    clearSurfaceID: decisionContext.clearSurfaceID,
                    reason: decisionContext.textMutation.reason,
                    commitFence: commitFence,
                    shouldApply: shouldContinue
                ) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        guard shouldContinue() else { return nil }
        let textMutationPlan = acceptedSurfaceReadPlan(
            for: textMutationDecision,
            retryReason: decisionContext.textMutation.retryReason,
            retryPurpose: decisionContext.textMutation.retryPurpose,
            applyBeforeRetry: false,
            diagnostic: SurfaceReadPlanDiagnostic(
                kind: .surfaceDecision,
                event: decisionContext.textMutation.diagnosticEvent,
                surface: surface,
                previousSurface: decisionContext.previousSurface,
                reason: decisionContext.diagnosticReason
            )
        )
        guard case .apply = textMutationPlan else {
            return textMutationPlan
        }

        guard let placementDecision =
                await pipeline.placementReadinessDecision(
                    for: surface,
                    clearSurfaceID: decisionContext.clearSurfaceID,
                    reason: decisionContext.placement.reason,
                    commitFence: commitFence,
                    shouldApply: shouldContinue
                ) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        guard shouldContinue() else { return nil }
        let placementPlan = acceptedSurfaceReadPlan(
            for: placementDecision,
            retryReason: decisionContext.placement.retryReason,
            retryPurpose: decisionContext.placement.retryPurpose,
            applyBeforeRetry: true,
            diagnostic: SurfaceReadPlanDiagnostic(
                kind: .surfaceDecision,
                event: decisionContext.placement.diagnosticEvent,
                surface: surface,
                previousSurface: decisionContext.previousSurface,
                reason: decisionContext.diagnosticReason
            )
        )
        if case .applyAndRetry = placementPlan {
            // The scheduled retry advances the current placement episode.
        } else {
            clearDisplaySettlementRetryState(kind: .placement)
        }
        guard case .apply = placementPlan else {
            return placementPlan
        }

        guard let geometryDecision =
                await pipeline.geometryStabilityDecision(
                    previous: decisionContext.previousSurface,
                    current: surface,
                    clearSurfaceID: decisionContext.clearSurfaceID,
                    reason: decisionContext.geometry.reason,
                    commitFence: commitFence,
                    shouldApply: shouldContinue
                ) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        guard shouldContinue() else { return nil }
        let geometryPlan = acceptedSurfaceReadPlan(
            for: geometryDecision,
            retryReason: decisionContext.geometry.retryReason,
            retryPurpose: decisionContext.geometry.retryPurpose,
            applyBeforeRetry: false,
            diagnostic: SurfaceReadPlanDiagnostic(
                kind: .geometryDecision,
                event: decisionContext.geometry.diagnosticEvent,
                surface: surface,
                previousSurface: decisionContext.previousSurface,
                reason: decisionContext.diagnosticReason
            )
        )
        if case .retry = geometryPlan {
            // The scheduled retry advances the current geometry episode.
        } else {
            clearDisplaySettlementRetryState(kind: .geometry)
        }
        guard case .apply = geometryPlan else {
            return geometryPlan
        }
        return .apply
    }

    private func acceptedSurfaceReadPlan(
        for decision: AutocompleteSurfaceRefreshCommand,
        retryReason: String,
        retryPurpose: RuntimeAutocompleteRefreshPurpose,
        applyBeforeRetry: Bool,
        diagnostic: SurfaceReadPlanDiagnostic
    ) -> AcceptedSurfaceReadPlan {
        switch decision.action {
        case .proceed:
            return .apply
        case .retry:
            if applyBeforeRetry {
                return .applyAndRetry(
                    decision: decision,
                    retryReason: retryReason,
                    retryPurpose: retryPurpose,
                    diagnostic: diagnostic
                )
            }
            return .retry(
                decision: decision,
                retryReason: retryReason,
                retryPurpose: retryPurpose,
                diagnostic: diagnostic
            )
        case .holdCurrent:
            return .holdCurrent(decision: decision, diagnostic: diagnostic)
        case .surfaceProofUnavailable:
            return .unavailable(decision: decision, diagnostic: diagnostic)
        }
    }

    private func executeAcceptedSurfaceReadPlan(
        _ plan: AcceptedSurfaceReadPlan,
        processIdentifier: pid_t,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason? = nil,
        surfaceOnlyFullContextEscalationContext: SurfaceOnlyFullContextEscalationContext? = nil,
        commitFence: RuntimeHostTextMutationCommitFence? = nil,
        hostTextMutationCommitRetryContext:
            HostTextMutationCommitRetryContext? = nil,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        shouldContinue: @escaping @MainActor () -> Bool
    ) async -> Bool {
        switch plan {
        case .apply:
            return true

        case .applyAndRetry(
            let decision,
            let retryReason,
            let retryPurpose,
            let diagnostic
        ):
            recordAcceptedSurfaceReadPlan(plan)
            guard shouldContinue() else { return false }
            let surfaceCommitted = await pipeline.refreshSurface(
                diagnostic.surface,
                stableWritingProjectionPolicy:
                    surfaceOnlyFullContextEscalationContext?
                        .originalPurpose
                        .stableWritingProjectionRefreshPolicy(
                            surfaceProofReason:
                                surfaceProofReason
                        ) ?? .invalidate,
                commitFence: commitFence,
                shouldApply: shouldContinue
            )
            switch surfaceCommitted {
            case .committed:
                break
            case .hostTextMutationDeferred:
                guard !Task.isCancelled, shouldContinue() else {
                    return false
                }
                if let commitFence,
                   let hostTextMutationCommitRetryContext {
                    scheduleHostTextMutationReadRetryIfNeeded(
                        processIdentifier: processIdentifier,
                        capturedGeneration:
                            HostTextMutationCaptureFence.latestGeneration(
                                for: processIdentifier
                            ) ??
                            commitFence.snapshot.capturedGeneration,
                        currentRetryState:
                            hostTextMutationCommitRetryContext
                                .currentRetryState,
                        reason:
                            hostTextMutationCommitRetryContext.reason,
                        purpose:
                            hostTextMutationCommitRetryContext.purpose,
                        surfaceProofReason: surfaceProofReason,
                        readIntent:
                            hostTextMutationCommitRetryContext.readIntent,
                        firstSurfaceAcquisitionRetryCount:
                            hostTextMutationCommitRetryContext
                                .firstSurfaceAcquisitionRetryCount,
                        fullContextRecoveryObligation:
                            hostTextMutationCommitRetryContext
                                .fullContextRecoveryObligation,
                        writingProjectionLeaseRevalidationRequirement:
                            hostTextMutationCommitRetryContext
                                .writingProjectionLeaseRevalidationRequirement
                    )
                }
                return false
            case .staleRuntimeGeneration:
                return false
            }
            if let surfaceOnlyFullContextEscalationContext,
               !retryPurpose.isDisplaySettlement {
                await requestSurfaceOnlyFullContextEscalationIfNeeded(
                    after: diagnostic.surface,
                    previous: surfaceOnlyFullContextEscalationContext.previous,
                    fullContextReadRequestGenerationBeforeApply: surfaceOnlyFullContextEscalationContext.fullContextReadRequestGenerationBeforeApply,
                    processIdentifier: processIdentifier,
                    originalReason: surfaceOnlyFullContextEscalationContext.originalReason,
                    originalPurpose: surfaceOnlyFullContextEscalationContext.originalPurpose,
                    fullContextRefreshReason: surfaceOnlyFullContextEscalationContext.fullContextRefreshReason,
                    fullContextRefreshPurpose:
                        surfaceOnlyFullContextEscalationContext
                            .fullContextRefreshPurpose,
                    surfaceProofReason: surfaceProofReason,
                    allowsEscalation: surfaceOnlyFullContextEscalationContext.allowsEscalation,
                    shouldContinue: shouldContinue
                )
            }
            guard !Task.isCancelled else { return false }
            guard shouldContinue() else { return false }
            scheduleRefresh(
                processIdentifier: processIdentifier,
                reason: retryReason,
                purpose: retryPurpose,
                timing: decision.retryTiming,
                surfaceProofReason: surfaceProofReason,
                readIntent: .surfaceOnly,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation
            )
            return false

        case .retry(let decision, let retryReason, let retryPurpose, _):
            recordAcceptedSurfaceReadPlan(plan)
            guard shouldContinue() else { return false }
            scheduleRefresh(
                processIdentifier: processIdentifier,
                reason: retryReason,
                purpose: retryPurpose,
                timing: decision.retryTiming,
                surfaceProofReason: surfaceProofReason,
                readIntent: .surfaceOnly,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation
            )
            return false

        case .holdCurrent(_, let diagnostic):
            recordAcceptedSurfaceReadPlan(plan)
            scheduleTerminalFullContextRecoveryIfNeeded(
                suppliedObligation:
                    fullContextRecoveryObligation,
                processIdentifier: processIdentifier,
                surfaceProofReason: surfaceProofReason,
                diagnostic: diagnostic
            )
            return false

        case .unavailable(_, let diagnostic):
            recordAcceptedSurfaceReadPlan(plan)
            if let surfaceOnlyFullContextEscalationContext {
                await requestSurfaceOnlyFullContextEscalationIfNeeded(
                    after: diagnostic.surface,
                    previous: surfaceOnlyFullContextEscalationContext.previous,
                    fullContextReadRequestGenerationBeforeApply: surfaceOnlyFullContextEscalationContext.fullContextReadRequestGenerationBeforeApply,
                    processIdentifier: processIdentifier,
                    originalReason: surfaceOnlyFullContextEscalationContext.originalReason,
                    originalPurpose: surfaceOnlyFullContextEscalationContext.originalPurpose,
                    fullContextRefreshReason: surfaceOnlyFullContextEscalationContext.fullContextRefreshReason,
                    fullContextRefreshPurpose:
                        surfaceOnlyFullContextEscalationContext
                            .fullContextRefreshPurpose,
                    surfaceProofReason: surfaceProofReason,
                    allowsEscalation: surfaceOnlyFullContextEscalationContext.allowsEscalation,
                    shouldContinue: shouldContinue
                )
            }
            return false
        }
    }

    /// A terminal stale-read hold deliberately preserves the current surface
    /// instead of continuing display settlement. If that settlement suspended a
    /// frame-backed writing anchor, it must also hand the exact outstanding
    /// recovery obligation back to Runtime; otherwise the anchor can remain
    /// suspended until unrelated user input happens to trigger another read.
    private func scheduleTerminalFullContextRecoveryIfNeeded(
        suppliedObligation:
            AutocompleteFullContextRecoveryObligation?,
        processIdentifier: pid_t,
        surfaceProofReason:
            RuntimeSurfaceProofRefreshReason?,
        diagnostic: SurfaceReadPlanDiagnostic
    ) {
        let obligation =
            suppliedObligation ??
            pipeline.fullContextRecoveryObligation
        guard let obligation,
              pipeline.fullContextRecoveryObligation == obligation,
              obligation.surfaceID == diagnostic.surface.surfaceID,
              activeProcessIdentifier() == processIdentifier else {
            return
        }

        if surfaceProofReason == .viewportChanged {
            scheduleViewportFullContextRecovery(
                obligation: obligation,
                processIdentifier: processIdentifier,
                reason:
                    "terminalSurfaceReadHoldCurrentFullContextRecovery",
                purpose: .fullContextRecovery,
                surfaceProofReason: surfaceProofReason,
                surface: diagnostic.surface,
                previous:
                    diagnostic.previousSurface ??
                    diagnostic.surface,
                escalationReason:
                    "terminalHoldCurrentWithRecoveryObligation"
            )
            return
        }

        // Non-viewport settlement has no burst to coalesce. Preserve the same
        // typed stale-work guard, but recover immediately rather than borrowing
        // viewport timing semantics.
        scheduleRefresh(
            processIdentifier: processIdentifier,
            reason:
                "terminalSurfaceReadHoldCurrentFullContextRecovery",
            purpose: .fullContextRecovery,
            timing: .typingFlow,
            surfaceProofReason: surfaceProofReason,
            readIntent: .fullContext,
            fullContextRecoveryObligation: obligation
        )
    }

    private func readContracts(
        from root: Root?,
        revisionId: UInt64,
        processIdentifier: pid_t,
        context: String
    ) async -> RuntimeHostTextMutationFencedReadResult<
        RuntimeSurfaceContractsReadResult<Contracts>
    > {
        await hostTextMutationFencedRead(
            processIdentifier: processIdentifier,
            context: context
        ) {
            await contractsReader(root, revisionId)
        }
    }

    private func readSuggestionSurface(
        from root: Root?,
        revisionId: UInt64,
        processIdentifier: pid_t,
        context: String
    ) -> RuntimeHostTextMutationFencedReadResult<
        SuggestionSurfaceState?
    > {
        hostTextMutationFencedRead(
            processIdentifier: processIdentifier,
            context: context
        ) {
            suggestionSurfaceReader(root, revisionId)
        }
    }

    /// A host read may observe physical mutations already delivered to the
    /// target while their ordered semantic events are still queued on
    /// MainActor. Publishing that ahead-of-runtime draft would make those
    /// events project a second time. Read only from a fully resolved boundary
    /// and discard any read crossed by a new physical mutation.
    private func hostTextMutationFencedRead<Value>(
        processIdentifier: pid_t,
        context: String,
        perform read: () -> Value
    ) -> RuntimeHostTextMutationFencedReadResult<Value> {
        let result = RuntimeHostTextMutationReadFence.read(
            processIdentifier: processIdentifier,
            perform: read
        )
        if case .deferred(let deferral) = result {
            recordHostTextMutationReadDeferred(
                context: context,
                deferral: deferral
            )
        }
        return result
    }

    private func hostTextMutationFencedRead<Value>(
        processIdentifier: pid_t,
        context: String,
        perform read: () async -> Value
    ) async -> RuntimeHostTextMutationFencedReadResult<Value> {
        let result = await RuntimeHostTextMutationReadFence.read(
            processIdentifier: processIdentifier,
            perform: read
        )
        if case .deferred(let deferral) = result {
            recordHostTextMutationReadDeferred(
                context: context,
                deferral: deferral
            )
        }
        return result
    }

    /// A semantic event normally schedules the next read itself. A small
    /// bounded fallback covers the delivery/resolution ordering window where
    /// this refresh can defer after its own event has already been processed.
    private func scheduleHostTextMutationReadRetryIfNeeded(
        processIdentifier: pid_t,
        capturedGeneration: UInt64?,
        currentRetryState: RuntimeHostTextMutationReadRetryState?,
        reason: HostTextMutationRetryReason,
        purpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        readIntent: RuntimeAutocompleteRefreshReadIntent = .pipelinePreferred,
        firstSurfaceAcquisitionRetryCount: Int = 0,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        writingProjectionLeaseRevalidationRequirement:
            WritingProjectionLeaseRevalidationRequirement? = nil
    ) {
        guard let capturedGeneration else {
            failClosedWritingProjectionLeaseRevalidationAfterHostTextMutationRetry(
                processIdentifier: processIdentifier,
                requirement:
                    writingProjectionLeaseRevalidationRequirement,
                failure: "captureGenerationUnavailable"
            )
            return
        }
        let currentAttempt =
            currentRetryState?.capturedGeneration == capturedGeneration
                ? currentRetryState?.attempt ?? 0
                : 0
        guard currentAttempt < 3 else {
            record(
                "\(refreshEventPrefix).hostTextMutationReadRetryExhausted",
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "capturedGeneration": String(capturedGeneration),
                    "reason": reason.diagnosticDescription,
                    "purpose": purpose.diagnosticDescription,
                    "readIntent": readIntent.rawValue,
                    "retryAttempt": String(currentAttempt),
                    "fullContextRecoveryObligationID":
                        fullContextRecoveryObligation.map {
                            String($0.id)
                        } ?? "nil",
                ]
            )
            failClosedWritingProjectionLeaseRevalidationAfterHostTextMutationRetry(
                processIdentifier: processIdentifier,
                requirement:
                    writingProjectionLeaseRevalidationRequirement,
                failure: "retryExhausted"
            )
            return
        }
        let nextRetryState = RuntimeHostTextMutationReadRetryState(
            capturedGeneration: capturedGeneration,
            attempt: currentAttempt + 1
        )
        record(
            "\(refreshEventPrefix).hostTextMutationReadRetryScheduled",
            fields: [
                "processIdentifier": String(processIdentifier),
                "capturedGeneration": String(capturedGeneration),
                "reason": reason.diagnosticDescription,
                "purpose": purpose.diagnosticDescription,
                "readIntent": readIntent.rawValue,
                "retryAttempt": String(nextRetryState.attempt),
                "fullContextRecoveryObligationID":
                    fullContextRecoveryObligation.map {
                        String($0.id)
                    } ?? "nil",
            ]
        )
        scheduleRefresh(
            processIdentifier: processIdentifier,
            reason: reason.diagnosticDescription,
            purpose: purpose,
            timing: .normal,
            surfaceProofReason: surfaceProofReason,
            readIntent: readIntent,
            firstSurfaceAcquisitionRetryCount:
                firstSurfaceAcquisitionRetryCount,
            hostTextMutationReadRetryState: nextRetryState,
            fullContextRecoveryObligation:
                fullContextRecoveryObligation,
            writingProjectionLeaseRevalidationRequirement:
                writingProjectionLeaseRevalidationRequirement
        )
    }

    /// A lease recovery must not turn the generic bounded host-fence retry into
    /// a fresh attempt-zero episode forever. Once that exact full-context read
    /// cannot reach a stable capture boundary, retire its canonical progress
    /// owner and fail closed unless another authoritative read settles it first.
    private func failClosedWritingProjectionLeaseRevalidationAfterHostTextMutationRetry(
        processIdentifier: pid_t,
        requirement: WritingProjectionLeaseRevalidationRequirement?,
        failure: String
    ) {
        failClosedWritingProjectionLeaseRevalidation(
            processIdentifier: processIdentifier,
            requirement: requirement,
            failure: failure,
            runtimeResetReason:
                "stableWritingProjectionLeaseHostTextMutationRetryFailedClosed"
        )
    }

    private func failClosedWritingProjectionLeaseRevalidationAfterFirstSurfaceAcquisitionRetry(
        processIdentifier: pid_t,
        requirement: WritingProjectionLeaseRevalidationRequirement
    ) {
        failClosedWritingProjectionLeaseRevalidation(
            processIdentifier: processIdentifier,
            requirement: requirement,
            failure: "firstSurfaceAcquisitionRetryExhausted",
            runtimeResetReason:
                "stableWritingProjectionLeaseFirstSurfaceAcquisitionRetryFailedClosed"
        )
    }

    private func failClosedWritingProjectionLeaseRevalidation(
        processIdentifier: pid_t,
        requirement: WritingProjectionLeaseRevalidationRequirement?,
        failure: String,
        runtimeResetReason: String
    ) {
        guard let requirement,
              let pending =
                pendingWritingProjectionLeaseRevalidation,
              pending.processIdentifier == processIdentifier,
              pending.requirement == requirement,
              pipeline.writingProjectionLeaseRevalidationIsRequired(
                requirement
              ) else {
            return
        }
        if pendingRefresh?.processIdentifier == processIdentifier,
           pendingRefresh?.deferredRefresh?
                .writingProjectionLeaseRevalidationRequirement == requirement {
            // The reset subsumes only the exhausted exact recovery episode.
            // A deferred refresh for another requirement remains untouched.
            pendingRefresh?.deferredRefresh = nil
        }
        clearPendingWritingProjectionLeaseRevalidation(
            ifMatching: pending
        )
        record(
            "\(refreshEventPrefix).stableWritingProjectionLeaseRevalidationFailedClosed",
            fields: [
                "surfaceID": requirement.surfaceID,
                "processIdentifier": String(processIdentifier),
                "requirementGeneration":
                    String(requirement.generation),
                "reason": failure,
            ]
        )
        Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled,
                  let self,
                  self.pipeline
                    .writingProjectionLeaseRevalidationIsRequired(
                        requirement
                    ) else {
                return
            }
            await self.resetRuntime(
                requirement.surfaceID,
                runtimeResetReason
            )
            self.restoreWritingProjectionLeaseRevalidationOwnershipIfNeeded(
                requirement,
                firstSurfaceAcquisitionRetryCount:
                    pending.firstSurfaceAcquisitionRetryCount
            )
        }
    }

    /// Surface-policy decisions synchronously mutate AutoComplete session
    /// state. A decision derived from a host read is therefore part of the
    /// same capture-to-commit transaction as the eventual surface update.
    /// When the boundary changed, leave the session untouched and enqueue the
    /// same bounded recovery used for a read or final-update commit miss.
    private func committedSurfaceRefreshDecision(
        _ decision: AutocompleteSurfaceRefreshCommand?,
        processIdentifier: pid_t,
        commitFence: RuntimeHostTextMutationCommitFence,
        currentRetryState:
            RuntimeHostTextMutationReadRetryState? = nil,
        reason: HostTextMutationRetryReason,
        purpose: RuntimeAutocompleteRefreshPurpose,
        surfaceProofReason:
            RuntimeSurfaceProofRefreshReason?,
        readIntent:
            RuntimeAutocompleteRefreshReadIntent =
                .pipelinePreferred,
        firstSurfaceAcquisitionRetryCount: Int = 0,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation? = nil,
        writingProjectionLeaseRevalidationRequirement:
            WritingProjectionLeaseRevalidationRequirement? = nil,
        shouldContinue: @escaping @MainActor () -> Bool
    ) -> AutocompleteSurfaceRefreshCommand? {
        guard let decision else {
            guard !Task.isCancelled, shouldContinue() else {
                return nil
            }
            scheduleHostTextMutationReadRetryIfNeeded(
                processIdentifier: processIdentifier,
                capturedGeneration:
                    HostTextMutationCaptureFence.latestGeneration(
                        for: processIdentifier
                    ) ??
                    commitFence.snapshot.capturedGeneration,
                currentRetryState: currentRetryState,
                reason: reason,
                purpose: purpose,
                surfaceProofReason: surfaceProofReason,
                readIntent: readIntent,
                firstSurfaceAcquisitionRetryCount:
                    firstSurfaceAcquisitionRetryCount,
                fullContextRecoveryObligation:
                    fullContextRecoveryObligation,
                writingProjectionLeaseRevalidationRequirement:
                    writingProjectionLeaseRevalidationRequirement
            )
            return nil
        }
        return decision
    }

    private func recordHostTextMutationReadDeferred(
        context: String,
        deferral: RuntimeHostTextMutationReadDeferral
    ) {
        var fields = RuntimeHostTextMutationReadFence
            .snapshotFields(
                deferral.before,
                prefix: "before"
            )
        if let after = deferral.after {
            fields.merge(
                RuntimeHostTextMutationReadFence.snapshotFields(
                    after,
                    prefix: "after"
                )
            ) { current, _ in current }
        }
        fields["context"] = context
        fields["stage"] = deferral.stage
        fields["deferredReason"] = deferral.reason
        record(
            "\(refreshEventPrefix).hostTextMutationReadDeferred",
            fields: fields
        )
    }

    private func recordGeometryUnstableSurfaceProofRefresh(
        surface: SuggestionSurfaceState,
        previousSurface: SuggestionSurfaceState,
        decision: AutocompleteSurfaceRefreshCommand,
        extraFields: [String: String] = [:]
    ) {
        record(
            "\(surfaceProofRefreshEventPrefix).geometryUnstable",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging([
                    "decision": decision.diagnosticDescription,
                    "previousProofKind": previousSurface.proofKind.rawValue,
                    "previousRevisionId": String(previousSurface.revisionId),
                ].merging(extraFields) { fields, _ in fields }) { surface, _ in surface }
        )
    }

    private func recordPlacementNotReadySurfaceProofRefresh(
        surface: SuggestionSurfaceState,
        previousSurface: SuggestionSurfaceState,
        decision: AutocompleteSurfaceRefreshCommand,
        extraFields: [String: String] = [:]
    ) {
        record(
            "\(surfaceProofRefreshEventPrefix).placementNotReady",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging([
                    "decision": decision.diagnosticDescription,
                    "previousProofKind": previousSurface.proofKind.rawValue,
                    "previousRevisionId": String(previousSurface.revisionId),
                ].merging(extraFields) { fields, _ in fields }) { surface, _ in surface }
        )
    }

    private func recordAcceptedSurfaceReadPlan(
        _ plan: AcceptedSurfaceReadPlan
    ) {
        guard let diagnostic = plan.diagnostic,
              let decision = plan.decision else {
            return
        }
        switch diagnostic.kind {
        case .surfaceDecision:
            recordSurfaceDecision(
                event: diagnostic.event,
                surface: diagnostic.surface,
                fields: diagnosticFields(
                    reason: diagnostic.reason,
                    fields: acceptedSurfaceReadPlanFields(for: plan, includeDecision: true)
                )
            )

        case .geometryDecision:
            recordGeometryDecision(
                event: diagnostic.event,
                surface: diagnostic.surface,
                previousSurface: diagnostic.previousSurface,
                decision: decision,
                diagnosticReason: diagnostic.reason,
                extraFields: acceptedSurfaceReadPlanFields(for: plan, includeDecision: false)
            )

        case .surfaceProofPlacement:
            guard let previousSurface = diagnostic.previousSurface else {
                return
            }
            recordPlacementNotReadySurfaceProofRefresh(
                surface: diagnostic.surface,
                previousSurface: previousSurface,
                decision: decision,
                extraFields: acceptedSurfaceReadPlanFields(for: plan, includeDecision: false)
            )

        case .surfaceProofGeometry:
            guard let previousSurface = diagnostic.previousSurface else {
                return
            }
            recordGeometryUnstableSurfaceProofRefresh(
                surface: diagnostic.surface,
                previousSurface: previousSurface,
                decision: decision,
                extraFields: acceptedSurfaceReadPlanFields(for: plan, includeDecision: false)
            )
        }
    }

    private func acceptedSurfaceReadPlanFields(
        for plan: AcceptedSurfaceReadPlan,
        includeDecision: Bool
    ) -> [String: String] {
        var fields = [
            "plan": plan.diagnosticDescription,
            "applyBeforeRetry": RuntimePipelineDiagnostics.bool(plan.applyBeforeRetry),
        ]
        if includeDecision,
           let decision = plan.decision {
            fields["decision"] = decision.diagnosticDescription
        }
        if let retryReason = plan.retryReason {
            fields["retryReason"] = retryReason
        }
        return fields
    }

    private func recordSurfaceDecision(
        event: String,
        surface: SuggestionSurfaceState,
        fields: [String: String]
    ) {
        record(
            "\(refreshEventPrefix).\(event)",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging(fields) { surface, _ in surface }
        )
    }

    private func recordGeometryDecision(
        event: String,
        surface: SuggestionSurfaceState,
        previousSurface: SuggestionSurfaceState?,
        decision: AutocompleteSurfaceRefreshCommand,
        diagnosticReason: String?,
        extraFields: [String: String] = [:]
    ) {
        record(
            "\(refreshEventPrefix).\(event)",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging(diagnosticFields(reason: diagnosticReason, fields: [
                    "decision": decision.diagnosticDescription,
                    "previousProofKind": previousSurface?.proofKind.rawValue ?? "nil",
                    "previousRevisionId": previousSurface.map { String($0.revisionId) } ?? "nil",
                ].merging(extraFields) { fields, _ in fields })) { surface, _ in surface }
        )
    }

    private func diagnosticFields(
        reason: String?,
        fields: [String: String]
    ) -> [String: String] {
        guard let reason else { return fields }
        return fields.merging(["reason": reason]) { fields, _ in fields }
    }

    private func advanceRefreshGeneration() {
        refreshGeneration &+= 1
        if refreshGeneration == 0 {
            refreshGeneration = 1
        }
    }

    private func shouldPreservePendingRefresh(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming,
        delayNanoseconds: UInt64,
        priority: RuntimeAutocompleteRefreshPriority,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        firstSurfaceAcquisitionRetryCount: Int,
        hostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState?,
        fullContextRecoveryObligation:
            AutocompleteFullContextRecoveryObligation?,
        writingProjectionLeaseRevalidationRequirement:
            WritingProjectionLeaseRevalidationRequirement?
    ) -> Bool {
        guard !pending.isExecuting,
              pending.processIdentifier == processIdentifier else {
            return false
        }
        guard pending.writingProjectionLeaseRevalidationRequirement ==
                writingProjectionLeaseRevalidationRequirement else {
            return false
        }
        if writingProjectionLeaseRevalidationRequirement != nil,
           pending.firstSurfaceAcquisitionRetryCount !=
                firstSurfaceAcquisitionRetryCount {
            // The scheduled task captured the old count. Replace it rather than
            // transplanting a newer obligation-owned budget into stale work.
            return false
        }
        return RuntimeAutocompleteRefreshMergePolicy.pendingMetadataSelection(
            existingPriority: pending.priority,
            incomingPriority: priority,
            existingSurfaceProofReason: pending.surfaceProofReason,
            incomingSurfaceProofReason: surfaceProofReason,
            hasEquivalentRequestIdentity: pending.reason == reason &&
                pending.purpose == purpose &&
                pending.timing == timing &&
                pending.firstSurfaceAcquisitionRetryCount ==
                    firstSurfaceAcquisitionRetryCount &&
                pending.hostTextMutationReadRetryState ==
                    hostTextMutationReadRetryState &&
                pending.fullContextRecoveryObligation ==
                    fullContextRecoveryObligation,
            existingDelayNanoseconds: pending.delayNanoseconds,
            incomingDelayNanoseconds: delayNanoseconds
        ) == .existing
    }

    private func mergeHostTextMutationReadRetryState(
        existing: RuntimeHostTextMutationReadRetryState?,
        incoming: RuntimeHostTextMutationReadRetryState?
    ) -> RuntimeHostTextMutationReadRetryState? {
        guard let existing else { return incoming }
        guard let incoming else { return existing }
        if existing.capturedGeneration == incoming.capturedGeneration {
            return RuntimeHostTextMutationReadRetryState(
                capturedGeneration: existing.capturedGeneration,
                attempt: max(existing.attempt, incoming.attempt)
            )
        }
        return incoming.capturedGeneration > existing.capturedGeneration
            ? incoming
            : existing
    }

    private func mergeDeferredRefresh(
        existing: DeferredRuntimeAutocompleteRefresh?,
        incoming: DeferredRuntimeAutocompleteRefresh
    ) -> DeferredRuntimeAutocompleteRefresh {
        guard let existing,
              existing.processIdentifier == incoming.processIdentifier else {
            return incoming
        }
        let existingIsViewportPlacementRead =
            existing.surfaceProofReason == .viewportChanged &&
            existing.readIntent == .surfaceOnly
        let incomingIsViewportPlacementRead =
            incoming.surfaceProofReason == .viewportChanged &&
            incoming.readIntent == .surfaceOnly
        if existing.fullContextRecoveryObligation != nil,
           incomingIsViewportPlacementRead {
            // A newer viewport pulse must keep its cheap live placement read.
            // That read will observe the still-current obligation and restart
            // the trailing quiet period after it commits.
            return incoming
        }
        if incoming.fullContextRecoveryObligation != nil,
           existingIsViewportPlacementRead {
            // Do not merge an expired quiet-period recovery into a viewport
            // read that has not yet executed. The live read owns the newer
            // viewport state and will schedule the recovery again.
            return existing
        }
        let metadataSelection = RuntimeAutocompleteRefreshMergePolicy.deferredMetadataSelection(
            existingPriority: existing.purpose.priority,
            incomingPriority: incoming.purpose.priority
        )
        let metadata = metadataSelection == .existing ? existing : incoming
        let mergedReadIntent =
            RuntimeAutocompleteRefreshMergePolicy.mergedReadIntent(
                existing: existing.readIntent,
                incoming: incoming.readIntent
            )
        let mergedReadScope = mergedReadIntent.effectiveScope(
            preferred: pipeline.preferredReadScope,
            hasPreviousSurface: pipeline.currentSurfaceProof != nil
        )
        let canonicalWritingProjectionLeaseRevalidationRequirement =
            self.effectiveWritingProjectionLeaseRevalidationRequirement(
                explicitRequirement: nil,
                processIdentifier: incoming.processIdentifier,
                readScope: mergedReadScope
            )
        let mergedWritingProjectionLeaseRevalidationRequirement =
            canonicalWritingProjectionLeaseRevalidationRequirement ??
                incoming.writingProjectionLeaseRevalidationRequirement ??
                existing.writingProjectionLeaseRevalidationRequirement
        let mergedFirstSurfaceAcquisitionRetryCount: Int
        if let mergedWritingProjectionLeaseRevalidationRequirement {
            // The canonical owner is authoritative. This rejects contaminated
            // refresh metadata and gives a new requirement a fresh zero budget.
            mergedFirstSurfaceAcquisitionRetryCount =
                effectiveFirstSurfaceAcquisitionRetryCount(
                    requestedCount:
                        incoming.firstSurfaceAcquisitionRetryCount,
                    requestedRequirement:
                        incoming
                            .writingProjectionLeaseRevalidationRequirement,
                    effectiveRequirement:
                        mergedWritingProjectionLeaseRevalidationRequirement,
                    processIdentifier: incoming.processIdentifier
                )
        } else {
            mergedFirstSurfaceAcquisitionRetryCount =
                metadata.firstSurfaceAcquisitionRetryCount
        }
        let mergedHostTextMutationReadRetryState:
            RuntimeHostTextMutationReadRetryState?
        if existing.writingProjectionLeaseRevalidationRequirement ==
                mergedWritingProjectionLeaseRevalidationRequirement,
           incoming.writingProjectionLeaseRevalidationRequirement ==
                mergedWritingProjectionLeaseRevalidationRequirement {
            mergedHostTextMutationReadRetryState =
                mergeHostTextMutationReadRetryState(
                    existing:
                        existing.hostTextMutationReadRetryState,
                    incoming:
                        incoming.hostTextMutationReadRetryState
                )
        } else if incoming
            .writingProjectionLeaseRevalidationRequirement ==
                mergedWritingProjectionLeaseRevalidationRequirement {
            mergedHostTextMutationReadRetryState =
                incoming.hostTextMutationReadRetryState
        } else if existing
            .writingProjectionLeaseRevalidationRequirement ==
                mergedWritingProjectionLeaseRevalidationRequirement {
            mergedHostTextMutationReadRetryState =
                existing.hostTextMutationReadRetryState
        } else {
            mergedHostTextMutationReadRetryState = nil
        }
        return DeferredRuntimeAutocompleteRefresh(
            processIdentifier: metadata.processIdentifier,
            reason: metadata.reason,
            purpose: metadata.purpose,
            timing: metadata.timing,
            surfaceProofReason: metadata.surfaceProofReason,
            readIntent: mergedReadIntent,
            firstSurfaceAcquisitionRetryCount:
                mergedFirstSurfaceAcquisitionRetryCount,
            hostTextMutationReadRetryState:
                mergedHostTextMutationReadRetryState,
            fullContextRecoveryObligation:
                metadata.fullContextRecoveryObligation,
            writingProjectionLeaseRevalidationRequirement:
                mergedWritingProjectionLeaseRevalidationRequirement
        )
    }

    private func surfaceProofPendingRefreshDecision(
        for pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: RuntimeSurfaceProofRefreshReason
    ) -> SurfaceProofPendingRefreshDecision {
        if pending.fullContextRecoveryObligation != nil {
            return .preempt(
                reason:
                    "\(reason.rawValue)PreemptsTrailingFullContextRecovery"
            )
        }
        switch reason {
        case .appSwitch:
            guard pending.processIdentifier == processIdentifier else {
                return .preempt(reason: "appSwitchDifferentProcess")
            }
            if pending.surfaceProofReason == .appSwitch {
                return .skip(reason: "sameProcessAppSwitchSurfaceProofPending")
            }
            if isAppOrFocusSurfaceProofRefresh(pending) {
                return .preempt(reason: "appSwitchSameProcessFocusPendingRefresh")
            }
            return .preempt(reason: "appSwitchSameProcessNonFocusPendingRefresh")

        case .mouseFocusChanged:
            if pending.processIdentifier == processIdentifier {
                if isAppOrFocusSurfaceProofRefresh(pending) {
                    return .preempt(reason: "mouseFocusSameProcessAppOrFocusPendingRefresh")
                }
                return .preempt(reason: "mouseFocusSameProcessNonFocusPendingRefresh")
            }
            return .preempt(reason: "mouseFocusDifferentProcessPendingRefresh")

        case .viewportChanged:
            guard pending.processIdentifier == processIdentifier else {
                return .preempt(reason: "viewportChangedDifferentProcess")
            }
            return pending.isExecuting
                ? .deferAfterPending(reason: "viewportChangedAfterReadMayHaveStarted")
                : .skip(reason: "pendingRefreshWillReadAfterViewportChange")

        case .hostTextSettled:
            guard pending.processIdentifier == processIdentifier else {
                return .preempt(reason: "hostTextSettledDifferentProcess")
            }
            return pending.isExecuting
                ? .deferAfterPending(reason: "hostTextSettledAfterReadMayHaveStarted")
                : .preempt(reason: "hostTextSettledRequiresAuthoritativeRead")

        case .caretMoved,
             .nonTextKeyCommand:
            return .skip(reason: "conservativePendingRefreshSkip")
        }
    }

    private func deferSurfaceProofRefreshAfterPending(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: RuntimeSurfaceProofRefreshReason,
        deferReason: String
    ) {
        guard self.pendingRefresh?.id == pending.id else { return }
        let existingDeferredRefresh = pending.deferredRefresh
        let deferredReason = reason == .hostTextSettled
            ? "surfaceProofRefreshHostTextSettled"
            : "surfaceProofRefreshViewportChanged"
        let incomingDeferredRefresh = DeferredRuntimeAutocompleteRefresh(
            processIdentifier: processIdentifier,
            reason: deferredReason,
            purpose: .surfaceProof,
            timing: .typingFlow,
            surfaceProofReason: reason,
            readIntent: .surfaceOnly,
            firstSurfaceAcquisitionRetryCount: 0,
            hostTextMutationReadRetryState: nil,
            fullContextRecoveryObligation: nil,
            writingProjectionLeaseRevalidationRequirement: nil
        )
        let mergedDeferredRefresh = mergeDeferredRefresh(
            existing: existingDeferredRefresh,
            incoming: incomingDeferredRefresh
        )
        self.pendingRefresh?.deferredRefresh = mergedDeferredRefresh
        record(
            "\(surfaceProofRefreshEventPrefix).deferredAfterPendingRefresh",
            fields: surfaceProofPendingRefreshDiagnosticFields(
                pending,
                processIdentifier: processIdentifier,
                reason: reason
            ).merging([
                "decision": "deferAfterPending",
                "deferReason": deferReason,
                "preservedExistingDeferredRefresh": RuntimePipelineDiagnostics.bool(
                    existingDeferredRefresh != nil
                ),
                "incomingReadIntent": incomingDeferredRefresh.readIntent.rawValue,
                "effectiveReadIntent": mergedDeferredRefresh.readIntent.rawValue,
            ]) { fields, _ in fields }
        )
    }

    private func isAppOrFocusSurfaceProofRefresh(
        _ pending: PendingRuntimeAutocompleteRefresh
    ) -> Bool {
        switch pending.surfaceProofReason {
        case .some(.appSwitch),
             .some(.mouseFocusChanged):
            return true
        case .some(.caretMoved),
             .some(.viewportChanged),
             .some(.nonTextKeyCommand),
             .some(.hostTextSettled),
             .none:
            return false
        }
    }

    private func shouldBypassPendingTextMutationDefer(
        reason: RuntimeSurfaceProofRefreshReason,
        preemptedPendingRefresh: Bool
    ) -> Bool {
        if reason == .hostTextSettled {
            return true
        }
        guard preemptedPendingRefresh else {
            return false
        }
        switch reason {
        case .appSwitch,
             .mouseFocusChanged:
            return true
        case .caretMoved,
             .viewportChanged,
             .nonTextKeyCommand,
             .hostTextSettled:
            return false
        }
    }

    private func shouldDeferUntilExecutingFirstSurfaceAcquisitionCompletes(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        purpose: RuntimeAutocompleteRefreshPurpose
    ) -> Bool {
        pending.isExecuting &&
            pending.processIdentifier == processIdentifier &&
            pipeline.currentSurfaceProof == nil &&
            canParticipateInFirstSurfaceAcquisition(purpose: pending.purpose) &&
            canParticipateInFirstSurfaceAcquisition(purpose: purpose)
    }

    private func canParticipateInFirstSurfaceAcquisition(
        purpose: RuntimeAutocompleteRefreshPurpose
    ) -> Bool {
        switch purpose {
        case .textMutation, .surfaceProof, .fullContextRecovery:
            return true
        case .acceptance,
             .textSettlement,
             .placementSettlement,
             .geometrySettlement,
             .retry:
            return false
        }
    }

    private func shouldDeferModelBearingFirstSurfaceAcquisition(
        previousSurface: SuggestionSurfaceState?,
        purpose: RuntimeAutocompleteRefreshPurpose
    ) -> Bool {
        previousSurface == nil &&
            canParticipateInFirstSurfaceAcquisition(purpose: purpose) &&
            pipeline.currentSurfaceProof == nil &&
            pendingRefresh?.isExecuting == true &&
            pendingRefresh?.deferredRefresh != nil
    }

    private func recordSurfaceProofPendingRefreshSkipped(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: RuntimeSurfaceProofRefreshReason,
        skipReason: String
    ) {
        record(
            "\(surfaceProofRefreshEventPrefix).pendingRefreshSkipped",
            fields: surfaceProofPendingRefreshDiagnosticFields(
                pending,
                processIdentifier: processIdentifier,
                reason: reason
            ).merging([
                "decision": "preservePending",
                "skippedReason": "pendingScheduledRefresh",
                "policyReason": skipReason,
            ]) { fields, _ in fields }
        )
    }

    private func recordSurfaceProofPendingRefreshPreempted(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: RuntimeSurfaceProofRefreshReason,
        preemptReason: String
    ) {
        let event: String
        switch reason {
        case .appSwitch:
            event = "\(surfaceProofRefreshEventPrefix).pendingRefreshPreemptedByAppSwitch"
        case .mouseFocusChanged:
            event = "\(surfaceProofRefreshEventPrefix).pendingRefreshPreemptedByMouseFocus"
        case .caretMoved,
             .viewportChanged,
             .nonTextKeyCommand,
             .hostTextSettled:
            event = "\(surfaceProofRefreshEventPrefix).pendingRefreshPreempted"
        }
        record(
            event,
            fields: surfaceProofPendingRefreshDiagnosticFields(
                pending,
                processIdentifier: processIdentifier,
                reason: reason
            ).merging([
                "decision": "preemptPending",
                "preemptedBy": reason.rawValue,
                "preemptReason": preemptReason,
            ]) { fields, _ in fields }
        )
    }

    private func surfaceProofPendingRefreshDiagnosticFields(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: RuntimeSurfaceProofRefreshReason
    ) -> [String: String] {
        [
            "processIdentifier": String(processIdentifier),
            "reason": reason.rawValue,
            "currentGeneration": String(refreshGeneration),
            "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
            "pendingRefreshID": String(pending.id),
            "pendingProcessIdentifier": String(pending.processIdentifier),
            "pendingReason": pending.reason,
            "pendingPurpose": pending.purpose.diagnosticDescription,
            "pendingTiming": pending.timing.rawValue,
            "pendingDelayMs": String(Double(pending.delayNanoseconds) / 1_000_000),
            "pendingPriority": pending.priority.diagnosticDescription,
            "pendingGeneration": String(pending.generation),
            "pendingSurfaceProofReason": pending.surfaceProofReason?.rawValue ?? "nil",
            "pendingReadIntent": pending.readIntent.rawValue,
            "pendingFirstSurfaceAcquisitionRetryCount": String(pending.firstSurfaceAcquisitionRetryCount),
            "pendingIsExecuting": RuntimePipelineDiagnostics.bool(pending.isExecuting),
            "pendingIsAppOrFocusSurfaceProof": RuntimePipelineDiagnostics.bool(
                isAppOrFocusSurfaceProofRefresh(pending)
            ),
            "pendingDeferredReason": pending.deferredRefresh?.reason ?? "nil",
            "pendingDeferredSurfaceProofReason": pending.deferredRefresh?.surfaceProofReason?.rawValue ?? "nil",
        ]
    }

    private func recordRefreshCoalesced(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming,
        delayNanoseconds: UInt64,
        priority: RuntimeAutocompleteRefreshPriority,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        firstSurfaceAcquisitionRetryCount: Int,
        extraFields: [String: String] = [:]
    ) {
        record(
            "\(refreshEventPrefix).coalesced",
            fields: refreshSchedulingDiagnosticFields(
                pending,
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                timing: timing,
                delayNanoseconds: delayNanoseconds,
                priority: priority,
                generation: pending.generation,
                surfaceProofReason: surfaceProofReason,
                firstSurfaceAcquisitionRetryCount: firstSurfaceAcquisitionRetryCount
            ).merging(
                ["decision": "preservePending"].merging(extraFields) { fields, _ in fields }
            ) { fields, _ in fields }
        )
    }

    private func recordRefreshReplaced(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming,
        delayNanoseconds: UInt64,
        priority: RuntimeAutocompleteRefreshPriority,
        generation: UInt64,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        firstSurfaceAcquisitionRetryCount: Int,
        extraFields: [String: String] = [:]
    ) {
        record(
            "\(refreshEventPrefix).replaced",
            fields: refreshSchedulingDiagnosticFields(
                pending,
                processIdentifier: processIdentifier,
                reason: reason,
                purpose: purpose,
                timing: timing,
                delayNanoseconds: delayNanoseconds,
                priority: priority,
                generation: generation,
                surfaceProofReason: surfaceProofReason,
                firstSurfaceAcquisitionRetryCount: firstSurfaceAcquisitionRetryCount
            ).merging(
                [
                    "decision": "replacePending",
                ].merging(extraFields) { fields, _ in fields }
            ) { fields, _ in fields }
        )
    }

    private func refreshSchedulingDiagnosticFields(
        _ pending: PendingRuntimeAutocompleteRefresh,
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming,
        delayNanoseconds: UInt64,
        priority: RuntimeAutocompleteRefreshPriority,
        generation: UInt64,
        surfaceProofReason: RuntimeSurfaceProofRefreshReason?,
        firstSurfaceAcquisitionRetryCount: Int
    ) -> [String: String] {
        [
            "processIdentifier": String(processIdentifier),
            "reason": reason,
            "purpose": purpose.diagnosticDescription,
            "timing": timing.rawValue,
            "delayMs": String(Double(delayNanoseconds) / 1_000_000),
            "priority": priority.diagnosticDescription,
            "generation": String(generation),
            "surfaceProofReason": surfaceProofReason?.rawValue ?? "nil",
            "firstSurfaceAcquisitionRetryCount": String(firstSurfaceAcquisitionRetryCount),
            "pendingRefreshID": String(pending.id),
            "pendingProcessIdentifier": String(pending.processIdentifier),
            "pendingReason": pending.reason,
            "pendingPurpose": pending.purpose.diagnosticDescription,
            "pendingTiming": pending.timing.rawValue,
            "pendingDelayMs": String(Double(pending.delayNanoseconds) / 1_000_000),
            "pendingPriority": pending.priority.diagnosticDescription,
            "pendingGeneration": String(pending.generation),
            "pendingSurfaceProofReason": pending.surfaceProofReason?.rawValue ?? "nil",
            "pendingReadIntent": pending.readIntent.rawValue,
            "pendingFirstSurfaceAcquisitionRetryCount": String(pending.firstSurfaceAcquisitionRetryCount),
            "pendingIsExecuting": RuntimePipelineDiagnostics.bool(pending.isExecuting),
        ]
    }

    private func displaySettlementSchedulingDiagnosticFields(
        _ decision: RuntimeAutocompleteRefreshDelayDecision,
        committed: Bool
    ) -> [String: String] {
        [
            "displaySettlementStateCommitted":
                RuntimePipelineDiagnostics.bool(committed),
            "displaySettlementPreviousProcessIdentifier":
                decision.previousDisplaySettlementState.map {
                    String($0.processIdentifier)
                } ?? "nil",
            "displaySettlementPreviousKind":
                decision.previousDisplaySettlementState?.kind.rawValue ??
                "nil",
            "displaySettlementPreviousAttempt":
                decision.previousDisplaySettlementState.map {
                    String($0.attempt)
                } ?? "nil",
            "displaySettlementNextProcessIdentifier":
                decision.nextDisplaySettlementState.map {
                    String($0.processIdentifier)
                } ?? "nil",
            "displaySettlementNextKind":
                decision.nextDisplaySettlementState?.kind.rawValue ??
                "nil",
            "displaySettlementNextAttempt":
                decision.nextDisplaySettlementState.map {
                    String($0.attempt)
                } ?? "nil",
        ]
    }

    private func clearDisplaySettlementRetryState(
        kind: DisplaySettlementRetryKind
    ) {
        guard displaySettlementRetryState?.kind == kind else { return }
        displaySettlementRetryState = nil
    }

    private func shouldRetryFirstSurfaceAcquisition(
        previousSurface: SuggestionSurfaceState?,
        readScope: AutocompleteReadScope,
        purpose: RuntimeAutocompleteRefreshPurpose,
        retryCount: Int
    ) -> Bool {
        guard firstSurfaceAcquisitionRetryLimit > 0,
              previousSurface == nil,
              pipeline.currentSurfaceProof == nil,
              readScope == .fullContext,
              retryCount < firstSurfaceAcquisitionRetryLimit else {
            return false
        }
        return canParticipateInFirstSurfaceAcquisition(purpose: purpose)
    }

    private func firstSurfaceAcquisitionRetryIsExhausted(
        previousSurface: SuggestionSurfaceState?,
        readScope: AutocompleteReadScope,
        retryCount: Int
    ) -> Bool {
        guard firstSurfaceAcquisitionRetryLimit > 0,
              previousSurface == nil,
              pipeline.currentSurfaceProof == nil,
              readScope == .fullContext,
              retryCount >= firstSurfaceAcquisitionRetryLimit else {
            return false
        }
        return true
    }

    private func finishPendingRefresh(id refreshId: UInt64) {
        guard pendingRefresh?.id == refreshId else {
            return
        }
        let deferredRefresh = pendingRefresh?.deferredRefresh
        pendingRefresh = nil
        if let deferredRefresh,
           activeProcessIdentifier() == deferredRefresh.processIdentifier,
           deferredWritingProjectionLeaseWorkIsCurrent(
               deferredRefresh
           ) {
            scheduleRefresh(
                processIdentifier: deferredRefresh.processIdentifier,
                reason: deferredRefresh.reason,
                purpose: deferredRefresh.purpose,
                timing: deferredRefresh.timing,
                surfaceProofReason: deferredRefresh.surfaceProofReason,
                readIntent: deferredRefresh.readIntent,
                firstSurfaceAcquisitionRetryCount:
                    deferredRefresh.firstSurfaceAcquisitionRetryCount,
                hostTextMutationReadRetryState:
                    deferredRefresh.hostTextMutationReadRetryState,
                fullContextRecoveryObligation:
                    deferredRefresh.fullContextRecoveryObligation,
                writingProjectionLeaseRevalidationRequirement:
                    deferredRefresh
                        .writingProjectionLeaseRevalidationRequirement
            )
        }
        resumePendingWritingProjectionLeaseRevalidationIfNeeded()
    }

    private func deferredWritingProjectionLeaseWorkIsCurrent(
        _ deferredRefresh: DeferredRuntimeAutocompleteRefresh
    ) -> Bool {
        guard let requirement = deferredRefresh
            .writingProjectionLeaseRevalidationRequirement else {
            return true
        }
        guard let pending = pendingWritingProjectionLeaseRevalidation,
              pending.hasSameIdentity(
                  requirement: requirement,
                  processIdentifier:
                      deferredRefresh.processIdentifier
              ) else {
            return false
        }
        return pipeline.writingProjectionLeaseRevalidationIsRequired(
            requirement
        )
    }

    private func surfaceTextChangeInteraction(
        before previousSuggestionSurface: SuggestionSurfaceState?,
        after currentSuggestionSurface: SuggestionSurfaceState
    ) -> SuggestionInteraction? {
        guard let previousSuggestionSurface,
              previousSuggestionSurface.surfaceID == currentSuggestionSurface.surfaceID,
              currentSuggestionSurface.revisionId > previousSuggestionSurface.revisionId,
              !SuggestionTextBytes.equals(
                  previousSuggestionSurface.draft,
                  currentSuggestionSurface.draft
              ) else {
            return nil
        }
        return .surfaceTextChanged(
            before: previousSuggestionSurface,
            after: currentSuggestionSurface
        )
    }

    private func record(
        _ name: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard RuntimePipelineDiagnostics.isEnabled else { return }
        RuntimePipelineDiagnostics.record(
            name,
            appBundleId: currentAppBundleId,
            fields: fields()
        )
        #else
        _ = name
        #endif
    }

    private var currentAppBundleId: String? {
        appBundleIdProvider?() ?? appBundleId
    }
}

@_spi(Validation) public enum RuntimeAutocompleteRefreshReadIntentValidation {
    public static func effectiveScope(
        preferred: AutocompleteReadScope,
        forceSurfaceOnly: Bool,
        hasPreviousSurface: Bool
    ) -> AutocompleteReadScope {
        let intent: RuntimeAutocompleteRefreshReadIntent = forceSurfaceOnly
            ? .surfaceOnly
            : .pipelinePreferred
        return intent.effectiveScope(
            preferred: preferred,
            hasPreviousSurface: hasPreviousSurface
        )
    }
}
