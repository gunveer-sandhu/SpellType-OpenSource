import Foundation

struct DeferredAppSwitchObservation: Equatable {
    let bundleId: String?
    let capturedAtUptimeNanoseconds: UInt64
}

@MainActor
final class TypingTargetCoordinator {
    private enum Defaults {
        /// Covers the short NSWorkspace/frontmost-app race after a keystroke is delivered.
        static let lockTTLSeconds: CFTimeInterval = 1.5
    }

    private var keystrokeProcessingDepth = 0
    private var deferredAppSwitchObservations:
        [DeferredAppSwitchObservation] = []
    private var typingTargetLock: TypingTargetLock?
    private let lockTTLSeconds: CFTimeInterval

    init(lockTTLSeconds: CFTimeInterval = Defaults.lockTTLSeconds) {
        self.lockTTLSeconds = lockTTLSeconds
    }

    var isProcessingKeystroke: Bool {
        keystrokeProcessingDepth > 0
    }

    var processingDepth: Int {
        keystrokeProcessingDepth
    }

    func beginKeystrokeProcessing() {
        keystrokeProcessingDepth += 1
    }

    func endKeystrokeProcessingDeferredAppSwitchObservations()
        -> [DeferredAppSwitchObservation]? {
        keystrokeProcessingDepth = max(0, keystrokeProcessingDepth - 1)
        guard keystrokeProcessingDepth == 0,
              !deferredAppSwitchObservations.isEmpty else {
            return nil
        }
        let observations = deferredAppSwitchObservations
        deferredAppSwitchObservations.removeAll(keepingCapacity: true)
        return observations
    }

    func deferAppSwitchUntilKeystrokeCompletes(
        bundleId: String?,
        capturedAtUptimeNanoseconds: UInt64
    ) {
        deferredAppSwitchObservations.append(
            DeferredAppSwitchObservation(
                bundleId: bundleId,
                capturedAtUptimeNanoseconds: capturedAtUptimeNanoseconds
            )
        )
        if deferredAppSwitchObservations.count > 8 {
            deferredAppSwitchObservations.removeFirst(
                deferredAppSwitchObservations.count - 8
            )
        }
    }

    func rememberTypingTarget(bundleId: String, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        typingTargetLock = TypingTargetLock(
            bundleId: bundleId,
            expiresAt: now + lockTTLSeconds
        )
    }

    func activeTypingTargetLock(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> TypingTargetLock? {
        guard let lock = typingTargetLock else { return nil }
        guard lock.isActive(now: now) else {
            typingTargetLock = nil
            return nil
        }
        return lock
    }

    func clearTypingTarget() {
        typingTargetLock = nil
    }
}
