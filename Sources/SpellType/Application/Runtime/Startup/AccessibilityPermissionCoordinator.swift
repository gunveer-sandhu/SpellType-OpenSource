import Foundation
import SpellTypeAccessibility
import SpellTypeDiagnostics

@MainActor
final class AccessibilityPermissionCoordinator {
    private enum Defaults {
        static let pollMaxAttempts = 300
        static let pollIntervalNanoseconds: UInt64 = 1_000_000_000
    }

    private var pollingTask: Task<Void, Never>?
    private let presenter: any AccessibilityPermissionPresenting
    private let trustProvider: @MainActor () -> Bool

    init(
        presenter: any AccessibilityPermissionPresenting,
        trustProvider: @escaping @MainActor () -> Bool = {
            LiveAccessibilityTrustRequester().isTrusted()
        }
    ) {
        self.presenter = presenter
        self.trustProvider = trustProvider
    }

    static func isTrusted() -> Bool {
        LiveAccessibilityTrustRequester().isTrusted()
    }

    func cancel() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    func requestAndWait(
        wasAlreadyTrusted: Bool,
        onRetry: @escaping @MainActor () -> Void
    ) {
        if wasAlreadyTrusted {
            showStaleTrustAlert(onRetry: onRetry)
            return
        }

        guard presenter.showAccessibilityPermissionPrimer() == .retry else {
            presenter.terminateApplication()
            return
        }

        if trustProvider() {
            DiagnosticLog.log("[App] Accessibility trust already granted after primer, retrying startup")
            onRetry()
            return
        }

        presenter.openAccessibilitySettings()
        startTrustPolling(
            logMessage: "[App] Opened Accessibility settings, polling for Text Field & Keyboard Access...",
            onRetry: onRetry
        )
    }

    private func pollForTrust(onRetry: @escaping @MainActor () -> Void) async {
        var attempts = 0
        while !trustProvider() {
            guard !Task.isCancelled else { return }
            attempts += 1
            if attempts >= Defaults.pollMaxAttempts {
                pollingTask = nil
                DiagnosticLog.log(
                    "[App] Accessibility permission timed out after \(Defaults.pollMaxAttempts)s"
                )
                if presenter.showPermissionTimeoutAlert() == .retry {
                    startTrustPolling(
                        logMessage: "[App] Reopened Accessibility settings, polling for Text Field & Keyboard Access",
                        onRetry: onRetry
                    )
                } else {
                    presenter.terminateApplication()
                }
                return
            }
            try? await Task.sleep(nanoseconds: Defaults.pollIntervalNanoseconds)
        }

        pollingTask = nil
        DiagnosticLog.log("[App] Accessibility permission granted, retrying startup")
        onRetry()
    }

    private func showStaleTrustAlert(onRetry: @escaping @MainActor () -> Void) {
        DiagnosticLog.log("[App] Stale TCC: AXIsProcessTrusted=true but tap creation failed")
        presenter.openAccessibilitySettings()

        if presenter.showStaleTrustAlert() == .retry {
            onRetry()
        } else {
            presenter.terminateApplication()
        }
    }

    private func startTrustPolling(
        logMessage: String,
        onRetry: @escaping @MainActor () -> Void
    ) {
        guard pollingTask == nil else {
            DiagnosticLog.log("[App] Accessibility permission polling already active")
            return
        }

        DiagnosticLog.log(logMessage)
        pollingTask = Task { @MainActor [weak self] in
            await self?.pollForTrust(onRetry: onRetry)
        }
    }
}
