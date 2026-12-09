import Darwin
import SpellTypeAutoComplete
import SpellTypeInputEvents

@MainActor
public final class RuntimePipelineRouter: RuntimeInputEventHandling {
    typealias PretypingRouteRetrySleeper =
        @MainActor (UInt64) async throws -> Void

    /// Immutable owner of down/drag/up delivery for one captured gesture.
    ///
    /// This is intentionally distinct from `activeAdapterOwnership`: the exact
    /// post-host refresh may activate the browser product revealed by the
    /// mouse-down while physical delivery remains pinned to the adapter that
    /// observed capture-time down.
    private struct PointerGestureRoute {
        let ownership: RuntimeResetOwnership
        let targetBundleId: String
        let targetProcessIdentifier: pid_t
        let gestureIdentifier: UInt64

        var adapterID: String {
            ownership.adapterID
        }

        func matches(_ observation: PointerEventObservation) -> Bool {
            observation.gestureIdentifier == gestureIdentifier
        }

        /// Later CGEvents may omit their target PID. The immutable down route
        /// is authoritative only for that missing value; a concrete conflict
        /// remains a fail-closed host transition.
        func routedObservation(
            from observation: PointerEventObservation
        ) -> PointerEventObservation? {
            guard matches(observation),
                  observation.targetProcessIdentifier == nil ||
                    observation.targetProcessIdentifier ==
                        targetProcessIdentifier else {
                return nil
            }
            guard observation.targetProcessIdentifier == nil else {
                return observation
            }
            return PointerEventObservation(
                phase: observation.phase,
                targetProcessIdentifier: targetProcessIdentifier,
                button: observation.button,
                hasAnyModifier: observation.hasAnyModifier,
                clickCount: observation.clickCount,
                sequence: observation.sequence,
                gestureIdentifier: observation.gestureIdentifier,
                mouseEventNumber: observation.mouseEventNumber,
                screenLocation: observation.screenLocation,
                focusBoundarySnapshot:
                    observation.focusBoundarySnapshot,
                physicalInputCaptureSnapshot:
                    observation.physicalInputCaptureSnapshot
            )
        }
    }

    /// Exact down-event target retained only while adapter routing for that
    /// same physical gesture is suspended. This closes the pre-publication
    /// await without inventing a timeout-based app identity.
    private struct PendingPointerRouteTarget {
        let targetBundleId: String
        let targetProcessIdentifier: pid_t
        let gestureIdentifier: UInt64
        var routingGeneration: UInt64
    }

    private struct PendingResetOperation {
        let task: Task<Void, Never>
    }

    private enum BrowserRouteResolution {
        case available
        case unsupported
        case unavailable(
            RuntimeBrowserRouteUnavailableReason
        )
    }

    private struct SettledAdapterSelection {
        let adapter: (any RuntimeAdapter)?
        let browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot?
        let browserRouteResolution:
            BrowserRouteResolution?
        let pretypingRouteAcquisitionState:
            RuntimePretypingRouteAcquisitionState

        init(
            adapter: (any RuntimeAdapter)?,
            browserRouteSnapshot:
                RuntimeBrowserRouteSnapshot?,
            browserRouteResolution:
                BrowserRouteResolution?,
            pretypingRouteAcquisitionState:
                RuntimePretypingRouteAcquisitionState =
                    .notApplicable
        ) {
            self.adapter = adapter
            self.browserRouteSnapshot =
                browserRouteSnapshot
            self.browserRouteResolution =
                browserRouteResolution
            self.pretypingRouteAcquisitionState =
                pretypingRouteAcquisitionState
        }
    }

    private enum AdapterActivationResult {
        case activated(RuntimeResetOwnership)
        case retry
        case blockedByPointerGesture
    }

    private let adapters: [any RuntimeAdapter]
    private let tabCaptureGate: RuntimeTabCaptureGate
    private let pretypingRouteRetrySleeper:
        PretypingRouteRetrySleeper
    private var activeAdapterOwnership:
        RuntimeResetOwnership?
    private var focusBoundaryPreviousAdapterOwnership:
        RuntimeResetOwnership?
    private var pointerGestureRoute: PointerGestureRoute?
    private var pendingPointerRouteTarget:
        PendingPointerRouteTarget?
    /// Focus-scoped route truth retained only across draft-local input. Explicit
    /// browser focus, pointer, and surface-proof lifecycles replace or clear it.
    private var activeBrowserRouteSnapshot:
        RuntimeBrowserRouteSnapshot?
    private var activeBrowserRoutePublicationIsSuspended =
        false
    private var retainedPointerInteractionAdapterOwnership:
        RuntimeResetOwnership?
    private var routingGeneration: UInt64 = 1
    private var nextResetOperationIdentifier: UInt64 = 1
    private var pendingResetOperations:
        [UInt64: PendingResetOperation] = [:]
    private var pendingResetOperationIDsByAdapter:
        [String: Set<UInt64>] = [:]

    public convenience init(
        adapters: [any RuntimeAdapter],
        tabCaptureGate: RuntimeTabCaptureGate
    ) {
        self.init(
            adapters: adapters,
            tabCaptureGate: tabCaptureGate,
            pretypingRouteRetrySleeper: { delay in
                try await Task.sleep(nanoseconds: delay)
            }
        )
    }

    init(
        adapters: [any RuntimeAdapter],
        tabCaptureGate: RuntimeTabCaptureGate,
        pretypingRouteRetrySleeper:
            @escaping PretypingRouteRetrySleeper
    ) {
        self.adapters = adapters
        self.tabCaptureGate = tabCaptureGate
        self.pretypingRouteRetrySleeper =
            pretypingRouteRetrySleeper
    }

    private var activeAdapterID: String? {
        activeAdapterOwnership?.adapterID
    }

    public func protectedTargetProcessIdentifierForIndeterminateFrontmost()
        -> pid_t? {
        if let pointerGestureRoute {
            return pointerGestureRoute.targetProcessIdentifier
        }

        if let pendingPointerRouteTarget,
           pendingPointerRouteTarget.routingGeneration ==
                routingGeneration,
           pendingPointerRouteTarget.gestureIdentifier > 0,
           !pendingPointerRouteTarget.targetBundleId.isEmpty {
            return pendingPointerRouteTarget
                .targetProcessIdentifier
        }

        let ownedAdapterIDs = adapterIDs(
            ownedBy: ownedAdapterOwnerships
        )
        let protectedProcessIdentifiers = adapters.compactMap {
            ownedAdapterIDs.contains($0.runtimeAdapterID)
                ? $0.protectedInteractionTargetProcessIdentifier
                : nil
        }
        guard protectedProcessIdentifiers.count == 1 else {
            return nil
        }
        return protectedProcessIdentifiers[0]
    }

    public func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        guard refresh.isPretypingSurfaceAcquisition,
              let targetBundleId = refresh.targetBundleId else {
            return 0
        }

        // Route truth may itself require the requested settling interval, so
        // the exact adapter cannot always be selected yet. Ask every eligible
        // bundle candidate and honor the strongest requirement.
        return adapters.reduce(0) { delay, adapter in
            guard adapter.supportsPretypingSurfaceAcquisition,
                  adapter.canHandle(
                      targetBundleId: targetBundleId
                  ) else {
                return delay
            }
            return max(
                delay,
                adapter
                    .pretypingSurfaceAcquisitionDelayNanoseconds(
                        for: refresh
                    )
            )
        }
    }

    public func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String?
    ) async {
        guard let targetBundleId else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.event.ignored",
                fields: RuntimePipelineDiagnostics.eventFields(event)
                    .merging([
                        "reason": "missingTargetBundleId",
                        "hasProcessIdentifier": RuntimePipelineDiagnostics.bool(event.targetProcessIdentifier != nil),
                    ]) { event, _ in event }
            )
            await resetActiveAdapter(
                context: RuntimeResetContext(
                    kind: .targetUnavailable,
                    diagnosticReason:
                        "eventMissingTargetBundleId"
                )
            )
            return
        }

        if let capturedTabRoute =
                tabCaptureGate.capturedTabRoute(
                    for: event
                ) {
            guard let capturedAdapter =
                    adapters.first(where: {
                        $0.runtimeAdapterID ==
                            capturedTabRoute.publisherID
                    }),
                  capturedAdapter.canHandle(
                      targetBundleId: targetBundleId
                  ),
                  capturedTabRoute
                    .targetProcessIdentifier == nil ||
                    capturedTabRoute
                        .targetProcessIdentifier ==
                        event.targetProcessIdentifier else {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.capturedTabRoute.rejected",
                    appBundleId: targetBundleId,
                    fields:
                        RuntimePipelineDiagnostics
                            .eventFields(event)
                            .merging([
                                "publisherID":
                                    capturedTabRoute
                                        .publisherID,
                                "capturedTargetPid":
                                    capturedTabRoute
                                        .targetProcessIdentifier
                                        .map(String.init) ??
                                        "nil",
                                "reason":
                                    "capturedRouteInvariantMismatch",
                            ]) { event, _ in event }
                )
                await resetActiveAdapter(
                    context: RuntimeResetContext(
                        kind: .targetUnavailable,
                        diagnosticReason:
                            "capturedTabRouteInvariantMismatch"
                    )
                )
                return
            }

            RuntimePipelineDiagnostics.record(
                "runtimePipeline.capturedTabRoute.delivered",
                appBundleId: targetBundleId,
                fields:
                    RuntimePipelineDiagnostics
                        .eventFields(event)
                        .merging([
                            "publisherID":
                                capturedTabRoute.publisherID,
                            "activeAdapterID":
                                activeAdapterID ?? "nil",
                            "routeSource":
                                "physicalAcceptanceCapture",
                        ]) { event, _ in event }
            )
            await capturedAdapter.handle(
                event,
                suggestionOpportunity:
                    suggestionOpportunity,
                targetBundleId: targetBundleId
            )
            return
        }

        var selectedRoute: (
            adapter: any RuntimeAdapter,
            previousOwnership:
                RuntimeResetOwnership?,
            activatedOwnership:
                RuntimeResetOwnership,
            browserRouteSnapshot:
                RuntimeBrowserRouteSnapshot?
        )?
        selection: while true {
            let selectionGeneration =
                routingGeneration
            let settledSelection =
                await settledAdapter(
                for: event,
                targetBundleId: targetBundleId
            )
            // settledAdapter suspends while destructive adapter work drains.
            // A reset or another route can take ownership during that await.
            // Re-resolve the same ordered event against the new epoch instead
            // of publishing a candidate selected before that transition.
            guard routingGeneration ==
                    selectionGeneration else {
                continue
            }
            guard let candidate =
                    settledSelection.adapter else {
                if await retainActiveBrowserRouteIfUnavailable(
                    settledSelection,
                    targetBundleId: targetBundleId,
                    targetProcessIdentifier:
                        event.targetProcessIdentifier,
                    lifecycle: "event"
                ) {
                    return
                }
                clearActiveBrowserHostObservation()
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.event.ignored",
                    appBundleId: targetBundleId,
                    fields: RuntimePipelineDiagnostics.eventFields(event)
                        .merging([
                            "reason": "unsupportedTargetBundleId",
                            "targetBundleId": targetBundleId,
                            "hasProcessIdentifier": RuntimePipelineDiagnostics.bool(event.targetProcessIdentifier != nil),
                            "browserRouteResolution":
                                browserRouteResolutionDiagnosticValue(
                                    settledSelection
                                        .browserRouteResolution
                                ),
                        ]) { event, _ in event }
                )
                await resetActiveAdapter(
                    context: RuntimeResetContext(
                        kind: .targetUnavailable,
                        diagnosticReason:
                            "eventUnsupportedTargetBundleId:\(targetBundleId)"
                    )
                )
                return
            }
            let previousOwnership =
                activeAdapterOwnership
            switch activateAdapter(
                candidate.runtimeAdapterID,
                expectedRoutingGeneration:
                    selectionGeneration
            ) {
            case .activated(let ownership):
                selectedRoute = (
                    adapter: candidate,
                    previousOwnership:
                        previousOwnership,
                    activatedOwnership:
                        ownership,
                    browserRouteSnapshot:
                        settledSelection
                            .browserRouteSnapshot
                )
                break selection
            case .retry:
                continue
            case .blockedByPointerGesture:
                return
            }
        }
        guard let selectedRoute else {
            return
        }
        let adapter = selectedRoute.adapter
        let activatedOwnership =
            selectedRoute.activatedOwnership
        if let previousAdapterOwnership =
                selectedRoute.previousOwnership,
           previousAdapterOwnership.adapterID !=
                adapter.runtimeAdapterID,
           adapters.contains(where: {
               $0.runtimeAdapterID ==
                   previousAdapterOwnership.adapterID
           }) {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.adapter.switched",
                fields: [
                    "previousAdapterID":
                        previousAdapterOwnership.adapterID,
                    "nextAdapterID": adapter.runtimeAdapterID,
                    "targetBundleId": targetBundleId,
                ]
            )
            let resetContext = RuntimeResetContext(
                kind: .adapterSwitch(
                    nextAdapterID:
                        adapter.runtimeAdapterID
                ),
                diagnosticReason:
                    "adapterSwitchedTo:\(adapter.runtimeAdapterID)"
            )
            // Registration is synchronous and gates only the previous
            // adapter. New-adapter input must not wait behind unrelated
            // destructive work or become superseded by a refresh while it
            // waits.
            _ =
                beginAdapterReset(
                    ownership:
                        previousAdapterOwnership,
                    surfaceID: nil,
                    context: resetContext
                )
        }
        guard activeAdapterOwnership ==
                activatedOwnership else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.event.ignored",
                appBundleId: targetBundleId,
                fields: RuntimePipelineDiagnostics.eventFields(event)
                    .merging([
                        "reason": "adapterSuperseded",
                        "targetBundleId": targetBundleId,
                        "adapterID": adapter.runtimeAdapterID,
                        "activeAdapterID": activeAdapterID ?? "nil",
                    ]) { event, _ in event }
            )
            return
        }
        bindBrowserHostObservation(
            selectedRoute
                .browserRouteSnapshot,
            to: adapter
        )
        await adapter.handle(
            event,
            suggestionOpportunity: suggestionOpportunity,
            targetBundleId: targetBundleId
        )
    }

    public func observePointerEvent(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) async {
        switch observation.phase {
        case .down:
            // A new physical gesture is a new routing owner even when it maps
            // to the same adapter. Advancing here prevents work prepared for
            // the preceding gesture from claiming the new route.
            var pointerRoutingGeneration =
                advanceRoutingGeneration()
            clearPointerGestureRoute()
            guard let targetBundleId,
                  let processIdentifier =
                    observation.targetProcessIdentifier,
                  processIdentifier > 0,
                  observation.gestureIdentifier > 0 else {
                cancelPriorPointerAdapterState(
                    nextAdapterID: nil,
                    diagnosticReason:
                        "pointerRouteMissingTarget"
                )
                return
            }
            pendingPointerRouteTarget =
                PendingPointerRouteTarget(
                    targetBundleId: targetBundleId,
                    targetProcessIdentifier:
                        processIdentifier,
                    gestureIdentifier:
                        observation.gestureIdentifier,
                    routingGeneration:
                        pointerRoutingGeneration
                )
            let adapter: any RuntimeAdapter
            var pointerRouteUsedRetainedObservation = false
            while true {
                let settledSelection =
                    await settledAdapter(
                    for: observation,
                    targetBundleId: targetBundleId
                )
                // Reset/app-switch work can begin while settledAdapter is
                // suspended. Re-resolve this same ordered down after that
                // ownership epoch settles; drag/up remain behind it in the
                // unified physical-input stream.
                guard routingGeneration ==
                        pointerRoutingGeneration else {
                    pointerRoutingGeneration =
                        advanceRoutingGeneration()
                    pendingPointerRouteTarget?
                        .routingGeneration =
                        pointerRoutingGeneration
                    continue
                }
                guard let candidate =
                        settledSelection.adapter else {
                    pendingPointerRouteTarget = nil
                    clearActiveBrowserHostObservation()
                    cancelPriorPointerAdapterState(
                        nextAdapterID: nil,
                        diagnosticReason:
                            "pointerRouteUnavailable:\(targetBundleId)"
                    )
                    return
                }
                guard !hasPendingResetOperation(
                    for: candidate.runtimeAdapterID
                ) else {
                    pointerRoutingGeneration =
                        advanceRoutingGeneration()
                    pendingPointerRouteTarget?
                        .routingGeneration =
                        pointerRoutingGeneration
                    continue
                }
                adapter = candidate
                if case .unavailable =
                        settledSelection
                            .browserRouteResolution {
                    pointerRouteUsedRetainedObservation =
                        true
                }
                if !pointerRouteUsedRetainedObservation {
                    bindPointerBrowserHostObservation(
                        settledSelection
                            .browserRouteSnapshot,
                        to: candidate
                    )
                }
                break
            }
            guard routingGeneration ==
                    pointerRoutingGeneration else {
                // There is no suspension between the loop's publication check
                // and this guard. Keep this fail-closed assertion explicit if
                // that implementation boundary ever changes.
                pendingPointerRouteTarget = nil
                cancelPriorPointerAdapterState(
                    nextAdapterID: nil,
                    diagnosticReason:
                        "pointerRouteUnavailable:\(targetBundleId)"
                )
                return
            }
            cancelPriorPointerAdapterState(
                nextAdapterID: adapter.runtimeAdapterID,
                diagnosticReason:
                    "pointerRoutedTo:\(adapter.runtimeAdapterID)"
            )
            // Bind the complete physical gesture to the adapter selected from
            // this exact down observation. Do not notify the previously active
            // adapter first: explicit routers may read host state, and a
            // second routing pass can observe a different focus snapshot.
            let ownership = RuntimeResetOwnership(
                adapterID: adapter.runtimeAdapterID,
                generation: pointerRoutingGeneration
            )
            if pointerRouteUsedRetainedObservation {
                tabCaptureGate.activatePublisher(nil)
            } else {
                tabCaptureGate.activatePublisher(
                    adapter.runtimeAdapterID
                )
            }
            pointerGestureRoute = PointerGestureRoute(
                ownership: ownership,
                targetBundleId: targetBundleId,
                targetProcessIdentifier:
                    processIdentifier,
                gestureIdentifier: observation.gestureIdentifier
            )
            pendingPointerRouteTarget = nil
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.pointerRoute.bound",
                appBundleId: targetBundleId,
                fields: [
                    "adapterID":
                        adapter.runtimeAdapterID,
                    "targetPid":
                        String(processIdentifier),
                    "gestureIdentifier":
                        String(
                            observation
                                .gestureIdentifier
                        ),
                ]
            )
            retainedPointerInteractionAdapterOwnership =
                ownership
            await adapter.observePointerEvent(
                observation,
                targetBundleId: targetBundleId
            )

        case .dragged, .up:
            guard let pointerGestureRoute,
                  pointerGestureRoute.matches(observation) else {
                if observation.phase == .up {
                    clearPointerGestureRoute()
                }
                return
            }
            guard let routedObservation =
                    pointerGestureRoute.routedObservation(
                        from: observation
                    ) else {
                invalidatePointerGestureRoute(
                    pointerGestureRoute,
                    reason: "pointerRouteProcessConflict"
                )
                return
            }
            await waitForPendingResetOperations(
                for: pointerGestureRoute.adapterID
            )
            guard let currentPointerGestureRoute =
                    self.pointerGestureRoute,
                  currentPointerGestureRoute
                    .matches(observation),
                  currentPointerGestureRoute.ownership ==
                    pointerGestureRoute.ownership,
                  currentPointerGestureRoute.targetBundleId ==
                    pointerGestureRoute.targetBundleId,
                  currentPointerGestureRoute.targetProcessIdentifier ==
                    pointerGestureRoute.targetProcessIdentifier,
                  let adapter = adapters.first(where: {
                      $0.runtimeAdapterID ==
                          currentPointerGestureRoute.adapterID &&
                          $0.canHandle(
                              targetBundleId:
                                  currentPointerGestureRoute.targetBundleId
                          )
                  }) else {
                if observation.phase == .up {
                    clearPointerGestureRoute()
                }
                return
            }
            await adapter.observePointerEvent(
                routedObservation,
                targetBundleId:
                    currentPointerGestureRoute.targetBundleId
            )
            if observation.phase == .up {
                clearPointerGestureRoute()
            }

        case .scroll:
            return
        }
    }

    public func observeHostDeliveredPointerDrag(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) {
        guard observation.phase == .dragged else {
            return
        }

        if let pointerGestureRoute,
           pointerGestureRoute.matches(observation) {
            guard (targetBundleId == nil ||
                    targetBundleId ==
                        pointerGestureRoute.targetBundleId),
                  let routedObservation =
                    pointerGestureRoute.routedObservation(
                        from: observation
                    ) else {
                invalidatePointerGestureRoute(
                    pointerGestureRoute,
                    reason:
                        "pointerRouteDeliveredTargetConflict"
                )
                return
            }
            guard let adapter = adapters.first(where: {
                $0.runtimeAdapterID ==
                    pointerGestureRoute.adapterID &&
                    $0.canHandle(
                        targetBundleId:
                            pointerGestureRoute.targetBundleId
                    )
            }) else {
                return
            }
            adapter.observeHostDeliveredPointerDrag(
                routedObservation,
                targetBundleId:
                    pointerGestureRoute.targetBundleId
            )
            return
        }

        // Host delivery can precede ordered down/drag routing. Permit only a
        // provisional Surface-owned snapshot here: exact event-tap identity,
        // a concrete PID, and a concrete supported bundle are all required.
        // The adapter may bind that proof only after the same routed gesture
        // reaches it through observePointerEvent.
        guard let targetBundleId,
              let processIdentifier =
                observation.targetProcessIdentifier,
              processIdentifier > 0 else {
            return
        }
        let captureAdapters = adapters.filter {
            $0.supportsPreRoutingHostDeliveredPointerDragCapture &&
                $0.canHandle(targetBundleId: targetBundleId)
        }
        guard captureAdapters.count == 1,
              let adapter = captureAdapters.first else {
            if captureAdapters.count > 1 {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.pointerDrag.provisionalCaptureAmbiguous",
                    appBundleId: targetBundleId,
                    fields: [
                        "adapterIDs": captureAdapters
                            .map(\.runtimeAdapterID)
                            .sorted()
                            .joined(separator: ","),
                    ]
                )
            }
            return
        }
        adapter.observeHostDeliveredPointerDrag(
            observation,
            targetBundleId: targetBundleId
        )
    }

    public func cancelIdleModelPreparationForInteractiveInput() {
        LocalAutocompleteModelExecutor.cancelIdlePreparationForInteractiveInput()
    }

    public func clearPhysicalSuggestionDisplay(
        publisherID: String
    ) async -> RuntimePhysicalSuggestionClearSettlement {
        guard let adapter = adapters.first(where: {
            $0.runtimeAdapterID == publisherID
        }) else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.physicalSuggestionClear.rejected",
                fields: [
                    "publisherID": publisherID,
                    "reason": "publisherUnavailable",
                ]
            )
            return .notCommitted
        }
        // A reset already registered for this exact adapter owns its physical
        // cleanup. Await it, then perform an idempotent clear so the input gate
        // receives one explicit settlement result without activating or
        // rerouting the adapter.
        await waitForPendingResetOperations(
            for: publisherID
        )
        let settlement =
            await adapter.clearPhysicalSuggestionDisplay()
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.physicalSuggestionClear.completed",
            fields: [
                "publisherID": publisherID,
                "settlement": settlement.rawValue,
                "physicalDisplayEmpty":
                    RuntimePipelineDiagnostics.bool(
                        settlement.confirmsPhysicalDisplayEmpty
                    ),
            ]
        )
        return settlement
    }

    public func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String?
    ) {
        guard let targetBundleId,
              let activeAdapterID,
              !hasPendingResetOperation(
                  for: activeAdapterID
              ),
              let adapter = adapters.first(where: {
                  $0.runtimeAdapterID == activeAdapterID &&
                      $0.canHandle(targetBundleId: targetBundleId)
              }) else {
            return
        }
        // Completion notifications never activate or switch adapters. They
        // can only wake the adapter that handled the just-resolved event.
        adapter.inputResolutionDidComplete(
            event,
            targetBundleId: targetBundleId
        )
    }

    public func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        let canActivateAdapterForRefresh = refresh.reason == .appSwitch ||
            refresh.allowsAdapterActivation

        if let pointerGestureRoute,
           (
               refresh.targetBundleId !=
                pointerGestureRoute.targetBundleId ||
                refresh.targetProcessIdentifier !=
                    pointerGestureRoute
                        .targetProcessIdentifier
           ) {
            recordSurfaceProofRefreshIgnoredDuringPointerGesture(
                refresh,
                resolvedAdapterID: nil,
                pointerGestureRoute:
                    pointerGestureRoute
            )
            return
        }

        if activeAdapterID == nil,
           !canActivateAdapterForRefresh {
            return
        }

        guard let targetBundleId = refresh.targetBundleId else {
            if let pointerGestureRoute {
                recordSurfaceProofRefreshIgnoredDuringPointerGesture(
                    refresh,
                    resolvedAdapterID: nil,
                    pointerGestureRoute:
                        pointerGestureRoute
                )
                return
            }
            let didResetActiveAdapter = await resetActiveAdapter(
                context: RuntimeResetContext(
                    kind: .targetUnavailable,
                    diagnosticReason:
                        "surfaceProofRefreshNoAdapter:\(refresh.reason.rawValue):\(refresh.targetBundleId ?? "nil")"
                )
            )
            RuntimePipelineDiagnostics.record(
                didResetActiveAdapter
                    ? "runtimePipeline.surfaceProofRefresh.resetActiveAdapter"
                    : "runtimePipeline.surfaceProofRefresh.ignoredNoAdapter",
                appBundleId: refresh.targetBundleId,
                fields: [
                    "reason": refresh.reason.rawValue,
                    "targetBundleId": refresh.targetBundleId ?? "nil",
                    "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                    "resetActiveAdapter": RuntimePipelineDiagnostics.bool(didResetActiveAdapter),
                ]
            )
            return
        }

        var selectedRoute: (
            adapter: any RuntimeAdapter,
            previousOwnership:
                RuntimeResetOwnership?,
            activatedOwnership:
                RuntimeResetOwnership,
            browserRouteSnapshot:
                RuntimeBrowserRouteSnapshot?
        )?
        var routedRefresh = refresh
        var pretypingRouteRetryCount = 0
        selection: while true {
            let selectionGeneration =
                routingGeneration
            let selectionFocusBoundarySnapshot =
                routedRefresh.targetProcessIdentifier.map {
                    HostFocusBoundaryCaptureFence.snapshot(
                        for: $0
                    )
                }
            let settledSelection =
                await settledAdapter(
                for: routedRefresh,
                targetBundleId: targetBundleId
            )
            guard routingGeneration ==
                    selectionGeneration else {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.surfaceProofRefresh.routeSelectionSuperseded",
                    appBundleId: targetBundleId,
                    fields: [
                        "reason": routedRefresh.reason.rawValue,
                        "targetPid": routedRefresh
                            .targetProcessIdentifier
                            .map(String.init) ?? "nil",
                        "supersededBy": "routingGenerationAdvanced",
                    ]
                )
                return
            }
            if let targetProcessIdentifier =
                    routedRefresh.targetProcessIdentifier,
               let selectionFocusBoundarySnapshot,
               HostFocusBoundaryCaptureFence.snapshot(
                   for: targetProcessIdentifier
               ) != selectionFocusBoundarySnapshot {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.surfaceProofRefresh.routeSelectionSuperseded",
                    appBundleId: targetBundleId,
                    fields: [
                        "reason": routedRefresh.reason.rawValue,
                        "targetPid": String(targetProcessIdentifier),
                        "supersededBy": "focusBoundaryAdvanced",
                    ]
                )
                return
            }
            // A non-activating refresh cannot regain ownership merely because
            // a reset cleared the active route while settledAdapter awaited.
            guard activeAdapterID != nil ||
                    canActivateAdapterForRefresh else {
                return
            }
            guard let candidate =
                    settledSelection.adapter else {
                if pretypingRouteRetryCount == 0,
                   let retryDelayNanoseconds =
                        pretypingRouteAcquisitionRetryDelayNanoseconds(
                            for: routedRefresh,
                            selection: settledSelection
                        ),
                   let targetProcessIdentifier =
                        routedRefresh
                            .targetProcessIdentifier {
                    let retryRoutingGeneration =
                        routingGeneration
                    let retryFocusBoundarySnapshot =
                        HostFocusBoundaryCaptureFence.snapshot(
                            for: targetProcessIdentifier
                        )
                    let retryTextMutationGeneration =
                        HostTextMutationCaptureFence.latestGeneration(
                            for: targetProcessIdentifier
                        )
                    let retryTextMutationResolutionGeneration =
                        HostTextMutationCaptureFence
                            .latestRuntimeResolutionGeneration(
                                for: targetProcessIdentifier
                            )
                    RuntimePipelineDiagnostics.record(
                        "runtimePipeline.surfaceProofRefresh.noAdapterRetryScheduled",
                        appBundleId: targetBundleId,
                        fields: [
                            "attempt": "1",
                            "limit": "1",
                            "delayMs": String(
                                Double(retryDelayNanoseconds) /
                                    1_000_000
                            ),
                            "reason":
                                routedRefresh.reason.rawValue,
                            "browserRouteResolution":
                                browserRouteResolutionDiagnosticValue(
                                    settledSelection
                                        .browserRouteResolution
                                ),
                            "routeAcquisitionState":
                                String(
                                    describing:
                                        settledSelection
                                            .pretypingRouteAcquisitionState
                                ),
                        ]
                    )
                    do {
                        try await pretypingRouteRetrySleeper(
                            retryDelayNanoseconds
                        )
                    } catch {
                        return
                    }
                    guard !Task.isCancelled,
                          routingGeneration ==
                            retryRoutingGeneration,
                          pointerGestureRoute == nil,
                          HostFocusBoundaryCaptureFence.snapshot(
                              for: targetProcessIdentifier
                          ) == retryFocusBoundarySnapshot,
                          HostTextMutationCaptureFence.latestGeneration(
                              for: targetProcessIdentifier
                          ) == retryTextMutationGeneration,
                          HostTextMutationCaptureFence
                            .latestRuntimeResolutionGeneration(
                                for: targetProcessIdentifier
                            ) == retryTextMutationResolutionGeneration else {
                        RuntimePipelineDiagnostics.record(
                            "runtimePipeline.surfaceProofRefresh.noAdapterRetrySuperseded",
                            appBundleId: targetBundleId,
                            fields: [
                                "attempt": "1",
                                "reason":
                                    routedRefresh.reason.rawValue,
                            ]
                        )
                        return
                    }
                    pretypingRouteRetryCount = 1
                    routedRefresh =
                        routedRefresh
                            .retryingRouteSelection()
                    continue
                }
                if let pointerGestureRoute {
                    if await retirePostHostActivationWhilePreservingPointerDelivery(
                        refresh,
                        browserRouteSnapshot:
                            settledSelection
                                .browserRouteSnapshot,
                        browserRouteResolution:
                            settledSelection
                                .browserRouteResolution,
                        pointerGestureRoute:
                            pointerGestureRoute
                    ) {
                        return
                    }
                    recordSurfaceProofRefreshIgnoredDuringPointerGesture(
                        refresh,
                        resolvedAdapterID: nil,
                        pointerGestureRoute:
                            pointerGestureRoute
                    )
                    return
                }
                if await retainActiveBrowserRouteIfUnavailable(
                    settledSelection,
                    targetBundleId: targetBundleId,
                    targetProcessIdentifier:
                        refresh.targetProcessIdentifier,
                    lifecycle:
                        "surfaceProofRefresh.\(refresh.reason.rawValue)"
                ) {
                    return
                }
                clearActiveBrowserHostObservation()
                let didResetActiveAdapter = await resetActiveAdapter(
                    context: RuntimeResetContext(
                        kind: .targetUnavailable,
                        diagnosticReason:
                            "surfaceProofRefreshNoAdapter:\(refresh.reason.rawValue):\(targetBundleId)"
                    )
                )
                RuntimePipelineDiagnostics.record(
                    didResetActiveAdapter
                        ? "runtimePipeline.surfaceProofRefresh.resetActiveAdapter"
                        : "runtimePipeline.surfaceProofRefresh.ignoredNoAdapter",
                    appBundleId: targetBundleId,
                    fields: [
                        "reason": refresh.reason.rawValue,
                        "targetBundleId": targetBundleId,
                        "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                        "resetActiveAdapter": RuntimePipelineDiagnostics.bool(didResetActiveAdapter),
                        "browserRouteResolution":
                            browserRouteResolutionDiagnosticValue(
                                settledSelection
                                    .browserRouteResolution
                            ),
                        "routeAcquisitionState":
                            String(
                                describing:
                                    settledSelection
                                        .pretypingRouteAcquisitionState
                            ),
                        "pretypingRouteRetryCount":
                            String(pretypingRouteRetryCount),
                        "pretypingRouteRetryLimit": "1",
                    ]
                )
                return
            }

            if let pointerGestureRoute,
               candidate.runtimeAdapterID !=
                    pointerGestureRoute.adapterID {
                guard postHostRefreshMayCrossPointerDeliveryRoute(
                    refresh,
                    to: candidate.runtimeAdapterID,
                    pointerGestureRoute:
                        pointerGestureRoute
                ) else {
                    recordSurfaceProofRefreshIgnoredDuringPointerGesture(
                        refresh,
                        resolvedAdapterID:
                            candidate.runtimeAdapterID,
                        pointerGestureRoute:
                            pointerGestureRoute
                    )
                    return
                }
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.pointerRoute.postHostActivationAuthorized",
                    appBundleId:
                        refresh.targetBundleId,
                    fields: [
                        "pointerAdapterID":
                            pointerGestureRoute
                                .adapterID,
                        "activationAdapterID":
                            candidate
                                .runtimeAdapterID,
                        "targetPid":
                            String(
                                pointerGestureRoute
                                    .targetProcessIdentifier
                            ),
                        "gestureIdentifier":
                            String(
                                pointerGestureRoute
                                    .gestureIdentifier
                            ),
                    ]
                )
            }

            if let currentActiveAdapterID =
                    activeAdapterID,
               currentActiveAdapterID !=
                    candidate.runtimeAdapterID,
               !canActivateAdapterForRefresh {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.surfaceProofRefresh.ignoredInactiveAdapter",
                    appBundleId: targetBundleId,
                    fields: [
                        "reason": refresh.reason.rawValue,
                        "targetBundleId": targetBundleId,
                        "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                        "allowsAdapterActivation": RuntimePipelineDiagnostics.bool(refresh.allowsAdapterActivation),
                        "activeAdapterID": currentActiveAdapterID,
                        "refreshAdapterID": candidate.runtimeAdapterID,
                    ]
                )
                return
            }

            let previousOwnership =
                activeAdapterOwnership
            switch activateAdapter(
                candidate.runtimeAdapterID,
                expectedRoutingGeneration:
                    selectionGeneration,
                postHostPointerGestureIdentifier:
                    postHostPointerGestureIdentifier(
                        authorizing: refresh
                    )
            ) {
            case .activated(let ownership):
                selectedRoute = (
                    adapter: candidate,
                    previousOwnership:
                        previousOwnership,
                    activatedOwnership:
                        ownership,
                    browserRouteSnapshot:
                        settledSelection
                            .browserRouteSnapshot
                )
                break selection
            case .retry:
                continue
            case .blockedByPointerGesture:
                return
            }
        }
        guard let selectedRoute else {
            return
        }
        let adapter = selectedRoute.adapter
        if pretypingRouteRetryCount > 0 {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.surfaceProofRefresh.noAdapterRetryRecovered",
                appBundleId: targetBundleId,
                fields: [
                    "attemptCount":
                        String(pretypingRouteRetryCount),
                    "adapterID": adapter.runtimeAdapterID,
                    "reason": routedRefresh.reason.rawValue,
                ]
            )
        }
        let activatedOwnership =
            selectedRoute.activatedOwnership
        if let previousAdapterOwnership =
                selectedRoute.previousOwnership,
           previousAdapterOwnership.adapterID !=
                adapter.runtimeAdapterID,
           adapters.contains(where: {
               $0.runtimeAdapterID ==
                   previousAdapterOwnership.adapterID
           }) {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.surfaceProofRefresh.adapterSwitched",
                fields: [
                    "previousAdapterID":
                        previousAdapterOwnership.adapterID,
                    "nextAdapterID": adapter.runtimeAdapterID,
                    "targetBundleId": targetBundleId,
                    "reason": refresh.reason.rawValue,
                ]
            )
            let resetContext = RuntimeResetContext(
                kind: .adapterSwitch(
                    nextAdapterID:
                        adapter.runtimeAdapterID
                ),
                diagnosticReason:
                    "surfaceProofRefreshAdapterSwitchedTo:\(adapter.runtimeAdapterID)"
            )
            // The previous adapter's reset remains retained by its per-adapter
            // operation gate. The newly activated adapter is independent.
            _ =
                beginAdapterReset(
                    ownership:
                        previousAdapterOwnership,
                    surfaceID: nil,
                    context: resetContext
                )
        }

        guard activeAdapterOwnership ==
                activatedOwnership else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.surfaceProofRefresh.ignored",
                appBundleId: targetBundleId,
                fields: [
                    "reason": refresh.reason.rawValue,
                    "targetBundleId": targetBundleId,
                    "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                    "ignoredReason": "adapterSuperseded",
                    "adapterID": adapter.runtimeAdapterID,
                    "activeAdapterID": activeAdapterID ?? "nil",
                ]
            )
            return
        }

        bindBrowserHostObservation(
            selectedRoute
                .browserRouteSnapshot,
            to: adapter
        )
        await adapter.refreshSurfaceProof(routedRefresh)
    }

    private func pretypingRouteAcquisitionRetryDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh,
        selection: SettledAdapterSelection
    ) -> UInt64? {
        guard refresh.isPretypingSurfaceAcquisition,
              refresh.reason == .appSwitch,
              refresh.targetProcessIdentifier != nil,
              pointerGestureRoute == nil else {
            return nil
        }
        guard selection.pretypingRouteAcquisitionState ==
                .transientlyUnavailable else {
            return nil
        }
        let delay = adapters.reduce(UInt64(0)) {
            currentDelay,
            adapter in
            guard adapter.supportsPretypingSurfaceAcquisition,
                  adapter.canHandle(
                      targetBundleId:
                        refresh.targetBundleId ?? ""
                  ) else {
                return currentDelay
            }
            return max(
                currentDelay,
                adapter
                    .pretypingRouteAcquisitionRetryDelayNanoseconds(
                        for: refresh
                    )
            )
        }
        return delay > 0 ? delay : nil
    }

    private func recordSurfaceProofRefreshIgnoredDuringPointerGesture(
        _ refresh: RuntimeSurfaceProofRefresh,
        resolvedAdapterID: String?,
        pointerGestureRoute: PointerGestureRoute
    ) {
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.surfaceProofRefresh.ignoredDuringPointerGesture",
            appBundleId: refresh.targetBundleId,
            fields: [
                "reason": refresh.reason.rawValue,
                "targetBundleId":
                    refresh.targetBundleId ?? "nil",
                "targetPid":
                    refresh.targetProcessIdentifier
                        .map(String.init) ?? "nil",
                "resolvedAdapterID":
                    resolvedAdapterID ?? "nil",
                "pointerAdapterID":
                    pointerGestureRoute.adapterID,
                "pointerTargetBundleId":
                    pointerGestureRoute.targetBundleId,
                "pointerTargetPid":
                    String(
                        pointerGestureRoute
                            .targetProcessIdentifier
                    ),
                "pointerGestureIdentifier":
                    String(
                        pointerGestureRoute
                            .gestureIdentifier
                    ),
            ]
        )
    }

    private func postHostRefreshMayCrossPointerDeliveryRoute(
        _ refresh: RuntimeSurfaceProofRefresh,
        to activationAdapterID: String,
        pointerGestureRoute: PointerGestureRoute
    ) -> Bool {
        guard postHostPointerGestureIdentifier(
            authorizing: refresh
        ) == pointerGestureRoute.gestureIdentifier,
              refresh.targetBundleId ==
                pointerGestureRoute.targetBundleId,
              refresh.targetProcessIdentifier ==
                pointerGestureRoute
                    .targetProcessIdentifier,
              isBrowserRoutingAdapter(
                  pointerGestureRoute.adapterID
              ),
              isBrowserRoutingAdapter(
                  activationAdapterID
              ) else {
            return false
        }
        return true
    }

    private func retirePostHostActivationWhilePreservingPointerDelivery(
        _ refresh: RuntimeSurfaceProofRefresh,
        browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot?,
        browserRouteResolution:
            BrowserRouteResolution?,
        pointerGestureRoute: PointerGestureRoute
    ) async -> Bool {
        guard postHostPointerGestureIdentifier(
            authorizing: refresh
        ) == pointerGestureRoute.gestureIdentifier,
              refresh.targetBundleId ==
                pointerGestureRoute.targetBundleId,
              refresh.targetProcessIdentifier ==
                pointerGestureRoute
                    .targetProcessIdentifier,
              isBrowserRoutingAdapter(
                  pointerGestureRoute.adapterID
              ) else {
            return false
        }

        tabCaptureGate.activatePublisher(nil)
        if case .unavailable(let unavailableReason) =
                browserRouteResolution,
           let browserRouteSnapshot,
           canRetainActiveBrowserRoute(
               afterUnavailable:
                    browserRouteSnapshot,
               targetBundleId:
                    refresh.targetBundleId,
               targetProcessIdentifier:
                    refresh.targetProcessIdentifier
           ) {
            // The route read failed, so nothing may be republished. The exact
            // process launch and focus identities still match the retained
            // observation, however, so destroying product context would turn
            // a transient host-read failure into user-visible context churn.
            suspendActiveBrowserHostPublication()
            await clearActiveAdapterPhysicalSuggestion()
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.pointerRoute.postHostObservationUnavailableRetained",
                appBundleId:
                    refresh.targetBundleId,
                fields: [
                    "adapterID":
                        activeAdapterID ?? "nil",
                    "targetPid":
                        String(
                            pointerGestureRoute
                                .targetProcessIdentifier
                        ),
                    "gestureIdentifier":
                        String(
                            pointerGestureRoute
                                .gestureIdentifier
                        ),
                    "unavailableReason":
                        unavailableReason.rawValue,
                ]
            )
            return true
        }

        // Positive unsupported route truth, or unavailable evidence that
        // cannot be tied to the retained process launch and focus, retires
        // semantic activation. The captured physical route itself remains
        // pinned through drag/up.
        let retiredOwnership =
            activeAdapterOwnership
        activeAdapterOwnership = nil
        focusBoundaryPreviousAdapterOwnership = nil
        clearActiveBrowserHostObservation()
        _ = advanceRoutingGeneration()
        if let retiredOwnership {
            _ = beginAdapterReset(
                ownership: retiredOwnership,
                surfaceID: nil,
                context: RuntimeResetContext(
                    kind: .targetUnavailable,
                    diagnosticReason:
                        "postHostBrowserRouteRetired"
                )
            )
        }
        let retirementReason: String
        switch browserRouteResolution {
        case .unsupported:
            retirementReason = "routeUnsupported"
        case .unavailable(let reason):
            retirementReason =
                "observationUnavailable:\(reason.rawValue)"
        case .available:
            retirementReason = "routeUnsupported"
        case nil:
            retirementReason = "routeEvidenceMissing"
        }
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.pointerRoute.postHostActivationRetired",
            appBundleId: refresh.targetBundleId,
            fields: [
                "previousAdapterID":
                    pointerGestureRoute.adapterID,
                "targetPid":
                    String(
                        pointerGestureRoute
                            .targetProcessIdentifier
                    ),
                "gestureIdentifier":
                    String(
                        pointerGestureRoute
                            .gestureIdentifier
                    ),
                "reason":
                    retirementReason,
            ]
        )
        return true
    }

    private func retainActiveBrowserRouteIfUnavailable(
        _ selection: SettledAdapterSelection,
        targetBundleId: String,
        targetProcessIdentifier: pid_t?,
        lifecycle: String
    ) async -> Bool {
        guard case .unavailable(let unavailableReason) =
                selection.browserRouteResolution,
              let browserRouteSnapshot =
                selection.browserRouteSnapshot,
              canRetainActiveBrowserRoute(
                  afterUnavailable:
                    browserRouteSnapshot,
                  targetBundleId:
                    targetBundleId,
                  targetProcessIdentifier:
                    targetProcessIdentifier
              ) else {
            return false
        }
        tabCaptureGate.activatePublisher(nil)
        suspendActiveBrowserHostPublication()
        cancelPendingWork(
            for: Set(
                [activeAdapterID].compactMap { $0 }
            ),
            context: RuntimeResetContext(
                kind: .targetUnavailable,
                diagnosticReason:
                    "browserObservationUnavailableRetained:\(lifecycle)"
            )
        )
        await clearActiveAdapterPhysicalSuggestion()
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.browserObservationUnavailable.retained",
            appBundleId: targetBundleId,
            fields: [
                "adapterID":
                    activeAdapterID ?? "nil",
                "targetPid":
                    targetProcessIdentifier
                        .map(String.init) ?? "nil",
                "lifecycle": lifecycle,
                "unavailableReason":
                    unavailableReason.rawValue,
            ]
        )
        return true
    }

    private func canRetainActiveBrowserRoute(
        afterUnavailable browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?
    ) -> Bool {
        guard let activeAdapterOwnership,
              isBrowserRoutingAdapter(
                  activeAdapterOwnership.adapterID
              ),
              let activeBrowserRouteSnapshot,
              targetBundleId ==
                activeBrowserRouteSnapshot
                    .targetBundleId,
              targetProcessIdentifier ==
                activeBrowserRouteSnapshot
                    .processIdentifier,
              browserRouteSnapshot
                .hasSameHostIdentity(
                    as:
                        activeBrowserRouteSnapshot
                ) else {
            return false
        }
        return true
    }

    private func browserRouteResolutionDiagnosticValue(
        _ resolution: BrowserRouteResolution?
    ) -> String {
        switch resolution {
        case .available:
            return "available"
        case .unsupported:
            return "unsupported"
        case .unavailable(let reason):
            return "unavailable:\(reason.rawValue)"
        case nil:
            return "notBrowserRouted"
        }
    }

    private func clearActiveAdapterPhysicalSuggestion() async {
        guard let activeAdapterID,
              let adapter = adapters.first(
                  where: {
                      $0.runtimeAdapterID ==
                        activeAdapterID
                  }
              ) else {
            return
        }
        _ = await adapter.clearPhysicalSuggestionDisplay()
    }

    private func postHostPointerGestureIdentifier(
        authorizing refresh:
            RuntimeSurfaceProofRefresh
    ) -> UInt64? {
        guard refresh.reason == .mouseFocusChanged,
              case .pointerHostDelivery(
                let gestureIdentifier
              ) = refresh.origin,
              gestureIdentifier > 0 else {
            return nil
        }
        return gestureIdentifier
    }

    private func isBrowserRoutingAdapter(
        _ adapterID: String
    ) -> Bool {
        adapters.contains {
            $0.runtimeAdapterID == adapterID &&
                $0 is any RuntimeBrowserRoutingAdapter
        }
    }

    public func cancelActivePendingWork(reason: String) {
        cancelActivePendingWork(
            context: .legacy(reason)
        )
    }

    public func cancelActivePendingWork(
        context: RuntimeResetContext
    ) {
        let effectiveContext =
            resetContextPreservingCurrentPointerRoute(
                context
            )
        let cancellationOwnerships:
            Set<RuntimeResetOwnership>
        if preservesPointerGesture(
            during: effectiveContext
        ) {
            cancellationOwnerships =
                adapterOwnershipsOwnedByPreservingReset(
                    effectiveContext
                )
        } else {
            cancellationOwnerships =
                ownedAdapterOwnerships
        }
        cancelPendingWork(
            for: adapterIDs(
                ownedBy: cancellationOwnerships
            ),
            context: effectiveContext
        )
    }

    private func cancelPendingWork(
        for cancellationAdapterIDs: Set<String>,
        context: RuntimeResetContext
    ) {
        for cancellationAdapterID in
            cancellationAdapterIDs {
            guard let adapter = adapters.first(where: {
                $0.runtimeAdapterID ==
                    cancellationAdapterID
            }) else {
                continue
            }
            adapter.cancelPendingWork(
                context: context
            )
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.pendingWork.cancelled",
                fields: [
                    "reason":
                        context.diagnosticReason,
                    "activeAdapterID":
                        activeAdapterID ?? "nil",
                    "cancellationAdapterID":
                        cancellationAdapterID,
                    "cancellationAdapterCount":
                        String(
                            cancellationAdapterIDs
                                .count
                        ),
                ]
            )
        }
    }

    private func adapter(
        for event: KeystrokeEvent,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot?
    ) -> (any RuntimeAdapter)? {
        let bundleMatches = adapters.filter {
            $0.canHandle(targetBundleId: targetBundleId)
        }
        return adapter(
            targetBundleId: targetBundleId,
            bundleMatches: bundleMatches,
            routingDecision: { adapter in
                if let browserAdapter =
                        adapter as?
                            any RuntimeBrowserRoutingAdapter {
                    guard let browserRouteSnapshot else {
                        return .skip
                    }
                    return browserAdapter.routingDecision(
                        for: event,
                        targetBundleId: targetBundleId,
                        browserRouteSnapshot: browserRouteSnapshot
                    )
                }
                return adapter.routingDecision(
                    for: event,
                    targetBundleId: targetBundleId
                )
            }
        )
    }

    private func adapter(
        for observation: PointerEventObservation,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot?
    ) -> (any RuntimeAdapter)? {
        let bundleMatches = adapters.filter {
            $0.canHandle(targetBundleId: targetBundleId)
        }
        return adapter(
            targetBundleId: targetBundleId,
            bundleMatches: bundleMatches,
            routingDecision: { adapter in
                if let browserAdapter =
                        adapter as?
                            any RuntimeBrowserRoutingAdapter {
                    guard let browserRouteSnapshot else {
                        return .skip
                    }
                    return browserAdapter.routingDecision(
                        for: observation,
                        targetBundleId: targetBundleId,
                        browserRouteSnapshot:
                            browserRouteSnapshot
                    )
                }
                return adapter.routingDecision(
                    for: observation,
                    targetBundleId: targetBundleId
                )
            }
        )
    }

    private func adapter(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot?
    ) -> (any RuntimeAdapter)? {
        let bundleMatches = adapters.filter {
            $0.canHandle(targetBundleId: targetBundleId)
        }
        return adapter(
            targetBundleId: targetBundleId,
            bundleMatches: bundleMatches,
            routingDecision: { adapter in
                guard !refresh.isPretypingSurfaceAcquisition ||
                        adapter.supportsPretypingSurfaceAcquisition else {
                    return .skip
                }
                if let browserAdapter =
                        adapter as?
                            any RuntimeBrowserRoutingAdapter {
                    guard let browserRouteSnapshot else {
                        return .skip
                    }
                    return browserAdapter.routingDecision(
                        for: refresh,
                        targetBundleId: targetBundleId,
                        browserRouteSnapshot: browserRouteSnapshot
                    )
                }
                return adapter.routingDecision(
                    for: refresh,
                    targetBundleId: targetBundleId
                )
            }
        )
    }

    private func settledAdapter(
        for event: KeystrokeEvent,
        targetBundleId: String
    ) async -> SettledAdapterSelection {
        let browserRouteSnapshot =
            browserRouteSnapshotForDraftInput(
                processIdentifier:
                    event.targetProcessIdentifier,
                targetBundleId: targetBundleId
            )
        if let browserRouteSnapshot,
           case .unavailable(let reason) =
                browserRouteSnapshot
                    .availability {
            return SettledAdapterSelection(
                adapter: nil,
                browserRouteSnapshot:
                    browserRouteSnapshot,
                browserRouteResolution:
                    .unavailable(reason)
            )
        }
        while true {
            guard let candidate = adapter(
                for: event,
                targetBundleId: targetBundleId,
                browserRouteSnapshot:
                    browserRouteSnapshot
            ) else {
                return SettledAdapterSelection(
                    adapter: nil,
                    browserRouteSnapshot:
                        browserRouteSnapshot,
                    browserRouteResolution:
                        browserRouteSnapshot == nil
                            ? nil
                            : .unsupported
                )
            }
            await waitForPendingResetOperations(
                for: candidate.runtimeAdapterID
            )
            guard let resolved = adapter(
                for: event,
                targetBundleId: targetBundleId,
                browserRouteSnapshot:
                    browserRouteSnapshot
            ) else {
                return SettledAdapterSelection(
                    adapter: nil,
                    browserRouteSnapshot:
                        browserRouteSnapshot,
                    browserRouteResolution:
                        browserRouteSnapshot == nil
                            ? nil
                            : .unsupported
                )
            }
            guard resolved.runtimeAdapterID ==
                    candidate.runtimeAdapterID else {
                continue
            }
            return SettledAdapterSelection(
                adapter: resolved,
                browserRouteSnapshot:
                    browserRouteSnapshot,
                browserRouteResolution:
                    browserRouteSnapshot == nil
                        ? nil
                        : .available
            )
        }
    }

    private func pretypingRouteAcquisitionState(
        for refresh: RuntimeSurfaceProofRefresh,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot?,
        browserRouteResolution: BrowserRouteResolution?
    ) -> RuntimePretypingRouteAcquisitionState {
        switch browserRouteResolution {
        case .available, .unavailable:
            return browserRouteSnapshot?
                .pretypingRouteAcquisitionState ??
                .definitivelyUnavailable
        case .unsupported:
            return .definitivelyUnavailable
        case nil:
            break
        }

        let states = adapters.compactMap {
            adapter -> RuntimePretypingRouteAcquisitionState? in
            guard adapter.supportsPretypingSurfaceAcquisition,
                  adapter.canHandle(
                    targetBundleId:
                        refresh.targetBundleId ?? ""
                  ) else {
                return nil
            }
            return adapter.pretypingRouteAcquisitionState(
                for: refresh
            )
        }
        if states.contains(.available) {
            return .available
        }
        if states.contains(.transientlyUnavailable) {
            return .transientlyUnavailable
        }
        if states.contains(.definitivelyUnavailable) {
            return .definitivelyUnavailable
        }
        return .notApplicable
    }

    private func settledAdapter(
        for observation: PointerEventObservation,
        targetBundleId: String
    ) async -> SettledAdapterSelection {
        let freshBrowserRouteSnapshot =
            browserRouteSnapshot(
                processIdentifier:
                    observation
                        .targetProcessIdentifier,
                targetBundleId: targetBundleId
            )
        let browserRouteResolution:
            BrowserRouteResolution?
        let browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot?
        if let freshBrowserRouteSnapshot,
           case .unavailable(let reason) =
                freshBrowserRouteSnapshot
                    .availability {
            browserRouteResolution =
                .unavailable(reason)
            if let activeBrowserRouteSnapshot,
               freshBrowserRouteSnapshot
                .hasSameHostIdentity(
                    as:
                        activeBrowserRouteSnapshot
                ) {
                browserRouteSnapshot =
                    activeBrowserRouteSnapshot
            } else {
                return SettledAdapterSelection(
                    adapter: nil,
                    browserRouteSnapshot:
                        freshBrowserRouteSnapshot,
                    browserRouteResolution:
                        browserRouteResolution
                )
            }
        } else {
            browserRouteResolution =
                freshBrowserRouteSnapshot == nil
                    ? nil
                    : .available
            browserRouteSnapshot =
                freshBrowserRouteSnapshot
        }
        while true {
            guard let candidate = adapter(
                for: observation,
                targetBundleId: targetBundleId,
                browserRouteSnapshot:
                    browserRouteSnapshot
            ) else {
                return SettledAdapterSelection(
                    adapter: nil,
                    browserRouteSnapshot:
                        browserRouteSnapshot,
                    browserRouteResolution:
                        browserRouteSnapshot == nil
                            ? nil
                            : .unsupported
                )
            }
            await waitForPendingResetOperations(
                for: candidate.runtimeAdapterID
            )
            guard let resolved = adapter(
                for: observation,
                targetBundleId: targetBundleId,
                browserRouteSnapshot:
                    browserRouteSnapshot
            ) else {
                return SettledAdapterSelection(
                    adapter: nil,
                    browserRouteSnapshot:
                        browserRouteSnapshot,
                    browserRouteResolution:
                        browserRouteSnapshot == nil
                            ? nil
                            : .unsupported
                )
            }
            guard resolved.runtimeAdapterID ==
                    candidate.runtimeAdapterID else {
                continue
            }
            return SettledAdapterSelection(
                adapter: resolved,
                browserRouteSnapshot:
                    browserRouteSnapshot,
                browserRouteResolution:
                    browserRouteResolution
            )
        }
    }

    private func settledAdapter(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String
    ) async -> SettledAdapterSelection {
        let browserRouteSnapshot =
            browserRouteSnapshot(
                processIdentifier:
                    refresh.targetProcessIdentifier,
                targetBundleId: targetBundleId
            )
        if let browserRouteSnapshot,
           case .unavailable(let reason) =
                browserRouteSnapshot
                    .availability {
            return SettledAdapterSelection(
                adapter: nil,
                browserRouteSnapshot:
                    browserRouteSnapshot,
                browserRouteResolution:
                    .unavailable(reason),
                pretypingRouteAcquisitionState:
                    browserRouteSnapshot
                        .pretypingRouteAcquisitionState
            )
        }
        while true {
            guard let candidate = adapter(
                for: refresh,
                targetBundleId: targetBundleId,
                browserRouteSnapshot:
                    browserRouteSnapshot
            ) else {
                return SettledAdapterSelection(
                    adapter: nil,
                    browserRouteSnapshot:
                        browserRouteSnapshot,
                    browserRouteResolution:
                        browserRouteSnapshot == nil
                            ? nil
                            : .unsupported,
                    pretypingRouteAcquisitionState:
                        pretypingRouteAcquisitionState(
                            for: refresh,
                            browserRouteSnapshot:
                                browserRouteSnapshot,
                            browserRouteResolution:
                                browserRouteSnapshot == nil
                                    ? nil
                                    : .unsupported
                        )
                )
            }
            await waitForPendingResetOperations(
                for: candidate.runtimeAdapterID
            )
            guard let resolved = adapter(
                for: refresh,
                targetBundleId: targetBundleId,
                browserRouteSnapshot:
                    browserRouteSnapshot
            ) else {
                return SettledAdapterSelection(
                    adapter: nil,
                    browserRouteSnapshot:
                        browserRouteSnapshot,
                    browserRouteResolution:
                        browserRouteSnapshot == nil
                            ? nil
                            : .unsupported,
                    pretypingRouteAcquisitionState:
                        pretypingRouteAcquisitionState(
                            for: refresh,
                            browserRouteSnapshot:
                                browserRouteSnapshot,
                            browserRouteResolution:
                                browserRouteSnapshot == nil
                                    ? nil
                                    : .unsupported
                        )
                )
            }
            guard resolved.runtimeAdapterID ==
                    candidate.runtimeAdapterID else {
                continue
            }
            return SettledAdapterSelection(
                adapter: resolved,
                browserRouteSnapshot:
                    browserRouteSnapshot,
                browserRouteResolution:
                    browserRouteSnapshot == nil
                        ? nil
                        : .available,
                pretypingRouteAcquisitionState:
                    .available
            )
        }
    }

    /// Reads browser route truth once for one ordered runtime observation.
    ///
    /// `settledAdapter` may evaluate routing before and after an adapter reset,
    /// but both passes belong to the same physical input or refresh. Reusing the
    /// immutable snapshot prevents duplicate host-route reads from producing
    /// different owners for that one observation.
    private func browserRouteSnapshot(
        processIdentifier: pid_t?,
        targetBundleId: String
    ) -> RuntimeBrowserRouteSnapshot? {
        guard let processIdentifier,
              adapters.contains(where: {
                  $0 is any RuntimeBrowserRoutingAdapter &&
                      $0.canHandle(
                          targetBundleId:
                              targetBundleId
                      )
              }) else {
            return nil
        }
        return RuntimeBrowserRouteSnapshotProvider.read(
            processIdentifier: processIdentifier,
            targetBundleId: targetBundleId
        )
    }

    /// Draft-local input inherits the last focus-scoped route proof. Explicit
    /// pointer/focus/surface lifecycles replace this observation instead of
    /// making every character pay for browser host traversal.
    private func browserRouteSnapshotForDraftInput(
        processIdentifier: pid_t?,
        targetBundleId: String
    ) -> RuntimeBrowserRouteSnapshot? {
        if let processIdentifier,
           let activeBrowserRouteSnapshot,
           !activeBrowserRoutePublicationIsSuspended,
           activeBrowserRouteSnapshot
            .processIdentifier ==
                processIdentifier,
           activeBrowserRouteSnapshot
            .targetBundleId ==
                targetBundleId,
           case .available =
                activeBrowserRouteSnapshot
                    .availability {
            return activeBrowserRouteSnapshot
        }
        return browserRouteSnapshot(
            processIdentifier:
                processIdentifier,
            targetBundleId: targetBundleId
        )
    }

    private func bindBrowserHostObservation(
        _ browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot?,
        to adapter: any RuntimeAdapter
    ) {
        guard let browserAdapter =
                adapter as?
                    any RuntimeBrowserRoutingAdapter,
              let browserRouteSnapshot,
              case .available =
                browserRouteSnapshot
                    .availability else {
            clearActiveBrowserHostObservation()
            return
        }
        for candidate in adapters
        where candidate.runtimeAdapterID !=
                browserAdapter.runtimeAdapterID {
            (
                candidate as?
                    any RuntimeBrowserRoutingAdapter
            )?.clearBrowserHostObservation()
        }
        browserAdapter.bindBrowserHostObservation(
            browserRouteSnapshot
        )
        activeBrowserRouteSnapshot =
            browserRouteSnapshot
        activeBrowserRoutePublicationIsSuspended =
            false
    }

    /// Capture-time pointer delivery may be routed before the host changes
    /// focus. Bind that physical owner without replacing the active semantic
    /// route unless they are the same adapter.
    private func bindPointerBrowserHostObservation(
        _ browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot?,
        to adapter: any RuntimeAdapter
    ) {
        guard let browserAdapter =
                adapter as?
                    any RuntimeBrowserRoutingAdapter,
              let browserRouteSnapshot,
              case .available =
                browserRouteSnapshot
                    .availability else {
            return
        }
        browserAdapter.bindBrowserHostObservation(
            browserRouteSnapshot
        )
        if activeAdapterID ==
                adapter.runtimeAdapterID {
            activeBrowserRouteSnapshot =
                browserRouteSnapshot
            activeBrowserRoutePublicationIsSuspended =
                false
        }
    }

    private func suspendActiveBrowserHostPublication() {
        guard activeBrowserRouteSnapshot != nil else {
            return
        }
        activeBrowserRoutePublicationIsSuspended =
            true
        for adapter in adapters {
            (
                adapter as?
                    any RuntimeBrowserRoutingAdapter
            )?.clearBrowserHostObservation()
        }
    }

    private func clearActiveBrowserHostObservation() {
        activeBrowserRouteSnapshot = nil
        activeBrowserRoutePublicationIsSuspended =
            false
        for adapter in adapters {
            (
                adapter as?
                    any RuntimeBrowserRoutingAdapter
            )?.clearBrowserHostObservation()
        }
    }

    private func adapter(
        targetBundleId: String,
        bundleMatches: [any RuntimeAdapter],
        routingDecision: (any RuntimeAdapter) -> RuntimeAdapterRoutingDecision
    ) -> (any RuntimeAdapter)? {
        guard !bundleMatches.isEmpty else { return nil }

        var handled: [any RuntimeAdapter] = []
        var deferred: [any RuntimeAdapter] = []
        var sawExplicitRouter = false
        for adapter in bundleMatches {
            switch routingDecision(adapter) {
            case .handle:
                handled.append(adapter)
            case .skip:
                sawExplicitRouter = true
            case .deferToBundleMatch:
                deferred.append(adapter)
            }
        }

        if handled.count == 1 {
            return handled[0]
        }
        if handled.count > 1 {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.adapterRouting.ambiguous",
                fields: [
                    "reason":
                        "multipleExplicitHandlers",
                    "targetBundleId":
                        targetBundleId,
                    "adapterCount":
                        String(handled.count),
                    "adapterIDs":
                        handled
                        .map(\.runtimeAdapterID)
                        .sorted()
                        .joined(separator: ","),
                ]
            )
            return nil
        }
        if sawExplicitRouter {
            return nil
        }
        if deferred.count > 1 {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.adapterRouting.ambiguous",
                fields: [
                    "reason":
                        "multipleBundleFallbacks",
                    "targetBundleId":
                        targetBundleId,
                    "adapterCount":
                        String(deferred.count),
                    "adapterIDs":
                        deferred
                        .map(\.runtimeAdapterID)
                        .sorted()
                        .joined(separator: ","),
                ]
            )
            return nil
        }
        return deferred.first
    }

    public func reset(surfaceID: String? = nil, reason: String = "resetRequested") async {
        await reset(
            surfaceID: surfaceID,
            context: .legacy(reason)
        )
    }

    public func reset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) async {
        await beginReset(
            surfaceID: surfaceID,
            context: context
        ).waitForCompletion()
    }

    public func beginReset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) -> RuntimeResetLease {
        let effectiveContext =
            resetContextPreservingCurrentPointerRoute(
                context
            )
        let preservesPointerGesture =
            preservesPointerGesture(
                during: effectiveContext
            )
        var ownershipsToReset:
            Set<RuntimeResetOwnership>
        if surfaceID != nil {
            ownershipsToReset = Set(
                [activeAdapterOwnership].compactMap { $0 }
            )
        } else if preservesPointerGesture {
            ownershipsToReset =
                adapterOwnershipsOwnedByPreservingReset(
                    effectiveContext
                )
        } else {
            ownershipsToReset =
                ownedAdapterOwnerships
        }
        if ownershipsToReset.isEmpty {
            ownershipsToReset = Set(
                adapters.map {
                    RuntimeResetOwnership(
                        adapterID:
                            $0.runtimeAdapterID,
                        generation: 0
                    )
                }
            )
        }
        cancelPendingWork(
            for: adapterIDs(
                ownedBy: ownershipsToReset
            ),
            context: effectiveContext
        )
        invalidateRoutingForReset(
            clearActiveAdapter: surfaceID == nil,
            preservePointerGesture:
                preservesPointerGesture
        )
        return makeResetOperation(
            ownerships: ownershipsToReset,
            surfaceID: surfaceID,
            context: effectiveContext
        )
    }

    private func browserOwnershipRetainedAcrossPointerFocusSettlement(
        _ context: RuntimeResetContext
    ) -> RuntimeResetOwnership? {
        guard case .focusBoundary(
            .mouseFocusChanged
        ) = context.kind,
              let pointerGestureRoute,
              isBrowserRoutingAdapter(
                  pointerGestureRoute.adapterID
              ),
              let activeAdapterOwnership,
              activeAdapterOwnership.adapterID ==
                pointerGestureRoute.adapterID,
              isBrowserRoutingAdapter(
                  activeAdapterOwnership.adapterID
              ),
              let activeBrowserRouteSnapshot,
              activeBrowserRouteSnapshot
                .processIdentifier ==
                pointerGestureRoute
                    .targetProcessIdentifier,
              activeBrowserRouteSnapshot
                .targetBundleId ==
                pointerGestureRoute
                    .targetBundleId else {
            return nil
        }
        return activeAdapterOwnership
    }

    public func resetActive(reason: String) async {
        await resetActive(context: .legacy(reason))
    }

    public func resetActive(
        context: RuntimeResetContext
    ) async {
        await beginActiveReset(
            context: context
        ).waitForCompletion()
    }

    public func beginActiveReset(
        context: RuntimeResetContext
    ) -> RuntimeResetLease {
        prepareActiveReset(
            context: context
        ).lease
    }

    public func beginActiveReset(
        context: RuntimeResetContext,
        extending resetLeases: [RuntimeResetLease]
    ) -> RuntimeResetLease {
        prepareActiveReset(
            context: context,
            extending: resetLeases
        ).lease
    }

    @discardableResult
    private func resetActiveAdapter(
        context: RuntimeResetContext
    ) async -> Bool {
        let prepared = prepareActiveReset(
            context: context
        )
        await prepared.lease.waitForCompletion()
        return prepared.didOwnAdapter
    }

    private func prepareActiveReset(
        context: RuntimeResetContext,
        extending resetLeases: [RuntimeResetLease] = []
    ) -> (
        lease: RuntimeResetLease,
        didOwnAdapter: Bool
    ) {
        let effectiveContext =
            resetContextPreservingCurrentPointerRoute(
                context
            )
        if let browserOwnership =
                browserOwnershipRetainedAcrossPointerFocusSettlement(
                    effectiveContext
                ) {
            let currentOwnerships:
                Set<RuntimeResetOwnership> = [
                    browserOwnership,
                ]
            let coveredOwnerships =
                resetLeases.reduce(
                    into:
                        Set<RuntimeResetOwnership>()
                ) {
                    result,
                    lease in
                    result.formUnion(
                        lease.coveredOwnerships
                    )
                }
            let uncoveredOwnerships =
                currentOwnerships.subtracting(
                    coveredOwnerships
                )
            let settlementContext =
                RuntimeResetContext(
                    kind:
                        effectiveContext.kind,
                    diagnosticReason:
                        "\(effectiveContext.diagnosticReason):retainUntilBrowserObservation"
                )
            cancelPendingWork(
                for: adapterIDs(
                    ownedBy:
                        uncoveredOwnerships
                ),
                context: settlementContext
            )
            focusBoundaryPreviousAdapterOwnership =
                browserOwnership
            // Invalidate in-flight publication while retaining the semantic
            // owner and its bound host proof. The following fresh browser
            // observation decides whether that context survives or retires.
            suspendActiveBrowserHostPublication()
            _ = advanceRoutingGeneration()
            tabCaptureGate.activatePublisher(nil)
            let clearLease =
                makePhysicalSuggestionClearOperation(
                    ownerships:
                        uncoveredOwnerships,
                    context:
                        settlementContext
                )
            return (
                lease:
                    RuntimeResetLease.joining(
                        resetLeases + [
                            clearLease,
                        ]
                    ),
                didOwnAdapter: true
            )
        }
        let preservesPointerGesture =
            preservesPointerGesture(
                during: effectiveContext
            )
        let currentOwnerships:
            Set<RuntimeResetOwnership>
        if preservesPointerGesture {
            currentOwnerships =
                adapterOwnershipsOwnedByPreservingReset(
                    effectiveContext
                )
            focusBoundaryPreviousAdapterOwnership =
                pointerGestureRoute?.ownership ??
                activeAdapterOwnership ??
                retainedPointerInteractionAdapterOwnership ??
                focusBoundaryPreviousAdapterOwnership
        } else {
            currentOwnerships =
                ownedAdapterOwnerships
            focusBoundaryPreviousAdapterOwnership = nil
        }
        let coveredOwnerships =
            resetLeases.reduce(
                into: Set<RuntimeResetOwnership>()
            ) {
                result,
                lease in
                result.formUnion(
                    lease.coveredOwnerships
                )
            }
        let uncoveredOwnerships =
            currentOwnerships.subtracting(
                coveredOwnerships
            )
        cancelPendingWork(
            for: adapterIDs(
                ownedBy: uncoveredOwnerships
            ),
            context: effectiveContext
        )
        invalidateRoutingForReset(
            clearActiveAdapter: true,
            preservePointerGesture:
                preservesPointerGesture
        )
        let extensionLease = makeResetOperation(
            ownerships: uncoveredOwnerships,
            surfaceID: nil,
            context: effectiveContext
        )
        return (
            lease: RuntimeResetLease.joining(
                resetLeases + [
                    extensionLease,
                ]
            ),
            didOwnAdapter: !currentOwnerships.isEmpty
        )
    }

    private func beginAdapterReset(
        ownership: RuntimeResetOwnership,
        surfaceID: String?,
        context: RuntimeResetContext
    ) -> RuntimeResetLease {
        let ownerships: Set<RuntimeResetOwnership> = [
            ownership,
        ]
        cancelPendingWork(
            for: [ownership.adapterID],
            context: context
        )
        return makeResetOperation(
            ownerships: ownerships,
            surfaceID: surfaceID,
            context: context
        )
    }

    private func makeResetOperation(
        ownerships: Set<RuntimeResetOwnership>,
        surfaceID: String?,
        context: RuntimeResetContext
    ) -> RuntimeResetLease {
        let adapterIDs = adapterIDs(
            ownedBy: ownerships
        )
        var adapterResetTasks: [Task<Void, Never>] =
            []
        for adapterID in adapterIDs.sorted() {
            let identifier =
                nextResetOperationIdentifier
            nextResetOperationIdentifier &+= 1
            let predecessorTasks =
                pendingResetOperationIDsByAdapter[
                    adapterID,
                    default: []
                ]
                .sorted()
                .compactMap {
                    pendingResetOperations[$0]?.task
                }
            let task = Task {
                @MainActor [weak self] in
                for predecessorTask in
                    predecessorTasks {
                    await predecessorTask.value
                }
                guard let self else { return }
                defer {
                    self.finishResetOperation(
                        identifier: identifier,
                        adapterIDs: [adapterID]
                    )
                }
                guard let adapter =
                        self.adapters.first(
                            where: {
                                $0.runtimeAdapterID ==
                                    adapterID
                            }
                        ) else {
                    return
                }
                await adapter.reset(
                    surfaceID: surfaceID,
                    context: context
                )
            }
            pendingResetOperations[identifier] =
                PendingResetOperation(
                    task: task
                )
            pendingResetOperationIDsByAdapter[
                adapterID,
                default: []
            ].insert(identifier)
            adapterResetTasks.append(task)
        }
        let completion = Task {
            for task in adapterResetTasks {
                await task.value
            }
        }
        return RuntimeResetLease(
            completion: completion,
            coveredOwnerships: ownerships
        )
    }

    private func makePhysicalSuggestionClearOperation(
        ownerships: Set<RuntimeResetOwnership>,
        context: RuntimeResetContext
    ) -> RuntimeResetLease {
        let adapterIDs = adapterIDs(
            ownedBy: ownerships
        )
        var clearTasks: [Task<Void, Never>] =
            []
        for adapterID in adapterIDs.sorted() {
            let identifier =
                nextResetOperationIdentifier
            nextResetOperationIdentifier &+= 1
            let predecessorTasks =
                pendingResetOperationIDsByAdapter[
                    adapterID,
                    default: []
                ]
                .sorted()
                .compactMap {
                    pendingResetOperations[$0]?.task
                }
            let task = Task {
                @MainActor [weak self] in
                for predecessorTask in
                    predecessorTasks {
                    await predecessorTask.value
                }
                guard let self else { return }
                defer {
                    self.finishResetOperation(
                        identifier: identifier,
                        adapterIDs: [adapterID]
                    )
                }
                guard let adapter =
                        self.adapters.first(
                            where: {
                                $0.runtimeAdapterID ==
                                    adapterID
                            }
                        ) else {
                    return
                }
                let settlement =
                    await adapter
                        .clearPhysicalSuggestionDisplay()
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.pointerFocusSettlement.physicalSuggestionCleared",
                    fields: [
                        "adapterID": adapterID,
                        "reason":
                            context.diagnosticReason,
                        "settlement":
                            settlement.rawValue,
                    ]
                )
            }
            pendingResetOperations[identifier] =
                PendingResetOperation(
                    task: task
                )
            pendingResetOperationIDsByAdapter[
                adapterID,
                default: []
            ].insert(identifier)
            clearTasks.append(task)
        }
        let completion = Task {
            for task in clearTasks {
                await task.value
            }
        }
        return RuntimeResetLease(
            completion: completion,
            coveredOwnerships: ownerships
        )
    }

    private func finishResetOperation(
        identifier: UInt64,
        adapterIDs: Set<String>
    ) {
        pendingResetOperations.removeValue(
            forKey: identifier
        )
        for adapterID in adapterIDs {
            pendingResetOperationIDsByAdapter[
                adapterID
            ]?.remove(identifier)
            if pendingResetOperationIDsByAdapter[
                adapterID
            ]?.isEmpty == true {
                pendingResetOperationIDsByAdapter
                    .removeValue(forKey: adapterID)
            }
        }
    }

    private func waitForPendingResetOperations(
        for adapterID: String
    ) async {
        while true {
            let operationIDs =
                pendingResetOperationIDsByAdapter[
                    adapterID,
                    default: []
                ].sorted()
            guard !operationIDs.isEmpty else {
                return
            }
            let tasks = operationIDs.compactMap {
                pendingResetOperations[$0]?.task
            }
            guard !tasks.isEmpty else {
                return
            }
            for task in tasks {
                await task.value
            }
        }
    }

    private func hasPendingResetOperation(
        for adapterID: String
    ) -> Bool {
        !(pendingResetOperationIDsByAdapter[
            adapterID
        ]?.isEmpty ?? true)
    }

    private func activateAdapter(
        _ adapterID: String,
        expectedRoutingGeneration: UInt64,
        postHostPointerGestureIdentifier:
            UInt64? = nil
    ) -> AdapterActivationResult {
        guard routingGeneration ==
                expectedRoutingGeneration,
              !hasPendingResetOperation(
                  for: adapterID
              ) else {
            return .retry
        }
        if let pointerGestureRoute,
           pointerGestureRoute.adapterID !=
                adapterID {
            guard postHostPointerGestureIdentifier ==
                    pointerGestureRoute
                        .gestureIdentifier else {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.adapter.activationIgnoredDuringPointerGesture",
                    fields: [
                        "requestedAdapterID": adapterID,
                        "pointerAdapterID":
                            pointerGestureRoute.adapterID,
                        "pointerTargetBundleId":
                            pointerGestureRoute
                                .targetBundleId,
                        "pointerGestureIdentifier":
                            String(
                                pointerGestureRoute
                                    .gestureIdentifier
                        ),
                    ]
                )
                return .blockedByPointerGesture
            }
        }
        cancelPriorPointerAdapterState(
            nextAdapterID: adapterID,
            diagnosticReason:
                "focusBoundaryActivated:\(adapterID)"
        )
        // Adapter identity alone is not an ownership generation. A new
        // physical input can reacquire the same adapter after an earlier
        // reset lease, so every activation advances routing ownership.
        let ownership = RuntimeResetOwnership(
            adapterID: adapterID,
            generation: advanceRoutingGeneration()
        )
        activeAdapterOwnership = ownership
        tabCaptureGate.activatePublisher(adapterID)
        return .activated(ownership)
    }

    @discardableResult
    private func invalidateRoutingForReset(
        clearActiveAdapter: Bool,
        preservePointerGesture: Bool = false
    ) -> UInt64 {
        let invalidationGeneration =
            advanceRoutingGeneration()
        if !preservePointerGesture {
            clearPointerGestureRoute()
            focusBoundaryPreviousAdapterOwnership =
                nil
            retainedPointerInteractionAdapterOwnership =
                nil
        }
        if clearActiveAdapter {
            activeAdapterOwnership = nil
            tabCaptureGate.activatePublisher(
                preservePointerGesture
                    ? pointerGestureRoute?.adapterID
                    : nil
            )
        }
        return invalidationGeneration
    }

    @discardableResult
    private func advanceRoutingGeneration() -> UInt64 {
        routingGeneration &+= 1
        if routingGeneration == 0 {
            routingGeneration = 1
        }
        return routingGeneration
    }

    private func preservesPointerGesture(
        during context: RuntimeResetContext
    ) -> Bool {
        switch context.kind {
        case .focusBoundary(.mouseFocusChanged):
            return true
        case .focusBoundary(
            .appSwitchWithinPointerGesture(
                let gestureIdentifier
            )
        ):
            return pointerGestureRoute?
                .gestureIdentifier ==
                gestureIdentifier
        case .focusBoundary(
            .pointerDrag(let gestureIdentifier)
        ):
            return pointerGestureRoute?
                .gestureIdentifier ==
                gestureIdentifier
        case .requested,
             .focusBoundary(.appSwitch),
             .focusBoundary(
                .pointerCaptureCancelled
             ),
             .adapterSwitch,
             .targetUnavailable,
             .other:
            return false
        }
    }

    private func adapterOwnershipsOwnedByPreservingReset(
        _ context: RuntimeResetContext
    ) -> Set<RuntimeResetOwnership> {
        switch context.kind {
        case .focusBoundary(
            .pointerDrag(let gestureIdentifier)
        ):
            guard pointerGestureRoute?
                    .gestureIdentifier ==
                    gestureIdentifier else {
                return []
            }
            // The route owns the new gesture, while activeAdapterID may still
            // own a physically rendered surface from the preceding route.
            // Reset both before clearing active identity; only the exact route
            // adapter can preserve gesture state under this typed context.
            return Set(
                [
                    activeAdapterOwnership,
                    pointerGestureRoute?.ownership,
                ].compactMap { $0 }
            )

        case .focusBoundary(
            .appSwitchWithinPointerGesture(
                let gestureIdentifier
            )
        ):
            guard pointerGestureRoute?
                    .gestureIdentifier ==
                    gestureIdentifier else {
                return []
            }
            // Reset the adapter that owned runtime before activation while
            // retaining the exact pointer route into the newly activated app.
            return Set(
                [
                    activeAdapterOwnership ??
                        pointerGestureRoute?.ownership,
                ].compactMap { $0 }
            )

        case .focusBoundary(.mouseFocusChanged):
            return Set(
                [
                    activeAdapterOwnership ??
                        pointerGestureRoute?.ownership ??
                        retainedPointerInteractionAdapterOwnership ??
                        focusBoundaryPreviousAdapterOwnership,
                ].compactMap { $0 }
            )

        case .requested,
             .focusBoundary(.appSwitch),
             .focusBoundary(
                .pointerCaptureCancelled
             ),
             .adapterSwitch,
             .targetUnavailable,
             .other:
            return []
        }
    }

    private func resetContextPreservingCurrentPointerRoute(
        _ context: RuntimeResetContext
    ) -> RuntimeResetContext {
        guard case .focusBoundary(.appSwitch) =
                context.kind,
              let gestureIdentifier =
                pointerGestureRoute?
                    .gestureIdentifier else {
            return context
        }
        return RuntimeResetContext(
            kind: .focusBoundary(
                .appSwitchWithinPointerGesture(
                    gestureIdentifier:
                        gestureIdentifier
                )
            ),
            diagnosticReason:
                context.diagnosticReason
        )
    }

    private func clearPointerGestureRoute() {
        pointerGestureRoute = nil
        pendingPointerRouteTarget = nil
    }

    private func invalidatePointerGestureRoute(
        _ route: PointerGestureRoute,
        reason: String
    ) {
        guard pointerGestureRoute?.ownership == route.ownership,
              pointerGestureRoute?.gestureIdentifier ==
                route.gestureIdentifier else {
            return
        }
        cancelPriorPointerAdapterState(
            nextAdapterID: nil,
            diagnosticReason: reason
        )
        clearPointerGestureRoute()
    }

    private var ownedAdapterOwnerships:
        Set<RuntimeResetOwnership> {
        Set(
            [
                activeAdapterOwnership,
                pointerGestureRoute?.ownership,
                retainedPointerInteractionAdapterOwnership,
                focusBoundaryPreviousAdapterOwnership,
            ].compactMap { $0 }
        )
    }

    private func adapterIDs(
        ownedBy ownerships:
            Set<RuntimeResetOwnership>
    ) -> Set<String> {
        Set(ownerships.map(\.adapterID))
    }

    private func cancelPriorPointerAdapterState(
        nextAdapterID: String?,
        diagnosticReason: String
    ) {
        let previousAdapterIDs = adapterIDs(
            ownedBy: Set(
            [
                activeAdapterOwnership,
                focusBoundaryPreviousAdapterOwnership,
                retainedPointerInteractionAdapterOwnership,
            ].compactMap { $0 }
            )
        )
        defer {
            focusBoundaryPreviousAdapterOwnership =
                nil
            retainedPointerInteractionAdapterOwnership =
                nil
        }
        let context: RuntimeResetContext
        if let nextAdapterID {
            context = RuntimeResetContext(
                kind: .adapterSwitch(
                    nextAdapterID: nextAdapterID
                ),
                diagnosticReason: diagnosticReason
            )
        } else {
            context = RuntimeResetContext(
                kind: .targetUnavailable,
                diagnosticReason: diagnosticReason
            )
        }
        for previousAdapterID in previousAdapterIDs
        where previousAdapterID != nextAdapterID {
            guard let previousAdapter = adapters.first(
                where: {
                    $0.runtimeAdapterID ==
                        previousAdapterID
                }
            ) else {
                continue
            }
            previousAdapter.cancelPendingWork(
                context: context
            )
        }
    }

    private func recordResetSuperseded(reason: String, surfaceID: String?) {
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.reset.superseded",
            appBundleId: nil,
            fields: [
                "reason": reason,
                "surfaceID": surfaceID ?? "nil",
                "activeAdapterID": activeAdapterID ?? "nil",
                "routingGeneration": String(routingGeneration),
            ]
        )
    }
}
