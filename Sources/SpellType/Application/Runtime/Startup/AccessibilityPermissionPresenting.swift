@MainActor
public enum AccessibilityPermissionPresenterDecision {
    case retry
    case quit
}

@MainActor
public protocol AccessibilityPermissionPresenting: AnyObject {
    func openAccessibilitySettings()
    func showAccessibilityPermissionPrimer() -> AccessibilityPermissionPresenterDecision
    func showStaleTrustAlert() -> AccessibilityPermissionPresenterDecision
    func showPermissionTimeoutAlert() -> AccessibilityPermissionPresenterDecision
    func terminateApplication()
}
