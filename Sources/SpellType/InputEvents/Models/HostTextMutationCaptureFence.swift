import Darwin
import Foundation

/// Capture-time ordering for generic host text mutations.
///
/// Recording happens on the event-tap callback before the semantic event is
/// emitted. Readers can cheaply snapshot a target's latest captured generation
/// around a host read and detect intervening text input without waiting for the
/// application runtime to process that input.
public enum HostTextMutationCaptureFence {
    public struct Snapshot: Equatable, Sendable {
        public let capturedGeneration: UInt64?
        public let hostDeliveryGeneration: UInt64?
        public let runtimeResolutionGeneration: UInt64?

        public init(
            capturedGeneration: UInt64?,
            hostDeliveryGeneration: UInt64?,
            runtimeResolutionGeneration: UInt64?
        ) {
            self.capturedGeneration = capturedGeneration
            self.hostDeliveryGeneration = hostDeliveryGeneration
            self.runtimeResolutionGeneration = runtimeResolutionGeneration
        }
    }

    private static let state = State()

    /// Returns the latest mutation generation captured for `processIdentifier`,
    /// or nil when this process has not received a captured mutation.
    public static func latestGeneration(
        for processIdentifier: pid_t
    ) -> UInt64? {
        state.latestGeneration(for: processIdentifier)
    }

    public static func latestHostDeliveryGeneration(
        for processIdentifier: pid_t
    ) -> UInt64? {
        state.latestHostDeliveryGeneration(for: processIdentifier)
    }

    public static func latestRuntimeResolutionGeneration(
        for processIdentifier: pid_t
    ) -> UInt64? {
        state.latestRuntimeResolutionGeneration(for: processIdentifier)
    }

    public static func snapshot(for processIdentifier: pid_t) -> Snapshot {
        state.snapshot(for: processIdentifier)
    }

    /// Performs a bounded state commit while capture/delivery/processing
    /// generations remain locked to `expected`. Event-tap recording uses the
    /// same lock, closing the final check-to-commit race.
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

    public static func recordRuntimeResolution(of event: KeystrokeEvent) {
        guard let processIdentifier = event.targetProcessIdentifier,
              let generation = event.hostTextMutationGeneration else {
            return
        }
        state.recordRuntimeResolution(
            generation: generation,
            for: processIdentifier
        )
    }

    public static func recordRuntimeResolution(
        generation: UInt64?,
        for processIdentifier: pid_t?
    ) {
        guard let generation, let processIdentifier else { return }
        state.recordRuntimeResolution(
            generation: generation,
            for: processIdentifier
        )
    }

    /// Marks semantic runtime work from the stopped pipeline as terminal.
    ///
    /// Host delivery is deliberately not advanced here. Consumed input can
    /// still be waiting for an asynchronous replay, and pass-through delivery
    /// markers can still be queued on the event-tap run loop. Reads therefore
    /// remain fenced until those independent host-delivery facts arrive.
    ///
    /// The caller must first prove that capture callbacks are quiescent and
    /// await cancellation of the pipeline's semantic consumers.
    public static func reconcileAfterPipelineStop() {
        state.reconcileAfterPipelineStop()
    }

    static func recordMutation(for processIdentifier: pid_t) -> UInt64 {
        state.recordMutation(for: processIdentifier)
    }

    static func recordHostDeliveryDispatched(
        generation: UInt64?,
        for processIdentifier: pid_t?
    ) {
        guard let generation, let processIdentifier else { return }
        state.recordHostDeliveryDispatched(
            generation: generation,
            for: processIdentifier
        )
    }

    /// Terminally resolves a consumed mutation that cannot be replayed because
    /// event-post access disappeared. This does not claim host delivery; it
    /// explicitly closes both ordering axes so later generations cannot remain
    /// fenced forever behind an event that was safely discarded.
    static func recordTerminalReplayDiscard(
        generation: UInt64?,
        for processIdentifier: pid_t?
    ) {
        guard let generation, let processIdentifier else { return }
        state.recordTerminalReplayDiscard(
            generation: generation,
            for: processIdentifier
        )
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var latestGenerationByProcessIdentifier: [pid_t: UInt64] = [:]
        private var latestHostDeliveryByProcessIdentifier: [pid_t: UInt64] = [:]
        private var latestRuntimeResolutionByProcessIdentifier: [pid_t: UInt64] = [:]
        private var pendingHostDeliveryGenerationsByProcessIdentifier:
            [pid_t: Set<UInt64>] = [:]
        private var pendingRuntimeResolutionGenerationsByProcessIdentifier:
            [pid_t: Set<UInt64>] = [:]

        func latestGeneration(for processIdentifier: pid_t) -> UInt64? {
            lock.withLock {
                latestGenerationByProcessIdentifier[processIdentifier]
            }
        }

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
            guard snapshotLocked(for: processIdentifier) == expected else {
                return nil
            }
            return perform()
        }

        func recordMutation(for processIdentifier: pid_t) -> UInt64 {
            lock.withLock {
                var generation = latestGenerationByProcessIdentifier[
                    processIdentifier,
                    default: 0
                ] &+ 1
                if generation == 0 { generation = 1 }
                latestGenerationByProcessIdentifier[processIdentifier] = generation
                return generation
            }
        }

        func latestHostDeliveryGeneration(
            for processIdentifier: pid_t
        ) -> UInt64? {
            lock.withLock {
                latestHostDeliveryByProcessIdentifier[processIdentifier]
            }
        }

        func latestRuntimeResolutionGeneration(
            for processIdentifier: pid_t
        ) -> UInt64? {
            lock.withLock {
                latestRuntimeResolutionByProcessIdentifier[processIdentifier]
            }
        }

        func recordHostDeliveryDispatched(
            generation: UInt64,
            for processIdentifier: pid_t
        ) {
            lock.withLock {
                advanceContiguousGeneration(
                    generation,
                    latest: &latestHostDeliveryByProcessIdentifier,
                    pending: &pendingHostDeliveryGenerationsByProcessIdentifier,
                    processIdentifier: processIdentifier
                )
            }
        }

        func recordRuntimeResolution(
            generation: UInt64,
            for processIdentifier: pid_t
        ) {
            lock.withLock {
                advanceContiguousGeneration(
                    generation,
                    latest: &latestRuntimeResolutionByProcessIdentifier,
                    pending: &pendingRuntimeResolutionGenerationsByProcessIdentifier,
                    processIdentifier: processIdentifier
                )
            }
        }

        func recordTerminalReplayDiscard(
            generation: UInt64,
            for processIdentifier: pid_t
        ) {
            lock.withLock {
                advanceContiguousGeneration(
                    generation,
                    latest: &latestHostDeliveryByProcessIdentifier,
                    pending: &pendingHostDeliveryGenerationsByProcessIdentifier,
                    processIdentifier: processIdentifier
                )
                advanceContiguousGeneration(
                    generation,
                    latest: &latestRuntimeResolutionByProcessIdentifier,
                    pending: &pendingRuntimeResolutionGenerationsByProcessIdentifier,
                    processIdentifier: processIdentifier
                )
            }
        }

        func reconcileAfterPipelineStop() {
            lock.withLock {
                for (processIdentifier, capturedGeneration)
                    in latestGenerationByProcessIdentifier {
                    latestRuntimeResolutionByProcessIdentifier[
                        processIdentifier
                    ] = capturedGeneration
                }
                pendingRuntimeResolutionGenerationsByProcessIdentifier
                    .removeAll(keepingCapacity: true)
            }
        }

        private func snapshotLocked(for processIdentifier: pid_t) -> Snapshot {
            Snapshot(
                capturedGeneration:
                    latestGenerationByProcessIdentifier[processIdentifier],
                hostDeliveryGeneration:
                    latestHostDeliveryByProcessIdentifier[processIdentifier],
                runtimeResolutionGeneration:
                    latestRuntimeResolutionByProcessIdentifier[processIdentifier]
            )
        }

        private func advanceContiguousGeneration(
            _ generation: UInt64,
            latest: inout [pid_t: UInt64],
            pending: inout [pid_t: Set<UInt64>],
            processIdentifier: pid_t
        ) {
            var current = latest[processIdentifier] ?? 0
            guard generation > current else { return }
            if generation == current &+ 1 {
                current = generation
                var pendingGenerations = pending[processIdentifier] ?? []
                while pendingGenerations.remove(current &+ 1) != nil {
                    current &+= 1
                }
                latest[processIdentifier] = current
                pending[processIdentifier] = pendingGenerations.isEmpty
                    ? nil
                    : pendingGenerations
            } else {
                pending[processIdentifier, default: []].insert(generation)
            }
        }
    }
}
