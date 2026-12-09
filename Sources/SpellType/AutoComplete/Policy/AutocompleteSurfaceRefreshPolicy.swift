import CoreGraphics
import SpellTypeSuggestionHandoff

public enum AutocompleteSurfaceRefreshAction: String, Equatable, Sendable {
    case proceed
    case retry
    case holdCurrent
    case surfaceProofUnavailable

    public var diagnosticDescription: String {
        rawValue
    }
}

public enum AutocompleteSurfaceRefreshRetryTiming: String, Equatable, Sendable {
    case normal
    case typingFlow
}

/// Product-wide host-settlement policy.
///
/// Host adapters report surface facts; they do not choose how patient or
/// aggressive autocomplete should be. Runtime may impose a larger
/// host-observation interval when a host has a proven lower bound, but it must
/// never shorten these common budgets.
public struct AutocompleteSurfaceSettlementPolicy: Equatable, Sendable {
    public let minimumRetryDelayNanoseconds: UInt64
    public let viewportFullContextRecoveryQuietPeriodNanoseconds: UInt64
    public let firstSurfaceAcquisitionRetryLimit: Int
    public let textMutationLaggingReadRetryLimit: Int
    public let missingTextMutationReadRecoveryRetryLimit: Int
    public let placementReadinessRetryLimit: Int
    public let geometryStabilityRetryLimit: Int
    public let postResolutionStaleReadRetryLimit: Int

    public init(
        minimumRetryDelayNanoseconds: UInt64 = 35_000_000,
        viewportFullContextRecoveryQuietPeriodNanoseconds: UInt64 =
            180_000_000,
        firstSurfaceAcquisitionRetryLimit: Int = 3,
        textMutationLaggingReadRetryLimit: Int = 12,
        missingTextMutationReadRecoveryRetryLimit: Int = 8,
        placementReadinessRetryLimit: Int = 24,
        geometryStabilityRetryLimit: Int = 4,
        postResolutionStaleReadRetryLimit: Int = 4
    ) {
        self.minimumRetryDelayNanoseconds = minimumRetryDelayNanoseconds
        self.viewportFullContextRecoveryQuietPeriodNanoseconds =
            viewportFullContextRecoveryQuietPeriodNanoseconds
        self.firstSurfaceAcquisitionRetryLimit = max(0, firstSurfaceAcquisitionRetryLimit)
        self.textMutationLaggingReadRetryLimit = max(0, textMutationLaggingReadRetryLimit)
        self.missingTextMutationReadRecoveryRetryLimit = max(
            0,
            missingTextMutationReadRecoveryRetryLimit
        )
        self.placementReadinessRetryLimit = max(0, placementReadinessRetryLimit)
        self.geometryStabilityRetryLimit = max(0, geometryStabilityRetryLimit)
        self.postResolutionStaleReadRetryLimit = max(
            0,
            postResolutionStaleReadRetryLimit
        )
    }

    public static let premium = AutocompleteSurfaceSettlementPolicy()
}

public struct AutocompleteSurfaceRefreshCommand: Equatable, Sendable {
    public let action: AutocompleteSurfaceRefreshAction
    public let retryTiming: AutocompleteSurfaceRefreshRetryTiming

    public init(
        action: AutocompleteSurfaceRefreshAction,
        retryTiming: AutocompleteSurfaceRefreshRetryTiming = .normal
    ) {
        self.action = action
        self.retryTiming = retryTiming
    }

    public var diagnosticDescription: String {
        action.diagnosticDescription
    }
}

public struct AutocompleteSurfaceRefreshDecision: Equatable, Sendable {
    public let command: AutocompleteSurfaceRefreshCommand
    public let sessionUpdate: AutocompleteSessionUpdate?

    public init(
        action: AutocompleteSurfaceRefreshAction,
        retryTiming: AutocompleteSurfaceRefreshRetryTiming = .normal,
        sessionUpdate: AutocompleteSessionUpdate? = nil
    ) {
        self.command = AutocompleteSurfaceRefreshCommand(
            action: action,
            retryTiming: retryTiming
        )
        self.sessionUpdate = sessionUpdate
    }

    public var action: AutocompleteSurfaceRefreshAction {
        command.action
    }

    public var diagnosticDescription: String {
        command.diagnosticDescription
    }
}

struct AutocompleteSurfaceRefreshCoordinator: Equatable, Sendable {
    private enum TextMutationReason: String, Equatable, Sendable {
        case insertion
        case backwardDeletion
        case acceptedTab
    }

    private struct PendingTextMutation: Equatable, Sendable {
        let surfaceID: String
        let reason: TextMutationReason
        let expectedDraftAfterMutation: String?
        var staleDrafts: Set<AutocompleteUTF8Text.Key>
        let partialExpectedDraftsAreStale: Bool
        var remainingLaggingReadRetries: Int
        var remainingMissingReadRecoveryRetries: Int
    }

    /// A live read that reaches the expected draft resolves a mutation, but a
    /// small number of already-issued surface reads can still arrive afterward.
    /// Keep only mutation-scoped, consumable evidence for bounded confirmation
    /// retries. This is deliberately not a general draft history: an exact or
    /// divergent read clears the evidence, while a matching stale read remains
    /// non-authoritative after the bounded active-retry episode.
    private struct ResolvedTextMutationEvidence: Equatable, Sendable {
        let reason: TextMutationReason
        let expectedDraftAfterMutation: String
        let staleDrafts: Set<AutocompleteUTF8Text.Key>
        var remainingConfirmationRetries: Int
    }

    private struct PendingPlacementReadiness: Equatable, Sendable {
        let surfaceID: String
        let draft: String
        var remainingLaggingReadRetries: Int
    }

    private struct PendingGeometry: Equatable, Sendable {
        let surfaceID: String
        let draft: String
        var candidate: SuggestionSurfaceState
        var remainingRetries: Int
    }

    private let textMutationLaggingReadRetryLimit: Int
    private let missingTextMutationReadRecoveryRetryLimit: Int
    private let placementLaggingReadRetryLimit: Int
    private let geometryStabilityRetryLimit: Int
    private let staleDraftHistoryLimitPerSurface: Int
    private let staleDraftHistorySurfaceLimit: Int
    private let postResolutionStaleReadRetryLimit: Int
    private var pendingTextMutation: PendingTextMutation?
    private var resolvedTextMutationEvidenceBySurfaceID: [String: ResolvedTextMutationEvidence]
    private var pendingPlacementReadiness: PendingPlacementReadiness?
    private var pendingGeometry: PendingGeometry?

    init(
        textMutationLaggingReadRetryLimit: Int =
            AutocompleteSurfaceSettlementPolicy.premium.textMutationLaggingReadRetryLimit,
        missingTextMutationReadRecoveryRetryLimit: Int =
            AutocompleteSurfaceSettlementPolicy.premium
                .missingTextMutationReadRecoveryRetryLimit,
        placementLaggingReadRetryLimit: Int =
            AutocompleteSurfaceSettlementPolicy.premium.placementReadinessRetryLimit,
        geometryStabilityRetryLimit: Int =
            AutocompleteSurfaceSettlementPolicy.premium.geometryStabilityRetryLimit,
        staleDraftHistoryLimitPerSurface: Int = 12,
        staleDraftHistorySurfaceLimit: Int = 3,
        postResolutionStaleReadRetryLimit: Int =
            AutocompleteSurfaceSettlementPolicy.premium
                .postResolutionStaleReadRetryLimit
    ) {
        self.textMutationLaggingReadRetryLimit = max(0, textMutationLaggingReadRetryLimit)
        self.missingTextMutationReadRecoveryRetryLimit = max(0, missingTextMutationReadRecoveryRetryLimit)
        self.placementLaggingReadRetryLimit = max(0, placementLaggingReadRetryLimit)
        self.geometryStabilityRetryLimit = max(0, geometryStabilityRetryLimit)
        self.staleDraftHistoryLimitPerSurface = max(1, staleDraftHistoryLimitPerSurface)
        self.staleDraftHistorySurfaceLimit = max(1, staleDraftHistorySurfaceLimit)
        self.postResolutionStaleReadRetryLimit = max(0, postResolutionStaleReadRetryLimit)
        self.pendingTextMutation = nil
        self.resolvedTextMutationEvidenceBySurfaceID = [:]
        self.pendingPlacementReadiness = nil
        self.pendingGeometry = nil
    }

    var hasPendingTextMutation: Bool {
        pendingTextMutation != nil
    }

    mutating func isLaggingTextMutationRead(
        surfaceID: String,
        surfaceDraft: String,
        expectedDraft: String
    ) -> Bool {
        guard !Self.isBoundaryWhitespaceCollapsedRead(
            surfaceDraft: surfaceDraft,
            expectedDraft: expectedDraft
        ) else {
            if pendingTextMutation?.surfaceID == surfaceID,
               AutocompleteUTF8Text.equals(
                   pendingTextMutation?
                       .expectedDraftAfterMutation,
                   expectedDraft
               ) {
                pendingTextMutation = nil
            }
            resolvedTextMutationEvidenceBySurfaceID[surfaceID] = nil
            return false
        }
        guard let pending = pendingTextMutation,
              pending.surfaceID == surfaceID,
              AutocompleteUTF8Text.equals(
                  pending.expectedDraftAfterMutation,
                  expectedDraft
              ) else {
            return false
        }
        guard !AutocompleteUTF8Text.equals(
            surfaceDraft,
            expectedDraft
        ) else {
            pendingTextMutation = nil
            resolvedTextMutationEvidenceBySurfaceID[surfaceID] = nil
            return false
        }
        return AutocompleteUTF8Text.hasPrefix(
            surfaceDraft,
            in: expectedDraft
        ) &&
            (pending.staleDrafts.contains(
                AutocompleteUTF8Text.Key(surfaceDraft)
            ) ||
                isPartialExpectedDraft(surfaceDraft, pending: pending))
    }

    mutating func clear() {
        pendingTextMutation = nil
        resolvedTextMutationEvidenceBySurfaceID.removeAll()
        clearReadinessStabilization()
    }

    mutating func clearReadinessStabilization() {
        pendingPlacementReadiness = nil
        pendingGeometry = nil
    }

    mutating func rememberTextMutation(
        insertedText: String?,
        deletedCount: Int,
        surface: SuggestionSurfaceState?
    ) {
        guard let surface else {
            pendingTextMutation = nil
            resolvedTextMutationEvidenceBySurfaceID.removeAll()
            return
        }
        guard let reason = textMutationReason(
            insertedText: insertedText,
            deletedCount: deletedCount
        ) else {
            // Navigation, replacement, and unknown edits are live surface
            // changes, not evidence of a lagging surface read.
            pendingTextMutation = nil
            resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
            return
        }
        let previousPending = pendingTextMutation?.surfaceID == surface.surfaceID
            ? pendingTextMutation
            : nil
        let draftBeforeMutation = previousPending?.expectedDraftAfterMutation ?? surface.draft
        let predictionBase: String?
        if let expectedDraft = previousPending?.expectedDraftAfterMutation {
            predictionBase = expectedDraft
        } else if previousPending != nil {
            predictionBase = nil
        } else {
            predictionBase = surface.draft
        }
        var staleDrafts = previousPending?.staleDrafts ?? []
        if reason == .insertion,
           let resolvedEvidence = resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID],
           AutocompleteUTF8Text.equals(
               resolvedEvidence.expectedDraftAfterMutation,
               surface.draft
           ) {
            staleDrafts.formUnion(resolvedEvidence.staleDrafts)
        }
        if let projectionBaseDraft = surface.projectionBaseDraft {
            staleDrafts.insert(AutocompleteUTF8Text.Key(projectionBaseDraft))
        }
        staleDrafts.insert(AutocompleteUTF8Text.Key(surface.draft))
        staleDrafts.insert(AutocompleteUTF8Text.Key(draftBeforeMutation))
        let expectedDraftAfterMutation = predictionBase.flatMap {
            predictedDraft(
                insertedText: insertedText,
                deletedCount: deletedCount,
                from: $0
            )
        }
        resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
        self.pendingTextMutation = PendingTextMutation(
            surfaceID: surface.surfaceID,
            reason: reason,
            expectedDraftAfterMutation: expectedDraftAfterMutation,
            staleDrafts: boundedStaleDrafts(
                staleDrafts,
                reason: reason,
                expectedDraft: expectedDraftAfterMutation,
                prioritizing: [draftBeforeMutation, surface.draft]
            ),
            partialExpectedDraftsAreStale: insertedText?.isEmpty == false,
            remainingLaggingReadRetries: textMutationLaggingReadRetryLimit,
            remainingMissingReadRecoveryRetries: missingTextMutationReadRecoveryRetryLimit
        )
    }

    mutating func rememberAcceptedTab(
        before previousSurface: SuggestionSurfaceState,
        after acceptedSurface: SuggestionSurfaceState
    ) {
        var staleDrafts = Set<AutocompleteUTF8Text.Key>()
        if pendingTextMutation?.surfaceID == acceptedSurface.surfaceID {
            staleDrafts.formUnion(pendingTextMutation?.staleDrafts ?? [])
        }
        if let resolvedEvidence = resolvedTextMutationEvidenceBySurfaceID[acceptedSurface.surfaceID],
           AutocompleteUTF8Text.equals(
               resolvedEvidence.expectedDraftAfterMutation,
               previousSurface.draft
           ) {
            staleDrafts.formUnion(resolvedEvidence.staleDrafts)
        }
        staleDrafts.insert(
            AutocompleteUTF8Text.Key(previousSurface.draft)
        )
        if let projectionBaseDraft = previousSurface.projectionBaseDraft {
            staleDrafts.insert(
                AutocompleteUTF8Text.Key(projectionBaseDraft)
            )
        }
        if pendingTextMutation?.surfaceID == acceptedSurface.surfaceID,
           let expectedDraft = pendingTextMutation?.expectedDraftAfterMutation {
            staleDrafts.insert(AutocompleteUTF8Text.Key(expectedDraft))
        }
        resolvedTextMutationEvidenceBySurfaceID[acceptedSurface.surfaceID] = nil
        pendingTextMutation = PendingTextMutation(
            surfaceID: acceptedSurface.surfaceID,
            reason: .acceptedTab,
            expectedDraftAfterMutation: acceptedSurface.draft,
            staleDrafts: boundedStaleDrafts(
                staleDrafts,
                reason: .acceptedTab,
                expectedDraft: acceptedSurface.draft,
                prioritizing: [previousSurface.draft]
            ),
            partialExpectedDraftsAreStale: true,
            remainingLaggingReadRetries: textMutationLaggingReadRetryLimit,
            remainingMissingReadRecoveryRetries: missingTextMutationReadRecoveryRetryLimit
        )
    }

    mutating func textMutationReadDecision(
        for surface: SuggestionSurfaceState,
        expectedDraft: String?
    ) -> AutocompleteSurfaceRefreshCommand {
        guard var pending = pendingTextMutation else {
            return resolvedTextMutationReadDecision(
                for: surface,
                expectedDraft: expectedDraft
            )
        }
        guard pending.surfaceID == surface.surfaceID else {
            pendingTextMutation = nil
            resolvedTextMutationEvidenceBySurfaceID[pending.surfaceID] = nil
            return resolvedTextMutationReadDecision(
                for: surface,
                expectedDraft: expectedDraft
            )
        }
        if let expectedDraft = pending.expectedDraftAfterMutation {
            guard !AutocompleteUTF8Text.equals(
                surface.draft,
                expectedDraft
            ) else {
                rememberResolvedTextMutation(pending)
                pendingTextMutation = nil
                return AutocompleteSurfaceRefreshCommand(action: .proceed)
            }
            guard !Self.isBoundaryWhitespaceCollapsedRead(
                surfaceDraft: surface.draft,
                expectedDraft: expectedDraft
            ) else {
                pendingTextMutation = nil
                resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
                return AutocompleteSurfaceRefreshCommand(action: .proceed)
            }
            guard isPendingMutationStaleDraft(
                surface.draft,
                pending: pending
            ) else {
                pendingTextMutation = nil
                resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
                return AutocompleteSurfaceRefreshCommand(action: .proceed)
            }
        } else {
            pendingTextMutation = nil
            resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }

        guard pending.remainingLaggingReadRetries > 0 else {
            pendingTextMutation = nil
            resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
            // A read already proven to be behind the locally projected draft
            // never becomes authoritative merely because retries elapsed.
            // Escalate for fresh proof instead of rewinding the session to
            // stale host text.
            return AutocompleteSurfaceRefreshCommand(
                action: .surfaceProofUnavailable
            )
        }

        pending.remainingLaggingReadRetries -= 1
        pendingTextMutation = pending
        return AutocompleteSurfaceRefreshCommand(action: .retry)
    }

    mutating func missingTextMutationReadDecision(
        missingSurfaceID: String?
    ) -> AutocompleteSurfaceRefreshCommand {
        guard var pending = pendingTextMutation else {
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }
        guard pending.surfaceID == missingSurfaceID else {
            clear()
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }

        if pending.remainingLaggingReadRetries > 0 {
            pending.remainingLaggingReadRetries -= 1
            pendingTextMutation = pending
            return AutocompleteSurfaceRefreshCommand(
                action: .retry,
                retryTiming: .normal
            )
        }

        guard pending.remainingMissingReadRecoveryRetries > 0 else {
            pendingTextMutation = nil
            resolvedTextMutationEvidenceBySurfaceID[pending.surfaceID] = nil
            return AutocompleteSurfaceRefreshCommand(action: .surfaceProofUnavailable)
        }

        pending.remainingMissingReadRecoveryRetries -= 1
        pendingTextMutation = pending
        return AutocompleteSurfaceRefreshCommand(
            action: .retry,
            retryTiming: .normal
        )
    }

    mutating func placementReadinessDecision(
        for surface: SuggestionSurfaceState
    ) -> AutocompleteSurfaceRefreshAction {
        switch surface.placementReadiness {
        case .ready, .definitiveUnavailable:
            pendingPlacementReadiness = nil
            return .proceed
        case .retryableUnavailable:
            break
        }
        guard surface.canInject,
              !surface.draft.isEmpty else {
            pendingPlacementReadiness = nil
            return .proceed
        }

        if pendingPlacementReadiness?.surfaceID != surface.surfaceID ||
            !AutocompleteUTF8Text.equals(
                pendingPlacementReadiness?.draft,
                surface.draft
            ) {
            pendingPlacementReadiness = PendingPlacementReadiness(
                surfaceID: surface.surfaceID,
                draft: surface.draft,
                remainingLaggingReadRetries: placementLaggingReadRetryLimit
            )
        }

        guard var pending = pendingPlacementReadiness,
              pending.remainingLaggingReadRetries > 0 else {
            pendingPlacementReadiness = nil
            // Retryable-unavailable placement is not proof that rendering is
            // safe. Keep the candidate hidden and let the next host update
            // begin a fresh bounded settlement episode.
            return .holdCurrent
        }

        pending.remainingLaggingReadRetries -= 1
        pendingPlacementReadiness = pending
        return .retry
    }

    mutating func geometryStabilityDecision(
        previous: SuggestionSurfaceState?,
        current: SuggestionSurfaceState
    ) -> AutocompleteSurfaceRefreshAction {
        guard current.proofKind == .live,
              current.canInject,
              current.placement != nil else {
            pendingGeometry = nil
            return .proceed
        }

        if var pending = pendingGeometry {
            guard pending.surfaceID == current.surfaceID,
                  AutocompleteUTF8Text.equals(
                      pending.draft,
                      current.draft
                  ) else {
                pendingGeometry = nil
                return geometryStabilityDecision(previous: previous, current: current)
            }

            if geometryIsStable(between: pending.candidate, and: current) {
                pendingGeometry = nil
                return .proceed
            }

            guard pending.remainingRetries > 0 else {
                pendingGeometry = nil
                // Geometry churn cannot invalidate a semantically current
                // candidate. Hold it hidden until a later surface fact can
                // prove a stable placement.
                return .holdCurrent
            }

            pending.remainingRetries -= 1
            pending.candidate = current
            pendingGeometry = pending
            return .retry
        }

        guard let previous,
              needsGeometryConfirmation(previous: previous, current: current),
              geometryStabilityRetryLimit > 0 else {
            return .proceed
        }

        pendingGeometry = PendingGeometry(
            surfaceID: current.surfaceID,
            draft: current.draft,
            candidate: current,
            remainingRetries: geometryStabilityRetryLimit - 1
        )
        return .retry
    }

    private func isPartialExpectedDraft(
        _ draft: String,
        pending: PendingTextMutation
    ) -> Bool {
        guard pending.partialExpectedDraftsAreStale,
              let expectedDraft = pending.expectedDraftAfterMutation,
              AutocompleteUTF8Text.hasPrefix(
                  draft,
                  in: expectedDraft
              ) else {
            return false
        }
        return pending.staleDrafts.contains { staleDraft in
            !AutocompleteUTF8Text.equals(draft, staleDraft.text) &&
                AutocompleteUTF8Text.hasPrefix(
                    staleDraft.text,
                    in: draft
                ) &&
                draft.utf8.count > staleDraft.utf8Count
        }
    }

    private func isPendingMutationStaleDraft(
        _ surfaceDraft: String,
        pending: PendingTextMutation
    ) -> Bool {
        guard let expectedDraft = pending.expectedDraftAfterMutation else {
            return false
        }
        guard isDirectionalStaleDraft(
            surfaceDraft,
            reason: pending.reason,
            expectedDraft: expectedDraft
        ) else {
            return false
        }
        switch pending.reason {
        case .insertion, .acceptedTab:
            return pending.staleDrafts.contains(
                AutocompleteUTF8Text.Key(surfaceDraft)
            ) ||
                isPartialExpectedDraft(surfaceDraft, pending: pending)

        case .backwardDeletion:
            return pending.staleDrafts.contains(
                AutocompleteUTF8Text.Key(surfaceDraft)
            )
        }
    }

    private mutating func resolvedTextMutationReadDecision(
        for surface: SuggestionSurfaceState,
        expectedDraft: String?
    ) -> AutocompleteSurfaceRefreshCommand {
        guard var evidence = resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] else {
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }
        guard let expectedDraft,
              AutocompleteUTF8Text.equals(
                  evidence.expectedDraftAfterMutation,
                  expectedDraft
              ) else {
            resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }
        guard !AutocompleteUTF8Text.equals(
            surface.draft,
            expectedDraft
        ) else {
            // A subsequent exact read confirms the resolved state. Older draft
            // evidence must not remain live after that confirmation.
            resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }
        guard !Self.isBoundaryWhitespaceCollapsedRead(
            surfaceDraft: surface.draft,
            expectedDraft: expectedDraft
        ) else {
            resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }
        guard isResolvedMutationStaleDraft(
            surface.draft,
            evidence: evidence
        ) else {
            // A divergent read is authoritative and closes the mutation scope.
            resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = nil
            return AutocompleteSurfaceRefreshCommand(action: .proceed)
        }
        guard evidence.remainingConfirmationRetries > 0 else {
            // This draft was already superseded by an exact expected-draft
            // read. It remains stale regardless of retry count. Preserve the
            // proven session until a fresh exact or genuinely divergent read
            // arrives.
            return AutocompleteSurfaceRefreshCommand(action: .holdCurrent)
        }

        evidence.remainingConfirmationRetries -= 1
        resolvedTextMutationEvidenceBySurfaceID[surface.surfaceID] = evidence
        return AutocompleteSurfaceRefreshCommand(
            action: .retry,
            retryTiming: .normal
        )
    }

    private func isResolvedMutationStaleDraft(
        _ surfaceDraft: String,
        evidence: ResolvedTextMutationEvidence
    ) -> Bool {
        evidence.staleDrafts.contains(
            AutocompleteUTF8Text.Key(surfaceDraft)
        ) &&
            isDirectionalStaleDraft(
                surfaceDraft,
                reason: evidence.reason,
                expectedDraft: evidence.expectedDraftAfterMutation
            )
    }

    private mutating func rememberResolvedTextMutation(
        _ pending: PendingTextMutation
    ) {
        guard postResolutionStaleReadRetryLimit > 0,
              let expectedDraft = pending.expectedDraftAfterMutation,
              !pending.staleDrafts.isEmpty else {
            resolvedTextMutationEvidenceBySurfaceID[pending.surfaceID] = nil
            return
        }
        resolvedTextMutationEvidenceBySurfaceID[pending.surfaceID] =
            ResolvedTextMutationEvidence(
                reason: pending.reason,
                expectedDraftAfterMutation: expectedDraft,
                staleDrafts: pending.staleDrafts,
                remainingConfirmationRetries: postResolutionStaleReadRetryLimit
            )
        if resolvedTextMutationEvidenceBySurfaceID.count > staleDraftHistorySurfaceLimit {
            for staleSurfaceID in resolvedTextMutationEvidenceBySurfaceID.keys.sorted()
                where staleSurfaceID != pending.surfaceID {
                resolvedTextMutationEvidenceBySurfaceID[staleSurfaceID] = nil
                if resolvedTextMutationEvidenceBySurfaceID.count <= staleDraftHistorySurfaceLimit {
                    break
                }
            }
        }
    }

    private func boundedStaleDrafts(
        _ drafts: Set<AutocompleteUTF8Text.Key>,
        reason: TextMutationReason,
        expectedDraft: String?,
        prioritizing prioritizedDrafts: [String]
    ) -> Set<AutocompleteUTF8Text.Key> {
        guard drafts.count > staleDraftHistoryLimitPerSurface else { return drafts }
        let sortedDrafts = drafts.sorted {
            let leftIsDirectional = isDirectionalStaleDraft(
                $0.text,
                reason: reason,
                expectedDraft: expectedDraft
            )
            let rightIsDirectional = isDirectionalStaleDraft(
                $1.text,
                reason: reason,
                expectedDraft: expectedDraft
            )
            if leftIsDirectional != rightIsDirectional {
                return leftIsDirectional
            }
            if leftIsDirectional, $0.utf8Count != $1.utf8Count {
                switch reason {
                case .insertion, .acceptedTab:
                    return $0.utf8Count > $1.utf8Count
                case .backwardDeletion:
                    return $0.utf8Count < $1.utf8Count
                }
            }
            if $0.text.isEmpty != $1.text.isEmpty {
                return $0.text.isEmpty
            }
            if $0.utf8Count == $1.utf8Count {
                return $0.utf8LexicographicallyPrecedes($1)
            }
            return $0.utf8Count > $1.utf8Count
        }
        var retainedDrafts: [AutocompleteUTF8Text.Key] = []
        retainedDrafts.reserveCapacity(staleDraftHistoryLimitPerSurface)
        for draftText in prioritizedDrafts {
            let draft = AutocompleteUTF8Text.Key(draftText)
            guard drafts.contains(draft),
                  !retainedDrafts.contains(draft) else {
                continue
            }
            retainedDrafts.append(draft)
            if retainedDrafts.count == staleDraftHistoryLimitPerSurface {
                return Set(retainedDrafts)
            }
        }
        for draft in sortedDrafts where !retainedDrafts.contains(draft) {
            retainedDrafts.append(draft)
            if retainedDrafts.count == staleDraftHistoryLimitPerSurface {
                break
            }
        }
        return Set(retainedDrafts)
    }

    private func isDirectionalStaleDraft(
        _ draft: String,
        reason: TextMutationReason,
        expectedDraft: String?
    ) -> Bool {
        guard let expectedDraft else {
            return false
        }
        switch reason {
        case .insertion, .acceptedTab:
            return AutocompleteUTF8Text.hasPrefix(
                draft,
                in: expectedDraft
            ) && draft.utf8.count < expectedDraft.utf8.count
        case .backwardDeletion:
            return AutocompleteUTF8Text.hasPrefix(
                expectedDraft,
                in: draft
            ) && draft.utf8.count > expectedDraft.utf8.count
        }
    }

    private func textMutationReason(
        insertedText: String?,
        deletedCount: Int
    ) -> TextMutationReason? {
        if insertedText?.isEmpty == false {
            guard deletedCount == 0 else {
                return nil
            }
            return .insertion
        }
        if deletedCount > 0 {
            return .backwardDeletion
        }
        return nil
    }

    private static func isBoundaryWhitespaceCollapsedRead(
        surfaceDraft: String,
        expectedDraft: String
    ) -> Bool {
        guard let missingSuffix =
                AutocompleteUTF8Text.droppingPrefix(
                    surfaceDraft,
                    from: expectedDraft
                ),
              !missingSuffix.isEmpty else {
            return false
        }
        return AutocompleteBoundaryWhitespace.isInlineBoundaryWhitespaceOnly(missingSuffix)
    }

    private func predictedDraft(
        insertedText: String?,
        deletedCount: Int,
        from draft: String
    ) -> String? {
        if let insertedText, !insertedText.isEmpty {
            return draft + insertedText
        }
        guard deletedCount > 0 else {
            return nil
        }
        return String(draft.dropLast(min(deletedCount, draft.count)))
    }

    private func needsGeometryConfirmation(
        previous: SuggestionSurfaceState,
        current: SuggestionSurfaceState
    ) -> Bool {
        guard previous.surfaceID == current.surfaceID,
              let previousPlacement = previous.placement,
              let currentPlacement = current.placement,
              previousPlacement != currentPlacement else {
            return false
        }

        let tolerance = significantGeometryTolerance(
            previous: previousPlacement,
            current: currentPlacement
        )
        let verticalReflow =
            abs(previousPlacement.composeFrame.minX - currentPlacement.composeFrame.minX) > tolerance ||
            abs(previousPlacement.composeFrame.maxX - currentPlacement.composeFrame.maxX) > tolerance ||
            abs(previousPlacement.composeFrame.width - currentPlacement.composeFrame.width) > tolerance ||
            abs(previousPlacement.composeFrame.minY - currentPlacement.composeFrame.minY) > tolerance ||
            abs(previousPlacement.composeFrame.maxY - currentPlacement.composeFrame.maxY) > tolerance ||
            abs(previousPlacement.composeFrame.height - currentPlacement.composeFrame.height) > tolerance ||
            abs(previousPlacement.caretRect.minY - currentPlacement.caretRect.minY) > tolerance

        let lineReset =
            currentPlacement.caretRect.minX + tolerance < previousPlacement.caretRect.minX &&
            currentPlacement.remainingInlineWidth > previousPlacement.remainingInlineWidth + tolerance

        return verticalReflow || lineReset
    }

    private func geometryIsStable(
        between previous: SuggestionSurfaceState,
        and current: SuggestionSurfaceState
    ) -> Bool {
        guard let previousPlacement = previous.placement,
              let currentPlacement = current.placement else {
            return false
        }
        let tolerance = stableGeometryTolerance(
            previous: previousPlacement,
            current: currentPlacement
        )
        return abs(previousPlacement.composeFrame.minX - currentPlacement.composeFrame.minX) <= tolerance &&
            abs(previousPlacement.composeFrame.maxX - currentPlacement.composeFrame.maxX) <= tolerance &&
            abs(previousPlacement.composeFrame.width - currentPlacement.composeFrame.width) <= tolerance &&
            abs(previousPlacement.composeFrame.minY - currentPlacement.composeFrame.minY) <= tolerance &&
            abs(previousPlacement.composeFrame.maxY - currentPlacement.composeFrame.maxY) <= tolerance &&
            abs(previousPlacement.composeFrame.height - currentPlacement.composeFrame.height) <= tolerance &&
            abs(previousPlacement.caretRect.minX - currentPlacement.caretRect.minX) <= tolerance &&
            abs(previousPlacement.caretRect.minY - currentPlacement.caretRect.minY) <= tolerance &&
            abs(previousPlacement.remainingInlineWidth - currentPlacement.remainingInlineWidth) <= tolerance
    }

    private func significantGeometryTolerance(
        previous: SuggestionPlacement,
        current: SuggestionPlacement
    ) -> CGFloat {
        max(3, lineHeight(for: previous, current) * 0.5)
    }

    private func stableGeometryTolerance(
        previous: SuggestionPlacement,
        current: SuggestionPlacement
    ) -> CGFloat {
        max(1, lineHeight(for: previous, current) * 0.15)
    }

    private func lineHeight(
        for previous: SuggestionPlacement,
        _ current: SuggestionPlacement
    ) -> CGFloat {
        let lineCandidates = [
            previous.lineHeight,
            current.lineHeight,
            previous.fontSize,
            current.fontSize,
        ]
        .compactMap { $0 }
        .filter { $0 > 0 }
        if let lineHeight = lineCandidates.min() {
            return lineHeight
        }

        let caretCandidates = [
            previous.caretRect.height,
            current.caretRect.height,
        ]
        .filter { $0 > 0 }
        return caretCandidates.min() ?? 18
    }
}
