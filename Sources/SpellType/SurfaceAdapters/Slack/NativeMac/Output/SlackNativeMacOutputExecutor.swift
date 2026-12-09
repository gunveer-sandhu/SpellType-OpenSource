import ApplicationServices
import AppKit
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

@MainActor
public final class SlackNativeMacOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private let textInjector: any SlackTextInjecting
    private let rootProvider: @MainActor () -> AXUIElement?
    private let overlay: any SlackGhostTextDisplaying
    private let renderSurfaceProvider: @MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?
    private let injectionTargetProvider: @MainActor (AXUIElement, UInt64) -> SlackNativeMacInjectionTarget?
    private var visibleDisplayPlan: SuggestionDisplayPlan?

    private enum RenderSurfaceProofAttempt {
        case ready(SuggestionSurfaceState)
        case placementChanged(SuggestionSurfaceState)
        case rejected(
            SuggestionRenderProofRejection,
            currentSurface: SuggestionSurfaceState?
        )
    }

    public convenience init(
        surfaceAdapter: SlackNativeMacSurfaceAdapter = SlackNativeMacSurfaceAdapter(),
        reader: LiveAXReader = LiveAXReader(),
        textInjector: any SlackTextInjecting = SlackKeyboardTextInjector(),
        rootProvider: @escaping @MainActor () -> AXUIElement?
    ) {
        self.init(
            surfaceAdapter: surfaceAdapter,
            reader: reader,
            textInjector: textInjector,
            overlay: SlackGhostTextOverlay(),
            rootProvider: rootProvider,
            renderSurfaceProvider: nil,
            injectionTargetProvider: { root, revisionId in
                surfaceAdapter.injectionTarget(from: root, revisionId: revisionId)
            }
        )
    }

    public convenience init(
        surfaceAdapter: SlackNativeMacSurfaceAdapter = SlackNativeMacSurfaceAdapter(),
        reader: LiveAXReader = LiveAXReader(),
        textInjector: any SlackTextInjecting = SlackKeyboardTextInjector(),
        overlay: any SlackGhostTextDisplaying,
        rootProvider: @escaping @MainActor () -> AXUIElement?
    ) {
        self.init(
            surfaceAdapter: surfaceAdapter,
            reader: reader,
            textInjector: textInjector,
            overlay: overlay,
            rootProvider: rootProvider,
            renderSurfaceProvider: nil,
            injectionTargetProvider: { root, revisionId in
                surfaceAdapter.injectionTarget(from: root, revisionId: revisionId)
            }
        )
    }

    @_spi(Validation) public init(
        surfaceAdapter: SlackNativeMacSurfaceAdapter = SlackNativeMacSurfaceAdapter(),
        reader: LiveAXReader = LiveAXReader(),
        textInjector: any SlackTextInjecting,
        overlay: any SlackGhostTextDisplaying,
        rootProvider: @escaping @MainActor () -> AXUIElement?,
        renderSurfaceProvider: (@MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?)? = nil,
        injectionTargetProvider: @escaping @MainActor (AXUIElement, UInt64) -> SlackNativeMacInjectionTarget?
    ) {
        _ = reader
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

        case .rejected(let rejection, let currentSurface):
            #if DEBUG
            SlackSurfaceDiagnostics.recordRenderRejected(SlackRenderRejectedReport(
                displayPlan: displayPlan,
                surfaceProof: surfaceProof,
                currentSurface: currentSurface,
                reason: rejection.rawValue
            ))
            #endif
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
            placement: placement,
            context: SlackGhostTextRenderContext(
                displayPlan: displayPlan,
                surfaceProof: resolvedSurfaceProof
            )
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
            recordInjectionSkipped(
                text: text,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                reason: "emptyText"
            )
            return .notAttempted(reason: "emptyText")
        }
        guard let root = rootProvider() else {
            recordInjectionSkipped(
                text: text,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                reason: "rootMissing"
            )
            return .notAttempted(reason: "rootMissing")
        }
        guard let injectionTarget = injectionTargetProvider(root, surfaceProof.revisionId) else {
            recordInjectionSkipped(
                text: text,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                reason: "injectionTargetMissing"
            )
            return .notAttempted(reason: "injectionTargetMissing")
        }
        guard Self.canInject(
            liveSurface: injectionTarget.surface,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof
        ) else {
            recordInjectionSkipped(
                text: text,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                reason: "surfaceProofRejectedBeforePost"
            )
            return .notAttempted(reason: "surfaceProofRejectedBeforePost")
        }
        guard shouldContinue() else {
            recordInjectionSkipped(
                text: text,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                reason: "cancelledBeforeWrite"
            )
            return .notAttempted(reason: "cancelledBeforeWrite")
        }

        var resolvedInjectionResult: SlackTextInjectionResult?
        guard postAuthorization.postKeyboardEvent({ destination in
            let injectionResult = textInjector.inject(
                text,
                destination: destination,
                shouldContinue: { postAuthorization.canDispatchKeyboardEvent() }
            )
            resolvedInjectionResult = injectionResult
            return injectionResult.succeeded
        }) else {
            guard let resolvedInjectionResult else {
                return .notAttempted(reason: "acceptanceInvalidatedBeforePost")
            }
            if resolvedInjectionResult.attempted {
                return .failedBeforePosting(
                    reason: resolvedInjectionResult.reason,
                    attempted: true
                )
            }
            return .notAttempted(reason: resolvedInjectionResult.reason)
        }
        let injectionResult = resolvedInjectionResult ?? .notAttempted(
            reason: "injectionResolutionMissing"
        )
        guard injectionResult.succeeded else {
            recordInjectionSkipped(
                text: text,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                reason: injectionResult.reason
            )
            if injectionResult.attempted {
                return .failedBeforePosting(reason: injectionResult.reason, attempted: true)
            }
            return .notAttempted(reason: injectionResult.reason)
        }
        return .posted(reason: injectionResult.reason)
    }

    private func recordInjectionSkipped(
        text: String,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        reason: String
    ) {
        #if DEBUG
        SlackSurfaceDiagnostics.recordInjectionSkipped(SlackInjectionSkippedReport(
            requestedText: text,
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            reason: reason
        ))
        #endif
    }

    @_spi(Validation) public static func canInject(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState
    ) -> Bool {
        SuggestionInjectionProofResolver.canInject(
            liveSurface: liveSurface,
            currentProof: currentProof,
            renderedProof: renderedProof
        )
    }

    private func resolvedSurfaceProofForRender(
        matching surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        requiredInlineWidth: CGFloat
    ) -> RenderSurfaceProofAttempt {
        guard let root = rootProvider() else {
            return .rejected(.currentSurfaceMissing, currentSurface: nil)
        }
        let currentSurface = renderSurfaceProvider(root, surfaceProof.revisionId)
        guard let currentSurface else {
            return .rejected(.currentSurfaceMissing, currentSurface: nil)
        }
        switch SuggestionRenderProofResolver.resolve(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            requiredInlineWidth: requiredInlineWidth
        ) {
        case .ready(let resolvedSurface):
            return .ready(resolvedSurface)
        case .placementChanged(let currentSurfaceProof):
            return .placementChanged(currentSurfaceProof)
        case .rejected(let rejection):
            return .rejected(rejection, currentSurface: currentSurface)
        }
    }
}
