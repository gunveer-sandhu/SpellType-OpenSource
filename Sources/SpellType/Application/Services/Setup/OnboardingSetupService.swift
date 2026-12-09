import AppKit
import Foundation
import SpellTypeAccessibility
import SpellTypeDiagnostics
import SpellTypeInputEvents
import SpellTypeModel

@MainActor
enum OnboardingModelImportOutcome: Equatable {
    case completed
    case cancelled
    case failed(message: String)
}

@MainActor
protocol OnboardingSetupServicing: AnyObject {
    var modelsAreInstalled: Bool { get }

    func currentAccessibilityTrust() -> Bool
    func requestAccessibilityPermission() -> Bool
    func verifyInputEventAccess() async -> InputEventAccessProbeReport
    func importModel(from directory: URL) async -> OnboardingModelImportOutcome
    func completeOnboarding() -> Bool
}

@MainActor
protocol OnboardingSetupSettingsProviding: AnyObject {
    var hasCompletedOnboarding: Bool { get set }
}

extension AppSettings: OnboardingSetupSettingsProviding {}

@MainActor
final class OnboardingSetupService: OnboardingSetupServicing {
    private let modelInstaller: ModelInstallationManager
    private let settings: any OnboardingSetupSettingsProviding
    private let modelsAreInstalledProvider: @MainActor () -> Bool
    private let accessibilityTrustRequester: any AccessibilityTrustRequesting
    private let inputEventAccessProbe: @Sendable () -> InputEventAccessProbeReport

    init(
        modelInstaller: ModelInstallationManager = ModelInstallationManager(),
        settings: any OnboardingSetupSettingsProviding = AppSettings.shared,
        modelsAreInstalledProvider: (@MainActor () -> Bool)? = nil,
        accessibilityTrustRequester: any AccessibilityTrustRequesting = LiveAccessibilityTrustRequester(),
        inputEventAccessProbe: @escaping @Sendable () -> InputEventAccessProbeReport = {
            InputEventAccessProbe.evaluate()
        }
    ) {
        self.modelInstaller = modelInstaller
        self.settings = settings
        self.modelsAreInstalledProvider = modelsAreInstalledProvider ?? {
            modelInstaller.areModelsInstalled()
        }
        self.accessibilityTrustRequester = accessibilityTrustRequester
        self.inputEventAccessProbe = inputEventAccessProbe
    }

    var modelsAreInstalled: Bool {
        modelsAreInstalledProvider()
    }

    func currentAccessibilityTrust() -> Bool {
        accessibilityTrustRequester.isTrusted()
    }

    func requestAccessibilityPermission() -> Bool {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) {
            NSWorkspace.shared.open(url)
        }
        return currentAccessibilityTrust()
    }

    func verifyInputEventAccess() async -> InputEventAccessProbeReport {
        let probe = inputEventAccessProbe
        return await Task.detached(priority: .userInitiated) {
            probe()
        }.value
    }

    func importModel(from directory: URL) async -> OnboardingModelImportOutcome {
        do {
            try await modelInstaller.importModel(from: directory)
            guard modelsAreInstalled else {
                return .failed(message: "SpellType could not verify the installed model.")
            }
            DiagnosticLog.log("[Onboarding] Local model installed")
            return .completed
        } catch ModelInstallationError.cancelled {
            return .cancelled
        } catch {
            return .failed(message: error.localizedDescription)
        }
    }

    func completeOnboarding() -> Bool {
        guard modelsAreInstalled else { return false }
        settings.hasCompletedOnboarding = true
        return true
    }
}
