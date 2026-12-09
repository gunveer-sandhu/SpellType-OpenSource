import SpellTypeDiagnostics
import SpellTypeInputEvents
import AppKit
import Combine
import Foundation

@MainActor
public final class SpellTypeOrchestrator: ObservableObject {
    @Published public private(set) var isStarting = false
    @Published public private(set) var hasStarted = false

    private let appState: AppState
    private let inputController: InputController
    private let settings: AppSettings
    private let accessibilityPermissionCoordinator: AccessibilityPermissionCoordinator
    private let modelRecoveryCoordinator: ModelRecoveryCoordinator
    private let preflightEvaluator: @MainActor () -> StartupPreflightReport
    private let modelLoader: @MainActor () async -> ModelStartupResult
    private let modelUnloader: @MainActor () async -> Void
    private let accessibilityTrustProvider: @MainActor () -> Bool
    private var openOnboardingHandler: (@MainActor () -> Void)?
    private var openModelRecoveryHandler: (@MainActor (ModelRecoveryCoordinator) -> Void)?
    private var closeModelRecoveryHandler: (@MainActor () -> Void)?
    private var lifecycleHooksInstalled = false
    private var modelUnloadTask: Task<Void, Never>?

    public convenience init(
        appState: AppState,
        inputController: InputController,
        accessibilityPermissionPresenter: any AccessibilityPermissionPresenting,
        settings: AppSettings = .shared
    ) {
        self.init(
            appState: appState,
            inputController: inputController,
            accessibilityPermissionPresenter: accessibilityPermissionPresenter,
            settings: settings,
            modelRecoveryCoordinator: ModelRecoveryCoordinator(appState: appState),
            preflightEvaluator: {
                StartupPreflight.evaluate()
            },
            modelLoader: {
                await ModelStartup.load()
            },
            modelUnloader: {
                await ModelStartup.unload()
            },
            accessibilityTrustProvider: {
                AccessibilityPermissionCoordinator.isTrusted()
            }
        )
    }

    init(
        appState: AppState,
        inputController: InputController,
        accessibilityPermissionPresenter: any AccessibilityPermissionPresenting,
        settings: AppSettings = .shared,
        modelRecoveryCoordinator: ModelRecoveryCoordinator,
        preflightEvaluator: @escaping @MainActor () -> StartupPreflightReport,
        modelLoader: @escaping @MainActor () async -> ModelStartupResult,
        modelUnloader: @escaping @MainActor () async -> Void,
        accessibilityTrustProvider: @escaping @MainActor () -> Bool
    ) {
        self.appState = appState
        self.inputController = inputController
        self.modelRecoveryCoordinator = modelRecoveryCoordinator
        self.preflightEvaluator = preflightEvaluator
        self.modelLoader = modelLoader
        self.modelUnloader = modelUnloader
        self.accessibilityTrustProvider = accessibilityTrustProvider
        self.accessibilityPermissionCoordinator = AccessibilityPermissionCoordinator(
            presenter: accessibilityPermissionPresenter,
            trustProvider: accessibilityTrustProvider
        )
        self.settings = settings
        DiagnosticLog.log("[App] Orchestrator initialized")
    }

    public func start(
        openOnboarding: @escaping @MainActor () -> Void,
        openModelRecovery: @escaping @MainActor (ModelRecoveryCoordinator) -> Void,
        closeModelRecovery: @escaping @MainActor () -> Void = {}
    ) {
        let startupStart = CFAbsoluteTimeGetCurrent()
        openOnboardingHandler = openOnboarding
        openModelRecoveryHandler = openModelRecovery
        closeModelRecoveryHandler = closeModelRecovery
        guard !isStarting && !hasStarted else {
            DiagnosticLog.log(
                "[App] start skipped: isStarting=\(isStarting), hasStarted=\(hasStarted)"
            )
            return
        }
        isStarting = true
        installLifecycleHooksIfNeeded()
        DiagnosticLog.log("[App] orchestrator start")

        if !settings.hasCompletedOnboarding {
            DiagnosticLog.log("[App] Onboarding not completed - opening onboarding window")
            openOnboarding()
            isStarting = false
            return
        }

        let preflight = preflightEvaluator()

        if !preflight.modelsInstalled {
            handleMissingModels(
                openModelRecovery: openModelRecovery
            )
            return
        }

        if !preflight.accessibilityTrusted {
            DiagnosticLog.log("[App] WARNING: Accessibility permission not yet granted")
            isStarting = false
            waitForAccessibility(
                wasAlreadyTrusted: false,
                openOnboarding: openOnboarding,
                openModelRecovery: openModelRecovery,
                closeModelRecovery: closeModelRecovery
            )
            return
        }

        if !preflight.inputEventAccess.ready {
            DiagnosticLog.log(
                "[App] WARNING: Input event tap preflight failed with Accessibility trusted; failure=\(String(describing: preflight.inputEventAccess.failure))"
            )
            if preflight.inputEventAccess.failure == .processImageChanged {
                hasStarted = false
                isStarting = false
                closeModelRecoveryHandler?()
                appState.setDisabled(
                    reason: "SpellType Changed on Disk — Reopen Required"
                )
                inputController.enterProcessImageChangedTerminalState(
                    source: "startupPreflight"
                )
                return
            }
            isStarting = false
            waitForTextFieldAccessRefresh(
                openOnboarding: openOnboarding,
                openModelRecovery: openModelRecovery,
                closeModelRecovery: closeModelRecovery,
                failure: preflight.inputEventAccess.failure
            )
            return
        }

        Task { @MainActor in
            await self.loadModelAndStart(
                startupStart: startupStart,
                inputStart: preflight.inputStart,
                openOnboarding: openOnboarding,
                openModelRecovery: openModelRecovery,
                closeModelRecovery: closeModelRecovery
            )
        }
    }

    public func setAutocompletePaused(_ paused: Bool) {
        if settings.autocompletePaused != paused {
            settings.autocompletePaused = paused
        }

        guard hasStarted else { return }
        if paused {
            modelUnloadTask?.cancel()
            inputController.pause()
            modelUnloadTask = Task { @MainActor [modelUnloader] in
                await modelUnloader()
            }
            return
        }

        modelUnloadTask?.cancel()
        modelUnloadTask = nil
        Task { @MainActor in
            await self.reloadModelAndResumeInput()
        }
    }

    public func openCurrentModelRecovery(
        openModelRecovery: @escaping @MainActor (ModelRecoveryCoordinator) -> Void
    ) {
        openModelRecoveryHandler = openModelRecovery
        guard appState.modelRecoveryRequirement != nil else { return }
        openModelRecovery(modelRecoveryCoordinator)
    }

    private func installLifecycleHooksIfNeeded() {
        guard !lifecycleHooksInstalled else { return }
        lifecycleHooksInstalled = true

        #if DEBUG
        DevelopmentDiagnostics.shared.startNewRun(reason: "appLaunch")
        #endif
        DiagnosticLog.log("[App] SpellType starting")

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak inputController] _ in
            #if DEBUG
            DevelopmentDiagnostics.shared.finishRun(reason: "appTermination")
            #endif
            Task { @MainActor in
                await inputController?.stop()
                DiagnosticLog.log("[App] Cleanup completed")
            }
        }
    }

    private func loadModelAndStart(
        startupStart: CFAbsoluteTime,
        inputStart: InputStartPreflightReport,
        openOnboarding: @escaping @MainActor () -> Void,
        openModelRecovery: @escaping @MainActor (ModelRecoveryCoordinator) -> Void,
        closeModelRecovery: @escaping @MainActor () -> Void
    ) async {
        setLoadingModelState()
        let modelStartup = await modelLoader()

        guard modelStartup.ready else {
            handleModelLoadFailure(
                modelLoadMs: modelStartup.durationMs,
                failureDescription: modelStartup.failureDescription
            )
            return
        }

        DiagnosticLog.log(
            "[App] Model loaded successfully in \(String(format: "%.0f", modelStartup.durationMs))ms, ready=\(modelStartup.ready)"
        )
        do {
            try await startInput(initialState: inputStart)
            markRuntimeStarted(startupStart: startupStart)
        } catch InputMonitorError.eventTapCreationFailed {
            let accessibilityTrusted = accessibilityTrustProvider()
            DiagnosticLog.log(
                "[App] Event tap failed, accessibilityTrusted=\(accessibilityTrusted)"
            )
            hasStarted = false
            isStarting = false
            if accessibilityTrusted {
                waitForTextFieldAccessRefresh(
                    openOnboarding: openOnboarding,
                    openModelRecovery: openModelRecovery,
                    closeModelRecovery: closeModelRecovery,
                    failure: .eventTapCreationFailed
                )
            } else {
                waitForAccessibility(
                    wasAlreadyTrusted: false,
                    openOnboarding: openOnboarding,
                    openModelRecovery: openModelRecovery,
                    closeModelRecovery: closeModelRecovery
                )
            }
        } catch InputMonitorError.processImageChanged {
            DiagnosticLog.log(
                "[App] Input startup stopped because the process image changed; termination is in progress"
            )
            hasStarted = false
            isStarting = false
            closeModelRecoveryHandler?()
        } catch InputMonitorError.eventPostAccessDenied {
            DiagnosticLog.log(
                "[App] Input startup blocked: event-post access denied"
            )
            hasStarted = false
            isStarting = false
            waitForTextFieldAccessRefresh(
                openOnboarding: openOnboarding,
                openModelRecovery: openModelRecovery,
                closeModelRecovery: closeModelRecovery,
                failure: .eventPostAccessDenied
            )
        } catch {
            DiagnosticLog.log("[App] ERROR: Input start failed: \(error.localizedDescription)")
            appState.setDisabled(reason: "Input Error")
            closeModelRecoveryHandler?()
            isStarting = false
        }
    }

    private func startInput(initialState: InputStartPreflightReport) async throws {
        let start = CFAbsoluteTimeGetCurrent()
        DiagnosticLog.log("[App] Starting input...")
        try await inputController.start(
            initialState: initialState,
            appState: appState,
            userPaused: settings.autocompletePaused
        )
        let durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        DiagnosticLog.log("[App] Input started in \(String(format: "%.0f", durationMs))ms")
    }

    private func reloadModelAndResumeInput() async {
        setLoadingModelState()
        let modelStartup = await modelLoader()
        guard modelStartup.ready else {
            handleModelLoadFailure(
                modelLoadMs: modelStartup.durationMs,
                failureDescription: modelStartup.failureDescription
            )
            return
        }
        guard !settings.autocompletePaused else {
            appState.setPaused()
            closeModelRecoveryHandler?()
            return
        }
        inputController.resume()
        closeModelRecoveryHandler?()
    }

    private func handleModelLoadFailure(
        modelLoadMs: Double,
        failureDescription: String?
    ) {
        DiagnosticLog.log(
            "[App] ERROR: Model load failed after \(String(format: "%.0f", modelLoadMs))ms: \(failureDescription ?? "unknown")"
        )
        isStarting = false
        presentModelRecovery(reason: .modelLoadFailed(
            modelName: ModelStartup.primaryModelName,
            failureDescription: failureDescription
        ))
    }

    private func setLoadingModelState() {
        if appState.modelRecoveryRequirement != nil {
            appState.setModelRecoveryInProgress(reason: "Starting SpellType")
        } else {
            appState.setDisabled(reason: "Loading Model")
        }
    }

    private func handleMissingModels(
        openModelRecovery: @escaping @MainActor (ModelRecoveryCoordinator) -> Void
    ) {
        DiagnosticLog.log("[App] Models missing - opening model recovery")
        appState.setModelRecoveryRequired(reason: "Model Installation Required")
        isStarting = false
        modelRecoveryCoordinator.prepareForMissingModel { [weak self] in
            self?.continueAfterModelRecovery()
        }
        openModelRecovery(modelRecoveryCoordinator)
    }

    private func presentModelRecovery(reason: ModelRecoveryCoordinator.Reason) {
        guard let openModelRecoveryHandler else {
            DiagnosticLog.log("[App] ERROR: model recovery requested before presenter was installed")
            appState.setModelRecoveryRequired(reason: "Model Installation Required")
            return
        }

        switch reason {
        case .missingModel:
            modelRecoveryCoordinator.prepareForMissingModel { [weak self] in
                self?.continueAfterModelRecovery()
            }
        case .modelLoadFailed(let modelName, let failureDescription):
            modelRecoveryCoordinator.prepareForModelLoadFailure(
                modelName: modelName,
                failureDescription: failureDescription
            ) { [weak self] in
                self?.continueAfterModelRecovery()
            }
        }
        openModelRecoveryHandler(modelRecoveryCoordinator)
    }

    private func continueAfterModelRecovery() {
        guard let openOnboardingHandler, let openModelRecoveryHandler else {
            DiagnosticLog.log("[App] ERROR: model recovery completed before startup handlers were installed")
            appState.setModelRecoveryRequired(reason: "Model Installation Required")
            return
        }

        if hasStarted {
            Task { @MainActor in
                await self.reloadModelAndResumeInput()
            }
            return
        }

        start(
            openOnboarding: openOnboardingHandler,
            openModelRecovery: openModelRecoveryHandler,
            closeModelRecovery: closeModelRecoveryHandler ?? {}
        )
    }

    private func markRuntimeStarted(startupStart: CFAbsoluteTime) {
        accessibilityPermissionCoordinator.cancel()
        hasStarted = true
        isStarting = false
        closeModelRecoveryHandler?()

        let totalMs = (CFAbsoluteTimeGetCurrent() - startupStart) * 1000
        DiagnosticLog.log(
            "[App] Runtime started - total startup took \(String(format: "%.0f", totalMs))ms"
        )
    }

    private func waitForAccessibility(
        wasAlreadyTrusted: Bool,
        openOnboarding: @escaping @MainActor () -> Void,
        openModelRecovery: @escaping @MainActor (ModelRecoveryCoordinator) -> Void,
        closeModelRecovery: @escaping @MainActor () -> Void
    ) {
        appState.setDisabled(
            reason: "Text Field & Keyboard Access Needed",
            permissionRequirement: .accessibility
        )
        closeModelRecovery()
        accessibilityPermissionCoordinator.requestAndWait(wasAlreadyTrusted: wasAlreadyTrusted) { [weak self] in
            self?.start(
                openOnboarding: openOnboarding,
                openModelRecovery: openModelRecovery,
                closeModelRecovery: closeModelRecovery
            )
        }
    }

    private func waitForTextFieldAccessRefresh(
        openOnboarding: @escaping @MainActor () -> Void,
        openModelRecovery: @escaping @MainActor (ModelRecoveryCoordinator) -> Void,
        closeModelRecovery: @escaping @MainActor () -> Void,
        failure: InputEventAccessProbeFailure?
    ) {
        DiagnosticLog.log(
            "[App] Text field access refresh needed: Accessibility trusted but default event tap unavailable; failure=\(String(describing: failure))"
        )
        appState.setDisabled(
            reason: "Text Field & Keyboard Access Refresh Needed",
            permissionRequirement: .textFieldAccessRefresh
        )
        closeModelRecovery()
        accessibilityPermissionCoordinator.requestAndWait(wasAlreadyTrusted: true) { [weak self] in
            self?.start(
                openOnboarding: openOnboarding,
                openModelRecovery: openModelRecovery,
                closeModelRecovery: closeModelRecovery
            )
        }
    }
}
