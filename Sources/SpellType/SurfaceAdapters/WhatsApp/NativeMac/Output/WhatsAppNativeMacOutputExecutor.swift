import ApplicationServices
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

@_spi(Validation) public struct WhatsAppNativeMacInjectionValidationReport: Equatable, Sendable {
    public let injected: Bool
    public let postedTexts: [String]
    public let requestedRevisionIds: [UInt64]
}

@_spi(Validation) public enum WhatsAppNativeMacOutputValidation {
    @MainActor
    public static func inject(
        injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        injectionTargetSurface: SuggestionSurfaceState?,
        verificationSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState?,
        textInjectionResult: NativeTextInjectionResult = .posted
    ) async -> WhatsAppNativeMacInjectionValidationReport {
        let textInjector = WhatsAppRecordingNativeTextInjector(result: textInjectionResult)
        var requestedRevisionIds: [UInt64] = []
        let executor = WhatsAppNativeMacOutputExecutor(
            textInjector: textInjector,
            overlay: WhatsAppRecordingGhostTextOverlay(),
            rootProvider: {
                AXUIElementCreateSystemWide()
            },
            renderSurfaceProvider: { _, revisionId in
                requestedRevisionIds.append(revisionId)
                return verificationSurfaceProvider(revisionId)
            },
            injectionTargetProvider: { root, _ in
                injectionTargetSurface.map {
                    WhatsAppNativeMacInjectionTarget(surface: $0, element: root)
                }
            }
        )
        let injectionResult = await executor.inject(
            injection,
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            postAuthorization: .unrestricted,
            shouldContinue: { true }
        )
        return WhatsAppNativeMacInjectionValidationReport(
            injected: injectionResult.succeeded,
            postedTexts: textInjector.postedTexts,
            requestedRevisionIds: requestedRevisionIds
        )
    }
}

@MainActor
public final class WhatsAppNativeMacOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private let surfaceAdapter: WhatsAppNativeMacSurfaceAdapter
    private let textInjector: any NativeTextInjecting
    private let rootProvider: @MainActor () -> AXUIElement?
    private let overlay: any WhatsAppGhostTextDisplaying
    private let renderSurfaceProvider: @MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?
    private let injectionTargetProvider: @MainActor (AXUIElement, UInt64) -> WhatsAppNativeMacInjectionTarget?
    private var visibleDisplayPlan: SuggestionDisplayPlan?

    public convenience init(
        surfaceAdapter: WhatsAppNativeMacSurfaceAdapter = WhatsAppNativeMacSurfaceAdapter(),
        textInjector: any NativeTextInjecting = NativeKeyboardTextInjector(),
        rootProvider: @escaping @MainActor () -> AXUIElement?
    ) {
        self.init(
            surfaceAdapter: surfaceAdapter,
            textInjector: textInjector,
            overlay: WhatsAppGhostTextOverlay(),
            rootProvider: rootProvider,
            renderSurfaceProvider: nil,
            injectionTargetProvider: { root, revisionId in
                surfaceAdapter.injectionTarget(from: root, revisionId: revisionId)
            }
        )
    }

    init(
        surfaceAdapter: WhatsAppNativeMacSurfaceAdapter = WhatsAppNativeMacSurfaceAdapter(),
        textInjector: any NativeTextInjecting,
        overlay: any WhatsAppGhostTextDisplaying,
        rootProvider: @escaping @MainActor () -> AXUIElement?,
        renderSurfaceProvider: (@MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?)? = nil,
        injectionTargetProvider: @escaping @MainActor (AXUIElement, UInt64) -> WhatsAppNativeMacInjectionTarget?
    ) {
        self.surfaceAdapter = surfaceAdapter
        self.textInjector = textInjector
        self.rootProvider = rootProvider
        self.overlay = overlay
        self.renderSurfaceProvider = renderSurfaceProvider ?? { root, revisionId in
            surfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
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
        return SuggestionRenderProofResolver.resolve(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            requiredInlineWidth: requiredInlineWidth
        )
    }
}

@MainActor
private final class WhatsAppRecordingGhostTextOverlay: WhatsAppGhostTextDisplaying {
    func show(
        _ text: String,
        placement: SuggestionPlacement
    ) -> Bool {
        _ = text
        _ = placement
        return true
    }

    func hide() {}
}

private final class WhatsAppRecordingNativeTextInjector: NativeTextInjecting {
    private let result: NativeTextInjectionResult
    private(set) var postedTexts: [String] = []

    init(result: NativeTextInjectionResult) {
        self.result = result
    }

    func inject(
        _ text: String,
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> NativeTextInjectionResult {
        guard shouldContinue() else {
            return .cancelledBeforeAttempt
        }
        if result.succeeded {
            postedTexts.append(text)
        }
        _ = destination
        return result
    }
}
