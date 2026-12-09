import CoreGraphics
import Foundation
import SpellTypeAutoComplete
import SpellTypeDiagnostics
import SpellTypeProductWritingContracts
import SpellTypeSuggestionHandoff
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

@MainActor
enum OnboardingDemoAutocompleteStatus: Equatable {
    case idle
    case waitingForStarter
    case preparingSuggestion
    case suggestionVisible
    case accepting
    case failed(String)
}

enum OnboardingDemoScript {
    static let surfaceID = "onboarding-demo-reply"
    static let contextFrameID = "onboarding-demo-chat-v1"
    static let starterDraft = "Yes, I"
    static let firstChunk = " can join this afternoon."
    static let topUpChunk = " I’ll send the invite."

    static let contextTurns = [
        ChatProductContextTurn(
            text: "The client moved the deadline to next Friday."
        ),
        ChatProductContextTurn(
            text: "Can you join a quick sync this afternoon to adjust the timeline?"
        ),
    ]

    static func matchesStarter(_ draft: String) -> Bool {
        SuggestionTextBytes.equals(draft, starterDraft)
    }
}

@MainActor
final class OnboardingDemoScriptedModelExecutor: AutocompleteModelExecuting {
    private(set) var executedRequests: [AutocompleteModelRequest] = []

    func execute(
        _ request: AutocompleteModelRequest,
        traceId _: String?
    ) async -> AutocompleteModelExecutionOutcome {
        executedRequests.append(request)

        if SuggestionTextBytes.hasSuffix(
            request.prompt,
            OnboardingDemoScript.starterDraft +
                OnboardingDemoScript.firstChunk
        ) {
            return .chunk(AutocompleteModelChunk(
                requestID: request.id,
                text: OnboardingDemoScript.topUpChunk
            ))
        }
        if SuggestionTextBytes.hasSuffix(
            request.prompt,
            OnboardingDemoScript.starterDraft
        ) {
            return .chunk(AutocompleteModelChunk(
                requestID: request.id,
                text: OnboardingDemoScript.firstChunk
            ))
        }
        return .failed(reason: "unexpectedOnboardingDemoPrompt")
    }

    func cancelExecution(
        requestID _: UInt64?,
        cachePolicy _: AutocompleteCancellationCachePolicy
    ) {}
}

@MainActor
final class OnboardingDemoAutocompleteService {
    typealias SuggestionDisplayHandler = @MainActor (String) -> Bool
    typealias SuggestionClearHandler = @MainActor () -> Void
    typealias SuggestionInjectionHandler = @MainActor (String) -> String?
    typealias StatusHandler = @MainActor (OnboardingDemoAutocompleteStatus) -> Void

    var onShowSuggestion: SuggestionDisplayHandler?
    var onClearSuggestion: SuggestionClearHandler?
    var onInjectSuggestion: SuggestionInjectionHandler?
    var onStatusChanged: StatusHandler?

    private static let suggestionInlineWidth: CGFloat = 430
    private static let demoFontSize: CGFloat = 15
    private static let preparationFailureMessage =
        "The guided suggestion could not be prepared. Type “Yes, I” again."

    private let modelExecutor: any AutocompleteModelExecuting
    private let writingAdapter: ChatWritingAdapter
    private let acceptancePostAuthorization:
        SuggestionInjectionPostAuthorization
    private var draft = ""
    private var revisionId: UInt64 = 1
    private var refreshGeneration: UInt64 = 0
    private var presentationGeneration: UInt64 = 0
    private var refreshTask: Task<Void, Never>?
    private var isPresentationActive = false
    private var hasVisibleSuggestion = false
    private var renderedDisplayPlan: SuggestionDisplayPlan?
    private var visibleAcceptanceToken: SuggestionAcceptanceToken?
    private var activeAcceptancePresentationGeneration: UInt64?

    private var status: OnboardingDemoAutocompleteStatus = .idle {
        didSet {
            guard status != oldValue else { return }
            onStatusChanged?(status)
        }
    }

    private lazy var pipeline: AutocompletePipeline = {
        let executor = OnboardingDemoSuggestionExecutor(service: self)
        let autocompleteTelemetry = NoOpAutocompleteTelemetrySink.shared
        let handoff: SuggestionHandoffCoordinator
        #if DEBUG
        handoff = SuggestionHandoffCoordinator(
            executor: DiagnosticSuggestionOutputExecutor(
                executor: executor,
                appBundleId: "com.spelltype.app.onboarding-demo"
            )
        )
        #else
        handoff = SuggestionHandoffCoordinator(executor: executor)
        #endif

        return AutocompletePipeline(
            textMeasurer: AppKitAutocompleteTextMeasurer(),
            configuration: AutocompleteSessionConfiguration(maxChunkTokens: 8),
            modelExecutor: modelExecutor,
            suggestionHandoff: handoff,
            acceptedSurfaceProjector: { surface, acceptedText in
                Self.projectAcceptedDemoSurface(
                    acceptedText,
                    from: surface
                )
            },
            onTabCaptureUpdate: { [weak self] update in
                switch update {
                case .available(let capture)
                    where capture.dispatchReadiness == .ready:
                    self?.visibleAcceptanceToken = capture.token
                case .available:
                    self?.visibleAcceptanceToken = nil
                case .settleExactPhysicalAcceptance:
                    break
                case .swallowUntilNextState,
                     .prepareReplacementAndSwallowUntilNextState,
                     .revokeAndSwallowUntilNextState,
                     .unavailable:
                    self?.visibleAcceptanceToken = nil
                case .unchanged:
                    break
                }
            },
            autocompleteTelemetry: autocompleteTelemetry,
            diagnosticAppBundleId: "com.spelltype.app.onboarding-demo"
        )
    }()

    init(
        modelExecutor: any AutocompleteModelExecuting =
            OnboardingDemoScriptedModelExecutor(),
        writingAdapter: ChatWritingAdapter = ChatWritingAdapter(),
        acceptancePostAuthorization:
            SuggestionInjectionPostAuthorization = .unrestricted
    ) {
        self.modelExecutor = modelExecutor
        self.writingAdapter = writingAdapter
        self.acceptancePostAuthorization = acceptancePostAuthorization
    }

    deinit {
        refreshTask?.cancel()
    }

    func activate(initialDraft: String) async {
        advancePresentationGeneration()
        let generation = presentationGeneration
        isPresentationActive = true
        refreshTask?.cancel()
        advanceRefreshGeneration()
        updateStoredDraft(initialDraft, incrementRevision: true)
        clearRenderedSuggestion()
        status = .idle

        await pipeline.reset(
            surfaceID: OnboardingDemoScript.surfaceID,
            reason: "onboardingDemoActivated",
            shouldContinue: { [weak self] in
                self?.isActivePresentation(generation) == true
            }
        )
        guard isActivePresentation(generation) else { return }
        scheduleRefresh(reason: "presentationActivated")
    }

    func deactivate() {
        guard isPresentationActive else { return }
        isPresentationActive = false
        advancePresentationGeneration()
        let generation = presentationGeneration
        refreshTask?.cancel()
        advanceRefreshGeneration()
        clearRenderedSuggestion()
        status = .idle

        Task { @MainActor [weak self] in
            guard let self else { return }
            await pipeline.reset(
                surfaceID: OnboardingDemoScript.surfaceID,
                reason: "onboardingDemoDeactivated",
                shouldContinue: { [weak self] in
                    guard let self else { return false }
                    return !self.isPresentationActive &&
                        self.presentationGeneration == generation
                }
            )
        }
    }

    func updateDraft(_ nextDraft: String) {
        guard isPresentationActive else { return }
        guard nextDraft != draft else {
            if OnboardingDemoScript.matchesStarter(nextDraft),
               !hasVisibleSuggestion {
                scheduleRefresh(reason: "sameDraftRefresh")
            }
            return
        }

        let beforeSurface = currentSurface()
        updateStoredDraft(nextDraft, incrementRevision: true)
        let afterSurface = currentSurface()
        hasVisibleSuggestion = false
        scheduleRefresh(
            reason: "draftChanged",
            interaction: .surfaceTextChanged(
                before: beforeSurface,
                after: afterSurface
            )
        )
    }

    func focusCurrentDraft(_ nextDraft: String) {
        guard isPresentationActive else { return }
        if nextDraft != draft {
            updateDraft(nextDraft)
            return
        }
        guard OnboardingDemoScript.matchesStarter(nextDraft),
              !hasVisibleSuggestion else {
            return
        }
        scheduleRefresh(reason: "focus")
    }

    @discardableResult
    func acceptVisibleSuggestion() async -> Bool {
        let generation = presentationGeneration
        guard isActivePresentation(generation),
              let visibleAcceptanceToken else {
            return false
        }
        activeAcceptancePresentationGeneration = generation
        defer {
            if activeAcceptancePresentationGeneration == generation {
                activeAcceptancePresentationGeneration = nil
            }
        }
        let surface = currentSurface()
        status = .accepting
        let result = await pipeline.acceptNext(
            surface: surface,
            expectedToken: visibleAcceptanceToken,
            postAuthorization: acceptancePostAuthorization,
            shouldContinue: { [weak self] in
                self?.isActivePresentation(generation) == true
            }
        )
        guard isActivePresentation(generation) else { return false }
        switch result {
        case .accepted(let acceptedText, _):
            DiagnosticLog.log(
                "[OnboardingDemo] Accepted guided autocomplete text length=\(acceptedText.count)"
            )
            if hasVisibleSuggestion {
                status = .suggestionVisible
            } else {
                status = .failed(Self.preparationFailureMessage)
            }
            return true

        case .rejected(let rejection):
            status = hasVisibleSuggestion
                ? .suggestionVisible
                : .failed(Self.preparationFailureMessage)
            DiagnosticLog.log(
                "[OnboardingDemo] Guided autocomplete accept rejected: \(rejection.reason)"
            )
            return false
        }
    }

    @discardableResult
    func dismissVisibleSuggestion() async -> Bool {
        let generation = presentationGeneration
        guard isActivePresentation(generation),
              hasVisibleSuggestion else {
            return false
        }
        refreshTask?.cancel()
        advanceRefreshGeneration()
        let surface = currentSurface()
        await pipeline.handleSurfaceInteraction(
            .dismiss(
                surfaceID: OnboardingDemoScript.surfaceID,
                revisionId: surface.revisionId
            ),
            surfaceProof: surface
        )
        guard isActivePresentation(generation) else { return false }
        clearRenderedSuggestion()
        status = .waitingForStarter
        DiagnosticLog.log(
            "[OnboardingDemo] Dismissed guided autocomplete suggestion"
        )
        return true
    }

    func writingContract(for surface: SuggestionSurfaceState) -> WritingAutocompleteContract {
        writingAdapter.autocompleteContract(
            from: ChatProductWritingContract(
                surfaceID: surface.surfaceID,
                revisionId: surface.revisionId,
                contextTurns: OnboardingDemoScript.contextTurns,
                contextFrameID: OnboardingDemoScript.contextFrameID,
                userContext: surface.draft,
                userDraft: surface.draft
            )
        )
    }

    func waitForPendingWorkForValidation() async {
        await refreshTask?.value
        await pipeline.waitForModelIdle()
    }

    fileprivate func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState
    ) -> SuggestionRenderResult {
        guard isPresentationActive,
              displayPlan.surfaceID == OnboardingDemoScript.surfaceID,
              surfaceProof.surfaceID == OnboardingDemoScript.surfaceID,
              surfaceProof.revisionId == revisionId,
              SuggestionTextBytes.equals(surfaceProof.draft, draft),
              onShowSuggestion?(displayPlan.suggestionText) == true else {
            return .rejected(reason: .renderProofRejected)
        }

        hasVisibleSuggestion = true
        renderedDisplayPlan = displayPlan
        status = .suggestionVisible
        DiagnosticLog.log(
            "[OnboardingDemo] Rendered guided autocomplete suggestion length=\(displayPlan.suggestionText.count)"
        )
        return .rendered(surfaceProof: surfaceProof)
    }

    fileprivate func clear(
        displayPlan: SuggestionDisplayPlan? = nil,
        surfaceID: String? = nil
    ) {
        guard surfaceID == nil ||
            surfaceID == OnboardingDemoScript.surfaceID else {
            return
        }
        if let displayPlan,
           renderedDisplayPlan != displayPlan {
            return
        }
        clearRenderedSuggestion()
        if isPresentationActive,
           status != .accepting {
            status = OnboardingDemoScript.matchesStarter(draft)
                ? .preparingSuggestion
                : .waitingForStarter
        }
    }

    fileprivate func inject(_ text: String) -> SuggestionInjectionResult {
        guard let generation = activeAcceptancePresentationGeneration,
              isActivePresentation(generation) else {
            return .notAttempted(reason: "demoPresentationInactive")
        }
        guard !text.isEmpty else {
            return .notAttempted(reason: "emptyDemoInjection")
        }
        guard let updatedDraft = onInjectSuggestion?(text) else {
            return .notAttempted(reason: "demoTextViewUnavailable")
        }
        // Tab acceptance advances the pipeline's projected surface locally.
        // Keep that projection on the current host revision so the remaining
        // authorized chunk can render immediately without a synthetic reread.
        updateStoredDraft(updatedDraft, incrementRevision: false)
        hasVisibleSuggestion = false
        return .posted(reason: "onboardingDemoTextView")
    }

    private func scheduleRefresh(
        reason: String,
        interaction: SuggestionInteraction? = nil
    ) {
        guard isPresentationActive else { return }
        advanceRefreshGeneration()
        let generation = refreshGeneration
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            await self?.refresh(
                generation: generation,
                reason: reason,
                interaction: interaction
            )
        }
    }

    private func refresh(
        generation: UInt64,
        reason: String,
        interaction: SuggestionInteraction?
    ) async {
        guard isCurrentRefresh(generation) else { return }
        guard OnboardingDemoScript.matchesStarter(draft) else {
            await pipeline.reset(
                surfaceID: OnboardingDemoScript.surfaceID,
                reason: "onboardingDemoWaitingForStarter",
                shouldContinue: { [weak self] in
                    self?.isCurrentRefresh(generation) == true
                }
            )
            guard isCurrentRefresh(generation) else { return }
            clearRenderedSuggestion()
            status = .waitingForStarter
            return
        }

        status = .preparingSuggestion
        let surface = currentSurface()
        let writing = writingContract(for: surface)
        DiagnosticLog.log(
            "[OnboardingDemo] Preparing guided autocomplete: reason=\(reason), revision=\(surface.revisionId), draftLength=\(draft.count)"
        )
        await pipeline.update(
            writing: writing,
            surface: surface,
            interaction: interaction
        )
        await pipeline.waitForModelIdle()
        guard isCurrentRefresh(generation) else { return }
        if !hasVisibleSuggestion, status == .preparingSuggestion {
            status = .failed(Self.preparationFailureMessage)
        }
    }

    private func currentSurface() -> SuggestionSurfaceState {
        SuggestionSurfaceState(
            surfaceID: OnboardingDemoScript.surfaceID,
            revisionId: revisionId,
            draft: draft,
            placement: Self.demoPlacement,
            canInject: true
        )
    }

    private static func projectAcceptedDemoSurface(
        _ acceptedText: String,
        from surface: SuggestionSurfaceState
    ) -> SuggestionSurfaceState {
        SuggestionSurfaceState(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                surface.surroundingContextObservationRevision,
            draft: surface.draft + acceptedText,
            placementReadiness: surface.placementReadiness,
            canInject: surface.canInject,
            proofKind: .projected,
            projectionBaseDraft:
                surface.proofKind == .projected
                    ? surface.projectionBaseDraft ?? surface.draft
                    : surface.draft
        )
    }

    private static var demoPlacement: SuggestionPlacement {
        SuggestionPlacement(
            composeFrame: CGRect(x: 0, y: 0, width: 520, height: 86),
            caretRect: CGRect(
                x: 0,
                y: 0,
                width: 1,
                height: demoFontSize + 5
            ),
            remainingInlineWidth: suggestionInlineWidth,
            lineHeight: demoFontSize + 5,
            fontName: nil,
            fontSize: demoFontSize
        )
    }

    private func updateStoredDraft(
        _ nextDraft: String,
        incrementRevision: Bool
    ) {
        draft = nextDraft
        if incrementRevision {
            revisionId &+= 1
            if revisionId == 0 {
                revisionId = 1
            }
        }
    }

    private func clearRenderedSuggestion() {
        hasVisibleSuggestion = false
        renderedDisplayPlan = nil
        visibleAcceptanceToken = nil
        onClearSuggestion?()
    }

    private func advanceRefreshGeneration() {
        refreshGeneration &+= 1
        if refreshGeneration == 0 {
            refreshGeneration = 1
        }
    }

    private func advancePresentationGeneration() {
        presentationGeneration &+= 1
        if presentationGeneration == 0 {
            presentationGeneration = 1
        }
    }

    private func isActivePresentation(_ generation: UInt64) -> Bool {
        isPresentationActive && presentationGeneration == generation
    }

    private func isCurrentRefresh(_ generation: UInt64) -> Bool {
        isPresentationActive && refreshGeneration == generation &&
            !Task.isCancelled
    }
}

@MainActor
private final class OnboardingDemoSuggestionExecutor:
    SuggestionSurfaceRendering,
    SuggestionSurfaceInjecting {
    private weak var service: OnboardingDemoAutocompleteService?

    init(service: OnboardingDemoAutocompleteService) {
        self.service = service
    }

    func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        commit: SuggestionRenderCommit
    ) async -> SuggestionRenderResult {
        guard let service else {
            return commit.reject(reason: .renderRejected, physicalClear: {})
        }
        return commit.show(
            renderedSurfaceProof: surfaceProof,
            physicalShow: {
                service.render(
                    displayPlan,
                    surfaceProof: surfaceProof
                ).rendered
            },
            rollbackToEmpty: {
                service.clear(
                    displayPlan: displayPlan,
                    surfaceID: displayPlan.surfaceID
                )
            }
        )
    }

    func clear(
        _ displayPlan: SuggestionDisplayPlan,
        commit: SuggestionClearCommit
    ) async -> Bool {
        commit.perform { [weak service] in
            service?.clear(
                displayPlan: displayPlan,
                surfaceID: displayPlan.surfaceID
            )
        }
    }

    func clearSuggestion(
        surfaceID: String?,
        commit: SuggestionClearCommit
    ) async -> Bool {
        commit.perform { [weak service] in
            service?.clear(surfaceID: surfaceID)
        }
    }

    func inject(
        _ injection: SuggestionAuthorizedInjection,
        surfaceProof _: SuggestionSurfaceState,
        renderedSurfaceProof _: SuggestionSurfaceState,
        postAuthorization: SuggestionInjectionPostAuthorization,
        shouldContinue: () -> Bool
    ) async -> SuggestionInjectionResult {
        guard shouldContinue() else {
            return .notAttempted(reason: "cancelledBeforeDemoInjection")
        }
        var result: SuggestionInjectionResult?
        guard postAuthorization.post({
            result = service?.inject(injection.textToInject) ??
                .notAttempted(reason: "demoServiceUnavailable")
            return result?.posted == true
        }) else {
            return result ?? .notAttempted(
                reason: "acceptanceInvalidatedBeforeDemoInjection"
            )
        }
        return result ??
            .notAttempted(reason: "demoInjectionResolutionMissing")
    }
}
