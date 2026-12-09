import ApplicationServices
import Darwin
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class CodexRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "codex.nativeMac"

    public var protectedInteractionTargetProcessIdentifier: pid_t? {
        interactionSurfaceSession
            .protectedInteractionTargetProcessIdentifier
    }

    private let runtime: NativeAppRuntimeAdapter<CodexSurfaceProductContract>
    private let routeResolver: OpenAIDesktopRuntimeRouteResolver
    private let interactionSurfaceSession:
        CodexNativeMacInteractionSurfaceSession
    private var annotationActivationContextBoundaryIdentifier: UInt64?
    /// Capture-time focus generation that owns the annotation popup. It stays
    /// alive after pretyping refresh completes so a key physically captured
    /// before the Add-to-chat click cannot project into the new editor.
    private var annotationWritingFocusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot?
    private var annotationSelectionOwnershipGeneration: UInt64 = 1
    private var annotationContextTransitionStartTask:
        Task<Void, Never>?
    private var annotationContextTransitionStartGeneration:
        UInt64 = 1
    private var annotationContextTransitionStartGestureIdentifier:
        UInt64?
    private static let adapterID = "codex.nativeMac"
    static let defaultRefreshDelayNanoseconds: UInt64 = 0
    static let firstSurfaceAcquisitionRetryLimit: Int = 2

    convenience init(
        codexPipeline: CodexPipeline,
        codexSurfaceAdapter:
            CodexNativeMacSurfaceAdapter? = nil,
        tabCaptureGate: RuntimeTabCaptureGate,
        codexRootProvider:
            @escaping @MainActor (pid_t) -> AXUIElement?,
        codexContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<CodexSurfaceProductContract>?)? = nil,
        codexSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        routeResolver: OpenAIDesktopRuntimeRouteResolver,
        refreshDelayNanoseconds: UInt64 = CodexRuntimeAdapter.defaultRefreshDelayNanoseconds,
        firstSurfaceAcquisitionRetryLimit: Int = CodexRuntimeAdapter.firstSurfaceAcquisitionRetryLimit,
        responseSelectionStore:
            CodexResponseSelectionCaptureStore =
                CodexResponseSelectionCaptureStore()
    ) {
        let resolvedSurfaceAdapter =
            codexSurfaceAdapter.map {
                $0.withResponseSelectionStore(
                    responseSelectionStore
                )
            } ??
            CodexNativeMacSurfaceAdapter(
                responseSelectionStore:
                    responseSelectionStore
            )
        let resolvedContractsReader:
            @MainActor (AXUIElement?, UInt64) ->
                SurfaceContracts<CodexSurfaceProductContract>? =
            codexContractsReader ?? { root, revisionId in
                resolvedSurfaceAdapter.surfaceContracts(
                    from: root,
                    revisionId: revisionId
                )
            }
        let resolvedAsyncContractsReader:
            (@MainActor (AXUIElement?, UInt64) async ->
                SurfaceContracts<CodexSurfaceProductContract>?)?
        if codexContractsReader == nil {
            resolvedAsyncContractsReader = {
                @MainActor root, revisionId in
                await resolvedSurfaceAdapter
                    .surfaceContractsOffMain(
                        from: root,
                        revisionId: revisionId
                    )
            }
        } else {
            resolvedAsyncContractsReader = nil
        }
        self.init(
            codexPipeline: codexPipeline,
            tabCaptureGate: tabCaptureGate,
            codexRootProvider: codexRootProvider,
            codexContractsReader: resolvedContractsReader,
            codexAsyncContractsReader:
                resolvedAsyncContractsReader,
            codexSuggestionSurfaceReader: codexSuggestionSurfaceReader ?? { root, revisionId in
                resolvedSurfaceAdapter.suggestionSurfaceState(
                    from: root,
                    revisionId: revisionId
                )
            },
            activeProcessDidChange: nil,
            routeResolver: routeResolver,
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit,
            responseSelectionStore: responseSelectionStore
        )
    }

    private init(
        codexPipeline: CodexPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        codexRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        codexContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<CodexSurfaceProductContract>?,
        codexAsyncContractsReader:
            (@MainActor (AXUIElement?, UInt64) async ->
                SurfaceContracts<CodexSurfaceProductContract>?)?,
        codexSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        activeProcessDidChange:
            (@MainActor (pid_t?) -> Void)?,
        routeResolver: OpenAIDesktopRuntimeRouteResolver,
        refreshDelayNanoseconds: UInt64,
        firstSurfaceAcquisitionRetryLimit: Int,
        responseSelectionStore: CodexResponseSelectionCaptureStore
    ) {
        self.routeResolver = routeResolver
        self.interactionSurfaceSession =
            CodexNativeMacInteractionSurfaceSession(
                rootProvider: codexRootProvider,
                responseSelectionStore:
                    responseSelectionStore
            )
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            diagnosticNamespace: "codex",
            pipeline: codexPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: codexRootProvider,
            contractsReader: codexContractsReader,
            contractsAsyncReader:
                codexAsyncContractsReader,
            suggestionSurfaceReader: codexSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                AgentChatPipelineSupport.productSurfaceHandoffFields(
                    product: contracts.product,
                    surface: contracts.suggestionSurface
                )
            },
            activeProcessDidChange:
                activeProcessDidChange,
            unsupportedTextMutationBoundary: { _ in false },
            unsupportedProjectionBehavior: { _ in
                .invalidateSurface
            },
            projectEnterAsNewline: NativeAppEnterProjectionPolicy.modifiedEnterInsertsNewline,
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
        )
    }

    public static func live(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate(),
        routeResolver: OpenAIDesktopRuntimeRouteResolver
    ) -> CodexRuntimeAdapter {
        let liveSurfaceHost =
            CodexNativeMacLiveSurfaceHost()
        let responseSelectionStore =
            CodexResponseSelectionCaptureStore()
        let surfaceAdapter = CodexNativeMacSurfaceAdapter(
            responseSelectionStore: responseSelectionStore
        )
        let stalePlacementRecovery =
            CodexNativeMacPlacementRecoveryCoordinator()
        let outputExecutor = CodexNativeMacOutputExecutor(
            surfaceAdapter: surfaceAdapter,
            rootProvider: {
                liveSurfaceHost.rootForActiveProcess()
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: Self.adapterID,
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let codexPipeline = CodexPipeline(autocomplete: autocomplete)
        return CodexRuntimeAdapter(
            codexPipeline: codexPipeline,
            tabCaptureGate: tabCaptureGate,
            codexRootProvider: { processIdentifier in
                liveSurfaceHost.root(
                    processIdentifier:
                        processIdentifier
                )
            },
            codexContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(
                    from: root,
                    revisionId: revisionId
                )
            },
            codexAsyncContractsReader: { root, revisionId in
                await surfaceAdapter
                    .surfaceContractsOffMain(
                        from: root,
                        revisionId: revisionId
                    )
            },
            codexSuggestionSurfaceReader: { root, revisionId in
                stalePlacementRecovery.recoverIfNeeded(
                    root: root,
                    revisionID: revisionId,
                    initialRead: {
                        surfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
                    },
                    surface: { $0 }
                )
            },
            activeProcessDidChange: {
                processIdentifier in
                liveSurfaceHost.selectActiveProcess(
                    processIdentifier
                )
            },
            routeResolver: routeResolver,
            refreshDelayNanoseconds: Self.defaultRefreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: Self.firstSurfaceAcquisitionRetryLimit,
            responseSelectionStore: responseSelectionStore
        )
    }

    public func canHandle(targetBundleId: String) -> Bool {
        runtime.canHandle(targetBundleId: targetBundleId)
    }

    public func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        OpenAIDesktopRuntimeSchedulingPolicy
            .pretypingSurfaceAcquisitionDelayNanoseconds(
                for: refresh
            )
    }

    public func pretypingRouteAcquisitionRetryDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        OpenAIDesktopRuntimeSchedulingPolicy
            .pretypingRouteAcquisitionRetryDelayNanoseconds(
                for: refresh
            )
    }

    public func pretypingRouteAcquisitionState(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> RuntimePretypingRouteAcquisitionState {
        guard canHandle(
            targetBundleId: refresh.targetBundleId ?? ""
        ) else {
            return .notApplicable
        }
        return routeResolver
            .pretypingRouteAcquisitionState(
                for: refresh
            )
    }

    public var supportsPreRoutingHostDeliveredPointerDragCapture: Bool {
        true
    }

    public func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId) else { return .skip }
        let route = routeResolver.route(for: event)
        if route == .codex {
            return .handle
        }
        if route == .unsupported,
           event.requiresRuntimeTextMutationRefresh,
           interactionSurfaceSession
                .hasStablePendingResponseSelection,
           let processIdentifier = event.targetProcessIdentifier,
           processIdentifier > 0,
           interactionSurfaceSession
            .hasInterveningCapturedFocusBoundary(
               processIdentifier: processIdentifier,
               currentSnapshot:
                    event.hostFocusBoundarySnapshot
           ) {
            return .handle
        }
        return .skip
    }

    public func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId) else { return .skip }
        return routeResolver.route(for: refresh) == .codex ? .handle : .skip
    }

    public func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId) else { return .skip }
        let route = routeResolver.route(for: observation)
        if route == .codex {
            return .handle
        }
        guard route == .unsupported,
              CodexNativeMacInteractionSurfaceSession
                .responseSelectionPointerDownDisposition(
                  observation
              ) == .captureCurrentSelection,
              interactionSurfaceSession
                .hasStablePendingResponseSelection,
              let processIdentifier =
                observation.targetProcessIdentifier,
              observation.screenLocation != nil,
              observation.physicalInputCaptureSnapshot != nil else {
            return .skip
        }
        let evaluation =
            interactionSurfaceSession
                .responseAnnotationActivationTargetEvaluation(
                    processIdentifier: processIdentifier,
                    screenLocation:
                        observation.screenLocation,
                    physicalInputSnapshot:
                        observation
                            .physicalInputCaptureSnapshot
                )
        if evaluation.targetWasProven {
            return .handle
        }
        return .skip
    }

    public func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String
    ) {
        guard canHandle(targetBundleId: targetBundleId) else {
            return
        }
        routeResolver.inputResolutionDidComplete(
            event,
            handledRoute: .codex
        )
    }

    public func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String
    ) async {
        if let annotationWritingFocusBoundarySnapshot,
           !Self.focusBoundarySnapshot(
                event.hostFocusBoundarySnapshot,
                contains:
                    annotationWritingFocusBoundarySnapshot
           ) {
            recordAnnotationMutationOrderingDrop(
                event: event,
                reason: "annotationFocusGenerationMismatch"
            )
            return
        }
        let eventOwnershipGeneration =
            annotationSelectionOwnershipGeneration
        var keyboardSelection:
            (
                gesture: CodexResponseSelectionGesture,
                selectionOwnershipGeneration: UInt64
            )?
        if CodexNativeMacInteractionSurfaceSession
            .mayCreateKeyboardResponseSelection(event),
           annotationActivationContextBoundaryIdentifier == nil,
           !interactionSurfaceSession
            .focusedBoundResponseAnnotationEditorMatches(
               processIdentifier: event.targetProcessIdentifier
           ),
           let processIdentifier = event.targetProcessIdentifier,
           processIdentifier > 0 {
            cancelAnnotationActivationValidation()
            abandonAnnotationActivationContextBoundary(
                reason:
                    "responseAnnotationKeyboardSelectionStarted",
                recoversCurrentWritingContext: true
            )
            advanceAnnotationSelectionOwnershipGeneration()
            if let gesture =
                interactionSurfaceSession
                    .beginKeyboardResponseSelection(
                    processIdentifier: processIdentifier,
                    focusBoundarySnapshot:
                        event.hostFocusBoundarySnapshot
                ) {
                keyboardSelection = (
                    gesture,
                    annotationSelectionOwnershipGeneration
                )
            }
        }
        if case .escape = event.type {
            cancelAnnotationActivationValidation()
            abandonAnnotationActivationContextBoundary(
                reason: "responseAnnotationEscape",
                recoversCurrentWritingContext: true
            )
            clearResponseSelectionCapture()
        }
        let isNavigationEvent: Bool
        if case .navigation = event.type {
            isNavigationEvent = true
        } else {
            isNavigationEvent = false
        }
        var enteredOwnedAnnotationNavigationTransition =
            false
        if (event.requiresRuntimeTextMutationRefresh ||
                isNavigationEvent),
           let contextBoundaryIdentifier =
                annotationActivationContextBoundaryIdentifier,
           interactionSurfaceSession
                .hasStablePendingResponseSelection,
           let processIdentifier = event.targetProcessIdentifier,
           processIdentifier > 0 {
            enteredOwnedAnnotationNavigationTransition =
                isNavigationEvent
            let inspection =
                interactionSurfaceSession
                    .inspectAndBindFocusedResponseAnnotationPopup(
                        processIdentifier:
                            processIdentifier
                    )
            if inspection.surface
                .isResponseAnnotationComment {
                cancelAnnotationActivationValidation()
                if let bindingResult =
                        inspection.bindingResult,
                   bindingResult.isBound {
                    if let stableFocusBoundarySnapshot =
                            inspection
                                .stableFocusBoundarySnapshot {
                        routeResolver.noteProvenFocusedRoute(
                            .codex,
                            processIdentifier:
                                processIdentifier,
                            stableFocusBoundarySnapshot:
                                stableFocusBoundarySnapshot
                        )
                    }
                    _ = await runtime.refreshPretypingWritingContext(
                        processIdentifier: processIdentifier,
                        boundaryIdentifier:
                            contextBoundaryIdentifier,
                        reason:
                            "responseAnnotationOwnedBoundaryFirstMutationBound",
                        authoritativeContextIsCurrent: {
                            [weak self] in
                            self?
                                .interactionSurfaceSession
                                .focusedBoundResponseAnnotationEditorMatches(
                                    processIdentifier:
                                        processIdentifier
                                ) == true
                        }
                    )
                    if annotationActivationContextBoundaryIdentifier ==
                        contextBoundaryIdentifier {
                        annotationActivationContextBoundaryIdentifier =
                            nil
                    }
                } else {
                    clearResponseSelectionCapture()
                    abandonAnnotationActivationContextBoundary(
                        reason:
                            "responseAnnotationOwnedBoundaryFirstMutationBindingFailed",
                        recoversCurrentWritingContext: true
                    )
                }
            } else if inspection.surface.route ==
                        .chatGPT {
                cancelAnnotationActivationValidation()
                clearResponseSelectionCapture()
                abandonAnnotationActivationContextBoundary(
                    reason:
                        "responseAnnotationOwnedBoundaryFirstMutationRoutedChatGPT",
                    recoversCurrentWritingContext: true
                )
            }
        }
        if isNavigationEvent,
           annotationActivationContextBoundaryIdentifier != nil,
           interactionSurfaceSession
                .hasStablePendingResponseSelection {
            recordAnnotationMutationOrderingDrop(
                event: event,
                reason:
                    "responseAnnotationActivationNavigationDeferred"
            )
            return
        }
        if event.requiresRuntimeTextMutationRefresh,
           annotationActivationContextBoundaryIdentifier == nil,
           interactionSurfaceSession
                .hasStablePendingResponseSelection,
           let processIdentifier = event.targetProcessIdentifier,
           processIdentifier > 0,
           let eventFocusBoundarySnapshot =
                event.hostFocusBoundarySnapshot,
           let selectionIdentity =
                interactionSurfaceSession
                    .stablePendingResponseSelectionIdentity(
                        processIdentifier: processIdentifier
                    ) {
            let surface =
                interactionSurfaceSession.focusedWritingSurface(
                    processIdentifier: processIdentifier
                )
            let hasBoundAnnotationTarget =
                surface.isResponseAnnotationComment
            let hasCapturedActivationBoundary =
                interactionSurfaceSession
                    .hasInterveningCapturedFocusBoundary(
                    processIdentifier: processIdentifier,
                    currentSnapshot:
                        eventFocusBoundarySnapshot
                )
            if hasBoundAnnotationTarget ||
                hasCapturedActivationBoundary {
                let boundaryCreationGeneration =
                    annotationSelectionOwnershipGeneration
                let contextBoundaryIdentifier =
                    await runtime
                        .beginPretypingWritingContextTransition(
                            processIdentifier: processIdentifier,
                            reason:
                                "responseAnnotationFirstMutationFallback"
                        )
                if let contextBoundaryIdentifier {
                    guard annotationSelectionOwnershipGeneration ==
                            boundaryCreationGeneration,
                          interactionSurfaceSession
                            .stablePendingResponseSelectionIdentity(
                                processIdentifier:
                                    processIdentifier
                            ) == selectionIdentity,
                          HostFocusBoundaryCaptureFence.snapshot(
                                for: processIdentifier
                            ) == eventFocusBoundarySnapshot else {
                        runtime.abandonPretypingWritingContextTransition(
                            boundaryIdentifier:
                                contextBoundaryIdentifier,
                            reason:
                                "responseAnnotationFirstMutationOwnershipSuperseded",
                            recoversCurrentWritingContext: true
                        )
                        return
                    }
                    let currentInspection =
                        interactionSurfaceSession
                            .inspectAndBindFocusedResponseAnnotationPopup(
                                processIdentifier:
                                    processIdentifier
                            )
                    let currentHasBoundAnnotationTarget =
                        currentInspection.surface
                            .isResponseAnnotationComment
                    let currentHasCapturedActivationBoundary =
                        interactionSurfaceSession
                            .hasInterveningCapturedFocusBoundary(
                            processIdentifier: processIdentifier,
                            currentSnapshot:
                                eventFocusBoundarySnapshot
                        )
                    annotationActivationContextBoundaryIdentifier =
                        contextBoundaryIdentifier
                    annotationWritingFocusBoundarySnapshot =
                        eventFocusBoundarySnapshot
                    if currentHasBoundAnnotationTarget,
                       let bindingResult =
                            currentInspection.bindingResult,
                       bindingResult.isBound {
                        if let stableFocusBoundarySnapshot =
                                currentInspection
                                    .stableFocusBoundarySnapshot {
                            routeResolver.noteProvenFocusedRoute(
                                .codex,
                                processIdentifier:
                                    processIdentifier,
                                stableFocusBoundarySnapshot:
                                    stableFocusBoundarySnapshot
                            )
                        }
                        _ = await runtime.refreshPretypingWritingContext(
                                processIdentifier: processIdentifier,
                                boundaryIdentifier:
                                    contextBoundaryIdentifier,
                                reason:
                                    "responseAnnotationFirstMutationBound",
                                authoritativeContextIsCurrent: {
                                    [weak self] in
                                    self?
                                        .interactionSurfaceSession
                                        .focusedBoundResponseAnnotationEditorMatches(
                                            processIdentifier:
                                                processIdentifier
                                        ) == true
                                }
                            )
                        if annotationActivationContextBoundaryIdentifier ==
                            contextBoundaryIdentifier {
                            annotationActivationContextBoundaryIdentifier =
                                nil
                        }
                    } else if currentHasCapturedActivationBoundary,
                              let activationGesture =
                                interactionSurfaceSession
                                    .capturedFocusBoundaryAnnotationActivationGesture(
                                        processIdentifier:
                                            processIdentifier,
                                        focusBoundarySnapshot:
                                            eventFocusBoundarySnapshot,
                                        expectedSelectionIdentity:
                                            selectionIdentity
                                    ) {
                        scheduleAnnotationActivationValidation(
                            activationGesture,
                            contextBoundaryIdentifier:
                                contextBoundaryIdentifier
                        )
                    } else {
                        runtime.abandonPretypingWritingContextTransition(
                            boundaryIdentifier:
                                contextBoundaryIdentifier,
                            reason:
                                "responseAnnotationFirstMutationBindingFailed",
                            recoversCurrentWritingContext: true
                        )
                        annotationActivationContextBoundaryIdentifier =
                            nil
                        annotationWritingFocusBoundarySnapshot =
                            nil
                    }
                }
            }
        }
        if (event.requiresRuntimeTextMutationRefresh ||
                enteredOwnedAnnotationNavigationTransition),
           (
                annotationSelectionOwnershipGeneration !=
                    eventOwnershipGeneration ||
                !capturedFocusBoundaryIsStillCurrent(for: event)
           ) {
            recordAnnotationMutationOrderingDrop(
                event: event,
                reason: "inputOwnershipChangedDuringAsyncHandling"
            )
            return
        }
        await runtime.handle(
            event,
            suggestionOpportunity: suggestionOpportunity,
            targetBundleId: targetBundleId
        )
        if let keyboardSelection {
            let settlementFacts =
                interactionSurfaceSession
                    .responseSelectionSettlementFacts(
                    selectionIdentifier:
                        keyboardSelection.gesture
                            .selectionIdentifier,
                    processIdentifier:
                        keyboardSelection.gesture
                            .processIdentifier,
                    observationSequence:
                        keyboardSelection.gesture
                            .physicalGestureIdentifier
                )
            guard annotationSelectionOwnershipGeneration ==
                    keyboardSelection.selectionOwnershipGeneration,
                  settlementFacts.selectionIdentifierMatched,
                  settlementFacts.processIdentifierMatched else {
                return
            }
            interactionSurfaceSession
                .scheduleResponseSelectionSettlement(
                gesture: keyboardSelection.gesture,
                observationSequence:
                    keyboardSelection.gesture
                        .physicalGestureIdentifier
                ) { [weak self] completion in
                    self?
                        .applySelectionSettlementCompletion(
                            completion
                        )
                }
        }
    }

    public func observePointerEvent(
        _ observation: PointerEventObservation,
        targetBundleId: String
    ) async {
        let targetIsSupported =
            targetBundleId ==
                OpenAIDesktopAppIdentity.bundleId
        switch observation.phase {
        case .down:
            advanceAnnotationSelectionOwnershipGeneration()
            let route = targetIsSupported
                ? routeResolver.route(for: observation)
                : .unsupported
            let interaction =
                interactionSurfaceSession
                    .beginPointerDownInteraction(
                        observation,
                        route: route,
                        targetIsSupported:
                            targetIsSupported
                    )
            if interaction.kind ==
                    .boundAnnotationEditing {
                annotationWritingFocusBoundarySnapshot =
                    observation.focusBoundarySnapshot
                return
            }
            abandonAnnotationActivationContextBoundary(
                reason: "pointerDown"
            )
            switch interaction.kind {
            case .boundAnnotationEditing:
                return
            case .invalid:
                if interaction.clearedResponseSelection {
                    noteSurfaceClearedResponseSelection()
                } else {
                    resetSelectionCapture()
                }
                return
            case .responseSelectionStarted:
                return
            case .annotationTargetAlreadyPublished:
                annotationWritingFocusBoundarySnapshot =
                    interaction.activationGesture?
                        .focusBoundarySnapshot
                return
            case .annotationActivationStarted:
                break
            }
            guard let activationGesture =
                    interaction.activationGesture,
                  activationGesture.selectionIdentity != nil else {
                resetSelectionCapture()
                return
            }
            annotationWritingFocusBoundarySnapshot =
                activationGesture.focusBoundarySnapshot
            scheduleAnnotationContextTransitionStart(
                activationGesture,
                reason:
                    "responseAnnotationPopupActivationMouseDown",
                supersededReason:
                    "activationMouseDownSuperseded"
            )
            return

        case .dragged:
            let interaction = interactionSurfaceSession
                .continuePointerDragInteraction(
                    observation,
                    targetIsSupported:
                        targetIsSupported
                )
            switch interaction {
            case .boundAnnotationEditing:
                return
            case .invalid:
                resetSelectionCapture()
                return
            case .selectionContinued:
                return
            case .annotationActivationBecameSelection:
                abandonAnnotationActivationContextBoundary(
                    reason: "activationGestureBecameSelectionDrag"
                )
                return
            }

        case .up:
            let interaction =
                interactionSurfaceSession
                    .completePointerUpInteraction(
                        observation,
                        targetIsSupported:
                            targetIsSupported
                    )
            if interaction.clearedResponseSelection {
                noteSurfaceClearedResponseSelection()
            }
            switch interaction.kind {
            case .boundAnnotationEditing,
                 .ignored:
                return
            case .invalid:
                resetSelectionCapture()
                return
            case .responseSelectionSettlementRequested:
                guard let request =
                        interaction
                            .selectionSettlementRequest else {
                    resetSelectionCapture()
                    return
                }
                let settlementOwnershipGeneration =
                    annotationSelectionOwnershipGeneration
                interactionSurfaceSession
                    .scheduleResponseSelectionSettlement(
                        request: request
                    ) { [weak self] completion in
                        guard let self,
                              self
                                .annotationSelectionOwnershipGeneration ==
                                settlementOwnershipGeneration else {
                            return
                        }
                        self
                            .applySelectionSettlementCompletion(
                                completion
                            )
                    }
                return
            case .annotationActivationReleased:
                // Application owns the pretyping context transition. If the
                // pointer-down path already created it, Surface validation is
                // already in flight and pointer-up is only a host fact.
                if annotationActivationContextBoundaryIdentifier != nil {
                    return
                }
                guard let activationGesture =
                        interaction.activationGesture,
                      activationGesture
                        .selectionIdentity != nil else {
                    resetSelectionCapture()
                    return
                }
                if annotationContextTransitionStartGestureIdentifier ==
                        activationGesture
                            .physicalGestureIdentifier {
                    return
                }
                guard
                      interactionSurfaceSession
                        .focusedWritingSurface(
                            processIdentifier:
                                activationGesture
                                    .processIdentifier
                        )
                        .isResponseAnnotationComment else {
                    resetSelectionCapture()
                    return
                }
                scheduleAnnotationContextTransitionStart(
                    activationGesture,
                    reason:
                        "responseAnnotationPopupActivationMouseUpFallback",
                    supersededReason:
                        "activationGestureSuperseded"
                )
                return
            }

        case .scroll:
            return
        }
    }

    public func observeHostDeliveredPointerDrag(
        _ observation: PointerEventObservation,
        targetBundleId: String
    ) {
        guard targetBundleId ==
                OpenAIDesktopAppIdentity.bundleId else {
            return
        }
        interactionSurfaceSession
            .captureHostDeliveredResponseSelectionDrag(
                observation
            )
    }

    private func capturedFocusBoundaryIsStillCurrent(
        for event: KeystrokeEvent
    ) -> Bool {
        guard let processIdentifier = event.targetProcessIdentifier,
              processIdentifier > 0,
              let focusBoundarySnapshot =
                event.hostFocusBoundarySnapshot else {
            return false
        }
        return HostFocusBoundaryCaptureFence.snapshot(
            for: processIdentifier
        ) == focusBoundarySnapshot
    }

    private static func focusBoundarySnapshot(
        _ current: HostFocusBoundaryCaptureFence.Snapshot?,
        contains floor: HostFocusBoundaryCaptureFence.Snapshot
    ) -> Bool {
        guard let current else { return false }
        guard current.globalGeneration >= floor.globalGeneration else {
            return false
        }
        // A CGEvent can omit its target PID. InputController still preserves
        // the exact global capture generation and resolves the PID later for
        // routing; in that case processGeneration is zero and the global
        // physical-order proof is authoritative.
        return current.processGeneration == 0 ||
            current.processGeneration >= floor.processGeneration
    }

    public func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        await runtime.refreshSurfaceProof(refresh)
    }

    public func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        await runtime.clearPhysicalSuggestionDisplay()
    }

    public func cancelPendingWork(reason: String) {
        cancelPendingWork(
            context: .legacy(reason)
        )
    }

    public func cancelPendingWork(
        context: RuntimeResetContext
    ) {
        let preservesAnnotationActivation =
            preservesResponseSelectionCapture(
                duringReset: context
            )
        if preservesAnnotationActivation {
            preserveCompletedSelectionForMouseFocusReset()
        } else {
            resetSelectionCapture()
        }
        runtime.cancelPendingWork(
            reason: context.diagnosticReason,
            preservesPretypingWritingContextBoundary:
                preservesAnnotationActivation
        )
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
        let preservesAnnotationActivation =
            preservesResponseSelectionCapture(
                duringReset: context
            )
        if preservesAnnotationActivation {
            preserveCompletedSelectionForMouseFocusReset()
        } else {
            resetSelectionCapture()
        }
        await runtime.reset(
            surfaceID: surfaceID,
            reason: context.diagnosticReason,
            preservesPretypingWritingContextBoundary:
                preservesAnnotationActivation
        )
    }

    private func preservesResponseSelectionCapture(
        duringReset context: RuntimeResetContext
    ) -> Bool {
        switch context.kind {
        case .focusBoundary(.mouseFocusChanged):
            return true
        case .focusBoundary(
            .appSwitchWithinPointerGesture(
                let gestureIdentifier
            )
        ):
            return interactionSurfaceSession
                .ownsPhysicalPointerGesture(
                    gestureIdentifier
                )
        case .focusBoundary(
            .pointerDrag(let gestureIdentifier)
        ):
            return interactionSurfaceSession
                .ownsPhysicalPointerGesture(
                    gestureIdentifier
                )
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

    private func applySelectionSettlementCompletion(
        _ completion:
            CodexResponseSelectionSettlementCompletion
    ) {
        if completion.clearedResponseSelection {
            advanceAnnotationSelectionOwnershipGeneration()
            annotationWritingFocusBoundarySnapshot = nil
        }
    }

    private func scheduleAnnotationContextTransitionStart(
        _ activationGesture:
            CodexResponseAnnotationActivationGesture,
        reason: String,
        supersededReason: String
    ) {
        cancelAnnotationContextTransitionStart()
        let taskGeneration =
            annotationContextTransitionStartGeneration
        let selectionOwnershipGeneration =
            annotationSelectionOwnershipGeneration
        annotationContextTransitionStartGestureIdentifier =
            activationGesture.physicalGestureIdentifier
        let runtime = runtime
        annotationContextTransitionStartTask =
            Task { @MainActor [weak self] in
                guard let self else { return }
                let contextBoundaryIdentifier =
                    await runtime
                        .beginPretypingWritingContextTransition(
                            processIdentifier:
                                activationGesture
                                    .processIdentifier,
                            reason: reason,
                            shouldContinue: {
                                [weak self] in
                                guard let self else {
                                    return false
                                }
                                return !Task.isCancelled &&
                                    self
                                        .annotationContextTransitionStartIsCurrent(
                                            taskGeneration:
                                                taskGeneration,
                                            selectionOwnershipGeneration:
                                                selectionOwnershipGeneration,
                                            activationGesture:
                                                activationGesture
                                        )
                            }
                        )
                let stillCurrent =
                    !Task.isCancelled &&
                    self
                        .annotationContextTransitionStartIsCurrent(
                            taskGeneration:
                                taskGeneration,
                            selectionOwnershipGeneration:
                                selectionOwnershipGeneration,
                            activationGesture:
                                activationGesture
                        )
                if self.annotationContextTransitionStartGeneration ==
                        taskGeneration {
                    self.annotationContextTransitionStartTask =
                        nil
                    self.annotationContextTransitionStartGestureIdentifier =
                        nil
                }
                guard stillCurrent,
                      let contextBoundaryIdentifier else {
                    if let contextBoundaryIdentifier {
                        runtime
                            .abandonPretypingWritingContextTransition(
                                boundaryIdentifier:
                                    contextBoundaryIdentifier,
                                reason:
                                    supersededReason
                            )
                    }
                    if self.annotationSelectionOwnershipGeneration ==
                            selectionOwnershipGeneration,
                       self.annotationActivationContextBoundaryIdentifier ==
                            nil {
                        self.annotationWritingFocusBoundarySnapshot =
                            nil
                    }
                    return
                }
                self.annotationActivationContextBoundaryIdentifier =
                    contextBoundaryIdentifier
                self.scheduleAnnotationActivationValidation(
                    activationGesture,
                    contextBoundaryIdentifier:
                        contextBoundaryIdentifier
                )
            }
    }

    private func annotationContextTransitionStartIsCurrent(
        taskGeneration: UInt64,
        selectionOwnershipGeneration: UInt64,
        activationGesture:
            CodexResponseAnnotationActivationGesture
    ) -> Bool {
        annotationContextTransitionStartGeneration ==
            taskGeneration &&
            annotationSelectionOwnershipGeneration ==
                selectionOwnershipGeneration &&
            annotationContextTransitionStartGestureIdentifier ==
                activationGesture.physicalGestureIdentifier &&
            interactionSurfaceSession
                .annotationActivationGestureIsCurrent(
                    activationGesture,
                    requiresPointerDown: false
                )
    }

    private func cancelAnnotationContextTransitionStart() {
        annotationContextTransitionStartGeneration &+= 1
        if annotationContextTransitionStartGeneration == 0 {
            annotationContextTransitionStartGeneration = 1
        }
        annotationContextTransitionStartTask?.cancel()
        annotationContextTransitionStartTask = nil
        annotationContextTransitionStartGestureIdentifier =
            nil
    }

    private func scheduleAnnotationActivationValidation(
        _ activationGesture:
            CodexResponseAnnotationActivationGesture,
        contextBoundaryIdentifier: UInt64
    ) {
        guard let selectionIdentity =
                activationGesture.selectionIdentity else {
            clearResponseSelectionCapture()
            return
        }
        let processIdentifier =
            activationGesture.processIdentifier
        let selectionOwnershipGeneration =
            annotationSelectionOwnershipGeneration
        interactionSurfaceSession
            .scheduleResponseAnnotationActivationValidation(
                processIdentifier: processIdentifier,
                physicalGestureIdentifier:
                    activationGesture
                        .physicalGestureIdentifier,
                pointerSequence:
                    activationGesture.pointerSequence,
                selectionIdentity: selectionIdentity,
                completion: {
                    [weak self] completion in
                    Task { @MainActor [weak self] in
                        await self?
                            .applyAnnotationActivationCompletion(
                                completion,
                                contextBoundaryIdentifier:
                                    contextBoundaryIdentifier,
                                selectionOwnershipGeneration:
                                    selectionOwnershipGeneration
                            )
                    }
                }
            )
    }

    private func applyAnnotationActivationCompletion(
        _ completion:
            CodexResponseAnnotationActivationCompletion,
        contextBoundaryIdentifier: UInt64,
        selectionOwnershipGeneration: UInt64
    ) async {
        guard annotationActivationContextBoundaryIdentifier ==
                contextBoundaryIdentifier,
              annotationSelectionOwnershipGeneration ==
                selectionOwnershipGeneration else {
            return
        }
        if completion.clearedResponseSelection {
            noteSurfaceClearedResponseSelection()
        }

        let contextAction: String
        var contextRefreshApplied: Bool?
        switch completion.disposition {
        case .popupBound:
            contextAction = "refreshPopupContext"
            if let stableFocusBoundarySnapshot =
                    completion.stableFocusBoundarySnapshot {
                routeResolver.noteProvenFocusedRoute(
                    .codex,
                    processIdentifier:
                        completion.processIdentifier,
                    stableFocusBoundarySnapshot:
                        stableFocusBoundarySnapshot
                )
            }
            contextRefreshApplied =
                await runtime
                    .refreshPretypingWritingContext(
                        processIdentifier:
                            completion.processIdentifier,
                        boundaryIdentifier:
                            contextBoundaryIdentifier,
                        reason:
                            "responseAnnotationPopupBound",
                        authoritativeContextIsCurrent: {
                            [weak self] in
                            self?
                                .interactionSurfaceSession
                                .focusedBoundResponseAnnotationEditorMatches(
                                    processIdentifier:
                                        completion
                                            .processIdentifier
                                ) == true
                        }
                    )
        case .timedOut:
            contextAction = "refreshTaskComposerContext"
            contextRefreshApplied =
                await runtime
                    .refreshPretypingWritingContext(
                        processIdentifier:
                            completion.processIdentifier,
                        boundaryIdentifier:
                            contextBoundaryIdentifier,
                        reason:
                            "responseAnnotationPopupActivationTimedOut",
                        authoritativeContextIsCurrent: {
                            [weak self] in
                            guard let self else {
                                return false
                            }
                            return interactionSurfaceSession
                                .focusedWritingSurface(
                                    processIdentifier:
                                        completion
                                            .processIdentifier
                                ).isTaskComposer
                        }
                    )
        case .abandoned(let reason):
            contextAction = "abandonContextTransition"
            runtime.abandonPretypingWritingContextTransition(
                boundaryIdentifier:
                    contextBoundaryIdentifier,
                reason:
                    "responseAnnotationPopupActivation:\(reason.rawValue)",
                recoversCurrentWritingContext: true
            )
        }

        if annotationActivationContextBoundaryIdentifier ==
                contextBoundaryIdentifier {
            annotationActivationContextBoundaryIdentifier =
                nil
        }
        recordAnnotationContextTransitionOutcome(
            completion.disposition,
            boundaryIdentifier:
                contextBoundaryIdentifier,
            processIdentifier:
                completion.processIdentifier,
            contextAction: contextAction,
            contextRefreshApplied:
                contextRefreshApplied
        )
    }

    private func recordAnnotationMutationOrderingDrop(
        event: KeystrokeEvent,
        reason: String
    ) {
        let processIdentifier =
            event.targetProcessIdentifier ?? 0
        let currentFocusBoundarySnapshot =
            processIdentifier > 0
                ? HostFocusBoundaryCaptureFence.snapshot(
                    for: processIdentifier
                )
                : nil
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.codexResponseSelection.annotationMutationDropped",
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            fields: [
                "reason": reason,
                "processIdentifier": String(processIdentifier),
                "hadCaptureFocusBoundary":
                    RuntimePipelineDiagnostics.bool(
                        event.hostFocusBoundarySnapshot != nil
                    ),
                "captureGlobalFocusGeneration":
                    event.hostFocusBoundarySnapshot.map {
                        String($0.globalGeneration)
                    } ?? "nil",
                "captureProcessFocusGeneration":
                    event.hostFocusBoundarySnapshot.map {
                        String($0.processGeneration)
                    } ?? "nil",
                "currentGlobalFocusGeneration":
                    currentFocusBoundarySnapshot.map {
                        String($0.globalGeneration)
                    } ?? "nil",
                "currentProcessFocusGeneration":
                    currentFocusBoundarySnapshot.map {
                        String($0.processGeneration)
                    } ?? "nil",
            ]
        )
    }

    private func recordAnnotationContextTransitionOutcome(
        _ disposition:
            CodexResponseAnnotationActivationDisposition,
        boundaryIdentifier: UInt64,
        processIdentifier: pid_t,
        contextAction: String,
        contextRefreshApplied: Bool?
    ) {
        let surfaceDisposition: String
        switch disposition {
        case .popupBound:
            surfaceDisposition = "popupBound"
        case .timedOut:
            surfaceDisposition = "timedOut"
        case .abandoned(let reason):
            surfaceDisposition =
                "abandoned:\(reason.rawValue)"
        }
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.codexResponseAnnotation.contextTransitionCompleted",
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            fields: [
                "surfaceDisposition":
                    surfaceDisposition,
                "boundaryIdentifier":
                    String(boundaryIdentifier),
                "processIdentifier":
                    String(processIdentifier),
                "contextAction": contextAction,
                "contextRefreshApplied":
                    contextRefreshApplied.map {
                        RuntimePipelineDiagnostics.bool($0)
                    } ?? "notAttempted",
            ]
        )
    }

    private func preserveCompletedSelectionForMouseFocusReset() {
        // Mouse-focus acquisition is observational. The store already binds
        // pending and completed state to an exact physical gesture generation;
        // trying to seal an in-progress selection here would clear it before
        // mouse-up can publish the selected-marker proof.
    }

    private func abandonAnnotationActivationContextBoundary(
        reason: String,
        recoversCurrentWritingContext: Bool = false
    ) {
        cancelAnnotationContextTransitionStart()
        let boundaryIdentifier =
            annotationActivationContextBoundaryIdentifier
        annotationActivationContextBoundaryIdentifier = nil
        annotationWritingFocusBoundarySnapshot = nil
        guard let boundaryIdentifier else { return }
        runtime.abandonPretypingWritingContextTransition(
            boundaryIdentifier: boundaryIdentifier,
            reason: reason,
            recoversCurrentWritingContext:
                recoversCurrentWritingContext
        )
    }

    private func clearResponseSelectionCapture() {
        interactionSurfaceSession.clearResponseSelection()
        noteSurfaceClearedResponseSelection()
    }

    private func noteSurfaceClearedResponseSelection() {
        advanceAnnotationSelectionOwnershipGeneration()
        annotationWritingFocusBoundarySnapshot = nil
    }

    private func advanceAnnotationSelectionOwnershipGeneration() {
        cancelAnnotationContextTransitionStart()
        annotationSelectionOwnershipGeneration &+= 1
        if annotationSelectionOwnershipGeneration == 0 {
            annotationSelectionOwnershipGeneration = 1
        }
    }

    private func cancelAnnotationActivationValidation() {
        interactionSurfaceSession
            .cancelResponseAnnotationActivationValidation()
    }

    private func resetSelectionCapture() {
        abandonAnnotationActivationContextBoundary(
            reason: "selectionCaptureReset"
        )
        cancelAnnotationActivationValidation()
        advanceAnnotationSelectionOwnershipGeneration()
        annotationWritingFocusBoundarySnapshot = nil
        interactionSurfaceSession
            .resetResponseSelectionInteraction()
    }

}
