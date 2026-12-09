import Darwin
import Foundation

/// Capture-to-disposition ordering for physical input that can invalidate a
/// visible suggestion.
///
/// The global watermark covers app-switch clicks and scrolls whose target PID
/// is not the process that owns an outstanding render authorization. The
/// process watermark keeps host-specific ordering explicit. A renderer may
/// commit visibility only from a settled snapshot and while that snapshot is
/// stable, so input still inside the event-tap callback cannot act on a ghost
/// shown after the physical input was captured.
public enum HostPhysicalInputCaptureFence {
    private static let state = State()

    public struct Snapshot: Equatable, Sendable {
        public let globalCapturedGeneration: UInt64
        public let globalDispositionGeneration: UInt64
        public let processCapturedGeneration: UInt64
        public let processDispositionGeneration: UInt64

        public var isSettled: Bool {
            globalCapturedGeneration == globalDispositionGeneration &&
                processCapturedGeneration == processDispositionGeneration
        }
    }

    public static func snapshot(
        for processIdentifier: pid_t
    ) -> Snapshot {
        state.snapshot(for: processIdentifier)
    }

    public static func withStableSnapshot<Result>(
        _ expected: Snapshot,
        for processIdentifier: pid_t,
        perform: () -> Result
    ) -> Result? {
        state.withStableSnapshot(
            expected,
            for: processIdentifier,
            perform: perform
        )
    }

    /// Proves that the event-tap callback which captured `snapshot` has
    /// completed disposition. Later input may advance the live fence without
    /// changing this exact event's capture identity.
    public static func dispositionHasResolved(
        _ snapshot: Snapshot,
        for processIdentifier: pid_t
    ) -> Bool {
        state.dispositionHasResolved(
            snapshot,
            for: processIdentifier
        )
    }

    static func recordKeyDown(for processIdentifier: pid_t?) {
        _ = state.recordCapture(for: processIdentifier)
    }

    @discardableResult
    static func recordPointerBoundary(
        for processIdentifier: pid_t?
    ) -> Snapshot {
        state.recordCapture(for: processIdentifier)
    }

    static func recordDispositionResolved(for processIdentifier: pid_t?) {
        state.recordDispositionResolved(for: processIdentifier)
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var globalCapturedGeneration: UInt64 = 0
        private var globalDispositionGeneration: UInt64 = 0
        private var capturedGenerationByProcessIdentifier: [pid_t: UInt64] = [:]
        private var dispositionGenerationByProcessIdentifier: [pid_t: UInt64] = [:]

        func snapshot(for processIdentifier: pid_t) -> Snapshot {
            lock.withLock {
                snapshotLocked(for: processIdentifier)
            }
        }

        func withStableSnapshot<Result>(
            _ expected: Snapshot,
            for processIdentifier: pid_t,
            perform: () -> Result
        ) -> Result? {
            lock.lock()
            defer { lock.unlock() }
            guard expected.isSettled,
                  snapshotLocked(for: processIdentifier) == expected else {
                return nil
            }
            return perform()
        }

        func dispositionHasResolved(
            _ snapshot: Snapshot,
            for processIdentifier: pid_t
        ) -> Bool {
            lock.withLock {
                globalDispositionGeneration >=
                    snapshot.globalCapturedGeneration &&
                    dispositionGenerationByProcessIdentifier[
                        processIdentifier,
                        default: 0
                    ] >= snapshot.processCapturedGeneration
            }
        }

        func recordCapture(
            for processIdentifier: pid_t?
        ) -> Snapshot {
            lock.withLock {
                globalCapturedGeneration = next(globalCapturedGeneration)
                if let processIdentifier, processIdentifier > 0 {
                    capturedGenerationByProcessIdentifier[processIdentifier] =
                        next(capturedGenerationByProcessIdentifier[processIdentifier, default: 0])
                }
                return snapshotLocked(
                    for: processIdentifier ?? 0
                )
            }
        }

        func recordDispositionResolved(for processIdentifier: pid_t?) {
            lock.withLock {
                // Event-tap callbacks are serialized, so resolution advances
                // in the same order as capture without a looser assignment to
                // whichever generation happens to be latest.
                globalDispositionGeneration = next(globalDispositionGeneration)
                if let processIdentifier, processIdentifier > 0 {
                    dispositionGenerationByProcessIdentifier[processIdentifier] =
                        next(dispositionGenerationByProcessIdentifier[processIdentifier, default: 0])
                }
            }
        }

        private func snapshotLocked(for processIdentifier: pid_t) -> Snapshot {
            Snapshot(
                globalCapturedGeneration: globalCapturedGeneration,
                globalDispositionGeneration: globalDispositionGeneration,
                processCapturedGeneration:
                    capturedGenerationByProcessIdentifier[processIdentifier, default: 0],
                processDispositionGeneration:
                    dispositionGenerationByProcessIdentifier[processIdentifier, default: 0]
            )
        }

        private func next(_ value: UInt64) -> UInt64 {
            let advanced = value &+ 1
            return advanced == 0 ? 1 : advanced
        }
    }
}
