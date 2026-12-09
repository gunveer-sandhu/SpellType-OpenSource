import Combine
import Foundation
import SpellTypeDiagnostics
import SpellTypeInputEvents

enum OnboardingModelState: Equatable {
    case idle
    case importing
    case ready
    case failed(String)
}

@MainActor
enum OnboardingInputEventAccessState: Equatable {
    case notChecked
    case checking
    case available
    case failed(InputEventAccessProbeFailure?)
}

@MainActor
final class OnboardingSetupViewModel: ObservableObject {
    @Published private(set) var accessibilityGranted: Bool
    @Published private(set) var inputEventAccessState: OnboardingInputEventAccessState = .notChecked
    @Published private(set) var modelState: OnboardingModelState = .idle

    private let setupService: any OnboardingSetupServicing
    private var inputEventAccessProbeTask: Task<Bool, Never>?
    private var shouldRetryFailedInputEventAccessOnActivation = false

    init(setupService: any OnboardingSetupServicing = OnboardingSetupService()) {
        self.setupService = setupService
        self.accessibilityGranted = setupService.currentAccessibilityTrust()
        DiagnosticLog.log("[Onboarding] setup initialized: accessibility=\(accessibilityGranted ? "GRANTED" : "DENIED"), bundleId=\(Bundle.main.bundleIdentifier ?? "unknown")")
        if accessibilityGranted {
            verifyInputEventAccessIfNeeded()
        }
    }

    var inputEventAccessGranted: Bool {
        inputEventAccessState == .available
    }

    var inputEventAccessIsChecking: Bool {
        inputEventAccessState == .checking
    }

    func refreshAccessibilityPermission(forceInputEventAccessRetry: Bool = false) {
        let newState = setupService.currentAccessibilityTrust()
        if newState != accessibilityGranted {
            DiagnosticLog.log("[Onboarding] Accessibility permission changed: \(accessibilityGranted) -> \(newState)")
        }
        if !newState {
            inputEventAccessProbeTask?.cancel()
            inputEventAccessProbeTask = nil
            inputEventAccessState = .notChecked
            shouldRetryFailedInputEventAccessOnActivation = false
        }
        accessibilityGranted = newState
        if newState {
            if forceInputEventAccessRetry && shouldRetryFailedInputEventAccessOnActivation {
                shouldRetryFailedInputEventAccessOnActivation = false
                verifyInputEventAccess(force: true)
            } else {
                verifyInputEventAccessIfNeeded()
            }
        }
    }

    func requestAccessibilityPermission() {
        let wasGranted = accessibilityGranted
        let wasFailed = isInputEventAccessFailed
        accessibilityGranted = setupService.requestAccessibilityPermission()
        if wasGranted && wasFailed {
            shouldRetryFailedInputEventAccessOnActivation = true
            return
        }
        if accessibilityGranted && (!wasGranted || inputEventAccessState == .notChecked) {
            verifyInputEventAccess(force: true)
        }
    }

    func verifyInputEventAccessIfNeeded() {
        guard accessibilityGranted else { return }
        switch inputEventAccessState {
        case .notChecked:
            verifyInputEventAccess(force: false)
        case .checking, .available, .failed:
            return
        }
    }

    @discardableResult
    func confirmTextFieldAccessReady() async -> Bool {
        refreshAccessibilityPermission()
        guard accessibilityGranted else { return false }
        if inputEventAccessGranted { return true }
        if inputEventAccessIsChecking {
            return await inputEventAccessProbeTask?.value ?? inputEventAccessGranted
        }
        return await runInputEventAccessProbe()
    }

    func refreshModelState() {
        guard modelState != .importing else { return }
        if setupService.modelsAreInstalled {
            modelState = .ready
        } else if modelState == .ready {
            modelState = .idle
        }
    }

    func importModel(from directory: URL) async {
        guard modelState != .importing else { return }
        modelState = .importing

        switch await setupService.importModel(from: directory) {
        case .completed:
            modelState = .ready
        case .cancelled:
            modelState = .idle
            refreshModelState()
        case .failed(let message):
            modelState = .failed(message)
        }
    }

    func completeOnboarding() -> Bool {
        guard setupService.completeOnboarding() else {
            DiagnosticLog.log("[Onboarding] Model unavailable while completing setup")
            modelState = .failed("The installed model is unavailable. Choose its folder again.")
            return false
        }

        DiagnosticLog.log("[Onboarding] Setup complete")
        return true
    }

    private func verifyInputEventAccess(force: Bool) {
        guard accessibilityGranted else { return }
        if !force, inputEventAccessState == .checking || inputEventAccessState == .available {
            return
        }

        inputEventAccessProbeTask?.cancel()
        inputEventAccessProbeTask = Task { @MainActor [weak self] in
            await self?.runInputEventAccessProbe() ?? false
        }
    }

    private var isInputEventAccessFailed: Bool {
        if case .failed = inputEventAccessState {
            return true
        }
        return false
    }

    @discardableResult
    private func runInputEventAccessProbe() async -> Bool {
        guard accessibilityGranted else { return false }
        inputEventAccessState = .checking
        let report = await setupService.verifyInputEventAccess()
        guard !Task.isCancelled else { return false }
        if report.isAvailable {
            DiagnosticLog.log("[Onboarding] Input event tap preflight succeeded")
            inputEventAccessState = .available
            return true
        }

        DiagnosticLog.log(
            "[Onboarding] Input event tap preflight failed: \(String(describing: report.failure))"
        )
        inputEventAccessState = .failed(report.failure)
        return false
    }
}
