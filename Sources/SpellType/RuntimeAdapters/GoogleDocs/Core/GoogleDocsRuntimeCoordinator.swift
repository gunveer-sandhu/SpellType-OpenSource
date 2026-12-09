import AppKit
import ApplicationServices
import Darwin
import Foundation
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

struct GoogleDocsRuntimeSuggestionSurfaceRead {
    let surface: SuggestionSurfaceState
    let observation: GoogleDocsDraftObservation?

    init(
        surface: SuggestionSurfaceState,
        observation: GoogleDocsDraftObservation?
    ) {
        self.surface = surface
        self.observation = observation
    }

    init(surface: SuggestionSurfaceState, draftSource: GoogleDocsDraftSource?) {
        self.surface = surface
        self.observation = draftSource.map {
            GoogleDocsDraftObservation(draftSource: $0)
        }
    }
}

/// Bridges the synchronous output-post boundary back to the runtime adapter
/// after construction. Recording and consumption are both MainActor-isolated,
/// so the mutation fence belongs to the exact successful injection whose
/// `didInject` callback immediately follows `didInjectText`.
@MainActor
private final class GoogleDocsInjectionSettlementRelay {
    private let draftTruthSession: GoogleDocsDraftTruthSession
    private var recordedMutationFence: UInt64?
    weak var runtimeAdapter: GoogleDocsRuntimeCoordinator?

    init(draftTruthSession: GoogleDocsDraftTruthSession) {
        self.draftTruthSession = draftTruthSession
    }

    func recordInjectedText(_ text: String, surfaceID: String) -> UInt64? {
        guard let injectedSegmentID = draftTruthSession.recordInjectedText(
            text,
            surfaceID: surfaceID
        ) else {
            recordedMutationFence = nil
            return nil
        }
        // `recordInjectedText` returns the rollback segment identifier used by
        // paste-based output. The host-settlement scheduler needs the journal
        // mutation fence instead; the synchronous MainActor snapshot is the
        // exact append performed immediately above.
        recordedMutationFence = draftTruthSession.snapshot().mutationFence
        return injectedSegmentID
    }

    func injectionDidSucceed(
        _ injection: SuggestionAuthorizedInjection,
        surface: SuggestionSurfaceState
    ) {
        guard let mutationFence = recordedMutationFence else { return }
        recordedMutationFence = nil
        runtimeAdapter?.injectionDidRecordDraftTruthMutation(
            injection,
            surface: surface,
            mutationFence: mutationFence
        )
    }

    func injectedTextProofDidFail(
        injectedTextID: UInt64,
        surfaceID: String
    ) {
        recordedMutationFence = nil
        runtimeAdapter?.injectedTextProofDidFail(
            draftTruthSession.rollbackInjectedText(
                id: injectedTextID,
                surfaceID: surfaceID
            )
        )
    }

    func injectedTextProofDidSucceed(
        injectedTextID: UInt64,
        surfaceID: String
    ) {
        guard draftTruthSession.markInjectedTextHostConsumed(
            id: injectedTextID,
            surfaceID: surfaceID
        ) else {
            return
        }
        runtimeAdapter?.injectedTextProofDidSucceed(surfaceID: surfaceID)
    }

    func injectedTextTransactionDidFinishWithoutConsumptionProof(
        injectedTextID: UInt64,
        surfaceID: String,
        reason: String
    ) {
        runtimeAdapter?.injectedTextTransactionDidFinishWithoutConsumptionProof(
            injectedTextID: injectedTextID,
            surfaceID: surfaceID,
            reason: reason
        )
    }
}

private struct GoogleDocsHostSettlementDiagnosticContext {
    #if DEBUG
    let fields: [String: String]

    init(fields: [String: String]) {
        self.fields = fields
    }
    #else
    init() {}
    #endif
}

@MainActor
final class GoogleDocsRuntimeCoordinator: RuntimeAdapter {
    let runtimeAdapterID: String
    let supportsPretypingSurfaceAcquisition = true

    private let runtime: NativeAppRuntimeAdapter<GoogleDocsSurfaceProductContract>
    private let appBundleId: String
    private let diagnosticNamespace: String
    private let host: any GoogleDocsRuntimeHost
    private let draftTruthSession: GoogleDocsDraftTruthSession
    private let tabCaptureGate: RuntimeTabCaptureGate
    private let processTarget: RuntimeAXProcessTarget?
    private let routeRootProvider: @MainActor (pid_t) -> AXUIElement?
    private let browserHostObservationBinding:
        BrowserHostObservationBinding
    private var boundBrowserRouteSnapshot:
        RuntimeBrowserRouteSnapshot?
    private let docsAccessibilityPreparer:
        (@MainActor (AXUIElement, pid_t, String) async -> GoogleDocsAccessibilityPreparationReport)?
    private let structuralDiscoveryPreparer:
        (@MainActor (pid_t) async -> Void)?
    private let structuralDiscoveryRequired:
        (@MainActor (pid_t) -> Bool)?
    private let activeSurfaceTracker: GoogleDocsActiveSurfaceTracker
    private var docsAccessibilitySupportedDocuments = Set<GoogleDocsAccessibilitySupportKey>()
    private var routeCache: [pid_t: GoogleDocsRouteCacheEntry] = [:]
    private var hostSettlementTask: Task<Void, Never>?
    private var hostSettlementRequirement: GoogleDocsDraftReadRequirement?
    private var injectedTextVerificationTask: Task<Void, Never>?
    private var injectedTextVerificationFence: UInt64?
    private var structuralDiscoveryTask: Task<Void, Never>?
    private var lifecycleGeneration: UInt64
    private var focusBoundaryResetGeneration: UInt64 = 0
    private var completedFocusBoundaryResetGeneration: UInt64 = 0
    static let defaultRefreshDelayNanoseconds: UInt64 = 80_000_000
    static let defaultCaretRefreshDelayNanoseconds: UInt64 = 80_000_000
    static let injectedTextVerificationRetryCount: Int = 2
    /// Bounded failure-only retries cover both transient contracts-missing AX
    /// shape and a browser tab that is still rebuilding after reopen/reload.
    /// Successful reads do not pay for these retries.
    static let firstSurfaceAcquisitionRetryLimit: Int = 3

    private init(
        googleDocsPipeline: GoogleDocsPipeline,
        host: any GoogleDocsRuntimeHost,
        appBundleId: String,
        diagnosticNamespace: String,
        runtimeAdapterID: String,
        draftTruthSession: GoogleDocsDraftTruthSession,
        tabCaptureGate: RuntimeTabCaptureGate,
        browserHostObservationBinding:
            BrowserHostObservationBinding,
        googleDocsRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        googleDocsContractsReadAttemptReader:
            @escaping @MainActor (AXUIElement?, UInt64, GoogleDocsScopedInputBuffer) -> GoogleDocsSurfaceContractsReadAttempt,
        googleDocsSuggestionSurfaceReadReader:
            @escaping @MainActor (AXUIElement?, UInt64, GoogleDocsScopedInputBuffer) -> GoogleDocsRuntimeSuggestionSurfaceRead?,
        processTarget: RuntimeAXProcessTarget?,
        googleDocsAccessibilityPreparer:
            (@MainActor (AXUIElement, pid_t, String) async -> GoogleDocsAccessibilityPreparationReport)?,
        googleDocsStructuralDiscoveryPreparer:
            (@MainActor (pid_t) async -> Void)?,
        googleDocsStructuralDiscoveryRequired:
            (@MainActor (pid_t) -> Bool)?,
        refreshDelayNanoseconds: UInt64,
        firstSurfaceAcquisitionRetryLimit: Int
    ) {
        let activeSurfaceTracker = GoogleDocsActiveSurfaceTracker()
        self.runtimeAdapterID = runtimeAdapterID
        self.appBundleId = appBundleId
        self.diagnosticNamespace = diagnosticNamespace
        self.host = host
        self.draftTruthSession = draftTruthSession
        self.tabCaptureGate = tabCaptureGate
        self.processTarget = processTarget
        self.browserHostObservationBinding =
            browserHostObservationBinding
        self.boundBrowserRouteSnapshot = nil
        self.routeRootProvider = googleDocsRootProvider
        self.docsAccessibilityPreparer = googleDocsAccessibilityPreparer
        self.structuralDiscoveryPreparer =
            googleDocsStructuralDiscoveryPreparer
        self.structuralDiscoveryRequired =
            googleDocsStructuralDiscoveryRequired
        self.activeSurfaceTracker = activeSurfaceTracker
        self.lifecycleGeneration = 1
        let reconciledContractsReader:
            @MainActor (AXUIElement?, UInt64) -> RuntimeSurfaceContractsReadResult<GoogleDocsSurfaceContracts> = {
                [draftTruthSession, activeSurfaceTracker] root, revisionId in
                let inputBuffer = draftTruthSession.snapshot()
                switch googleDocsContractsReadAttemptReader(
                    root,
                    revisionId,
                    inputBuffer
                ) {
                case .retryableUnavailable(let reason):
                    return .unavailable(
                        allowsFirstSurfaceAcquisitionRetry: true,
                        reason: reason
                    )
                case .definitiveUnavailable(let reason):
                    return .unavailable(
                        allowsFirstSurfaceAcquisitionRetry: false,
                        reason: reason
                    )
                case .available(let contractsRead):
                    let contracts = contractsRead.contracts
                    guard draftTruthSession.reconcile(
                        snapshot: inputBuffer,
                        surface: contracts.suggestionSurface,
                        draftSource: contractsRead.observation.draftSource,
                        selectionProjectionAnchor:
                            contractsRead.observation.selectionProjectionAnchor
                    ) else {
                        return .unavailable(
                            allowsFirstSurfaceAcquisitionRetry: true,
                            reason: "draftTruthReconciliationRejected"
                        )
                    }
                    activeSurfaceTracker.record(
                        contracts.suggestionSurface.surfaceID
                    )
                    return .available(contracts)
                }
            }
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: runtimeAdapterID,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            pipeline: googleDocsPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: googleDocsRootProvider,
            contractsReader: { root, revisionId in
                guard case .available(let contracts) = reconciledContractsReader(
                    root,
                    revisionId
                ) else {
                    return nil
                }
                return contracts
            },
            contractsReadResultReader: reconciledContractsReader,
            suggestionSurfaceReader: { [draftTruthSession, activeSurfaceTracker] root, revisionId in
                let inputBuffer = draftTruthSession.snapshot()
                let surfaceRead = googleDocsSuggestionSurfaceReadReader(
                    root,
                    revisionId,
                    inputBuffer
                )
                if let surfaceRead {
                    if let observation = surfaceRead.observation {
                        guard draftTruthSession.reconcile(
                            snapshot: inputBuffer,
                            surface: surfaceRead.surface,
                            draftSource: observation.draftSource,
                            selectionProjectionAnchor:
                                observation.selectionProjectionAnchor
                        ) else {
                            return nil
                        }
                    }
                    let surface = surfaceRead.surface
                    activeSurfaceTracker.record(surface.surfaceID)
                }
                return surfaceRead?.surface
            },
            contractsDiagnosticFields: { contracts in
                GoogleDocsPipelineDiagnostics.productSurfaceHandoffFields(
                    product: contracts.product,
                    surface: contracts.suggestionSurface
                )
            },
            processTarget: processTarget,
            hostObservationIsCurrent: {
                processIdentifier in
                browserHostObservationBinding
                    .isCurrent(
                        processIdentifier:
                            processIdentifier
                    )
            },
            hostAccessibilityBridgeActivator: nil,
            unsupportedProjectionBehavior: { event in
                event.requiresRuntimeTextMutationRefresh ? .invalidateSurface : .preserveSurface
            },
            projectedDisplayReadiness: { event in
                host.projectedDisplayReadiness(for: event)
            },
            projectEnterAsNewline: { event in
                host.projectsEnterAsNewline(event)
            },
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
        )
    }

    static func live(
        host: any GoogleDocsRuntimeHost,
        tabCaptureGate: RuntimeTabCaptureGate
    ) -> GoogleDocsRuntimeCoordinator {
        let identity = host.identity
        let appBundleId = identity.appBundleID
        let diagnosticNamespace = identity.diagnosticNamespace
        let runtimeAdapterID = identity.runtimeAdapterID
        let processTarget = RuntimeAXProcessTarget()
        let browserHostObservationBinding =
            BrowserHostObservationBinding()
        let draftTruthSession = GoogleDocsDraftTruthSession(
            browserKind: identity.browserKind
        )
        let injectionSettlementRelay = GoogleDocsInjectionSettlementRelay(
            draftTruthSession: draftTruthSession
        )
        let routeInjectionGuard = makeRouteInjectionGuard(
            processTarget: processTarget,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            browserHostObservationBinding:
                browserHostObservationBinding
        )
        let liveSurfaceProvider: @MainActor (UInt64) -> SuggestionSurfaceState? = { revisionId in
            guard let processIdentifier = processTarget.processIdentifier else {
                return nil
            }
            guard let root =
                    browserHostObservationBinding
                        .validatedRoot(
                            processIdentifier:
                                processIdentifier
                        ) else {
                return nil
            }
            host.prepareLiveSurfaceRead(from: root)
            return host.suggestionSurfaceState(
                from: root,
                pageURL:
                    browserHostObservationBinding
                        .routeProof?
                        .url,
                revisionID: revisionId
            )
        }
        let outputExecutor = host.makeOutputExecutor(
            context: GoogleDocsRuntimeOutputContext(
                processTarget: processTarget,
                validatedRootProvider: {
                    processIdentifier in
                    browserHostObservationBinding
                        .validatedRoot(
                            processIdentifier:
                            processIdentifier
                    )
                },
                routeURLProvider: {
                    browserHostObservationBinding
                        .routeProof?
                        .url
                },
                draftTruthSession: draftTruthSession,
                canInjectIntoSurface: routeInjectionGuard,
                liveSurfaceProvider: liveSurfaceProvider,
                didRecordInjectedText: { text, surfaceID in
                    injectionSettlementRelay.recordInjectedText(
                        text,
                        surfaceID: surfaceID
                    )
                },
                didCompleteInjection: { injection, surface in
                    injectionSettlementRelay.injectionDidSucceed(
                        injection,
                        surface: surface
                    )
                },
                didConfirmInjectedTextProof: { injectedTextID, surfaceID in
                    injectionSettlementRelay.injectedTextProofDidSucceed(
                        injectedTextID: injectedTextID,
                        surfaceID: surfaceID
                    )
                },
                didRejectInjectedTextProof: { injectedTextID, surfaceID in
                    injectionSettlementRelay.injectedTextProofDidFail(
                        injectedTextID: injectedTextID,
                        surfaceID: surfaceID
                    )
                },
                didFinishInjectedTextTransactionWithoutConsumptionProof: {
                    injectedTextID, surfaceID, reason in
                    injectionSettlementRelay
                        .injectedTextTransactionDidFinishWithoutConsumptionProof(
                            injectedTextID: injectedTextID,
                            surfaceID: surfaceID,
                            reason: reason
                        )
                }
            )
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: runtimeAdapterID,
            appBundleId: appBundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor,
            configuration: host.autocompleteConfiguration,
            shouldDeferReplacementRender: {
                host.shouldDeferReplacementRender(
                    tabCaptureGate: tabCaptureGate
                )
            }
        )
        let googleDocsPipeline = GoogleDocsPipeline(
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            autocomplete: autocomplete
        )
        let docsAccessibilityPreparer = GoogleDocsAccessibilityPreparer(
            shortcutInjector: GoogleDocsKeyboardShortcutInjector(),
            readinessProvider: { root in
                host.accessibilityReadiness(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url
                )
            }
        )
        let docsAccessibilityPreparerClosure:
            (@MainActor (AXUIElement, pid_t, String) async -> GoogleDocsAccessibilityPreparationReport) = {
                root,
                processIdentifier,
                context in
                await docsAccessibilityPreparer.prepareIfNeeded(
                    root: root,
                    processIdentifier: processIdentifier,
                    context: context
                )
        }
        let runtimeAdapter = GoogleDocsRuntimeCoordinator(
            googleDocsPipeline: googleDocsPipeline,
            host: host,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            runtimeAdapterID: runtimeAdapterID,
            draftTruthSession: draftTruthSession,
            tabCaptureGate: tabCaptureGate,
            browserHostObservationBinding:
                browserHostObservationBinding,
            googleDocsRootProvider: { processIdentifier in
                browserHostObservationBinding
                    .validatedRoot(
                        processIdentifier:
                            processIdentifier
                    )
            },
            googleDocsContractsReadAttemptReader: { root, revisionId, inputBuffer in
                host.surfaceContractsReadAttempt(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url,
                    revisionID: revisionId,
                    inputBuffer: inputBuffer
                )
            },
            googleDocsSuggestionSurfaceReadReader: { root, revisionId, inputBuffer in
                host.suggestionSurfaceRead(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url,
                    revisionID: revisionId,
                    inputBuffer: inputBuffer
                ).map {
                    GoogleDocsRuntimeSuggestionSurfaceRead(
                        surface: $0.surface,
                        observation: $0.observation
                    )
                }
            },
            processTarget: processTarget,
            googleDocsAccessibilityPreparer: docsAccessibilityPreparerClosure,
            googleDocsStructuralDiscoveryPreparer: { processIdentifier in
                guard let root =
                        browserHostObservationBinding
                            .validatedRoot(
                                processIdentifier:
                                    processIdentifier
                            ) else {
                    return
                }
                host.prepareLiveSurfaceRead(from: root)
                await host.prepareStructuralDiscovery(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url
                )
            },
            googleDocsStructuralDiscoveryRequired: { _ in
                host.requiresStructuralDiscovery()
            },
            refreshDelayNanoseconds: Self.defaultRefreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: Self.firstSurfaceAcquisitionRetryLimit
        )
        injectionSettlementRelay.runtimeAdapter = runtimeAdapter
        return runtimeAdapter
    }

    private static func makeRouteInjectionGuard(
        processTarget: RuntimeAXProcessTarget,
        appBundleId: String,
        diagnosticNamespace: String,
        browserHostObservationBinding:
            BrowserHostObservationBinding
    ) -> @MainActor (SuggestionSurfaceState) -> Bool {
        { surface in
            let validation = googleDocsRouteAcceptanceValidation(
                processIdentifier: processTarget.processIdentifier,
                surfaceID: surface.surfaceID,
                routeProvider: {
                    processIdentifier in
                    boundGoogleDocsRoute(
                        processIdentifier:
                            processIdentifier,
                        binding:
                            browserHostObservationBinding
                    )
                }
            )
            if !validation.allowsAcceptance {
                recordGoogleDocsRouteRejected(
                    validation,
                    eventName: "runtimePipeline.\(diagnosticNamespace).tab.routeRejectedBeforeInjection",
                    appBundleId: appBundleId
                )
            }
            return validation.allowsAcceptance
        }
    }

    func canHandle(targetBundleId: String) -> Bool {
        runtime.canHandle(targetBundleId: targetBundleId)
    }

    func bindBrowserHostObservation(
        _ browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot
    ) {
        let continuesRetainedSurface =
            boundBrowserRouteSnapshot.map {
                browserRouteSnapshot
                    .hasSameHostIdentity(as: $0) &&
                    $0.hasSameHostIdentity(
                        as: browserRouteSnapshot
                    ) &&
                    $0.url == browserRouteSnapshot.url
            } ?? false
        if !continuesRetainedSurface {
            host.invalidateRetainedSurfaceObservation()
        }
        browserHostObservationBinding.bind(
            browserRouteSnapshot.observation
        )
        boundBrowserRouteSnapshot =
            browserRouteSnapshot
    }

    func clearBrowserHostObservation() {
        boundBrowserRouteSnapshot = nil
        browserHostObservationBinding.clear()
        host.invalidateRetainedSurfaceObservation()
    }

    func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        _ = event
        _ = targetBundleId
        return .skip
    }

    func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        guard event.targetProcessIdentifier ==
                browserRouteSnapshot.processIdentifier else {
            return .skip
        }
        return routingDecision(
            targetBundleId: targetBundleId,
            processIdentifier: event.targetProcessIdentifier,
            browserRouteSnapshot: browserRouteSnapshot
        )
    }

    func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        guard observation.targetProcessIdentifier ==
                browserRouteSnapshot.processIdentifier else {
            return .skip
        }
        return routingDecision(
            targetBundleId: targetBundleId,
            processIdentifier:
                observation.targetProcessIdentifier,
            browserRouteSnapshot: browserRouteSnapshot
        )
    }

    func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        _ = refresh
        _ = targetBundleId
        return .skip
    }

    func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        guard refresh.targetProcessIdentifier ==
                browserRouteSnapshot.processIdentifier else {
            return .skip
        }
        return routingDecision(
            targetBundleId: targetBundleId,
            processIdentifier: refresh.targetProcessIdentifier,
            browserRouteSnapshot: browserRouteSnapshot
        )
    }

    func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String
    ) async {
        let isFocusBoundary = requiresFocusBoundaryReset(for: event)
        if isFocusBoundary, !needsRuntimeSurfaceReset {
            invalidateFocusScopedStateSynchronously(for: event)
        }
        if needsRuntimeSurfaceReset {
            await reset(
                surfaceID: nil,
                reason: "googleDocsFocusBoundary:\(event.type)"
            )
            guard !needsRuntimeSurfaceReset else {
                return
            }
        }
        if isFocusBoundary {
            let shouldRefreshAfterCaretMove = shouldRefreshSurfaceAfterCaretMove(event)
            if event.requiresRuntimeTextMutationRefresh {
                if let processIdentifier = event.targetProcessIdentifier {
                    _ = establishDraftTruthScope(
                        processIdentifier: processIdentifier,
                        context: "focusBoundaryMutation",
                        hostTextMutationGenerationFence:
                            event.hostTextMutationGeneration,
                        hostTextMutationResolutionFence:
                            event.hostTextMutationGeneration,
                        allowsUnmutatedBaselineAcquisition: false
                    )
                }
                updateDraftTruth(for: event)
                startStructuralDiscoveryIfNeeded(
                    processIdentifier: event.targetProcessIdentifier
                )
                await runtime.handle(
                    event,
                    suggestionOpportunity: suggestionOpportunity,
                    targetBundleId: targetBundleId
                )
                startStructuralDiscoveryIfNeeded(
                    processIdentifier: event.targetProcessIdentifier
                )
                scheduleHostSettledVerificationIfNeeded(
                    for: event,
                    targetBundleId: targetBundleId
                )
            } else if shouldRefreshAfterCaretMove,
                      let processIdentifier = event.targetProcessIdentifier {
                await refreshSurfaceProof(RuntimeSurfaceProofRefresh(
                    reason: .caretMoved,
                    targetBundleId: targetBundleId,
                    targetProcessIdentifier: processIdentifier,
                    hostTextMutationGenerationFence:
                        HostTextMutationCaptureFence.latestGeneration(
                            for: processIdentifier
                        ),
                    hostTextMutationResolutionFence:
                        HostTextMutationCaptureFence
                            .latestRuntimeResolutionGeneration(
                                for: processIdentifier
                    )
                ))
            }
            return
        }
        guard await shouldForwardEventAfterGoogleDocsRouteGuard(event) else {
            return
        }
        let shouldRefreshAfterCaretMove = shouldRefreshSurfaceAfterCaretMove(event)
        let eventGeneration = lifecycleGeneration
        updateDraftTruth(for: event)
        if event.requiresRuntimeTextMutationRefresh {
            startStructuralDiscoveryIfNeeded(
                processIdentifier: event.targetProcessIdentifier
            )
        }
        await runtime.handle(
            event,
            suggestionOpportunity: suggestionOpportunity,
            targetBundleId: targetBundleId
        )
        if event.requiresRuntimeTextMutationRefresh {
            startStructuralDiscoveryIfNeeded(
                processIdentifier: event.targetProcessIdentifier
            )
        }
        scheduleHostSettledVerificationIfNeeded(
            for: event,
            targetBundleId: targetBundleId
        )
        guard shouldRefreshAfterCaretMove,
              eventGeneration == lifecycleGeneration,
              let processIdentifier = event.targetProcessIdentifier else {
            return
        }
        await refreshSurfaceProof(RuntimeSurfaceProofRefresh(
            reason: .caretMoved,
            targetBundleId: targetBundleId,
            targetProcessIdentifier: processIdentifier,
            hostTextMutationGenerationFence:
                HostTextMutationCaptureFence.latestGeneration(
                    for: processIdentifier
                ),
            hostTextMutationResolutionFence:
                HostTextMutationCaptureFence
                    .latestRuntimeResolutionGeneration(
                        for: processIdentifier
                    )
        ))
    }

    func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String
    ) {
        guard host.shouldRetryDeferredDisplayCommit(for: event),
              targetBundleId == appBundleId,
              let processIdentifier = event.targetProcessIdentifier else {
            return
        }
        let retryGeneration = lifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self,
                  self.lifecycleGeneration == retryGeneration else {
                return
            }
            _ = await self.runtime.retryDeferredDisplayCommit(
                processIdentifier: processIdentifier
            )
        }
    }

    fileprivate func injectionDidRecordDraftTruthMutation(
        _ injection: SuggestionAuthorizedInjection,
        surface: SuggestionSurfaceState,
        mutationFence: UInt64
    ) {
        guard injection.surfaceID == surface.surfaceID else {
            return
        }
        let inputBuffer = draftTruthSession.snapshot()
        let requirement = draftTruthSession.draftReadRequirement
        guard inputBuffer.surfaceID == surface.surfaceID,
              inputBuffer.mutationFence == mutationFence,
              case .authoritativeAfterHostSettlement(
                let requiredMutationFence
              ) = requirement,
              requiredMutationFence == mutationFence,
              let processIdentifier = inputBuffer.processIdentifier else {
            return
        }
        #if DEBUG
        let diagnosticContext = GoogleDocsHostSettlementDiagnosticContext(
            fields: [
                "trigger": "successfulInjection",
                "displayID": String(injection.displayID),
                "surfaceID": injection.surfaceID,
                "displayRevisionId": String(injection.revisionId),
                "surfaceRevisionId": String(surface.revisionId),
                "acceptedUnitCount": String(injection.acceptedUnitCount),
                "acceptedTextLength": String(injection.acceptedText.count),
                "injectedTextLength": String(injection.textToInject.count),
            ]
        )
        #else
        let diagnosticContext = GoogleDocsHostSettlementDiagnosticContext()
        #endif
        scheduleHostSettledVerification(
            processIdentifier: processIdentifier,
            requirement: requirement,
            targetBundleId: appBundleId,
            diagnosticContext: diagnosticContext
        )
    }

    fileprivate func injectedTextProofDidFail(
        _ outcome: GoogleDocsInjectedTextRollbackOutcome
    ) {
        let recoveryFence: GoogleDocsDraftTruthRecoveryFence
        let retainedRepresentableJournal: Bool
        switch outcome {
        case .ignored:
            return
        case .removed(let fence):
            recoveryFence = fence
            retainedRepresentableJournal = true
        case .invalidated(let fence):
            recoveryFence = fence
            retainedRepresentableJournal = false
        }

        guard recoveryRouteIsCurrent(recoveryFence) else { return }

        guard retainedRepresentableJournal else {
            // The settlement scheduled when the paste command was posted
            // belongs to the now-rejected segment. Do not cancel a newer
            // route's work until this asynchronous callback has proved that
            // it still belongs to the live Docs surface.
            cancelHostSettlementVerification()
            scheduleAuthoritativeInjectionRecoveryRefresh(
                recoveryFence,
                requiresCurrentDraftTruth: false
            )
            return
        }
        guard draftTruthRecoveryIsCurrent(recoveryFence) else { return }
        // A later journal mutation can already own the current settlement.
        // Replace it only when rollback produced the exact live recovery
        // requirement; otherwise the newer task must remain untouched.
        cancelHostSettlementVerification()

        switch recoveryFence.readRequirement {
        case .immediate:
            scheduleAuthoritativeInjectionRecoveryRefresh(
                recoveryFence,
                requiresCurrentDraftTruth: true
            )
        case .authoritativeAfterHostSettlement:
            #if DEBUG
            let diagnosticContext = GoogleDocsHostSettlementDiagnosticContext(
                fields: [
                    "trigger": "rejectedInjectionProof",
                    "surfaceID": recoveryFence.surfaceID,
                    "truthScopeID": recoveryFence.truthScopeID,
                ]
            )
            #else
            let diagnosticContext = GoogleDocsHostSettlementDiagnosticContext()
            #endif
            scheduleHostSettledVerification(
                processIdentifier: recoveryFence.processIdentifier,
                requirement: recoveryFence.readRequirement,
                targetBundleId: appBundleId,
                diagnosticContext: diagnosticContext,
                recoveryFence: recoveryFence
            )
        }
    }

    fileprivate func injectedTextProofDidSucceed(surfaceID: String) {
        scheduleInjectedTextVerificationIfNeeded(
            expectedSurfaceID: surfaceID,
            startsImmediately: true
        )
    }

    fileprivate func injectedTextTransactionDidFinishWithoutConsumptionProof(
        injectedTextID: UInt64,
        surfaceID: String,
        reason: String
    ) {
        let inputBuffer = draftTruthSession.snapshot()
        guard activeSurfaceTracker.surfaceID == surfaceID,
              inputBuffer.surfaceID == surfaceID,
              let processIdentifier = inputBuffer.processIdentifier,
              googleDocsRouteAcceptanceValidation(
                  processIdentifier: processIdentifier
              ).allowsAcceptance else {
            return
        }
        let generation = lifecycleGeneration
        let truthScopeID = inputBuffer.truthScopeID
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self,
                  generation == self.lifecycleGeneration,
                  self.activeSurfaceTracker.surfaceID == surfaceID else {
                return
            }
            let currentInputBuffer = self.draftTruthSession.snapshot()
            guard currentInputBuffer.truthScopeID == truthScopeID,
                  currentInputBuffer.surfaceID == surfaceID,
                  currentInputBuffer.processIdentifier == processIdentifier,
                  self.googleDocsRouteAcceptanceValidation(
                      processIdentifier: processIdentifier
                  ).allowsAcceptance else {
                return
            }
            let captureSnapshot = HostTextMutationCaptureFence.snapshot(
                for: processIdentifier
            )
            #if DEBUG
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(self.diagnosticNamespace).injectedTextTransaction.releaseRefresh",
                appBundleId: self.appBundleId,
                fields: [
                    "injectedTextID": String(injectedTextID),
                    "surfaceID": surfaceID,
                    "reason": reason,
                ]
            )
            #endif
            await self.refreshSurfaceProof(RuntimeSurfaceProofRefresh(
                reason: .hostTextSettled,
                targetBundleId: self.appBundleId,
                targetProcessIdentifier: processIdentifier,
                hostTextMutationGenerationFence:
                    captureSnapshot.capturedGeneration,
                hostTextMutationResolutionFence:
                    captureSnapshot.runtimeResolutionGeneration
            ))
        }
    }

    func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        if needsRuntimeSurfaceReset {
            await reset(surfaceID: nil, reason: "googleDocsFocusBoundaryBeforeRefresh")
            guard !needsRuntimeSurfaceReset else {
                return
            }
        }
        let refreshGeneration = lifecycleGeneration
        clearDraftTruthAfterCaretMoveIfNeeded(refresh)
        await settleCaretRefreshIfNeeded(refresh)
        guard refreshGeneration == lifecycleGeneration else {
            recordStaleRefreshIgnored(refresh, stage: "afterCaretSettle")
            return
        }
        await prepareDocsAccessibilityIfNeeded(
            processIdentifier: refresh.targetProcessIdentifier,
            context: "refresh.\(refresh.reason.rawValue)",
            generation: refreshGeneration,
            force: refresh.reason == .appSwitch ||
                refresh.reason == .mouseFocusChanged ||
                refresh.reason == .caretMoved
        )
        guard refreshGeneration == lifecycleGeneration else {
            recordStaleRefreshIgnored(refresh, stage: "afterAccessibilityPreparation")
            return
        }
        guard establishDraftTruthScope(
            processIdentifier: refresh.targetProcessIdentifier,
            context: "refresh.\(refresh.reason.rawValue)",
            hostTextMutationGenerationFence:
                refresh.hostTextMutationGenerationFence,
            hostTextMutationResolutionFence:
                refresh.hostTextMutationResolutionFence,
            allowsUnmutatedBaselineAcquisition: true
        ) else {
            return
        }
        await runtime.refreshSurfaceProof(refresh)
    }

    @discardableResult
    func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        await runtime.clearPhysicalSuggestionDisplay()
    }

    func cancelPendingWork(reason: String) {
        lifecycleGeneration += 1
        cancelHostSettlementVerification()
        cancelInjectedTextVerification()
        host.cancelPendingOutputWork(reason: reason)
        structuralDiscoveryTask?.cancel()
        structuralDiscoveryTask = nil
        runtime.cancelPendingWork(reason: reason)
    }

    func reset(surfaceID: String? = nil, reason: String = "resetRequested") async {
        let focusBoundaryGenerationAtResetStart = focusBoundaryResetGeneration
        lifecycleGeneration += 1
        cancelHostSettlementVerification()
        cancelInjectedTextVerification()
        host.cancelPendingOutputWork(reason: reason)
        structuralDiscoveryTask?.cancel()
        structuralDiscoveryTask = nil
        draftTruthSession.clear()
        if surfaceID == nil {
            activeSurfaceTracker.clear()
            routeCache.removeAll()
            docsAccessibilitySupportedDocuments.removeAll()
            clearBrowserHostObservation()
        } else {
            activeSurfaceTracker.clear(ifMatches: surfaceID)
        }
        await runtime.reset(surfaceID: surfaceID, reason: reason)
        completedFocusBoundaryResetGeneration = max(
            completedFocusBoundaryResetGeneration,
            focusBoundaryGenerationAtResetStart
        )
    }

    func googleDocsCurrentRouteAllowsTrackedSurfaceAcceptance(processIdentifier: pid_t?) -> Bool {
        googleDocsRouteAcceptanceValidation(processIdentifier: processIdentifier).allowsAcceptance
    }

    func googleDocsTrackedSurfaceIDForValidation() -> String? {
        activeSurfaceTracker.surfaceID
    }

    private func routingDecision(
        targetBundleId: String,
        processIdentifier: pid_t?,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId),
              browserRouteSnapshot.targetBundleId ==
                targetBundleId,
              let processIdentifier,
              processIdentifier == browserRouteSnapshot.processIdentifier,
              let url = browserRouteSnapshot.url else {
            if let processIdentifier {
                routeCache.removeValue(forKey: processIdentifier)
            }
            return .skip
        }
        let route = GoogleDocsBrowserRoute(url: url)
        guard route.isGoogleDocsDocument else {
            routeCache.removeValue(forKey: processIdentifier)
            return .skip
        }
        routeCache[processIdentifier] = GoogleDocsRouteCacheEntry(
            processIdentifier: processIdentifier,
            route: route
        )
        return .handle
    }

    private func requiresFocusBoundaryReset(for event: KeystrokeEvent) -> Bool {
        let hasCapturedTab: Bool
        if case .tab = event.type {
            hasCapturedTab = tabCaptureGate.hasCapturedTab(event)
        } else {
            hasCapturedTab = false
        }
        return host.requiresFocusBoundaryReset(
            for: event,
            hasCapturedTab: hasCapturedTab
        )
    }

    private func invalidateFocusScopedStateSynchronously(for event: KeystrokeEvent) {
        focusBoundaryResetGeneration &+= 1
        if focusBoundaryResetGeneration == 0 {
            focusBoundaryResetGeneration = 1
            completedFocusBoundaryResetGeneration = 0
        }
        draftTruthSession.clear()
        activeSurfaceTracker.clear()
        if let processIdentifier = event.targetProcessIdentifier {
            routeCache.removeValue(forKey: processIdentifier)
        } else {
            routeCache.removeAll()
        }
        cancelPendingWork(reason: "googleDocsFocusBoundary:\(event.type)")
    }

    private var needsRuntimeSurfaceReset: Bool {
        completedFocusBoundaryResetGeneration != focusBoundaryResetGeneration
    }

    private func updateDraftTruth(for event: KeystrokeEvent) {
        guard shouldUpdateDraftTruth(for: event) else {
            return
        }
        guard let processIdentifier = event.targetProcessIdentifier,
              let route = routeCache[processIdentifier],
              route.isGoogleDocsDocument,
              let documentID = route.documentID,
              let documentTabID = route.documentTabID else {
            draftTruthSession.clear()
            if case .navigation = event.type {
                activeSurfaceTracker.clear()
            }
            return
        }

        beginDraftTruthScope(
            processIdentifier: processIdentifier,
            documentID: documentID,
            documentTabID: documentTabID,
            hostTextMutationGenerationFence:
                event.hostTextMutationGeneration,
            hostTextMutationResolutionFence:
                event.hostTextMutationGeneration,
            allowsUnmutatedBaselineAcquisition: false
        )

        guard event.requiresRuntimeTextMutationRefresh,
              canProjectWithoutLiveInputBuffer(event) else {
            draftTruthSession.record(
                .invalidate,
                hostTextMutationGeneration:
                    event.hostTextMutationGeneration
            )
            if case .navigation = event.type {
                activeSurfaceTracker.clear()
            }
            return
        }

        switch event.type {
        case .character(let insertedText):
            draftTruthSession.record(
                .insert(insertedText),
                hostTextMutationGeneration:
                    event.hostTextMutationGeneration
            )
        case .backspace:
            draftTruthSession.record(
                .deleteBackward,
                hostTextMutationGeneration:
                    event.hostTextMutationGeneration
            )
        case .enter:
            draftTruthSession.record(
                .insert("\n"),
                hostTextMutationGeneration:
                    event.hostTextMutationGeneration
            )
        case .navigation, .tab, .escape, .modifier, .systemKey:
            draftTruthSession.record(
                .invalidate,
                hostTextMutationGeneration:
                    event.hostTextMutationGeneration
            )
        }
    }

    private func canProjectWithoutLiveInputBuffer(_ event: KeystrokeEvent) -> Bool {
        host.canProjectWithoutLiveRead(event)
    }

    @discardableResult
    private func establishDraftTruthScope(
        processIdentifier: pid_t?,
        context: String,
        hostTextMutationGenerationFence: UInt64?,
        hostTextMutationResolutionFence: UInt64?,
        allowsUnmutatedBaselineAcquisition: Bool
    ) -> Bool {
        guard let processIdentifier,
              let route =
                routeCache[processIdentifier],
              route.isGoogleDocsDocument,
              let documentID = route.documentID,
              let documentTabID = route.documentTabID else {
            draftTruthSession.clear()
            return false
        }
        beginDraftTruthScope(
            processIdentifier: processIdentifier,
            documentID: documentID,
            documentTabID: documentTabID,
            hostTextMutationGenerationFence:
                hostTextMutationGenerationFence,
            hostTextMutationResolutionFence:
                hostTextMutationResolutionFence,
            allowsUnmutatedBaselineAcquisition:
                allowsUnmutatedBaselineAcquisition
        )
        return true
    }

    private func beginDraftTruthScope(
        processIdentifier: pid_t,
        documentID: String,
        documentTabID: String,
        hostTextMutationGenerationFence: UInt64?,
        hostTextMutationResolutionFence: UInt64?,
        allowsUnmutatedBaselineAcquisition: Bool
    ) {
        draftTruthSession.begin(
            scope: GoogleDocsDraftTruthScope(
                opaqueID: [
                    host.identity.browserKind.rawValue,
                    String(processIdentifier),
                    documentID,
                    documentTabID,
                    String(focusBoundaryResetGeneration),
                ].joined(separator: ":"),
                expectedDocumentID: documentID,
                expectedDocumentTabID: documentTabID,
                browserKind: host.identity.browserKind,
                processIdentifier: processIdentifier
            ),
            hostTextMutationGenerationFence:
                hostTextMutationGenerationFence,
            hostTextMutationResolutionFence:
                hostTextMutationResolutionFence,
            allowsUnmutatedBaselineAcquisition:
                allowsUnmutatedBaselineAcquisition
        )
    }

    /// A normal projected read remains immediate. Only a physical mutation or
    /// accepted Tab injection that is still uncommitted after that path gets
    /// one debounced authoritative read, keeping host AX lag off the
    /// typing-critical path. Accepted Tab keeps its immediate optimistic
    /// refresh as well; this read is the bounded fallback when AX is still
    /// behind that first attempt.
    private func scheduleHostSettledVerificationIfNeeded(
        for event: KeystrokeEvent,
        targetBundleId: String
    ) {
        let isTabEvent: Bool
        if case .tab = event.type {
            isTabEvent = true
        } else {
            isTabEvent = false
        }
        let requirement = draftTruthSession.draftReadRequirement
        guard event.requiresRuntimeTextMutationRefresh || isTabEvent,
              let processIdentifier = event.targetProcessIdentifier,
              case .authoritativeAfterHostSettlement(let mutationFence) =
                requirement else {
            return
        }
        let inputBuffer = draftTruthSession.snapshot()
        guard inputBuffer.processIdentifier == processIdentifier,
              inputBuffer.mutationFence == mutationFence,
              inputBuffer.hostSettledMutationFence != mutationFence else {
            return
        }
        #if DEBUG
        var diagnosticFields = RuntimePipelineDiagnostics.eventFields(event)
        diagnosticFields["trigger"] = "inputEvent"
        let diagnosticContext = GoogleDocsHostSettlementDiagnosticContext(
            fields: diagnosticFields
        )
        #else
        let diagnosticContext = GoogleDocsHostSettlementDiagnosticContext()
        #endif
        scheduleHostSettledVerification(
            processIdentifier: processIdentifier,
            requirement: requirement,
            targetBundleId: targetBundleId,
            diagnosticContext: diagnosticContext
        )
    }

    private func scheduleHostSettledVerification(
        processIdentifier: pid_t,
        requirement: GoogleDocsDraftReadRequirement,
        targetBundleId: String,
        diagnosticContext: GoogleDocsHostSettlementDiagnosticContext,
        recoveryFence: GoogleDocsDraftTruthRecoveryFence? = nil
    ) {
        guard targetBundleId == appBundleId,
              case .authoritativeAfterHostSettlement(let mutationFence) =
                requirement,
              draftTruthSession.draftReadRequirement == requirement else {
            return
        }
        let inputBuffer = draftTruthSession.snapshot()
        guard inputBuffer.processIdentifier == processIdentifier,
              inputBuffer.mutationFence == mutationFence,
              inputBuffer.hostSettledMutationFence != mutationFence else {
            return
        }
        if let recoveryFence {
            guard draftTruthRecoveryIsCurrent(recoveryFence),
                  recoveryRouteIsCurrent(recoveryFence) else {
                return
            }
        }
        if hostSettlementRequirement == requirement,
           hostSettlementTask != nil {
            return
        }

        cancelHostSettlementVerification()
        hostSettlementRequirement = requirement
        let generation = lifecycleGeneration
        hostSettlementTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: Self.defaultCaretRefreshDelayNanoseconds
                )
            } catch {
                return
            }
            guard let self,
                  generation == self.lifecycleGeneration,
                  self.hostSettlementRequirement == requirement else {
                return
            }
            if let recoveryFence {
                guard self.draftTruthRecoveryIsCurrent(recoveryFence),
                      self.recoveryRouteIsCurrent(recoveryFence) else {
                    self.finishHostSettlementVerification(
                        requirement: requirement
                    )
                    return
                }
            }
            #if DEBUG
            var structuralDiscoveryAwaitMs: Double?
            #endif
            if let structuralDiscoveryTask = self.structuralDiscoveryTask {
                #if DEBUG
                let structuralAwaitStartedAt = DispatchTime.now().uptimeNanoseconds
                #endif
                await structuralDiscoveryTask.value
                #if DEBUG
                let structuralAwaitFinishedAt = DispatchTime.now().uptimeNanoseconds
                structuralDiscoveryAwaitMs = Double(
                    structuralAwaitFinishedAt - structuralAwaitStartedAt
                ) / 1_000_000
                #endif
                guard !Task.isCancelled,
                      generation == self.lifecycleGeneration,
                      self.hostSettlementRequirement == requirement else {
                    return
                }
                if let recoveryFence {
                    guard self.draftTruthRecoveryIsCurrent(recoveryFence),
                          self.recoveryRouteIsCurrent(recoveryFence) else {
                        self.finishHostSettlementVerification(
                            requirement: requirement
                        )
                        return
                    }
                }
            }
            let currentInputBuffer = self.draftTruthSession.snapshot()
            guard self.draftTruthSession.draftReadRequirement == requirement,
                  currentInputBuffer.processIdentifier == processIdentifier,
                  currentInputBuffer.mutationFence == mutationFence,
                  currentInputBuffer.hostSettledMutationFence != mutationFence else {
                self.finishHostSettlementVerification(
                    requirement: requirement
                )
                return
            }
            guard self.draftTruthSession.authorizeDraftRead(requirement) else {
                let shouldRefreshAfterInvalidation = recoveryFence.map {
                    self.invalidateDraftTruthForInjectionRecoveryIfCurrent($0)
                } ?? false
                self.finishHostSettlementVerification(
                    requirement: requirement
                )
                #if DEBUG
                self.recordHostSettlementUnavailable(
                    diagnosticContext.fields,
                    processIdentifier: processIdentifier,
                    mutationFence: mutationFence
                )
                #endif
                if let recoveryFence,
                   shouldRefreshAfterInvalidation {
                    self.scheduleAuthoritativeInjectionRecoveryRefresh(
                        recoveryFence,
                        requiresCurrentDraftTruth: false
                    )
                }
                return
            }
            self.finishHostSettlementVerification(
                requirement: requirement
            )
            if let recoveryFence,
               !self.recoveryRouteIsCurrent(recoveryFence) {
                return
            }
            let captureSnapshot = HostTextMutationCaptureFence.snapshot(
                for: processIdentifier
            )
            #if DEBUG
            var settledDiagnosticFields = diagnosticContext.fields
            settledDiagnosticFields["processIdentifier"] = String(
                processIdentifier
            )
            settledDiagnosticFields["mutationFence"] = String(mutationFence)
            settledDiagnosticFields["settleDelayMs"] = String(
                Double(Self.defaultCaretRefreshDelayNanoseconds) /
                    1_000_000
            )
            settledDiagnosticFields["structuralDiscoveryAwaitMs"] =
                structuralDiscoveryAwaitMs.map {
                    String(format: "%.2f", $0)
                } ?? "nil"
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(self.diagnosticNamespace).hostTextMutation.hostSettled",
                appBundleId: self.appBundleId,
                fields: settledDiagnosticFields
            )
            #endif
            await self.refreshSurfaceProof(RuntimeSurfaceProofRefresh(
                reason: .hostTextSettled,
                targetBundleId: targetBundleId,
                targetProcessIdentifier: processIdentifier,
                hostTextMutationGenerationFence:
                    captureSnapshot.capturedGeneration,
                hostTextMutationResolutionFence:
                    captureSnapshot.runtimeResolutionGeneration
            ))
            self.scheduleInjectedTextVerificationIfNeeded(
                expectedSurfaceID: self.draftTruthSession.snapshot().surfaceID,
                startsImmediately: false
            )
        }
        #if DEBUG
        var scheduledDiagnosticFields = diagnosticContext.fields
        scheduledDiagnosticFields["processIdentifier"] = String(
            processIdentifier
        )
        scheduledDiagnosticFields["mutationFence"] = String(mutationFence)
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).hostTextMutation.hostSettlementScheduled",
            appBundleId: appBundleId,
            fields: scheduledDiagnosticFields
        )
        #endif
    }

    private func draftTruthRecoveryIsCurrent(
        _ recoveryFence: GoogleDocsDraftTruthRecoveryFence
    ) -> Bool {
        let inputBuffer = draftTruthSession.snapshot()
        return inputBuffer.processIdentifier == recoveryFence.processIdentifier &&
            inputBuffer.truthScopeID == recoveryFence.truthScopeID &&
            inputBuffer.surfaceID == recoveryFence.surfaceID &&
            draftTruthSession.draftReadRequirement ==
                recoveryFence.readRequirement
    }

    private func recoveryRouteIsCurrent(
        _ recoveryFence: GoogleDocsDraftTruthRecoveryFence
    ) -> Bool {
        guard processTarget?.processIdentifier ==
                recoveryFence.processIdentifier,
              activeSurfaceTracker.surfaceID == recoveryFence.surfaceID else {
            return false
        }
        return googleDocsRouteAcceptanceValidation(
            processIdentifier: recoveryFence.processIdentifier,
            surfaceID: recoveryFence.surfaceID
        ).allowsAcceptance
    }

    private func invalidateDraftTruthForInjectionRecoveryIfCurrent(
        _ recoveryFence: GoogleDocsDraftTruthRecoveryFence
    ) -> Bool {
        guard recoveryRouteIsCurrent(recoveryFence),
              draftTruthRecoveryIsCurrent(recoveryFence) else {
            return false
        }
        draftTruthSession.clear()
        return true
    }

    private func scheduleAuthoritativeInjectionRecoveryRefresh(
        _ recoveryFence: GoogleDocsDraftTruthRecoveryFence,
        requiresCurrentDraftTruth: Bool
    ) {
        let generation = lifecycleGeneration
        Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: Self.defaultCaretRefreshDelayNanoseconds
                )
            } catch {
                return
            }
            guard let self,
                  generation == self.lifecycleGeneration,
                  self.recoveryRouteIsCurrent(recoveryFence) else {
                return
            }
            if requiresCurrentDraftTruth {
                guard self.draftTruthRecoveryIsCurrent(recoveryFence) else {
                    return
                }
            }
            let captureSnapshot = HostTextMutationCaptureFence.snapshot(
                for: recoveryFence.processIdentifier
            )
            await self.refreshSurfaceProof(RuntimeSurfaceProofRefresh(
                reason: .hostTextSettled,
                targetBundleId: self.appBundleId,
                targetProcessIdentifier: recoveryFence.processIdentifier,
                hostTextMutationGenerationFence:
                    captureSnapshot.capturedGeneration,
                hostTextMutationResolutionFence:
                    captureSnapshot.runtimeResolutionGeneration
            ))
        }
    }

    private func cancelHostSettlementVerification() {
        hostSettlementTask?.cancel()
        hostSettlementTask = nil
        hostSettlementRequirement = nil
    }

    private func scheduleInjectedTextVerificationIfNeeded(
        expectedSurfaceID: String?,
        startsImmediately: Bool
    ) {
        let inputBuffer = draftTruthSession.snapshot()
        guard inputBuffer.mustRetainInjectedTextProjection,
              inputBuffer.surfaceID == expectedSurfaceID,
              let surfaceID = inputBuffer.surfaceID,
              let processIdentifier = inputBuffer.processIdentifier,
              let mutationFence = inputBuffer.mutationFence else {
            return
        }
        if injectedTextVerificationFence == mutationFence,
           injectedTextVerificationTask != nil {
            return
        }

        cancelInjectedTextVerification()
        injectedTextVerificationFence = mutationFence
        let generation = lifecycleGeneration
        let truthScopeID = inputBuffer.truthScopeID
        injectedTextVerificationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for attempt in 0..<Self.injectedTextVerificationRetryCount {
                if !startsImmediately || attempt > 0 {
                    do {
                        try await Task.sleep(
                            nanoseconds: Self.defaultCaretRefreshDelayNanoseconds
                        )
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled,
                      generation == self.lifecycleGeneration,
                      self.activeSurfaceTracker.surfaceID == surfaceID else {
                    return
                }
                let currentInputBuffer = self.draftTruthSession.snapshot()
                guard currentInputBuffer.truthScopeID == truthScopeID,
                      currentInputBuffer.surfaceID == surfaceID,
                      currentInputBuffer.processIdentifier == processIdentifier,
                      currentInputBuffer.mutationFence == mutationFence,
                      currentInputBuffer.mustRetainInjectedTextProjection else {
                    self.finishInjectedTextVerification(
                        mutationFence: mutationFence
                    )
                    return
                }
                let captureSnapshot = HostTextMutationCaptureFence.snapshot(
                    for: processIdentifier
                )
                await self.refreshSurfaceProof(RuntimeSurfaceProofRefresh(
                    reason: .hostTextSettled,
                    targetBundleId: self.appBundleId,
                    targetProcessIdentifier: processIdentifier,
                    hostTextMutationGenerationFence:
                        captureSnapshot.capturedGeneration,
                    hostTextMutationResolutionFence:
                        captureSnapshot.runtimeResolutionGeneration
                ))
            }

            let unresolved = self.draftTruthSession.snapshot()
            #if DEBUG
            if unresolved.truthScopeID == truthScopeID,
               unresolved.surfaceID == surfaceID,
               unresolved.mutationFence == mutationFence,
               unresolved.mustRetainInjectedTextProjection {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.\(self.diagnosticNamespace).injectedTextVerification.exhausted",
                    appBundleId: self.appBundleId,
                    fields: [
                        "surfaceID": surfaceID,
                        "mutationFence": String(mutationFence),
                        "pendingInjectedTextCount": String(
                            unresolved.pendingInjectedTextCount
                        ),
                        "hostConsumedInjectedTextCount": String(
                            unresolved.hostConsumedInjectedTextCount
                        ),
                    ]
                )
            }
            #endif
            self.finishInjectedTextVerification(mutationFence: mutationFence)
        }
    }

    private func cancelInjectedTextVerification() {
        injectedTextVerificationTask?.cancel()
        injectedTextVerificationTask = nil
        injectedTextVerificationFence = nil
    }

    private func finishInjectedTextVerification(mutationFence: UInt64) {
        guard injectedTextVerificationFence == mutationFence else { return }
        injectedTextVerificationTask = nil
        injectedTextVerificationFence = nil
    }

    private func finishHostSettlementVerification(
        requirement: GoogleDocsDraftReadRequirement
    ) {
        guard hostSettlementRequirement == requirement else { return }
        hostSettlementTask = nil
        hostSettlementRequirement = nil
    }

    #if DEBUG
    private func recordHostSettlementUnavailable(
        _ diagnosticFields: [String: String],
        processIdentifier: pid_t,
        mutationFence: UInt64
    ) {
        var fields = diagnosticFields
        fields["processIdentifier"] = String(processIdentifier)
        fields["mutationFence"] = String(mutationFence)
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).hostTextMutation.hostSettlementUnavailable",
            appBundleId: appBundleId,
            fields: fields
        )
    }
    #endif

    private func startStructuralDiscoveryIfNeeded(
        processIdentifier: pid_t?
    ) {
        guard structuralDiscoveryTask == nil,
              let structuralDiscoveryPreparer,
              let processIdentifier,
              structuralDiscoveryRequired?(processIdentifier) ?? true else {
            return
        }
        let generation = lifecycleGeneration
        structuralDiscoveryTask = Task { @MainActor [weak self] in
            await structuralDiscoveryPreparer(processIdentifier)
            guard let self,
                  generation == self.lifecycleGeneration else {
                return
            }
            self.structuralDiscoveryTask = nil
        }
    }

    private func shouldRefreshSurfaceAfterCaretMove(_ event: KeystrokeEvent) -> Bool {
        host.shouldRefreshSurfaceAfterCaretMove(event)
    }

    private func settleCaretRefreshIfNeeded(_ refresh: RuntimeSurfaceProofRefresh) async {
        await host.settleCaretRefreshIfNeeded(refresh)
    }

    private func clearDraftTruthAfterCaretMoveIfNeeded(_ refresh: RuntimeSurfaceProofRefresh) {
        guard host.shouldClearDraftTruth(for: refresh) else {
            return
        }
        draftTruthSession.clear()
        activeSurfaceTracker.clear()
    }

    private func focusScopedTrackedSurfaceID(processIdentifier: pid_t) -> String? {
        guard let trackedSurfaceID = activeSurfaceTracker.surfaceID else {
            return nil
        }
        guard let cachedRoute = routeCache[processIdentifier],
              cachedRoute.matches(surfaceID: trackedSurfaceID) else {
            activeSurfaceTracker.clear(ifMatches: trackedSurfaceID)
            return nil
        }
        return trackedSurfaceID
    }

    private func shouldForwardEventAfterGoogleDocsRouteGuard(_ event: KeystrokeEvent) async -> Bool {
        guard case .tab = event.type else {
            return true
        }
        let validation = googleDocsRouteAcceptanceValidation(
            processIdentifier: event.targetProcessIdentifier
        )
        guard validation.allowsAcceptance else {
            recordGoogleDocsRouteRejectedBeforeTabAcceptance(validation)
            await reset(surfaceID: nil, reason: "googleDocsRouteChangedBeforeTabAcceptance")
            return false
        }
        return true
    }

    private func googleDocsRouteAcceptanceValidation(
        processIdentifier: pid_t?
    ) -> GoogleDocsRouteAcceptanceValidation {
        guard let surfaceID = activeSurfaceTracker.surfaceID else {
            return GoogleDocsRouteAcceptanceValidation(
                allowsAcceptance: true,
                reason: "noTrackedSurface",
                processIdentifier: processIdentifier,
                routeURL: nil,
                routeDocumentID: nil,
                surfaceID: nil,
                surfaceDocumentID: nil
            )
        }
        return googleDocsRouteAcceptanceValidation(
            processIdentifier: processIdentifier,
            surfaceID: surfaceID
        )
    }

    private func googleDocsRouteAcceptanceValidation(
        processIdentifier: pid_t?,
        surfaceID: String
    ) -> GoogleDocsRouteAcceptanceValidation {
        let binding =
            browserHostObservationBinding
        return Self.googleDocsRouteAcceptanceValidation(
            processIdentifier:
                processIdentifier,
            surfaceID: surfaceID,
            routeProvider: {
                processIdentifier in
                Self.boundGoogleDocsRoute(
                    processIdentifier:
                    processIdentifier,
                    binding:
                        binding
                )
            }
        )
    }

    private func recordGoogleDocsRouteRejectedBeforeTabAcceptance(
        _ validation: GoogleDocsRouteAcceptanceValidation
    ) {
        Self.recordGoogleDocsRouteRejected(
            validation,
            eventName: "runtimePipeline.\(diagnosticNamespace).tab.routeRejectedBeforeAcceptance",
            appBundleId: appBundleId
        )
    }

    private static func googleDocsRouteAcceptanceValidation(
        processIdentifier: pid_t?,
        surfaceID: String,
        routeProvider:
            @MainActor (pid_t) -> GoogleDocsBrowserRoute?
    ) -> GoogleDocsRouteAcceptanceValidation {
        let surfaceDocumentID = GoogleDocsBrowserRoute.documentID(
            fromSurfaceID: surfaceID
        )
        guard let processIdentifier else {
            return GoogleDocsRouteAcceptanceValidation(
                allowsAcceptance: false,
                reason: "missingProcessIdentifier",
                processIdentifier: nil,
                routeURL: nil,
                routeDocumentID: nil,
                surfaceID: surfaceID,
                surfaceDocumentID: surfaceDocumentID
            )
        }
        let route = routeProvider(
            processIdentifier
        )
        let routeURL = route?.url
        let routeDocumentID = route?.documentID
        let allowsAcceptance = route?.matches(surfaceID: surfaceID) == true
        return GoogleDocsRouteAcceptanceValidation(
            allowsAcceptance: allowsAcceptance,
            reason: allowsAcceptance ? "matchedDocument" : "documentMismatch",
            processIdentifier: processIdentifier,
            routeURL: routeURL,
            routeDocumentID: routeDocumentID,
            surfaceID: surfaceID,
            surfaceDocumentID: surfaceDocumentID
        )
    }

    private static func boundGoogleDocsRoute(
        processIdentifier: pid_t,
        binding: BrowserHostObservationBinding
    ) -> GoogleDocsBrowserRoute? {
        guard binding.isCurrent(
            processIdentifier:
                processIdentifier
        ),
              case .available(let routeProof) =
                binding.routeEvidence else {
            return nil
        }
        return GoogleDocsBrowserRoute(
            url: routeProof.url
        )
    }

    private static func recordGoogleDocsRouteRejected(
        _ validation: GoogleDocsRouteAcceptanceValidation,
        eventName: String,
        appBundleId: String
    ) {
        RuntimePipelineDiagnostics.record(
            eventName,
            appBundleId: appBundleId,
            fields: [
                "reason": validation.reason,
                "processIdentifier": validation.processIdentifier.map(String.init) ?? "nil",
                "routeURL": validation.routeURL ?? "nil",
                "routeDocumentID": validation.routeDocumentID ?? "nil",
                "surfaceID": validation.surfaceID ?? "nil",
                "surfaceDocumentID": validation.surfaceDocumentID ?? "nil",
            ]
        )
    }

    private func prepareDocsAccessibilityIfNeeded(
        processIdentifier: pid_t?,
        context: String,
        generation: UInt64,
        force: Bool = false
    ) async {
        guard generation == lifecycleGeneration else {
            return
        }
        guard let docsAccessibilityPreparer,
              let processIdentifier,
              let root = routeRoot(
                processIdentifier: processIdentifier,
                context: "docsAccessibility.\(context)"
              ) else {
            return
        }
        guard let route =
                routeCache[processIdentifier] else {
            guard generation == lifecycleGeneration else {
                return
            }
            routeCache.removeValue(forKey: processIdentifier)
            return
        }
        guard generation == lifecycleGeneration else {
            return
        }
        guard let documentID = route.documentID,
              let documentTabID = route.documentTabID else { return }
        let cacheKey = GoogleDocsAccessibilitySupportKey(
            processIdentifier: processIdentifier,
            documentID: documentID,
            documentTabID: documentTabID
        )
        let supportWasPreviouslyKnown = docsAccessibilitySupportedDocuments.contains(cacheKey)
        guard force || !supportWasPreviouslyKnown else {
            return
        }
        let report = await docsAccessibilityPreparer(root, processIdentifier, context)
        guard generation == lifecycleGeneration else {
            return
        }
        if report.after.hasRequiredAccessibilitySupport {
            docsAccessibilitySupportedDocuments.insert(cacheKey)
        } else {
            docsAccessibilitySupportedDocuments.remove(cacheKey)
        }
        recordDocsAccessibilityPreparation(
            report,
            processIdentifier: processIdentifier,
            context: context,
            supportWasPreviouslyKnown: supportWasPreviouslyKnown
        )
    }

    private func recordStaleRefreshIgnored(
        _ refresh: RuntimeSurfaceProofRefresh,
        stage: String
    ) {
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace)SurfaceProofRefresh.ignored",
            appBundleId: appBundleId,
            fields: [
                "reason": refresh.reason.rawValue,
                "targetBundleId": refresh.targetBundleId ?? "nil",
                "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                "ignoredReason": "staleGeneration",
                "stage": stage,
            ]
        )
    }

    private func recordDocsAccessibilityPreparation(
        _ report: GoogleDocsAccessibilityPreparationReport,
        processIdentifier: pid_t,
        context: String,
        supportWasPreviouslyKnown: Bool
    ) {
        guard report.attemptedShortcut ||
            !report.before.hasRequiredAccessibilitySupport ||
            (!supportWasPreviouslyKnown && !report.before.isReadyForContracts) else {
            return
        }
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).docsAccessibility.preparation",
            appBundleId: appBundleId,
            fields: [
                "context": context,
                "processIdentifier": String(processIdentifier),
                "supportWasPreviouslyKnown": RuntimePipelineDiagnostics.bool(supportWasPreviouslyKnown),
                "before.ready": RuntimePipelineDiagnostics.bool(report.before.isReadyForContracts),
                "after.ready": RuntimePipelineDiagnostics.bool(report.after.isReadyForContracts),
                "before.hasRequiredAccessibilitySupport": RuntimePipelineDiagnostics.bool(
                    report.before.hasRequiredAccessibilitySupport
                ),
                "after.hasRequiredAccessibilitySupport": RuntimePipelineDiagnostics.bool(
                    report.after.hasRequiredAccessibilitySupport
                ),
                "before.hasFocusedBody": RuntimePipelineDiagnostics.bool(report.before.hasFocusedBody),
                "before.hasReadableDocumentText": RuntimePipelineDiagnostics.bool(
                    report.before.hasReadableDocumentText
                ),
                "before.hasPlacement": RuntimePipelineDiagnostics.bool(report.before.hasPlacement),
                "before.hasBrailleSupport": RuntimePipelineDiagnostics.bool(report.before.hasBrailleSupport),
                "before.isAtSupportedDocumentEnd": RuntimePipelineDiagnostics.bool(
                    report.before.isAtSupportedDocumentEnd
                ),
                "before.missingReasons": report.before.missingReasons.joined(separator: "|"),
                "after.missingReasons": report.after.missingReasons.joined(separator: "|"),
                "actions": report.actions.isEmpty ? "none" : report.actions.joined(separator: "|"),
                "screenReaderShortcut": report.screenReaderShortcut?.reason ?? "notAttempted",
                "brailleShortcut": report.brailleShortcut?.reason ?? "notAttempted",
                "screenReaderPollCount": String(report.screenReaderPollCount),
                "screenReaderPollTimedOut": RuntimePipelineDiagnostics.bool(report.screenReaderPollTimedOut),
                "braillePollCount": String(report.braillePollCount),
                "braillePollTimedOut": RuntimePipelineDiagnostics.bool(report.braillePollTimedOut),
            ]
        )
    }

    private func shouldUpdateDraftTruth(for event: KeystrokeEvent) -> Bool {
        if event.requiresRuntimeTextMutationRefresh {
            return true
        }
        switch event.type {
        case .navigation:
            return true
        case .character(let character):
            return event.modifiers.contains(.command) &&
                ["a"].contains(character.lowercased())
        case .backspace, .enter, .tab, .escape, .modifier, .systemKey:
            return false
        }
    }

    private func routeRoot(
        processIdentifier: pid_t,
        context: String
    ) -> AXUIElement? {
        _ = context
        return routeRootProvider(
            processIdentifier
        )
    }
}

private struct GoogleDocsRouteCacheEntry: Equatable {
    let processIdentifier: pid_t
    let route: GoogleDocsBrowserRoute

    var url: String { route.url }
    var documentID: String? { route.documentID }
    var documentTabID: String? { route.documentTabID }

    var isGoogleDocsDocument: Bool {
        route.isGoogleDocsDocument
    }

    func matches(surfaceID: String) -> Bool {
        route.matches(surfaceID: surfaceID)
    }
}

private struct GoogleDocsAccessibilitySupportKey: Hashable {
    let processIdentifier: pid_t
    let documentID: String
    let documentTabID: String
}

@MainActor
private final class GoogleDocsActiveSurfaceTracker {
    private(set) var surfaceID: String?

    func record(_ surfaceID: String) {
        self.surfaceID = surfaceID
    }

    func clear() {
        surfaceID = nil
    }

    func clear(ifMatches targetSurfaceID: String?) {
        guard targetSurfaceID == nil || surfaceID == targetSurfaceID else {
            return
        }
        surfaceID = nil
    }
}

private struct GoogleDocsRouteAcceptanceValidation {
    let allowsAcceptance: Bool
    let reason: String
    let processIdentifier: pid_t?
    let routeURL: String?
    let routeDocumentID: String?
    let surfaceID: String?
    let surfaceDocumentID: String?
}
