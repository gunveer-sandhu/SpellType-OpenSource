import AppKit
import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters

@MainActor
private final class GoogleDocsSafariRuntimeHost: GoogleDocsRuntimeHost {
    let identity = GoogleDocsRuntimeHostIdentity(
        browserKind: .safari,
        appBundleID: SafariHostAppIdentity.bundleId,
        diagnosticNamespace: "googleDocsSafari",
        runtimeAdapterID: "googleDocs.safari"
    )

    let autocompleteConfiguration = AutocompleteSessionConfiguration()
    private let surfaceAdapter: GoogleDocsSafariSurfaceAdapter
    private let inputPolicy = GoogleDocsRuntimeInputPolicy(
        enterBehavior: .projectedNewline
    )
    private let caretPolicy = GoogleDocsRuntimeCaretPolicy
        .authoritativeAfterSettle(
            delayNanoseconds:
                GoogleDocsRuntimeCoordinator.defaultCaretRefreshDelayNanoseconds
        )
    private weak var outputExecutor: GoogleDocsSafariOutputExecutor?

    init(
        surfaceAdapter: GoogleDocsSafariSurfaceAdapter =
            GoogleDocsSafariSurfaceAdapter()
    ) {
        self.surfaceAdapter = surfaceAdapter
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
        _ = root
    }

    func makeOutputExecutor(
        context: GoogleDocsRuntimeOutputContext
    ) -> any SuggestionOutputExecuting {
        let outputExecutor = GoogleDocsSafariOutputExecutor(
            processIdentifierProvider: {
                context.processTarget.processIdentifier
            },
            livePlacementProvider: { [surfaceAdapter] in
                guard let processIdentifier =
                    context.processTarget.processIdentifier,
                      let root =
                        context.validatedRootProvider(
                            processIdentifier
                        ) else {
                    return nil
                }
                return surfaceAdapter.placementProof(
                    from: root,
                    pageURL:
                        context
                            .routeURLProvider()
                )
            },
            liveSurfaceProvider: context.liveSurfaceProvider,
            didInjectText: context.didRecordInjectedText,
            didInject: context.didCompleteInjection,
            onPostPasteProofFailed: { surfaceID, _, injectedTextID in
                guard let injectedTextID else { return }
                context.didRejectInjectedTextProof(
                    injectedTextID,
                    surfaceID
                )
            },
            onPostPasteProofSucceeded: { surfaceID, injectedTextID in
                guard let injectedTextID else { return }
                context.didConfirmInjectedTextProof(
                    injectedTextID,
                    surfaceID
                )
            },
            onPostPasteTransactionFinishedWithoutConsumptionProof: {
                surfaceID, injectedTextID, reason in
                context.didFinishInjectedTextTransactionWithoutConsumptionProof(
                    injectedTextID,
                    surfaceID,
                    reason
                )
            },
            recordFontSizeProof: {
                [surfaceAdapter] surfaceID, text, beforePlacement, afterPlacement in
                surfaceAdapter.recordFontSizeProof(
                    surfaceID: surfaceID,
                    text: text,
                    beforePlacement: beforePlacement,
                    afterPlacement: afterPlacement
                )
            },
            canInjectIntoSurface: context.canInjectIntoSurface
        )
        self.outputExecutor = outputExecutor
        return outputExecutor
    }

    func cancelPendingOutputWork(reason: String) {
        outputExecutor?.cancelPendingInjectionProofs(reason: reason)
    }

    func shouldDeferReplacementRender(
        tabCaptureGate: RuntimeTabCaptureGate
    ) -> Bool {
        _ = tabCaptureGate
        return false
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
public final class GoogleDocsSafariRuntimeAdapter: RuntimeAdapter {
    private let coordinator: GoogleDocsRuntimeCoordinator

    private init(coordinator: GoogleDocsRuntimeCoordinator) {
        self.coordinator = coordinator
    }

    public static func live(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> GoogleDocsSafariRuntimeAdapter {
        GoogleDocsSafariRuntimeAdapter(
            coordinator: GoogleDocsRuntimeCoordinator.live(
                host: GoogleDocsSafariRuntimeHost(),
                tabCaptureGate: tabCaptureGate
            )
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

extension GoogleDocsSafariRuntimeAdapter: RuntimeBrowserRoutingAdapter {}
