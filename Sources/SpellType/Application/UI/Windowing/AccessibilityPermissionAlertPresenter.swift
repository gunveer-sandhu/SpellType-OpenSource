import AppKit
import Foundation

@MainActor
public final class AccessibilityPermissionAlertPresenter: AccessibilityPermissionPresenting {
    public init() {}

    public func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func showAccessibilityPermissionPrimer() -> AccessibilityPermissionPresenterDecision {
        runCompletionAlert(
            title: "Set Up Text Field & Keyboard Access",
            message:
                "SpellType uses macOS Accessibility to read the text field you're "
                + "writing in, follow your typing flow, and place suggestions at the cursor. Everything stays "
                + "on this Mac, and SpellType only inserts text when you accept a suggestion.",
            primaryButtonTitle: "Turn On Text Field & Keyboard Access"
        )
    }

    public func showStaleTrustAlert() -> AccessibilityPermissionPresenterDecision {
        runCompletionAlert(
            title: "Refresh Text Field & Keyboard Access",
            message:
                "macOS shows SpellType as trusted, but rejected the keyboard event path SpellType needs. "
                + "In Privacy & Security > Accessibility, turn SpellType off, then on, and click I've Refreshed Access.",
            primaryButtonTitle: "I've Refreshed Access"
        )
    }

    public func showPermissionTimeoutAlert() -> AccessibilityPermissionPresenterDecision {
        runGuidedPermissionAlert(
            title: "Turn On Text Field & Keyboard Access",
            message:
                "SpellType is still waiting for Accessibility in System Settings. "
                + "Turn on SpellType under Privacy & Security > Accessibility, and "
                + "suggestions will start automatically once macOS confirms access.",
            primaryButtonTitle: "Turn On Text Field & Keyboard Access",
            openSettings: { [weak self] in
                self?.openAccessibilitySettings()
            }
        )
    }

    private func runGuidedPermissionAlert(
        title: String,
        message: String,
        primaryButtonTitle: String,
        openSettings: @escaping @MainActor () -> Void
    ) -> AccessibilityPermissionPresenterDecision {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: primaryButtonTitle)
        alert.addButton(withTitle: "Quit SpellType")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return .quit
        }

        openSettings()
        return .retry
    }

    private func runCompletionAlert(
        title: String,
        message: String,
        primaryButtonTitle: String
    ) -> AccessibilityPermissionPresenterDecision {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: primaryButtonTitle)
        alert.addButton(withTitle: "Quit SpellType")
        return alert.runModal() == .alertFirstButtonReturn ? .retry : .quit
    }

    public func terminateApplication() {
        NSApplication.shared.terminate(nil)
    }
}
