import CoreGraphics
import Foundation
import SpellTypeInferenceContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAutocompleteContracts

public struct AutocompleteSession: Sendable {
    let configuration: AutocompleteSessionConfiguration
    let textMeasurer: any AutocompleteTextMeasuring
    #if DEBUG
    var state: State {
        didSet {
            captureLifecycleTerminalTransition(from: oldValue, to: state)
        }
    }
    #else
    var state: State
    #endif
    var nextRequestID: UInt64
    var nextDisplayID: UInt64
    var nextSessionGeneratedOpportunityID: UInt64
    var nextPhysicalDisplayOperationID: UInt64
    var nextFullContextRecoveryObligationID: UInt64
    public private(set) var fullContextRecoveryObligation:
        AutocompleteFullContextRecoveryObligation?
    var suggestionOpportunity: SuggestionOpportunity?
    var physicalDisplayLedger: AutocompletePhysicalDisplayLedger
    var surfaceRefreshCoordinator: AutocompleteSurfaceRefreshCoordinator
    #if DEBUG
    struct AcceptanceVerificationRecord: Equatable, Sendable {
        let opportunityID: AutocompleteOpportunityID
        let surfaceID: String
        let displayID: UInt64
        let revisionId: UInt64
        let acceptedUnitCount: Int
        let acceptedTextLength: Int
        var confirmedTextLength: Int
        var reversedTextLength: Int
    }

    var pendingLifecycleTerminalTransitions: [LifecycleTerminalTransition]
    var pendingAcceptanceVerificationRecords:
        [AcceptanceVerificationRecord]
    var pendingAcceptanceVerificationDecisions:
        [AutocompleteSessionDecision]
    #endif
    static let retiredDisplayPlanLimit = 4
    static let inlineAvailabilityPolicyName = "minimalInline"

    public init(
        textMeasurer: any AutocompleteTextMeasuring,
        configuration: AutocompleteSessionConfiguration = AutocompleteSessionConfiguration()
    ) {
        self.configuration = configuration
        self.textMeasurer = textMeasurer
        self.state = .idle
        self.nextRequestID = 1
        self.nextDisplayID = 1
        self.nextSessionGeneratedOpportunityID = 1
        self.nextPhysicalDisplayOperationID = 1
        self.nextFullContextRecoveryObligationID = 1
        self.fullContextRecoveryObligation = nil
        self.suggestionOpportunity = nil
        self.physicalDisplayLedger = AutocompletePhysicalDisplayLedger()
        #if DEBUG
        self.pendingLifecycleTerminalTransitions = []
        self.pendingAcceptanceVerificationRecords = []
        self.pendingAcceptanceVerificationDecisions = []
        #endif
        let settlementPolicy = configuration.surfaceSettlementPolicy
        self.surfaceRefreshCoordinator = AutocompleteSurfaceRefreshCoordinator(
            textMutationLaggingReadRetryLimit:
                settlementPolicy.textMutationLaggingReadRetryLimit,
            missingTextMutationReadRecoveryRetryLimit:
                settlementPolicy.missingTextMutationReadRecoveryRetryLimit,
            placementLaggingReadRetryLimit:
                settlementPolicy.placementReadinessRetryLimit,
            geometryStabilityRetryLimit:
                settlementPolicy.geometryStabilityRetryLimit,
            postResolutionStaleReadRetryLimit:
                settlementPolicy.postResolutionStaleReadRetryLimit
        )
    }

    /// Carries the exact physical input cause through later asynchronous
    /// surface reads, inference, fitting, and display settlement.
    public mutating func noteSuggestionOpportunity(
        _ opportunity: SuggestionOpportunity
    ) {
        suggestionOpportunity = opportunity
    }

    /// The opportunity currently governing a display produced by this
    /// session. Runtime captures this synchronously with the display update so
    /// later actor reentrancy cannot change the measured cause.
    public var currentSuggestionOpportunity: SuggestionOpportunity? {
        suggestionOpportunity
    }

    /// Whether retained surrounding context currently owns inference or a
    /// candidate that could become stale while the host changes independently.
    /// An idle projection anchor may expire quietly and revalidate on the next
    /// real writing event instead of polling the host in the background.
    public var hasContextSensitiveWork: Bool {
        switch state {
        case .idle:
            return false
        case .waitingInitial, .hiddenInitial, .active:
            return true
        }
    }

    /// Reuses the outstanding token while one surface is awaiting the same
    /// authoritative context recovery. A fulfilled or cancelled obligation is
    /// never reused, even when a later recovery concerns the same surface.
    @discardableResult
    public mutating func requireFullContextRecovery(
        surfaceID: String
    ) -> AutocompleteFullContextRecoveryObligation {
        if let fullContextRecoveryObligation,
           fullContextRecoveryObligation.surfaceID == surfaceID {
            return fullContextRecoveryObligation
        }
        let obligation = AutocompleteFullContextRecoveryObligation(
            id: nextFullContextRecoveryObligationID,
            surfaceID: surfaceID
        )
        nextFullContextRecoveryObligationID &+= 1
        if nextFullContextRecoveryObligationID == 0 {
            nextFullContextRecoveryObligationID = 1
        }
        fullContextRecoveryObligation = obligation
        return obligation
    }

    /// A complete writing contract is authoritative proof for its surface.
    public mutating func fulfillFullContextRecovery(surfaceID: String) {
        guard fullContextRecoveryObligation?.surfaceID == surfaceID else {
            return
        }
        fullContextRecoveryObligation = nil
    }

    /// Focus, surface, and unsupported semantic boundaries invalidate the
    /// obligation instead of allowing Runtime to recover obsolete context.
    public mutating func cancelFullContextRecovery() {
        fullContextRecoveryObligation = nil
    }

    /// Makes an isolated acceptance worker from a still-rendered contract.
    /// The current semantic session is never overwritten merely because a
    /// physical clear did not commit. Identifier high-water marks come from the
    /// semantic session so a later committed acceptance cannot reuse IDs that
    /// an intervening semantic update already published.
    public func physicalAcceptanceSession(
        preservingIdentifierHighWaterMarksFrom semanticSession: AutocompleteSession
    ) -> AutocompleteSession? {
        guard hasVisibleRenderedDisplay else { return nil }
        var acceptanceSession = self
        acceptanceSession.nextRequestID = max(
            acceptanceSession.nextRequestID,
            semanticSession.nextRequestID
        )
        acceptanceSession.nextDisplayID = max(
            acceptanceSession.nextDisplayID,
            semanticSession.nextDisplayID
        )
        acceptanceSession.nextSessionGeneratedOpportunityID = max(
            acceptanceSession.nextSessionGeneratedOpportunityID,
            semanticSession.nextSessionGeneratedOpportunityID
        )
        acceptanceSession.nextPhysicalDisplayOperationID = max(
            acceptanceSession.nextPhysicalDisplayOperationID,
            semanticSession.nextPhysicalDisplayOperationID
        )
        acceptanceSession.nextFullContextRecoveryObligationID = max(
            acceptanceSession.nextFullContextRecoveryObligationID,
            semanticSession.nextFullContextRecoveryObligationID
        )
        acceptanceSession.fullContextRecoveryObligation =
            semanticSession.fullContextRecoveryObligation
        acceptanceSession.physicalDisplayLedger =
            semanticSession.physicalDisplayLedger
        #if DEBUG
        acceptanceSession.pendingAcceptanceVerificationRecords =
            semanticSession.pendingAcceptanceVerificationRecords
        acceptanceSession.pendingAcceptanceVerificationDecisions =
            semanticSession.pendingAcceptanceVerificationDecisions
        #endif
        return acceptanceSession
    }

    /// Commits the result of an exact, live-proofed physical-shadow acceptance.
    /// This is a forward transition backed by a successful host injection, not
    /// recovery from a failed clear.
    public mutating func adoptCommittedPhysicalAcceptanceState(
        from committedSession: AutocompleteSession
    ) {
        let requestIDHighWaterMark = nextRequestID
        let displayIDHighWaterMark = nextDisplayID
        let opportunityIDHighWaterMark = nextSessionGeneratedOpportunityID
        let displayOperationIDHighWaterMark =
            nextPhysicalDisplayOperationID
        let currentPhysicalDisplayLedger = physicalDisplayLedger
        self = committedSession
        nextRequestID = max(nextRequestID, requestIDHighWaterMark)
        nextDisplayID = max(nextDisplayID, displayIDHighWaterMark)
        nextSessionGeneratedOpportunityID = max(
            nextSessionGeneratedOpportunityID,
            opportunityIDHighWaterMark
        )
        nextPhysicalDisplayOperationID = max(
            nextPhysicalDisplayOperationID,
            displayOperationIDHighWaterMark
        )
        physicalDisplayLedger = currentPhysicalDisplayLedger
    }

    public mutating func update(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState
    ) -> AutocompleteSessionUpdate {
        if let invalidUpdate = invalidWritingSurfaceUpdate(writing: writing, surface: surface) {
            return invalidUpdate
        }
        guard !isEmptyUserDraft(surface.draft) else {
            return updateEmptyDraft(
                writing: writing,
                surface: surface
            )
        }
        guard let placement = surface.placement,
              surface.canInject else {
            return updateNonDisplayReadyDraft(
                writing: writing,
                surface: surface
            )
        }

        switch state {
        case .idle:
            return startInitialRequest(
                writing: writing,
                surface: surface,
                placement: placement,
                cancellationCachePolicy: .invalidateCache
            )

        case .waitingInitial(var waiting):
            guard waiting.surfaceID == surface.surfaceID else {
                return startInitialRequest(
                    writing: writing,
                    surface: surface,
                    placement: placement,
                    cancellationCachePolicy: .invalidateCache,
                    clearSurfaceID: waiting.surfaceID
                )
            }
            guard surface.revisionId >= waiting.revisionId else {
                return .unchanged
            }
            guard writingExtendsRequest(
                writing,
                requestPromptPrefix: waiting.requestPromptPrefix,
                requestPromptUserDraft: waiting.requestPromptUserDraft,
                requestPromptContextFrameID:
                    waiting.requestPromptContextFrameID,
                requestSurroundingContextObservationRevision:
                    waiting
                        .requestSurroundingContextObservationRevision,
                requestPromptCapacityFallback:
                    waiting.promptCapacityFallback,
                generationPolicy: waiting.generationPolicy
            ) else {
                return startInitialRequest(
                    writing: writing,
                    surface: surface,
                    placement: placement,
                    cancellationCachePolicy: .preserveCache
                )
            }
            let typedAhead =
                AutocompleteUTF8Text.droppingPrefix(
                    waiting.requestPromptUserDraft,
                    from: writing.promptUserDraft
                ) ?? ""
            if shouldImmediatelyReanchorSilentInitialRequest(waiting: waiting, typedAhead: typedAhead) {
                let cachePolicy = AutocompleteCancellationCachePolicy.preserveCache
                let reanchorFields = silentInitialTypedAheadReanchorFields(
                    waiting: waiting,
                    typedAhead: typedAhead,
                    latestPrompt: writing.prompt,
                    latestPromptUserDraft: writing.promptUserDraft,
                    placement: placement,
                    canInject: surface.canInject,
                    cachePolicy: cachePolicy
                )
                return startInitialRequest(
                    writing: writing,
                    surface: surface,
                    placement: placement,
                    cancellationCachePolicy: cachePolicy,
                    clearSurfaceID: waiting.surfaceID,
                    reason: "typedAheadStartedDuringSilentInitialRequest",
                    extraFields: reanchorFields,
                    decisions: [
                        decision(
                            "model.initialRequestReanchored",
                            fields: reanchorFields.merging([
                                "reason": "typedAheadStartedDuringSilentInitialRequest",
                            ]) { current, _ in current }
                        ),
                    ]
                )
            }
            let generationPolicy = generationPolicy(for: writing)
            waiting.revisionId = surface.revisionId
            waiting.draft = surface.draft
            waiting.prompt = writing.prompt
            waiting.promptUserDraft = writing.promptUserDraft
            waiting.generationPolicy = generationPolicy
            waiting.placement = placement
            waiting.surfaceProof = surface
            waiting.displaySuspendedUntilSurfaceProof = false
            let promptChanged = !AutocompleteUTF8Text.equals(
                writing.promptUserDraft,
                waiting.requestPromptUserDraft
            )
            let decisions = promptChanged ? [
                decision(
                    "model.initialRequestPreserved",
                    fields: [
                        "reason": "latestPromptUserDraftExtendsActiveRequestPromptUserDraft",
                        "requestPrompt": waiting.request.prompt,
                        "requestPromptUserDraft": waiting.requestPromptUserDraft,
                        "latestPrompt": writing.prompt,
                        "latestPromptUserDraft": writing.promptUserDraft,
                        "promptContextFrameID": writing.promptContextFrameID ?? "nil",
                    ]
                ),
            ] : []
            if let promoted = promoteRetainedInitialPrefixIfReady(
                waiting,
                decisions: decisions
            ) {
                return promoted
            }
            state = .waitingInitial(waiting)
            return AutocompleteSessionUpdate(
                display: .unchanged,
                surfaceProof: surface,
                requiredReadScope: .surfaceOnly,
                decisions: decisions
            )

        case .hiddenInitial(let hidden):
            return promoteOrRestartHiddenInitial(
                hidden,
                writing: writing,
                surface: surface,
                placement: placement
            )

        case .active(var active):
            let hadPendingAcceptedTextBeforeProof = !active.pendingAcceptedText.isEmpty
            let proofReconciliation = reconcileActiveSurfaceProof(
                writing: writing,
                surface: surface,
                active: &active,
                displayReadiness: .renderable(placement)
            )
            switch proofReconciliation {
            case .differentSurface(let clearSurfaceID):
                return startInitialRequest(
                    writing: writing,
                    surface: surface,
                    placement: placement,
                    cancellationCachePolicy: .invalidateCache,
                    clearSurfaceID: clearSurfaceID
                )

            case .staleRevision:
                return .unchanged

            case .proofFailed:
                return startInitialRequest(
                    writing: writing,
                    surface: surface,
                    placement: placement,
                    cancellationCachePolicy: .preserveCache,
                    decisions: [
                        decision(
                            "surface.activeDropped",
                            fields: [
                                "reason": "fullContextProofFailed",
                                "reconciliationOutcome": "proofFailed",
                                "lifecycleOutcome": "proofFailure",
                            ].merging(
                                authorizationDiagnosticFields(active: active)
                            ) { current, _ in current }
                        ),
                    ]
                )

            case .writingMismatch:
                return startInitialRequest(
                    writing: writing,
                    surface: surface,
                    placement: placement,
                    cancellationCachePolicy: .preserveCache,
                    decisions: [
                        decision(
                            "surface.activeDropped",
                            fields: [
                                "reason": "fullContextWritingMismatch",
                                "reconciliationOutcome": "writingMismatch",
                                "lifecycleOutcome": "contradiction",
                            ].merging(
                                authorizationDiagnosticFields(active: active)
                            ) { current, _ in current }
                        ),
                    ]
                )

            case .waitingForFullProof:
                state = .active(active)
                return AutocompleteSessionUpdate(
                    display: .unchanged,
                    surfaceProof: active.surfaceProof,
                    requiredReadScope: .surfaceOnly,
                    decisions: [
                        decision(
                            "surface.waitingForAcceptedDraftProof",
                            fields: ["reason": "liveProofHasNotCaughtProjectedDraft"]
                        ),
                    ]
                )

            case .proven(let reconciliation):
                let previousDisplayEvaluation = activeDisplayEvaluation(
                    from: reconciliation.displayComparisonBaseline
                )
                let currentDisplayEvaluation = activeDisplayEvaluation(from: active)
                let suggestionChanged = previousDisplayEvaluation.visibleKey != currentDisplayEvaluation.visibleKey
                let exactPhysicalAcceptanceSettlement =
                    exactPhysicalAcceptanceSettlement(
                        hadPendingAcceptedTextBeforeProof:
                            hadPendingAcceptedTextBeforeProof,
                        proofKind:
                            reconciliation.resolvedSurfaceProof.proofKind,
                        active: active
                    )
                if canPreserveRenderedDisplayOnSurfaceRefresh(
                    active,
                    wasDisplaySuspended: reconciliation.wasDisplaySuspended,
                    placementChanged: reconciliation.placementChanged,
                    suggestionChanged: suggestionChanged
                ) {
                    state = .active(active)
                    return AutocompleteSessionUpdate(
                        display: .unchanged,
                        surfaceProof: reconciliation.resolvedSurfaceProof,
                        requiredReadScope: .surfaceOnly,
                        tabCapture: active.inFlightAcceptance == nil
                            ? acceptanceCaptureContract(for: active)
                                .map(AutocompleteTabCaptureUpdate.available) ?? .unavailable
                            : .swallowUntilNextState,
                        exactPhysicalAcceptanceSettlement:
                            exactPhysicalAcceptanceSettlement,
                        decisions: reconciliation.writingMatchDecisions + [
                            decision(
                                "surface.recheckedActive",
                                fields: [
                                    "reason": "surfaceOnlyRefresh",
                                    "revisionChanged": bool(reconciliation.revisionChanged),
                                    "placementChanged": bool(false),
                                    "suggestionChanged": bool(false),
                                ]
                            ),
                        ]
                    )
                }

                if reconciliation.wasDisplaySuspended ||
                    reconciliation.placementChanged ||
                    suggestionChanged ||
                    reconciliation.revisionChanged {
                    active.displayID = makeDisplayID()
                }
                return finish(
                    active,
                    fittedOutcome: currentDisplayEvaluation.fittedOutcome,
                    preserveTabCaptureDuringTopUpGap: hadPendingAcceptedTextBeforeProof,
                    exactPhysicalAcceptanceSettlement:
                        exactPhysicalAcceptanceSettlement,
                    decisions: reconciliation.writingMatchDecisions
                )
            }
        }
    }

    public mutating func update(
        writing: WritingAutocompleteContract,
        surface: SuggestionSurfaceState,
        interaction: SuggestionInteraction?
    ) -> AutocompleteSessionUpdate {
        if let invalidUpdate = invalidWritingSurfaceUpdate(writing: writing, surface: surface) {
            return invalidUpdate
        }
        guard let interaction else {
            return update(writing: writing, surface: surface)
        }

        switch interaction {
        case .surfaceTextChanged(let before, let after):
            let previousState = state
            let previousNextRequestID = nextRequestID
            let previousNextDisplayID = nextDisplayID
            let previousNextSessionGeneratedOpportunityID =
                nextSessionGeneratedOpportunityID
            #if DEBUG
            let previousLifecycleTerminalTransitions =
                pendingLifecycleTerminalTransitions
            let previousAcceptanceVerificationRecords =
                pendingAcceptanceVerificationRecords
            let previousAcceptanceVerificationDecisions =
                pendingAcceptanceVerificationDecisions
            #endif
            let interactionUpdate = handleSurfaceTextChangeInteraction(
                before: before,
                after: after,
                surfaceProof: surface
            )
            guard interactionUpdate.wasHandled else {
                state = previousState
                nextRequestID = previousNextRequestID
                nextDisplayID = previousNextDisplayID
                nextSessionGeneratedOpportunityID =
                    previousNextSessionGeneratedOpportunityID
                #if DEBUG
                pendingLifecycleTerminalTransitions =
                    previousLifecycleTerminalTransitions
                pendingAcceptanceVerificationRecords =
                    previousAcceptanceVerificationRecords
                pendingAcceptanceVerificationDecisions =
                    previousAcceptanceVerificationDecisions
                #endif
                return update(writing: writing, surface: surface)
            }
            guard currentStateMatches(writing: writing, surface: surface) else {
                state = previousState
                nextRequestID = previousNextRequestID
                nextDisplayID = previousNextDisplayID
                nextSessionGeneratedOpportunityID =
                    previousNextSessionGeneratedOpportunityID
                #if DEBUG
                pendingLifecycleTerminalTransitions =
                    previousLifecycleTerminalTransitions
                pendingAcceptanceVerificationRecords =
                    previousAcceptanceVerificationRecords
                pendingAcceptanceVerificationDecisions =
                    previousAcceptanceVerificationDecisions
                #endif
                return update(writing: writing, surface: surface)
            }
            return interactionUpdate.update

        case .displayRendered,
             .displayRenderRejected,
             .displayPlacementChanged,
             .acceptedRenderedPrefix,
             .dismiss,
             .keystroke:
            return handle(interaction, surfaceProof: surface)
        }
    }

    public mutating func reset(
        clearSurfaceID: String? = nil,
        reason: String = "resetRequested"
    ) -> AutocompleteSessionUpdate {
        suggestionOpportunity = nil
        let cachePolicy = cancellationCachePolicyForClear(surfaceID: clearSurfaceID)
        let candidateFields: [String: String]
        if case .active(let active) = state {
            candidateFields = authorizationDiagnosticFields(active: active)
        } else {
            candidateFields = [:]
        }
        surfaceRefreshCoordinator.clear()
        cancelFullContextRecovery()
        return terminateCurrentCandidate(
            .staleOrSuperseded,
            with: AutocompleteSessionUpdate(
            display: .clear,
            modelSchedulingPolicy: .cancelActiveRequest,
            cancellationCachePolicy: cachePolicy,
            clearSurfaceID: clearSurfaceID,
            requiredReadScope: .fullContext,
            decisions: [
                decision(
                    "session.reset",
                    fields: [
                        "reason": reason,
                        "clearSurfaceID": clearSurfaceID ?? "nil",
                        "cachePolicy": cachePolicy.rawValue,
                        "lifecycleOutcome": "reset",
                    ].merging(candidateFields) { current, _ in current }
                ),
            ]
            )
        )
    }

    func generationPolicy(
        for writing: WritingAutocompleteContract
    ) -> AutocompleteGenerationPolicy {
        configuration.defaultGenerationPolicy
    }

    mutating func makeDisplayID() -> UInt64 {
        let displayID = nextDisplayID
        nextDisplayID += 1
        return displayID
    }

    mutating func makeOpportunityID() -> AutocompleteOpportunityID {
        if let suggestionOpportunity {
            return .physical(suggestionOpportunity.id)
        }
        let opportunityID = nextSessionGeneratedOpportunityID
        nextSessionGeneratedOpportunityID &+= 1
        if nextSessionGeneratedOpportunityID == 0 {
            nextSessionGeneratedOpportunityID = 1
        }
        return .sessionGenerated(opportunityID)
    }

    public var physicalDisplayLedgerSnapshot:
        AutocompletePhysicalDisplayLedgerSnapshot {
        physicalDisplayLedger.snapshot
    }

    public mutating func beginPhysicalDisplayShow(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        opportunity: SuggestionOpportunity?
    ) -> AutocompleteDisplayOperationID {
        let operationID = makePhysicalDisplayOperationID()
        let opportunityID: AutocompleteOpportunityID
        if let opportunity {
            opportunityID = .physical(opportunity.id)
        } else if case .active(let active) = state,
           active.displayID == displayPlan.displayID {
            opportunityID = active.opportunityID
        } else {
            opportunityID = makeOpportunityID()
        }
        physicalDisplayLedger.beginShow(
            operationID: operationID,
            opportunityID: opportunityID,
            displayPlan: displayPlan,
            surfaceProof: surfaceProof
        )
        return operationID
    }

    public mutating func beginPhysicalDisplayClear(
        surfaceID: String?
    ) -> AutocompleteDisplayOperationID {
        let operationID = makePhysicalDisplayOperationID()
        physicalDisplayLedger.beginClear(
            operationID: operationID,
            surfaceID: surfaceID
        )
        return operationID
    }

    public mutating func receivePhysicalDisplayEvent(
        _ event: AutocompletePhysicalDisplayEvent
    ) {
        physicalDisplayLedger.receive(event)
    }

    public mutating func bootstrapCommittedPhysicalDisplay(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState
    ) {
        let opportunityID: AutocompleteOpportunityID
        if case .active(let active) = state,
           active.displayID == displayPlan.displayID {
            opportunityID = active.opportunityID
        } else {
            opportunityID = makeOpportunityID()
        }
        physicalDisplayLedger.bootstrapCommittedDisplay(
            opportunityID: opportunityID,
            displayPlan: displayPlan,
            surfaceProof: surfaceProof
        )
    }

    private mutating func makePhysicalDisplayOperationID()
        -> AutocompleteDisplayOperationID {
        let operationID = AutocompleteDisplayOperationID(
            rawValue: nextPhysicalDisplayOperationID
        )
        nextPhysicalDisplayOperationID &+= 1
        if nextPhysicalDisplayOperationID == 0 {
            nextPhysicalDisplayOperationID = 1
        }
        return operationID
    }

}
