import ApplicationServices
import Darwin
import SpellTypeAccessibility

/// Owns the live ChatGPT unified-desktop AX root and Chromium bridge.
///
/// Runtime selects the process. This surface host turns that app-neutral
/// process fact into one prepared host root shared by reads and writes.
@MainActor
public final class ChatGPTNativeMacLiveSurfaceHost {
    private let bridgeActivator:
        LiveAXHostAccessibilityBridgeActivator
    private var activeProcessIdentifier: pid_t?
    private var preparedProcessIdentifiers = Set<pid_t>()
    private var activationAttempts: [pid_t: Int] = [:]

    public init(
        bridgeActivator:
            LiveAXHostAccessibilityBridgeActivator =
                LiveAXHostAccessibilityBridgeActivator()
    ) {
        self.bridgeActivator = bridgeActivator
    }

    public func root(
        processIdentifier: pid_t
    ) -> AXUIElement? {
        guard processIdentifier > 0 else { return nil }
        activeProcessIdentifier = processIdentifier
        let root =
            AXUIElementCreateApplication(processIdentifier)
        prepareAccessibilityBridgeIfNeeded(
            root: root,
            processIdentifier: processIdentifier
        )
        return root
    }

    public func rootForActiveProcess() -> AXUIElement? {
        guard let activeProcessIdentifier else {
            return nil
        }
        return root(
            processIdentifier: activeProcessIdentifier
        )
    }

    public func selectActiveProcess(
        _ processIdentifier: pid_t?
    ) {
        activeProcessIdentifier = processIdentifier
        if processIdentifier == nil {
            preparedProcessIdentifiers.removeAll()
            activationAttempts.removeAll()
        }
    }

    private func prepareAccessibilityBridgeIfNeeded(
        root: AXUIElement,
        processIdentifier: pid_t
    ) {
        guard !preparedProcessIdentifiers
            .contains(processIdentifier) else {
            return
        }
        let attempt =
            (activationAttempts[processIdentifier] ?? 0) + 1
        activationAttempts[processIdentifier] = attempt
        let report =
            bridgeActivator.activateChromiumAccessibility(
                on: root
            )
        ChatGPTSurfaceDiagnostics
            .recordAccessibilityBridgeActivation(
                report: report,
                processIdentifier: processIdentifier,
                attempt: attempt
            )
        if report.isEnabled {
            preparedProcessIdentifiers.insert(
                processIdentifier
            )
        }
    }
}
