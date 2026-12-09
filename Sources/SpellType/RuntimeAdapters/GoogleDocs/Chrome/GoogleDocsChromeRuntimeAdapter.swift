import AppKit
import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
private final class GoogleDocsChromeRuntimeHost: GoogleDocsRuntimeHost {
    let identity = GoogleDocsRuntimeHostIdentity(
        browserKind: .chrome,
        appBundleID: ChromeHostAppIdentity.bundleId,
        diagnosticNamespace: "googleDocsChrome",
        runtimeAdapterID: "googleDocs.chrome"
    )

    let autocompleteConfiguration = AutocompleteSessionConfiguration()

    private let surfaceAdapter: GoogleDocsChromeSurfaceAdapter
    private let bridgeActivator: LiveAXHostAccessibilityBridgeActivator
    private let inputPolicy = GoogleDocsRuntimeInputPolicy(
        enterBehavior: .focusBoundary
    )
    private let caretPolicy = GoogleDocsRuntimeCaretPolicy
        .authoritativeAfterSettle(
            delayNanoseconds:
                GoogleDocsRuntimeCoordinator.defaultCaretRefreshDelayNanoseconds
        )

    init(
        surfaceAdapter: GoogleDocsChromeSurfaceAdapter =
            GoogleDocsChromeSurfaceAdapter(),
        bridgeActivator: LiveAXHostAccessibilityBridgeActivator =
            LiveAXHostAccessibilityBridgeActivator()
    ) {
        self.surfaceAdapter = surfaceAdapter
        self.bridgeActivator = bridgeActivator
    }

    func surfaceContractsReadAttempt(
        from root: AXUIElement?,
        pageURL: String?,
        revisionID: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSurfaceContractsReadAttempt {
        surfaceAdapter.surfaceContractsReadAttempt(
            from: root,
            pageURL: pageURL,
            revisionId: revisionID,
            inputBuffer: inputBuffer
        )
    }

    func suggestionSurfaceRead(
        from root: AXUIElement?,
        pageURL: String?,
        revisionID: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSuggestionSurfaceRead? {
        surfaceAdapter.suggestionSurfaceRead(
            from: root,
            pageURL: pageURL,
            revisionId: revisionID,
            inputBuffer: inputBuffer
        )
    }

    func suggestionSurfaceState(
        from root: AXUIElement?,
        pageURL: String?,
        revisionID: UInt64
    ) -> SuggestionSurfaceState? {
        surfaceAdapter.suggestionSurfaceState(
            from: root,
            pageURL: pageURL,
            revisionId: revisionID
        )
    }

    func accessibilityReadiness(
        from root: AXUIElement,
        pageURL: String?
    ) -> GoogleDocsAccessibilityReadiness {
        surfaceAdapter.accessibilityReadiness(
            from: root,
            pageURL: pageURL
        )
    }

    func requiresStructuralDiscovery() -> Bool {
        surfaceAdapter.requiresStructuralDiscovery()
    }

    func prepareStructuralDiscovery(
        from root: AXUIElement?,
        pageURL: String?
    ) async {
        await surfaceAdapter
            .prepareStructuralDiscovery(
                from: root,
                pageURL: pageURL
            )
    }

    func invalidateRetainedSurfaceObservation() {
        surfaceAdapter
            .invalidateRetainedSurfaceObservation()
    }

    func prepareLiveSurfaceRead(from root: AXUIElement) {
        _ = bridgeActivator.activateChromiumAccessibility(on: root)
    }

    func makeOutputExecutor(
        context: GoogleDocsRuntimeOutputContext
    ) -> any SuggestionOutputExecuting {
        let liveInjectionSurfaceProvider:
            @MainActor (
                SuggestionSurfaceState,
                SuggestionSurfaceState
            ) -> SuggestionSurfaceState? = { [surfaceAdapter, bridgeActivator] currentProof, renderedProof in
                guard let processIdentifier =
                    context.processTarget.processIdentifier,
                      let root =
                        context.validatedRootProvider(
                            processIdentifier
                        ) else {
                    return nil
                }
                _ = bridgeActivator.activateChromiumAccessibility(on: root)
                return surfaceAdapter.injectionSurfaceState(
                    from: root,
                    pageURL:
                        context
                            .routeURLProvider(),
                    revisionId: currentProof.revisionId,
                    currentProof: currentProof,
                    renderedProof: renderedProof,
                    inputBuffer: context.draftTruthSession.snapshot()
                )
            }
        let renderSurfaceAuthorizationProvider:
            @MainActor (
                SuggestionSurfaceState,
                SuggestionSurfaceState
            ) -> GoogleDocsChromeRenderSurfaceAuthorizationResult = {
                [surfaceAdapter, bridgeActivator] currentProof, renderedProof in
                guard let processIdentifier =
                    context.processTarget.processIdentifier,
                      let root =
                        context.validatedRootProvider(
                            processIdentifier
                        ) else {
                    return .definitiveRejected
                }
                _ = bridgeActivator.activateChromiumAccessibility(on: root)
                return surfaceAdapter.renewingRenderSurfaceAuthorizationResult(
                    from: root,
                    pageURL:
                        context
                            .routeURLProvider(),
                    revisionId: currentProof.revisionId,
                    currentProof: currentProof,
                    renderedProof: renderedProof,
                    draftTruthSession: context.draftTruthSession
                )
            }
        return GoogleDocsChromeRuntimeAdapter.makeChromeOutputExecutor(
            draftTruthSession: context.draftTruthSession,
            didInjectText: { text, surfaceID in
                _ = context.didRecordInjectedText(text, surfaceID)
            },
            didInject: context.didCompleteInjection,
            canInjectIntoSurface: context.canInjectIntoSurface,
            liveSurfaceProvider: context.liveSurfaceProvider,
            liveInjectionSurfaceProvider: liveInjectionSurfaceProvider,
            renderSurfaceAuthorizationProvider:
                renderSurfaceAuthorizationProvider,
            diagnosticAppBundleId: identity.appBundleID,
            diagnosticBrowserKind: identity.browserKind.rawValue
        )
    }

    func shouldDeferReplacementRender(
        tabCaptureGate: RuntimeTabCaptureGate
    ) -> Bool {
        tabCaptureGate.hasOrderedTextMutationInFlight
    }

    func shouldRetryDeferredDisplayCommit(for event: KeystrokeEvent) -> Bool {
        _ = event
        return true
    }

    func projectedDisplayReadiness(
        for event: KeystrokeEvent
    ) -> SuggestionKeystrokeProjectionDisplayReadiness {
        inputPolicy.projectedDisplayReadiness(for: event)
    }

    func projectsEnterAsNewline(_ event: KeystrokeEvent) -> Bool {
        inputPolicy.projectsEnterAsNewline(event)
    }

    func requiresFocusBoundaryReset(
        for event: KeystrokeEvent,
        hasCapturedTab: Bool
    ) -> Bool {
        inputPolicy.requiresFocusBoundaryReset(
            for: event,
            hasCapturedTab: hasCapturedTab
        )
    }

    func canProjectWithoutLiveRead(_ event: KeystrokeEvent) -> Bool {
        inputPolicy.canProjectWithoutLiveRead(event)
    }

    func shouldRefreshSurfaceAfterCaretMove(_ event: KeystrokeEvent) -> Bool {
        caretPolicy.shouldRefreshSurfaceAfterCaretMove(event)
    }

    func settleCaretRefreshIfNeeded(
        _ refresh: RuntimeSurfaceProofRefresh
    ) async {
        await caretPolicy.settleIfNeeded(refresh)
    }

    func shouldClearDraftTruth(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> Bool {
        caretPolicy.shouldClearDraftTruth(for: refresh)
    }
}

@MainActor
public final class GoogleDocsChromeRuntimeAdapter: RuntimeAdapter {
    private let coordinator: GoogleDocsRuntimeCoordinator

    private init(coordinator: GoogleDocsRuntimeCoordinator) {
        self.coordinator = coordinator
    }

    public static func live(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> GoogleDocsChromeRuntimeAdapter {
        GoogleDocsChromeRuntimeAdapter(
            coordinator: GoogleDocsRuntimeCoordinator.live(
                host: GoogleDocsChromeRuntimeHost(),
                tabCaptureGate: tabCaptureGate
            )
        )
    }

    static func makeChromeOutputExecutor(
        draftTruthSession: GoogleDocsDraftTruthSession,
        textInjector: any NativeTextInjecting = NativeKeyboardTextInjector(),
        didInjectText: (@MainActor (String, String) -> Void)? = nil,
        didInject: @escaping @MainActor (
            SuggestionAuthorizedInjection,
            SuggestionSurfaceState
        ) -> Void = { _, _ in },
        canInjectIntoSurface: @escaping @MainActor (SuggestionSurfaceState) -> Bool = { _ in true },
        liveSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState? = { _ in nil },
        liveInjectionSurfaceProvider:
            @escaping @MainActor (
                SuggestionSurfaceState,
                SuggestionSurfaceState
            ) -> SuggestionSurfaceState? = { _, _ in nil },
        renderSurfaceAuthorizationProvider:
            @escaping @MainActor (
                SuggestionSurfaceState,
                SuggestionSurfaceState
            ) -> GoogleDocsChromeRenderSurfaceAuthorizationResult = { _, _ in
                .definitiveRejected
            },
        diagnosticAppBundleId: String = ChromeHostAppIdentity.bundleId,
        diagnosticBrowserKind: String = GoogleDocsBrowserKind.chrome.rawValue
    ) -> GoogleDocsChromeOutputExecutor {
        let resolvedDidInjectText: @MainActor (String, String) -> Void
        if let didInjectText {
            resolvedDidInjectText = didInjectText
        } else {
            resolvedDidInjectText = { text, surfaceID in
                _ = draftTruthSession.recordInjectedText(
                    text,
                    surfaceID: surfaceID
                )
            }
        }
        return GoogleDocsChromeOutputExecutor(
            textInjector: textInjector,
            didInjectText: resolvedDidInjectText,
            didInject: didInject,
            canInjectIntoSurface: canInjectIntoSurface,
            liveSurfaceProvider: liveSurfaceProvider,
            liveInjectionSurfaceProvider: liveInjectionSurfaceProvider,
            renderSurfaceAuthorizationProvider:
                renderSurfaceAuthorizationProvider,
            diagnosticAppBundleId: diagnosticAppBundleId,
            diagnosticBrowserKind: diagnosticBrowserKind
        )
    }

    public var runtimeAdapterID: String { coordinator.runtimeAdapterID }
    public var supportsPretypingSurfaceAcquisition: Bool {
        coordinator.supportsPretypingSurfaceAcquisition
    }

    public func canHandle(targetBundleId: String) -> Bool {
        coordinator.canHandle(targetBundleId: targetBundleId)
    }

    func bindBrowserHostObservation(
        _ browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot
    ) {
        coordinator.bindBrowserHostObservation(
            browserRouteSnapshot
        )
    }

    func clearBrowserHostObservation() {
        coordinator.clearBrowserHostObservation()
    }

    public func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        coordinator.routingDecision(for: event, targetBundleId: targetBundleId)
    }

    func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        coordinator.routingDecision(
            for: event,
            targetBundleId: targetBundleId,
            browserRouteSnapshot: browserRouteSnapshot
        )
    }

    func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        coordinator.routingDecision(
            for: observation,
            targetBundleId: targetBundleId,
            browserRouteSnapshot: browserRouteSnapshot
        )
    }

    public func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        coordinator.routingDecision(for: refresh, targetBundleId: targetBundleId)
    }

    func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        coordinator.routingDecision(
            for: refresh,
            targetBundleId: targetBundleId,
            browserRouteSnapshot: browserRouteSnapshot
        )
    }

    public func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String
    ) async {
        await coordinator.handle(
            event,
            suggestionOpportunity: suggestionOpportunity,
            targetBundleId: targetBundleId
        )
    }

    public func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String
    ) {
        coordinator.inputResolutionDidComplete(
            event,
            targetBundleId: targetBundleId
        )
    }

    public func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        await coordinator.refreshSurfaceProof(refresh)
    }

    public func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        await coordinator.clearPhysicalSuggestionDisplay()
    }

    public func cancelPendingWork(reason: String) {
        coordinator.cancelPendingWork(reason: reason)
    }

    public func reset(surfaceID: String?, reason: String) async {
        await coordinator.reset(surfaceID: surfaceID, reason: reason)
    }
}

extension GoogleDocsChromeRuntimeAdapter: RuntimeBrowserRoutingAdapter {}
