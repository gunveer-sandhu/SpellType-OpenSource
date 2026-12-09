import Darwin
import Foundation

/// Monotonic physical-order proof for input that can move writable focus.
///
/// Recording mouse-down inside the event-tap callback lets higher layers
/// compare independently delivered pointer and keyboard capture facts without
/// putting application lifecycle state into the low-level input module.
public enum HostFocusBoundaryCaptureFence {
    public struct Snapshot: Equatable, Sendable {
        public let globalGeneration: UInt64
        public let processGeneration: UInt64
    }

    private static let state = State()

    public static func snapshot(
        for processIdentifier: pid_t
    ) -> Snapshot {
        state.snapshot(for: processIdentifier)
    }

    @discardableResult
    public static func recordBoundary(
        for processIdentifier: pid_t?
    ) -> Snapshot {
        state.recordBoundary(for: processIdentifier)
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var globalGeneration: UInt64 = 0
        private var generationByProcessIdentifier: [pid_t: UInt64] = [:]

        func snapshot(for processIdentifier: pid_t) -> Snapshot {
            lock.withLock {
                Snapshot(
                    globalGeneration: globalGeneration,
                    processGeneration:
                        generationByProcessIdentifier[
                            processIdentifier,
                            default: 0
                        ]
                )
            }
        }

        func recordBoundary(
            for processIdentifier: pid_t?
        ) -> Snapshot {
            lock.withLock {
                globalGeneration = next(globalGeneration)
                if let processIdentifier, processIdentifier > 0 {
                    generationByProcessIdentifier[processIdentifier] =
                        next(
                            generationByProcessIdentifier[
                                processIdentifier,
                                default: 0
                            ]
                        )
                }
                return snapshotLocked(
                    for: processIdentifier ?? 0
                )
            }
        }

        private func snapshotLocked(
            for processIdentifier: pid_t
        ) -> Snapshot {
            Snapshot(
                globalGeneration: globalGeneration,
                processGeneration:
                    generationByProcessIdentifier[
                        processIdentifier,
                        default: 0
                    ]
            )
        }

        private func next(_ value: UInt64) -> UInt64 {
            let advanced = value &+ 1
            return advanced == 0 ? 1 : advanced
        }
    }
}
