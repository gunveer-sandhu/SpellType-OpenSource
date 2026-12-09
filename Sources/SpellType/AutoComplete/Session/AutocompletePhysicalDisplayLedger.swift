import SpellTypeSuggestionHandoff

/// Stable, content-free identity for one autocomplete candidate opportunity.
///
/// Runtime-triggered work preserves the exact physical-input identity supplied
/// by Application. Reducer-only and speculative sessions use their own
/// monotonic identity space instead.
public enum AutocompleteOpportunityID: Hashable, Sendable {
    case physical(SuggestionOpportunity.ID)
    case sessionGenerated(UInt64)

    var diagnosticDescription: String {
        switch self {
        case .physical(let opportunityID):
            return "physical:\(opportunityID.diagnosticDescription)"
        case .sessionGenerated(let value):
            return "session:\(value)"
        }
    }
}

/// Monotonic identity for one requested physical display mutation.
public struct AutocompleteDisplayOperationID: Hashable, Sendable {
    public let rawValue: UInt64

    init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

public enum AutocompletePhysicalDisplayResolutionKind:
    String,
    Equatable,
    Sendable {
    case showCommitted
    case showRejected
    case showDeferred
    case clearCommitted
    case clearRejected
    case clearDeferred
}

/// Content-free settlement record for a physical display operation.
public struct AutocompletePhysicalDisplayResolution: Equatable, Sendable {
    public let operationID: AutocompleteDisplayOperationID
    public let opportunityID: AutocompleteOpportunityID?
    public let displayID: UInt64?
    public let kind: AutocompletePhysicalDisplayResolutionKind
}

/// Read-only physical truth exposed by the reducer-owned display ledger.
public struct AutocompletePhysicalDisplayLedgerSnapshot: Equatable, Sendable {
    public let committedDisplayPlan: SuggestionDisplayPlan?
    public let committedSurfaceProof: SuggestionSurfaceState?
    public let committedOpportunityID: AutocompleteOpportunityID?
    public let pendingOperationCount: Int
    public let recentResolutions: [AutocompletePhysicalDisplayResolution]
}

public enum AutocompletePhysicalDisplayEvent: Sendable {
    case showCommitted(
        operationID: AutocompleteDisplayOperationID,
        displayPlan: SuggestionDisplayPlan,
        renderedSurfaceProof: SuggestionSurfaceState
    )
    case showRejected(
        operationID: AutocompleteDisplayOperationID,
        displayID: UInt64
    )
    case showDeferred(
        operationID: AutocompleteDisplayOperationID,
        displayID: UInt64
    )
    case clearCommitted(operationID: AutocompleteDisplayOperationID)
    case clearRejected(operationID: AutocompleteDisplayOperationID)
    case clearDeferred(operationID: AutocompleteDisplayOperationID)
}

struct AutocompletePhysicalDisplayLedger: Sendable {
    private enum PendingOperation: Sendable {
        case show(
            opportunityID: AutocompleteOpportunityID,
            displayPlan: SuggestionDisplayPlan,
            requestedSurfaceProof: SuggestionSurfaceState
        )
        case clear(
            opportunityID: AutocompleteOpportunityID?,
            displayID: UInt64?,
            surfaceID: String?
        )
    }

    private struct CommittedDisplay: Sendable {
        let opportunityID: AutocompleteOpportunityID
        let displayPlan: SuggestionDisplayPlan
        let surfaceProof: SuggestionSurfaceState
    }

    private static let resolutionLimit = 16

    private var pendingOperations: [
        AutocompleteDisplayOperationID: PendingOperation
    ] = [:]
    private var committedDisplay: CommittedDisplay?
    private var recentResolutions: [AutocompletePhysicalDisplayResolution] = []

    var snapshot: AutocompletePhysicalDisplayLedgerSnapshot {
        AutocompletePhysicalDisplayLedgerSnapshot(
            committedDisplayPlan: committedDisplay?.displayPlan,
            committedSurfaceProof: committedDisplay?.surfaceProof,
            committedOpportunityID: committedDisplay?.opportunityID,
            pendingOperationCount: pendingOperations.count,
            recentResolutions: recentResolutions
        )
    }

    mutating func bootstrapCommittedDisplay(
        opportunityID: AutocompleteOpportunityID,
        displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState
    ) {
        committedDisplay = CommittedDisplay(
            opportunityID: opportunityID,
            displayPlan: displayPlan,
            surfaceProof: surfaceProof
        )
    }

    mutating func beginShow(
        operationID: AutocompleteDisplayOperationID,
        opportunityID: AutocompleteOpportunityID,
        displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState
    ) {
        pendingOperations[operationID] = .show(
            opportunityID: opportunityID,
            displayPlan: displayPlan,
            requestedSurfaceProof: surfaceProof
        )
    }

    mutating func beginClear(
        operationID: AutocompleteDisplayOperationID,
        surfaceID: String?
    ) {
        let targetedDisplay: CommittedDisplay?
        if surfaceID == nil || committedDisplay?.displayPlan.surfaceID == surfaceID {
            targetedDisplay = committedDisplay
        } else {
            targetedDisplay = nil
        }
        pendingOperations[operationID] = .clear(
            opportunityID: targetedDisplay?.opportunityID,
            displayID: targetedDisplay?.displayPlan.displayID,
            surfaceID: surfaceID
        )
    }

    mutating func receive(_ event: AutocompletePhysicalDisplayEvent) {
        switch event {
        case .showCommitted(
            let operationID,
            let displayPlan,
            let renderedSurfaceProof
        ):
            guard case .show(
                let opportunityID,
                let expectedDisplayPlan,
                _
            )? = pendingOperations.removeValue(forKey: operationID),
                  expectedDisplayPlan == displayPlan else {
                return
            }
            committedDisplay = CommittedDisplay(
                opportunityID: opportunityID,
                displayPlan: displayPlan,
                surfaceProof: renderedSurfaceProof
            )
            appendResolution(
                operationID: operationID,
                opportunityID: opportunityID,
                displayID: displayPlan.displayID,
                kind: .showCommitted
            )

        case .showRejected(let operationID, let displayID):
            guard case .show(
                let opportunityID,
                let displayPlan,
                _
            )? = pendingOperations.removeValue(forKey: operationID),
                  displayPlan.displayID == displayID else {
                return
            }
            committedDisplay = nil
            appendResolution(
                operationID: operationID,
                opportunityID: opportunityID,
                displayID: displayID,
                kind: .showRejected
            )

        case .showDeferred(let operationID, let displayID):
            guard case .show(
                let opportunityID,
                let displayPlan,
                _
            )? = pendingOperations.removeValue(forKey: operationID),
                  displayPlan.displayID == displayID else {
                return
            }
            appendResolution(
                operationID: operationID,
                opportunityID: opportunityID,
                displayID: displayID,
                kind: .showDeferred
            )

        case .clearCommitted(let operationID):
            guard case .clear(
                let opportunityID,
                let displayID,
                let surfaceID
            )? = pendingOperations.removeValue(forKey: operationID) else {
                return
            }
            if surfaceID == nil ||
                committedDisplay?.displayPlan.surfaceID == surfaceID {
                committedDisplay = nil
            }
            appendResolution(
                operationID: operationID,
                opportunityID: opportunityID,
                displayID: displayID,
                kind: .clearCommitted
            )

        case .clearRejected(let operationID):
            guard case .clear(
                let opportunityID,
                let displayID,
                _
            )? = pendingOperations.removeValue(forKey: operationID) else {
                return
            }
            appendResolution(
                operationID: operationID,
                opportunityID: opportunityID,
                displayID: displayID,
                kind: .clearRejected
            )

        case .clearDeferred(let operationID):
            guard case .clear(
                let opportunityID,
                let displayID,
                _
            )? = pendingOperations.removeValue(forKey: operationID) else {
                return
            }
            appendResolution(
                operationID: operationID,
                opportunityID: opportunityID,
                displayID: displayID,
                kind: .clearDeferred
            )
        }
    }

    private mutating func appendResolution(
        operationID: AutocompleteDisplayOperationID,
        opportunityID: AutocompleteOpportunityID?,
        displayID: UInt64?,
        kind: AutocompletePhysicalDisplayResolutionKind
    ) {
        recentResolutions.append(AutocompletePhysicalDisplayResolution(
            operationID: operationID,
            opportunityID: opportunityID,
            displayID: displayID,
            kind: kind
        ))
        if recentResolutions.count > Self.resolutionLimit {
            recentResolutions.removeFirst(
                recentResolutions.count - Self.resolutionLimit
            )
        }
    }
}
