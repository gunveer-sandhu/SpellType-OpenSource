import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

struct GoogleDocsRuntimeHostIdentity: Equatable, Sendable {
    let browserKind: GoogleDocsBrowserKind
    let appBundleID: String
    let diagnosticNamespace: String
    let runtimeAdapterID: String
}

@MainActor
struct GoogleDocsRuntimeOutputContext {
    let processTarget: RuntimeAXProcessTarget
    let validatedRootProvider:
        @MainActor (pid_t) -> AXUIElement?
    let routeURLProvider:
        @MainActor () -> String?
    let draftTruthSession: GoogleDocsDraftTruthSession
    let canInjectIntoSurface: @MainActor (SuggestionSurfaceState) -> Bool
    let liveSurfaceProvider: @MainActor (UInt64) -> SuggestionSurfaceState?
    let didRecordInjectedText: @MainActor (String, String) -> UInt64?
    let didCompleteInjection: @MainActor (
        SuggestionAuthorizedInjection,
        SuggestionSurfaceState
    ) -> Void
    let didConfirmInjectedTextProof: @MainActor (UInt64, String) -> Void
    let didRejectInjectedTextProof: @MainActor (UInt64, String) -> Void
    let didFinishInjectedTextTransactionWithoutConsumptionProof:
        @MainActor (UInt64, String, String) -> Void
}

/// Browser boundary for the shared Google Docs runtime pipeline. The
/// coordinator owns lifecycle, routing, journal reconciliation, and settlement
/// sequencing; concrete hosts own browser-specific surface access, output, and
/// input/caret policy.
@MainActor
protocol GoogleDocsRuntimeHost: AnyObject {
    var identity: GoogleDocsRuntimeHostIdentity { get }
    var autocompleteConfiguration: AutocompleteSessionConfiguration { get }

    func surfaceContractsReadAttempt(
        from root: AXUIElement?,
        pageURL: String?,
        revisionID: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSurfaceContractsReadAttempt
    func suggestionSurfaceRead(
        from root: AXUIElement?,
        pageURL: String?,
        revisionID: UInt64,
        inputBuffer: GoogleDocsScopedInputBuffer
    ) -> GoogleDocsSuggestionSurfaceRead?
    func suggestionSurfaceState(
        from root: AXUIElement?,
        pageURL: String?,
        revisionID: UInt64
    ) -> SuggestionSurfaceState?
    func accessibilityReadiness(
        from root: AXUIElement,
        pageURL: String?
    ) -> GoogleDocsAccessibilityReadiness
    func requiresStructuralDiscovery() -> Bool
    func prepareStructuralDiscovery(
        from root: AXUIElement?,
        pageURL: String?
    ) async
    func invalidateRetainedSurfaceObservation()
    func prepareLiveSurfaceRead(from root: AXUIElement)
    func makeOutputExecutor(
        context: GoogleDocsRuntimeOutputContext
    ) -> any SuggestionOutputExecuting
    func cancelPendingOutputWork(reason: String)

    func shouldDeferReplacementRender(
        tabCaptureGate: RuntimeTabCaptureGate
    ) -> Bool
    func shouldRetryDeferredDisplayCommit(for event: KeystrokeEvent) -> Bool
    func projectedDisplayReadiness(
        for event: KeystrokeEvent
    ) -> SuggestionKeystrokeProjectionDisplayReadiness
    func projectsEnterAsNewline(_ event: KeystrokeEvent) -> Bool
    func requiresFocusBoundaryReset(
        for event: KeystrokeEvent,
        hasCapturedTab: Bool
    ) -> Bool
    func canProjectWithoutLiveRead(_ event: KeystrokeEvent) -> Bool
    func shouldRefreshSurfaceAfterCaretMove(_ event: KeystrokeEvent) -> Bool
    func settleCaretRefreshIfNeeded(
        _ refresh: RuntimeSurfaceProofRefresh
    ) async
    func shouldClearDraftTruth(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> Bool
}

extension GoogleDocsRuntimeHost {
    func cancelPendingOutputWork(reason: String) {
        _ = reason
    }
}
