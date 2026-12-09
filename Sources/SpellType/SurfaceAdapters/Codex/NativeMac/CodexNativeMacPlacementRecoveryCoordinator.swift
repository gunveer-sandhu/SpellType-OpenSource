import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

/// Owns Codex's bounded recovery policy for live surfaces that remain
/// injectable but temporarily lack a caret placement, including the
/// host-mechanical diagnostics for each recovery attempt. Runtime does not
/// decide thresholds, retries, bridge refresh timing, or diagnostic meaning.
@MainActor
public final class CodexNativeMacPlacementRecoveryCoordinator {
    private struct SurfaceKey: Equatable {
        let processIdentifier: pid_t
        let surfaceID: String
    }

    private struct RecoveryRequest {
        let key: SurfaceKey
        let missCount: Int
        let attempt: Int
        let forceBridgeRefresh: Bool
    }

    private static let minimumDraftUTF16Length = 3
    private static let firstRecoveryMissCount = 24
    private static let recoveryMissStride = 24
    private static let bridgeRefreshAttemptInterval = 3

    private let bridgeActivator:
        LiveAXHostAccessibilityBridgeActivator
    private var currentKey: SurfaceKey?
    private var consecutivePlacementMisses = 0
    private var recoveryAttempts = 0
    private var unresolvedRecoveryAttempts = 0

    public init(
        bridgeActivator:
            LiveAXHostAccessibilityBridgeActivator =
                LiveAXHostAccessibilityBridgeActivator()
    ) {
        self.bridgeActivator = bridgeActivator
    }

    public func recoverIfNeeded<Value>(
        root: AXUIElement?,
        revisionID: UInt64,
        initialRead: () -> Value?,
        surface: (Value) -> SuggestionSurfaceState
    ) -> Value? {
        let initialValue = initialRead()
        guard let initialValue else {
            reset(reason: "surfaceMissing")
            return nil
        }

        let initialSurface = surface(initialValue)
        guard let processIdentifier =
                Self.processIdentifier(of: root),
              let request = recoveryRequest(
                  for: initialSurface,
                  processIdentifier: processIdentifier
              ) else {
            return initialValue
        }

        emit(
            .started,
            surface: initialSurface,
            request: request,
            revisionID: revisionID
        )

        let reboundValue = initialRead()
        if let reboundValue {
            let reboundSurface = surface(reboundValue)
            if reboundSurface.placement != nil {
                recordRecovered(
                    surface: reboundSurface,
                    request: request,
                    revisionID: revisionID,
                    source: "directReadRetry"
                )
                return reboundValue
            }
        }

        if request.forceBridgeRefresh, let root {
            let bridgeReport =
                bridgeActivator
                    .activateChromiumAccessibility(
                        on: root,
                        forceSet: true
                    )
            emit(
                .bridgeRefreshed,
                surface:
                    reboundValue.map(surface) ??
                    initialSurface,
                request: request,
                revisionID: revisionID,
                bridgeEnabled:
                    bridgeReport.isEnabled,
                bridgeAttributeCount:
                    bridgeReport.attributeReports.count
            )
            let bridgeValue = initialRead()
            if let bridgeValue {
                let bridgeSurface = surface(bridgeValue)
                if bridgeSurface.placement != nil {
                    recordRecovered(
                        surface: bridgeSurface,
                        request: request,
                        revisionID: revisionID,
                        source: "bridgeRefresh"
                    )
                    return bridgeValue
                }
                recordUnresolved(
                    surface: bridgeSurface,
                    request: request,
                    revisionID: revisionID,
                    source: "bridgeRefresh"
                )
                return bridgeValue
            }
        }

        if let reboundValue {
            recordUnresolved(
                surface: surface(reboundValue),
                request: request,
                revisionID: revisionID,
                source: "directReadRetry"
            )
            return reboundValue
        }

        recordUnresolved(
            surface: initialSurface,
            request: request,
            revisionID: revisionID,
            source: "directReadRetryMissing"
        )
        return initialValue
    }

    private func recoveryRequest(
        for surface: SuggestionSurfaceState,
        processIdentifier: pid_t
    ) -> RecoveryRequest? {
        guard isRecoverablePlacementMiss(surface) else {
            reset(
                reason: surface.placement != nil
                    ? "placementAvailable"
                    : "notRecoverablePlacementMiss"
            )
            return nil
        }

        let key = SurfaceKey(
            processIdentifier: processIdentifier,
            surfaceID: surface.surfaceID
        )
        if currentKey == key {
            consecutivePlacementMisses += 1
        } else {
            currentKey = key
            consecutivePlacementMisses = 1
            recoveryAttempts = 0
            unresolvedRecoveryAttempts = 0
        }

        guard shouldAttemptRecovery(
            missCount: consecutivePlacementMisses
        ) else {
            return nil
        }

        recoveryAttempts += 1
        let forceBridgeRefresh =
            recoveryAttempts > 1 &&
            recoveryAttempts %
                Self.bridgeRefreshAttemptInterval == 0
        return RecoveryRequest(
            key: key,
            missCount: consecutivePlacementMisses,
            attempt: recoveryAttempts,
            forceBridgeRefresh: forceBridgeRefresh
        )
    }

    private func shouldAttemptRecovery(
        missCount: Int
    ) -> Bool {
        guard missCount >= Self.firstRecoveryMissCount else {
            return false
        }
        return (
            missCount - Self.firstRecoveryMissCount
        ) % Self.recoveryMissStride == 0
    }

    private func isRecoverablePlacementMiss(
        _ surface: SuggestionSurfaceState
    ) -> Bool {
        surface.proofKind == .live &&
            surface.canInject &&
            surface.placement == nil &&
            surface.draft.utf16.count >=
                Self.minimumDraftUTF16Length
    }

    private func recordRecovered(
        surface: SuggestionSurfaceState,
        request: RecoveryRequest,
        revisionID: UInt64,
        source: String
    ) {
        emit(
            .recovered,
            surface: surface,
            request: request,
            revisionID: revisionID,
            source: source
        )
        clearState()
    }

    private func recordUnresolved(
        surface: SuggestionSurfaceState,
        request: RecoveryRequest,
        revisionID: UInt64,
        source: String
    ) {
        unresolvedRecoveryAttempts += 1
        emit(
            .unresolved,
            surface: surface,
            request: request,
            revisionID: revisionID,
            source: source,
            unresolvedAttemptCount:
                unresolvedRecoveryAttempts
        )
    }

    private func emit(
        _ kind: CodexPlacementRecoveryDiagnosticKind,
        surface: SuggestionSurfaceState,
        request: RecoveryRequest,
        revisionID: UInt64,
        bridgeEnabled: Bool? = nil,
        bridgeAttributeCount: Int? = nil,
        source: String? = nil,
        unresolvedAttemptCount: Int? = nil
    ) {
        CodexSurfaceDiagnostics.recordPlacementRecovery(
            kind: kind,
            surface: surface,
            revisionID: revisionID,
            processIdentifier:
                request.key.processIdentifier,
            missCount: request.missCount,
            attempt: request.attempt,
            forcedBridgeRefresh:
                request.forceBridgeRefresh,
            bridgeEnabled: bridgeEnabled,
            bridgeAttributeCount:
                bridgeAttributeCount,
            source: source,
            unresolvedAttemptCount:
                unresolvedAttemptCount
        )
    }

    private func reset(reason: String) {
        guard currentKey != nil ||
                consecutivePlacementMisses != 0 ||
                recoveryAttempts != 0 ||
                unresolvedRecoveryAttempts != 0 else {
            return
        }
        clearState()
        CodexSurfaceDiagnostics.recordPlacementRecovery(
            kind: .reset,
            resetReason: reason
        )
    }

    private func clearState() {
        currentKey = nil
        consecutivePlacementMisses = 0
        recoveryAttempts = 0
        unresolvedRecoveryAttempts = 0
    }

    private static func processIdentifier(
        of root: AXUIElement?
    ) -> pid_t? {
        guard let root else { return nil }
        var processIdentifier: pid_t = 0
        guard AXUIElementGetPid(
                  root,
                  &processIdentifier
              ) == .success,
              processIdentifier > 0 else {
            return nil
        }
        return processIdentifier
    }
}
