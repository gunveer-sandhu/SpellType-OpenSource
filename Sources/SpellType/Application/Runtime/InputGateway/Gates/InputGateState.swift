import AppKit
import Foundation

/// Thread-safe frontmost-app support cache shared with runtime gates.
///
/// Unsupported here means the app has no dedicated SpellType runtime adapter.
final class FrontmostAppSupportState: @unchecked Sendable {
    private let lock = NSLock()
    private var supported = true
    private var bundleId: String?

    var isSupported: Bool {
        lock.lock()
        defer { lock.unlock() }
        return supported
    }

    var isUnsupported: Bool {
        !isSupported
    }

    @discardableResult
    func update(bundleId newBundleId: String?, supported newSupported: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let changed = bundleId != newBundleId || supported != newSupported
        bundleId = newBundleId
        supported = newSupported
        return changed
    }

    func snapshot() -> (bundleId: String?, supported: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (bundleId, supported)
    }
}

/// Thread-safe runtime input suspension cache shared with the event tap.
final class InputSuspensionState: @unchecked Sendable {
    private let lock = NSLock()
    private var blocked = false

    var isBlocked: Bool {
        lock.lock()
        defer { lock.unlock() }
        return blocked
    }

    @discardableResult
    func update(blocked newBlocked: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let changed = blocked != newBlocked
        blocked = newBlocked
        return changed
    }
}

@MainActor
struct InputGateDependencies {
    let frontmostBundleIdProvider: @MainActor () -> String?
    let frontmostSupportState: FrontmostAppSupportState
    let inputSuspensionState: InputSuspensionState
    let userPauseState: InputSuspensionState

    init(
        frontmostBundleIdProvider: @escaping @MainActor () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        },
        frontmostSupportState: FrontmostAppSupportState = FrontmostAppSupportState(),
        inputSuspensionState: InputSuspensionState = InputSuspensionState(),
        userPauseState: InputSuspensionState = InputSuspensionState()
    ) {
        self.frontmostBundleIdProvider = frontmostBundleIdProvider
        self.frontmostSupportState = frontmostSupportState
        self.inputSuspensionState = inputSuspensionState
        self.userPauseState = userPauseState
    }
}
