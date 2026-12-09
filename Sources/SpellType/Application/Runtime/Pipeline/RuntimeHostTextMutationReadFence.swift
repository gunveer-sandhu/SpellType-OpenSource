import Darwin
import SpellTypeInputEvents

struct RuntimeHostTextMutationCommitFence: Equatable, Sendable {
    let processIdentifier: pid_t
    let snapshot: HostTextMutationCaptureFence.Snapshot
}

struct RuntimeHostTextMutationReadRetryState: Equatable, Sendable {
    let capturedGeneration: UInt64
    let attempt: Int
}

enum RuntimeAutocompletePipelineMutationResult: Equatable, Sendable {
    case committed
    case hostTextMutationDeferred
    case staleRuntimeGeneration
}

struct RuntimeHostTextMutationReadDeferral: Sendable {
    let capturedGeneration: UInt64?
    let stage: String
    let reason: String
    let before: HostTextMutationCaptureFence.Snapshot
    let after: HostTextMutationCaptureFence.Snapshot?
}

enum RuntimeHostTextMutationFencedReadResult<Value> {
    case completed(
        Value,
        commitFence: RuntimeHostTextMutationCommitFence
    )
    case deferred(RuntimeHostTextMutationReadDeferral)
}

/// Executes the capture-to-commit proof for a host text read.
///
/// This focused Application/Runtime boundary translates InputEvents'
/// low-level monotonic generations into an application read transaction.
/// Scheduling and diagnostics remain with RuntimeAutocompleteCoordinator.
enum RuntimeHostTextMutationReadFence {
    static func read<Value>(
        processIdentifier: pid_t,
        perform: () -> Value
    ) -> RuntimeHostTextMutationFencedReadResult<Value> {
        let before = HostTextMutationCaptureFence.snapshot(
            for: processIdentifier
        )
        guard pipelineIsResolved(before) else {
            return .deferred(RuntimeHostTextMutationReadDeferral(
                capturedGeneration: before.capturedGeneration,
                stage: "beforeRead",
                reason: unresolvedReason(before),
                before: before,
                after: nil
            ))
        }

        let value = perform()
        let after = HostTextMutationCaptureFence.snapshot(
            for: processIdentifier
        )
        guard after == before else {
            return .deferred(RuntimeHostTextMutationReadDeferral(
                capturedGeneration: after.capturedGeneration,
                stage: "afterRead",
                reason: "mutationBoundaryChangedDuringRead",
                before: before,
                after: after
            ))
        }
        return .completed(
            value,
            commitFence: RuntimeHostTextMutationCommitFence(
                processIdentifier: processIdentifier,
                snapshot: after
            )
        )
    }

    /// Async host reads use the same physical-mutation transaction as
    /// synchronous reads. The caller may suspend while a SurfaceAdapter does
    /// expensive host I/O away from MainActor; any captured or delivered text
    /// mutation that crosses that suspension invalidates the result before it
    /// can reach AutoComplete.
    @MainActor
    static func read<Value>(
        processIdentifier: pid_t,
        perform: () async -> Value
    ) async -> RuntimeHostTextMutationFencedReadResult<Value> {
        let before = HostTextMutationCaptureFence.snapshot(
            for: processIdentifier
        )
        guard pipelineIsResolved(before) else {
            return .deferred(RuntimeHostTextMutationReadDeferral(
                capturedGeneration: before.capturedGeneration,
                stage: "beforeRead",
                reason: unresolvedReason(before),
                before: before,
                after: nil
            ))
        }

        let value = await perform()
        let after = HostTextMutationCaptureFence.snapshot(
            for: processIdentifier
        )
        guard after == before else {
            return .deferred(RuntimeHostTextMutationReadDeferral(
                capturedGeneration: after.capturedGeneration,
                stage: "afterRead",
                reason: "mutationBoundaryChangedDuringRead",
                before: before,
                after: after
            ))
        }
        return .completed(
            value,
            commitFence: RuntimeHostTextMutationCommitFence(
                processIdentifier: processIdentifier,
                snapshot: after
            )
        )
    }

    static func snapshotFields(
        _ snapshot: HostTextMutationCaptureFence.Snapshot,
        prefix: String
    ) -> [String: String] {
        [
            "\(prefix)CapturedGeneration":
                snapshot.capturedGeneration.map(String.init) ?? "nil",
            "\(prefix)HostDeliveryGeneration":
                snapshot.hostDeliveryGeneration.map(String.init) ?? "nil",
            "\(prefix)RuntimeResolutionGeneration":
                snapshot.runtimeResolutionGeneration.map(String.init) ??
                "nil",
        ]
    }

    private static func pipelineIsResolved(
        _ snapshot: HostTextMutationCaptureFence.Snapshot
    ) -> Bool {
        snapshot.capturedGeneration ==
            snapshot.hostDeliveryGeneration &&
            snapshot.capturedGeneration ==
            snapshot.runtimeResolutionGeneration
    }

    private static func unresolvedReason(
        _ snapshot: HostTextMutationCaptureFence.Snapshot
    ) -> String {
        let hostDeliveryPending =
            snapshot.capturedGeneration !=
            snapshot.hostDeliveryGeneration
        let runtimeResolutionPending =
            snapshot.capturedGeneration !=
            snapshot.runtimeResolutionGeneration
        switch (hostDeliveryPending, runtimeResolutionPending) {
        case (true, true):
            return "hostDeliveryAndRuntimeResolutionPending"
        case (true, false):
            return "hostDeliveryPending"
        case (false, true):
            return "runtimeResolutionPending"
        case (false, false):
            return "resolved"
        }
    }
}
