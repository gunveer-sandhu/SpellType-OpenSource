import ApplicationServices
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

@MainActor
public final class CodexNativeMacOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private let surfaceAdapter: CodexNativeMacSurfaceAdapter
    private let textInjector: any NativeTextInjecting
    private let rootProvider: @MainActor () -> AXUIElement?
    private let overlay: any CodexGhostTextDisplaying
    private let caretPositioner: any CodexCaretPositioning
    private let renderSurfaceProvider: @MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?
    private let injectionTargetProvider: @MainActor (AXUIElement, UInt64) -> CodexNativeMacInjectionTarget?
    private var visibleDisplayPlan: SuggestionDisplayPlan?

    private enum RenderSurfaceProofResolution {
        case ready(SuggestionSurfaceState)
        case placementChanged(SuggestionSurfaceState)
        case rejected(SuggestionRenderRejectionReason)
    }

    public convenience init(
        surfaceAdapter: CodexNativeMacSurfaceAdapter = CodexNativeMacSurfaceAdapter(),
        textInjector: any NativeTextInjecting = NativeKeyboardTextInjector(),
        rootProvider: @escaping @MainActor () -> AXUIElement?
    ) {
        self.init(
            surfaceAdapter: surfaceAdapter,
            textInjector: textInjector,
            overlay: CodexGhostTextOverlay(),
            caretPositioner: CodexNativeMacCaretPositioner(),
            rootProvider: rootProvider,
            renderSurfaceProvider: nil,
            injectionTargetProvider: { root, revisionId in
                surfaceAdapter.injectionTarget(from: root, revisionId: revisionId)
            }
        )
    }

    @_spi(Validation)
    public init(
        surfaceAdapter: CodexNativeMacSurfaceAdapter = CodexNativeMacSurfaceAdapter(),
        textInjector: any NativeTextInjecting,
        overlay: any CodexGhostTextDisplaying,
        caretPositioner: any CodexCaretPositioning = CodexNativeMacCaretPositioner(),
        rootProvider: @escaping @MainActor () -> AXUIElement?,
        renderSurfaceProvider: (@MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?)? = nil,
        injectionTargetProvider: @escaping @MainActor (AXUIElement, UInt64) -> CodexNativeMacInjectionTarget?
    ) {
        self.surfaceAdapter = surfaceAdapter
        self.textInjector = textInjector
        self.rootProvider = rootProvider
        self.overlay = overlay
        self.caretPositioner = caretPositioner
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
        let resolution = surfaceProofForRender(
            displayPlan,
            matching: surfaceProof,
            expectedDraft: displayPlan.expectedDraft
        )
        let resolvedSurfaceProof: SuggestionSurfaceState
        switch resolution {
        case .ready(let surfaceProof):
            resolvedSurfaceProof = surfaceProof
        case .placementChanged(let currentSurfaceProof):
            return commit.reportPlacementChange(
                currentSurfaceProof: currentSurfaceProof,
                physicalClear: boundedOverlayClear()
            )
        case .rejected(let reason):
            return commit.reject(reason: reason, physicalClear: boundedOverlayClear())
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
            return .notAttempted(
                reason: "injectionTargetMissing",
                diagnosticFields: injectionProofDiagnosticFields(
                    path: "initialFullProofMissing",
                    fallbackRequested: false,
                    fallbackAttempted: false,
                    fallbackResult: "notRequested"
                )
            )
        }
        let resolvedInjectionTarget: CodexNativeMacInjectionTarget
        let proofDiagnosticFields: [String: String]
        if SuggestionInjectionProofResolver.canInject(
            liveSurface: injectionTarget.surface,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof
        ) {
            resolvedInjectionTarget = injectionTarget
            proofDiagnosticFields = injectionProofDiagnosticFields(
                path: "initialFullProofAccepted",
                fallbackRequested: false,
                fallbackAttempted: false,
                fallbackResult: "notRequested"
            )
        } else {
            guard shouldContinue() else {
                return .notAttempted(
                    reason: "cancelledBeforeProofRetry",
                    diagnosticFields: injectionProofDiagnosticFields(
                        path: "fullProofFallbackCancelled",
                        fallbackRequested: true,
                        fallbackAttempted: false,
                        fallbackResult: "cancelled"
                    )
                )
            }
            guard let retryTarget = injectionTargetProvider(root, surfaceProof.revisionId) else {
                return .notAttempted(
                    reason: "injectionTargetMissingAfterProofRetry",
                    diagnosticFields: injectionProofDiagnosticFields(
                        path: "fullProofFallbackMissing",
                        fallbackRequested: true,
                        fallbackAttempted: true,
                        fallbackResult: "missing"
                    )
                )
            }
            guard SuggestionInjectionProofResolver.canInject(
                liveSurface: retryTarget.surface,
                currentProof: surfaceProof,
                renderedProof: renderedSurfaceProof
            ) else {
                return .notAttempted(
                    reason: "surfaceProofRejectedBeforePostAfterRetry",
                    diagnosticFields: injectionProofDiagnosticFields(
                        path: "fullProofFallbackRejected",
                        fallbackRequested: true,
                        fallbackAttempted: true,
                        fallbackResult: "rejected"
                    )
                )
            }
            resolvedInjectionTarget = retryTarget
            proofDiagnosticFields = injectionProofDiagnosticFields(
                path: "fullProofFallbackAccepted",
                fallbackRequested: true,
                fallbackAttempted: true,
                fallbackResult: "accepted"
            )
        }
        guard shouldContinue() else {
            return .notAttempted(
                reason: "cancelledBeforeWrite",
                diagnosticFields: proofDiagnosticFields
            )
        }
        let caretMove = caretMoveDecision(
            liveSurface: resolvedInjectionTarget.surface,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof
        )
        let injectionDiagnosticFields = proofDiagnosticFields.merging([
            "caretMoveReason": caretMove.reason,
            "caretMoveRequested": bool(caretMove.shouldMove),
        ]) { current, _ in current }
        var result: SuggestionInjectionResult?
        guard postAuthorization.postKeyboardEvent({ destination in
            if caretMove.shouldMove,
               !caretPositioner.moveCaretToDraftEnd(
                   element: resolvedInjectionTarget.element,
                   draft: surfaceProof.draft
               ) {
                result = .notAttempted(
                    reason: "caretMoveFailedBeforePost",
                    diagnosticFields: injectionDiagnosticFields
                )
                return false
            }
            let injectionResult = SuggestionInjectionResult.nativeTextInjection(
                textInjector.inject(
                    text,
                    destination: destination,
                    shouldContinue: { postAuthorization.canDispatchKeyboardEvent() }
                ),
                diagnosticFields: injectionDiagnosticFields
            )
            result = injectionResult
            return injectionResult.posted
        }) else {
            return result ?? .notAttempted(
                reason: "acceptanceInvalidatedBeforeHostMutation",
                diagnosticFields: injectionDiagnosticFields
            )
        }
        return result ?? .notAttempted(reason: "injectionResolutionMissing")
    }

    private func injectionProofDiagnosticFields(
        path: String,
        fallbackRequested: Bool,
        fallbackAttempted: Bool,
        fallbackResult: String
    ) -> [String: String] {
        #if DEBUG
        return [
            "proofResolutionPath": path,
            "proofRenewalAttempted": bool(fallbackAttempted),
            "proofRenewalKind": fallbackAttempted ? "fullProofRetry" : "none",
            "fullProofFallbackRequested": bool(fallbackRequested),
            "fullProofFallbackAttempted": bool(fallbackAttempted),
            "fullProofFallbackReason": fallbackRequested ? "initialProofRejected" : "none",
            "fullProofFallbackResult": fallbackResult,
        ]
        #else
        _ = path
        _ = fallbackRequested
        _ = fallbackAttempted
        _ = fallbackResult
        return [:]
        #endif
    }

    private func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }

    private func surfaceProofForRender(
        _ displayPlan: SuggestionDisplayPlan,
        matching surfaceProof: SuggestionSurfaceState,
        expectedDraft: String
    ) -> RenderSurfaceProofResolution {
        return resolvedSurfaceProofForRender(
            matching: surfaceProof,
            expectedDraft: expectedDraft,
            requiredInlineWidth: displayPlan.requiredInlineWidth
        )
    }

    private func resolvedSurfaceProofForRender(
        matching surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        requiredInlineWidth: CGFloat
    ) -> RenderSurfaceProofResolution {
        let currentSurface = rootProvider().flatMap {
            renderSurfaceProvider($0, surfaceProof.revisionId)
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
            return .rejected(.renderProof(rejection))
        }
    }

    private struct CaretMoveDecision {
        let shouldMove: Bool
        let reason: String
    }

    private func caretMoveDecision(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState
    ) -> CaretMoveDecision {
        if liveSurface.proofKind == .live,
           liveSurface.surfaceID == currentProof.surfaceID,
           SuggestionTextBytes.equals(
               liveSurface.draft,
               currentProof.draft
           ),
           currentProof.canInject,
           liveSurface.canInject {
            return CaretMoveDecision(
                shouldMove: false,
                reason: "freshLiveTargetMatchesCurrentDraft"
            )
        }
        let reason = renderedProof.proofKind == .projected
            ? "projectedRenderedProofNeedsCaretReanchor"
            : "liveTargetDoesNotMatchCurrentDraft"
        return CaretMoveDecision(shouldMove: true, reason: reason)
    }
}
