import ApplicationServices
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

@_spi(Validation) public struct GmailBrowserRenderValidationReport: Equatable {
    public let result: SuggestionRenderResult
    public let shownText: String?
    public let shownPlacement: SuggestionPlacement?
    public let showCount: Int
    public let hideCount: Int
    public let requestedRevisionIds: [UInt64]
}

@_spi(Validation) public struct GmailBrowserInjectionValidationReport: Equatable {
    public let injected: Bool
    public let postedTexts: [String]
    public let requestedRevisionIds: [UInt64]
}

@_spi(Validation) public enum GmailBrowserOutputValidation {
    @MainActor
    public static func render(
        browserKind: GmailBrowserKind,
        displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        currentSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState?
    ) async -> GmailBrowserRenderValidationReport {
        let overlay = RecordingGmailGhostTextOverlay()
        var requestedRevisionIds: [UInt64] = []
        let executor = GmailBrowserOutputExecutor(
            surfaceAdapter: GmailBrowserSurfaceAdapter(browserKind: browserKind),
            textInjector: NoopNativeTextInjector(),
            overlay: overlay,
            rootProvider: {
                AXUIElementCreateSystemWide()
            },
            renderSurfaceProvider: { _, revisionId in
                requestedRevisionIds.append(revisionId)
                return currentSurfaceProvider(revisionId)
            },
            injectionTargetProvider: { _, _ in
                nil
            }
        )
        let result = await executor.render(
            displayPlan,
            surfaceProof: surfaceProof,
            commit: validationRenderCommit()
        )
        return GmailBrowserRenderValidationReport(
            result: result,
            shownText: overlay.shownText,
            shownPlacement: overlay.shownPlacement,
            showCount: overlay.showCount,
            hideCount: overlay.hideCount,
            requestedRevisionIds: requestedRevisionIds
        )
    }

    @MainActor
    private static func validationRenderCommit() -> SuggestionRenderCommit {
        SuggestionRenderCommit(
            show: { proof, physicalShow, rollback in
                guard physicalShow() else {
                    rollback()
                    return .rejected(reason: .overlayRejected)
                }
                return .rendered(surfaceProof: proof)
            },
            reject: { reason, physicalClear in
                physicalClear()
                return .rejected(reason: reason)
            }
        )
    }

    @MainActor
    public static func inject(
        browserKind: GmailBrowserKind,
        injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        injectionTargetSurface: SuggestionSurfaceState,
        verificationSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState?
    ) async -> GmailBrowserInjectionValidationReport {
        let textInjector = RecordingNativeTextInjector()
        var requestedRevisionIds: [UInt64] = []
        let executor = GmailBrowserOutputExecutor(
            surfaceAdapter: GmailBrowserSurfaceAdapter(browserKind: browserKind),
            textInjector: textInjector,
            overlay: RecordingGmailGhostTextOverlay(),
            rootProvider: {
                AXUIElementCreateSystemWide()
            },
            renderSurfaceProvider: { _, revisionId in
                requestedRevisionIds.append(revisionId)
                return verificationSurfaceProvider(revisionId)
            },
            injectionTargetProvider: { _, _ in
                GmailBrowserInjectionTarget(
                    surface: injectionTargetSurface,
                    element: AXUIElementCreateSystemWide()
                )
            }
        )
        let injectionResult = await executor.inject(
            injection,
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            postAuthorization: .unrestricted,
            shouldContinue: { true }
        )
        return GmailBrowserInjectionValidationReport(
            injected: injectionResult.succeeded,
            postedTexts: textInjector.postedTexts,
            requestedRevisionIds: requestedRevisionIds
        )
    }
}

@MainActor
public final class GmailBrowserOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private let surfaceAdapter: GmailBrowserSurfaceAdapter
    private let textInjector: any NativeTextInjecting
    private let rootProvider: @MainActor () -> AXUIElement?
    private let overlay: any GmailGhostTextDisplaying
    private let renderSurfaceProvider: @MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?
    private let injectionTargetProvider: @MainActor (AXUIElement, UInt64) -> GmailBrowserInjectionTarget?
    private var visibleDisplayPlan: SuggestionDisplayPlan?

    public convenience init(
        surfaceAdapter: GmailBrowserSurfaceAdapter,
        textInjector: any NativeTextInjecting = NativeKeyboardTextInjector(),
        rootProvider: @escaping @MainActor () -> AXUIElement?,
        routeURLProvider:
            @escaping @MainActor () -> String?
    ) {
        self.init(
            surfaceAdapter: surfaceAdapter,
            textInjector: textInjector,
            overlay: GmailGhostTextOverlay(
                diagnosticScope: surfaceAdapter.browserKind == .safari
                    ? GmailGhostTextOverlay.safariDiagnosticScope
                    : GmailGhostTextOverlay.chromeDiagnosticScope
            ),
            rootProvider: rootProvider,
            renderSurfaceProvider: {
                root,
                revisionId in
                surfaceAdapter
                    .suggestionSurfaceState(
                        from: root,
                        pageURL:
                            routeURLProvider(),
                        revisionId:
                            revisionId
                    )
            },
            injectionTargetProvider: { root, revisionId in
                surfaceAdapter.injectionTarget(
                    from: root,
                    pageURL:
                        routeURLProvider(),
                    revisionId: revisionId
                )
            }
        )
    }

    init(
        surfaceAdapter: GmailBrowserSurfaceAdapter,
        textInjector: any NativeTextInjecting,
        overlay: any GmailGhostTextDisplaying,
        rootProvider: @escaping @MainActor () -> AXUIElement?,
        renderSurfaceProvider: (@MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?)? = nil,
        injectionTargetProvider: @escaping @MainActor (AXUIElement, UInt64) -> GmailBrowserInjectionTarget?
    ) {
        self.surfaceAdapter = surfaceAdapter
        self.textInjector = textInjector
        self.rootProvider = rootProvider
        self.overlay = overlay
        self.renderSurfaceProvider =
            renderSurfaceProvider ?? {
                _,
                _ in
                nil
            }
        self.injectionTargetProvider = injectionTargetProvider
    }

    public func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        commit: SuggestionRenderCommit
    ) async -> SuggestionRenderResult {
        let renderProof = resolvedSurfaceProofForRender(
            matching: surfaceProof,
            expectedDraft: displayPlan.expectedDraft,
            requiredInlineWidth: displayPlan.requiredInlineWidth
        )
        let resolvedSurfaceProof: SuggestionSurfaceState
        switch renderProof {
        case .ready(let proof):
            resolvedSurfaceProof = proof
        case .placementChanged(let currentSurfaceProof):
            return commit.reportPlacementChange(
                currentSurfaceProof: currentSurfaceProof,
                physicalClear: boundedOverlayClear()
            )
        case .rejected(let rejection):
            return commit.reject(
                reason: .renderProof(rejection),
                physicalClear: boundedOverlayClear()
            )
        }
        guard let placement = resolvedSurfaceProof.placement else {
            return commit.reject(reason: .missingPlacement, physicalClear: boundedOverlayClear())
        }

        guard let preparedShow = overlay.prepareShow(
            displayPlan.suggestionText,
            placement: placement
        ) else {
            return commit.reject(reason: .overlayRejected, physicalClear: boundedOverlayClear())
        }
        return commit.show(
            renderedSurfaceProof: resolvedSurfaceProof,
            physicalShow: { [self] in
                let shown = preparedShow()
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
        commit.perform(physicalClear: boundedOverlayClear())
    }

    public func clearSuggestion(surfaceID: String?, commit: SuggestionClearCommit) async -> Bool {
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
            return .notAttempted(reason: "emptyText")
        }
        guard let root = rootProvider() else {
            return .notAttempted(reason: "rootMissing")
        }
        guard let injectionTarget = injectionTargetProvider(root, surfaceProof.revisionId) else {
            return .notAttempted(reason: "injectionTargetMissing")
        }
        guard SuggestionInjectionProofResolver.canInject(
            liveSurface: injectionTarget.surface,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof
        ) else {
            return .notAttempted(reason: "surfaceProofRejectedBeforePost")
        }
        guard shouldContinue() else {
            return .notAttempted(reason: "cancelledBeforeWrite")
        }

        var result: NativeTextInjectionResult?
        guard postAuthorization.postKeyboardEvent({ destination in
            let injectionResult = textInjector.inject(
                text,
                destination: destination,
                shouldContinue: { postAuthorization.canDispatchKeyboardEvent() }
            )
            result = injectionResult
            return injectionResult.succeeded
        }) else {
            return result.map { .nativeTextInjection($0) } ??
                .notAttempted(reason: "acceptanceInvalidatedBeforePost")
        }
        return .nativeTextInjection(
            result ?? .notAttempted(reason: "injectionResolutionMissing")
        )
    }

    private func resolvedSurfaceProofForRender(
        matching surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        requiredInlineWidth: CGFloat
    ) -> SuggestionRenderProofResolution {
        guard let root = rootProvider(),
              let currentSurface = renderSurfaceProvider(root, surfaceProof.revisionId) else {
            return .rejected(.currentSurfaceMissing)
        }
        let resolution = SuggestionRenderProofResolver.resolve(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            requiredInlineWidth: requiredInlineWidth
        )
        if case .rejected(let reason) = resolution {
            GmailSurfaceDiagnostics.recordRenderProofRejected(
                browser: surfaceAdapter.browserKind.rawValue,
                reason: reason.rawValue
            )
        }
        return resolution
    }
}

@MainActor
private final class RecordingGmailGhostTextOverlay: GmailGhostTextDisplaying {
    private(set) var shownText: String?
    private(set) var shownPlacement: SuggestionPlacement?
    private(set) var showCount = 0
    private(set) var hideCount = 0

    func show(
        _ text: String,
        placement: SuggestionPlacement
    ) -> Bool {
        shownText = text
        shownPlacement = placement
        showCount += 1
        return true
    }

    func hide() {
        shownText = nil
        shownPlacement = nil
        hideCount += 1
    }
}

private struct NoopNativeTextInjector: NativeTextInjecting {
    func inject(
        _ text: String,
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> NativeTextInjectionResult {
        _ = text
        _ = destination
        _ = shouldContinue
        return .notAttempted(reason: "validationNoop")
    }
}

private final class RecordingNativeTextInjector: NativeTextInjecting {
    private(set) var postedTexts: [String] = []

    func inject(
        _ text: String,
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> NativeTextInjectionResult {
        guard shouldContinue() else {
            return .cancelledBeforeAttempt
        }
        postedTexts.append(text)
        _ = destination
        return .posted
    }
}
