import ApplicationServices
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

@MainActor
public final class ChatGPTBrowserOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private let surfaceAdapter: ChatGPTBrowserSurfaceAdapter
    private let textInjector: any NativeTextInjecting
    private let rootProvider: @MainActor () -> AXUIElement?
    private let overlay: any ChatGPTGhostTextDisplaying
    private let caretPositioner: any ChatGPTCaretPositioning
    private let renderSurfaceProvider: @MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?
    private let injectionTargetProvider: @MainActor (AXUIElement, UInt64) -> ChatGPTBrowserInjectionTarget?
    private var visibleDisplayPlan: SuggestionDisplayPlan?

    public convenience init(
        surfaceAdapter: ChatGPTBrowserSurfaceAdapter,
        textInjector: any NativeTextInjecting = NativeKeyboardTextInjector(),
        rootProvider: @escaping @MainActor () -> AXUIElement?,
        routeURLProvider:
            @escaping @MainActor () -> String?
    ) {
        self.init(
            surfaceAdapter: surfaceAdapter,
            textInjector: textInjector,
            overlay: ChatGPTGhostTextOverlay(
                diagnosticScope: surfaceAdapter.browserKind == .safari
                    ? ChatGPTGhostTextOverlay.safariDiagnosticScope
                    : ChatGPTGhostTextOverlay.chromeDiagnosticScope
            ),
            caretPositioner: ChatGPTNativeMacCaretPositioner(),
            rootProvider: rootProvider,
            renderSurfaceProvider: {
                root,
                revisionId in
                surfaceAdapter
                    .suggestionSurfaceState(
                        from: root,
                        pageURL:
                            routeURLProvider(),
                        revisionId: revisionId
                    )
            },
            injectionTargetProvider: { root, revisionId in
                surfaceAdapter.injectionTarget(
                    from: root,
                    pageURL: routeURLProvider(),
                    revisionId: revisionId
                )
            }
        )
    }

    init(
        surfaceAdapter: ChatGPTBrowserSurfaceAdapter,
        textInjector: any NativeTextInjecting,
        overlay: any ChatGPTGhostTextDisplaying,
        caretPositioner: any ChatGPTCaretPositioning,
        rootProvider: @escaping @MainActor () -> AXUIElement?,
        renderSurfaceProvider: (@MainActor (AXUIElement, UInt64) -> SuggestionSurfaceState?)? = nil,
        injectionTargetProvider: @escaping @MainActor (AXUIElement, UInt64) -> ChatGPTBrowserInjectionTarget?
    ) {
        self.surfaceAdapter = surfaceAdapter
        self.textInjector = textInjector
        self.rootProvider = rootProvider
        self.overlay = overlay
        self.caretPositioner = caretPositioner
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
            return commit.reject(
                reason: .missingPlacement,
                physicalClear: boundedOverlayClear()
            )
        }

        guard let preparedShow = overlay.prepareShow(
            displayPlan.suggestionText,
            placement: placement
        ) else {
            return commit.reject(
                reason: .overlayRejected,
                physicalClear: boundedOverlayClear()
            )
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

    public func clear(
        _ displayPlan: SuggestionDisplayPlan,
        commit: SuggestionClearCommit
    ) async -> Bool {
        commit.perform(physicalClear: boundedOverlayClear())
    }

    public func clearSuggestion(
        surfaceID: String?,
        commit: SuggestionClearCommit
    ) async -> Bool {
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
        let shouldMoveCaret = shouldMoveCaretBeforeInjection(
            liveSurface: injectionTarget.surface,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof
        )
        var result: SuggestionInjectionResult?
        guard postAuthorization.postKeyboardEvent({ destination in
            if shouldMoveCaret,
               !caretPositioner.moveCaretToDraftEnd(
                   element: injectionTarget.element,
                   draft: surfaceProof.draft
               ) {
                result = .notAttempted(reason: "caretMoveFailedBeforePost")
                return false
            }
            let injectionResult = SuggestionInjectionResult.nativeTextInjection(
                textInjector.inject(
                    text,
                    destination: destination,
                    shouldContinue: { postAuthorization.canDispatchKeyboardEvent() }
                )
            )
            result = injectionResult
            return injectionResult.posted
        }) else {
            return result ?? .notAttempted(
                reason: "acceptanceInvalidatedBeforeHostMutation"
            )
        }
        return result ?? .notAttempted(reason: "injectionResolutionMissing")
    }

    private func shouldMoveCaretBeforeInjection(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState
    ) -> Bool {
        guard currentProof.proofKind == .live,
              renderedProof.proofKind == .live,
              liveSurface.surfaceID == currentProof.surfaceID,
              currentProof.surfaceID == renderedProof.surfaceID,
              SuggestionTextBytes.equals(
                  liveSurface.draft,
                  currentProof.draft
              ),
              SuggestionTextBytes.equals(
                  currentProof.draft,
                  renderedProof.draft
              ) else {
            return true
        }
        return false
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
