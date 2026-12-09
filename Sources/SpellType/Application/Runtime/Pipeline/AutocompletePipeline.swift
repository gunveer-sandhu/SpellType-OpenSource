import Dispatch
import Foundation
import SpellTypeAutoComplete
import SpellTypeInferenceContracts
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

public enum AutocompleteAcceptanceResult: Equatable, Sendable {
    case accepted(acceptedText: String, surface: SuggestionSurfaceState)
    case rejected(AutocompleteAcceptanceRejection)
}

/// Ownership token for the gap between consuming a physical Tab and beginning
/// its acceptance transaction. Unrelated model or surface mutations must not
/// enter that gap and steal the user's already-consumed input.
public struct AutocompleteAcceptanceStartLease: Equatable, Sendable {
    fileprivate let id: UInt64
}

/// Identifies one expired surrounding-context lease without conflating it with
/// unrelated reasons the runtime may currently prefer a full-context read.
/// The pipeline retains this exact obligation until authoritative full-context
/// evidence settles it or the owning suggestion work becomes obsolete.
struct WritingProjectionLeaseRevalidationRequirement: Equatable, Sendable {
    let generation: UInt64
    let surfaceID: String
}

/// A single-slot, thread-safe handoff from token generation to the main-actor
/// session. Prefixes remain off the main actor until the session reports that
/// initial reveal, typed-ahead reconciliation, or top-up extension is possible;
/// while interested, only the newest prefix is retained.
private final class AutocompleteProvenModelPrefixMailbox: @unchecked Sendable {
    let stream: AsyncStream<AutocompleteProvenModelPrefix>

    private let continuation:
        AsyncStream<AutocompleteProvenModelPrefix>.Continuation
    private let lock = NSLock()
    private var latest: AutocompleteProvenModelPrefix?
    private var isInterested = false
    private var isFinished = false

    init() {
        var capturedContinuation:
            AsyncStream<AutocompleteProvenModelPrefix>.Continuation?
        stream = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!
    }

    func offer(_ progress: AutocompleteProvenModelPrefix) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        latest = progress
        let shouldYield = isInterested
        lock.unlock()
        if shouldYield {
            continuation.yield(progress)
        }
    }

    func setInterested(_ interested: Bool) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        let becameInterested = interested && !isInterested
        isInterested = interested
        let progress = becameInterested ? latest : nil
        lock.unlock()
        if let progress {
            continuation.yield(progress)
        }
    }

    func finish() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        latest = nil
        lock.unlock()
        continuation.finish()
    }
}

public struct AutocompleteAcceptanceRejection: Equatable, Sendable {
    public let reason: String
    public let injectionAttempted: Bool?
    public let injectionPosted: Bool?
    public let retainedVisibleAcceptance: Bool

    public init(
        reason: String,
        injectionAttempted: Bool? = nil,
        injectionPosted: Bool? = nil,
        retainedVisibleAcceptance: Bool = false
    ) {
        self.reason = reason
        self.injectionAttempted = injectionAttempted
        self.injectionPosted = injectionPosted
        self.retainedVisibleAcceptance = retainedVisibleAcceptance
    }
}

@MainActor
public final class AutocompletePipeline {
    private enum RuntimeGenerationGuardedCommit<Value> {
        case staleRuntimeGeneration
        case committed(Value)
    }

    private enum WritingProjectionAnchorAvailability: Equatable {
        case usable
        case suspendedAwaitingFullContext
    }

    private struct WritingProjectionAnchor {
        let writing: WritingAutocompleteContract
        let surface: SuggestionSurfaceState
        let establishedAtUptimeNanoseconds: UInt64
        let hostTextMutationCommitFence:
            RuntimeHostTextMutationCommitFence
        let availability: WritingProjectionAnchorAvailability
    }

    private enum SurfaceRefreshCommitKind {
        case idleRecovered(projectionMode: String)
        case draftDivergenceRecovered(projectionMode: String)
        case standard(stableWritingProjectionExpired: Bool)
    }

    private struct SurfaceRefreshCommit {
        let update: AutocompleteSessionUpdate
        let kind: SurfaceRefreshCommitKind
    }

    public static let defaultStableWritingProjectionMaximumAgeNanoseconds: UInt64 = 5_000_000_000

    private struct TracedModelRequest: Sendable {
        let request: AutocompleteModelRequest
        let traceId: String?
    }

    private struct RuntimeCancellationCachePolicyDecision {
        let policy: AutocompleteCancellationCachePolicy
        let source: String
        let nilSurfacePreservedActiveCache: Bool
    }

    private struct PendingSessionMutation {
        let ticket: UInt64
        let resolvesDeferredPhysicalDisplaySettlement: Bool
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct AcceptanceStartStateWaiter {
        let continuation: CheckedContinuation<Void, Never>
        let currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation?
        var currentnessObservation:
            SuggestionAcceptanceCurrentnessInvalidation.Observation?
    }

    private enum AcceptanceSessionSource: Equatable {
        case semantic
        case physicalShadow
    }

    private struct PreparedAcceptanceContext {
        var acceptanceSession: AutocompleteSession
        let preparedAcceptance: AutocompletePreparedAcceptance
        let source: AcceptanceSessionSource
    }

    private struct PhysicalDisplayClearSettlement {
        let outcome: SuggestionClearOutcome
        let removedCommittedDisplay: Bool
    }

    /// The non-visual remainder of one root apply transaction whose physical
    /// clear could not commit while input still owned the visible offer.
    ///
    /// AutoComplete re-derives the visual operation from current reducer state
    /// when the barrier releases. This obligation retains only work that the
    /// original apply deliberately did not execute, so product metrics and
    /// decisions remain single-counted while model scheduling, Tab publication,
    /// and the root read-scope commit still happen exactly once.
    private struct DeferredPhysicalDisplaySettlement {
        let applyEpoch: UInt64
        let blockedModelSchedulingUpdate: AutocompleteSessionUpdate?
        let tabCapture: AutocompleteTabCaptureUpdate
        let clearSurfaceID: String?
        let requiredReadScope: AutocompleteReadScope
        let ownsRootApplyTransaction: Bool
        let traceId: String?
    }

    private var session: AutocompleteSession
    /// Session state that exactly matches the currently visible physical ghost.
    /// A clear request may semantically retire that plan before its atomic
    /// panel hide. Captured Tab may use an isolated copy of this contract, but
    /// it must never replace or roll back the live semantic session.
    private var physicallyRenderedSession: AutocompleteSession?
    private let modelExecutor: any AutocompleteModelExecuting
    private let suggestionHandoff: SuggestionHandoffCoordinator
    /// SurfaceAdapters owns the exact local geometry projection following a
    /// successful authorized host insertion. The pipeline validates the
    /// returned draft/surface identity before exposing it to AutoComplete.
    private let acceptedSurfaceProjector:
        @MainActor (SuggestionSurfaceState, String) ->
            SuggestionSurfaceState
    private let autocompleteTelemetry: any AutocompleteTelemetrySink
    private let modelExecutionOutcomeObserver:
        (@MainActor (AutocompleteModelExecutionOutcome) -> Void)?
    private let tabCaptureStateApplier:
        (@MainActor (AutocompleteTabCaptureUpdate) -> Void)?
    private let exactPhysicalAcceptanceSettlementApplier:
        (@MainActor (SuggestionAcceptanceCaptureContract) -> Bool)?
    private let exactPhysicalAcceptanceOwnerValidator:
        (@MainActor (SuggestionAcceptanceToken) -> Bool)?
    private var tabCaptureUpdateObservers: [@MainActor (AutocompleteTabCaptureUpdate) -> Void]
    private let defaultDiagnosticAppBundleId: String?
    private var diagnosticAppBundleIdOverride: String?

    private var acceptedSurfaceProof: SuggestionSurfaceState?
    private var writingProjectionAnchor: WritingProjectionAnchor? {
        didSet {
            scheduleWritingProjectionLeaseExpiration(
                preservingDeadlineFrom: oldValue
            )
        }
    }
    private var writingProjectionLeaseExpirationTask: Task<Void, Never>?
    private var writingProjectionLeaseExpirationGeneration: UInt64
    private var writingProjectionLeaseExpirationHandler:
        (@MainActor (WritingProjectionLeaseRevalidationRequirement) -> Void)?
    private var retainedWritingProjectionLeaseRevalidationRequirement:
        WritingProjectionLeaseRevalidationRequirement?
    private var publishedWritingProjectionLeaseRevalidationRequirement:
        WritingProjectionLeaseRevalidationRequirement?
    private var preferredReadScopeStorage: AutocompleteReadScope
    private let stableWritingProjectionMaximumAgeNanoseconds: UInt64
    private let uptimeNanoseconds: @Sendable () -> UInt64
    private var idlePreparedFocusRoutingIdentifier: UUID?
    public var preferredReadScope: AutocompleteReadScope {
        guard preferredReadScopeStorage == .surfaceOnly else {
            return preferredReadScopeStorage
        }
        if retainedWritingProjectionLeaseRevalidationRequirement != nil,
           hasContextSensitiveWritingProjectionLeaseWork {
            return .fullContext
        }
        guard let writingProjectionAnchor else {
            let requiresFullContext =
                writingProjectionLeaseExpirationHandler != nil &&
                    hasContextSensitiveWritingProjectionLeaseWork
            return requiresFullContext
                ? .fullContext
                : .surfaceOnly
        }
        guard writingProjectionAnchor.availability == .usable,
              !isWritingProjectionAnchorExpired(
                  writingProjectionAnchor
              ) else {
            return .fullContext
        }
        return .surfaceOnly
    }
    public private(set) var fullContextReadRequestGeneration: UInt64

    public var fullContextRecoveryObligation:
        AutocompleteFullContextRecoveryObligation? {
        session.fullContextRecoveryObligation
    }

    public var currentSurfaceProof: SuggestionSurfaceState? {
        acceptedSurfaceProof
    }
    private var modelTask: Task<Void, Never>?
    private var activeModelRequestID: UInt64?
    private var activeModelRequest: TracedModelRequest?
    private var activeModelCompletionAlias: TracedModelRequest?
    private var activeModelCancellationRequested: Bool
    private var activeModelTraceId: String?
    private var activeModelProgressMailbox:
        AutocompleteProvenModelPrefixMailbox?
    private var activeModelProgressMailboxRequestID: UInt64?
    private var queuedModelRequest: TracedModelRequest?
    private var applyEpoch: UInt64
    private var applyTransactionRequiredReadScope: AutocompleteReadScope
    private var deferredPhysicalDisplaySettlement:
        DeferredPhysicalDisplaySettlement?
    private var sessionMutationGeneration: UInt64
    private var nextSessionMutationTicket: UInt64
    private var activeSessionMutationTicket: UInt64?
    private var pendingSessionMutations: [PendingSessionMutation]
    private var nextAcceptanceTransactionID: UInt64
    private var activeAcceptanceTransactionID: UInt64?
    private var acceptanceStartWaiterCount: Int
    private var nextAcceptanceStartLeaseID: UInt64
    private var acceptanceStartLease: AutocompleteAcceptanceStartLease?
    private var acceptanceStartLeaseCurrentnessInvalidation:
        SuggestionAcceptanceCurrentnessInvalidation?
    private var activeAcceptanceCurrentnessInvalidation:
        SuggestionAcceptanceCurrentnessInvalidation?
    private var nextAcceptanceStartStateWaiterID: UInt64
    private var acceptanceStartStateWaiters:
        [UInt64: AcceptanceStartStateWaiter]

    public init(
        session: AutocompleteSession,
        modelExecutor: any AutocompleteModelExecuting,
        suggestionHandoff: SuggestionHandoffCoordinator,
        acceptedSurfaceProjector:
            @escaping @MainActor (
                SuggestionSurfaceState,
                String
            ) -> SuggestionSurfaceState = {
                surface,
                acceptedText in
                SuggestionSurfaceState(
                    surfaceID: surface.surfaceID,
                    revisionId: surface.revisionId,
                    surroundingContextObservationRevision:
                        surface
                            .surroundingContextObservationRevision,
                    draft: surface.draft + acceptedText,
                    placement: nil,
                    canInject: false,
                    proofKind: .projected,
                    projectionBaseDraft:
                        surface.proofKind == .projected
                            ? surface.projectionBaseDraft ??
                                surface.draft
                            : surface.draft
                )
            },
        onTabCaptureUpdate: (@MainActor (AutocompleteTabCaptureUpdate) -> Void)? = nil,
        onExactPhysicalAcceptanceSettlement:
            (@MainActor (SuggestionAcceptanceCaptureContract) -> Bool)? = nil,
        hasExactPhysicalAcceptanceOwner:
            (@MainActor (SuggestionAcceptanceToken) -> Bool)? = nil,
        onModelExecutionCompleted:
            (@MainActor (AutocompleteModelExecutionOutcome) -> Void)? = nil,
        autocompleteTelemetry: (any AutocompleteTelemetrySink)? = nil,
        diagnosticAppBundleId: String? = nil,
        stableWritingProjectionMaximumAgeNanoseconds: UInt64 =
            AutocompletePipeline.defaultStableWritingProjectionMaximumAgeNanoseconds,
        uptimeNanoseconds: @escaping @Sendable () -> UInt64 = {
            DispatchTime.now().uptimeNanoseconds
        }
    ) {
        self.session = session
        if let displayPlan = suggestionHandoff.currentDisplayPlan,
           let surfaceProof = suggestionHandoff.currentSurfaceProof {
            self.session.bootstrapCommittedPhysicalDisplay(
                displayPlan,
                surfaceProof: surfaceProof
            )
            if self.session.canPrepareAcceptance(
                surfaceProof: surfaceProof,
                expectedToken: displayPlan.nextAcceptanceToken
            ) {
                self.physicallyRenderedSession = self.session
            } else {
                self.physicallyRenderedSession = nil
            }
        } else {
            self.physicallyRenderedSession = nil
        }
        self.modelExecutor = modelExecutor
        self.suggestionHandoff = suggestionHandoff
        self.acceptedSurfaceProjector =
            acceptedSurfaceProjector
        self.autocompleteTelemetry = autocompleteTelemetry ??
            NoOpAutocompleteTelemetrySink.shared
        self.modelExecutionOutcomeObserver = onModelExecutionCompleted
        self.tabCaptureStateApplier = onTabCaptureUpdate
        self.exactPhysicalAcceptanceSettlementApplier =
            onExactPhysicalAcceptanceSettlement
        self.exactPhysicalAcceptanceOwnerValidator =
            hasExactPhysicalAcceptanceOwner
        self.tabCaptureUpdateObservers = []
        self.defaultDiagnosticAppBundleId = diagnosticAppBundleId
        self.diagnosticAppBundleIdOverride = nil
        self.activeModelCancellationRequested = false
        self.applyEpoch = 0
        self.applyTransactionRequiredReadScope = .fullContext
        self.deferredPhysicalDisplaySettlement = nil
        self.sessionMutationGeneration = 0
        self.nextSessionMutationTicket = 0
        self.activeSessionMutationTicket = nil
        self.pendingSessionMutations = []
        self.nextAcceptanceTransactionID = 0
        self.activeAcceptanceTransactionID = nil
        self.acceptanceStartWaiterCount = 0
        self.nextAcceptanceStartLeaseID = 0
        self.acceptanceStartLease = nil
        self.acceptanceStartLeaseCurrentnessInvalidation = nil
        self.activeAcceptanceCurrentnessInvalidation = nil
        self.nextAcceptanceStartStateWaiterID = 0
        self.acceptanceStartStateWaiters = [:]
        self.writingProjectionAnchor = nil
        self.writingProjectionLeaseExpirationTask = nil
        self.writingProjectionLeaseExpirationGeneration = 0
        self.writingProjectionLeaseExpirationHandler = nil
        self.retainedWritingProjectionLeaseRevalidationRequirement = nil
        self.publishedWritingProjectionLeaseRevalidationRequirement = nil
        self.preferredReadScopeStorage = .fullContext
        self.stableWritingProjectionMaximumAgeNanoseconds =
            stableWritingProjectionMaximumAgeNanoseconds
        self.uptimeNanoseconds = uptimeNanoseconds
        self.idlePreparedFocusRoutingIdentifier = nil
        self.fullContextReadRequestGeneration = 0
    }

    func noteSuggestionOpportunity(
        _ opportunity: SuggestionOpportunity
    ) {
        session.noteSuggestionOpportunity(opportunity)
        autocompleteTelemetry.recordWritingActivity()
    }

    func addTabCaptureUpdateObserver(
        _ observer: @escaping @MainActor (AutocompleteTabCaptureUpdate) -> Void
    ) {
        tabCaptureUpdateObservers.append(observer)
    }

    func setWritingProjectionLeaseExpirationHandler(
        _ handler: @escaping @MainActor (
            WritingProjectionLeaseRevalidationRequirement
        ) -> Void
    ) {
        writingProjectionLeaseExpirationHandler = handler
        publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
        scheduleWritingProjectionLeaseExpiration()
    }

    func writingProjectionLeaseRevalidationIsRequired(
        _ requirement: WritingProjectionLeaseRevalidationRequirement
    ) -> Bool {
        guard writingProjectionLeaseExpirationHandler != nil,
              retainedWritingProjectionLeaseRevalidationRequirement ==
                  requirement else {
            return false
        }
        guard hasContextSensitiveWritingProjectionLeaseWork else {
            retainedWritingProjectionLeaseRevalidationRequirement = nil
            publishedWritingProjectionLeaseRevalidationRequirement = nil
            return false
        }
        return true
    }

    func writingProjectionLeaseAllowsAcceptance(
        surfaceID: String
    ) -> Bool {
        guard writingProjectionLeaseExpirationHandler != nil else {
            return true
        }
        if retainedWritingProjectionLeaseRevalidationRequirement?.surfaceID ==
                surfaceID {
            return false
        }
        guard let writingProjectionAnchor else {
            return !hasContextSensitiveWritingProjectionLeaseWork
        }
        guard writingProjectionAnchor.surface.surfaceID == surfaceID else {
            return false
        }
        guard !isWritingProjectionAnchorExpired(
            writingProjectionAnchor
        ) else {
            materializeWritingProjectionLeaseRevalidationIfNeeded(
                surfaceID: surfaceID
            )
            return false
        }
        return true
    }

    private var hasContextSensitiveWritingProjectionLeaseWork: Bool {
        session.hasContextSensitiveWork ||
            activeModelRequestID != nil ||
            queuedModelRequest != nil ||
            suggestionHandoff.currentDisplayPlan != nil ||
            acceptanceStartWaiterCount > 0 ||
            acceptanceStartLease != nil ||
            activeAcceptanceTransactionID != nil
    }

    func setDiagnosticAppBundleId(_ appBundleId: String?) {
        diagnosticAppBundleIdOverride = appBundleId
    }

    public convenience init(
        textMeasurer: any AutocompleteTextMeasuring = AppKitAutocompleteTextMeasurer(),
        configuration: AutocompleteSessionConfiguration = AutocompleteSessionConfiguration(),
        modelExecutor: any AutocompleteModelExecuting = LocalAutocompleteModelExecutor(),
        suggestionHandoff: SuggestionHandoffCoordinator,
        acceptedSurfaceProjector:
            @escaping @MainActor (
                SuggestionSurfaceState,
                String
            ) -> SuggestionSurfaceState = {
                surface,
                acceptedText in
                SuggestionSurfaceState(
                    surfaceID: surface.surfaceID,
                    revisionId: surface.revisionId,
                    surroundingContextObservationRevision:
                        surface
                            .surroundingContextObservationRevision,
                    draft: surface.draft + acceptedText,
                    placement: nil,
                    canInject: false,
                    proofKind: .projected,
                    projectionBaseDraft:
                        surface.proofKind == .projected
                            ? surface.projectionBaseDraft ??
                                surface.draft
                            : surface.draft
                )
            },
        onTabCaptureUpdate: (@MainActor (AutocompleteTabCaptureUpdate) -> Void)? = nil,
        onExactPhysicalAcceptanceSettlement:
            (@MainActor (SuggestionAcceptanceCaptureContract) -> Bool)? = nil,
        hasExactPhysicalAcceptanceOwner:
            (@MainActor (SuggestionAcceptanceToken) -> Bool)? = nil,
        onModelExecutionCompleted:
            (@MainActor (AutocompleteModelExecutionOutcome) -> Void)? = nil,
        autocompleteTelemetry: (any AutocompleteTelemetrySink)? = nil,
        diagnosticAppBundleId: String? = nil,
        stableWritingProjectionMaximumAgeNanoseconds: UInt64 =
            AutocompletePipeline.defaultStableWritingProjectionMaximumAgeNanoseconds,
        uptimeNanoseconds: @escaping @Sendable () -> UInt64 = {
            DispatchTime.now().uptimeNanoseconds
        }
    ) {
        self.init(
            session: AutocompleteSession(
                textMeasurer: textMeasurer,
                configuration: configuration
            ),
            modelExecutor: modelExecutor,
            suggestionHandoff: suggestionHandoff,
            acceptedSurfaceProjector:
                acceptedSurfaceProjector,
            onTabCaptureUpdate: onTabCaptureUpdate,
            onExactPhysicalAcceptanceSettlement:
                onExactPhysicalAcceptanceSettlement,
            hasExactPhysicalAcceptanceOwner:
                hasExactPhysicalAcceptanceOwner,
            onModelExecutionCompleted: onModelExecutionCompleted,
            autocompleteTelemetry: autocompleteTelemetry,
            diagnosticAppBundleId: diagnosticAppBundleId,
            stableWritingProjectionMaximumAgeNanoseconds:
                stableWritingProjectionMaximumAgeNanoseconds,
            uptimeNanoseconds: uptimeNanoseconds
        )
    }

    public func refresh(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState
    ) async {
        await update(writing: writing, surface: surface, interaction: nil)
    }

    public func update(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        interaction: SuggestionInteraction?
    ) async {
        _ = await update(
            writing: writing,
            surface: surface,
            interaction: interaction,
            commitFence: nil,
            shouldApply: { true }
        )
    }

    @discardableResult
    func update(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        interaction: SuggestionInteraction?,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult {
        guard !Task.isCancelled, shouldApply() else {
            return .staleRuntimeGeneration
        }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard !Task.isCancelled, shouldApply() else {
            return .staleRuntimeGeneration
        }
        record(
            "runtimePipeline.autocomplete.update",
            fields: RuntimePipelineDiagnostics.writingSurfaceHandoffFields(
                writing: writing,
                surface: surface
            )
            .merging([
                "hasInteraction": RuntimePipelineDiagnostics.bool(interaction != nil),
                "interactionKind": RuntimePipelineDiagnostics.interactionDescription(interaction),
            ]) { existing, _ in existing }
        )
        let committedUpdate = commitHostTextMutationFenced(
            commitFence
        ) {
            guard shouldApply() else {
                return RuntimeGenerationGuardedCommit<
                    AutocompleteSessionUpdate
                >.staleRuntimeGeneration
            }
            updateWritingProjectionAnchor(
                writing,
                surface: surface,
                commitFence: commitFence
            )
            return RuntimeGenerationGuardedCommit.committed(
                session.update(
                    writing: writing,
                    surface: surface,
                    interaction: interaction
                )
            )
        }
        guard let committedUpdate else {
            record(
                "runtimePipeline.autocomplete.updateCommitDeferred",
                fields: RuntimePipelineDiagnostics
                    .writingSurfaceHandoffFields(
                        writing: writing,
                        surface: surface
                    )
            )
            return .hostTextMutationDeferred
        }
        guard case .committed(let update) = committedUpdate else {
            record(
                "runtimePipeline.autocomplete.updateCommitSkipped",
                fields: RuntimePipelineDiagnostics
                    .writingSurfaceHandoffFields(
                        writing: writing,
                        surface: surface
                    )
                    .merging([
                        "skippedReason": "staleRuntimeGeneration",
                    ]) { existing, _ in existing }
            )
            return .staleRuntimeGeneration
        }
        refreshActiveModelProgressInterest()
        record(
            "runtimePipeline.autocomplete.sessionUpdated",
            fields: sessionUpdateFields(update)
                .merging([
                    "hasInteraction": RuntimePipelineDiagnostics.bool(interaction != nil),
                    "interactionKind": RuntimePipelineDiagnostics.interactionDescription(interaction),
                ]) { existing, _ in existing }
        )
        await apply(update)
        return .committed
    }

    func noteProvenSupportedSurfaceFocus(
        token: AutocompleteIdleModelPreparationToken
    ) {
        guard acceptedSurfaceProof?.proofKind == .live,
              idlePreparedFocusRoutingIdentifier !=
                  token.focusRoutingIdentifier else {
            return
        }
        idlePreparedFocusRoutingIdentifier = token.focusRoutingIdentifier
        (modelExecutor as? any AutocompleteIdleModelPreparing)?
            .supportedWritingSurfaceDidFocus(token: token)
    }

    public func refreshSurface(
        _ surface: SuggestionSurfaceState,
        allowsStableWritingProjection: Bool = false
    ) async {
        _ = await refreshSurface(
            surface,
            stableWritingProjectionPolicy:
                allowsStableWritingProjection
                    ? .useIfProven
                    : .invalidate,
            commitFence: nil,
            shouldApply: { true }
        )
    }

    @discardableResult
    func refreshSurface(
        _ surface: SuggestionSurfaceState,
        stableWritingProjectionPolicy:
            StableWritingProjectionRefreshPolicy,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult {
        guard !Task.isCancelled, shouldApply() else {
            return .staleRuntimeGeneration
        }
        if let acceptedSurfaceProof,
           acceptedSurfaceProof.surfaceID == surface.surfaceID,
           surface.revisionId < acceptedSurfaceProof.revisionId {
            record(
                "runtimePipeline.autocomplete.staleSurfaceRefreshIgnored",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging([
                        "currentRevisionId": String(acceptedSurfaceProof.revisionId),
                        "incomingRevisionId": String(surface.revisionId),
                    ]) { surface, _ in surface }
            )
            return .committed
        }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard !Task.isCancelled, shouldApply() else {
            return .staleRuntimeGeneration
        }
        if let acceptedSurfaceProof,
           acceptedSurfaceProof.surfaceID == surface.surfaceID,
           surface.revisionId < acceptedSurfaceProof.revisionId {
            record(
                "runtimePipeline.autocomplete.staleSurfaceRefreshIgnored",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging([
                        "currentRevisionId": String(acceptedSurfaceProof.revisionId),
                        "incomingRevisionId": String(surface.revisionId),
                        "phase": "afterMutationAdmission",
                    ]) { surface, _ in surface }
            )
            return .committed
        }
        record(
            "runtimePipeline.autocomplete.surfaceRefresh",
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
        )

        let committedRefresh = commitHostTextMutationFenced(commitFence) {
            guard shouldApply() else {
                return RuntimeGenerationGuardedCommit<
                    SurfaceRefreshCommit
                >.staleRuntimeGeneration
            }
            return RuntimeGenerationGuardedCommit.committed(
                prepareSurfaceRefreshCommit(
                    surface,
                    stableWritingProjectionPolicy:
                        stableWritingProjectionPolicy,
                    commitFence: commitFence
                )
            )
        }
        guard let committedRefresh else {
            record(
                "runtimePipeline.autocomplete.surfaceRefreshCommitDeferred",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
            )
            return .hostTextMutationDeferred
        }
        guard case .committed(let committedRefresh) = committedRefresh else {
            record(
                "runtimePipeline.autocomplete.surfaceRefreshCommitSkipped",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging([
                        "skippedReason": "staleRuntimeGeneration",
                    ]) { existing, _ in existing }
            )
            return .staleRuntimeGeneration
        }

        switch committedRefresh.kind {
        case .idleRecovered(let projectionMode):
            record(
                "runtimePipeline.autocomplete.idleSurfaceRefreshRecovered",
                fields: sessionUpdateFields(committedRefresh.update)
                    .merging(["projectionMode": projectionMode]) { update, _ in update }
            )
            await apply(committedRefresh.update)
            return .committed

        case .draftDivergenceRecovered(let projectionMode):
            record(
                "runtimePipeline.autocomplete.surfaceRefreshDraftDivergenceRecovered",
                fields: sessionUpdateFields(committedRefresh.update)
                    .merging(["projectionMode": projectionMode]) { update, _ in update }
            )
            await apply(committedRefresh.update)
            return .committed

        case .standard(let stableWritingProjectionExpired):
            if stableWritingProjectionExpired {
                record(
                    "runtimePipeline.autocomplete.stableWritingProjectionExpired",
                    fields: sessionUpdateFields(committedRefresh.update)
                        .merging(stableWritingProjectionExpirationFields()) { update, _ in update }
                )
            }
            record(
                "runtimePipeline.autocomplete.surfaceSessionUpdated",
                fields: sessionUpdateFields(committedRefresh.update)
            )
            await apply(committedRefresh.update)
            return .committed
        }
    }

    public var hasPendingSurfaceTextMutationRead: Bool {
        session.hasPendingSurfaceTextMutationRead
    }

    public var hasVisibleRenderedDisplay: Bool {
        session.hasVisibleRenderedDisplay
    }

    /// Exact physical ghost truth. Semantic AutoComplete state can move ahead
    /// of an atomic clear/replacement, so physical settlement must not infer
    /// visibility from `hasVisibleRenderedDisplay`.
    public var hasPhysicallyRenderedDisplay: Bool {
        physicallyRenderedSession != nil &&
            suggestionHandoff.currentDisplayPlan != nil
    }

    /// Clears only the concrete ghost owned by this pipeline. Ordered physical
    /// input uses this transaction before replay so the host never receives an
    /// edit beneath a stale overlay, while the semantic session keeps pending
    /// Tab-accepted text available for reversible edit handling.
    @discardableResult
    public func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        let sessionMutationTicket =
            await beginSessionMutationProcessing()
        defer {
            finishSessionMutationProcessing(
                sessionMutationTicket
            )
        }
        let physicalDisplaySnapshot =
            session.physicalDisplayLedgerSnapshot
        if physicalDisplaySnapshot.committedDisplayPlan == nil,
           physicalDisplaySnapshot.pendingOperationCount == 0,
           suggestionHandoff.currentDisplayPlan == nil {
            // The acceptance transaction may have committed the exact clear
            // before the input gate dispatches its publisher acknowledgement.
            // Clearing is an idempotent physical-state command: already-empty
            // is settled success, not evidence that semantic candidate state
            // must be destroyed.
            physicallyRenderedSession = nil
            #if DEBUG
            record(
                "runtimePipeline.autocomplete.physicalDisplayAlreadyClearForOrderedInput",
                fields: [
                    "reason": "idempotentPublisherAcknowledgement",
                ]
            )
            #endif
            return .alreadyEmpty
        }
        let displayPlanToClear =
            suggestionHandoff.currentDisplayPlan
        let settlement = await settlePhysicalDisplayClear(
            surfaceID: displayPlanToClear?.surfaceID
        )
        #if DEBUG
        if settlement.removedCommittedDisplay,
           let displayPlanToClear {
            record(
                "runtimePipeline.autocomplete.physicalDisplayClearedForOrderedInput",
                fields: [
                    "surfaceID": displayPlanToClear.surfaceID,
                    "displayID": String(
                        displayPlanToClear.displayID
                    ),
                    "reason": "orderedPhysicalInput",
                ]
            )
        }
        #endif
        switch settlement.outcome {
        case .cleared:
            return .cleared
        case .deferredForPhysicalInput:
            return .deferred
        case .notCommitted:
            return .notCommitted
        }
    }

    private func settlePhysicalDisplayClear(
        surfaceID: String? = nil
    ) async -> PhysicalDisplayClearSettlement {
        let committedDisplayBefore =
            session.physicalDisplayLedgerSnapshot.committedDisplayPlan
        let operationID = session.beginPhysicalDisplayClear(
            surfaceID: surfaceID
        )
        let outcome = await suggestionHandoff.clearOutcome(
            surfaceID: surfaceID
        )
        switch outcome {
        case .cleared:
            session.receivePhysicalDisplayEvent(.clearCommitted(
                operationID: operationID
            ))
        case .notCommitted:
            session.receivePhysicalDisplayEvent(.clearRejected(
                operationID: operationID
            ))
        case .deferredForPhysicalInput:
            session.receivePhysicalDisplayEvent(.clearDeferred(
                operationID: operationID
            ))
        }
        let committedDisplayAfter =
            session.physicalDisplayLedgerSnapshot.committedDisplayPlan
        if committedDisplayAfter == nil {
            // Physical mirrors settle together, before any caller applies a
            // semantic epoch guard. A different-surface satisfied no-op keeps
            // both the ledger and the exact acceptance shadow intact.
            physicallyRenderedSession = nil
        }
        #if DEBUG
        assertPhysicalDisplayLedgerMatchesHandoff()
        #endif
        return PhysicalDisplayClearSettlement(
            outcome: outcome,
            removedCommittedDisplay:
                committedDisplayBefore != nil &&
                committedDisplayAfter == nil
        )
    }

    #if DEBUG
    private func assertPhysicalDisplayLedgerMatchesHandoff() {
        let snapshot = session.physicalDisplayLedgerSnapshot
        assert(
            snapshot.committedDisplayPlan ==
                suggestionHandoff.currentDisplayPlan,
            "AutoComplete physical display ledger plan diverged from handoff"
        )
        assert(
            snapshot.committedSurfaceProof ==
                suggestionHandoff.currentSurfaceProof,
            "AutoComplete physical display ledger proof diverged from handoff"
        )
    }
    #endif

    #if DEBUG
    var acceptanceStartLeaseForValidation: AutocompleteAcceptanceStartLease? {
        acceptanceStartLease
    }

    var pendingSessionMutationCountForValidation: Int {
        pendingSessionMutations.count
    }
    #endif

    /// Re-derives the display transaction current AutoComplete state requires
    /// after an input barrier, then completes the exact non-visual apply tail
    /// that was blocked on that physical commit. It never replays a cached
    /// suggestion plan.
    @discardableResult
    public func retryDeferredDisplayCommit() async -> Bool {
        let sessionMutationTicket = await beginSessionMutationProcessing(
            resolvesDeferredPhysicalDisplaySettlement: true
        )
        defer { finishSessionMutationProcessing(sessionMutationTicket) }

        let deferredSettlement =
            deferredPhysicalDisplaySettlement.flatMap {
                $0.applyEpoch == applyEpoch ? $0 : nil
            }
        let rederivedUpdate = session.retryDeferredDisplayCommit()
        let update: AutocompleteSessionUpdate
        if rederivedUpdate == .unchanged,
           let deferredSettlement {
            // The typed obligation is direct proof that an earlier semantic
            // clear still has an uncommitted physical remainder. Fall back to
            // that exact clear target; never leave a visible ghost stranded
            // because a later reducer state no longer carries active chunks.
            update = AutocompleteSessionUpdate(
                display: .clear,
                cancellationCachePolicy: .preserveCache,
                clearSurfaceID: deferredSettlement.clearSurfaceID,
                requiredReadScope: .surfaceOnly,
                tabCapture: .unchanged,
                decisions: [
                    AutocompleteSessionDecision(
                        name: "display.deferredCommitRetried",
                        fields: [
                            "reason":
                                "typedPhysicalSettlementFallback",
                            "desiredPhysicalState": "empty",
                        ]
                    ),
                ]
            )
        } else {
            update = rederivedUpdate
        }
        guard update != .unchanged else {
            record(
                "runtimePipeline.autocomplete.deferredDisplayRetrySkipped",
                fields: [
                    "reason": "noCurrentDeferredDisplay",
                    "hasDeferredApplySettlement":
                        RuntimePipelineDiagnostics.bool(
                            deferredSettlement != nil
                        ),
                ]
            )
            return false
        }
        record(
            "runtimePipeline.autocomplete.deferredDisplayRetry",
            fields: sessionUpdateFields(update)
        )
        if let deferredSettlement {
            await apply(
                update,
                respectCurrentTaskCancellation: false,
                traceId: deferredSettlement.traceId,
                reusingApplyEpoch: deferredSettlement.applyEpoch,
                resolvingDeferredPhysicalDisplaySettlement: true
            )
            return deferredPhysicalDisplaySettlement == nil
        }
        await apply(update)
        return true
    }

    public func shouldDeferSurfaceProofRefreshForPendingTextMutation() -> Bool {
        session.shouldDeferSurfaceProofRefreshForPendingTextMutation()
    }

    public func beginSurfaceProofRefresh(
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async {
        guard !Task.isCancelled, shouldApply() else { return }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard !Task.isCancelled, shouldApply() else { return }
        session.beginSurfaceProofRefresh()
    }

    public func textMutationSurfaceReadDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "textMutationSurfaceRead",
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand {
        await textMutationSurfaceReadDecision(
            for: surface,
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: nil,
            shouldApply: shouldApply
        )!
    }

    func textMutationSurfaceReadDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand? {
        guard shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: surface)
        }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard !Task.isCancelled, shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: surface)
        }
        guard let decision = commitHostTextMutationFenced(
            commitFence,
            perform: {
                session.textMutationSurfaceReadDecision(
                    for: surface,
                    clearSurfaceID: clearSurfaceID,
                    reason: reason
                )
            }
        ) else {
            recordSurfaceRefreshDecisionCommitDeferred(
                reason: reason,
                surface: surface
            )
            return nil
        }
        await applySurfaceRefreshDecision(
            decision,
            reason: reason,
            surface: surface,
            shouldApply: shouldApply
        )
        return decision.command
    }

    public func surfaceReadMissingDecision(
        clearSurfaceID: String? = nil,
        reason: String = "surfaceReadMissing",
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand {
        await surfaceReadMissingDecision(
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: nil,
            shouldApply: shouldApply
        )!
    }

    func surfaceReadMissingDecision(
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand? {
        guard shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: nil)
        }
        let surfaceMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(surfaceMutationTicket) }
        guard !Task.isCancelled, shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: nil)
        }
        guard let decision = commitHostTextMutationFenced(
            commitFence,
            perform: {
                session.surfaceReadMissingDecision(
                    clearSurfaceID: clearSurfaceID,
                    reason: reason
                )
            }
        ) else {
            recordSurfaceRefreshDecisionCommitDeferred(
                reason: reason,
                surface: nil
            )
            return nil
        }
        await applySurfaceRefreshDecision(
            decision,
            reason: reason,
            surface: nil,
            shouldApply: shouldApply
        )
        return decision.command
    }

    public func placementReadinessDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "placementReadiness",
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand {
        await placementReadinessDecision(
            for: surface,
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: nil,
            shouldApply: shouldApply
        )!
    }

    func placementReadinessDecision(
        for surface: SuggestionSurfaceState,
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand? {
        guard shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: surface)
        }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard !Task.isCancelled, shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: surface)
        }
        guard let decision = commitHostTextMutationFenced(
            commitFence,
            perform: {
                session.placementReadinessDecision(
                    for: surface,
                    clearSurfaceID: clearSurfaceID,
                    reason: reason
                )
            }
        ) else {
            recordSurfaceRefreshDecisionCommitDeferred(
                reason: reason,
                surface: surface
            )
            return nil
        }
        await applySurfaceRefreshDecision(
            decision,
            reason: reason,
            surface: surface,
            shouldApply: shouldApply
        )
        return decision.command
    }

    public func geometryStabilityDecision(
        previous: SuggestionSurfaceState?,
        current: SuggestionSurfaceState,
        clearSurfaceID: String? = nil,
        reason: String = "geometryStability",
        shouldApply: @escaping @MainActor () -> Bool = { true }
    ) async -> AutocompleteSurfaceRefreshCommand {
        await geometryStabilityDecision(
            previous: previous,
            current: current,
            clearSurfaceID: clearSurfaceID,
            reason: reason,
            commitFence: nil,
            shouldApply: shouldApply
        )!
    }

    func geometryStabilityDecision(
        previous: SuggestionSurfaceState?,
        current: SuggestionSurfaceState,
        clearSurfaceID: String?,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> AutocompleteSurfaceRefreshCommand? {
        guard shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: current)
        }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard !Task.isCancelled, shouldApply() else {
            return skippedSurfaceRefreshDecisionCommand(reason: reason, surface: current)
        }
        guard let decision = commitHostTextMutationFenced(
            commitFence,
            perform: {
                session.geometryStabilityDecision(
                    previous: previous,
                    current: current,
                    clearSurfaceID: clearSurfaceID,
                    reason: reason
                )
            }
        ) else {
            recordSurfaceRefreshDecisionCommitDeferred(
                reason: reason,
                surface: current
            )
            return nil
        }
        await applySurfaceRefreshDecision(
            decision,
            reason: reason,
            surface: current,
            shouldApply: shouldApply
        )
        return decision.command
    }

    private func applySurfaceRefreshDecision(
        _ decision: AutocompleteSurfaceRefreshDecision,
        reason: String,
        surface: SuggestionSurfaceState?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async {
        record(
            "runtimePipeline.autocomplete.surfaceRefreshDecision",
            fields: (surface.map { RuntimePipelineDiagnostics.surfaceFields($0) } ?? [:])
                .merging([
                    "reason": reason,
                    "decision": decision.diagnosticDescription,
                    "hasSessionUpdate": RuntimePipelineDiagnostics.bool(decision.sessionUpdate != nil),
                ]) { surface, _ in surface }
        )
        guard let update = decision.sessionUpdate else {
            return
        }
        guard shouldApply() else {
            record(
                "runtimePipeline.autocomplete.surfaceRefreshDecisionApplySkipped",
                fields: [
                    "reason": reason,
                    "decision": decision.diagnosticDescription,
                    "skippedReason": "staleRuntimeGeneration",
                ]
            )
            return
        }
        record(
            "runtimePipeline.autocomplete.surfaceRefreshDecisionSessionUpdated",
            fields: sessionUpdateFields(update)
                .merging([
                    "reason": reason,
                    "decision": decision.diagnosticDescription,
                ]) { update, _ in update }
        )
        await apply(
            update,
            respectCurrentTaskCancellation: decision.action != .surfaceProofUnavailable
        )
    }

    private func skippedSurfaceRefreshDecisionCommand(
        reason: String,
        surface: SuggestionSurfaceState?
    ) -> AutocompleteSurfaceRefreshCommand {
        record(
            "runtimePipeline.autocomplete.surfaceRefreshDecisionSkipped",
            fields: (surface.map { RuntimePipelineDiagnostics.surfaceFields($0) } ?? [:])
                .merging([
                    "reason": reason,
                    "decision": AutocompleteSurfaceRefreshAction.surfaceProofUnavailable.diagnosticDescription,
                    "skippedReason": "staleRuntimeGeneration",
                ]) { surface, _ in surface }
        )
        return AutocompleteSurfaceRefreshCommand(action: .surfaceProofUnavailable)
    }

    private func recordSurfaceRefreshDecisionCommitDeferred(
        reason: String,
        surface: SuggestionSurfaceState?
    ) {
        record(
            "runtimePipeline.autocomplete.surfaceRefreshDecisionCommitDeferred",
            fields: (surface.map {
                RuntimePipelineDiagnostics.surfaceFields($0)
            } ?? [:]).merging([
                "reason": reason,
                "deferredReason": "hostTextMutationBoundaryChanged",
            ]) { surface, _ in surface }
        )
    }

    @discardableResult
    public func handleSurfaceInteraction(
        _ interaction: SuggestionInteraction,
        surfaceProof: SuggestionSurfaceState? = nil
    ) async -> SuggestionSurfaceState? {
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard !Task.isCancelled else { return nil }
        record(
            "runtimePipeline.autocomplete.surfaceInteraction",
            fields: (surfaceProof.map { RuntimePipelineDiagnostics.surfaceFields($0) } ?? [:]).merging([
                "interactionKind": RuntimePipelineDiagnostics.interactionDescription(interaction),
            ]) { surface, _ in surface }
        )
        let update = session.handle(interaction, surfaceProof: surfaceProof)
        record(
            "runtimePipeline.autocomplete.surfaceInteractionSessionUpdated",
            fields: sessionUpdateFields(update)
                .merging([
                    "interactionKind": RuntimePipelineDiagnostics.interactionDescription(interaction),
                ]) { update, _ in update }
        )
        if let recoveredUpdate = recoverProjectedIdleKeystroke(
            from: update,
            previousSurface: surfaceProof
        ) {
            record(
                "runtimePipeline.autocomplete.projectedIdleKeystrokeRecovered",
                fields: sessionUpdateFields(recoveredUpdate)
                    .merging([
                        "interactionKind": RuntimePipelineDiagnostics.interactionDescription(interaction),
                    ]) { update, _ in update }
            )
            await apply(recoveredUpdate)
            return recoveredUpdate.surfaceProof
        }
        if isProjectedIdleKeystrokeUpdate(update) {
            writingProjectionAnchor = nil
        }
        let updateToApply = fullContextFallbackForUnrecoveredProjectedIdleKeystroke(
            update,
            interaction: interaction
        )
        await apply(updateToApply)
        return updateToApply.surfaceProof
    }

    private func updateWritingProjectionAnchor(
        _ writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        commitFence: RuntimeHostTextMutationCommitFence?
    ) {
        let suspendedAnchor = writingProjectionAnchor.flatMap { anchor in
            anchor.availability == .suspendedAwaitingFullContext
                ? anchor
                : nil
        }
        guard writing.surfaceID == surface.surfaceID,
              writing.revisionId == surface.revisionId,
              surfaceObservationDoesNotContradict(
                  writing.surroundingContextObservationRevision,
                  surface.surroundingContextObservationRevision
              ),
              SuggestionTextBytes.equals(
                  writing.userDraft,
                  surface.draft
              ),
              surface.proofKind == .live,
              let commitFence,
              hostTextMutationSnapshotIsResolved(
                  commitFence.snapshot
              ) else {
            writingProjectionAnchor = nil
            return
        }
        // A complete live product contract is the authority that settles any
        // prior wall-clock lease obligation, whether it preserves or replaces
        // the selected context frame.
        retainedWritingProjectionLeaseRevalidationRequirement = nil
        publishedWritingProjectionLeaseRevalidationRequirement = nil
        if session.fullContextRecoveryObligation?.surfaceID ==
                surface.surfaceID {
            session.fulfillFullContextRecovery(
                surfaceID: surface.surfaceID
            )
        } else {
            // A valid complete contract for another surface supersedes any
            // obligation retained from the prior semantic boundary.
            session.cancelFullContextRecovery()
        }
        // Pretyping acquisition already proves the product context and exact
        // empty writing surface. Retain that stable frame so the first
        // non-whitespace keystroke can project the live draft without a second
        // full host-context read.
        writingProjectionAnchor = WritingProjectionAnchor(
            writing: writing,
            surface: surface,
            establishedAtUptimeNanoseconds: uptimeNanoseconds(),
            hostTextMutationCommitFence: commitFence,
            availability: .usable
        )
        if let suspendedAnchor,
           suspendedAnchor.surface.surfaceID == surface.surfaceID,
           let suspendedFrameID =
                suspendedAnchor.writing.promptContextFrameID {
            let reacquiredStableFrame =
                writing.promptContextFrameID == suspendedFrameID
            record(
                reacquiredStableFrame
                    ? "runtimePipeline.autocomplete.stableWritingProjectionReacquired"
                    : "runtimePipeline.autocomplete.stableWritingProjectionReplacedAfterSuspension",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging([
                        "previousRevisionId":
                            String(suspendedAnchor.surface.revisionId),
                        "previousDraftLength":
                            String(suspendedAnchor.surface.draft.count),
                        "contextFrameBacked":
                            RuntimePipelineDiagnostics.bool(
                                writing.promptContextFrameID != nil
                            ),
                        "previousAnchorAvailability":
                            "suspendedAwaitingFullContext",
                        "anchorAvailability": "usable",
                        "stableContextFrameReacquired":
                            RuntimePipelineDiagnostics.bool(
                                reacquiredStableFrame
                            ),
                    ]) { surface, _ in surface }
            )
        }
    }

    private func recoverProjectedIdleKeystroke(
        from update: AutocompleteSessionUpdate,
        previousSurface: SuggestionSurfaceState?
    ) -> AutocompleteSessionUpdate? {
        guard isProjectedIdleKeystrokeUpdate(update),
              update.requiredReadScope == .surfaceOnly,
              let previousSurface,
              let projectedSurface = update.surfaceProof,
              projectedSurface.proofKind == .projected,
              let projection = projectedWritingContract(
                  from: usableWritingProjectionAnchor()?.writing,
                  previousSurface: previousSurface,
                  projectedSurface: projectedSurface
              ) else {
            return nil
        }
        let projectedWriting = projection.writing
        let recoveredUpdate = session.update(
            writing: projectedWriting,
            surface: projectedSurface,
            interaction: nil
        )
        return AutocompleteSessionUpdate(
            display: recoveredUpdate.display,
            modelRequest: recoveredUpdate.modelRequest,
            modelSchedulingPolicy: recoveredUpdate.modelSchedulingPolicy,
            cancellationCachePolicy: recoveredUpdate.cancellationCachePolicy,
            surfaceProof: recoveredUpdate.surfaceProof,
            clearSurfaceID: recoveredUpdate.clearSurfaceID,
            requiredReadScope: recoveredUpdate.requiredReadScope,
            tabCapture: recoveredUpdate.tabCapture,
            exactPhysicalAcceptanceSettlement:
                recoveredUpdate.exactPhysicalAcceptanceSettlement,
            routingOutcome: recoveredUpdate.routingOutcome,
            newlyOfferedAcceptanceUnitCount:
                recoveredUpdate.newlyOfferedAcceptanceUnitCount,
            decisions: recoveredUpdate.decisions + [
                AutocompleteSessionDecision(
                    name: "writing.projectedIdleKeystrokeRecovered",
                    fields: [
                        "projectionMode": projection.mode,
                    ]
                ),
            ]
        )
    }

    private func fullContextFallbackForUnrecoveredProjectedIdleKeystroke(
        _ update: AutocompleteSessionUpdate,
        interaction: SuggestionInteraction
    ) -> AutocompleteSessionUpdate {
        guard isProjectedIdleKeystrokeUpdate(update),
              update.requiredReadScope == .surfaceOnly else {
            return update
        }
        record(
            "runtimePipeline.autocomplete.projectedIdleKeystrokeRecoveryMissed",
            fields: sessionUpdateFields(update)
                .merging([
                    "fallbackReadScope": AutocompleteReadScope.fullContext.rawValue,
                    "interactionKind": RuntimePipelineDiagnostics.interactionDescription(interaction),
                ]) { update, _ in update }
        )
        return AutocompleteSessionUpdate(
            display: update.display,
            modelRequest: update.modelRequest,
            modelSchedulingPolicy: update.modelSchedulingPolicy,
            cancellationCachePolicy: update.cancellationCachePolicy,
            surfaceProof: update.surfaceProof,
            clearSurfaceID: update.clearSurfaceID,
            requiredReadScope: .fullContext,
            tabCapture: update.tabCapture,
            exactPhysicalAcceptanceSettlement:
                update.exactPhysicalAcceptanceSettlement,
            routingOutcome: update.routingOutcome,
            newlyOfferedAcceptanceUnitCount:
                update.newlyOfferedAcceptanceUnitCount,
            decisions: update.decisions
        )
    }

    private func isProjectedIdleKeystrokeUpdate(_ update: AutocompleteSessionUpdate) -> Bool {
        update.modelRequest == nil &&
            update.display == .unchanged &&
            update.routingOutcome == .projectedIdleKeystroke
    }

    private func prepareSurfaceRefreshCommit(
        _ surface: SuggestionSurfaceState,
        stableWritingProjectionPolicy:
            StableWritingProjectionRefreshPolicy,
        commitFence: RuntimeHostTextMutationCommitFence?
    ) -> SurfaceRefreshCommit {
        let projectionAnchor = writingProjectionAnchor
        let stableWritingProjectionExpired =
            stableWritingProjectionPolicy.allowsImmediateUse &&
            projectionAnchor.map(isWritingProjectionAnchorExpired) == true
        let requiresFrameBackedProjection =
            stableWritingProjectionPolicy == .suspendIfFrameBacked
        let validatedProjection:
            (writing: WritingAutocompleteContract, mode: String)?
        if stableWritingProjectionPolicy != .invalidate,
           !stableWritingProjectionExpired,
           let projectionAnchor,
           (
               stableWritingProjectionPolicy != .useIfProven ||
                   projectionAnchor.availability == .usable
           ) {
            validatedProjection =
                validatedWritingProjectionForSurfaceRefresh(
                    surface,
                    anchor: projectionAnchor,
                    commitFence: commitFence,
                    requiresFrameIdentity:
                        requiresFrameBackedProjection
                )
        } else {
            validatedProjection = nil
        }

        if stableWritingProjectionPolicy == .invalidate {
            writingProjectionAnchor = nil
        }
        let projectedWriting =
            stableWritingProjectionPolicy.allowsImmediateUse
                ? validatedProjection
                : nil
        let update = session.updateSurface(surface)
        if let recoveredUpdate = recoverIdleSurfaceRefresh(
            update,
            surface: surface,
            projectedWriting: projectedWriting,
            allowsStableWritingProjection:
                stableWritingProjectionPolicy.allowsImmediateUse
        ) {
            advanceWritingProjectionAnchor(
                projectionAnchor,
                with: projectedWriting,
                surface: surface,
                commitFence: commitFence,
                availability: .usable
            )
            return SurfaceRefreshCommit(
                update: recoveredUpdate,
                kind: .idleRecovered(
                    projectionMode: projectedWriting?.mode ?? "nil"
                )
            )
        }
        if let recoveredUpdate = recoverSurfaceRefreshDraftDivergence(
            update,
            surface: surface,
            projectedWriting: projectedWriting,
            allowsStableWritingProjection:
                stableWritingProjectionPolicy.allowsImmediateUse
        ) {
            advanceWritingProjectionAnchor(
                projectionAnchor,
                with: projectedWriting,
                surface: surface,
                commitFence: commitFence,
                availability: .usable
            )
            return SurfaceRefreshCommit(
                update: recoveredUpdate,
                kind: .draftDivergenceRecovered(
                    projectionMode: projectedWriting?.mode ?? "nil"
                )
            )
        }

        switch stableWritingProjectionPolicy {
        case .useIfProven:
            if let projectedWriting,
               update.requiredReadScope != .fullContext {
                advanceWritingProjectionAnchor(
                    projectionAnchor,
                    with: projectedWriting,
                    surface: surface,
                    commitFence: commitFence,
                    availability: .usable
                )
            } else {
                writingProjectionAnchor = nil
                session.cancelFullContextRecovery()
            }

        case .suspendIfFrameBacked:
            if let validatedProjection {
                advanceWritingProjectionAnchor(
                    projectionAnchor,
                    with: validatedProjection,
                    surface: surface,
                    commitFence: commitFence,
                    availability:
                        .suspendedAwaitingFullContext
                )
                session.requireFullContextRecovery(
                    surfaceID: surface.surfaceID
                )
            } else {
                writingProjectionAnchor = nil
                session.cancelFullContextRecovery()
            }

        case .invalidate:
            writingProjectionAnchor = nil
            session.cancelFullContextRecovery()
        }

        let invalidatedExistingProjection =
            projectionAnchor != nil &&
            writingProjectionAnchor == nil
        let updateToApply: AutocompleteSessionUpdate
        if stableWritingProjectionExpired {
            updateToApply = fullContextRevalidationUpdate(
                from: update,
                surface: surface
            )
        } else if invalidatedExistingProjection {
            updateToApply = fullContextRevalidationUpdate(
                from: update,
                surface: surface,
                decisionName:
                    "writing.stableProjectionInvalidated",
                decisionFields: [
                    "reason":
                        stableWritingProjectionPolicy.rawValue,
                ]
            )
        } else {
            updateToApply = update
        }
        return SurfaceRefreshCommit(
            update: updateToApply,
            kind: .standard(
                stableWritingProjectionExpired:
                    stableWritingProjectionExpired
            )
        )
    }

    private func commitHostTextMutationFenced<Value>(
        _ fence: RuntimeHostTextMutationCommitFence?,
        perform: () -> Value
    ) -> Value? {
        guard let fence else {
            return perform()
        }
        return HostTextMutationCaptureFence.withStableSnapshot(
            fence.snapshot,
            for: fence.processIdentifier,
            perform: perform
        )
    }

    private func validatedWritingProjectionForSurfaceRefresh(
        _ surface: SuggestionSurfaceState,
        anchor: WritingProjectionAnchor,
        commitFence: RuntimeHostTextMutationCommitFence?,
        requiresFrameIdentity: Bool
    ) -> (writing: WritingAutocompleteContract, mode: String)? {
        guard surface.proofKind == .live,
              !isWritingProjectionAnchorExpired(anchor),
              !requiresFrameIdentity ||
                  anchor.writing.promptContextFrameID != nil,
              let commitFence,
              hostTextMutationCommitFence(
                  commitFence,
                  canAdvance: anchor.hostTextMutationCommitFence
              ),
              let previousSurface = acceptedSurfaceProof,
              previousSurface.surfaceID == anchor.surface.surfaceID,
              surface.surfaceID == previousSurface.surfaceID,
              let projection = projectedWritingContract(
                  from: anchor.writing,
                  previousSurface: previousSurface,
                  projectedSurface: surface
              ),
              projection.writing.promptContextFrameID ==
                  anchor.writing.promptContextFrameID,
              writingProjectionFenceAdvancedIfDraftAdvanced(
                  from: anchor,
                  to: projection.writing,
                  commitFence: commitFence
              ) else {
            return nil
        }
        let diagnosticEvent = requiresFrameIdentity
            ? "runtimePipeline.autocomplete.stableWritingProjectionSuspended"
            : "runtimePipeline.autocomplete.surfaceRefreshWritingProjected"
        record(
            diagnosticEvent,
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging([
                    "previousRevisionId": String(previousSurface.revisionId),
                    "previousDraftLength": String(previousSurface.draft.count),
                    "projectionMode": projection.mode,
                    "writingDraftLength": String(projection.writing.userDraft.count),
                    "promptUserDraftLength": String(projection.writing.promptUserDraft.count),
                    "contextFrameBacked": RuntimePipelineDiagnostics.bool(
                        anchor.writing.promptContextFrameID != nil
                    ),
                    "anchorAvailability":
                        requiresFrameIdentity
                            ? "suspendedAwaitingFullContext"
                            : "usable",
                ]) { surface, _ in surface }
        )
        return projection
    }

    private func advanceWritingProjectionAnchor(
        _ anchor: WritingProjectionAnchor?,
        with projection:
            (writing: WritingAutocompleteContract, mode: String)?,
        surface: SuggestionSurfaceState,
        commitFence: RuntimeHostTextMutationCommitFence?,
        availability: WritingProjectionAnchorAvailability
    ) {
        guard let anchor,
              let projection,
              let commitFence else {
            writingProjectionAnchor = nil
            return
        }
        writingProjectionAnchor = WritingProjectionAnchor(
            writing: projection.writing,
            surface: surface,
            establishedAtUptimeNanoseconds:
                anchor.establishedAtUptimeNanoseconds,
            hostTextMutationCommitFence: commitFence,
            availability: availability
        )
    }

    private func hostTextMutationCommitFence(
        _ current: RuntimeHostTextMutationCommitFence,
        canAdvance previous: RuntimeHostTextMutationCommitFence
    ) -> Bool {
        guard current.processIdentifier == previous.processIdentifier,
              hostTextMutationSnapshotIsResolved(current.snapshot),
              hostTextMutationSnapshotIsResolved(previous.snapshot) else {
            return false
        }
        return generation(
            current.snapshot.capturedGeneration,
            isAtLeast: previous.snapshot.capturedGeneration
        )
    }

    private func writingProjectionFenceAdvancedIfDraftAdvanced(
        from anchor: WritingProjectionAnchor,
        to writing: WritingAutocompleteContract,
        commitFence: RuntimeHostTextMutationCommitFence
    ) -> Bool {
        guard !SuggestionTextBytes.equals(
            writing.userDraft,
            anchor.writing.userDraft
        ) else {
            return true
        }
        return generation(
            commitFence.snapshot.capturedGeneration,
            isStrictlyAfter:
                anchor.hostTextMutationCommitFence.snapshot
                    .capturedGeneration
        )
    }

    private func hostTextMutationSnapshotIsResolved(
        _ snapshot: HostTextMutationCaptureFence.Snapshot
    ) -> Bool {
        snapshot.capturedGeneration ==
            snapshot.hostDeliveryGeneration &&
            snapshot.capturedGeneration ==
            snapshot.runtimeResolutionGeneration
    }

    private func generation(
        _ current: UInt64?,
        isAtLeast previous: UInt64?
    ) -> Bool {
        switch (current, previous) {
        case (.none, .none):
            return true
        case (.some(_), .none):
            return true
        case (.none, .some(_)):
            return false
        case (.some(let current), .some(let previous)):
            return current >= previous
        }
    }

    private func generation(
        _ current: UInt64?,
        isStrictlyAfter previous: UInt64?
    ) -> Bool {
        switch (current, previous) {
        case (.none, _):
            return false
        case (.some(_), .none):
            return true
        case (
            .some(let current),
            .some(let previous)
        ):
            return current > previous
        }
    }

    private func recoverSurfaceRefreshDraftDivergence(
        _ update: AutocompleteSessionUpdate,
        surface: SuggestionSurfaceState,
        projectedWriting: (writing: WritingAutocompleteContract, mode: String)?,
        allowsStableWritingProjection: Bool
    ) -> AutocompleteSessionUpdate? {
        guard allowsStableWritingProjection,
              isSurfaceOnlyDraftDivergedUpdate(update),
              let projectedWriting else {
            return nil
        }
        let recoveredUpdate = session.update(writing: projectedWriting.writing, surface: surface, interaction: nil)
        return AutocompleteSessionUpdate(
            display: recoveredUpdate.display,
            modelRequest: recoveredUpdate.modelRequest,
            modelSchedulingPolicy: recoveredUpdate.modelSchedulingPolicy,
            cancellationCachePolicy: .preserveCache,
            surfaceProof: recoveredUpdate.surfaceProof,
            clearSurfaceID: recoveredUpdate.clearSurfaceID,
            requiredReadScope: recoveredUpdate.requiredReadScope,
            tabCapture: recoveredUpdate.tabCapture,
            exactPhysicalAcceptanceSettlement:
                recoveredUpdate.exactPhysicalAcceptanceSettlement,
            routingOutcome: recoveredUpdate.routingOutcome,
            newlyOfferedAcceptanceUnitCount:
                recoveredUpdate.newlyOfferedAcceptanceUnitCount,
            decisions: recoveredUpdate.decisions + [
                AutocompleteSessionDecision(
                    name: "model.cachePreservedForSurfaceRefreshDraftDivergenceRecovery",
                    fields: [
                        "projectionMode": projectedWriting.mode,
                    ]
                ),
            ]
        )
    }

    private func recoverIdleSurfaceRefresh(
        _ update: AutocompleteSessionUpdate,
        surface: SuggestionSurfaceState,
        projectedWriting: (writing: WritingAutocompleteContract, mode: String)?,
        allowsStableWritingProjection: Bool
    ) -> AutocompleteSessionUpdate? {
        guard allowsStableWritingProjection,
              isIdleNonEmptySurfaceRecheck(update),
              surface.draft.contains(where: { !$0.isWhitespace }),
              let projectedWriting else {
            return nil
        }
        let recoveredUpdate = session.update(
            writing: projectedWriting.writing,
            surface: surface,
            interaction: nil
        )
        return AutocompleteSessionUpdate(
            display: recoveredUpdate.display,
            modelRequest: recoveredUpdate.modelRequest,
            modelSchedulingPolicy: recoveredUpdate.modelSchedulingPolicy,
            cancellationCachePolicy: .preserveCache,
            surfaceProof: recoveredUpdate.surfaceProof,
            clearSurfaceID: recoveredUpdate.clearSurfaceID,
            requiredReadScope: recoveredUpdate.requiredReadScope,
            tabCapture: recoveredUpdate.tabCapture,
            exactPhysicalAcceptanceSettlement:
                recoveredUpdate.exactPhysicalAcceptanceSettlement,
            routingOutcome: recoveredUpdate.routingOutcome,
            newlyOfferedAcceptanceUnitCount:
                recoveredUpdate.newlyOfferedAcceptanceUnitCount,
            decisions: recoveredUpdate.decisions + [
                AutocompleteSessionDecision(
                    name: "writing.idleSurfaceRefreshRecovered",
                    fields: [
                        "projectionMode": projectedWriting.mode,
                        "contextFrameID": projectedWriting.writing.promptContextFrameID ?? "nil",
                    ]
                ),
            ]
        )
    }

    private func isIdleNonEmptySurfaceRecheck(_ update: AutocompleteSessionUpdate) -> Bool {
        guard update.display == .unchanged,
              update.modelRequest == nil,
              update.requiredReadScope == .fullContext else {
            return false
        }
        return update.routingOutcome == .idleNonEmptySurfaceRecheck
    }

    private func fullContextRevalidationUpdate(
        from update: AutocompleteSessionUpdate,
        surface: SuggestionSurfaceState,
        decisionName: String =
            "writing.stableProjectionExpired",
        decisionFields: [String: String]? = nil
    ) -> AutocompleteSessionUpdate {
        AutocompleteSessionUpdate(
            display: update.display,
            modelRequest: update.modelRequest,
            modelSchedulingPolicy: update.modelSchedulingPolicy,
            cancellationCachePolicy: update.cancellationCachePolicy,
            surfaceProof: update.surfaceProof ?? surface,
            clearSurfaceID: update.clearSurfaceID,
            requiredReadScope: .fullContext,
            tabCapture: update.tabCapture,
            exactPhysicalAcceptanceSettlement:
                update.exactPhysicalAcceptanceSettlement,
            routingOutcome: update.routingOutcome,
            newlyOfferedAcceptanceUnitCount:
                update.newlyOfferedAcceptanceUnitCount,
            decisions: update.decisions + [
                AutocompleteSessionDecision(
                    name: decisionName,
                    fields: decisionFields ??
                        stableWritingProjectionExpirationFields()
                ),
            ]
        )
    }

    private func usableWritingProjectionAnchor() -> WritingProjectionAnchor? {
        guard let writingProjectionAnchor,
              writingProjectionAnchor.availability == .usable,
              hostTextMutationSnapshotIsResolved(
                  writingProjectionAnchor
                      .hostTextMutationCommitFence.snapshot
              ),
              !isWritingProjectionAnchorExpired(writingProjectionAnchor) else {
            return nil
        }
        return writingProjectionAnchor
    }

    private func isWritingProjectionAnchorExpired(
        _ anchor: WritingProjectionAnchor
    ) -> Bool {
        // A frame identity proves which product-selected context was
        // serialized; it cannot prove that an independently changing host
        // context is still current. Every anchor therefore has a bounded
        // revalidation lease. SurfaceAdapters with a content-free observation
        // revision can invalidate sooner without inspecting writing content.
        let now = uptimeNanoseconds()
        guard now >= anchor.establishedAtUptimeNanoseconds else {
            return true
        }
        return now - anchor.establishedAtUptimeNanoseconds >=
            stableWritingProjectionMaximumAgeNanoseconds
    }

    private func scheduleWritingProjectionLeaseExpiration(
        preservingDeadlineFrom previousAnchor: WritingProjectionAnchor? = nil
    ) {
        if let previousAnchor,
           let writingProjectionAnchor,
           writingProjectionLeaseExpirationTask != nil,
           previousAnchor.surface.surfaceID ==
               writingProjectionAnchor.surface.surfaceID,
           previousAnchor.establishedAtUptimeNanoseconds ==
               writingProjectionAnchor.establishedAtUptimeNanoseconds {
            return
        }
        writingProjectionLeaseExpirationTask?.cancel()
        writingProjectionLeaseExpirationTask = nil
        writingProjectionLeaseExpirationGeneration &+= 1
        if writingProjectionLeaseExpirationGeneration == 0 {
            writingProjectionLeaseExpirationGeneration = 1
        }
        guard let writingProjectionAnchor else { return }

        let generation = writingProjectionLeaseExpirationGeneration
        let surfaceID = writingProjectionAnchor.surface.surfaceID
        let establishedAt =
            writingProjectionAnchor.establishedAtUptimeNanoseconds
        let now = uptimeNanoseconds()
        let delayNanoseconds: UInt64
        if now < establishedAt {
            delayNanoseconds = 0
        } else {
            let age = now - establishedAt
            delayNanoseconds =
                age >= stableWritingProjectionMaximumAgeNanoseconds
                    ? 0
                    : stableWritingProjectionMaximumAgeNanoseconds - age
        }

        writingProjectionLeaseExpirationTask = Task { @MainActor [weak self] in
            if delayNanoseconds == 0 {
                await Task.yield()
            } else {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            guard !Task.isCancelled,
                  let self,
                  self.writingProjectionLeaseExpirationGeneration == generation,
                  let currentAnchor = self.writingProjectionAnchor,
                  currentAnchor.surface.surfaceID == surfaceID,
                  currentAnchor.establishedAtUptimeNanoseconds == establishedAt,
                  self.isWritingProjectionAnchorExpired(currentAnchor) else {
                return
            }
            self.writingProjectionLeaseExpirationTask = nil
            let requiresProactiveRevalidation =
                self.hasContextSensitiveWritingProjectionLeaseWork
            self.acceptanceStartLeaseCurrentnessInvalidation?.invalidate()
            self.activeAcceptanceCurrentnessInvalidation?.invalidate()
            if self.acceptanceStartLease != nil {
                self.acceptanceStartLease = nil
                self.acceptanceStartLeaseCurrentnessInvalidation = nil
            }
            self.resumeAcceptanceStartStateWaiters()
            self.resumeNextSessionMutationIfPossible()
            self.record(
                "runtimePipeline.autocomplete.stableWritingProjectionLeaseExpired",
                fields: self.stableWritingProjectionExpirationFields()
                    .merging([
                        "surfaceID": surfaceID,
                        "proactiveRevalidationRequested":
                            RuntimePipelineDiagnostics.bool(
                                requiresProactiveRevalidation
                            ),
                    ]) { expiration, _ in expiration }
            )
            if requiresProactiveRevalidation {
                self.materializeWritingProjectionLeaseRevalidationIfNeeded(
                    surfaceID: surfaceID,
                    generation: generation
                )
                self.publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
            }
        }
    }

    /// Admission checks can cross the monotonic deadline before the scheduled
    /// timer task receives MainActor time. Retain the same typed obligation
    /// synchronously so later feedback cannot erase the only recovery owner.
    /// Publication is intentionally separate because this method also runs
    /// inside physical display and injection transactions.
    private func materializeWritingProjectionLeaseRevalidationIfNeeded(
        surfaceID: String,
        generation: UInt64? = nil
    ) {
        guard writingProjectionLeaseExpirationHandler != nil,
              hasContextSensitiveWritingProjectionLeaseWork,
              let writingProjectionAnchor,
              writingProjectionAnchor.surface.surfaceID == surfaceID,
              isWritingProjectionAnchorExpired(
                  writingProjectionAnchor
              ) else {
            return
        }
        if retainedWritingProjectionLeaseRevalidationRequirement?.surfaceID ==
                surfaceID {
            return
        }
        let requirement = WritingProjectionLeaseRevalidationRequirement(
            generation: generation ??
                writingProjectionLeaseExpirationGeneration,
            surfaceID: surfaceID
        )
        retainedWritingProjectionLeaseRevalidationRequirement = requirement
        publishedWritingProjectionLeaseRevalidationRequirement = nil
    }

    private func publishRetainedWritingProjectionLeaseRevalidationIfNeeded() {
        guard let requirement =
                retainedWritingProjectionLeaseRevalidationRequirement,
              publishedWritingProjectionLeaseRevalidationRequirement !=
                  requirement,
              hasContextSensitiveWritingProjectionLeaseWork else {
            return
        }
        publishedWritingProjectionLeaseRevalidationRequirement = requirement
        writingProjectionLeaseExpirationHandler?(requirement)
    }

    private func stableWritingProjectionExpirationFields() -> [String: String] {
        let maximumAgeMilliseconds = Double(stableWritingProjectionMaximumAgeNanoseconds) /
            1_000_000
        return [
            "reason": "surroundingContextRevalidationLeaseExpired",
            "maximumAgeMs": String(maximumAgeMilliseconds),
        ]
    }

    private func isSurfaceOnlyDraftDivergedUpdate(_ update: AutocompleteSessionUpdate) -> Bool {
        guard update.display == .clear,
              update.modelRequest == nil,
              update.cancellationCachePolicy == .preserveCache else {
            return false
        }
        return update.routingOutcome == .surfaceOnlyDraftDiverged
    }

    private func projectedWritingContract(
        from writing: WritingAutocompleteContract?,
        previousSurface: SuggestionSurfaceState,
        projectedSurface: SuggestionSurfaceState
    ) -> (writing: WritingAutocompleteContract, mode: String)? {
        guard let writing,
              writing.surfaceID == previousSurface.surfaceID,
              projectedSurface.surfaceID == previousSurface.surfaceID,
              projectedSurface.revisionId >= previousSurface.revisionId,
              surfaceObservationDoesNotContradict(
                  writing.surroundingContextObservationRevision,
                  previousSurface
                      .surroundingContextObservationRevision
              ),
              surfaceObservationDoesNotContradict(
                  writing.surroundingContextObservationRevision,
                  projectedSurface
                      .surroundingContextObservationRevision
              ) else {
            return nil
        }
        let promptPrefix = writing.promptPrefix
        guard let base = projectedPromptUserDraftBase(
            writing: writing,
            previousSurface: previousSurface
        ) else {
            return nil
        }

        let projectedPromptUserDraft: String
        let projectedInsertedText: String?
        var mode: String
        if let boundaryWhitespaceProjection = projectionBoundaryWhitespacePromptUserDraft(
            previousSurface: previousSurface,
            projectedSurface: projectedSurface,
            previousPromptUserDraft: base.promptUserDraft
        ) {
            projectedPromptUserDraft = boundaryWhitespaceProjection
            projectedInsertedText = SuggestionTextBytes.droppingPrefix(
                previousSurface.draft,
                from: projectedSurface.draft
            )
            mode = "projectionBoundaryWhitespaceReconciled"
        } else if let insertedText = SuggestionTextBytes.droppingPrefix(
            previousSurface.draft,
            from: projectedSurface.draft
        ) {
            projectedPromptUserDraft = base.promptUserDraft + insertedText
            projectedInsertedText = insertedText
            mode = base.mode
        } else if let deletedText = SuggestionTextBytes.droppingPrefix(
            projectedSurface.draft,
            from: previousSurface.draft
        ) {
            guard !deletedText.isEmpty,
                  AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespaceOnly(deletedText),
                  let shortenedPromptUserDraft =
                    SuggestionTextBytes.droppingSuffix(
                        deletedText,
                        from: base.promptUserDraft
                    ) else {
                return nil
            }
            projectedPromptUserDraft = shortenedPromptUserDraft
            projectedInsertedText = nil
            mode = "shortenedSurfaceDraft"
        } else {
            return nil
        }
        guard let promptProjection =
            writing.promptProjectionConstraints.projectPrompt(
                promptPrefix: promptPrefix,
                promptUserDraft: projectedPromptUserDraft,
                insertedText: projectedInsertedText
            ) else {
            return nil
        }
        if promptProjection.didAdvanceTailWindow {
            mode += "+promptTailWindowAdvanced"
        }
        let projectedWriting = WritingAutocompleteContract(
            surfaceID: projectedSurface.surfaceID,
            revisionId: projectedSurface.revisionId,
            surroundingContextObservationRevision:
                writing.surroundingContextObservationRevision,
            promptPrefix: promptPrefix,
            promptContextFrameID: writing.promptContextFrameID,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            promptProjectionConstraints:
                writing.promptProjectionConstraints,
            promptUserDraft: promptProjection.promptUserDraft,
            userDraft: projectedSurface.draft
        )
        return (projectedWriting, mode)
    }

    /// A missing surface observation is unknown and remains valid only for the
    /// bounded projection lease. A present observation must match the context
    /// serialized into the writing contract exactly.
    private func surfaceObservationDoesNotContradict(
        _ writingRevision: UInt64?,
        _ surfaceRevision: UInt64?
    ) -> Bool {
        guard let surfaceRevision else { return true }
        return writingRevision == surfaceRevision
    }

    private func projectionBoundaryWhitespacePromptUserDraft(
        previousSurface: SuggestionSurfaceState,
        projectedSurface: SuggestionSurfaceState,
        previousPromptUserDraft: String
    ) -> String? {
        guard previousSurface.proofKind == .projected,
              projectedSurface.proofKind == .live,
              let projectionBaseDraft = previousSurface.projectionBaseDraft,
              SuggestionTextBytes.hasPrefix(
                  previousSurface.draft,
                  projectionBaseDraft
              ),
              SuggestionTextBytes.hasSuffix(
                  previousSurface.draft,
                  previousPromptUserDraft
              ) else {
            return nil
        }

        guard let projectedSuffix = SuggestionTextBytes.droppingPrefix(
            projectionBaseDraft,
            from: previousSurface.draft
        ) else {
            return nil
        }
        guard !projectedSuffix.isEmpty,
              let liveBaseDraft = SuggestionTextBytes.droppingSuffix(
                  projectedSuffix,
                  from: projectedSurface.draft
              ) else {
            return nil
        }
        guard boundaryWhitespaceEquivalent(
            projectionBaseDraft,
            liveBaseDraft
        ) else {
            return nil
        }

        return applyingBoundaryWhitespaceEdit(
            from: previousSurface.draft,
            to: projectedSurface.draft,
            promptUserDraft: previousPromptUserDraft
        )
    }

    private func boundaryWhitespaceEquivalent(
        _ lhs: String,
        _ rhs: String
    ) -> Bool {
        let lhsScalars = Array(lhs.unicodeScalars)
        let rhsScalars = Array(rhs.unicodeScalars)
        let maximumSharedPrefixCount = min(
            lhsScalars.count,
            rhsScalars.count
        )
        var sharedPrefixCount = 0
        while sharedPrefixCount < maximumSharedPrefixCount,
              lhsScalars[sharedPrefixCount].value ==
                rhsScalars[sharedPrefixCount].value {
            sharedPrefixCount += 1
        }
        let lhsRemainder = String(
            String.UnicodeScalarView(
                lhsScalars[sharedPrefixCount...]
            )
        )
        let rhsRemainder = String(
            String.UnicodeScalarView(
                rhsScalars[sharedPrefixCount...]
            )
        )
        guard !lhsRemainder.isEmpty || !rhsRemainder.isEmpty else {
            return false
        }
        return (lhsRemainder.isEmpty ||
            AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespaceOnly(lhsRemainder)) &&
            (rhsRemainder.isEmpty ||
                AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespaceOnly(rhsRemainder))
    }

    private func applyingBoundaryWhitespaceEdit(
        from previousDraft: String,
        to latestDraft: String,
        promptUserDraft: String
    ) -> String? {
        let previousScalars = Array(previousDraft.unicodeScalars)
        let latestScalars = Array(latestDraft.unicodeScalars)
        let promptScalars = Array(promptUserDraft.unicodeScalars)
        let maximumSharedPrefixCount = min(
            previousScalars.count,
            latestScalars.count
        )
        var sharedPrefixCount = 0
        while sharedPrefixCount < maximumSharedPrefixCount,
              previousScalars[sharedPrefixCount].value ==
                latestScalars[sharedPrefixCount].value {
            sharedPrefixCount += 1
        }
        let maximumSharedSuffixCount = min(
            previousScalars.count - sharedPrefixCount,
            latestScalars.count - sharedPrefixCount
        )
        var sharedSuffixCount = 0
        while sharedSuffixCount < maximumSharedSuffixCount {
            let previousIndex =
                previousScalars.count - sharedSuffixCount - 1
            let latestIndex =
                latestScalars.count - sharedSuffixCount - 1
            guard previousScalars[previousIndex].value ==
                    latestScalars[latestIndex].value else {
                break
            }
            sharedSuffixCount += 1
        }

        let previousMiddleCount =
            previousScalars.count - sharedPrefixCount - sharedSuffixCount
        let latestMiddleCount =
            latestScalars.count - sharedPrefixCount - sharedSuffixCount
        let previousMiddleEnd =
            sharedPrefixCount + previousMiddleCount
        let previousMiddle = String(
            String.UnicodeScalarView(
                previousScalars[
                    sharedPrefixCount..<previousMiddleEnd
                ]
            )
        )
        let latestMiddleEnd =
            sharedPrefixCount + latestMiddleCount
        let latestMiddleScalars =
            latestScalars[
                sharedPrefixCount..<latestMiddleEnd
            ]
        let latestMiddle = String(
            String.UnicodeScalarView(latestMiddleScalars)
        )
        guard !previousMiddle.isEmpty || !latestMiddle.isEmpty,
              previousMiddle.isEmpty ||
                  AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespaceOnly(previousMiddle),
              latestMiddle.isEmpty ||
                  AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespaceOnly(latestMiddle) else {
            return nil
        }

        guard promptScalars.count <= previousScalars.count,
              previousScalars.suffix(promptScalars.count)
                .elementsEqual(promptScalars, by: {
                    $0.value == $1.value
                }) else {
            return nil
        }
        let promptStartOffset =
            previousScalars.count - promptScalars.count
        guard sharedPrefixCount >= promptStartOffset else {
            return nil
        }
        let relativeEditOffset = sharedPrefixCount - promptStartOffset
        guard relativeEditOffset + previousMiddleCount <=
                promptScalars.count else {
            return nil
        }
        let promptEditEnd = relativeEditOffset + previousMiddleCount
        let projectedPromptScalars =
            Array(promptScalars[..<relativeEditOffset]) +
            Array(latestMiddleScalars) +
            Array(promptScalars[promptEditEnd...])
        return String(
            String.UnicodeScalarView(projectedPromptScalars)
        )
    }

    private func projectedPromptUserDraftBase(
        writing: WritingAutocompleteContract,
        previousSurface: SuggestionSurfaceState
    ) -> (promptUserDraft: String, mode: String)? {
        guard let typedSinceWriting = SuggestionTextBytes.droppingPrefix(
            writing.userDraft,
            from: previousSurface.draft
        ) else {
            return nil
        }
        if writing.userDraft.isEmpty {
            guard writing.promptUserDraft.isEmpty else { return nil }
        } else {
            guard !writing.promptUserDraft.isEmpty,
                  SuggestionTextBytes.hasSuffix(
                      writing.userDraft,
                      writing.promptUserDraft
                  ) else {
                return nil
            }
        }
        let mode = typedSinceWriting.isEmpty ? "exactSurfaceDraft" : "extendedSurfaceDraft"
        return (writing.promptUserDraft + typedSinceWriting, mode)
    }

    private func isSoftSameSurfaceClear(_ update: AutocompleteSessionUpdate) -> Bool {
        guard update.display == .clear,
              update.surfaceProof == nil,
              update.cancellationCachePolicy == .preserveCache,
              update.requiredReadScope == .surfaceOnly,
              let acceptedSurfaceProof,
              acceptedSurfaceProof.draft.contains(where: { !$0.isWhitespace }) else {
            return false
        }
        if let clearSurfaceID = update.clearSurfaceID,
           clearSurfaceID != acceptedSurfaceProof.surfaceID {
            return false
        }
        return true
    }

    private func invalidateWritingProjectionAnchorIfNeeded(
        for surface: SuggestionSurfaceState
    ) {
        guard let anchor = writingProjectionAnchor else { return }
        guard surface.surfaceID == anchor.surface.surfaceID,
              projectedWritingContract(
                  from: anchor.writing,
                  previousSurface: anchor.surface,
                  projectedSurface: surface
              ) != nil else {
            writingProjectionAnchor = nil
            return
        }
    }

    private func beginSessionMutationProcessing(
        owningAcceptanceStartLease: AutocompleteAcceptanceStartLease? = nil,
        retainOwningAcceptanceStartLease: Bool = false,
        resolvesDeferredPhysicalDisplaySettlement: Bool = false
    ) async -> UInt64 {
        nextSessionMutationTicket &+= 1
        if nextSessionMutationTicket == 0 {
            nextSessionMutationTicket = 1
        }
        let ticket = nextSessionMutationTicket

        if let owningAcceptanceStartLease,
           acceptanceStartLease == owningAcceptanceStartLease,
           activeAcceptanceTransactionID == nil,
           activeSessionMutationTicket == nil,
           deferredPhysicalDisplaySettlement == nil {
            // The physical-Tab owner is entering its own failure recovery
            // instead of acceptNext. Admit that exact owner atomically and
            // keep unrelated mutations queued behind the recovery. Accounting
            // cleanup may retain the lease until its durable cancel settles.
            if !retainOwningAcceptanceStartLease {
                acceptanceStartLease = nil
                acceptanceStartLeaseCurrentnessInvalidation = nil
            }
            activateSessionMutation(ticket)
            return ticket
        }

        let mayResolveDeferredPhysicalDisplaySettlement =
            resolvesDeferredPhysicalDisplaySettlement &&
            deferredPhysicalDisplaySettlement != nil
        guard activeAcceptanceTransactionID != nil ||
                activeSessionMutationTicket != nil ||
                (
                    !mayResolveDeferredPhysicalDisplaySettlement &&
                    (
                        acceptanceStartLease != nil ||
                        deferredPhysicalDisplaySettlement != nil
                    )
                ) else {
            activateSessionMutation(ticket)
            return ticket
        }

        await withCheckedContinuation { continuation in
            pendingSessionMutations.append(PendingSessionMutation(
                ticket: ticket,
                resolvesDeferredPhysicalDisplaySettlement:
                    resolvesDeferredPhysicalDisplaySettlement,
                continuation: continuation
            ))
        }
        return ticket
    }

    private func finishSessionMutationProcessing(_ ticket: UInt64) {
        guard activeSessionMutationTicket == ticket else { return }
        activeSessionMutationTicket = nil
        resumeNextSessionMutationIfPossible()
        resumeAcceptanceStartStateWaiters()
    }

    private func resumeNextSessionMutationIfPossible() {
        guard activeAcceptanceTransactionID == nil,
              activeSessionMutationTicket == nil,
              !pendingSessionMutations.isEmpty else {
            return
        }
        let pendingIndex: Int
        if deferredPhysicalDisplaySettlement != nil {
            guard let resolvingIndex =
                    pendingSessionMutations.firstIndex(where: {
                        $0.resolvesDeferredPhysicalDisplaySettlement
                    }) else {
                return
            }
            pendingIndex = resolvingIndex
        } else {
            guard acceptanceStartWaiterCount == 0,
                  acceptanceStartLease == nil else {
                return
            }
            pendingIndex = pendingSessionMutations.startIndex
        }
        let pending = pendingSessionMutations.remove(at: pendingIndex)
        activateSessionMutation(pending.ticket)
        pending.continuation.resume()
    }

    private func activateSessionMutation(_ ticket: UInt64) {
        activeSessionMutationTicket = ticket
        sessionMutationGeneration &+= 1
        if sessionMutationGeneration == 0 {
            sessionMutationGeneration = 1
        }
    }

    private func beginAcceptanceTransaction(
        owningAcceptanceStartLease: AutocompleteAcceptanceStartLease?
    ) -> UInt64? {
        guard activeAcceptanceTransactionID == nil,
              activeSessionMutationTicket == nil,
              deferredPhysicalDisplaySettlement == nil else {
            return nil
        }
        switch (acceptanceStartLease, owningAcceptanceStartLease) {
        case (nil, nil):
            break
        case let (currentLease?, ownerLease?)
            where currentLease == ownerLease:
            acceptanceStartLease = nil
            acceptanceStartLeaseCurrentnessInvalidation = nil
        default:
            return nil
        }
        nextAcceptanceTransactionID &+= 1
        if nextAcceptanceTransactionID == 0 {
            nextAcceptanceTransactionID = 1
        }
        activeAcceptanceTransactionID = nextAcceptanceTransactionID
        return nextAcceptanceTransactionID
    }

    private func finishAcceptanceTransaction(_ transactionID: UInt64) {
        guard activeAcceptanceTransactionID == transactionID else { return }
        activeAcceptanceTransactionID = nil
        resumeNextSessionMutationIfPossible()
        resumeAcceptanceStartStateWaiters()
    }

    @discardableResult
    public func acceptNext(
        surface: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken,
        postAuthorization: SuggestionInjectionPostAuthorization,
        acceptanceStartLease: AutocompleteAcceptanceStartLease? = nil,
        currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation? = nil,
        shouldContinue: @escaping () -> Bool = { true }
    ) async -> AutocompleteAcceptanceResult {
        let writingProjectionLeaseCurrent =
            writingProjectionLeaseAllowsAcceptance(
                surfaceID: surface.surfaceID
            )
        publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
        guard activeAcceptanceTransactionID == nil,
              activeSessionMutationTicket == nil,
              deferredPhysicalDisplaySettlement == nil,
              writingProjectionLeaseCurrent,
              currentnessInvalidation?.isInvalidated != true,
              shouldContinue() else {
            let reason = !writingProjectionLeaseCurrent
                ? "surroundingContextRevalidationLeaseExpired"
                : activeAcceptanceTransactionID != nil
                    ? "acceptanceAlreadyInFlight"
                    : activeSessionMutationTicket != nil
                        ? "sessionMutationInProgress"
                        : "cancelledBeforeAcceptance"
            record(
                "runtimePipeline.autocomplete.acceptRejected",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging(["reason": reason]) { surface, _ in surface }
            )
            return .rejected(AutocompleteAcceptanceRejection(
                reason: reason,
                injectionAttempted: false,
                injectionPosted: false,
                retainedVisibleAcceptance: canRetainExactVisibleAcceptance(
                    surface: surface,
                    expectedToken: expectedToken
                )
            ))
        }

        guard let acceptanceTransactionID = beginAcceptanceTransaction(
            owningAcceptanceStartLease: acceptanceStartLease
        ) else {
            return .rejected(AutocompleteAcceptanceRejection(
                reason: "acceptanceTransactionUnavailable",
                injectionAttempted: false,
                injectionPosted: false,
                retainedVisibleAcceptance: canRetainExactVisibleAcceptance(
                    surface: surface,
                    expectedToken: expectedToken
                )
            ))
        }
        let transactionCurrentnessInvalidation =
            currentnessInvalidation ??
                SuggestionAcceptanceCurrentnessInvalidation()
        activeAcceptanceCurrentnessInvalidation =
            transactionCurrentnessInvalidation
        defer {
            if activeAcceptanceCurrentnessInvalidation ===
                transactionCurrentnessInvalidation {
                activeAcceptanceCurrentnessInvalidation = nil
            }
            finishAcceptanceTransaction(acceptanceTransactionID)
        }
        let preparedSessionMutationGeneration = sessionMutationGeneration
        let reservedAcceptance = await suggestionHandoff.reserveAcceptance(
            expectedToken: expectedToken,
            currentnessInvalidation: transactionCurrentnessInvalidation,
            shouldContinue: { [weak self] in
                guard let self else { return false }
                return self.writingProjectionLeaseAllowsAcceptance(
                    surfaceID: surface.surfaceID
                ) &&
                    !transactionCurrentnessInvalidation.isInvalidated &&
                    shouldContinue()
            }
        )
        publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
        guard let acceptanceReservation = reservedAcceptance else {
            return .rejected(AutocompleteAcceptanceRejection(
                reason: "acceptanceReservationUnavailable",
                injectionAttempted: false,
                injectionPosted: false,
                retainedVisibleAcceptance: canRetainExactVisibleAcceptance(
                    surface: surface,
                    expectedToken: expectedToken
                )
            ))
        }
        defer { suggestionHandoff.cancelAcceptanceReservation(acceptanceReservation) }
        let writingProjectionLeaseRemainsCurrent =
            writingProjectionLeaseAllowsAcceptance(
                surfaceID: surface.surfaceID
            )
        publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
        guard activeAcceptanceTransactionID == acceptanceTransactionID,
              activeSessionMutationTicket == nil,
              sessionMutationGeneration == preparedSessionMutationGeneration,
              writingProjectionLeaseRemainsCurrent,
              !transactionCurrentnessInvalidation.isInvalidated,
              shouldContinue() else {
            suggestionHandoff.cancelAcceptanceReservation(acceptanceReservation)
            let reason = !writingProjectionLeaseRemainsCurrent
                ? "surroundingContextRevalidationLeaseExpired"
                : sessionMutationGeneration != preparedSessionMutationGeneration ||
                    activeSessionMutationTicket != nil
                    ? "sessionMutationBeforeAcceptancePreparation"
                    : "cancelledBeforeAcceptancePreparation"
            record(
                "runtimePipeline.autocomplete.acceptRejected",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging(["reason": reason]) { surface, _ in surface }
            )
            return .rejected(AutocompleteAcceptanceRejection(
                reason: reason,
                injectionAttempted: false,
                injectionPosted: false,
                retainedVisibleAcceptance: canRetainExactVisibleAcceptance(
                    surface: surface,
                    expectedToken: expectedToken
                )
            ))
        }

        let currentAcceptanceSurface = currentAcceptanceSurface(
            requestedSurface: surface
        )
        guard let preparedContext = prepareAcceptanceContext(
            surface: currentAcceptanceSurface,
            expectedToken: expectedToken
        ) else {
            suggestionHandoff.cancelAcceptanceReservation(acceptanceReservation)
            record(
                "runtimePipeline.autocomplete.acceptRejected",
                fields: RuntimePipelineDiagnostics.surfaceFields(currentAcceptanceSurface)
            )
            let failureUpdate = session.handleAcceptancePreparationFailed(
                surfaceProof: currentAcceptanceSurface,
                reason: "prepareAcceptanceReturnedNil"
            )
            await apply(failureUpdate)
            return .rejected(AutocompleteAcceptanceRejection(reason: "prepareAcceptanceReturnedNil"))
        }
        let transactionShouldContinue = { [weak self] in
            guard let self,
                  self.activeAcceptanceTransactionID == acceptanceTransactionID,
                  self.sessionMutationGeneration == preparedSessionMutationGeneration,
                  self.writingProjectionLeaseAllowsAcceptance(
                      surfaceID: surface.surfaceID
                  ),
                  !transactionCurrentnessInvalidation.isInvalidated else {
                return false
            }
            return shouldContinue()
        }
        let result = await acceptPrepared(
            preparedContext,
            surface: currentAcceptanceSurface,
            acceptanceReservation: acceptanceReservation,
            postAuthorization: postAuthorization,
            shouldContinue: transactionShouldContinue
        )
        // Exact post authorization can be the first code to observe the
        // deadline, while holding the physical-input transaction. Publish the
        // synchronously retained obligation only after that transaction exits.
        publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
        return result
    }

    public func canAcceptNext(
        surface: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken
    ) -> Bool {
        guard activeAcceptanceTransactionID == nil,
              activeSessionMutationTicket == nil,
              deferredPhysicalDisplaySettlement == nil,
              writingProjectionLeaseAllowsAcceptance(
                  surfaceID: surface.surfaceID
              ) else {
            return false
        }
        let acceptanceSurface = currentAcceptanceSurface(
            requestedSurface: surface
        )
        if session.canPrepareAcceptance(
            surfaceProof: acceptanceSurface,
            expectedToken: expectedToken
        ) {
            return true
        }
        guard let physicalAcceptanceSession = physicalAcceptanceSession(
            surface: acceptanceSurface,
            expectedToken: expectedToken
        ) else {
            return false
        }
        return physicalAcceptanceSession.canPrepareAcceptance(
            surfaceProof: acceptanceSurface,
            expectedToken: expectedToken
        )
    }

    private func canRetainExactVisibleAcceptance(
        surface: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken
    ) -> Bool {
        guard writingProjectionLeaseAllowsAcceptance(
            surfaceID: surface.surfaceID
        ) else {
            return false
        }
        let acceptanceSurface = currentAcceptanceSurface(
            requestedSurface: surface
        )
        if session.canPrepareAcceptance(
            surfaceProof: acceptanceSurface,
            expectedToken: expectedToken
        ) {
            return true
        }
        guard let physicalAcceptanceSession = physicalAcceptanceSession(
            surface: acceptanceSurface,
            expectedToken: expectedToken
        ) else {
            return false
        }
        return physicalAcceptanceSession.canPrepareAcceptance(
            surfaceProof: acceptanceSurface,
            expectedToken: expectedToken
        )
    }

    /// Keeps a consumed physical Tab live while an already-started session
    /// mutation (most importantly an async replacement render) finishes or is
    /// deferred. The capture gate remains in-flight during this wait, allowing
    /// the renderer to preserve the exact older display contract.
    public func waitUntilAcceptanceCanStart(
        expectedSurfaceID: String,
        currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation? = nil,
        shouldContinue: @escaping () -> Bool
    ) async -> AutocompleteAcceptanceStartLease? {
        acceptanceStartWaiterCount += 1
        var acquiredLease: AutocompleteAcceptanceStartLease?
        defer {
            acceptanceStartWaiterCount -= 1
            if acquiredLease == nil {
                resumeNextSessionMutationIfPossible()
            }
        }
        while activeAcceptanceTransactionID != nil ||
            activeSessionMutationTicket != nil ||
            deferredPhysicalDisplaySettlement != nil ||
            acceptanceStartLease != nil {
            guard !Task.isCancelled,
                  writingProjectionLeaseAllowsAcceptance(
                      surfaceID: expectedSurfaceID
                  ),
                  currentnessInvalidation?.isInvalidated != true,
                  shouldContinue() else {
                return nil
            }
            await waitForAcceptanceStartStateChange(
                expectedSurfaceID: expectedSurfaceID,
                currentnessInvalidation: currentnessInvalidation,
                shouldContinue: shouldContinue
            )
        }
        guard !Task.isCancelled,
              writingProjectionLeaseAllowsAcceptance(
                  surfaceID: expectedSurfaceID
              ),
              currentnessInvalidation?.isInvalidated != true,
              shouldContinue() else {
            return nil
        }
        nextAcceptanceStartLeaseID &+= 1
        if nextAcceptanceStartLeaseID == 0 {
            nextAcceptanceStartLeaseID = 1
        }
        let lease = AutocompleteAcceptanceStartLease(
            id: nextAcceptanceStartLeaseID
        )
        acceptanceStartLease = lease
        acceptanceStartLeaseCurrentnessInvalidation =
            currentnessInvalidation
        acquiredLease = lease
        return lease
    }

    /// Releases the priority handoff when the caller cannot proceed from its
    /// synchronous surface proof read into `acceptNext`.
    public func cancelAcceptanceStartReservation(
        _ lease: AutocompleteAcceptanceStartLease
    ) {
        guard acceptanceStartLease == lease else { return }
        acceptanceStartLease = nil
        acceptanceStartLeaseCurrentnessInvalidation = nil
        resumeNextSessionMutationIfPossible()
        resumeAcceptanceStartStateWaiters()
    }

    private func waitForAcceptanceStartStateChange(
        expectedSurfaceID: String,
        currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation?,
        shouldContinue: @escaping () -> Bool
    ) async {
        repeat {
            nextAcceptanceStartStateWaiterID &+= 1
            if nextAcceptanceStartStateWaiterID == 0 {
                nextAcceptanceStartStateWaiterID = 1
            }
        } while acceptanceStartStateWaiters[
            nextAcceptanceStartStateWaiterID
        ] != nil
        let waiterID = nextAcceptanceStartStateWaiterID

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard acceptanceStartIsBlocked,
                      !Task.isCancelled,
                      writingProjectionLeaseAllowsAcceptance(
                          surfaceID: expectedSurfaceID
                      ),
                      currentnessInvalidation?.isInvalidated != true,
                      shouldContinue() else {
                    continuation.resume()
                    return
                }
                acceptanceStartStateWaiters[waiterID] =
                    AcceptanceStartStateWaiter(
                        continuation: continuation,
                        currentnessInvalidation: currentnessInvalidation,
                        currentnessObservation: nil
                    )
                guard let currentnessInvalidation else { return }
                guard let observation = currentnessInvalidation.observe({
                    [weak self] in
                    Task { @MainActor [weak self] in
                        self?.resumeAcceptanceStartStateWaiter(waiterID)
                    }
                }) else {
                    resumeAcceptanceStartStateWaiter(waiterID)
                    return
                }
                guard var waiter = acceptanceStartStateWaiters[waiterID] else {
                    currentnessInvalidation.removeObservation(observation)
                    return
                }
                waiter.currentnessObservation = observation
                acceptanceStartStateWaiters[waiterID] = waiter
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.resumeAcceptanceStartStateWaiter(waiterID)
            }
        }
    }

    private var acceptanceStartIsBlocked: Bool {
        activeAcceptanceTransactionID != nil ||
            activeSessionMutationTicket != nil ||
            deferredPhysicalDisplaySettlement != nil ||
            acceptanceStartLease != nil
    }

    private func resumeAcceptanceStartStateWaiter(_ waiterID: UInt64) {
        guard let waiter = acceptanceStartStateWaiters.removeValue(
            forKey: waiterID
        ) else {
            return
        }
        if let currentnessInvalidation = waiter.currentnessInvalidation,
           let currentnessObservation = waiter.currentnessObservation {
            currentnessInvalidation.removeObservation(currentnessObservation)
        }
        waiter.continuation.resume()
    }

    private func resumeAcceptanceStartStateWaiters() {
        let waiters = acceptanceStartStateWaiters
        acceptanceStartStateWaiters.removeAll()
        for waiter in waiters.values {
            if let currentnessInvalidation = waiter.currentnessInvalidation,
               let currentnessObservation = waiter.currentnessObservation {
                currentnessInvalidation.removeObservation(currentnessObservation)
            }
            waiter.continuation.resume()
        }
    }

    private func currentAcceptanceSurface(
        requestedSurface: SuggestionSurfaceState
    ) -> SuggestionSurfaceState {
        [requestedSurface, acceptedSurfaceProof, suggestionHandoff.currentSurfaceProof]
            .compactMap { $0 }
            .filter {
                $0.surfaceID == requestedSurface.surfaceID &&
                    $0.revisionId >= requestedSurface.revisionId &&
                    SuggestionTextBytes.equals(
                        $0.draft,
                        requestedSurface.draft
                    ) &&
                    $0.canInject &&
                    $0.placement != nil
            }
            .max(by: { $0.revisionId < $1.revisionId }) ?? requestedSurface
    }

    private func prepareAcceptanceContext(
        surface: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken
    ) -> PreparedAcceptanceContext? {
        var semanticAcceptanceSession = session
        if let preparedAcceptance = semanticAcceptanceSession.prepareAcceptance(
            surfaceProof: surface,
            expectedToken: expectedToken
        ) {
            return PreparedAcceptanceContext(
                acceptanceSession: semanticAcceptanceSession,
                preparedAcceptance: preparedAcceptance,
                source: .semantic
            )
        }

        guard var shadowAcceptanceSession = physicalAcceptanceSession(
            surface: surface,
            expectedToken: expectedToken
        ),
              let preparedAcceptance =
                  shadowAcceptanceSession.prepareAcceptance(
                      surfaceProof: surface,
                      expectedToken: expectedToken
                  ) else {
            return nil
        }
        return PreparedAcceptanceContext(
            acceptanceSession: shadowAcceptanceSession,
            preparedAcceptance: preparedAcceptance,
            source: .physicalShadow
        )
    }

    private func physicalAcceptanceSession(
        surface: SuggestionSurfaceState,
        expectedToken: SuggestionAcceptanceToken
    ) -> AutocompleteSession? {
        guard let displayPlan = suggestionHandoff.currentDisplayPlan,
              displayPlan.nextAcceptanceToken == expectedToken,
              displayPlan.surfaceID == surface.surfaceID,
              SuggestionTextBytes.equals(
                  displayPlan.expectedDraft,
                  surface.draft
              ),
              surface.revisionId >= displayPlan.revisionId,
              surface.canInject,
              surface.placement != nil,
              let renderedSurface = suggestionHandoff.currentSurfaceProof,
              renderedSurface.surfaceID == displayPlan.surfaceID,
              SuggestionTextBytes.equals(
                  renderedSurface.draft,
                  displayPlan.expectedDraft
              ),
              renderedSurface.revisionId >= displayPlan.revisionId,
              surface.revisionId >= renderedSurface.revisionId,
              let physicallyRenderedSession,
              let acceptanceSession =
                  physicallyRenderedSession.physicalAcceptanceSession(
                      preservingIdentifierHighWaterMarksFrom: session
                  ) else {
            return nil
        }
        return acceptanceSession
    }

    private func acceptPrepared(
        _ preparedContext: PreparedAcceptanceContext,
        surface: SuggestionSurfaceState,
        acceptanceReservation: SuggestionAcceptanceReservation,
        postAuthorization: SuggestionInjectionPostAuthorization,
        shouldContinue: @escaping () -> Bool
    ) async -> AutocompleteAcceptanceResult {
        let preparedAcceptance = preparedContext.preparedAcceptance
        let acceptanceSource = preparedContext.source
        var acceptanceSession = preparedContext.acceptanceSession
        let renderedSurface = suggestionHandoff.currentSurfaceProof ?? surface
        guard suggestionHandoff.prepareInjection(
            preparedAcceptance.authorizedInjection,
            currentSurface: surface,
            renderedSurface: renderedSurface,
            reservation: acceptanceReservation
            ) else {
            record(
                "runtimePipeline.autocomplete.acceptRejected",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging([
                        "acceptedText": RuntimePipelineDiagnostics.text(preparedAcceptance.textToInject),
                        "reason": "injectionAuthorizationRejected",
                        "lifecycle.surfaceID":
                            preparedAcceptance.authorizedInjection.surfaceID,
                        "lifecycle.displayID": String(
                            preparedAcceptance.authorizedInjection.displayID
                        ),
                    ]) { surface, _ in surface }
            )
            if acceptanceSource == .physicalShadow {
                // The live semantic session already rejected this contract.
                // Do not derive a semantic update from the older physical
                // snapshot. Retire only the physical authorization and let the
                // next live read revalidate current semantics.
                suggestionHandoff.cancelAcceptanceReservation(
                    acceptanceReservation
                )
                _ = await settlePhysicalDisplayClear(
                    surfaceID: preparedAcceptance.authorizedInjection.surfaceID
                )
                return .rejected(AutocompleteAcceptanceRejection(
                    reason: "physicalShadowInjectionAuthorizationRejected",
                    injectionAttempted: false,
                    injectionPosted: false,
                    retainedVisibleAcceptance: false
                ))
            } else {
                let failureUpdate =
                    acceptanceSession.handleAcceptanceInjectionFailed(
                        surfaceProof: surface,
                        reason: "injectionAuthorizationRejected",
                        afterVisualCommit: false
                    )
                session = acceptanceSession
                await apply(failureUpdate)
                return .rejected(AutocompleteAcceptanceRejection(
                    reason: "injectionAuthorizationRejected",
                    injectionAttempted: false,
                    injectionPosted: false
                ))
            }
        }

        var resolvedUpdate: AutocompleteSessionUpdate?
        var resolvedAcceptedSurface: SuggestionSurfaceState?
        var shouldApplyResolvedUpdate = true
        let injectionResult = await suggestionHandoff.inject(
            preparedAcceptance.authorizedInjection,
            currentSurface: surface,
            renderedSurface: renderedSurface,
            reservation: acceptanceReservation,
            postAuthorization: postAuthorization,
            onInjectionResolved: { [self] result in
                if result.succeeded {
                    let projectedAcceptedSurface =
                        acceptedSurfaceAfterInjection(
                            acceptedText:
                                preparedAcceptance
                                    .textToInject,
                            from: surface
                        )
                    acceptedSurfaceProof =
                        projectedAcceptedSurface
                    let update = acceptanceSession.handle(
                        preparedAcceptance.interaction,
                        surfaceProof:
                            projectedAcceptedSurface
                    )
                    switch acceptanceSource {
                    case .semantic:
                        session = acceptanceSession
                    case .physicalShadow:
                        session.adoptCommittedPhysicalAcceptanceState(
                            from: acceptanceSession
                        )
                    }
                    let acceptedSurface =
                        update.surfaceProof ??
                        projectedAcceptedSurface
                    acceptedSurfaceProof = acceptedSurface
                    resolvedUpdate = update
                    resolvedAcceptedSurface = acceptedSurface
                } else {
                    let retainedVisibleAcceptance = !result.attempted && !result.posted
                    if retainedVisibleAcceptance {
                        let failureUpdate =
                            acceptanceSession.handleAcceptanceInjectionNotAttempted(
                            surfaceProof: surface,
                            reason: result.reason
                        )
                        switch acceptanceSource {
                        case .semantic:
                            session = acceptanceSession
                        case .physicalShadow:
                            physicallyRenderedSession = acceptanceSession
                            // The same physical contract remains visible and
                            // authorized. Applying its semantic successor
                            // against the independent live session would merge
                            // two timelines, so retain it only in the shadow.
                            shouldApplyResolvedUpdate = false
                        }
                        resolvedUpdate = failureUpdate
                    } else {
                        let failureUpdate: AutocompleteSessionUpdate
                        switch acceptanceSource {
                        case .semantic:
                            failureUpdate =
                                acceptanceSession.handleAcceptanceInjectionFailed(
                                    surfaceProof: surface,
                                    reason: result.reason,
                                    afterVisualCommit: result.posted
                                )
                            session = acceptanceSession
                        case .physicalShadow:
                            // A physical attempt makes both timelines
                            // non-authoritative. Reset the semantic session
                            // forward and require fresh host proof.
                            physicallyRenderedSession = nil
                            failureUpdate = session.handleAcceptanceInjectionFailed(
                                surfaceProof: surface,
                                reason: result.reason,
                                afterVisualCommit: result.posted
                            )
                        }
                        resolvedUpdate = failureUpdate
                    }
                }
                // Session state resolves synchronously before the handoff
                // releases its reservation. The outer transaction remains held
                // until this update has also been applied.
            },
            shouldContinue: shouldContinue
        )
        guard let resolvedUpdate else {
            return .rejected(AutocompleteAcceptanceRejection(
                reason: "injectionResolutionMissing",
                injectionAttempted: injectionResult.attempted,
                injectionPosted: injectionResult.posted,
                retainedVisibleAcceptance: false
            ))
        }
        guard injectionResult.succeeded else {
            let retainedVisibleAcceptance = !injectionResult.attempted && !injectionResult.posted
            let failureReason = injectionResult.reason
            record(
                "runtimePipeline.autocomplete.acceptRejected",
                fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                    .merging([
                        "acceptedText": RuntimePipelineDiagnostics.text(preparedAcceptance.textToInject),
                        "reason": failureReason,
                        "injectionAttempted": RuntimePipelineDiagnostics.bool(injectionResult.attempted),
                        "injectionPosted": RuntimePipelineDiagnostics.bool(injectionResult.posted),
                        "retainedVisibleAcceptance": RuntimePipelineDiagnostics.bool(retainedVisibleAcceptance),
                        "lifecycle.surfaceID":
                            preparedAcceptance.authorizedInjection.surfaceID,
                        "lifecycle.displayID": String(
                            preparedAcceptance.authorizedInjection.displayID
                        ),
                    ]) { surface, _ in surface }
            )
            if shouldApplyResolvedUpdate {
                await apply(resolvedUpdate)
            }
            return .rejected(AutocompleteAcceptanceRejection(
                reason: failureReason,
                injectionAttempted: injectionResult.attempted,
                injectionPosted: injectionResult.posted,
                retainedVisibleAcceptance: retainedVisibleAcceptance
            ))
        }

        let acceptedSurface = resolvedAcceptedSurface ?? surface

        #if DEBUG
        let resolvedAcceptanceDecisions = session.lifecycleDiagnosticDecisions(
            merging: resolvedUpdate.decisions
        )
        let resolvedAcceptanceLifecycleFields =
            RuntimePipelineDiagnostics.sessionDecisionFields(
                resolvedAcceptanceDecisions
            ).merging(
                RuntimePipelineDiagnostics.displayDecisionFields(
                    decisions: resolvedAcceptanceDecisions
                )
            ) { current, _ in current }
        record(
            "runtimePipeline.autocomplete.accepted",
            fields: RuntimePipelineDiagnostics.surfaceFields(acceptedSurface)
                .merging([
                    "acceptedText": RuntimePipelineDiagnostics.text(preparedAcceptance.textToInject),
                    "acceptedTextLength": String(preparedAcceptance.textToInject.count),
                    "phase": "keyboardPosted",
                    "lifecycle.surfaceID":
                        preparedAcceptance.authorizedInjection.surfaceID,
                    "lifecycle.displayID": String(
                        preparedAcceptance.authorizedInjection.displayID
                    ),
                    "lifecycle.outcome": "tabAccepted",
                ]) { surface, _ in surface }
                .merging(resolvedAcceptanceLifecycleFields) { current, _ in current }
        )
        #endif
        if shouldContinue() {
            await apply(resolvedUpdate)
        } else {
            // The host post is already committed, but later physical input has
            // advanced the capture epoch and owns the next display. Keep the
            // accepted session state/accounting, remove the stale overlay, and
            // do not publish this acceptance's superseded successor token.
            let displayPlanToClear = suggestionHandoff.currentDisplayPlan
            let clearSettlement = await settlePhysicalDisplayClear(
                surfaceID: acceptedSurface.surfaceID
            )
            if clearSettlement.removedCommittedDisplay {
                #if DEBUG
                record(
                    "runtimePipeline.autocomplete.physicalDisplayClearedForOrderedInput",
                    fields: RuntimePipelineDiagnostics.surfaceFields(acceptedSurface)
                        .merging([
                            "clearCommitted": "true",
                            "clearSurfaceID": acceptedSurface.surfaceID,
                            "displayID": displayPlanToClear.map {
                                String($0.displayID)
                            } ?? String(
                                preparedAcceptance.authorizedInjection.displayID
                            ),
                            "reason":
                                "orderedPhysicalInputAfterCommittedPost",
                        ]) { current, _ in current }
                )
                #endif
            }
            record(
                "runtimePipeline.autocomplete.acceptanceSuccessorDeferred",
                fields: RuntimePipelineDiagnostics.surfaceFields(acceptedSurface)
                    .merging([
                        "acceptedTextLength": String(preparedAcceptance.textToInject.count),
                        "reason":
                            "orderedPhysicalInputAfterCommittedPost",
                    ]) { surface, _ in surface }
            )
        }

        #if DEBUG
        let acceptanceVerificationCorrelation =
            session.acceptanceVerificationCorrelationFields(
                displayID:
                    preparedAcceptance.authorizedInjection.displayID,
                revisionId:
                    preparedAcceptance.authorizedInjection.revisionId,
                acceptedUnitCount:
                    preparedAcceptance.authorizedInjection
                        .acceptedUnitCount
            ) ?? [
                "lifecycle.surfaceID":
                    preparedAcceptance.authorizedInjection.surfaceID,
                "lifecycle.displayID": String(
                    preparedAcceptance.authorizedInjection.displayID
                ),
                "lifecycle.revisionId": String(
                    preparedAcceptance.authorizedInjection.revisionId
                ),
                "lifecycle.acceptedUnitCount": String(
                    preparedAcceptance.authorizedInjection
                        .acceptedUnitCount
                ),
            ]
        record(
            "runtimePipeline.autocomplete.acceptanceCommitted",
            fields:
                RuntimePipelineDiagnostics.surfaceFields(
                    acceptedSurface
                )
                .merging([
                    "acceptedTextLength":
                        String(
                            preparedAcceptance.textToInject.count
                        ),
                    "verificationPlan":
                        "typedEditOrLiveSurfaceProof",
                    "verificationStatus":
                        "awaitingHostSurfaceProof",
                ]) { current, _ in current }
                .merging(resolvedAcceptanceLifecycleFields) {
                    current, _ in current
                }
                .merging(acceptanceVerificationCorrelation) {
                    current, _ in current
                }
        )
        #endif
        return .accepted(acceptedText: preparedAcceptance.textToInject, surface: acceptedSurface)
    }

    private func acceptedSurfaceAfterInjection(
        acceptedText: String,
        from surface: SuggestionSurfaceState
    ) -> SuggestionSurfaceState {
        let expectedDraft = surface.draft + acceptedText
        let projected = acceptedSurfaceProjector(
            surface,
            acceptedText
        )
        guard projected.surfaceID == surface.surfaceID,
              projected.revisionId >= surface.revisionId,
              projected.surroundingContextObservationRevision ==
                  surface.surroundingContextObservationRevision,
              SuggestionTextBytes.equals(
                  projected.draft,
                  expectedDraft
              ),
              projected.proofKind == .projected,
              let projectionBaseDraft =
                  projected.projectionBaseDraft,
              SuggestionTextBytes.hasPrefix(
                  surface.draft,
                  projectionBaseDraft
              ) else {
            return SuggestionSurfaceState(
                surfaceID: surface.surfaceID,
                revisionId: surface.revisionId,
                surroundingContextObservationRevision:
                    surface.surroundingContextObservationRevision,
                draft: expectedDraft,
                placement: nil,
                canInject: false,
                proofKind: .projected,
                projectionBaseDraft:
                    surface.proofKind == .projected
                        ? surface.projectionBaseDraft ??
                            surface.draft
                        : surface.draft
            )
        }
        return projected
    }

    @discardableResult
    public func reset(
        surfaceID: String? = nil,
        reason: String = "resetRequested",
        shouldContinue: @escaping @MainActor () -> Bool = { true },
        cancellationCachePolicyOverride:
            AutocompleteCancellationCachePolicy? = nil
    ) async -> Bool {
        let resetTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(resetTicket) }
        guard shouldContinue() else {
            record(
                "runtimePipeline.autocomplete.resetSkipped",
                fields: [
                    "surfaceID": surfaceID ?? "nil",
                    "reason": reason,
                    "skippedReason": "staleRuntimeGeneration",
                    "phase": "beforeCancelRuntimeWork",
                ]
            )
            return false
        }
        let surfaceIDToClear = surfaceID ?? acceptedSurfaceProof?.surfaceID ??
            suggestionHandoff.currentDisplayPlan?.surfaceID
        let cancellationCachePolicy =
            cancellationCachePolicyOverride.map {
                RuntimeCancellationCachePolicyDecision(
                    policy: $0,
                    source: "explicitResetOverride",
                    nilSurfacePreservedActiveCache: false
                )
            } ?? cancellationCachePolicyForReset(surfaceID: surfaceID)
        await cancelRuntimeWork(
            surfaceID: surfaceIDToClear,
            reason: "reset:\(reason)",
            cachePolicy: cancellationCachePolicy.policy,
            cachePolicySource: cancellationCachePolicy.source,
            nilSurfacePreservedActiveCache: cancellationCachePolicy.nilSurfacePreservedActiveCache
        )
        guard shouldContinue() else {
            record(
                "runtimePipeline.autocomplete.resetSkipped",
                fields: [
                    "surfaceID": surfaceID ?? "nil",
                    "reason": reason,
                    "skippedReason": "staleRuntimeGeneration",
                    "phase": "afterCancelRuntimeWork",
                ]
            )
            return false
        }
        record(
            "runtimePipeline.autocomplete.reset",
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "resolvedClearSurfaceID": surfaceIDToClear ?? "nil",
                "reason": reason,
                "cachePolicy": cancellationCachePolicy.policy.rawValue,
                "cachePolicySource": cancellationCachePolicy.source,
                "nilSurfacePreservedActiveCache": RuntimePipelineDiagnostics.bool(
                    cancellationCachePolicy.nilSurfacePreservedActiveCache
                ),
            ]
        )
        acceptedSurfaceProof = nil
        writingProjectionAnchor = nil
        retainedWritingProjectionLeaseRevalidationRequirement = nil
        publishedWritingProjectionLeaseRevalidationRequirement = nil
        idlePreparedFocusRoutingIdentifier = nil
        let update = session.reset(clearSurfaceID: surfaceIDToClear, reason: reason)
        record(
            "runtimePipeline.autocomplete.resetSessionUpdated",
            fields: sessionUpdateFields(update)
        )
        await apply(update)
        return true
    }

    public func cancelRuntimeWork(
        surfaceID: String? = nil,
        reason: String = "runtimeWorkCancelled",
        cachePolicy: AutocompleteCancellationCachePolicy = .invalidateCache,
        cachePolicySource: String = "directRuntimeCancellation",
        nilSurfacePreservedActiveCache: Bool = false
    ) async {
        _ = beginApplyEpoch()
        let surfaceIDToClear = surfaceID ?? acceptedSurfaceProof?.surfaceID
        let displayPlanToClear = suggestionHandoff.currentDisplayPlan
        #if DEBUG
        recordRuntimeCancellationRequested(
            surfaceID: surfaceID,
            reason: reason,
            cachePolicy: cachePolicy,
            cachePolicySource: cachePolicySource,
            surfaceIDToClear: surfaceIDToClear,
            nilSurfacePreservedActiveCache: nilSurfacePreservedActiveCache
        )
        #endif
        hardCancelActiveModelRequest(
            cachePolicy: cachePolicy,
            reason: reason
        )
        acceptedSurfaceProof = nil
        writingProjectionAnchor = nil
        retainedWritingProjectionLeaseRevalidationRequirement = nil
        publishedWritingProjectionLeaseRevalidationRequirement = nil
        session.cancelFullContextRecovery()
        idlePreparedFocusRoutingIdentifier = nil
        let clearSettlement = await settlePhysicalDisplayClear(
            surfaceID: surfaceIDToClear
        )
        if clearSettlement.removedCommittedDisplay {
            if let displayPlanToClear {
                record(
                    "runtimePipeline.autocomplete.displayCleared",
                    fields: [
                        "surfaceID": displayPlanToClear.surfaceID,
                        "clearSurfaceID": displayPlanToClear.surfaceID,
                        "displayID": String(displayPlanToClear.displayID),
                        "clearCommitted": RuntimePipelineDiagnostics.bool(true),
                        "terminalSource": "runtimeCancellation",
                        "reason": reason,
                        "lifecycle.surfaceID": displayPlanToClear.surfaceID,
                        "lifecycle.displayID": String(displayPlanToClear.displayID),
                        "lifecycle.outcome": "cleared",
                        "lifecycle.terminalReason": "runtimeCancellation",
                    ]
                )
            }
        }
    }

    private func cancellationCachePolicyForReset(
        surfaceID: String?
    ) -> RuntimeCancellationCachePolicyDecision {
        cancellationCachePolicyDecision(
            surfaceID: surfaceID,
            source: "sessionReset"
        )
    }

    private func cancellationCachePolicyDecision(
        surfaceID: String?,
        source: String
    ) -> RuntimeCancellationCachePolicyDecision {
        let policy = session.cancellationCachePolicyForClear(surfaceID: surfaceID)
        let nilSurfacePreservedActiveCache = surfaceID == nil && policy == .preserveCache
        let resolvedSource: String
        if nilSurfacePreservedActiveCache {
            resolvedSource = "\(source):nilSurfaceActiveCachePreservation"
        } else if surfaceID == nil {
            resolvedSource = "\(source):nilSurfaceNoActiveCache"
        } else {
            resolvedSource = source
        }
        return RuntimeCancellationCachePolicyDecision(
            policy: policy,
            source: resolvedSource,
            nilSurfacePreservedActiveCache: nilSurfacePreservedActiveCache
        )
    }

    @discardableResult
    func handleProductWritingContractUnavailable(
        surfaceID: String,
        reason: String,
        commitFence: RuntimeHostTextMutationCommitFence?,
        shouldApply: @escaping @MainActor () -> Bool
    ) async -> RuntimeAutocompletePipelineMutationResult {
        guard !Task.isCancelled, shouldApply() else {
            record(
                "runtimePipeline.autocomplete.productWritingContractUnavailableSkipped",
                fields: [
                    "surfaceID": surfaceID,
                    "reason": reason,
                    "skippedReason": "staleRuntimeGeneration",
                ]
            )
            return .staleRuntimeGeneration
        }
        let sessionMutationTicket =
            await beginSessionMutationProcessing()
        defer {
            finishSessionMutationProcessing(
                sessionMutationTicket
            )
        }
        guard !Task.isCancelled, shouldApply() else {
            record(
                "runtimePipeline.autocomplete.productWritingContractUnavailableSkipped",
                fields: [
                    "surfaceID": surfaceID,
                    "reason": reason,
                    "skippedReason": "staleRuntimeGeneration",
                ]
            )
            return .staleRuntimeGeneration
        }
        record(
            "runtimePipeline.autocomplete.productWritingContractUnavailable",
            fields: [
                "surfaceID": surfaceID,
                "reason": reason,
            ]
        )
        let committedUpdate = commitHostTextMutationFenced(
            commitFence
        ) {
            guard !Task.isCancelled, shouldApply() else {
                return RuntimeGenerationGuardedCommit<
                    AutocompleteSessionUpdate
                >.staleRuntimeGeneration
            }
            return RuntimeGenerationGuardedCommit.committed(
                session.handleSurfaceProofUnavailable(
                    clearSurfaceID: surfaceID,
                    reason: reason
                )
            )
        }
        guard let committedUpdate else {
            record(
                "runtimePipeline.autocomplete.productWritingContractUnavailableCommitDeferred",
                fields: [
                    "surfaceID": surfaceID,
                    "reason": reason,
                    "deferredReason":
                        "hostTextMutationBoundaryChanged",
                ]
            )
            return .hostTextMutationDeferred
        }
        guard case .committed(let update) = committedUpdate else {
            record(
                "runtimePipeline.autocomplete.productWritingContractUnavailableCommitSkipped",
                fields: [
                    "surfaceID": surfaceID,
                    "reason": reason,
                    "skippedReason": "staleRuntimeGeneration",
                ]
            )
            return .staleRuntimeGeneration
        }
        record(
            "runtimePipeline.autocomplete.productWritingContractUnavailableSessionUpdated",
            fields: sessionUpdateFields(update)
                .merging([
                    "surfaceID": surfaceID,
                    "reason": reason,
                ]) { update, _ in update }
        )
        await apply(
            update,
            respectCurrentTaskCancellation: false
        )
        return .committed
    }

    @discardableResult
    public func handleSurfaceProofUnavailable(
        surfaceID: String? = nil,
        reason: String = "surfaceProofUnavailable",
        isTextMutation: Bool = false,
        acceptanceStartLease: AutocompleteAcceptanceStartLease? = nil,
        retainAcceptanceStartLeaseDuringRecovery: Bool = false
    ) async -> Bool {
        let sessionMutationTicket = await beginSessionMutationProcessing(
            owningAcceptanceStartLease: acceptanceStartLease,
            retainOwningAcceptanceStartLease:
                retainAcceptanceStartLeaseDuringRecovery
        )
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        record(
            "runtimePipeline.autocomplete.surfaceProofUnavailable",
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "reason": reason,
                "isTextMutation": RuntimePipelineDiagnostics.bool(isTextMutation),
            ]
        )
        let update = session.handleSurfaceProofUnavailable(
            clearSurfaceID: surfaceID,
            reason: reason
        )
        record(
            "runtimePipeline.autocomplete.surfaceProofUnavailableSessionUpdated",
            fields: sessionUpdateFields(update)
        )
        await apply(
            update,
            respectCurrentTaskCancellation: false
        )
        return true
    }

    #if DEBUG
    private func recordRuntimeCancellationRequested(
        surfaceID: String?,
        reason: String,
        cachePolicy: AutocompleteCancellationCachePolicy,
        cachePolicySource: String,
        surfaceIDToClear: String?,
        nilSurfacePreservedActiveCache: Bool
    ) {
        record(
            "runtimePipeline.autocomplete.runtimeCancellationRequested",
            fields: [
                "reason": reason,
                "requestedCachePolicy": cachePolicy.rawValue,
                "cachePolicySource": cachePolicySource,
                "surfaceID": surfaceID ?? "nil",
                "surfaceIDToClear": surfaceIDToClear ?? "nil",
                "activeRequestID": activeModelRequestID.map(String.init) ?? "nil",
                "queuedRequestID": queuedModelRequest.map { String($0.request.id) } ?? "nil",
                "nilSurfacePreservedActiveCache": RuntimePipelineDiagnostics.bool(nilSurfacePreservedActiveCache),
            ]
        )
    }
    #endif

    public func waitForModelIdle() async {
        while let modelTask {
            await modelTask.value
        }
    }

    #if DEBUG
    func applyValidationUpdate(_ update: AutocompleteSessionUpdate) async {
        await apply(update)
    }
    #endif

    private func apply(
        _ update: AutocompleteSessionUpdate,
        respectCurrentTaskCancellation: Bool = true,
        traceId: String? = nil,
        reusingApplyEpoch: UInt64? = nil,
        placementRefitDepth: Int = 0,
        resolvingDeferredPhysicalDisplaySettlement: Bool = false
    ) async {
        let displaySuggestionOpportunity: SuggestionOpportunity?
        if case .show = update.display {
            displaySuggestionOpportunity =
                session.currentSuggestionOpportunity
        } else {
            displaySuggestionOpportunity = nil
        }
        // This one-shot reducer transition is safe across cancellation because
        // Runtime applies it only to an already-visible identical token. A
        // stale settlement is a no-op, while dropping it here would strand a
        // buffered physical Tab after the session consumed host proof.
        _ = applyExactPhysicalAcceptanceSettlement(
            update.exactPhysicalAcceptanceSettlement,
            traceId: traceId
        )
        guard !respectCurrentTaskCancellation || !Task.isCancelled else {
            cancelModelRequestOwnedByCancelledUpdate(
                update,
                reason: "taskCancelledBeforeApply"
            )
            return
        }
        let ownsApplyTransaction = reusingApplyEpoch == nil
        let currentApplyEpoch: UInt64
        if let reusingApplyEpoch {
            guard reusingApplyEpoch == applyEpoch else { return }
            currentApplyEpoch = reusingApplyEpoch
            mergeApplyTransactionReadScope(update.requiredReadScope)
        } else {
            currentApplyEpoch = beginApplyEpoch()
            applyTransactionRequiredReadScope = update.requiredReadScope
        }
        #if DEBUG
        recordAutocompleteDecisionEvents(
            session.takeAcceptanceVerificationDecisions(),
            traceId: traceId
        )
        recordAutocompleteDecisionEvents(update.decisions, traceId: traceId)
        #endif
        let defersFinalTabCaptureUntilPhysicalClear: Bool
        switch update.display {
        case .clear:
            defersFinalTabCaptureUntilPhysicalClear = true

        case .show:
            defersFinalTabCaptureUntilPhysicalClear = false

        case .unchanged:
            defersFinalTabCaptureUntilPhysicalClear = false
            applyTabCapture(update.tabCapture)
        }
        var didApplyModelScheduling = false
        if shouldApplyModelSchedulingBeforeDisplay(update) {
            await applyModelScheduling(update, traceId: traceId)
            guard currentApplyEpoch == applyEpoch else { return }
            didApplyModelScheduling = true
        }
        switch update.display {
        case .unchanged:
            if let surfaceProof = update.surfaceProof {
                acceptedSurfaceProof = surfaceProof
                invalidateWritingProjectionAnchorIfNeeded(for: surfaceProof)
            }
            if suggestionHandoff.currentDisplayPlan != nil,
               session.hasVisibleRenderedDisplay {
                physicallyRenderedSession = session
            }

        case .clear:
            let surfaceIDToClear = update.clearSurfaceID ?? update.surfaceProof?.surfaceID ?? acceptedSurfaceProof?.surfaceID
            let displayPlanToClear = suggestionHandoff.currentDisplayPlan
            if let surfaceProof = update.surfaceProof {
                acceptedSurfaceProof = surfaceProof
                invalidateWritingProjectionAnchorIfNeeded(for: surfaceProof)
            } else if !isSoftSameSurfaceClear(update) {
                acceptedSurfaceProof = nil
                writingProjectionAnchor = nil
            }
            record(
                "runtimePipeline.autocomplete.displayClearRequested",
                traceId: traceId,
                fields: sessionUpdateFields(update)
            )
            let clearSettlement = await settlePhysicalDisplayClear(
                surfaceID: surfaceIDToClear
            )
            let clearOutcome = clearSettlement.outcome
            guard currentApplyEpoch == applyEpoch else { return }
            if clearOutcome != .cleared {
                record(
                    "runtimePipeline.autocomplete.displayClearDeferred",
                    traceId: traceId,
                    fields: sessionUpdateFields(update).merging([
                        "clearCommitted": RuntimePipelineDiagnostics.bool(false),
                        "deferReason": clearOutcome.rawValue,
                    ]) { update, _ in update }
                )
            }
            switch clearOutcome {
            case .deferredForPhysicalInput:
                if let exactAcceptanceToken =
                        displayPlanToClear?.nextAcceptanceToken,
                   exactPhysicalAcceptanceOwnerValidator?(
                       exactAcceptanceToken
                   ) == true {
                    // This clear is blocked by an exact acceptance owner that
                    // is guaranteed to finish against the current physical
                    // offer. That owner may have become ready in an earlier
                    // surface update before a later full-context update asked
                    // to clear the same display. A blocking apply-tail
                    // obligation would wait on the acceptance while the
                    // acceptance waited on the obligation. Keep the clear
                    // nonblocking in the physical ledger, complete this
                    // update's scheduling/read-scope tail, and let acceptance
                    // completion re-derive the then-current physical intent.
                    record(
                        "runtimePipeline.autocomplete.displayClearDeferredForExactAcceptance",
                        traceId: traceId,
                        fields: [
                            "surfaceID": exactAcceptanceToken.surfaceID,
                            "displayID": String(
                                exactAcceptanceToken.displayID
                            ),
                            "revisionId": String(
                                exactAcceptanceToken.revisionId
                            ),
                            "deferReason": clearOutcome.rawValue,
                            "physicalRemainder": "ledger",
                        ]
                    )
                    break
                }
                // The exact physical display contract remains in the shadow
                // while captured or ordered input resolves. The newer
                // semantic draft/projection remains authoritative and must
                // never be replaced with that shadow.
                retainDeferredPhysicalDisplaySettlement(
                    update: update,
                    applyEpoch: currentApplyEpoch,
                    didApplyModelScheduling: didApplyModelScheduling,
                    ownsRootApplyTransaction: ownsApplyTransaction,
                    traceId: traceId
                )
                return

            case .notCommitted:
                if resolvingDeferredPhysicalDisplaySettlement {
                    // The release raced another physical-input generation.
                    // Keep the original apply tail owned until an empty commit
                    // actually settles; cancellation and Tab unavailability
                    // must not publish beneath the still-visible ghost.
                    return
                }
                // A stale CAS claim is not an acceptance win. Keep the
                // semantic mutation, complete its model/read-scope work, and
                // publish the logical Tab state. The gate retains its physical
                // invalidation hold until a later empty/visible commit.
                if defersFinalTabCaptureUntilPhysicalClear {
                    applyTabCapture(update.tabCapture)
                }

            case .cleared:
                if clearSettlement.removedCommittedDisplay {
                    record(
                        "runtimePipeline.autocomplete.displayCleared",
                        traceId: traceId,
                        fields: sessionUpdateFields(update).merging([
                            "clearCommitted": RuntimePipelineDiagnostics.bool(true),
                            "clearSurfaceID": surfaceIDToClear ?? "nil",
                            "lifecycle.surfaceID": displayPlanToClear?.surfaceID ??
                                surfaceIDToClear ?? "nil",
                            "lifecycle.displayID": displayPlanToClear.map {
                                String($0.displayID)
                            } ?? "nil",
                            "lifecycle.outcome": "cleared",
                            "lifecycle.terminalReason": "displayCleared",
                        ]) { update, _ in update }
                    )
                }
                if defersFinalTabCaptureUntilPhysicalClear {
                    if !resolvingDeferredPhysicalDisplaySettlement {
                        applyTabCapture(update.tabCapture)
                    }
                }
            }

        case .show(let displayPlan):
            let hadPhysicallyRenderedDisplayBeforeRender =
                hasPhysicallyRenderedDisplay
            guard let surface = update.surfaceProof ?? acceptedSurfaceProof else {
                record(
                    "runtimePipeline.autocomplete.displayDropped",
                    traceId: traceId,
                    fields: [
                        "reason": "missingSurfaceProof",
                    ]
                )
                let displayPlanToClear = suggestionHandoff.currentDisplayPlan
                let clearSettlement =
                    await settlePhysicalDisplayClear()
                if clearSettlement.removedCommittedDisplay {
                    #if DEBUG
                    record(
                        "runtimePipeline.autocomplete.displayCleared",
                        traceId: traceId,
                        fields: [
                            "clearCommitted": "true",
                            "clearSurfaceID": displayPlanToClear?.surfaceID ??
                                displayPlan.surfaceID,
                            "lifecycle.surfaceID": displayPlanToClear?.surfaceID ??
                                displayPlan.surfaceID,
                            "lifecycle.displayID": displayPlanToClear.map {
                                String($0.displayID)
                            } ?? "nil",
                            "lifecycle.outcome": "cleared",
                            "lifecycle.terminalReason": "missingSurfaceProofRecovery",
                        ].merging(
                            RuntimePipelineDiagnostics.displayDecisionFields(
                                decisions: update.decisions
                            )
                        ) { current, _ in current }
                    )
                    #endif
                }
                guard currentApplyEpoch == applyEpoch else { return }
                break
            }
            #if DEBUG
            // AutoComplete is the source of truth for whether this render is
            // revealing a suggestion or updating one that is already visible.
            // Keep this classification out of the renderer and diagnostics
            // recorder so neither has to infer product state from event order.
            let diagnosticRevealKind = RuntimePipelineDiagnostics.revealKind(
                hasVisibleRenderedDisplay:
                    hadPhysicallyRenderedDisplayBeforeRender
            )
            let diagnosticRevealCause = RuntimePipelineDiagnostics.revealCause(
                decisions: update.decisions
            )
            let diagnosticDisplayDecisionFields = RuntimePipelineDiagnostics.displayDecisionFields(
                decisions: update.decisions
            )
            #endif
            if let surfaceProof = update.surfaceProof {
                acceptedSurfaceProof = surfaceProof
                invalidateWritingProjectionAnchorIfNeeded(for: surfaceProof)
            }
            record(
                "runtimePipeline.autocomplete.displayApplyRequested",
                traceId: traceId,
                fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                    displayPlan: displayPlan,
                    surface: surface,
                    renderPreflight: nil
                ).merging([
                    "displayApplyRequested": RuntimePipelineDiagnostics.bool(true),
                ]) { existing, _ in existing }
            )
            #if DEBUG
            let renderSpan = RuntimePipelineDiagnostics.beginSpan(
                "render.apply",
                appBundleId: diagnosticAppBundleId,
                traceId: traceId,
                budgetMs: 16,
                fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                    displayPlan: displayPlan,
                    surface: surface,
                    renderPreflight: nil
                )
            )
            #endif
            var resolvedRenderFeedback: AutocompleteSessionUpdate?
            var physicallyCommittedRenderUptimeNanoseconds: UInt64?
            let displayOperationID = session.beginPhysicalDisplayShow(
                displayPlan,
                surfaceProof: surface,
                opportunity: displaySuggestionOpportunity
            )
            var didResolvePhysicalDisplayOperation = false
            let renderOutcome = await suggestionHandoff.apply(
                .show(displayPlan),
                surfaceProof: surface,
                renderIsCurrent: { [weak self] in
                    self?.writingProjectionLeaseAllowsAcceptance(
                        surfaceID: surface.surfaceID
                    ) == true
                },
                onRenderResolved: { [weak self] interaction in
                    guard let self else { return false }
                    // This callback runs inside the gate's bounded physical
                    // visibility transaction. Keep it to pure AutoComplete
                    // state and exact-token validation; scheduling, diagnostics,
                    // and other runtime work are applied after the lock opens.
                    let preFeedbackSession = self.session
                    var feedbackUpdate = self.session.handle(interaction)
                    let writingProjectionLeaseIsCurrent =
                        self.writingProjectionLeaseAllowsAcceptance(
                            surfaceID: surface.surfaceID
                        )
                    let interactionRequiresCurrentWritingProjectionLease: Bool
                    switch interaction {
                    case .displayRendered, .displayPlacementChanged:
                        interactionRequiresCurrentWritingProjectionLease = true
                    default:
                        interactionRequiresCurrentWritingProjectionLease = false
                    }
                    let authorizes =
                        (
                            !interactionRequiresCurrentWritingProjectionLease ||
                                writingProjectionLeaseIsCurrent
                        ) &&
                        self.renderFeedbackAuthorizesPhysicalOutcome(
                            interaction,
                            feedbackUpdate: feedbackUpdate,
                            expectedDisplayPlan: displayPlan
                        )
                    let unauthorizedDisplayIdentity: (
                        displayID: UInt64,
                        surfaceID: String,
                        revisionId: UInt64
                    )?
                    switch interaction {
                    case .displayRendered(
                        let displayID,
                        let surfaceID,
                        let revisionId,
                        _,
                        _
                    ),
                    .displayPlacementChanged(
                        let displayID,
                        let surfaceID,
                        let revisionId,
                        _
                    ):
                        unauthorizedDisplayIdentity = (
                            displayID,
                            surfaceID,
                            revisionId
                        )
                    default:
                        unauthorizedDisplayIdentity = nil
                    }
                    if !authorizes,
                       let unauthorizedDisplayIdentity {
                        // The physical commit is transactional. Roll back every
                        // append-only authorization/offer mutation made by the
                        // provisional rendered callback before resolving the
                        // committed empty result as a rejection.
                        self.session = preFeedbackSession
                        let rejectionReason: SuggestionRenderRejectionReason =
                            writingProjectionLeaseIsCurrent
                                ? .renderProofRejected
                                : .renderProof(
                                    .surroundingContextChanged
                                )
                        feedbackUpdate = self.session.handle(.displayRenderRejected(
                            displayID: unauthorizedDisplayIdentity.displayID,
                            surfaceID: unauthorizedDisplayIdentity.surfaceID,
                            revisionId: unauthorizedDisplayIdentity.revisionId,
                            reason: rejectionReason
                        ))
                    }
                    resolvedRenderFeedback = feedbackUpdate
                    switch interaction {
                    case .displayRendered(
                        let displayID,
                        _,
                        _,
                        let renderedDisplayPlan,
                        let renderedSurfaceProof
                    ):
                        if authorizes {
                            self.session.receivePhysicalDisplayEvent(
                                .showCommitted(
                                    operationID: displayOperationID,
                                    displayPlan: renderedDisplayPlan,
                                    renderedSurfaceProof:
                                        renderedSurfaceProof
                                )
                            )
                            physicallyCommittedRenderUptimeNanoseconds =
                                self.uptimeNanoseconds()
                            self.physicallyRenderedSession = self.session
                        } else {
                            self.session.receivePhysicalDisplayEvent(
                                .showRejected(
                                    operationID: displayOperationID,
                                    displayID: displayID
                                )
                            )
                            self.physicallyRenderedSession = nil
                        }
                        didResolvePhysicalDisplayOperation = true
                    case .displayRenderRejected(let displayID, _, _, _):
                        self.physicallyRenderedSession = nil
                        self.session.receivePhysicalDisplayEvent(
                            .showRejected(
                                operationID: displayOperationID,
                                displayID: displayID
                            )
                        )
                        didResolvePhysicalDisplayOperation = true
                    case .displayPlacementChanged(let displayID, _, _, _):
                        self.physicallyRenderedSession = nil
                        self.session.receivePhysicalDisplayEvent(
                            .showRejected(
                                operationID: displayOperationID,
                                displayID: displayID
                            )
                        )
                        didResolvePhysicalDisplayOperation = true
                    default:
                        break
                    }
                    return authorizes
                }
            )
            // `renderIsCurrent` may materialize an expiry while the renderer's
            // atomic display transaction is open. Hand recovery to the runtime
            // before feedback can clear the anchor that discovered it.
            publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
            if !didResolvePhysicalDisplayOperation {
                if renderOutcome == .unchanged,
                   suggestionHandoff.currentDisplayPlan == displayPlan,
                   let renderedSurfaceProof =
                       suggestionHandoff.currentSurfaceProof {
                    session.receivePhysicalDisplayEvent(.showCommitted(
                        operationID: displayOperationID,
                        displayPlan: displayPlan,
                        renderedSurfaceProof: renderedSurfaceProof
                    ))
                } else {
                    session.receivePhysicalDisplayEvent(.showDeferred(
                        operationID: displayOperationID,
                        displayID: displayPlan.displayID
                    ))
                }
            }
            #if DEBUG
            assertPhysicalDisplayLedgerMatchesHandoff()
            #endif
            if placementRefitDepth >= 1,
               case .resolved(.displayPlacementChanged) = renderOutcome,
               case .show(let replacementPlan) =
                    resolvedRenderFeedback?.display {
                // One immediate replacement is enough to absorb a normal
                // geometry race. If the host moves again during that
                // replacement proof, keep the candidate but suspend display
                // until a later surface update instead of recursively reading
                // and clearing against unbounded geometry jitter.
                resolvedRenderFeedback = session.handle(
                    .displayRenderRejected(
                        displayID: replacementPlan.displayID,
                        surfaceID: replacementPlan.surfaceID,
                        revisionId: replacementPlan.revisionId,
                        reason: .renderProof(
                            .placementChangedRequiresRefit
                        )
                    )
                )
            }
            #if DEBUG
            let diagnosticResolvedRenderFeedbackFields: [String: String]
            if let resolvedRenderFeedback {
                let decisions = session.lifecycleDiagnosticDecisions(
                    merging: resolvedRenderFeedback.decisions
                )
                diagnosticResolvedRenderFeedbackFields =
                    RuntimePipelineDiagnostics.sessionDecisionFields(decisions)
                        .merging(
                            RuntimePipelineDiagnostics.displayDecisionFields(decisions: decisions)
                        ) { current, _ in current }
            } else {
                diagnosticResolvedRenderFeedbackFields = [:]
            }
            #endif
            let renderInteraction: SuggestionInteraction?
            switch renderOutcome {
            case .resolved(let interaction):
                renderInteraction = interaction
            case .unchanged:
                renderInteraction = nil
                record(
                    "runtimePipeline.autocomplete.displayApplyNoInteraction",
                    traceId: traceId,
                    fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                        displayPlan: displayPlan,
                        surface: surface,
                        renderPreflight: nil
                    ).merging([
                        "reason": "handoffUnchanged",
                        "terminalApplyOutcome": RuntimePipelineDiagnostics.bool(true),
                    ]) { existing, _ in existing }
                )
            case .deferredForAcceptance:
                renderInteraction = nil
                record(
                    "runtimePipeline.autocomplete.displayDeferredForAcceptance",
                    traceId: traceId,
                    fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                        displayPlan: displayPlan,
                        surface: surface,
                        renderPreflight: nil
                    )
                )
            }
            let shouldApplyRefitReplacement: Bool
            if case .displayPlacementChanged = renderInteraction,
               case .show = resolvedRenderFeedback?.display {
                shouldApplyRefitReplacement = true
            } else {
                shouldApplyRefitReplacement = false
            }
            if let resolvedRenderFeedback,
               !shouldApplyRefitReplacement {
                commitRenderFeedbackSynchronously(
                    resolvedRenderFeedback,
                    applyTabCapture: false
                )
                // The gate installed the exact token inside the physical
                // visibility transaction. Notify secondary consumers only
                // after that lock opens so buffered-repeat acceptance wakes
                // without publishing the token a second, non-atomic time.
                notifyTabCaptureObservers(resolvedRenderFeedback.tabCapture)
            }
            #if DEBUG
            let renderStatus = renderInteraction.map {
                RuntimePipelineDiagnostics.interactionDescription($0)
            } ?? "noInteraction"
            renderSpan.end(
                status: renderStatus,
                fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                    displayPlan: displayPlan,
                    surface: surface,
                    renderPreflight: nil
                ).merging([
                    "renderStatus": renderStatus,
                ]) { existing, _ in existing }
            )
            #endif
            if let interaction = renderInteraction {
                guard let feedbackUpdate = resolvedRenderFeedback else {
                    record(
                        "runtimePipeline.autocomplete.displayFeedbackMissing",
                        traceId: traceId,
                        fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                            displayPlan: displayPlan,
                            surface: surface,
                            renderPreflight: nil
                        )
                    )
                    let displayPlanToClear = suggestionHandoff.currentDisplayPlan
                    let clearSettlement = await settlePhysicalDisplayClear(
                        surfaceID: displayPlan.surfaceID
                    )
                    if clearSettlement.removedCommittedDisplay {
                        #if DEBUG
                        record(
                            "runtimePipeline.autocomplete.displayCleared",
                            traceId: traceId,
                            fields: [
                                "clearCommitted": "true",
                                "clearSurfaceID": displayPlan.surfaceID,
                                "lifecycle.surfaceID": displayPlanToClear?.surfaceID ??
                                    displayPlan.surfaceID,
                                "lifecycle.displayID": displayPlanToClear.map {
                                    String($0.displayID)
                                } ?? String(displayPlan.displayID),
                                "lifecycle.outcome": "cleared",
                                "lifecycle.terminalReason":
                                    "displayFeedbackMissingRecovery",
                            ].merging(diagnosticDisplayDecisionFields) {
                                current, _ in current
                            }
                        )
                        #endif
                    }
                    return
                }
                let wasCancelledAfterRender = respectCurrentTaskCancellation && Task.isCancelled
                if wasCancelledAfterRender {
                    cancelModelRequestOwnedByCancelledUpdate(
                        update,
                        reason: "taskCancelledAfterRender"
                    )
                }
                #if DEBUG
                let newlyOfferedAcceptanceUnitCount =
                    feedbackUpdate.newlyOfferedAcceptanceUnitCount
                #endif
                if case .displayRendered(
                    let displayID,
                    let surfaceID,
                    let revisionId,
                    _,
                    _
                ) = interaction {
                    if !hadPhysicallyRenderedDisplayBeforeRender {
                        autocompleteTelemetry.recordSuggestionShown()
                    }
                    let triggerToVisibleMilliseconds: Double?
                    if !hadPhysicallyRenderedDisplayBeforeRender,
                       let displaySuggestionOpportunity,
                       let physicallyCommittedRenderUptimeNanoseconds {
                        let inputUptime = displaySuggestionOpportunity
                            .physicalInputTimestampUptimeNanoseconds
                        if physicallyCommittedRenderUptimeNanoseconds >= inputUptime {
                            triggerToVisibleMilliseconds = Double(
                                physicallyCommittedRenderUptimeNanoseconds - inputUptime
                            ) / 1_000_000
                        } else {
                            triggerToVisibleMilliseconds = nil
                        }
                    } else {
                        triggerToVisibleMilliseconds = nil
                    }
                    #if DEBUG
                    record(
                        "runtimePipeline.autocomplete.displayRendered",
                        traceId: traceId,
                        fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                            displayPlan: displayPlan,
                            surface: surface,
                            renderPreflight: nil
                        ).merging([
                            "renderedDisplayID": String(displayID),
                            "renderedSurfaceID": surfaceID,
                            "renderedRevisionId": String(revisionId),
                            "displayRendered": RuntimePipelineDiagnostics.bool(true),
                            "revealKind": diagnosticRevealKind,
                            "revealCause": diagnosticRevealCause,
                            "triggerToVisibleMs":
                                triggerToVisibleMilliseconds.map(
                                    { String($0) }
                                ) ?? "nil",
                            "triggerToVisibleRecorded":
                                RuntimePipelineDiagnostics.bool(
                                    triggerToVisibleMilliseconds != nil
                                ),
                            "newlyOfferedAcceptanceUnitCount": String(
                                newlyOfferedAcceptanceUnitCount
                            ),
                            "lifecycle.surfaceID": surfaceID,
                            "lifecycle.displayID": String(displayID),
                            "lifecycle.outcome": "rendered",
                        ]) { existing, _ in existing }
                            .merging(diagnosticDisplayDecisionFields) { existing, _ in existing }
                            .merging(diagnosticResolvedRenderFeedbackFields) { existing, _ in existing }
                    )
                    #endif
                } else if case .displayRenderRejected(let displayID, let surfaceID, let revisionId, let reason) = interaction {
                    #if DEBUG
                    record(
                        "runtimePipeline.autocomplete.displayRenderRejected",
                        traceId: traceId,
                        fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                            displayPlan: displayPlan,
                            surface: surface,
                            renderPreflight: nil
                        ).merging([
                            "rejectedDisplayID": String(displayID),
                            "rejectedSurfaceID": surfaceID,
                            "rejectedRevisionId": String(revisionId),
                            "reason": reason.rawValue,
                            "disposition":
                                AutocompleteRenderRejectionPolicy
                                    .recovery(for: reason)
                                    .rawValue,
                            "lifecycle.surfaceID": surfaceID,
                            "lifecycle.displayID": String(displayID),
                            "lifecycle.outcome": RuntimePipelineDiagnostics.displayRenderLifecycleOutcome(reason),
                            "lifecycle.terminalReason": reason.rawValue,
                        ]) { existing, _ in existing }
                            .merging(diagnosticDisplayDecisionFields) { existing, _ in existing }
                            .merging(diagnosticResolvedRenderFeedbackFields) { existing, _ in existing }
                    )
                    #endif
                } else if case .displayPlacementChanged(
                    let displayID,
                    let surfaceID,
                    let revisionId,
                    let currentSurfaceProof
                ) = interaction {
                    #if DEBUG
                    record(
                        "runtimePipeline.autocomplete.displayPlacementChanged",
                        traceId: traceId,
                        fields: RuntimePipelineDiagnostics.displaySurfaceHandoffFields(
                            displayPlan: displayPlan,
                            surface: currentSurfaceProof,
                            renderPreflight: nil
                        ).merging([
                            "replacedDisplayID": String(displayID),
                            "surfaceID": surfaceID,
                            "priorRevisionId": String(revisionId),
                            "currentRevisionId": String(
                                currentSurfaceProof.revisionId
                            ),
                            "usedExistingHostRead": RuntimePipelineDiagnostics.bool(
                                true
                            ),
                            "lifecycle.surfaceID": surfaceID,
                            "lifecycle.displayID": String(displayID),
                            "lifecycle.outcome": "refitRequired",
                        ]) { existing, _ in existing }
                            .merging(diagnosticDisplayDecisionFields) { existing, _ in existing }
                            .merging(diagnosticResolvedRenderFeedbackFields) { existing, _ in existing }
                    )
                    #endif
                }
                guard !wasCancelledAfterRender else { return }
                if shouldApplyRefitReplacement {
                    await apply(
                        feedbackUpdate,
                        respectCurrentTaskCancellation:
                            respectCurrentTaskCancellation,
                        traceId: traceId,
                        reusingApplyEpoch: currentApplyEpoch,
                        placementRefitDepth: placementRefitDepth + 1,
                        resolvingDeferredPhysicalDisplaySettlement:
                            resolvingDeferredPhysicalDisplaySettlement
                    )
                    guard currentApplyEpoch == applyEpoch else { return }
                }
            }
            guard currentApplyEpoch == applyEpoch else { return }
        }

        guard !respectCurrentTaskCancellation || !Task.isCancelled else {
            cancelModelRequestOwnedByCancelledUpdate(
                update,
                reason: "taskCancelledBeforeDeferredScheduling"
            )
            return
        }
        guard currentApplyEpoch == applyEpoch else { return }
        if !didApplyModelScheduling {
            await applyModelScheduling(update, traceId: traceId)
            guard currentApplyEpoch == applyEpoch else { return }
        }

        if resolvingDeferredPhysicalDisplaySettlement {
            await completeDeferredPhysicalDisplaySettlement(
                applyEpoch: currentApplyEpoch
            )
            return
        }

        // Renderer feedback is a child of the display apply that produced it.
        // It may schedule/clear immediately, but only the root publishes the
        // read scope once all child feedback has merged into the transaction.
        guard ownsApplyTransaction else { return }
        commitRootApplyReadScope(applyTransactionRequiredReadScope)
    }

    private func retainDeferredPhysicalDisplaySettlement(
        update: AutocompleteSessionUpdate,
        applyEpoch: UInt64,
        didApplyModelScheduling: Bool,
        ownsRootApplyTransaction: Bool,
        traceId: String?
    ) {
        let blockedModelSchedulingUpdate =
            didApplyModelScheduling ? nil : update
        if let current = deferredPhysicalDisplaySettlement,
           current.applyEpoch == applyEpoch {
            deferredPhysicalDisplaySettlement =
                DeferredPhysicalDisplaySettlement(
                    applyEpoch: applyEpoch,
                    blockedModelSchedulingUpdate:
                        current.blockedModelSchedulingUpdate ??
                        blockedModelSchedulingUpdate,
                    tabCapture: current.tabCapture,
                    clearSurfaceID: current.clearSurfaceID ??
                        update.clearSurfaceID,
                    requiredReadScope:
                        current.requiredReadScope == .fullContext ||
                            update.requiredReadScope == .fullContext
                            ? .fullContext
                            : .surfaceOnly,
                    ownsRootApplyTransaction:
                        current.ownsRootApplyTransaction ||
                        ownsRootApplyTransaction,
                    traceId: current.traceId ?? traceId
                )
            return
        }
        deferredPhysicalDisplaySettlement =
            DeferredPhysicalDisplaySettlement(
                applyEpoch: applyEpoch,
                blockedModelSchedulingUpdate:
                    blockedModelSchedulingUpdate,
                tabCapture: update.tabCapture,
                clearSurfaceID: update.clearSurfaceID ??
                    session.physicalDisplayLedgerSnapshot
                        .committedDisplayPlan?.surfaceID,
                requiredReadScope: applyTransactionRequiredReadScope,
                ownsRootApplyTransaction: ownsRootApplyTransaction,
                traceId: traceId
            )
    }

    private func completeDeferredPhysicalDisplaySettlement(
        applyEpoch expectedApplyEpoch: UInt64
    ) async {
        guard let settlement = deferredPhysicalDisplaySettlement,
              settlement.applyEpoch == expectedApplyEpoch else {
            return
        }
        // Consume before any awaited scheduling so this tail cannot be applied
        // twice if model work immediately feeds another session transaction.
        deferredPhysicalDisplaySettlement = nil
        resumeAcceptanceStartStateWaiters()
        applyTabCapture(settlement.tabCapture)
        if let blockedModelSchedulingUpdate =
                settlement.blockedModelSchedulingUpdate {
            await applyModelScheduling(
                blockedModelSchedulingUpdate,
                traceId: settlement.traceId
            )
            guard expectedApplyEpoch == applyEpoch else { return }
        }
        guard settlement.ownsRootApplyTransaction else { return }
        commitRootApplyReadScope(settlement.requiredReadScope)
    }

    private func commitRootApplyReadScope(
        _ requiredReadScope: AutocompleteReadScope
    ) {
        if acceptedSurfaceProof == nil {
            preferredReadScopeStorage = .fullContext
        } else {
            preferredReadScopeStorage = requiredReadScope
        }
        if preferredReadScope == .fullContext {
            fullContextReadRequestGeneration &+= 1
            if fullContextReadRequestGeneration == 0 {
                fullContextReadRequestGeneration = 1
            }
        }
    }

    private func commitRenderFeedbackSynchronously(
        _ update: AutocompleteSessionUpdate,
        applyTabCapture shouldApplyTabCapture: Bool = true
    ) {
        if shouldApplyTabCapture {
            applyTabCapture(update.tabCapture)
        }
        mergeApplyTransactionReadScope(update.requiredReadScope)
        switch update.modelSchedulingPolicy {
        case .preserveActiveRequest:
            break
        case .cancelActiveRequest:
            cancelActiveModelRequest(
                cachePolicy: update.cancellationCachePolicy,
                reason: "renderFeedbackRequestedCancellation"
            )
        case .replaceActiveRequest:
            if update.modelRequest == nil {
                cancelActiveModelRequest(
                    cachePolicy: update.cancellationCachePolicy,
                    reason: "renderFeedbackRequestedReplacementWithoutRequest"
                )
            }
        }

        switch update.display {
        case .unchanged:
            if let surfaceProof = update.surfaceProof {
                acceptedSurfaceProof = surfaceProof
                invalidateWritingProjectionAnchorIfNeeded(for: surfaceProof)
            }

        case .clear:
            if let surfaceProof = update.surfaceProof {
                acceptedSurfaceProof = surfaceProof
                invalidateWritingProjectionAnchorIfNeeded(for: surfaceProof)
            } else if !isSoftSameSurfaceClear(update) {
                acceptedSurfaceProof = nil
                writingProjectionAnchor = nil
            }

        case .show:
            // Renderer feedback is terminal for the attempted display and
            // cannot recursively issue another display synchronously.
            acceptedSurfaceProof = nil
            writingProjectionAnchor = nil
        }

        if acceptedSurfaceProof == nil || update.requiredReadScope == .fullContext {
            preferredReadScopeStorage = .fullContext
            fullContextReadRequestGeneration &+= 1
            if fullContextReadRequestGeneration == 0 {
                fullContextReadRequestGeneration = 1
            }
        }
    }

    private func renderFeedbackAuthorizesPhysicalOutcome(
        _ interaction: SuggestionInteraction,
        feedbackUpdate: AutocompleteSessionUpdate,
        expectedDisplayPlan: SuggestionDisplayPlan
    ) -> Bool {
        switch interaction {
        case .displayRendered(
            _,
            _,
            _,
            let renderedDisplayPlan,
            _
        ):
            return renderedDisplayPlan == expectedDisplayPlan &&
                feedbackUpdate.display == .unchanged &&
                feedbackUpdate.tabCapture ==
                    .available(expectedDisplayPlan.nextAcceptanceCapture)
        case .displayRenderRejected:
            return true
        case .displayPlacementChanged(
            let displayID,
            let surfaceID,
            let revisionId,
            let currentSurfaceProof
        ):
            guard displayID == expectedDisplayPlan.displayID,
                  surfaceID == expectedDisplayPlan.surfaceID,
                  revisionId == expectedDisplayPlan.revisionId,
                  currentSurfaceProof.surfaceID == surfaceID,
                  SuggestionTextBytes.equals(
                      currentSurfaceProof.draft,
                      expectedDisplayPlan.expectedDraft
                  ),
                  currentSurfaceProof.canInject,
                  currentSurfaceProof.placement != nil,
                  feedbackUpdate.surfaceProof == currentSurfaceProof else {
                return false
            }
            switch feedbackUpdate.display {
            case .clear:
                return feedbackUpdate.tabCapture == .unavailable
            case .show(let replacementPlan):
                return replacementPlan.surfaceID == surfaceID &&
                    SuggestionTextBytes.equals(
                        replacementPlan.expectedDraft,
                        currentSurfaceProof.draft
                    ) &&
                    replacementPlan.revisionId ==
                        currentSurfaceProof.revisionId &&
                    replacementPlan.displayID != displayID
            case .unchanged:
                return false
            }
        case .acceptedRenderedPrefix,
             .surfaceTextChanged,
             .dismiss,
             .keystroke:
            return false
        }
    }

    #if DEBUG
    private func recordAutocompleteDecisionEvents(
        _ decisions: [AutocompleteSessionDecision],
        traceId: String?
    ) {
        for decision in decisions {
            let eventName: String
            switch decision.name {
            case "display.visiblePrefixExtended":
                eventName = "runtimePipeline.autocomplete.visiblePrefixExtended"
            case "acceptance.verification":
                eventName =
                    "runtimePipeline.autocomplete.acceptanceVerification"
            default:
                continue
            }
            record(eventName, traceId: traceId, fields: decision.fields)
        }
    }
    #endif

    private func beginApplyEpoch() -> UInt64 {
        assert(
            deferredPhysicalDisplaySettlement == nil,
            "A root apply bypassed the deferred physical-display settlement barrier"
        )
        applyEpoch &+= 1
        if applyEpoch == 0 {
            applyEpoch = 1
        }
        return applyEpoch
    }

    private func mergeApplyTransactionReadScope(_ requiredReadScope: AutocompleteReadScope) {
        if requiredReadScope == .fullContext {
            applyTransactionRequiredReadScope = .fullContext
        }
    }

    private func cancelModelRequestOwnedByCancelledUpdate(
        _ update: AutocompleteSessionUpdate,
        reason: String
    ) {
        guard let requestID = update.modelRequest?.id else { return }
        let sessionOwnershipCleared = session.cancelInFlightModelRequest(
            matching: requestID
        )
        let runtimeOwnershipCleared = cancelRuntimeModelRequest(
            matching: requestID,
            cachePolicy: update.cancellationCachePolicy
        )
        record(
            "runtimePipeline.autocomplete.cancelledUpdateOwnershipReleased",
            fields: [
                "reason": reason,
                "requestID": String(requestID),
                "sessionOwnershipCleared": RuntimePipelineDiagnostics.bool(sessionOwnershipCleared),
                "runtimeOwnershipCleared": RuntimePipelineDiagnostics.bool(runtimeOwnershipCleared),
            ]
        )
    }

    private func shouldApplyModelSchedulingBeforeDisplay(_ update: AutocompleteSessionUpdate) -> Bool {
        switch update.modelSchedulingPolicy {
        case .cancelActiveRequest:
            return !mustCommitPhysicalClearBeforeModelScheduling(update)

        case .replaceActiveRequest:
            return !mustCommitPhysicalClearBeforeModelScheduling(update)

        case .preserveActiveRequest:
            guard update.modelRequest != nil else { return false }
            switch update.display {
            case .show, .clear:
                return true
            case .unchanged:
                return false
            }
        }
    }

    /// A visible suggestion and its model request form one acceptance contract.
    /// Do not cancel or replace that request until the corresponding physical
    /// clear commits: captured Tab may still win the final handoff race.
    private func mustCommitPhysicalClearBeforeModelScheduling(
        _ update: AutocompleteSessionUpdate
    ) -> Bool {
        guard suggestionHandoff.currentDisplayPlan != nil else { return false }
        if case .clear = update.display {
            return true
        }
        return false
    }

    private func applyModelScheduling(
        _ update: AutocompleteSessionUpdate,
        traceId: String? = nil
    ) async {
        switch update.modelSchedulingPolicy {
        case .preserveActiveRequest:
            if let modelRequest = update.modelRequest {
                await schedule(modelRequest, traceId: traceId)
            }

        case .cancelActiveRequest:
            cancelActiveModelRequest(cachePolicy: update.cancellationCachePolicy, reason: "sessionRequestedCancel")

        case .replaceActiveRequest:
            if let modelRequest = update.modelRequest {
                await replaceActiveModelRequest(
                    with: modelRequest,
                    cachePolicy: update.cancellationCachePolicy,
                    reason: "sessionRequestedReplacement",
                    traceId: traceId
                )
            } else {
                cancelActiveModelRequest(cachePolicy: update.cancellationCachePolicy, reason: "sessionRequestedReplacementWithoutRequest")
            }
        }
    }

    private func applyTabCapture(_ tabCapture: AutocompleteTabCaptureUpdate) {
        switch tabCapture {
        case .unchanged:
            break
        case .available,
             .settleExactPhysicalAcceptance,
             .swallowUntilNextState,
             .prepareReplacementAndSwallowUntilNextState,
             .revokeAndSwallowUntilNextState,
             .unavailable:
            tabCaptureStateApplier?(tabCapture)
            notifyTabCaptureObservers(tabCapture)
        }
    }

    /// Host proof may make the exact offer already on screen dispatchable
    /// before a fresher placement requires a replacement render. Publish that
    /// readiness first; the incoming display still installs its own immutable
    /// capture only inside the atomic physical visibility commit.
    private func applyExactPhysicalAcceptanceSettlement(
        _ settlement: AutocompleteExactPhysicalAcceptanceSettlement,
        traceId: String?
    ) -> Bool {
        guard case .ready(let acceptanceCapture) = settlement else {
            return false
        }
        let didSettle =
            exactPhysicalAcceptanceSettlementApplier?(acceptanceCapture) ??
            false
        notifyTabCaptureObservers(
            .settleExactPhysicalAcceptance(acceptanceCapture)
        )
        record(
            "runtimePipeline.autocomplete.exactPhysicalAcceptanceSettlementApplied",
            traceId: traceId,
            fields: [
                "displayID": String(acceptanceCapture.token.displayID),
                "surfaceID": acceptanceCapture.token.surfaceID,
                "revisionId": String(
                    acceptanceCapture.token.revisionId
                ),
                "nextAcceptedUnitCount": String(
                    acceptanceCapture.token.nextAcceptedUnitCount
                ),
                "dispatchReadiness": "ready",
                "proofRequirement": "acceptedDraftLiveProof",
                "settlementOutcome": didSettle
                    ? "settledExactCapture"
                    : "ignoredNoExactCapture",
            ]
        )
        return didSettle
    }

    private func notifyTabCaptureObservers(
        _ tabCapture: AutocompleteTabCaptureUpdate
    ) {
        guard tabCapture != .unchanged else { return }
        for observer in tabCaptureUpdateObservers {
            observer(tabCapture)
        }
    }

    private func cancelActiveModelRequest(cachePolicy: AutocompleteCancellationCachePolicy, reason: String) {
        guard activeModelRequestID != nil || queuedModelRequest != nil else {
            return
        }
        let requestIDToCancel = activeModelRequestID
        let taskToCancel = modelTask
        let activeRequestID = activeModelRequestID.map(String.init) ?? "nil"
        let queuedRequestID = queuedModelRequest.map { String($0.request.id) } ?? "nil"
        if requestIDToCancel != nil {
            activeModelCancellationRequested = true
            activeModelProgressMailbox?.finish()
            modelExecutor.cancelExecution(requestID: requestIDToCancel, cachePolicy: cachePolicy)
            taskToCancel?.cancel()
        }
        queuedModelRequest = nil
        activeModelCompletionAlias = nil
        if modelTask == nil {
            activeModelRequestID = nil
            activeModelRequest = nil
            activeModelCancellationRequested = false
            activeModelTraceId = nil
        }
        record(
            "runtimePipeline.autocomplete.modelRequestCancelled",
            fields: [
                "reason": reason,
                "cachePolicy": cachePolicy.rawValue,
                "activeRequestID": activeRequestID,
                "queuedRequestID": queuedRequestID,
                "activeCancellationRequested": RuntimePipelineDiagnostics.bool(activeModelCancellationRequested),
            ]
        )
    }

    @discardableResult
    private func cancelRuntimeModelRequest(
        matching requestID: UInt64,
        cachePolicy: AutocompleteCancellationCachePolicy
    ) -> Bool {
        var releasedOwnership = false

        if queuedModelRequest?.request.id == requestID {
            queuedModelRequest = nil
            releasedOwnership = true
        }

        let completionAliasOwnsRequest = activeModelCompletionAlias?.request.id == requestID
        let activeExecutionOwnsRequest = activeModelRequestID == requestID
        let activeExecutionWasAdoptedByNewerAlias = activeExecutionOwnsRequest &&
            activeModelCompletionAlias != nil
        guard completionAliasOwnsRequest ||
                (activeExecutionOwnsRequest && !activeExecutionWasAdoptedByNewerAlias) else {
            return releasedOwnership
        }

        let requestIDToCancel = activeModelRequestID
        activeModelCompletionAlias = nil
        activeModelCancellationRequested = true
        modelExecutor.cancelExecution(
            requestID: requestIDToCancel,
            cachePolicy: cachePolicy
        )
        modelTask?.cancel()
        releasedOwnership = true

        if modelTask == nil {
            activeModelRequestID = nil
            activeModelRequest = nil
            activeModelCancellationRequested = false
            activeModelTraceId = nil
        }
        return releasedOwnership
    }

    private func hardCancelActiveModelRequest(cachePolicy: AutocompleteCancellationCachePolicy, reason: String) {
        guard modelTask != nil || activeModelRequestID != nil || queuedModelRequest != nil else {
            return
        }
        let requestIDToCancel = activeModelRequestID
        let taskToCancel = modelTask
        let activeRequestID = activeModelRequestID.map(String.init) ?? "nil"
        let queuedRequestID = queuedModelRequest.map { String($0.request.id) } ?? "nil"
        modelExecutor.cancelExecution(requestID: requestIDToCancel, cachePolicy: cachePolicy)
        taskToCancel?.cancel()
        activeModelProgressMailbox?.finish()
        activeModelProgressMailbox = nil
        activeModelProgressMailboxRequestID = nil
        activeModelRequestID = nil
        activeModelRequest = nil
        activeModelCompletionAlias = nil
        activeModelCancellationRequested = false
        activeModelTraceId = nil
        queuedModelRequest = nil
        record(
            "runtimePipeline.autocomplete.modelRequestHardCancelled",
            fields: [
                "reason": reason,
                "cachePolicy": cachePolicy.rawValue,
                "activeRequestID": activeRequestID,
                "queuedRequestID": queuedRequestID,
            ]
        )
    }

    private func replaceActiveModelRequest(
        with request: AutocompleteModelRequest,
        cachePolicy: AutocompleteCancellationCachePolicy,
        reason: String,
        traceId: String? = nil
    ) async {
        guard modelTask != nil || activeModelRequestID != nil || queuedModelRequest != nil else {
            await schedule(request, traceId: traceId)
            return
        }
        let activeRequestID = activeModelRequestID.map(String.init) ?? "nil"
        let queuedRequestID = queuedModelRequest.map { String($0.request.id) } ?? "nil"
        let shouldSignalActiveRequest = activeModelRequestID != nil
        let requestIDToCancel = activeModelRequestID
        let taskToCancel = modelTask
        let tracedRequest = tracedModelRequest(request, traceId: traceId)
        if coalesceEquivalentActiveModelRequest(
            with: tracedRequest,
            reason: reason,
            queuedRequestID: queuedRequestID
        ) {
            return
        }
        activeModelCompletionAlias = nil
        queuedModelRequest = tracedRequest
        if shouldSignalActiveRequest {
            activeModelCancellationRequested = true
            modelExecutor.cancelExecution(requestID: requestIDToCancel, cachePolicy: cachePolicy)
            taskToCancel?.cancel()
        }
        if modelTask == nil {
            activeModelRequestID = nil
            activeModelRequest = nil
            activeModelCancellationRequested = false
            activeModelTraceId = nil
            await startQueuedModelRequestIfIdle()
        }
        record(
            "runtimePipeline.autocomplete.modelRequestReplacementQueued",
            traceId: tracedRequest.traceId,
            fields: modelRequestFields(tracedRequest)
                .merging([
                    "reason": reason,
                    "cachePolicy": cachePolicy.rawValue,
                    "activeRequestID": activeRequestID,
                    "queuedRequestID": queuedRequestID,
                ]) { request, _ in request }
        )
    }

    private func schedule(
        _ request: AutocompleteModelRequest,
        traceId: String? = nil
    ) async {
        guard modelTask == nil else {
            let tracedRequest = tracedModelRequest(request, traceId: traceId)
            if coalesceEquivalentActiveModelRequest(
                with: tracedRequest,
                reason: "scheduleWhileActive",
                queuedRequestID: queuedModelRequest.map { String($0.request.id) } ?? "nil"
            ) {
                return
            }
            record(
                "runtimePipeline.autocomplete.modelRequestQueued",
                traceId: tracedRequest.traceId,
                fields: modelRequestFields(tracedRequest)
            )
            activeModelCompletionAlias = nil
            queuedModelRequest = tracedRequest
            return
        }
        start(tracedModelRequest(request, traceId: traceId))
    }

    private func start(_ request: AutocompleteModelRequest) {
        start(tracedModelRequest(request))
    }

    private func start(_ tracedRequest: TracedModelRequest) {
        let request = tracedRequest.request
        let requestTraceId = tracedRequest.traceId
        activeModelRequestID = request.id
        activeModelRequest = tracedRequest
        activeModelCompletionAlias = nil
        activeModelCancellationRequested = false
        activeModelTraceId = requestTraceId
        let progressiveExecutor = modelExecutor as? any AutocompleteProgressiveModelExecuting
        let progressMailbox = progressiveExecutor.map { _ in
            AutocompleteProvenModelPrefixMailbox()
        }
        activeModelProgressMailbox = progressMailbox
        activeModelProgressMailboxRequestID = progressMailbox == nil ? nil : request.id
        refreshActiveModelProgressInterest()
        record(
            "runtimePipeline.autocomplete.modelRequestStarted",
            traceId: requestTraceId,
            fields: modelRequestFields(tracedRequest)
        )
        let modelExecutionOutcomeObserver = modelExecutionOutcomeObserver
        modelTask = Task { [weak self, modelExecutor] in
            guard !Task.isCancelled else {
                await self?.complete(
                    tracedRequest: tracedRequest,
                    outcome: .cancelled
                )
                return
            }
            if await self?.startQueuedRequestBeforeExecuting(request) == true {
                progressMailbox?.finish()
                return
            }
            let outcome: AutocompleteModelExecutionOutcome
            if let progressiveExecutor, let progressMailbox {
                let progressConsumerTask = Task { @MainActor [weak self] in
                    for await progress in progressMailbox.stream {
                        guard !Task.isCancelled else { break }
                        await self?.receiveModelProgress(
                            progress,
                            tracedRequest: tracedRequest
                        )
                    }
                }
                outcome = await progressiveExecutor.execute(
                    request,
                    traceId: requestTraceId,
                    onProvenPrefix: { progress in
                        progressMailbox.offer(progress)
                    }
                )
                progressMailbox.finish()
                await progressConsumerTask.value
            } else {
                outcome = await modelExecutor.execute(request, traceId: requestTraceId)
            }
            modelExecutionOutcomeObserver?(outcome)
            await self?.complete(
                tracedRequest: tracedRequest,
                outcome: Task.isCancelled ? .cancelled : outcome
            )
        }
    }

    private func receiveModelProgress(
        _ progress: AutocompleteProvenModelPrefix,
        tracedRequest: TracedModelRequest
    ) async {
        let request = tracedRequest.request
        guard activeModelRequestID == request.id,
              !activeModelCancellationRequested else {
            return
        }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard activeModelRequestID == request.id,
              !activeModelCancellationRequested else {
            return
        }

        let deliveredTracedRequest =
            activeModelCompletionAlias ?? activeModelRequest ?? tracedRequest
        let deliveredRequest = deliveredTracedRequest.request
        guard writingProjectionLeaseAllowsAcceptance(
            surfaceID: deliveredRequest.surfaceID
        ) else {
            publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
            record(
                "runtimePipeline.autocomplete.modelProgressIgnored",
                traceId: deliveredTracedRequest.traceId,
                fields: RuntimePipelineDiagnostics.modelRequestFields(
                    deliveredRequest
                ).merging([
                    "reason": "writingProjectionLeaseExpired",
                    "executingRequestID": String(request.id),
                    "deliveredRequestID": String(deliveredRequest.id),
                ]) { request, _ in request }
            )
            return
        }
        let deliveredProgress = AutocompleteProvenModelPrefix(
            requestID: deliveredRequest.id,
            generatedPrefix: progress.generatedPrefix,
            sampledTokenCount: progress.sampledTokenCount,
            facts: progress.facts
        )
        let update = session.receive(deliveredProgress)
        refreshActiveModelProgressInterest()
        guard update != .unchanged else { return }
        record(
            "runtimePipeline.autocomplete.modelProgressSessionUpdated",
            traceId: deliveredTracedRequest.traceId,
            fields: sessionUpdateFields(update).merging([
                "requestID": String(request.id),
                "deliveredRequestID": String(deliveredRequest.id),
                "generatedPrefixLength": String(progress.generatedPrefix.count),
                "sampledTokenCount": String(progress.sampledTokenCount),
                "progressKind": "provenPrefix",
            ]) { update, _ in update }
        )
        await apply(
            update,
            respectCurrentTaskCancellation: false,
            traceId: deliveredTracedRequest.traceId
        )
    }

    private func complete(
        tracedRequest: TracedModelRequest,
        outcome: AutocompleteModelExecutionOutcome
    ) async {
        let request = tracedRequest.request
        let requestTraceId = tracedRequest.traceId
        guard activeModelRequestID == request.id else {
            let shouldReleaseCancelledTask = activeModelRequestID == nil
            record(
                "runtimePipeline.autocomplete.modelRequestIgnored",
                fields: RuntimePipelineDiagnostics.modelRequestFields(request)
                    .merging([
                        "outcome": RuntimePipelineDiagnostics.modelOutcomeDescription(outcome),
                        "reason": "notActiveRequest",
                        "releasedCancelledTask": RuntimePipelineDiagnostics.bool(shouldReleaseCancelledTask),
                    ]) { request, _ in request }
            )
            if shouldReleaseCancelledTask {
                modelTask = nil
                activeModelRequest = nil
                activeModelCompletionAlias = nil
                activeModelCancellationRequested = false
                activeModelTraceId = nil
                await startQueuedModelRequestIfIdle()
            }
            return
        }
        let sessionMutationTicket = await beginSessionMutationProcessing()
        defer { finishSessionMutationProcessing(sessionMutationTicket) }
        guard activeModelRequestID == request.id else {
            let shouldReleaseCancelledTask = activeModelRequestID == nil
            record(
                "runtimePipeline.autocomplete.modelRequestIgnored",
                fields: RuntimePipelineDiagnostics.modelRequestFields(request)
                    .merging([
                        "outcome": RuntimePipelineDiagnostics.modelOutcomeDescription(outcome),
                        "reason": "supersededWhileWaitingForSessionMutation",
                        "releasedCancelledTask": RuntimePipelineDiagnostics.bool(
                            shouldReleaseCancelledTask
                        ),
                    ]) { request, _ in request }
            )
            if shouldReleaseCancelledTask {
                modelTask = nil
                activeModelRequest = nil
                activeModelCompletionAlias = nil
                activeModelCancellationRequested = false
                activeModelTraceId = nil
                await startQueuedModelRequestIfIdle()
            }
            return
        }
        let deliveredRequest = deliveredModelRequest(for: tracedRequest)
        let deliveredTraceId = deliveredRequest.traceId ?? requestTraceId
        let cancellationWasRequestedWhileWaiting = activeModelCancellationRequested ||
            Task.isCancelled
        let writingProjectionLeaseWasCurrent =
            writingProjectionLeaseAllowsAcceptance(
                surfaceID: deliveredRequest.request.surfaceID
            )
        if !writingProjectionLeaseWasCurrent {
            publishRetainedWritingProjectionLeaseRevalidationIfNeeded()
        }
        let deliveredOutcome: AutocompleteModelExecutionOutcome =
            cancellationWasRequestedWhileWaiting ||
                !writingProjectionLeaseWasCurrent
                ? .cancelled
                : outcome
        activeModelRequestID = nil
        activeModelRequest = nil
        activeModelCompletionAlias = nil
        activeModelCancellationRequested = false
        activeModelTraceId = nil
        if activeModelProgressMailboxRequestID == request.id {
            activeModelProgressMailbox?.finish()
            activeModelProgressMailbox = nil
            activeModelProgressMailboxRequestID = nil
        }
        modelTask = nil
        record(
            "runtimePipeline.autocomplete.modelRequestCompleted",
            traceId: deliveredTraceId,
            fields: RuntimePipelineDiagnostics.modelRequestFields(request)
                .merging([
                    "outcome": RuntimePipelineDiagnostics.modelOutcomeDescription(deliveredOutcome),
                    "executorOutcome": RuntimePipelineDiagnostics.modelOutcomeDescription(outcome),
                    "cancelledWhileWaitingForSessionMutation": RuntimePipelineDiagnostics.bool(
                        cancellationWasRequestedWhileWaiting
                    ),
                    "writingProjectionLeaseCurrent":
                        RuntimePipelineDiagnostics.bool(
                            writingProjectionLeaseWasCurrent
                        ),
                    "deliveredRequestID": String(deliveredRequest.request.id),
                    "deliveredTraceId": deliveredRequest.traceId ?? "nil",
                    "coalescedDelivery": RuntimePipelineDiagnostics.bool(deliveredRequest.request.id != request.id),
                ]) { request, _ in request }
        )
        let update: AutocompleteSessionUpdate
        switch deliveredOutcome {
        case .chunk(let chunk):
            let deliveredChunk = AutocompleteModelChunk(
                requestID: deliveredRequest.request.id,
                text: chunk.text,
                facts: chunk.facts
            )
            update = session.receive(deliveredChunk)

        case .failed, .cancelled:
            update = session.fail(deliveredRequest.request)
        }
        record(
            "runtimePipeline.autocomplete.modelResultSessionUpdated",
            traceId: deliveredTraceId,
            fields: sessionUpdateFields(update)
                .merging([
                    "outcome": RuntimePipelineDiagnostics.modelOutcomeDescription(deliveredOutcome),
                    "deliveredRequestID": String(deliveredRequest.request.id),
                ]) { update, _ in update }
        )
        await RuntimePipelineDiagnostics.withCurrentTrace(deliveredTraceId) {
            await apply(
                update,
                respectCurrentTaskCancellation: false,
                traceId: deliveredTraceId
            )
        }
        await startQueuedModelRequestIfIdle()
    }

    private func startQueuedModelRequestIfIdle() async {
        guard modelTask == nil, let queuedModelRequest else {
            return
        }
        self.queuedModelRequest = nil
        record(
            "runtimePipeline.autocomplete.modelQueuedRequestStarting",
            traceId: queuedModelRequest.traceId,
            fields: modelRequestFields(queuedModelRequest)
        )
        start(queuedModelRequest)
    }

    private func refreshActiveModelProgressInterest() {
        guard let activeModelProgressMailbox,
              let activeModelProgressMailboxRequestID else {
            return
        }
        let deliveredRequestID = activeModelCompletionAlias?.request.id ??
            activeModelProgressMailboxRequestID
        activeModelProgressMailbox.setInterested(
            session.shouldObserveModelProgress(requestID: deliveredRequestID)
        )
    }

    private func startQueuedRequestBeforeExecuting(_ activeRequest: AutocompleteModelRequest) async -> Bool {
        guard activeModelRequestID == activeRequest.id, let queuedModelRequest else {
            return false
        }
        if modelRequestsAreEquivalent(activeRequest, queuedModelRequest.request) {
            guard !activeModelCancellationRequested else {
                activeModelRequestID = nil
                activeModelRequest = nil
                activeModelCompletionAlias = nil
                activeModelCancellationRequested = false
                activeModelTraceId = nil
                modelTask = nil
                self.queuedModelRequest = nil
                record(
                    "runtimePipeline.autocomplete.modelCancelledActiveRequestSuperseded",
                    traceId: queuedModelRequest.traceId,
                    fields: modelRequestFields(queuedModelRequest)
                        .merging([
                            "activeRequestID": String(activeRequest.id),
                            "reason": "cancelledActiveEquivalentQueuedBeforeExecution",
                        ]) { request, _ in request }
                )
                start(queuedModelRequest)
                return true
            }
            activeModelCompletionAlias = queuedModelRequest
            refreshActiveModelProgressInterest()
            self.queuedModelRequest = nil
            record(
                "runtimePipeline.autocomplete.modelRequestCoalesced",
                traceId: queuedModelRequest.traceId,
                fields: modelRequestFields(queuedModelRequest)
                    .merging([
                        "reason": "queuedRequestEquivalentToActiveBeforeExecution",
                        "activeRequestID": String(activeRequest.id),
                    ]) { request, _ in request }
            )
            return false
        }

        activeModelRequestID = nil
        activeModelRequest = nil
        activeModelCompletionAlias = nil
        activeModelCancellationRequested = false
        activeModelTraceId = nil
        modelTask = nil
        self.queuedModelRequest = nil
        record(
            "runtimePipeline.autocomplete.modelActiveRequestSuperseded",
            traceId: queuedModelRequest.traceId,
            fields: modelRequestFields(queuedModelRequest)
        )
        start(queuedModelRequest)
        return true
    }

    private func coalesceEquivalentActiveModelRequest(
        with tracedRequest: TracedModelRequest,
        reason: String,
        queuedRequestID: String
    ) -> Bool {
        guard let activeModelRequest,
              !activeModelCancellationRequested,
              modelRequestsAreEquivalent(activeModelRequest.request, tracedRequest.request) else {
            return false
        }
        let previousAliasRequestID = activeModelCompletionAlias.map { String($0.request.id) } ?? "nil"
        activeModelCompletionAlias = tracedRequest
        refreshActiveModelProgressInterest()
        queuedModelRequest = nil
        record(
            "runtimePipeline.autocomplete.modelRequestCoalesced",
            traceId: tracedRequest.traceId,
            fields: modelRequestFields(tracedRequest)
                .merging([
                    "reason": reason,
                    "coalescedWith": "activeRequest",
                    "activeRequestID": String(activeModelRequest.request.id),
                    "activeTraceId": activeModelRequest.traceId ?? "nil",
                    "queuedRequestID": queuedRequestID,
                    "previousAliasRequestID": previousAliasRequestID,
                ]) { request, _ in request }
        )
        return true
    }

    private func deliveredModelRequest(
        for tracedRequest: TracedModelRequest
    ) -> TracedModelRequest {
        let request = tracedRequest.request
        guard let activeModelCompletionAlias,
              modelRequestsAreEquivalent(request, activeModelCompletionAlias.request) else {
            return tracedRequest
        }
        record(
            "runtimePipeline.autocomplete.modelRequestAliasDelivered",
            traceId: activeModelCompletionAlias.traceId,
            fields: modelRequestFields(activeModelCompletionAlias)
                .merging([
                    "activeRequestID": String(request.id),
                    "activeTraceId": activeModelTraceId ?? "nil",
                ]) { request, _ in request }
        )
        return activeModelCompletionAlias
    }

    private func modelRequestsAreEquivalent(
        _ lhs: AutocompleteModelRequest,
        _ rhs: AutocompleteModelRequest
    ) -> Bool {
        lhs.surfaceID == rhs.surfaceID &&
            SuggestionTextBytes.equals(lhs.prompt, rhs.prompt) &&
            SuggestionTextBytes.equals(
                lhs.requiredPromptSuffix,
                rhs.requiredPromptSuffix
            ) &&
            SuggestionTextBytes.equals(
                lhs.capacityFallbackPrompt,
                rhs.capacityFallbackPrompt
            ) &&
            lhs.generationPolicy == rhs.generationPolicy
    }

    private func tracedModelRequest(
        _ request: AutocompleteModelRequest,
        traceId: String? = nil
    ) -> TracedModelRequest {
        TracedModelRequest(
            request: request,
            traceId: traceId ?? RuntimePipelineDiagnostics.currentTraceId
        )
    }

    private func modelRequestFields(_ tracedRequest: TracedModelRequest) -> [String: String] {
        var fields = RuntimePipelineDiagnostics.modelRequestFields(tracedRequest.request)
        fields["requestTraceId"] = tracedRequest.traceId ?? "nil"
        return fields
    }

    private func record(
        _ name: String,
        traceId: String? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard RuntimePipelineDiagnostics.isEnabled else { return }
        RuntimePipelineDiagnostics.record(
            name,
            appBundleId: diagnosticAppBundleId,
            traceId: traceId,
            fields: fields()
        )
        #else
        _ = name
        _ = traceId
        #endif
    }

    private var diagnosticAppBundleId: String? {
        defaultDiagnosticAppBundleId ?? diagnosticAppBundleIdOverride
    }

    private func sessionUpdateFields(_ update: AutocompleteSessionUpdate) -> [String: String] {
        let diagnosticDecisions = session.lifecycleDiagnosticDecisions(
            merging: update.decisions
        )
        var fields: [String: String] = [
            "display": RuntimePipelineDiagnostics.displayUpdateDescription(update.display),
            "hasModelRequest": RuntimePipelineDiagnostics.bool(update.modelRequest != nil),
            "modelSchedulingPolicy": RuntimePipelineDiagnostics.modelSchedulingPolicyDescription(update.modelSchedulingPolicy),
            "cancellationCachePolicy": update.cancellationCachePolicy.rawValue,
            "hasSurfaceProof": RuntimePipelineDiagnostics.bool(update.surfaceProof != nil),
            "requiredReadScope": update.requiredReadScope.rawValue,
            "tabCapture": RuntimePipelineDiagnostics.tabCaptureDescription(update.tabCapture),
            "exactPhysicalAcceptanceSettlement":
                RuntimePipelineDiagnostics.exactPhysicalAcceptanceSettlementDescription(
                    update.exactPhysicalAcceptanceSettlement
                ),
            "routingOutcome": update.routingOutcome.rawValue,
            "newlyOfferedAcceptanceUnitCount": String(
                update.newlyOfferedAcceptanceUnitCount
            ),
        ]
        fields.merge(RuntimePipelineDiagnostics.sessionDecisionFields(diagnosticDecisions)) { existing, _ in existing }
        if case .clear = update.display {
            fields["clearSurfaceID"] = update.clearSurfaceID ?? "nil"
        }
        if let modelRequest = update.modelRequest {
            fields.merge(
                RuntimePipelineDiagnostics.prefixed(
                    RuntimePipelineDiagnostics.modelRequestFields(modelRequest),
                    prefix: "model"
                )
            ) { existing, _ in existing }
        }
        if let surfaceProof = update.surfaceProof {
            fields.merge(
                RuntimePipelineDiagnostics.prefixed(
                    RuntimePipelineDiagnostics.surfaceFields(surfaceProof),
                    prefix: "surface"
                )
            ) { existing, _ in existing }
        }
        if case .show(let displayPlan) = update.display {
            fields["displayCandidate"] = RuntimePipelineDiagnostics.bool(true)
            fields.merge(
                RuntimePipelineDiagnostics.prefixed(
                    RuntimePipelineDiagnostics.displayPlanFields(displayPlan),
                    prefix: "display"
                )
            ) { existing, _ in existing }
        }
        if let renderedPlan = suggestionHandoff.currentDisplayPlan {
            fields["lifecycle.surfaceID"] = renderedPlan.surfaceID
            fields["lifecycle.displayID"] = String(renderedPlan.displayID)
        }
        return fields
    }
}
