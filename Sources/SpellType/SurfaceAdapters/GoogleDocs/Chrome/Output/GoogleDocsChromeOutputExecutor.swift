import CoreGraphics
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff

@MainActor
public final class GoogleDocsChromeOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private let textInjector: any NativeTextInjecting
    private let didInjectText: @MainActor (String, String) -> Void
    private let didInject: @MainActor (SuggestionAuthorizedInjection, SuggestionSurfaceState) -> Void
    private let canInjectIntoSurface: @MainActor (SuggestionSurfaceState) -> Bool
    private let liveSurfaceProvider: @MainActor (UInt64) -> SuggestionSurfaceState?
    private let liveInjectionSurfaceProvider:
        @MainActor (SuggestionSurfaceState, SuggestionSurfaceState) -> SuggestionSurfaceState?
    private let renderSurfaceAuthorizationProvider:
        @MainActor (SuggestionSurfaceState, SuggestionSurfaceState) -> GoogleDocsChromeRenderSurfaceAuthorizationResult
    private let allowsFullSurfaceInjectionFallback: Bool
    private let overlay: any GoogleDocsGhostTextDisplaying
    private let diagnosticAppBundleId: String
    private let diagnosticBrowserKind: String
    private var visibleDisplayPlan: SuggestionDisplayPlan?
    #if DEBUG
    private var pendingHostSettlementRender: PendingHostSettlementRender?
    #endif

    private struct InjectionSurfaceResolution {
        let surface: SuggestionSurfaceState?
        let diagnosticFields: [String: String]
    }

    private struct RenderSurfaceResolution {
        let proof: GoogleDocsRenderProofResolution
        let authorization: GoogleDocsChromeRenderSurfaceAuthorization
    }

    #if DEBUG
    private struct PendingHostSettlementRender {
        let displayPlan: SuggestionDisplayPlan
        let surfaceProof: SuggestionSurfaceState
        let deferral: GoogleDocsChromeHostSettlementRenderDeferral
    }
    #endif

    private enum RenderSurfaceResolutionAttempt {
        case authorized(RenderSurfaceResolution)
        case placementChanged(SuggestionSurfaceState)
        case retryableHostSettlement(
            GoogleDocsChromeHostSettlementRenderDeferral
        )
        case definitiveRejected(SuggestionRenderRejectionReason)
    }

    public convenience init(
        textInjector: any NativeTextInjecting = NativeKeyboardTextInjector(),
        didInjectText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        didInject: @escaping @MainActor (SuggestionAuthorizedInjection, SuggestionSurfaceState) -> Void = { _, _ in },
        canInjectIntoSurface: @escaping @MainActor (SuggestionSurfaceState) -> Bool = { _ in true },
        liveSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState? = { _ in nil },
        liveInjectionSurfaceProvider:
        @escaping @MainActor (SuggestionSurfaceState, SuggestionSurfaceState) -> SuggestionSurfaceState? = { _, _ in nil },
        renderSurfaceAuthorizationProvider:
        @escaping @MainActor (SuggestionSurfaceState, SuggestionSurfaceState) -> GoogleDocsChromeRenderSurfaceAuthorizationResult = { _, _ in .definitiveRejected },
        allowsFullSurfaceInjectionFallback: Bool = false,
        diagnosticAppBundleId: String = "com.google.Chrome",
        diagnosticBrowserKind: String = "chrome"
    ) {
        self.init(
            textInjector: textInjector,
            overlay: GoogleDocsGhostTextOverlay(
                requiresConcreteFontSize: true,
                diagnosticBrowserKind: "chrome",
                diagnosticAppBundleId: "com.google.Chrome"
            ),
            didInjectText: didInjectText,
            didInject: didInject,
            canInjectIntoSurface: canInjectIntoSurface,
            liveSurfaceProvider: liveSurfaceProvider,
            liveInjectionSurfaceProvider: liveInjectionSurfaceProvider,
            renderSurfaceAuthorizationProvider:
                renderSurfaceAuthorizationProvider,
            allowsFullSurfaceInjectionFallback:
                allowsFullSurfaceInjectionFallback,
            diagnosticAppBundleId: diagnosticAppBundleId,
            diagnosticBrowserKind: diagnosticBrowserKind
        )
    }

    @_spi(Validation)
    public init(
        textInjector: any NativeTextInjecting,
        overlay: any GoogleDocsGhostTextDisplaying,
        didInjectText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        didInject: @escaping @MainActor (SuggestionAuthorizedInjection, SuggestionSurfaceState) -> Void = { _, _ in },
        canInjectIntoSurface: @escaping @MainActor (SuggestionSurfaceState) -> Bool = { _ in true },
        liveSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState? = { _ in nil },
        liveInjectionSurfaceProvider:
        @escaping @MainActor (SuggestionSurfaceState, SuggestionSurfaceState) -> SuggestionSurfaceState? = { _, _ in nil },
        renderSurfaceAuthorizationProvider:
        @escaping @MainActor (SuggestionSurfaceState, SuggestionSurfaceState) -> GoogleDocsChromeRenderSurfaceAuthorizationResult = { _, _ in .definitiveRejected },
        allowsFullSurfaceInjectionFallback: Bool = false,
        diagnosticAppBundleId: String = "com.google.Chrome",
        diagnosticBrowserKind: String = "chrome"
    ) {
        self.textInjector = textInjector
        self.didInjectText = didInjectText
        self.didInject = didInject
        self.canInjectIntoSurface = canInjectIntoSurface
        self.liveSurfaceProvider = liveSurfaceProvider
        self.liveInjectionSurfaceProvider = liveInjectionSurfaceProvider
        self.renderSurfaceAuthorizationProvider =
            renderSurfaceAuthorizationProvider
        self.allowsFullSurfaceInjectionFallback =
            allowsFullSurfaceInjectionFallback
        self.overlay = overlay
        self.diagnosticAppBundleId = diagnosticAppBundleId
        self.diagnosticBrowserKind = diagnosticBrowserKind
    }

    public func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        commit: SuggestionRenderCommit
    ) async -> SuggestionRenderResult {
        let renderSurfaceResolution: RenderSurfaceResolution
        switch resolvedSurfaceProofForRender(
            matching: surfaceProof,
            expectedDraft: displayPlan.expectedDraft,
            requiredInlineWidth: displayPlan.requiredInlineWidth
        ) {
        case .authorized(let resolution):
            #if DEBUG
            resolvePendingHostSettlementRender(
                outcome: "authorizationCompleted",
                matching: displayPlan
            )
            #endif
            renderSurfaceResolution = resolution
        case .placementChanged(let currentSurfaceProof):
            #if DEBUG
            resolvePendingHostSettlementRender(
                outcome: "authorizationRequiresRefit",
                matching: displayPlan
            )
            #endif
            return commit.reportPlacementChange(
                currentSurfaceProof: currentSurfaceProof,
                physicalClear: boundedOverlayClear()
            )
        case .retryableHostSettlement(let deferral):
            // The existing Docs host-settlement refresh will retry from the
            // current AutoComplete state. Do not retire the locally advanced
            // chunk or clear the previous physical ghost in the meantime.
            _ = deferral
            #if DEBUG
            deferRenderForHostSettlement(
                displayPlan: displayPlan,
                surfaceProof: surfaceProof,
                deferral: deferral
            )
            #endif
            return .cancelledBeforeCommit
        case .definitiveRejected(let reason):
            #if DEBUG
            resolvePendingHostSettlementRender(
                outcome: "authorizationExpired",
                matching: displayPlan
            )
            #endif
            return commit.reject(reason: reason, physicalClear: boundedOverlayClear())
        }
        let renderResolution = renderSurfaceResolution.proof
        let authorization = renderSurfaceResolution.authorization
        guard renderResolution.renderPlacement.fontName != nil,
              renderResolution.renderPlacement.fontSize != nil else {
            return commit.reject(reason: .missingPlacement, physicalClear: boundedOverlayClear())
        }
        if renderResolution.usedFallback {
            GoogleDocsSurfaceDiagnostics.recordRenderProofFallback(
                browserKind: diagnosticBrowserKind,
                appBundleId: diagnosticAppBundleId,
                source: renderResolution.source,
                displayPlan: displayPlan,
                surfaceProof: surfaceProof,
                currentSurface: renderResolution.currentSurface,
                livePlacementProof: renderResolution.livePlacementProof,
                renderPlacement: renderResolution.renderPlacement,
                renderPlacementSource: renderResolution.renderPlacementSource
            )
        }

        guard let preparedShow = overlay.prepareShow(
            displayPlan.suggestionText,
            placement: renderResolution.renderPlacement
        ) else {
            return commit.reject(reason: .overlayRejected, physicalClear: boundedOverlayClear())
        }
        return commit.show(
            renderedSurfaceProof: renderResolution.surface,
            physicalShow: { [self] in
                let shown = HostPhysicalInputCaptureFence.withStableSnapshot(
                    authorization.physicalInputSnapshot,
                    for: authorization.processIdentifier
                ) {
                    HostTextMutationCaptureFence.withStableSnapshot(
                        authorization.textMutationSnapshot,
                        for: authorization.processIdentifier
                    ) {
                        preparedShow()
                    } ?? false
                } ?? false
                visibleDisplayPlan = shown ? displayPlan : nil
                return shown
            },
            rollbackToEmpty: { [self] in
                overlay.hide()
                visibleDisplayPlan = nil
            }
        )
    }

    public func clear(_ displayPlan: SuggestionDisplayPlan, commit: SuggestionClearCommit) async -> Bool {
        #if DEBUG
        resolvePendingHostSettlementRender(
            outcome: "clearedBeforeAuthorization",
            matching: displayPlan
        )
        #endif
        return commit.perform(physicalClear: boundedOverlayClear())
    }

    public func clearSuggestion(surfaceID: String?, commit: SuggestionClearCommit) async -> Bool {
        #if DEBUG
        resolvePendingHostSettlementRender(
            outcome: "surfaceClearedBeforeAuthorization",
            surfaceID: surfaceID
        )
        #endif
        if let surfaceID,
           let visibleDisplayPlan,
           visibleDisplayPlan.surfaceID != surfaceID {
            return commit.perform(physicalClear: {})
        }
        return commit.perform(physicalClear: boundedOverlayClear())
    }

    private func boundedOverlayClear() -> @MainActor () -> Void {
        let preparedHide = overlay.prepareHide()
        return { [self] in
            preparedHide()
            visibleDisplayPlan = nil
        }
    }

    public func inject(
        _ injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        postAuthorization: SuggestionInjectionPostAuthorization,
        shouldContinue: () -> Bool
    ) async -> SuggestionInjectionResult {
        let text = injection.textToInject
        guard !text.isEmpty else {
            recordInjectionRejected(
                "emptyText",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "emptyText")
        }
        guard injection.surfaceID == surfaceProof.surfaceID else {
            recordInjectionRejected(
                "injectionSurfaceMismatch",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "injectionSurfaceMismatch")
        }
        guard renderedSurfaceProof.surfaceID == surfaceProof.surfaceID else {
            recordInjectionRejected(
                "renderedSurfaceMismatch",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "renderedSurfaceMismatch")
        }
        guard surfaceProof.canInject else {
            recordInjectionRejected(
                "surfaceCannotInject",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "surfaceCannotInject")
        }
        guard renderedSurfaceProof.canInject else {
            recordInjectionRejected(
                "renderedSurfaceCannotInject",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "renderedSurfaceCannotInject")
        }
        guard surfaceProof.placement != nil else {
            recordInjectionRejected(
                "surfacePlacementMissing",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "surfacePlacementMissing")
        }
        guard renderedSurfaceProof.placement != nil else {
            recordInjectionRejected(
                "renderedPlacementMissing",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "renderedPlacementMissing")
        }
        let liveSurfaceResolution = liveSurfaceForInjection(
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof
        )
        guard let liveSurface = liveSurfaceResolution.surface else {
            recordInjectionRejected(
                "liveSurfaceMissing",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(
                reason: "liveSurfaceMissing",
                diagnosticFields: liveSurfaceResolution.diagnosticFields
            )
        }
        guard GoogleDocsInjectionProofResolver.canInject(
            liveSurface: liveSurface,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof
        ) else {
            recordInjectionRejected(
                "surfaceProofRejectedBeforeInjection",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(
                reason: "surfaceProofRejectedBeforeInjection",
                diagnosticFields: liveSurfaceResolution.diagnosticFields
            )
        }
        guard canInjectIntoSurface(liveSurface) else {
            recordInjectionRejected(
                "routeRejectedBeforeInjection",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(
                reason: "routeRejectedBeforeInjection",
                diagnosticFields: liveSurfaceResolution.diagnosticFields
            )
        }
        guard shouldContinue() else {
            recordInjectionRejected(
                "cancelledBeforeInjection",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(
                reason: "cancelledBeforeInjection",
                diagnosticFields: liveSurfaceResolution.diagnosticFields
            )
        }

        var result: SuggestionInjectionResult?
        guard postAuthorization.postKeyboardEvent({ destination in
            let injectionResult = postNativeTextInjection(
                text,
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                diagnosticFields: liveSurfaceResolution.diagnosticFields,
                destination: destination,
                shouldContinue: { postAuthorization.canDispatchKeyboardEvent() }
            )
            result = injectionResult
            return injectionResult.posted
        }) else {
            return result ?? .notAttempted(
                reason: "acceptanceInvalidatedBeforePost",
                diagnosticFields: liveSurfaceResolution.diagnosticFields
            )
        }
        return result ?? .notAttempted(reason: "injectionResolutionMissing")
    }

    private func postNativeTextInjection(
        _ text: String,
        injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        diagnosticFields: [String: String],
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> SuggestionInjectionResult {
        let result = textInjector.inject(
            text,
            destination: destination,
            shouldContinue: shouldContinue
        )
        guard result.succeeded else {
            recordInjectionRejected(
                result.reason,
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .nativeTextInjection(result, diagnosticFields: diagnosticFields)
        }

        didInjectText(text, surfaceProof.surfaceID)
        didInject(injection, surfaceProof)
        return .nativeTextInjection(result, diagnosticFields: diagnosticFields)
    }

    private func liveSurfaceForInjection(
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState
    ) -> InjectionSurfaceResolution {
        var fallbackReason = "none"
        if let injectionSurface = liveInjectionSurfaceProvider(surfaceProof, renderedSurfaceProof) {
            let focusedProofAccepted = GoogleDocsInjectionProofResolver.canInject(
                liveSurface: injectionSurface,
                currentProof: surfaceProof,
                renderedProof: renderedSurfaceProof
            )
            GoogleDocsSurfaceDiagnostics.recordInjectionProofResolution(
                source: "focusedInjectionSurface",
                result: focusedProofAccepted ? "accepted" : "rejectedFallback",
                currentProof: surfaceProof,
                renderedProof: renderedSurfaceProof,
                liveSurface: injectionSurface,
                appBundleId: diagnosticAppBundleId,
                browserKind: diagnosticBrowserKind
            )
            if focusedProofAccepted {
                return InjectionSurfaceResolution(
                    surface: injectionSurface,
                    diagnosticFields: injectionProofDiagnosticFields(
                        path: "focusedInjectionSurfaceAccepted",
                        fallbackReason: "none",
                        fallbackAttempted: false,
                        fallbackResult: "notRequested"
                    )
                )
            }
            fallbackReason = "focusedProofRejected"
        } else {
            GoogleDocsSurfaceDiagnostics.recordInjectionProofResolution(
                source: "focusedInjectionSurface",
                result: "missingFallback",
                currentProof: surfaceProof,
                renderedProof: renderedSurfaceProof,
                liveSurface: nil,
                appBundleId: diagnosticAppBundleId,
                browserKind: diagnosticBrowserKind
            )
            fallbackReason = "focusedSurfaceMissing"
        }
        guard allowsFullSurfaceInjectionFallback else {
            return InjectionSurfaceResolution(
                surface: nil,
                diagnosticFields: injectionProofDiagnosticFields(
                    path: "focusedInjectionSurfaceRejected",
                    fallbackReason: fallbackReason,
                    fallbackAttempted: false,
                    fallbackResult: "disabled"
                )
            )
        }
        let fullSurface = liveSurfaceProvider(surfaceProof.revisionId)
        let fullSurfaceProofAccepted = fullSurface.map {
            GoogleDocsInjectionProofResolver.canInject(
                liveSurface: $0,
                currentProof: surfaceProof,
                renderedProof: renderedSurfaceProof
            )
        } ?? false
        GoogleDocsSurfaceDiagnostics.recordInjectionProofResolution(
            source: "fullSurface",
            result: fullSurface == nil
                ? "missing"
                : (fullSurfaceProofAccepted ? "accepted" : "rejected"),
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof,
            liveSurface: fullSurface,
            appBundleId: diagnosticAppBundleId,
            browserKind: diagnosticBrowserKind
        )
        let fallbackResult = fullSurface == nil
            ? "missing"
            : (fullSurfaceProofAccepted ? "accepted" : "rejected")
        return InjectionSurfaceResolution(
            surface: fullSurface,
            diagnosticFields: injectionProofDiagnosticFields(
                path: fullSurfaceFallbackPath(result: fallbackResult),
                fallbackReason: fallbackReason,
                fallbackAttempted: true,
                fallbackResult: fallbackResult
            )
        )
    }

    private func injectionProofDiagnosticFields(
        path: String,
        fallbackReason: String,
        fallbackAttempted: Bool,
        fallbackResult: String
    ) -> [String: String] {
        #if DEBUG
        return [
            "proofResolutionPath": path,
            "proofRenewalAttempted": bool(fallbackAttempted),
            "proofRenewalKind": fallbackAttempted ? "fullSurfaceRead" : "none",
            "fullProofFallbackRequested": bool(fallbackAttempted),
            "fullProofFallbackAttempted": bool(fallbackAttempted),
            "fullProofFallbackReason": fallbackReason,
            "fullProofFallbackResult": fallbackResult,
        ]
        #else
        _ = path
        _ = fallbackReason
        _ = fallbackAttempted
        _ = fallbackResult
        return [:]
        #endif
    }

    private func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }

    private func fullSurfaceFallbackPath(result: String) -> String {
        switch result {
        case "accepted":
            return "fullSurfaceFallbackAccepted"
        case "rejected":
            return "fullSurfaceFallbackRejected"
        case "missing":
            return "fullSurfaceFallbackMissing"
        default:
            return "fullSurfaceFallbackUnknown"
        }
    }

    private func resolvedSurfaceProofForRender(
        matching surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        requiredInlineWidth: CGFloat
    ) -> RenderSurfaceResolutionAttempt {
        let authorization: GoogleDocsChromeRenderSurfaceAuthorization
        switch renderSurfaceAuthorizationProvider(
            surfaceProof,
            surfaceProof
        ) {
        case .authorized(let resolvedAuthorization):
            authorization = resolvedAuthorization
        case .retryableHostSettlement(let deferral):
            return .retryableHostSettlement(deferral)
        case .definitiveRejected:
            return .definitiveRejected(.renderRejected)
        }
        switch GoogleDocsRenderProofResolver.resolveAttempt(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: authorization.surface,
            livePlacementProof: nil,
            requiredInlineWidth: requiredInlineWidth
        ) {
        case .ready(let proof):
            return .authorized(RenderSurfaceResolution(
                proof: proof,
                authorization: authorization
            ))
        case .placementChanged(let currentSurfaceProof):
            return .placementChanged(currentSurfaceProof)
        case .rejected(let rejection):
            return .definitiveRejected(.renderProof(rejection))
        }
    }

    #if DEBUG
    private func deferRenderForHostSettlement(
        displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        deferral: GoogleDocsChromeHostSettlementRenderDeferral
    ) {
        if let pendingHostSettlementRender,
           !displayIdentityMatches(
            pendingHostSettlementRender.displayPlan,
            displayPlan
           ) || pendingHostSettlementRender.deferral != deferral {
            recordHostSettlementRender(
                pendingHostSettlementRender,
                outcome: "supersededBeforeAuthorization"
            )
        }
        let pending = PendingHostSettlementRender(
            displayPlan: displayPlan,
            surfaceProof: surfaceProof,
            deferral: deferral
        )
        pendingHostSettlementRender = pending
        recordHostSettlementRender(pending, outcome: "deferred")
    }

    private func resolvePendingHostSettlementRender(
        outcome: String,
        matching displayPlan: SuggestionDisplayPlan
    ) {
        guard let pendingHostSettlementRender else {
            return
        }
        recordHostSettlementRender(
            pendingHostSettlementRender,
            outcome: displayIdentityMatches(
                pendingHostSettlementRender.displayPlan,
                displayPlan
            ) ? outcome : "supersededBeforeAuthorization"
        )
        self.pendingHostSettlementRender = nil
    }

    private func resolvePendingHostSettlementRender(
        outcome: String,
        surfaceID: String?
    ) {
        guard let pendingHostSettlementRender,
              surfaceID == nil ||
                pendingHostSettlementRender.displayPlan.surfaceID ==
                    surfaceID else {
            return
        }
        recordHostSettlementRender(
            pendingHostSettlementRender,
            outcome: outcome
        )
        self.pendingHostSettlementRender = nil
    }

    private func displayIdentityMatches(
        _ lhs: SuggestionDisplayPlan,
        _ rhs: SuggestionDisplayPlan
    ) -> Bool {
        lhs.displayID == rhs.displayID &&
            lhs.surfaceID == rhs.surfaceID &&
            lhs.revisionId == rhs.revisionId
    }

    private func recordHostSettlementRender(
        _ pending: PendingHostSettlementRender,
        outcome: String
    ) {
        GoogleDocsSurfaceDiagnostics.recordChromeRenderHostSettlement(
            browserKind: diagnosticBrowserKind,
            appBundleId: diagnosticAppBundleId,
            outcome: outcome,
            displayPlan: pending.displayPlan,
            surfaceProof: pending.surfaceProof,
            deferral: pending.deferral
        )
    }
    #endif

    private func recordInjectionRejected(
        _ reason: String,
        injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState
    ) {
        GoogleDocsSurfaceDiagnostics.recordInjectionRejected(
            reason: reason,
            injection: injection,
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            appBundleId: diagnosticAppBundleId,
            browserKind: diagnosticBrowserKind
        )
    }
}
