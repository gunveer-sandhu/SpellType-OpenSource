import Foundation
import SpellTypeAccessibility
import SpellTypeDiagnostics

@MainActor
final class InputPeriodicValidator {
    private enum Defaults {
        static let validationIntervalSeconds: Double = 1.0
    }

    typealias BoolProvider = @MainActor @Sendable () -> Bool
    typealias StringProvider = @MainActor @Sendable () -> String?
    typealias VoidCallback = @MainActor @Sendable () -> Void

    private let intervalSeconds: TimeInterval
    private let accessibilityTrustProvider: @MainActor @Sendable () -> Bool
    private var validationTask: Task<Void, Never>?
    private var wasProcessTrusted = true

    init(
        intervalSeconds: TimeInterval = Defaults.validationIntervalSeconds,
        accessibilityTrustProvider: @escaping @MainActor @Sendable () -> Bool = {
            LiveAccessibilityTrustRequester().isTrusted()
        }
    ) {
        self.intervalSeconds = intervalSeconds
        self.accessibilityTrustProvider = accessibilityTrustProvider
    }

    func start(
        isInputSuspended: @escaping BoolProvider,
        onSuspendedValidation: @escaping VoidCallback,
        onAccessibilityRevoked: @escaping VoidCallback,
        onAccessibilityRestored: @escaping VoidCallback,
        frontmostSupportIsSupported: @escaping BoolProvider,
        updateFrontmostSupport: @escaping BoolProvider,
        frontmostSupportBundleId: @escaping StringProvider
        ) {
        stop()
        wasProcessTrusted = accessibilityTrustProvider()
        validationTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(intervalSeconds * 1_000_000_000))
                guard !Task.isCancelled else { break }

                validatePermissionTrustState(
                    onAccessibilityRevoked: onAccessibilityRevoked,
                    onAccessibilityRestored: onAccessibilityRestored
                )

                if isInputSuspended() {
                    // Permission-loss recovery must not depend on a one-shot
                    // edge from the input monitor: that monitor may be stopped
                    // after a failed restart. Application keeps one bounded
                    // attempt per validation interval alive while suspended.
                    onSuspendedValidation()
                    continue
                }
                let wasSupported = frontmostSupportIsSupported()
                let isSupported = updateFrontmostSupport()
                if !isSupported {
                    if wasSupported {
                        DiagnosticLog.log("[Input] Validation entered unsupported app -> pass-through fast path [\(frontmostSupportBundleId() ?? "unknown")]")
                    }
                    continue
                }
            }
        }
    }

    func stop() {
        validationTask?.cancel()
        validationTask = nil
    }

    private func validatePermissionTrustState(
        onAccessibilityRevoked: VoidCallback,
        onAccessibilityRestored: VoidCallback
    ) {
        let isTrusted = accessibilityTrustProvider()
        if !isTrusted && wasProcessTrusted {
            wasProcessTrusted = false
            onAccessibilityRevoked()
        } else if isTrusted && !wasProcessTrusted {
            wasProcessTrusted = true
            onAccessibilityRestored()
        }
    }
}
