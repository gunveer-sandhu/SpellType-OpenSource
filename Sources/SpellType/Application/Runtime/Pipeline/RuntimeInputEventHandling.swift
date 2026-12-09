import Darwin
import SpellTypeAutoComplete
import SpellTypeInputEvents

/// One exact router ownership of an adapter. The generation distinguishes a
/// fresh acquisition of the same adapter from the ownership an earlier reset
/// already covered.
struct RuntimeResetOwnership: Hashable, Sendable {
    let adapterID: String
    let generation: UInt64
}

/// One reset operation whose adapter ownership was captured synchronously.
///
/// The lease starts immediately. Callers may await it before a dependent
/// refresh, while RuntimePipelineRouter also uses the same lease to keep newer
/// work for an owned adapter from interleaving with its reset.
public struct RuntimeResetLease: Sendable {
    let completion: Task<Void, Never>
    let coveredOwnerships: Set<RuntimeResetOwnership>

    init(
        completion: Task<Void, Never>,
        coveredOwnerships: Set<RuntimeResetOwnership> = []
    ) {
        self.completion = completion
        self.coveredOwnerships = coveredOwnerships
    }

    public func waitForCompletion() async {
        await completion.value
    }

    static func joining(
        _ leases: [RuntimeResetLease]
    ) -> RuntimeResetLease {
        RuntimeResetLease(
            completion: Task {
                for lease in leases {
                    await lease.waitForCompletion()
                }
            },
            coveredOwnerships: leases.reduce(into: []) {
                result,
                lease in
                result.formUnion(lease.coveredOwnerships)
            }
        )
    }
}

@MainActor
public protocol RuntimeInputEventHandling: AnyObject {
    /// Content-free runtime ownership used only when macOS reports an
    /// indeterminate system frontmost app while a supported host interaction
    /// is still provably alive.
    func protectedTargetProcessIdentifierForIndeterminateFrontmost() -> pid_t?
    /// Returns the settling delay requested by the runtime adapter candidates
    /// for this typed pretyping acquisition. Input owns scheduling, while the
    /// adapter boundary owns any product- or host-specific timing policy.
    func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64
    func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String?
    ) async
    func observePointerEvent(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) async
    func observeHostDeliveredPointerDrag(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    )
    func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String?
    )
    func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async
    func clearPhysicalSuggestionDisplay(
        publisherID: String
    ) async -> RuntimePhysicalSuggestionClearSettlement
    func cancelIdleModelPreparationForInteractiveInput()
    func cancelActivePendingWork(reason: String)
    func cancelActivePendingWork(context: RuntimeResetContext)
    func beginActiveReset(
        context: RuntimeResetContext
    ) -> RuntimeResetLease
    func beginActiveReset(
        context: RuntimeResetContext,
        extending resetLeases: [RuntimeResetLease]
    ) -> RuntimeResetLease
    func beginReset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) -> RuntimeResetLease
    func resetActive(reason: String) async
    func resetActive(context: RuntimeResetContext) async
    func reset(surfaceID: String?, reason: String) async
    func reset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) async
}

extension RuntimeInputEventHandling {
    func protectedTargetProcessIdentifierForIndeterminateFrontmost() -> pid_t? {
        nil
    }

    func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        _ = refresh
        return 0
    }

    func cancelIdleModelPreparationForInteractiveInput() {}

    func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String?
    ) {
        _ = event
        _ = targetBundleId
    }

    func observePointerEvent(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) async {
        _ = observation
        _ = targetBundleId
    }

    func observeHostDeliveredPointerDrag(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) {
        _ = observation
        _ = targetBundleId
    }

    func clearPhysicalSuggestionDisplay(
        publisherID: String
    ) async -> RuntimePhysicalSuggestionClearSettlement {
        _ = publisherID
        return .notCommitted
    }

    func cancelActivePendingWork(context: RuntimeResetContext) {
        cancelActivePendingWork(
            reason: context.diagnosticReason
        )
    }

    func beginActiveReset(
        context: RuntimeResetContext
    ) -> RuntimeResetLease {
        cancelActivePendingWork(context: context)
        let handler = self
        return RuntimeResetLease(
            completion: Task { @MainActor in
                await handler.resetActive(context: context)
            }
        )
    }

    func beginActiveReset(
        context: RuntimeResetContext,
        extending resetLeases: [RuntimeResetLease]
    ) -> RuntimeResetLease {
        RuntimeResetLease.joining(
            resetLeases + [
                beginActiveReset(context: context),
            ]
        )
    }

    func beginReset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) -> RuntimeResetLease {
        cancelActivePendingWork(context: context)
        let handler = self
        return RuntimeResetLease(
            completion: Task { @MainActor in
                await handler.reset(
                    surfaceID: surfaceID,
                    context: context
                )
            }
        )
    }

    func resetActive(context: RuntimeResetContext) async {
        await resetActive(reason: context.diagnosticReason)
    }

    func reset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) async {
        await reset(
            surfaceID: surfaceID,
            reason: context.diagnosticReason
        )
    }

    func reset(surfaceID: String?) async {
        await reset(
            surfaceID: surfaceID,
            context: RuntimeResetContext(
                kind: .requested,
                diagnosticReason: "resetRequested"
            )
        )
    }
}

@MainActor
final class NoOpRuntimeInputEventHandler: RuntimeInputEventHandling {
    func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String?
    ) async {
        _ = event
        _ = suggestionOpportunity
        _ = targetBundleId
    }

    func observePointerEvent(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) async {
        _ = observation
        _ = targetBundleId
    }

    func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        _ = refresh
    }

    func cancelIdleModelPreparationForInteractiveInput() {}

    func cancelActivePendingWork(reason: String) {
        _ = reason
    }

    func resetActive(reason: String) async {
        _ = reason
    }

    func reset(surfaceID: String?, reason: String) async {
        _ = surfaceID
        _ = reason
    }
}
