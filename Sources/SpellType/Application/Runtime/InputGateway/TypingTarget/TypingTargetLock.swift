import Foundation

/// Short-lived owner for "where typed text is actually going." It lets a
/// deferred app-switch notification prove whether it raced an in-flight
/// keystroke for another app.
struct TypingTargetLock {
    let bundleId: String
    let expiresAt: CFAbsoluteTime

    func isActive(now: CFAbsoluteTime) -> Bool {
        now < expiresAt
    }
}
