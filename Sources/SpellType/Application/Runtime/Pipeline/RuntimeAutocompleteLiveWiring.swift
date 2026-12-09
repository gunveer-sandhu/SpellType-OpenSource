import SpellTypeAutoComplete
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters

@MainActor
enum RuntimeAutocompleteLiveWiring {
    static func makeAutocompletePipeline(
        runtimeAdapterID: String,
        appBundleId: String,
        tabCaptureGate: RuntimeTabCaptureGate,
        outputExecutor: any SuggestionOutputExecuting,
        configuration: AutocompleteSessionConfiguration = AutocompleteSessionConfiguration(),
        shouldDeferReplacementRender: @escaping @MainActor () -> Bool = { false }
    ) -> AutocompletePipeline {
        return AutocompletePipeline(
            configuration: configuration,
            modelExecutor: LocalAutocompleteModelExecutor(
                diagnosticAppBundleId: appBundleId
            ),
            suggestionHandoff: makeSuggestionHandoff(
                outputExecutor: outputExecutor,
                runtimeAdapterID: runtimeAdapterID,
                appBundleId: appBundleId,
                tabCaptureGate: tabCaptureGate,
                shouldDeferReplacementRender: shouldDeferReplacementRender
            ),
            acceptedSurfaceProjector: {
                surface,
                acceptedText in
                SurfaceAdapterSuggestionSurfaceProjector
                    .projectAcceptedText(
                        acceptedText,
                        from: surface
                    )
            },
            onTabCaptureUpdate: { update in
                apply(
                    update,
                    to: tabCaptureGate,
                    runtimeAdapterID: runtimeAdapterID,
                    appBundleId: appBundleId
                )
            },
            onExactPhysicalAcceptanceSettlement: { acceptanceCapture in
                guard tabCaptureGate.isPublisherActive(
                    runtimeAdapterID
                ) else {
                    return false
                }
                return tabCaptureGate.settleExactPhysicalAcceptance(
                    acceptanceCapture,
                    diagnosticAppBundleId: appBundleId
                )
            },
            hasExactPhysicalAcceptanceOwner: { token in
                guard tabCaptureGate.isPublisherActive(
                    runtimeAdapterID
                ) else {
                    return false
                }
                return tabCaptureGate.hasExactPhysicalAcceptanceOwner(
                    for: token
                )
            },
            diagnosticAppBundleId: appBundleId
        )
    }

    private static func makeSuggestionHandoff(
        outputExecutor: any SuggestionOutputExecuting,
        runtimeAdapterID: String,
        appBundleId: String,
        tabCaptureGate: RuntimeTabCaptureGate,
        shouldDeferReplacementRender: @escaping @MainActor () -> Bool
    ) -> SuggestionHandoffCoordinator {
        #if DEBUG
        let suggestionExecutor: any SuggestionOutputExecuting = DiagnosticSuggestionOutputExecutor(
            executor: outputExecutor,
            appBundleId: appBundleId
        )
        #else
        let suggestionExecutor: any SuggestionOutputExecuting = outputExecutor
        #endif
        return SuggestionHandoffCoordinator(
            executor: suggestionExecutor,
            shouldDeferReplacementRender: {
                tabCaptureGate.requiresPhysicalDisplayDeferral ||
                    shouldDeferReplacementRender()
            },
            physicalDisplayClaimProvider: {
                tabCaptureGate.capturePhysicalDisplayClaim()
            },
            physicalDisplayCommitter: { claim, nextVisibleCapture, mutation in
                tabCaptureGate.commitPhysicalDisplayChange(
                    claim: claim,
                    nextVisibleCapture: nextVisibleCapture,
                    publisherID: runtimeAdapterID,
                    diagnosticAppBundleId: appBundleId,
                    mutation: mutation
                )
            }
        )
    }

    private static func apply(
        _ update: AutocompleteTabCaptureUpdate,
        to tabCaptureGate: RuntimeTabCaptureGate,
        runtimeAdapterID: String,
        appBundleId: String
    ) {
        guard tabCaptureGate.isPublisherActive(
            runtimeAdapterID
        ) else {
            return
        }
        switch update {
        case .unchanged:
            break
        case .available(let acceptanceCapture):
            tabCaptureGate.setVisibleAcceptanceAvailable(
                acceptanceCapture,
                diagnosticAppBundleId: appBundleId
            )
        case .settleExactPhysicalAcceptance(let acceptanceCapture):
            tabCaptureGate.settleExactPhysicalAcceptance(
                acceptanceCapture,
                diagnosticAppBundleId: appBundleId
            )
        case .swallowUntilNextState:
            tabCaptureGate.swallowPlainTabsUntilCaptureStateChanges()
        case .prepareReplacementAndSwallowUntilNextState:
            tabCaptureGate.prepareReplacementAndSwallowPlainTabs()
        case .revokeAndSwallowUntilNextState:
            tabCaptureGate.revokeVisibleAcceptanceAndSwallowPlainTabs()
        case .unavailable:
            tabCaptureGate.setVisibleAcceptanceAvailable(
                nil,
                diagnosticAppBundleId: appBundleId
            )
        }
    }
}
