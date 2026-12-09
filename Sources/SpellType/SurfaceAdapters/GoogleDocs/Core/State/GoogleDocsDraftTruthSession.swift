import Darwin
import Foundation
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public enum GoogleDocsDraftMutation: Equatable, Sendable {
    case insert(String)
    case deleteBackward
    case invalidate

    public static func == (
        lhs: GoogleDocsDraftMutation,
        rhs: GoogleDocsDraftMutation
    ) -> Bool {
        switch (lhs, rhs) {
        case (.insert(let lhsText), .insert(let rhsText)):
            return SuggestionTextBytes.equals(lhsText, rhsText)
        case (.deleteBackward, .deleteBackward),
             (.invalidate, .invalidate):
            return true
        case (.insert, _), (.deleteBackward, _), (.invalidate, _):
            return false
        }
    }
}

public struct GoogleDocsDraftTruthScope: Hashable, Sendable {
    public let opaqueID: String
    public let expectedDocumentID: String
    public let expectedDocumentTabID: String
    public let browserKind: GoogleDocsBrowserKind
    public let processIdentifier: pid_t

    public init(
        opaqueID: String,
        expectedDocumentID: String,
        expectedDocumentTabID: String,
        browserKind: GoogleDocsBrowserKind,
        processIdentifier: pid_t
    ) {
        self.opaqueID = opaqueID
        self.expectedDocumentID = expectedDocumentID
        self.expectedDocumentTabID = expectedDocumentTabID
        self.browserKind = browserKind
        self.processIdentifier = processIdentifier
    }
}

/// Describes the next safe read for the current document mutation journal.
/// Runtime owns the bounded delay; the surface session owns the exact journal
/// fence that delay is allowed to authorize.
public enum GoogleDocsDraftReadRequirement: Equatable, Sendable {
    case immediate
    case authoritativeAfterHostSettlement(mutationFence: UInt64)
}

/// Identifies the exact route-scoped draft truth that must be recovered after
/// an injected segment could not be proven in the host.
public struct GoogleDocsDraftTruthRecoveryFence: Equatable, Sendable {
    public let processIdentifier: pid_t
    public let truthScopeID: String
    public let surfaceID: String
    public let readRequirement: GoogleDocsDraftReadRequirement

    public init(
        processIdentifier: pid_t,
        truthScopeID: String,
        surfaceID: String,
        readRequirement: GoogleDocsDraftReadRequirement
    ) {
        self.processIdentifier = processIdentifier
        self.truthScopeID = truthScopeID
        self.surfaceID = surfaceID
        self.readRequirement = readRequirement
    }
}

/// Explicitly reports whether an unproven injected segment belonged to the
/// live journal, and whether removing it preserved a representable suffix.
public enum GoogleDocsInjectedTextRollbackOutcome: Equatable, Sendable {
    case ignored
    case removed(GoogleDocsDraftTruthRecoveryFence)
    case invalidated(GoogleDocsDraftTruthRecoveryFence)
}

private enum GoogleDocsInjectedTextProofState: Equatable {
    case posted
    case hostConsumed
}

/// Owns a browser-neutral Google Docs route-scoped mutation journal and reconciles it with
/// authoritative AX text. Every publication is fenced against raw text input
/// captured while the MainActor may be blocked in a host read.
@MainActor
public final class GoogleDocsDraftTruthSession {
    private struct PendingMutation: Equatable {
        let id: UInt64
        let mutation: GoogleDocsDraftMutation
        let injectedSegmentID: UInt64?
        var injectedTextProofState: GoogleDocsInjectedTextProofState?
        let hostTextMutationGeneration: UInt64?
    }

    private let browserKind: GoogleDocsBrowserKind
    private var scope: GoogleDocsDraftTruthScope?
    private var surfaceID: String?
    private var authoritativeDraft: String?
    private var selectionProjectionAnchor: GoogleDocsSelectionProjectionAnchor?
    private var journaledHostTextMutationGeneration: UInt64?
    private var baselineCaptureGenerationFence: UInt64?
    private var baselineRuntimeResolutionFence: UInt64?
    private var allowsUnmutatedBaselineAcquisition = false
    private var pendingMutations: [PendingMutation] = []
    private var hostSettledMutationFence: UInt64?
    private var hostSettledCaptureGeneration: UInt64?
    private var nextMutationID: UInt64 = 1
    private var nextInjectedSegmentID: UInt64 = 1

    public init(browserKind: GoogleDocsBrowserKind) {
        self.browserKind = browserKind
    }

    public var draftReadRequirement: GoogleDocsDraftReadRequirement {
        guard let scope,
              let mutationFence = pendingMutations.last?.id else {
            return .immediate
        }
        let captureSnapshot = HostTextMutationCaptureFence.snapshot(
            for: scope.processIdentifier
        )
        if hostSettledMutationFence == mutationFence,
           hostSettledCaptureGeneration == captureSnapshot.capturedGeneration {
            return .immediate
        }
        return .authoritativeAfterHostSettlement(
            mutationFence: mutationFence
        )
    }

    public func begin(
        scope nextScope: GoogleDocsDraftTruthScope,
        hostTextMutationGenerationFence: UInt64?,
        hostTextMutationResolutionFence: UInt64?,
        allowsUnmutatedBaselineAcquisition: Bool
    ) {
        if scope != nextScope {
            clearState()
            scope = nextScope
            baselineCaptureGenerationFence =
                hostTextMutationGenerationFence
            baselineRuntimeResolutionFence =
                hostTextMutationResolutionFence
            self.allowsUnmutatedBaselineAcquisition =
                allowsUnmutatedBaselineAcquisition
            return
        }

        guard surfaceID == nil,
              authoritativeDraft == nil,
              pendingMutations.isEmpty,
              allowsUnmutatedBaselineAcquisition else {
            return
        }
        baselineCaptureGenerationFence =
            hostTextMutationGenerationFence
        baselineRuntimeResolutionFence =
            hostTextMutationResolutionFence
        self.allowsUnmutatedBaselineAcquisition = true
    }

    public func record(
        _ mutation: GoogleDocsDraftMutation,
        hostTextMutationGeneration: UInt64?
    ) {
        guard scope != nil else { return }
        allowsUnmutatedBaselineAcquisition = false
        revokeHostSettlement()

        switch mutation {
        case .invalidate:
            clearDraftStatePreservingScope()
            appendMutation(
                .invalidate,
                injectedSegmentID: nil,
                hostTextMutationGeneration: hostTextMutationGeneration
            )

        case .insert(let text):
            guard !text.isEmpty,
                  !shouldIgnoreCollapsedTrailingSpaceInsert(text) else {
                journaledHostTextMutationGeneration =
                    hostTextMutationGeneration ??
                    journaledHostTextMutationGeneration
                return
            }
            appendMutation(
                .insert(text),
                injectedSegmentID: nil,
                hostTextMutationGeneration: hostTextMutationGeneration
            )

        case .deleteBackward:
            guard canRepresentDeleteBackward else {
                clearDraftStatePreservingScope()
                appendMutation(
                    .invalidate,
                    injectedSegmentID: nil,
                    hostTextMutationGeneration: hostTextMutationGeneration
                )
                return
            }
            appendMutation(
                .deleteBackward,
                injectedSegmentID: nil,
                hostTextMutationGeneration: hostTextMutationGeneration
            )
        }
    }

    @discardableResult
    public func recordInjectedText(_ text: String, surfaceID: String) -> UInt64? {
        guard !text.isEmpty,
              self.surfaceID == surfaceID,
              scope != nil,
              !shouldIgnoreCollapsedTrailingSpaceInsert(text) else {
            return nil
        }
        let segmentID = nextInjectedSegmentID
        nextInjectedSegmentID &+= 1
        if nextInjectedSegmentID == 0 {
            nextInjectedSegmentID = 1
        }
        appendMutation(
            .insert(text),
            injectedSegmentID: segmentID,
            injectedTextProofState: .posted,
            hostTextMutationGeneration: nil
        )
        GoogleDocsSurfaceDiagnostics.recordInjectedTextTransaction(
            browserKind: browserKind,
            transition: "posted",
            injectedTextID: segmentID,
            mutationFence: pendingMutations.last?.id ?? 0,
            pendingInjectedTextCount: pendingInjectedTextCount,
            surfaceID: surfaceID
        )
        return segmentID
    }

    /// Records browser-specific evidence that the synthetic injection was
    /// consumed by the host. This does not commit AX truth: the pending segment
    /// remains projected until a later read represents it exactly.
    @discardableResult
    public func markInjectedTextHostConsumed(
        id: UInt64,
        surfaceID expectedSurfaceID: String
    ) -> Bool {
        guard surfaceID == expectedSurfaceID,
              let mutationIndex = pendingMutations.firstIndex(where: {
                  $0.injectedSegmentID == id
              }) else {
            return false
        }
        pendingMutations[mutationIndex].injectedTextProofState = .hostConsumed
        GoogleDocsSurfaceDiagnostics.recordInjectedTextTransaction(
            browserKind: browserKind,
            transition: "hostConsumed",
            injectedTextID: id,
            mutationFence: pendingMutations[mutationIndex].id,
            pendingInjectedTextCount: pendingInjectedTextCount,
            surfaceID: expectedSurfaceID
        )
        return true
    }

    @discardableResult
    public func rollbackInjectedText(
        id: UInt64,
        surfaceID expectedSurfaceID: String
    ) -> GoogleDocsInjectedTextRollbackOutcome {
        guard let scope,
              surfaceID == expectedSurfaceID,
              let mutationIndex = pendingMutations.firstIndex(where: {
                  $0.injectedSegmentID == id
              }) else {
            return .ignored
        }

        var remainingMutations = pendingMutations
        let failedMutationFence = pendingMutations[mutationIndex].id
        remainingMutations.remove(at: mutationIndex)
        guard let authoritativeDraft,
              projectedDraft(
                  from: authoritativeDraft,
                  applying: remainingMutations
              ) != nil else {
            let recoveryFence = GoogleDocsDraftTruthRecoveryFence(
                processIdentifier: scope.processIdentifier,
                truthScopeID: scope.opaqueID,
                surfaceID: expectedSurfaceID,
                readRequirement: .immediate
            )
            clear()
            return .invalidated(recoveryFence)
        }

        pendingMutations = remainingMutations
        revokeHostSettlement()
        GoogleDocsSurfaceDiagnostics.recordInjectedTextTransaction(
            browserKind: browserKind,
            transition: "failed",
            injectedTextID: id,
            mutationFence: failedMutationFence,
            pendingInjectedTextCount: pendingInjectedTextCount,
            surfaceID: expectedSurfaceID
        )
        return .removed(GoogleDocsDraftTruthRecoveryFence(
            processIdentifier: scope.processIdentifier,
            truthScopeID: scope.opaqueID,
            surfaceID: expectedSurfaceID,
            readRequirement: draftReadRequirement
        ))
    }

    /// Authorizes one authoritative read only after the last processed journal
    /// entry has remained aligned with capture, host dispatch, and runtime
    /// handling for the bounded host-settle interval owned by RuntimeAdapters.
    @discardableResult
    public func authorizeDraftRead(
        _ requirement: GoogleDocsDraftReadRequirement
    ) -> Bool {
        guard case .authoritativeAfterHostSettlement(let expectedFence) =
                requirement else {
            return true
        }
        guard let scope,
              pendingMutations.last?.id == expectedFence else {
            return false
        }
        let captureSnapshot = HostTextMutationCaptureFence.snapshot(
            for: scope.processIdentifier
        )
        guard captureSnapshot.capturedGeneration ==
                journaledHostTextMutationGeneration,
              captureSnapshot.hostDeliveryGeneration ==
                journaledHostTextMutationGeneration,
              captureSnapshot.runtimeResolutionGeneration ==
                journaledHostTextMutationGeneration else {
            return false
        }
        hostSettledMutationFence = expectedFence
        hostSettledCaptureGeneration = captureSnapshot.capturedGeneration
        return true
    }

    public func snapshot() -> GoogleDocsScopedInputBuffer {
        guard let scope else { return .empty }
        let fence = pendingMutations.last?.id ?? 0
        let captureSnapshot = HostTextMutationCaptureFence.snapshot(
            for: scope.processIdentifier
        )
        let projectedDraft = projectedDraftThroughFence
        let selectionProof: GoogleDocsProjectedSelectionProof?
        if let projectedDraft {
            selectionProof = makeProjectedSelectionProof(
                for: projectedDraft
            )
        } else {
            selectionProof = nil
        }
        let settledFence = hostSettledMutationFence == fence &&
            hostSettledCaptureGeneration ==
                captureSnapshot.capturedGeneration
            ? hostSettledMutationFence
            : nil

        guard !pendingMutations.isEmpty else {
            return scopedBuffer(
                text: "",
                baseDraft: authoritativeDraft,
                isAppendOnlySinceBaseDraft: authoritativeDraft != nil,
                mutationFence: fence,
                captureSnapshot: captureSnapshot,
                settledFence: settledFence,
                projectedSelectionProof: selectionProof
            )
        }

        if let appendOnlyText = appendOnlyTextThroughFence {
            return scopedBuffer(
                text: appendOnlyText,
                baseDraft: authoritativeDraft,
                isAppendOnlySinceBaseDraft: authoritativeDraft != nil,
                mutationFence: fence,
                captureSnapshot: captureSnapshot,
                settledFence: settledFence,
                projectedSelectionProof: selectionProof
            )
        }

        if authoritativeDraft == nil {
            return scopedBuffer(
                text: "",
                baseDraft: nil,
                isAppendOnlySinceBaseDraft: false,
                mutationFence: fence,
                captureSnapshot: captureSnapshot,
                settledFence: settledFence,
                projectedSelectionProof: nil
            )
        }

        guard let projectedDraft else {
            return scopedBuffer(
                text: "",
                baseDraft: nil,
                isAppendOnlySinceBaseDraft: false,
                mutationFence: fence,
                captureSnapshot: captureSnapshot,
                settledFence: settledFence,
                projectedSelectionProof: nil
            )
        }
        return scopedBuffer(
            text: "",
            baseDraft: projectedDraft,
            isAppendOnlySinceBaseDraft: false,
            mutationFence: fence,
            captureSnapshot: captureSnapshot,
            settledFence: settledFence,
            projectedSelectionProof: selectionProof
        )
    }

    /// Commits only the mutation prefix and raw capture generation captured by
    /// `snapshot`. Host-specific selection truth advances atomically with AX
    /// draft truth and never from projected/input-buffer reads.
    @discardableResult
    public func reconcile(
        snapshot: GoogleDocsScopedInputBuffer,
        surface: SuggestionSurfaceState,
        draftSource: GoogleDocsDraftSource,
        selectionProjectionAnchor nextSelectionProjectionAnchor:
            GoogleDocsSelectionProjectionAnchor? = nil
    ) -> Bool {
        guard let currentScope = scope else {
            return recordReconcileOutcome(
                false,
                reason: "missingCurrentScope",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: nil
            )
        }
        guard snapshot.truthScopeID == currentScope.opaqueID,
              let fence = snapshot.mutationFence else {
            return recordReconcileOutcome(
                false,
                reason: "scopeOrFenceMismatch",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        let readCaptureSnapshot = HostTextMutationCaptureFence.Snapshot(
            capturedGeneration:
                snapshot.hostTextMutationGenerationAtReadStart,
            hostDeliveryGeneration:
                snapshot.hostDeliveryGenerationAtReadStart,
            runtimeResolutionGeneration:
                snapshot.runtimeResolutionGenerationAtReadStart
        )
        guard HostTextMutationCaptureFence.snapshot(
            for: currentScope.processIdentifier
        ) == readCaptureSnapshot else {
            return recordReconcileOutcome(
                false,
                reason: "captureFenceAdvancedDuringRead",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }
        guard snapshot.hostDeliveryGenerationAtReadStart ==
                snapshot.hostTextMutationGenerationAtReadStart else {
            return recordReconcileOutcome(
                false,
                reason: "rawCaptureNotHostDispatched",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        let isUnmutatedBaseline = snapshot.baseDraft == nil && fence == 0
        if !isUnmutatedBaseline,
           snapshot.journaledHostTextMutationGeneration !=
                snapshot.hostTextMutationGenerationAtReadStart {
            return recordReconcileOutcome(
                false,
                reason: "rawCaptureNotJournaled",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        let hasNewerMutations = pendingMutations.contains { $0.id > fence }
        guard !hasNewerMutations else {
            return recordReconcileOutcome(
                false,
                reason: "newerJournalMutation",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        if let scopedSurfaceID = snapshot.surfaceID,
           scopedSurfaceID != surface.surfaceID {
            clear()
            return recordReconcileOutcome(
                false,
                reason: "surfaceMismatch",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        let verifiedAXRequiresRebase: Bool
        if snapshot.baseDraft == nil {
            verifiedAXRequiresRebase = false
            let hasPendingSnapshot = fence > 0
            if hasPendingSnapshot {
                guard snapshot.hostSettledMutationFence == fence,
                      draftSource == .verifiedAXDocumentText else {
                    return recordReconcileOutcome(
                        false,
                        reason: "unsettledOrUnrepresentedBootstrap",
                        snapshot: snapshot,
                        surface: surface,
                        draftSource: draftSource,
                        currentScope: currentScope
                    )
                }
            } else {
                guard allowsUnmutatedBaselineAcquisition,
                      draftSource == .verifiedAXDocumentText,
                      snapshot.baselineCaptureGenerationFence ==
                        snapshot.hostTextMutationGenerationAtReadStart,
                      snapshot.baselineRuntimeResolutionFence ==
                        snapshot.hostTextMutationGenerationAtReadStart,
                      snapshot.runtimeResolutionGenerationAtReadStart ==
                        snapshot.hostTextMutationGenerationAtReadStart else {
                    return recordReconcileOutcome(
                        false,
                        reason: "untrustedEmptyBaseline",
                        snapshot: snapshot,
                        surface: surface,
                        draftSource: draftSource,
                        currentScope: currentScope
                    )
                }
            }
        } else {
            verifiedAXRequiresRebase = !snapshotIsExactlyRepresented(
                snapshot,
                by: surface.draft
            )
            guard draftSource == .verifiedAXDocumentText ||
                    !verifiedAXRequiresRebase else {
                return recordReconcileOutcome(
                    false,
                    reason: "draftNotExactlyRepresented",
                    snapshot: snapshot,
                    surface: surface,
                    draftSource: draftSource,
                    currentScope: currentScope
                )
            }
        }


        guard !(verifiedAXRequiresRebase &&
            snapshot.mustRetainInjectedTextProjection) else {
            return recordReconcileOutcome(
                false,
                reason: "unresolvedInjectedTextConflict",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        guard draftSource == .verifiedAXDocumentText else {
            let remainedStable = HostTextMutationCaptureFence
                .withStableSnapshot(
                    readCaptureSnapshot,
                    for: currentScope.processIdentifier
                ) { true } ?? false
            return recordReconcileOutcome(
                remainedStable,
                reason: remainedStable
                    ? "projectedReadValidated"
                    : "captureFenceAdvancedBeforePublication",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        if let nextSelectionProjectionAnchor,
           nextSelectionProjectionAnchor.semanticEndUTF16Location !=
                surface.draft.utf16.count {
            return recordReconcileOutcome(
                false,
                reason: "selectionAnchorSemanticMismatch",
                snapshot: snapshot,
                surface: surface,
                draftSource: draftSource,
                currentScope: currentScope
            )
        }

        let confirmedInjectedSegments = pendingMutations.compactMap {
            mutation -> (id: UInt64, fence: UInt64)? in
            guard mutation.id <= fence,
                  let injectedSegmentID = mutation.injectedSegmentID else {
                return nil
            }
            return (injectedSegmentID, mutation.id)
        }
        let committed = HostTextMutationCaptureFence.withStableSnapshot(
            readCaptureSnapshot,
            for: currentScope.processIdentifier
        ) {
            pendingMutations.removeAll { $0.id <= fence }
            self.surfaceID = surface.surfaceID
            authoritativeDraft = surface.draft
            selectionProjectionAnchor = nextSelectionProjectionAnchor
            journaledHostTextMutationGeneration =
                snapshot.hostTextMutationGenerationAtReadStart
            baselineCaptureGenerationFence = nil
            baselineRuntimeResolutionFence = nil
            allowsUnmutatedBaselineAcquisition = false
            revokeHostSettlement()
            return true
        } ?? false
        if committed {
            for confirmed in confirmedInjectedSegments {
                GoogleDocsSurfaceDiagnostics.recordInjectedTextTransaction(
                    browserKind: browserKind,
                    transition: "axConfirmed",
                    injectedTextID: confirmed.id,
                    mutationFence: confirmed.fence,
                    pendingInjectedTextCount: pendingInjectedTextCount,
                    surfaceID: surface.surfaceID
                )
            }
        }
        return recordReconcileOutcome(
            committed,
            reason: committed
                ? (verifiedAXRequiresRebase
                    ? "verifiedAXConflictRebased"
                    : "verifiedAXCommitted")
                : "captureFenceAdvancedBeforeCommit",
            snapshot: snapshot,
            surface: surface,
            draftSource: draftSource,
            currentScope: currentScope
        )
    }

    public func clear() {
        clearState()
        scope = nil
    }

    private var canRepresentDeleteBackward: Bool {
        guard let pendingDraft = projectedDraft(from: authoritativeDraft ?? "") else {
            return false
        }
        guard let lastScalar = pendingDraft.unicodeScalars.last else {
            return false
        }
        return !CharacterSet.newlines.contains(lastScalar) &&
            lastScalar.value != 0x2028 &&
            lastScalar.value != 0x2029
    }

    private var pendingInjectedTextCount: Int {
        pendingMutations.reduce(into: 0) { count, mutation in
            if mutation.injectedSegmentID != nil {
                count += 1
            }
        }
    }

    private func shouldIgnoreCollapsedTrailingSpaceInsert(_ text: String) -> Bool {
        guard GoogleDocsWhitespace.isCollapsibleSpaceOnly(text),
              let projectedDraft = projectedDraft(from: authoritativeDraft ?? ""),
              let lastScalar = projectedDraft.unicodeScalars.last else {
            return false
        }
        return GoogleDocsWhitespace.isCollapsibleSpace(lastScalar)
    }

    private var appendOnlyTextThroughFence: String? {
        var result = ""
        for pending in pendingMutations {
            guard case .insert(let text) = pending.mutation else {
                return nil
            }
            result += text
        }
        return result
    }

    private var projectedDraftThroughFence: String? {
        guard let authoritativeDraft else { return nil }
        return projectedDraft(from: authoritativeDraft)
    }

    private func projectedDraft(from base: String) -> String? {
        projectedDraft(from: base, applying: pendingMutations)
    }

    private func projectedDraft(
        from base: String,
        applying mutations: [PendingMutation]
    ) -> String? {
        var result = base
        for pending in mutations {
            switch pending.mutation {
            case .insert(let text):
                result += text
            case .deleteBackward:
                guard !result.isEmpty else { return nil }
                result.removeLast()
            case .invalidate:
                return nil
            }
        }
        return result
    }

    private func makeProjectedSelectionProof(
        for projectedDraft: String
    ) -> GoogleDocsProjectedSelectionProof? {
        guard let surfaceID,
              let selectionProjectionAnchor,
              let expectedReportedLocation = selectionProjectionAnchor
                .expectedReportedSelectionLocation(
                    forSemanticEndUTF16Location: projectedDraft.utf16.count
                ),
              let expectedRawAXSemanticEndLocation =
                selectionProjectionAnchor.expectedRawAXSemanticEndLocation(
                    forSemanticEndUTF16Location: projectedDraft.utf16.count
                ) else {
            return nil
        }
        return GoogleDocsProjectedSelectionProof(
            surfaceID: surfaceID,
            expectedSemanticEndUTF16Location: projectedDraft.utf16.count,
            expectedRawAXSemanticEndUTF16Location:
                expectedRawAXSemanticEndLocation,
            expectedReportedSelectionUTF16Location: expectedReportedLocation,
            terminalMarkerIdentifier:
                selectionProjectionAnchor.terminalMarkerIdentifier
        )
    }

    private func snapshotIsExactlyRepresented(
        _ snapshot: GoogleDocsScopedInputBuffer,
        by observedDraft: String
    ) -> Bool {
        guard let baseDraft = snapshot.baseDraft else { return false }
        if snapshot.isAppendOnlySinceBaseDraft {
            return SuggestionTextBytes.equals(
                observedDraft,
                baseDraft + snapshot.text
            )
        }
        return snapshot.text.isEmpty &&
            SuggestionTextBytes.equals(observedDraft, baseDraft)
    }

    private func scopedBuffer(
        text: String,
        baseDraft: String?,
        isAppendOnlySinceBaseDraft: Bool,
        mutationFence: UInt64,
        captureSnapshot: HostTextMutationCaptureFence.Snapshot,
        settledFence: UInt64?,
        projectedSelectionProof: GoogleDocsProjectedSelectionProof?
    ) -> GoogleDocsScopedInputBuffer {
        guard let scope else { return .empty }
        let injectedMutations = pendingMutations.filter {
            $0.id <= mutationFence && $0.injectedSegmentID != nil
        }
        let hostConsumedInjectedTextCount = injectedMutations.reduce(into: 0) {
            count,
            mutation in
            if mutation.injectedTextProofState == .hostConsumed {
                count += 1
            }
        }
        return GoogleDocsScopedInputBuffer(
            text: text,
            surfaceID: surfaceID,
            baseDraft: baseDraft,
            isAppendOnlySinceBaseDraft: isAppendOnlySinceBaseDraft,
            truthScopeID: scope.opaqueID,
            mutationFence: mutationFence,
            expectedDocumentID: scope.expectedDocumentID,
            expectedDocumentTabID: scope.expectedDocumentTabID,
            processIdentifier: scope.processIdentifier,
            hostTextMutationGenerationAtReadStart:
                captureSnapshot.capturedGeneration,
            hostDeliveryGenerationAtReadStart:
                captureSnapshot.hostDeliveryGeneration,
            runtimeResolutionGenerationAtReadStart:
                captureSnapshot.runtimeResolutionGeneration,
            journaledHostTextMutationGeneration:
                journaledHostTextMutationGeneration,
            baselineCaptureGenerationFence:
                baselineCaptureGenerationFence,
            baselineRuntimeResolutionFence:
                baselineRuntimeResolutionFence,
            hostSettledMutationFence: settledFence,
            projectedSelectionProof: projectedSelectionProof,
            pendingInjectedTextCount: injectedMutations.count,
            hostConsumedInjectedTextCount: hostConsumedInjectedTextCount,
            surfaceReadIntent:
                allowsUnmutatedBaselineAcquisition || settledFence != nil
                    ? .allowStructuralDiscovery
                    : .cachedStructureOnly
        )
    }

    private func appendMutation(
        _ mutation: GoogleDocsDraftMutation,
        injectedSegmentID: UInt64?,
        injectedTextProofState: GoogleDocsInjectedTextProofState? = nil,
        hostTextMutationGeneration: UInt64?
    ) {
        let id = nextMutationID
        nextMutationID &+= 1
        if nextMutationID == 0 {
            nextMutationID = 1
        }
        pendingMutations.append(PendingMutation(
            id: id,
            mutation: mutation,
            injectedSegmentID: injectedSegmentID,
            injectedTextProofState: injectedTextProofState,
            hostTextMutationGeneration: hostTextMutationGeneration
        ))
        journaledHostTextMutationGeneration =
            hostTextMutationGeneration ??
            journaledHostTextMutationGeneration
        revokeHostSettlement()
    }

    private func clearDraftStatePreservingScope() {
        surfaceID = nil
        authoritativeDraft = nil
        selectionProjectionAnchor = nil
        pendingMutations.removeAll()
        revokeHostSettlement()
    }

    private func revokeHostSettlement() {
        hostSettledMutationFence = nil
        hostSettledCaptureGeneration = nil
    }

    private func clearState() {
        clearDraftStatePreservingScope()
        journaledHostTextMutationGeneration = nil
        baselineCaptureGenerationFence = nil
        baselineRuntimeResolutionFence = nil
        allowsUnmutatedBaselineAcquisition = false
    }

    @discardableResult
    private func recordReconcileOutcome(
        _ accepted: Bool,
        reason: String,
        snapshot: GoogleDocsScopedInputBuffer,
        surface: SuggestionSurfaceState,
        draftSource: GoogleDocsDraftSource,
        currentScope: GoogleDocsDraftTruthScope?
    ) -> Bool {
        #if DEBUG
        let latestCaptureSnapshot = currentScope.map {
            HostTextMutationCaptureFence.snapshot(
                for: $0.processIdentifier
            )
        }
        GoogleDocsSurfaceDiagnostics.recordDraftTruthReconciliation(
            browserKind: currentScope?.browserKind ?? browserKind,
            accepted: accepted,
            reason: reason,
            revisionId: surface.revisionId,
            snapshotFence: snapshot.mutationFence,
            pendingMutationCount: pendingMutations.count,
            pendingInjectedTextCount: snapshot.pendingInjectedTextCount,
            hostConsumedInjectedTextCount:
                snapshot.hostConsumedInjectedTextCount,
            hasNewerMutations: snapshot.mutationFence.map { fence in
                pendingMutations.contains { $0.id > fence }
            } ?? false,
            draftSource: draftSource,
            snapshotDraftLength: snapshot.baseDraft?.utf16.count,
            inputBufferLength: snapshot.text.utf16.count,
            observedDraftLength: surface.draft.utf16.count,
            scopeMatches: currentScope?.opaqueID == snapshot.truthScopeID,
            hasExpectedDocumentID: currentScope?.expectedDocumentID.isEmpty == false,
            rawGenerationAtReadStart:
                snapshot.hostTextMutationGenerationAtReadStart,
            journaledRawGeneration:
                snapshot.journaledHostTextMutationGeneration,
            latestRawGeneration:
                latestCaptureSnapshot?.capturedGeneration
        )
        #endif
        return accepted
    }
}
