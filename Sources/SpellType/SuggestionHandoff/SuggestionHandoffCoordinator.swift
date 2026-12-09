@MainActor
public final class SuggestionHandoffCoordinator {
    private let renderer: any SuggestionSurfaceRendering
    private let injector: any SuggestionSurfaceInjecting
    private let shouldDeferReplacementRender: @MainActor () -> Bool
    private let physicalDisplayClaimProvider: SuggestionPhysicalDisplayClaimProvider
    private let physicalDisplayCommitter: SuggestionPhysicalDisplayCommitter
    private var visibleDisplayPlan: SuggestionDisplayPlan?
    private var visibleSurfaceProof: SuggestionSurfaceState?
    private var pendingInjection: PendingAuthorizedInjection?
    private var renderGeneration: UInt64 = 0
    private var inFlightRenderCount = 0
    private var nextRendererOperationID: UInt64 = 0
    private var pendingRendererOperationIDs: [UInt64] = []
    private var renderSurfaceByOperationID: [UInt64: String] = [:]
    private var supersededRenderOperationIDs = Set<UInt64>()
    private var injectionInFlight = false
    private var nextAcceptanceReservationID: UInt64 = 0
    private var acceptanceReservation: SuggestionAcceptanceReservation?
    private var nextStateWaiterID: UInt64 = 0
    private var stateWaiters: [UInt64: StateWaiter] = [:]

    private struct PendingAuthorizedInjection: Equatable {
        let injection: SuggestionAuthorizedInjection
        let currentSurface: SuggestionSurfaceState
        let renderedSurface: SuggestionSurfaceState
        let generation: UInt64
        let reservation: SuggestionAcceptanceReservation
    }

    private struct ClearRegistration {
        let rendererOperationID: UInt64
        let surfaceID: String?
        let displayPlanToClear: SuggestionDisplayPlan?
    }

    private struct StateWaiter {
        let continuation: CheckedContinuation<Void, Never>
        let currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation?
        var currentnessObservation:
            SuggestionAcceptanceCurrentnessInvalidation.Observation?
    }

    public init(
        renderer: any SuggestionSurfaceRendering,
        injector: any SuggestionSurfaceInjecting,
        shouldDeferReplacementRender: @escaping @MainActor () -> Bool = { false },
        physicalDisplayClaimProvider: @escaping SuggestionPhysicalDisplayClaimProvider = {
            .unrestricted
        },
        physicalDisplayCommitter: @escaping SuggestionPhysicalDisplayCommitter = {
            _, _, mutation in
            .committed(mutation())
        }
    ) {
        self.renderer = renderer
        self.injector = injector
        self.shouldDeferReplacementRender = shouldDeferReplacementRender
        self.physicalDisplayClaimProvider = physicalDisplayClaimProvider
        self.physicalDisplayCommitter = physicalDisplayCommitter
    }

    public convenience init(
        executor: any SuggestionSurfaceRendering & SuggestionSurfaceInjecting,
        shouldDeferReplacementRender: @escaping @MainActor () -> Bool = { false },
        physicalDisplayClaimProvider: @escaping SuggestionPhysicalDisplayClaimProvider = {
            .unrestricted
        },
        physicalDisplayCommitter: @escaping SuggestionPhysicalDisplayCommitter = {
            _, _, mutation in
            .committed(mutation())
        }
    ) {
        self.init(
            renderer: executor,
            injector: executor,
            shouldDeferReplacementRender: shouldDeferReplacementRender,
            physicalDisplayClaimProvider: physicalDisplayClaimProvider,
            physicalDisplayCommitter: physicalDisplayCommitter
        )
    }

    public var currentDisplayPlan: SuggestionDisplayPlan? {
        visibleDisplayPlan
    }

    public var currentSurfaceProof: SuggestionSurfaceState? {
        visibleSurfaceProof
    }

    public func apply(
        _ command: SuggestionDisplayCommand,
        surfaceProof: SuggestionSurfaceState,
        renderIsCurrent: @escaping @MainActor () -> Bool = { true },
        onRenderResolved: @escaping @MainActor (SuggestionInteraction) -> Bool
    ) async -> SuggestionDisplayApplyOutcome {
        switch command {
        case .unchanged:
            return .unchanged

        case .clear:
            await clear(surfaceID: visibleDisplayPlan?.surfaceID ?? surfaceProof.surfaceID)
            return .unchanged

        case .show(let displayPlan):
            return await render(
                displayPlan,
                surfaceProof: surfaceProof,
                renderIsCurrent: renderIsCurrent,
                onRenderResolved: onRenderResolved
            )
        }
    }

    /// Reserves the render-to-injection handoff before waiting for older work.
    /// New shows are deferred until the reservation is injected or cancelled.
    public func reserveAcceptance(
        expectedToken: SuggestionAcceptanceToken,
        currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation? = nil,
        shouldContinue: @escaping () -> Bool = { true }
    ) async -> SuggestionAcceptanceReservation? {
        guard acceptanceReservation == nil,
              pendingInjection == nil,
              !injectionInFlight,
              visibleDisplayMatches(expectedToken),
              currentnessInvalidation?.isInvalidated != true,
              shouldContinue() else {
            return nil
        }
        let entryDisplayPlan = visibleDisplayPlan
        let entrySurfaceProof = visibleSurfaceProof
        nextAcceptanceReservationID &+= 1
        if nextAcceptanceReservationID == 0 {
            nextAcceptanceReservationID = 1
        }
        let reservation = SuggestionAcceptanceReservation(id: nextAcceptanceReservationID)
        acceptanceReservation = reservation
        while inFlightRenderCount > 0 {
            guard !Task.isCancelled,
                  currentnessInvalidation?.isInvalidated != true,
                  shouldContinue() else {
                cancelAcceptanceReservation(reservation)
                return nil
            }
            await waitForStateChange(
                while: {
                    self.acceptanceReservation == reservation &&
                        self.inFlightRenderCount > 0 &&
                        shouldContinue()
                },
                currentnessInvalidation: currentnessInvalidation
            )
            guard acceptanceReservation == reservation else { return nil }
        }
        guard acceptanceReservation == reservation,
              !Task.isCancelled,
              currentnessInvalidation?.isInvalidated != true,
              visibleDisplayPlan == entryDisplayPlan,
              visibleSurfaceProof == entrySurfaceProof,
              visibleDisplayMatches(expectedToken),
              shouldContinue() else {
            cancelAcceptanceReservation(reservation)
            return nil
        }
        return reservation
    }

    public func cancelAcceptanceReservation(
        _ reservation: SuggestionAcceptanceReservation
    ) {
        guard acceptanceReservation == reservation else { return }
        if pendingInjection?.reservation == reservation {
            pendingInjection = nil
        }
        acceptanceReservation = nil
        resumeStateWaiters()
    }

    @discardableResult
    public func clear(surfaceID: String? = nil) async -> Bool {
        await clearOutcome(surfaceID: surfaceID).didClear
    }

    public func clearOutcome(
        surfaceID: String? = nil
    ) async -> SuggestionClearOutcome {
        let rendererOperationID = reserveRendererOperation()
        supersedeEarlierRenderOperations(
            before: rendererOperationID,
            surfaceID: surfaceID
        )
        let visiblePlan = visibleDisplayPlan
        if surfaceID == nil || visiblePlan?.surfaceID == surfaceID {
            renderGeneration &+= 1
            resumeStateWaiters()
        }
        let registration = ClearRegistration(
            rendererOperationID: rendererOperationID,
            surfaceID: surfaceID ?? visiblePlan?.surfaceID,
            displayPlanToClear: visiblePlan
        )
        let cleanup = Task { @MainActor [self] in
            await performClear(registration)
        }
        return await cleanup.value
    }

    private func performClear(
        _ registration: ClearRegistration
    ) async -> SuggestionClearOutcome {
        while pendingRendererOperationIDs.first != registration.rendererOperationID ||
            acceptanceReservation != nil ||
            pendingInjection != nil ||
            injectionInFlight {
            guard !Task.isCancelled else {
                cancelRendererOperation(registration.rendererOperationID)
                return .notCommitted
            }
            await waitForStateChange(while: {
                self.pendingRendererOperationIDs.first !=
                    registration.rendererOperationID ||
                    self.acceptanceReservation != nil ||
                    self.pendingInjection != nil ||
                    self.injectionInFlight
            })
        }
        guard !shouldDeferReplacementRender() else {
            cancelRendererOperation(registration.rendererOperationID)
            return .deferredForPhysicalInput
        }
        inFlightRenderCount += 1
        defer { finishRendererOperation(registration.rendererOperationID) }
        guard !Task.isCancelled else { return .notCommitted }
        let currentDisplayPlan = visibleDisplayPlan
        if let requestedSurfaceID = registration.surfaceID,
           let currentDisplayPlan,
           currentDisplayPlan.surfaceID != requestedSurfaceID {
            return .cleared
        }
        let displayPlanToClear = currentDisplayPlan ?? registration.displayPlanToClear
        let claim = physicalDisplayClaimProvider()
        let didClear = await clearRenderedSuggestion(
            displayPlanToClear,
            surfaceID: registration.surfaceID,
            claim: claim
        )
        if didClear {
            return .cleared
        }
        return shouldDeferReplacementRender()
            ? .deferredForPhysicalInput
            : .notCommitted
    }

    @discardableResult
    public func prepareInjection(
        _ injection: SuggestionAuthorizedInjection,
        currentSurface: SuggestionSurfaceState,
        renderedSurface: SuggestionSurfaceState,
        reservation: SuggestionAcceptanceReservation
    ) -> Bool {
        guard acceptanceReservation == reservation,
              pendingInjection == nil,
              authorizes(injection),
              inFlightRenderCount == 0,
              !injectionInFlight,
              currentSurface.surfaceID == injection.surfaceID,
              currentSurface.revisionId >= injection.revisionId,
              currentSurface.revisionId >= renderedSurface.revisionId,
              visibleDisplayPlan.map({
                  SuggestionTextBytes.equals(
                      currentSurface.draft,
                      $0.expectedDraft
                  )
              }) == true,
              currentSurface.canInject,
              currentSurface.placement != nil,
              renderedSurface.surfaceID == injection.surfaceID,
              renderedSurface == visibleSurfaceProof else {
            return false
        }
        renderGeneration &+= 1
        pendingInjection = PendingAuthorizedInjection(
            injection: injection,
            currentSurface: currentSurface,
            renderedSurface: renderedSurface,
            generation: renderGeneration,
            reservation: reservation
        )
        resumeStateWaiters()
        return true
    }

    @discardableResult
    public func inject(
        _ injection: SuggestionAuthorizedInjection,
        currentSurface: SuggestionSurfaceState,
        renderedSurface: SuggestionSurfaceState,
        reservation: SuggestionAcceptanceReservation,
        postAuthorization: SuggestionInjectionPostAuthorization,
        onInjectionResolved: @MainActor (SuggestionInjectionResult) -> Void,
        shouldContinue: @escaping () -> Bool = { true }
    ) async -> SuggestionInjectionResult {
        guard let pendingInjection,
              pendingInjection.injection == injection,
              pendingInjection.currentSurface == currentSurface,
              pendingInjection.renderedSurface == renderedSurface,
              pendingInjection.reservation == reservation,
              acceptanceReservation == reservation else {
            let result = SuggestionInjectionResult.notAttempted(
                reason: "pendingInjectionMismatch"
            )
            onInjectionResolved(result)
            return result
        }
        self.pendingInjection = nil
        let injectionGeneration = pendingInjection.generation
        let guardedShouldContinue = { [weak self] in
            guard let self,
                  self.renderGeneration == injectionGeneration else {
                return false
            }
            return shouldContinue()
        }
        guard guardedShouldContinue() else {
            cancelAcceptanceReservation(reservation)
            let result = SuggestionInjectionResult.notAttempted(
                reason: "cancelledBeforeInjection"
            )
            onInjectionResolved(result)
            return result
        }
        injectionInFlight = true
        defer {
            injectionInFlight = false
            if acceptanceReservation == reservation {
                acceptanceReservation = nil
            }
            resumeStateWaiters()
        }
        let result = await injector.inject(
            injection,
            surfaceProof: currentSurface,
            renderedSurfaceProof: renderedSurface,
            postAuthorization: postAuthorization,
            shouldContinue: guardedShouldContinue
        )
        // Resolve AutoComplete's acceptance state before releasing the
        // reservation. Callers may queue focus or mutation work while the
        // concrete injector is suspended.
        onInjectionResolved(result)
        return result
    }

    public func renderPreflight(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState
    ) -> SuggestionRenderPreflight {
        guard displayPlan.surfaceID == surfaceProof.surfaceID else {
            return .rejected(reason: .surfaceIDMismatch)
        }
        guard displayPlan.revisionId == surfaceProof.revisionId else {
            return .rejected(reason: .revisionMismatch)
        }
        guard SuggestionTextBytes.equals(
            displayPlan.expectedDraft,
            surfaceProof.draft
        ) else {
            return .rejected(reason: .expectedDraftMismatch)
        }
        guard surfaceProof.placement != nil else {
            return .rejected(reason: .missingPlacement)
        }
        guard surfaceProof.canInject else {
            return .rejected(reason: .cannotInject)
        }
        return .ready
    }

    private func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        renderIsCurrent: @escaping @MainActor () -> Bool,
        onRenderResolved: @escaping @MainActor (SuggestionInteraction) -> Bool
    ) async -> SuggestionDisplayApplyOutcome {
        let rendererOperationID = reserveRendererOperation()
        renderSurfaceByOperationID[rendererOperationID] = displayPlan.surfaceID
        // Register this request before waiting. Only the newest waiting render
        // may touch the physical overlay once the current renderer or an exact
        // acceptance transaction finishes.
        renderGeneration &+= 1
        let generation = renderGeneration
        resumeStateWaiters()
        while pendingRendererOperationIDs.first != rendererOperationID ||
            acceptanceReservation != nil ||
            pendingInjection != nil ||
            injectionInFlight {
            guard !Task.isCancelled,
                  !isRenderOperationSuperseded(rendererOperationID),
                  renderIsCurrent() else {
                cancelRendererOperation(rendererOperationID)
                return .unchanged
            }
            await waitForStateChange(while: {
                self.renderGeneration == generation &&
                    !self.isRenderOperationSuperseded(rendererOperationID) &&
                    renderIsCurrent() &&
                    (
                        self.pendingRendererOperationIDs.first !=
                            rendererOperationID ||
                        self.acceptanceReservation != nil ||
                        self.pendingInjection != nil ||
                        self.injectionInFlight
                    )
            })
            guard renderGeneration == generation,
                  !isRenderOperationSuperseded(rendererOperationID),
                  renderIsCurrent() else {
                cancelRendererOperation(rendererOperationID)
                return .unchanged
            }
        }
        guard !Task.isCancelled,
              renderGeneration == generation,
              !isRenderOperationSuperseded(rendererOperationID),
              renderIsCurrent() else {
            cancelRendererOperation(rendererOperationID)
            return .unchanged
        }
        guard acceptanceReservation == nil,
              pendingInjection == nil,
              !injectionInFlight else {
            cancelRendererOperation(rendererOperationID)
            return .deferredForAcceptance
        }

        inFlightRenderCount += 1
        defer { finishRendererOperation(rendererOperationID) }

        switch renderPreflight(displayPlan, surfaceProof: surfaceProof) {
        case .ready:
            break
        case .rejected(let reason):
            let interaction = SuggestionInteraction.displayRenderRejected(
                displayID: displayPlan.displayID,
                surfaceID: displayPlan.surfaceID,
                revisionId: displayPlan.revisionId,
                reason: reason
            )
            let claim = physicalDisplayClaimProvider()
            let didClear = await clearRenderedSuggestion(
                visibleDisplayPlan,
                surfaceID: visibleDisplayPlan?.surfaceID ?? displayPlan.surfaceID,
                claim: claim,
                afterPhysicalClear: {
                    _ = onRenderResolved(interaction)
                }
            )
            guard didClear else {
                return shouldDeferReplacementRender()
                    ? .deferredForAcceptance
                    : .unchanged
            }
            return .resolved(interaction)
        }

        if visibleDisplayPlan == displayPlan,
           visibleSurfaceProof == surfaceProof {
            return .unchanged
        }

        let previousDisplay = visibleDisplayPlan
        pendingInjection = nil

        if previousDisplay != nil,
           shouldDeferReplacementRender() {
            return .deferredForAcceptance
        }

        let claim = physicalDisplayClaimProvider()
        var resolvedInteraction: SuggestionInteraction?
        var committedRejectionReason: SuggestionRenderRejectionReason?
        var requiresClearBeforeInputReplay = false
        let renderCommit = SuggestionRenderCommit(
            show: { [weak self] renderedSurfaceProof, physicalShow, rollbackToEmpty in
                guard let self,
                      self.renderGeneration == generation,
                      !self.isRenderOperationSuperseded(rendererOperationID),
                      !self.shouldDeferReplacementRender(),
                      renderIsCurrent() else {
                    return .cancelledBeforeCommit
                }
                let proofIsValid = self.isValidRenderedSurfaceProof(
                    renderedSurfaceProof,
                    for: displayPlan,
                    requestedSurfaceProof: surfaceProof
                )
                let result = self.physicalDisplayCommitter(
                    claim,
                    proofIsValid ? displayPlan.nextAcceptanceCapture : nil
                ) {
                    guard proofIsValid else {
                        rollbackToEmpty()
                        self.visibleDisplayPlan = nil
                        self.visibleSurfaceProof = nil
                        self.pendingInjection = nil
                        let reason = SuggestionRenderRejectionReason.invalidRenderedSurfaceProof
                        committedRejectionReason = reason
                        let interaction = SuggestionInteraction.displayRenderRejected(
                            displayID: displayPlan.displayID,
                            surfaceID: displayPlan.surfaceID,
                            revisionId: displayPlan.revisionId,
                            reason: reason
                        )
                        resolvedInteraction = interaction
                        _ = onRenderResolved(interaction)
                        return .empty
                    }
                    // The renderer may prepare asynchronously. Re-check the
                    // owning context lease inside the atomic visibility swap,
                    // immediately before touching the overlay or Tab token.
                    guard renderIsCurrent() else {
                        return .cancelled
                    }
                    guard physicalShow() else {
                        rollbackToEmpty()
                        self.visibleDisplayPlan = nil
                        self.visibleSurfaceProof = nil
                        self.pendingInjection = nil
                        let reason = SuggestionRenderRejectionReason.overlayRejected
                        committedRejectionReason = reason
                        let interaction = SuggestionInteraction.displayRenderRejected(
                            displayID: displayPlan.displayID,
                            surfaceID: displayPlan.surfaceID,
                            revisionId: displayPlan.revisionId,
                            reason: reason
                        )
                        resolvedInteraction = interaction
                        _ = onRenderResolved(interaction)
                        return .empty
                    }
                    // A synchronous surface executor can cross a monotonic
                    // deadline while showing. Roll back before the physical
                    // display transaction publishes its final state.
                    guard renderIsCurrent() else {
                        rollbackToEmpty()
                        self.visibleDisplayPlan = nil
                        self.visibleSurfaceProof = nil
                        self.pendingInjection = nil
                        let reason = SuggestionRenderRejectionReason.renderProof(
                            .surroundingContextChanged
                        )
                        committedRejectionReason = reason
                        let interaction = SuggestionInteraction.displayRenderRejected(
                            displayID: displayPlan.displayID,
                            surfaceID: displayPlan.surfaceID,
                            revisionId: displayPlan.revisionId,
                            reason: reason
                        )
                        resolvedInteraction = interaction
                        _ = onRenderResolved(interaction)
                        return .empty
                    }
                    self.visibleDisplayPlan = displayPlan
                    self.visibleSurfaceProof = renderedSurfaceProof
                    let interaction = SuggestionInteraction.displayRendered(
                        displayID: displayPlan.displayID,
                        surfaceID: displayPlan.surfaceID,
                        revisionId: displayPlan.revisionId,
                        renderedDisplayPlan: displayPlan,
                        renderedSurfaceProof: renderedSurfaceProof
                    )
                    resolvedInteraction = interaction
                    guard onRenderResolved(interaction) else {
                        rollbackToEmpty()
                        self.visibleDisplayPlan = nil
                        self.visibleSurfaceProof = nil
                        self.pendingInjection = nil
                        let reason = SuggestionRenderRejectionReason.renderProofRejected
                        committedRejectionReason = reason
                        resolvedInteraction = SuggestionInteraction.displayRenderRejected(
                            displayID: displayPlan.displayID,
                            surfaceID: displayPlan.surfaceID,
                            revisionId: displayPlan.revisionId,
                            reason: reason
                        )
                        return .empty
                    }
                    return .visible
                }
                switch result {
                case .rejectedClaim:
                    return .cancelledBeforeCommit
                case .requiresClearBeforeInputReplay:
                    requiresClearBeforeInputReplay = true
                    return .cancelledBeforeCommit
                case .committed(.visible):
                    return .rendered(surfaceProof: renderedSurfaceProof)
                case .committed(.empty):
                    return .rejected(
                        reason: committedRejectionReason ?? .renderProofRejected
                    )
                case .committed(.cancelled):
                    return .cancelledBeforeCommit
                }
            },
            reject: { [weak self] reason, physicalClear in
                guard let self,
                      self.renderGeneration == generation,
                      !self.isRenderOperationSuperseded(rendererOperationID),
                      !self.shouldDeferReplacementRender() else {
                    return .cancelledBeforeCommit
                }
                let result = self.physicalDisplayCommitter(claim, nil) {
                    physicalClear()
                    self.visibleDisplayPlan = nil
                    self.visibleSurfaceProof = nil
                    self.pendingInjection = nil
                    committedRejectionReason = reason
                    let interaction = SuggestionInteraction.displayRenderRejected(
                        displayID: displayPlan.displayID,
                        surfaceID: displayPlan.surfaceID,
                        revisionId: displayPlan.revisionId,
                        reason: reason
                    )
                    resolvedInteraction = interaction
                    _ = onRenderResolved(interaction)
                    return .empty
                }
                switch result {
                case .rejectedClaim, .requiresClearBeforeInputReplay:
                    return .cancelledBeforeCommit
                case .committed(.empty):
                    return .rejected(reason: reason)
                case .committed(.visible), .committed(.cancelled):
                    return .cancelledBeforeCommit
                }
            },
            placementChanged: { [weak self] currentSurfaceProof, physicalClear in
                guard let self,
                      self.renderGeneration == generation,
                      !self.isRenderOperationSuperseded(rendererOperationID),
                      !self.shouldDeferReplacementRender() else {
                    return .cancelledBeforeCommit
                }
                let proofIsValid = self.isValidPlacementChangeSurfaceProof(
                    currentSurfaceProof,
                    for: displayPlan
                )
                let result = self.physicalDisplayCommitter(claim, nil) {
                    physicalClear()
                    self.visibleDisplayPlan = nil
                    self.visibleSurfaceProof = nil
                    self.pendingInjection = nil
                    guard proofIsValid else {
                        let reason =
                            SuggestionRenderRejectionReason.invalidRenderedSurfaceProof
                        committedRejectionReason = reason
                        let interaction = SuggestionInteraction.displayRenderRejected(
                            displayID: displayPlan.displayID,
                            surfaceID: displayPlan.surfaceID,
                            revisionId: displayPlan.revisionId,
                            reason: reason
                        )
                        resolvedInteraction = interaction
                        _ = onRenderResolved(interaction)
                        return .empty
                    }
                    let interaction = SuggestionInteraction.displayPlacementChanged(
                        displayID: displayPlan.displayID,
                        surfaceID: displayPlan.surfaceID,
                        revisionId: displayPlan.revisionId,
                        currentSurfaceProof: currentSurfaceProof
                    )
                    resolvedInteraction = interaction
                    guard onRenderResolved(interaction) else {
                        let reason = SuggestionRenderRejectionReason.renderProofRejected
                        committedRejectionReason = reason
                        resolvedInteraction = SuggestionInteraction.displayRenderRejected(
                            displayID: displayPlan.displayID,
                            surfaceID: displayPlan.surfaceID,
                            revisionId: displayPlan.revisionId,
                            reason: reason
                        )
                        return .empty
                    }
                    return .empty
                }
                switch result {
                case .rejectedClaim:
                    return .cancelledBeforeCommit
                case .requiresClearBeforeInputReplay:
                    requiresClearBeforeInputReplay = true
                    return .cancelledBeforeCommit
                case .committed(.empty):
                    if let committedRejectionReason {
                        return .rejected(reason: committedRejectionReason)
                    }
                    return .placementChanged(surfaceProof: currentSurfaceProof)
                case .committed(.visible), .committed(.cancelled):
                    return .cancelledBeforeCommit
                }
            }
        )
        let renderResult = await renderer.render(
            displayPlan,
            surfaceProof: surfaceProof,
            commit: renderCommit
        )
        if renderResult.wasCancelledBeforeCommit {
            if requiresClearBeforeInputReplay {
                let reason = SuggestionRenderRejectionReason.inputReplayRequiredClear
                let interaction = SuggestionInteraction.displayRenderRejected(
                    displayID: displayPlan.displayID,
                    surfaceID: displayPlan.surfaceID,
                    revisionId: displayPlan.revisionId,
                    reason: reason
                )
                let clearClaim = physicalDisplayClaimProvider()
                let didClear = await clearRenderedSuggestion(
                    previousDisplay,
                    surfaceID: previousDisplay?.surfaceID ?? displayPlan.surfaceID,
                    claim: clearClaim,
                    afterPhysicalClear: {
                        resolvedInteraction = interaction
                        _ = onRenderResolved(interaction)
                    }
                )
                if didClear {
                    return .resolved(interaction)
                }
            }
            return shouldDeferReplacementRender()
                ? .deferredForAcceptance
                : .unchanged
        }
        if let resolvedInteraction {
            return .resolved(resolvedInteraction)
        }
        // Executors must resolve every prepared render through the one-shot
        // handle. Preserve the prior display if a malformed executor returns
        // without doing so; clearing here would recreate the race this contract
        // exists to prevent.
        _ = renderResult
        _ = previousDisplay
        return .unchanged
    }

    private func reserveRendererOperation() -> UInt64 {
        nextRendererOperationID &+= 1
        if nextRendererOperationID == 0 {
            nextRendererOperationID = 1
        }
        pendingRendererOperationIDs.append(nextRendererOperationID)
        return nextRendererOperationID
    }

    private func cancelRendererOperation(_ operationID: UInt64) {
        pendingRendererOperationIDs.removeAll { $0 == operationID }
        renderSurfaceByOperationID.removeValue(forKey: operationID)
        supersededRenderOperationIDs.remove(operationID)
        resumeStateWaiters()
    }

    private func finishRendererOperation(_ operationID: UInt64) {
        precondition(inFlightRenderCount > 0)
        inFlightRenderCount -= 1
        precondition(pendingRendererOperationIDs.first == operationID)
        pendingRendererOperationIDs.removeFirst()
        renderSurfaceByOperationID.removeValue(forKey: operationID)
        supersededRenderOperationIDs.remove(operationID)
        resumeStateWaiters()
    }

    private func supersedeEarlierRenderOperations(
        before clearOperationID: UInt64,
        surfaceID: String?
    ) {
        var didSupersedeOperation = false
        for (operationID, renderSurfaceID) in renderSurfaceByOperationID
        where operationID < clearOperationID &&
            (surfaceID == nil || renderSurfaceID == surfaceID) {
            didSupersedeOperation =
                supersededRenderOperationIDs.insert(operationID).inserted ||
                didSupersedeOperation
        }
        if didSupersedeOperation {
            resumeStateWaiters()
        }
    }

    private func waitForStateChange(
        while shouldWait: @escaping @MainActor () -> Bool,
        currentnessInvalidation:
            SuggestionAcceptanceCurrentnessInvalidation? = nil
    ) async {
        repeat {
            nextStateWaiterID &+= 1
            if nextStateWaiterID == 0 {
                nextStateWaiterID = 1
            }
        } while stateWaiters[nextStateWaiterID] != nil
        let waiterID = nextStateWaiterID

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard shouldWait(),
                      !Task.isCancelled,
                      currentnessInvalidation?.isInvalidated != true else {
                    continuation.resume()
                    return
                }
                stateWaiters[waiterID] = StateWaiter(
                    continuation: continuation,
                    currentnessInvalidation: currentnessInvalidation,
                    currentnessObservation: nil
                )
                guard let currentnessInvalidation else { return }
                guard let observation = currentnessInvalidation.observe({
                    [weak self] in
                    Task { @MainActor [weak self] in
                        self?.resumeStateWaiter(waiterID)
                    }
                }) else {
                    resumeStateWaiter(waiterID)
                    return
                }
                guard var waiter = stateWaiters[waiterID] else {
                    currentnessInvalidation.removeObservation(observation)
                    return
                }
                waiter.currentnessObservation = observation
                stateWaiters[waiterID] = waiter
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.resumeStateWaiter(waiterID)
            }
        }
    }

    private func resumeStateWaiter(_ waiterID: UInt64) {
        guard let waiter = stateWaiters.removeValue(forKey: waiterID) else {
            return
        }
        if let currentnessInvalidation = waiter.currentnessInvalidation,
           let currentnessObservation = waiter.currentnessObservation {
            currentnessInvalidation.removeObservation(currentnessObservation)
        }
        waiter.continuation.resume()
    }

    private func resumeStateWaiters() {
        let waiters = stateWaiters
        stateWaiters.removeAll()
        for waiter in waiters.values {
            if let currentnessInvalidation = waiter.currentnessInvalidation,
               let currentnessObservation = waiter.currentnessObservation {
                currentnessInvalidation.removeObservation(currentnessObservation)
            }
            waiter.continuation.resume()
        }
    }

    private func isRenderOperationSuperseded(_ operationID: UInt64) -> Bool {
        supersededRenderOperationIDs.contains(operationID)
    }

    private func visibleDisplayMatches(_ token: SuggestionAcceptanceToken) -> Bool {
        guard let visibleDisplayPlan,
              visibleDisplayPlan.displayID == token.displayID,
              visibleDisplayPlan.surfaceID == token.surfaceID,
              visibleDisplayPlan.revisionId == token.revisionId,
              token.nextAcceptedUnitCount > 0,
              token.nextAcceptedUnitCount <= visibleDisplayPlan.acceptanceUnits.count,
              SuggestionTextBytes.equals(
                  token.textToInject,
                  visibleDisplayPlan.acceptanceUnits[
                      token.nextAcceptedUnitCount - 1
                  ]
              ) else {
            return false
        }
        return true
    }

    private func isValidRenderedSurfaceProof(
        _ renderedSurfaceProof: SuggestionSurfaceState,
        for displayPlan: SuggestionDisplayPlan,
        requestedSurfaceProof: SuggestionSurfaceState
    ) -> Bool {
        renderedSurfaceProof.surfaceID == displayPlan.surfaceID &&
            renderedSurfaceProof.surfaceID == requestedSurfaceProof.surfaceID &&
            SuggestionTextBytes.equals(
                renderedSurfaceProof.draft,
                displayPlan.expectedDraft
            ) &&
            renderedSurfaceProof.revisionId >= displayPlan.revisionId &&
            renderedSurfaceProof.canInject &&
            renderedSurfaceProof.placement != nil &&
            requestedSurfaceProof.placement != nil &&
            SuggestionRenderPlacementCompatibility.isCompatible(
                renderedSurfaceProof.placement!,
                requestedSurfaceProof.placement!,
                requiredInlineWidth: displayPlan.requiredInlineWidth
            )
    }

    private func isValidPlacementChangeSurfaceProof(
        _ currentSurfaceProof: SuggestionSurfaceState,
        for displayPlan: SuggestionDisplayPlan
    ) -> Bool {
        currentSurfaceProof.surfaceID == displayPlan.surfaceID &&
            SuggestionTextBytes.equals(
                currentSurfaceProof.draft,
                displayPlan.expectedDraft
            ) &&
            currentSurfaceProof.revisionId >= displayPlan.revisionId &&
            currentSurfaceProof.canInject &&
            currentSurfaceProof.placement != nil
    }

    private func clearRenderedSuggestion(
        _ displayPlan: SuggestionDisplayPlan?,
        surfaceID: String?,
        claim: SuggestionPhysicalDisplayClaim,
        afterPhysicalClear: @escaping @MainActor () -> Void = {}
    ) async -> Bool {
        let clearCommit = SuggestionClearCommit { [weak self] physicalClear in
            guard let self else { return false }
            let result = self.physicalDisplayCommitter(claim, nil) {
                physicalClear()
                self.visibleDisplayPlan = nil
                self.visibleSurfaceProof = nil
                self.pendingInjection = nil
                self.acceptanceReservation = nil
                self.resumeStateWaiters()
                afterPhysicalClear()
                return .empty
            }
            return result == .committed(.empty)
        }
        if let displayPlan {
            return await renderer.clear(displayPlan, commit: clearCommit)
        } else {
            return await renderer.clearSuggestion(
                surfaceID: surfaceID,
                commit: clearCommit
            )
        }
    }

    private func authorizes(_ injection: SuggestionAuthorizedInjection) -> Bool {
        guard let displayPlan = visibleDisplayPlan,
              displayPlan.displayID == injection.displayID,
              displayPlan.surfaceID == injection.surfaceID,
              displayPlan.revisionId == injection.revisionId,
              let expectedAcceptedText = acceptedText(
                through: injection.acceptedUnitCount,
                in: displayPlan
              ),
              SuggestionTextBytes.equals(
                  expectedAcceptedText,
                  injection.acceptedText
              ),
              SuggestionTextBytes.equals(
                  displayPlan.acceptanceUnits[
                      injection.acceptedUnitCount - 1
                  ],
                  injection.textToInject
              ) else {
            return false
        }
        return true
    }

    private func acceptedText(
        through unitCount: Int,
        in displayPlan: SuggestionDisplayPlan
    ) -> String? {
        guard unitCount > 0,
              unitCount <= displayPlan.acceptanceUnits.count else {
            return nil
        }
        return displayPlan.acceptanceUnits.prefix(unitCount).joined()
    }
}
