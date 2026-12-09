import AppKit
import ApplicationServices
import CoreGraphics
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff

@MainActor
public final class GoogleDocsSafariPasteInjectionResult {
    public let succeeded: Bool
    public let pastedText: String
    public let reason: String
    private let restorePasteboardHandler: (() -> Void)?
    private var didRestorePasteboard = false

    private init(
        succeeded: Bool,
        pastedText: String,
        reason: String,
        restorePasteboardHandler: (() -> Void)? = nil
    ) {
        self.succeeded = succeeded
        self.pastedText = pastedText
        self.reason = reason
        self.restorePasteboardHandler = restorePasteboardHandler
    }

    public static func posted(
        _ text: String,
        restorePasteboard: @escaping () -> Void
    ) -> GoogleDocsSafariPasteInjectionResult {
        GoogleDocsSafariPasteInjectionResult(
            succeeded: true,
            pastedText: text,
            reason: "postedPasteCommand",
            restorePasteboardHandler: restorePasteboard
        )
    }

    public static func failed(reason: String) -> GoogleDocsSafariPasteInjectionResult {
        GoogleDocsSafariPasteInjectionResult(
            succeeded: false,
            pastedText: "",
            reason: reason
        )
    }

    public func restorePasteboard() {
        guard !didRestorePasteboard else { return }
        didRestorePasteboard = true
        restorePasteboardHandler?()
    }
}

@MainActor
public protocol GoogleDocsSafariPasteInjecting {
    func paste(
        _ text: String,
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> GoogleDocsSafariPasteInjectionResult
}

public extension GoogleDocsSafariPasteInjecting {
    func paste(
        _ text: String,
        shouldContinue: () -> Bool
    ) -> GoogleDocsSafariPasteInjectionResult {
        paste(
            text,
            destination: .sessionEventTap,
            shouldContinue: shouldContinue
        )
    }
}

public struct GoogleDocsSafariPostPasteProofConfiguration: Equatable, Sendable {
    public let pollIntervalNanoseconds: UInt64
    public let maxPollCount: Int
    public let settlePollCount: Int
    public let minimumMovementPoints: CGFloat
    public let minimumMovementLineHeightFraction: CGFloat
    public let minimumConsumptionMovementPoints: CGFloat

    public init(
        pollIntervalNanoseconds: UInt64 = 16_000_000,
        maxPollCount: Int = 12,
        settlePollCount: Int = 3,
        minimumMovementPoints: CGFloat = 4,
        minimumMovementLineHeightFraction: CGFloat = 0.25,
        minimumConsumptionMovementPoints: CGFloat = 0.5
    ) {
        self.pollIntervalNanoseconds = pollIntervalNanoseconds
        self.maxPollCount = max(1, maxPollCount)
        self.settlePollCount = max(0, settlePollCount)
        self.minimumMovementPoints = minimumMovementPoints
        self.minimumMovementLineHeightFraction = minimumMovementLineHeightFraction
        self.minimumConsumptionMovementPoints = max(
            0.25,
            minimumConsumptionMovementPoints
        )
    }
}

private enum GoogleDocsSafariPostPasteProofOutcome: Equatable, Sendable {
    case hostConsumptionProven
    case hostConsumptionUnproven(reason: String)
}

private struct GoogleDocsSafariUnprovenPasteBarrier: Equatable, Sendable {
    let surfaceID: String
    let postedRevisionId: UInt64
    let expectedDraftAfterPaste: String
    let reason: String
}

@MainActor
public final class GoogleDocsSafariClipboardPasteInjector: GoogleDocsSafariPasteInjecting {
    private var savedPasteboardItemsForActiveLeases: [[String: Data]]?
    private var ownedPasteboardChangeCount: Int?
    private var activeLeaseID: UInt64?
    private var nextLeaseID: UInt64 = 1
    private var cachedPasteVirtualKey: CGKeyCode?

    public init() {}

    public func paste(
        _ text: String,
        shouldContinue: () -> Bool
    ) -> GoogleDocsSafariPasteInjectionResult {
        paste(
            text,
            destination: .sessionEventTap,
            shouldContinue: shouldContinue
        )
    }

    public func paste(
        _ text: String,
        destination: SuggestionKeyboardEventPostDestination,
        shouldContinue: () -> Bool
    ) -> GoogleDocsSafariPasteInjectionResult {
        guard !text.isEmpty else {
            return .failed(reason: "emptyText")
        }
        guard shouldContinue() else {
            return .failed(reason: "cancelledBeforePaste")
        }

        let pasteboard = NSPasteboard.general
        guard let leaseID = beginLease(from: pasteboard) else {
            return .failed(reason: "pasteboardLeaseAlreadyActive")
        }
        pasteboard.clearContents()
        ownedPasteboardChangeCount = pasteboard.changeCount
        guard pasteboard.setString(text, forType: .string) else {
            finishLease(leaseID, to: pasteboard)
            return .failed(reason: "pasteboardSetStringFailed")
        }
        ownedPasteboardChangeCount = pasteboard.changeCount

        let source = CGEventSource(stateID: .privateState)
        guard let pasteVirtualKey = virtualKey(forLogicalCharacter: "v") else {
            finishLease(leaseID, to: pasteboard)
            return .failed(reason: "pasteCommandVirtualKeyUnavailable")
        }
        guard let keyDown = CGEvent(
            keyboardEventSource: source,
            virtualKey: pasteVirtualKey,
            keyDown: true
        ),
              let keyUp = CGEvent(
                keyboardEventSource: source,
                virtualKey: pasteVirtualKey,
                keyDown: false
              ) else {
            finishLease(leaseID, to: pasteboard)
            return .failed(reason: "pasteCommandEventCreationFailed")
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.setIntegerValueField(
            .eventSourceUserData,
            value: SpellTypeEventUserData.generatedBySpellType
        )
        keyUp.setIntegerValueField(
            .eventSourceUserData,
            value: SpellTypeEventUserData.generatedBySpellType
        )

        guard shouldContinue() else {
            finishLease(leaseID, to: pasteboard)
            return .failed(reason: "cancelledBeforePastePost")
        }

        switch destination {
        case .processIdentifier(let processIdentifier):
            keyDown.postToPid(processIdentifier)
            keyUp.postToPid(processIdentifier)
        case .sessionEventTap:
            keyDown.post(tap: .cgSessionEventTap)
            keyUp.post(tap: .cgSessionEventTap)
        }

        return .posted(text) { [weak self] in
            self?.finishLease(leaseID, to: pasteboard)
        }
    }

    private func virtualKey(forLogicalCharacter target: String) -> CGKeyCode? {
        if let cachedPasteVirtualKey,
           key(cachedPasteVirtualKey, producesLogicalCharacter: target) {
            return cachedPasteVirtualKey
        }
        for rawKeyCode in UInt16(0)..<UInt16(128) {
            let keyCode = CGKeyCode(rawKeyCode)
            guard key(keyCode, producesLogicalCharacter: target) else {
                continue
            }
            cachedPasteVirtualKey = keyCode
            return keyCode
        }
        cachedPasteVirtualKey = nil
        return nil
    }

    private func key(
        _ keyCode: CGKeyCode,
        producesLogicalCharacter target: String
    ) -> Bool {
        guard let event = CGEvent(
            keyboardEventSource: nil,
            virtualKey: keyCode,
            keyDown: true
        ),
              let characters = NSEvent(cgEvent: event)?.charactersIgnoringModifiers else {
            return false
        }
        return characters.lowercased() == target.lowercased()
    }

    private func beginLease(from pasteboard: NSPasteboard) -> UInt64? {
        guard activeLeaseID == nil else { return nil }
        if savedPasteboardItemsForActiveLeases == nil {
            savedPasteboardItemsForActiveLeases = Self.savedPasteboardItems(from: pasteboard)
        }
        let leaseID = nextLeaseID
        nextLeaseID += 1
        activeLeaseID = leaseID
        return leaseID
    }

    private func finishLease(_ leaseID: UInt64, to pasteboard: NSPasteboard) {
        guard activeLeaseID == leaseID else { return }
        activeLeaseID = nil
        let savedItems = savedPasteboardItemsForActiveLeases ?? []
        savedPasteboardItemsForActiveLeases = nil
        let stillOwnsPasteboard = ownedPasteboardChangeCount == pasteboard.changeCount
        ownedPasteboardChangeCount = nil
        guard stillOwnsPasteboard else {
            return
        }
        Self.restorePasteboardItems(savedItems, to: pasteboard)
    }

    private static func savedPasteboardItems(
        from pasteboard: NSPasteboard
    ) -> [[String: Data]] {
        pasteboard.pasteboardItems?.compactMap { item in
            var savedItem: [String: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    savedItem[type.rawValue] = data
                }
            }
            return savedItem.isEmpty ? nil : savedItem
        } ?? []
    }

    private static func restorePasteboardItems(
        _ savedItems: [[String: Data]],
        to pasteboard: NSPasteboard
    ) {
        pasteboard.clearContents()
        guard !savedItems.isEmpty else {
            return
        }
        let restoredItems = savedItems.map { savedItem in
            let item = NSPasteboardItem()
            for (rawType, data) in savedItem {
                item.setData(data, forType: NSPasteboard.PasteboardType(rawType))
            }
            return item
        }
        pasteboard.writeObjects(restoredItems)
    }
}

@MainActor
public final class GoogleDocsSafariOutputExecutor: SuggestionSurfaceRendering, SuggestionSurfaceInjecting {
    private let pasteInjector: any GoogleDocsSafariPasteInjecting
    private let processIdentifierProvider: @MainActor () -> pid_t?
    private let livePlacementProvider: @MainActor () -> GoogleDocsPlacementProof?
    private let liveSurfaceProvider: @MainActor (UInt64) -> SuggestionSurfaceState?
    private let didInjectText: @MainActor (String, String) -> UInt64?
    private let didInject: @MainActor (SuggestionAuthorizedInjection, SuggestionSurfaceState) -> Void
    private let onPostPasteProofFailed: @MainActor (String, String, UInt64?) -> Void
    private let onPostPasteProofSucceeded: @MainActor (String, UInt64?) -> Void
    private let onPostPasteTransactionFinishedWithoutConsumptionProof:
        @MainActor (String, UInt64, String) -> Void
    private let recordFontSizeProof:
        @MainActor (String, String, SuggestionPlacement, SuggestionPlacement) -> Void
    private let canInjectIntoSurface: @MainActor (SuggestionSurfaceState) -> Bool
    private let overlay: any GoogleDocsGhostTextDisplaying
    private let proofConfiguration: GoogleDocsSafariPostPasteProofConfiguration
    private var visibleDisplayPlan: SuggestionDisplayPlan?
    private var postPasteProofTasks: [
        UInt64: (
            surfaceID: String,
            task: Task<GoogleDocsSafariPostPasteProofOutcome, Never>
        )
    ] = [:]
    private var nextPostPasteProofTaskID: UInt64 = 1
    private var activePasteTransactionID: UInt64?
    private var unprovenPasteBarrier: GoogleDocsSafariUnprovenPasteBarrier?
    private var pasteProofLifecycleGeneration: UInt64 = 0

    public convenience init(
        pasteInjector: any GoogleDocsSafariPasteInjecting = GoogleDocsSafariClipboardPasteInjector(),
        processIdentifierProvider: @escaping @MainActor () -> pid_t? = { nil },
        livePlacementProvider: @escaping @MainActor () -> GoogleDocsPlacementProof?,
        liveSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState? = { _ in nil },
        didInjectText: @escaping @MainActor (String, String) -> UInt64? = { _, _ in nil },
        didInject: @escaping @MainActor (SuggestionAuthorizedInjection, SuggestionSurfaceState) -> Void = { _, _ in },
        onPostPasteProofFailed: @escaping @MainActor (String, String, UInt64?) -> Void = { _, _, _ in },
        onPostPasteProofSucceeded: @escaping @MainActor (String, UInt64?) -> Void = { _, _ in },
        onPostPasteTransactionFinishedWithoutConsumptionProof:
            @escaping @MainActor (String, UInt64, String) -> Void = { _, _, _ in },
        recordFontSizeProof:
            @escaping @MainActor (String, String, SuggestionPlacement, SuggestionPlacement) -> Void = { _, _, _, _ in },
        canInjectIntoSurface: @escaping @MainActor (SuggestionSurfaceState) -> Bool = { _ in true },
        proofConfiguration: GoogleDocsSafariPostPasteProofConfiguration = GoogleDocsSafariPostPasteProofConfiguration()
    ) {
        self.init(
            pasteInjector: pasteInjector,
            processIdentifierProvider: processIdentifierProvider,
            livePlacementProvider: livePlacementProvider,
            liveSurfaceProvider: liveSurfaceProvider,
            overlay: GoogleDocsGhostTextOverlay(
                requiresConcreteFontSize: true,
                diagnosticBrowserKind: "safari",
                diagnosticAppBundleId: "com.apple.Safari"
            ),
            didInjectText: didInjectText,
            didInject: didInject,
            onPostPasteProofFailed: onPostPasteProofFailed,
            onPostPasteProofSucceeded: onPostPasteProofSucceeded,
            onPostPasteTransactionFinishedWithoutConsumptionProof:
                onPostPasteTransactionFinishedWithoutConsumptionProof,
            recordFontSizeProof: recordFontSizeProof,
            canInjectIntoSurface: canInjectIntoSurface,
            proofConfiguration: proofConfiguration
        )
    }

    @_spi(Validation)
    public init(
        pasteInjector: any GoogleDocsSafariPasteInjecting,
        processIdentifierProvider: @escaping @MainActor () -> pid_t? = { nil },
        livePlacementProvider: @escaping @MainActor () -> GoogleDocsPlacementProof?,
        liveSurfaceProvider: @escaping @MainActor (UInt64) -> SuggestionSurfaceState? = { _ in nil },
        overlay: any GoogleDocsGhostTextDisplaying,
        didInjectText: @escaping @MainActor (String, String) -> UInt64? = { _, _ in nil },
        didInject: @escaping @MainActor (SuggestionAuthorizedInjection, SuggestionSurfaceState) -> Void = { _, _ in },
        onPostPasteProofFailed: @escaping @MainActor (String, String, UInt64?) -> Void = { _, _, _ in },
        onPostPasteProofSucceeded: @escaping @MainActor (String, UInt64?) -> Void = { _, _ in },
        onPostPasteTransactionFinishedWithoutConsumptionProof:
            @escaping @MainActor (String, UInt64, String) -> Void = { _, _, _ in },
        recordFontSizeProof:
            @escaping @MainActor (String, String, SuggestionPlacement, SuggestionPlacement) -> Void = { _, _, _, _ in },
        canInjectIntoSurface: @escaping @MainActor (SuggestionSurfaceState) -> Bool = { _ in true },
        proofConfiguration: GoogleDocsSafariPostPasteProofConfiguration = GoogleDocsSafariPostPasteProofConfiguration()
    ) {
        self.pasteInjector = pasteInjector
        self.processIdentifierProvider = processIdentifierProvider
        self.livePlacementProvider = livePlacementProvider
        self.liveSurfaceProvider = liveSurfaceProvider
        self.overlay = overlay
        self.didInjectText = didInjectText
        self.didInject = didInject
        self.onPostPasteProofFailed = onPostPasteProofFailed
        self.onPostPasteProofSucceeded = onPostPasteProofSucceeded
        self.onPostPasteTransactionFinishedWithoutConsumptionProof =
            onPostPasteTransactionFinishedWithoutConsumptionProof
        self.recordFontSizeProof = recordFontSizeProof
        self.canInjectIntoSurface = canInjectIntoSurface
        self.proofConfiguration = proofConfiguration
    }

    public func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        commit: SuggestionRenderCommit
    ) async -> SuggestionRenderResult {
        let renderProof = resolvedSurfaceProofForRender(
            matching: surfaceProof,
            expectedDraft: displayPlan.expectedDraft,
            requiredInlineWidth: displayPlan.requiredInlineWidth
        )
        let renderResolution: GoogleDocsRenderProofResolution
        switch renderProof {
        case .ready(let resolution):
            renderResolution = resolution
        case .placementChanged(let currentSurfaceProof):
            return commit.reportPlacementChange(
                currentSurfaceProof: currentSurfaceProof,
                physicalClear: boundedOverlayClear()
            )
        case .rejected(let rejection):
            return commit.reject(
                reason: .renderProof(rejection),
                physicalClear: boundedOverlayClear()
            )
        }
        if renderResolution.usedFallback {
            GoogleDocsSurfaceDiagnostics.recordRenderProofFallback(
                browserKind: "safari",
                appBundleId: "com.apple.Safari",
                source: renderResolution.source,
                displayPlan: displayPlan,
                surfaceProof: surfaceProof,
                currentSurface: renderResolution.currentSurface,
                livePlacementProof: renderResolution.livePlacementProof,
                renderPlacement: renderResolution.renderPlacement,
                renderPlacementSource: renderResolution.renderPlacementSource
            )
        }

        guard let preparedShow = overlay.prepareShow(
            displayPlan.suggestionText,
            placement: renderResolution.renderPlacement
        ) else {
            return commit.reject(reason: .overlayRejected, physicalClear: boundedOverlayClear())
        }
        return commit.show(
            renderedSurfaceProof: renderResolution.surface,
            physicalShow: { [self] in
                let shown = preparedShow()
                visibleDisplayPlan = shown ? displayPlan : nil
                return shown
            },
            rollbackToEmpty: { [self] in
                overlay.hide()
                visibleDisplayPlan = nil
            }
        )
    }

    public func clear(_ displayPlan: SuggestionDisplayPlan, commit: SuggestionClearCommit) async -> Bool {
        commit.perform(physicalClear: boundedOverlayClear())
    }

    public func clearSuggestion(surfaceID: String?, commit: SuggestionClearCommit) async -> Bool {
        if let surfaceID,
           let visibleDisplayPlan,
           visibleDisplayPlan.surfaceID != surfaceID {
            return commit.perform(physicalClear: {})
        }
        return commit.perform(physicalClear: boundedOverlayClear())
    }

    private func boundedOverlayClear() -> @MainActor () -> Void {
        let preparedHide = overlay.prepareHide()
        return { [self] in
            preparedHide()
            visibleDisplayPlan = nil
        }
    }

    public func inject(
        _ injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        postAuthorization: SuggestionInjectionPostAuthorization,
        shouldContinue: () -> Bool
    ) async -> SuggestionInjectionResult {
        let text = injection.textToInject
        guard !text.isEmpty else {
            recordInjectionRejected(
                "emptyText",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "emptyText")
        }
        guard injection.surfaceID == surfaceProof.surfaceID else {
            recordInjectionRejected(
                "injectionSurfaceMismatch",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "injectionSurfaceMismatch")
        }
        guard renderedSurfaceProof.surfaceID == surfaceProof.surfaceID else {
            recordInjectionRejected(
                "renderedSurfaceMismatch",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "renderedSurfaceMismatch")
        }
        guard surfaceProof.canInject,
              renderedSurfaceProof.canInject else {
            recordInjectionRejected(
                "surfaceCannotInject",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "surfaceCannotInject")
        }
        guard surfaceProof.placement != nil,
              renderedSurfaceProof.placement != nil else {
            recordInjectionRejected(
                "placementMissing",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "placementMissing")
        }
        var pasteSettlementAttempted = false
        var settlementPollCount: Int?
        var settledWithoutTypedOutcome = false
        var settledPasteOutcome: GoogleDocsSafariPostPasteProofOutcome?
        if let activeTransactionID = activePasteTransactionID {
            pasteSettlementAttempted = true
            guard shouldContinue(),
                  postAuthorization.canDispatchKeyboardEvent() else {
                recordInjectionRejected(
                    "cancelledBeforePasteSettlement",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(reason: "cancelledBeforePasteSettlement")
            }

            if let activeProofTask =
                postPasteProofTasks[activeTransactionID]?.task {
                // The preceding paste already owns a bounded maxPollCount
                // proof task. Await that exact transaction so a rapid second
                // Tab cannot be replayed while the first paste is settling.
                settledPasteOutcome = await activeProofTask.value
            } else {
                settledWithoutTypedOutcome = true
                // Cancellation can remove the handle just before the proof
                // task's defer clears the active ID. Cover the same proof
                // horizon plus one scheduler turn in that narrow race.
                let settlementPollLimit = max(
                    proofConfiguration.maxPollCount + 1,
                    proofConfiguration.settlePollCount
                )
                var completedPollCount = 0
                while activePasteTransactionID != nil,
                      completedPollCount < settlementPollLimit {
                    guard shouldContinue(),
                          postAuthorization.canDispatchKeyboardEvent() else {
                        recordInjectionRejected(
                            "cancelledDuringPasteSettlement",
                            injection: injection,
                            surfaceProof: surfaceProof,
                            renderedSurfaceProof: renderedSurfaceProof
                        )
                        return .notAttempted(
                            reason: "cancelledDuringPasteSettlement",
                            diagnosticFields: proofDiagnosticFields(
                                pasteSettlementAttempted: true,
                                settlementPollCount: completedPollCount
                            )
                        )
                    }
                    completedPollCount += 1
                    await sleepForPollInterval()
                    await Task.yield()
                }
                settlementPollCount = completedPollCount
            }

            guard shouldContinue(),
                  postAuthorization.canDispatchKeyboardEvent() else {
                recordInjectionRejected(
                    "cancelledDuringPasteSettlement",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(reason: "cancelledDuringPasteSettlement")
            }
            guard activePasteTransactionID == nil else {
                recordInjectionRejected(
                    "pasteTransactionStillActiveAfterSettlement",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(
                    reason: "pasteTransactionStillActiveAfterSettlement",
                    diagnosticFields: proofDiagnosticFields(
                        pasteSettlementAttempted: true,
                        proofRenewalAttempted: false,
                        proofRenewalTrigger: "none",
                        proofRenewalResult: "notAttempted",
                        settlementPollCount: settlementPollCount
                    )
                )
            }
        }

        if case .hostConsumptionUnproven(let reason) = settledPasteOutcome,
           unprovenPasteBarrier == nil {
            unprovenPasteBarrier = GoogleDocsSafariUnprovenPasteBarrier(
                surfaceID: surfaceProof.surfaceID,
                postedRevisionId: surfaceProof.revisionId,
                expectedDraftAfterPaste: surfaceProof.draft,
                reason: reason
            )
        } else if settledWithoutTypedOutcome,
           unprovenPasteBarrier == nil {
            // The current projected proof already includes the preceding
            // accepted unit. Without the typed task result, require the host
            // to prove that exact draft before any further paste.
            unprovenPasteBarrier = GoogleDocsSafariUnprovenPasteBarrier(
                surfaceID: surfaceProof.surfaceID,
                postedRevisionId: surfaceProof.revisionId,
                expectedDraftAfterPaste: surfaceProof.draft,
                reason: "pasteProofTaskOutcomeUnavailable"
            )
        }

        if let barrier = unprovenPasteBarrier,
           barrier.surfaceID == surfaceProof.surfaceID,
           surfaceProof.proofKind == .live,
           surfaceProof.revisionId > barrier.postedRevisionId,
           !SuggestionTextBytes.equals(
               surfaceProof.draft,
               barrier.expectedDraftAfterPaste
           ) {
            // Runtime cannot publish a newer live proof for this surface while
            // the injected segment remains unresolved: journal reconciliation
            // must first represent it in authoritative AX truth. A later live
            // draft therefore safely advances the strict barrier through any
            // intervening semantic edits.
            unprovenPasteBarrier = GoogleDocsSafariUnprovenPasteBarrier(
                surfaceID: barrier.surfaceID,
                postedRevisionId: barrier.postedRevisionId,
                expectedDraftAfterPaste: surfaceProof.draft,
                reason: "advancedAfterNewerAuthoritativeSurface"
            )
        } else if let barrier = unprovenPasteBarrier,
           barrier.surfaceID == surfaceProof.surfaceID,
           surfaceProof.proofKind == .projected,
           SuggestionTextBytes.equals(
               surfaceProof.projectionBaseDraft,
               barrier.expectedDraftAfterPaste
           ),
           !SuggestionTextBytes.equals(
               surfaceProof.draft,
               barrier.expectedDraftAfterPaste
           ) {
            // A projection can use the old barrier draft as its base only
            // after Runtime has published that exact host truth. Preserve the
            // strict path while advancing it through later semantic user input
            // so the next paste must prove the current draft, not a stale one.
            unprovenPasteBarrier = GoogleDocsSafariUnprovenPasteBarrier(
                surfaceID: barrier.surfaceID,
                postedRevisionId: barrier.postedRevisionId,
                expectedDraftAfterPaste: surfaceProof.draft,
                reason: "advancedAfterAuthoritativeProjectionBase"
            )
        }

        let injectionProofRequirement: GoogleDocsInjectionProofRequirement
        if let barrier = unprovenPasteBarrier,
           barrier.surfaceID == surfaceProof.surfaceID {
            injectionProofRequirement = .exactAuthoritativeDraft(
                barrier.expectedDraftAfterPaste
            )
        } else {
            if unprovenPasteBarrier?.surfaceID != nil {
                unprovenPasteBarrier = nil
            }
            injectionProofRequirement = .standard
        }

        var proofRenewalAttempted = false
        var proofRenewalTrigger = "none"

        var initialLiveSurface = liveSurfaceProvider(surfaceProof.revisionId)
        recordInjectionProofResolution(
            source: pasteSettlementAttempted
                ? "initialLiveSurfaceAfterPasteSettlement"
                : "initialLiveSurface",
            result: initialLiveSurface == nil ? "missing" : "available",
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            liveSurface: initialLiveSurface,
            proofResolution: nil,
            proofRenewalAttempted: false,
            proofRenewalTrigger: "none"
        )

        if initialLiveSurface == nil {
            proofRenewalAttempted = true
            proofRenewalTrigger = "initialLiveSurfaceMissing"
            guard shouldContinue(),
                  postAuthorization.canDispatchKeyboardEvent() else {
                recordInjectionRejected(
                    "cancelledBeforeProofRenewal",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(reason: "cancelledBeforeProofRenewal")
            }
            await sleepForPollInterval()
            await Task.yield()
            guard shouldContinue(),
                  postAuthorization.canDispatchKeyboardEvent() else {
                recordInjectionRejected(
                    "cancelledDuringProofRenewal",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(reason: "cancelledDuringProofRenewal")
            }
            initialLiveSurface = liveSurfaceProvider(surfaceProof.revisionId)
            recordInjectionProofResolution(
                source: "boundedFreshSurfaceRenewal",
                result: initialLiveSurface == nil ? "missing" : "available",
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                liveSurface: initialLiveSurface,
                proofResolution: nil,
                proofRenewalAttempted: true,
                proofRenewalTrigger: proofRenewalTrigger
            )
        }

        guard var liveSurface = initialLiveSurface else {
            recordInjectionRejected(
                "liveSurfaceMissingAfterProofRenewal",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(
                reason: "surfaceProofRejectedBeforeInjection",
                diagnosticFields: proofDiagnosticFields(
                    pasteSettlementAttempted: pasteSettlementAttempted,
                    proofRenewalAttempted: proofRenewalAttempted,
                    proofRenewalTrigger: proofRenewalTrigger,
                    proofRenewalResult: "liveSurfaceMissing",
                    settlementPollCount: settlementPollCount
                )
            )
        }

        var proofResolution = GoogleDocsInjectionProofResolver.resolve(
            liveSurface: liveSurface,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof,
            requirement: injectionProofRequirement
        )
        recordInjectionProofResolution(
            source: proofRenewalAttempted
                ? "boundedFreshSurfaceRenewal"
                : (pasteSettlementAttempted
                    ? "initialProofAfterPasteSettlement"
                    : "initialProof"),
            result: proofResolution.acceptsInjection ? "accepted" : "rejected",
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            liveSurface: liveSurface,
            proofResolution: proofResolution,
            proofRenewalAttempted: proofRenewalAttempted,
            proofRenewalTrigger: proofRenewalTrigger
        )

        if !proofResolution.acceptsInjection,
           !proofRenewalAttempted {
            proofRenewalAttempted = true
            proofRenewalTrigger = "initialProofRejected"
            guard shouldContinue(),
                  postAuthorization.canDispatchKeyboardEvent() else {
                recordInjectionRejected(
                    "cancelledBeforeProofRenewal",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(reason: "cancelledBeforeProofRenewal")
            }
            await sleepForPollInterval()
            await Task.yield()
            guard shouldContinue(),
                  postAuthorization.canDispatchKeyboardEvent() else {
                recordInjectionRejected(
                    "cancelledDuringProofRenewal",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(reason: "cancelledDuringProofRenewal")
            }
            guard let renewedSurface = liveSurfaceProvider(
                surfaceProof.revisionId
            ) else {
                recordInjectionProofResolution(
                    source: "boundedFreshSurfaceRenewal",
                    result: "missing",
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof,
                    liveSurface: nil,
                    proofResolution: nil,
                    proofRenewalAttempted: true,
                    proofRenewalTrigger: proofRenewalTrigger
                )
                recordInjectionRejected(
                    "liveSurfaceMissingAfterProofRenewal",
                    injection: injection,
                    surfaceProof: surfaceProof,
                    renderedSurfaceProof: renderedSurfaceProof
                )
                return .notAttempted(
                    reason: "surfaceProofRejectedBeforeInjection",
                    diagnosticFields: proofDiagnosticFields(
                        pasteSettlementAttempted: pasteSettlementAttempted,
                        proofRenewalAttempted: true,
                        proofRenewalTrigger: proofRenewalTrigger,
                        proofRenewalResult: "liveSurfaceMissing",
                        settlementPollCount: settlementPollCount
                    )
                )
            }
            liveSurface = renewedSurface
            proofResolution = GoogleDocsInjectionProofResolver.resolve(
                liveSurface: renewedSurface,
                currentProof: surfaceProof,
                renderedProof: renderedSurfaceProof,
                requirement: injectionProofRequirement
            )
            recordInjectionProofResolution(
                source: "boundedFreshSurfaceRenewal",
                result: proofResolution.acceptsInjection
                    ? "accepted"
                    : "rejected",
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof,
                liveSurface: renewedSurface,
                proofResolution: proofResolution,
                proofRenewalAttempted: true,
                proofRenewalTrigger: proofRenewalTrigger
            )
        }

        guard proofResolution.acceptsInjection else {
            recordInjectionRejected(
                "surfaceProofRejectedBeforeInjection",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(
                reason: "surfaceProofRejectedBeforeInjection",
                diagnosticFields: proofDiagnosticFields(
                    proofResolution: proofResolution,
                    pasteSettlementAttempted: pasteSettlementAttempted,
                    proofRenewalAttempted: proofRenewalAttempted,
                    proofRenewalTrigger: proofRenewalTrigger,
                    proofRenewalResult: "rejected",
                    settlementPollCount: settlementPollCount
                )
            )
        }
        if case .exactAuthoritativeDraft = injectionProofRequirement {
            // The raw no-input surface read has now confirmed the complete
            // preceding projected draft through the standard proof path.
            unprovenPasteBarrier = nil
        }
        guard let livePlacement = liveSurface.placement else {
            recordInjectionRejected(
                "livePlacementMissing",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "livePlacementMissing")
        }
        guard canInjectIntoSurface(liveSurface) else {
            recordInjectionRejected(
                "routeRejectedBeforeInjection",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "routeRejectedBeforeInjection")
        }
        guard shouldContinue() else {
            recordInjectionRejected(
                "cancelledBeforeInjection",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "cancelledBeforeInjection")
        }

        guard activePasteTransactionID == nil else {
            recordInjectionRejected(
                "pasteTransactionAlreadyActive",
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .notAttempted(reason: "pasteTransactionAlreadyActive")
        }
        guard let protectedPasteboardLease =
            postAuthorization.beginProtectedPasteboardLease() else {
            return .notAttempted(reason: "acceptanceInvalidatedBeforePasteboardLease")
        }

        let taskID = nextPostPasteProofTaskID
        nextPostPasteProofTaskID &+= 1
        if nextPostPasteProofTaskID == 0 {
            nextPostPasteProofTaskID = 1
        }
        activePasteTransactionID = taskID

        guard let injectedTextID = didInjectText(
            text,
            surfaceProof.surfaceID
        ) else {
            activePasteTransactionID = nil
            protectedPasteboardLease.finish()
            return .notAttempted(reason: "draftTruthTransactionUnavailable")
        }

        let transactionProcessIdentifier = processIdentifierProvider()
        let textMutationSnapshot = transactionProcessIdentifier.map {
            HostTextMutationCaptureFence.snapshot(for: $0)
        }
        let physicalInputSnapshot = transactionProcessIdentifier.map {
            HostPhysicalInputCaptureFence.snapshot(for: $0)
        }
        if let physicalInputSnapshot,
           !physicalInputSnapshot.isSettled {
            activePasteTransactionID = nil
            protectedPasteboardLease.finish()
            onPostPasteProofFailed(
                surfaceProof.surfaceID,
                "physicalInputFenceUnsettledBeforePaste",
                injectedTextID
            )
            return .notAttempted(reason: "physicalInputFenceUnsettledBeforePaste")
        }
        if let textMutationSnapshot,
           textMutationSnapshot.capturedGeneration !=
            textMutationSnapshot.hostDeliveryGeneration ||
            textMutationSnapshot.capturedGeneration !=
            textMutationSnapshot.runtimeResolutionGeneration {
            activePasteTransactionID = nil
            protectedPasteboardLease.finish()
            onPostPasteProofFailed(
                surfaceProof.surfaceID,
                "textMutationFenceUnsettledBeforePaste",
                injectedTextID
            )
            return .notAttempted(reason: "textMutationFenceUnsettledBeforePaste")
        }

        var resolvedPasteResult: GoogleDocsSafariPasteInjectionResult?
        let postPaste = { [self] in
            postAuthorization.postKeyboardEvent { destination in
                let pasteResult = self.pasteInjector.paste(
                    text,
                    destination: destination,
                    shouldContinue: {
                        postAuthorization.canDispatchKeyboardEvent() &&
                            protectedPasteboardLease.isCurrent()
                    }
                )
                resolvedPasteResult = pasteResult
                return pasteResult.succeeded
            }
        }
        let didPostPaste: Bool
        if let transactionProcessIdentifier,
           let textMutationSnapshot,
           let physicalInputSnapshot {
            let stablePhysicalResult = HostPhysicalInputCaptureFence.withStableSnapshot(
                physicalInputSnapshot,
                for: transactionProcessIdentifier
            ) {
                HostTextMutationCaptureFence.withStableSnapshot(
                    textMutationSnapshot,
                    for: transactionProcessIdentifier,
                    perform: postPaste
                )
            }
            didPostPaste = stablePhysicalResult.flatMap { $0 } ?? false
        } else {
            didPostPaste = postPaste()
        }
        guard didPostPaste else {
            resolvedPasteResult?.restorePasteboard()
            activePasteTransactionID = nil
            protectedPasteboardLease.finish()
            onPostPasteProofFailed(
                surfaceProof.surfaceID,
                resolvedPasteResult?.reason ?? "acceptanceInvalidatedBeforePaste",
                injectedTextID
            )
            guard let resolvedPasteResult else {
                return .notAttempted(reason: "acceptanceInvalidatedBeforePaste")
            }
            recordInjectionRejected(
                resolvedPasteResult.reason,
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .failedBeforePosting(
                reason: resolvedPasteResult.reason,
                attempted: true
            )
        }
        guard let pasteResult = resolvedPasteResult else {
            activePasteTransactionID = nil
            protectedPasteboardLease.finish()
            onPostPasteProofFailed(
                surfaceProof.surfaceID,
                "pasteInjectionResolutionMissing",
                injectedTextID
            )
            return .notAttempted(reason: "pasteInjectionResolutionMissing")
        }
        guard pasteResult.succeeded else {
            pasteResult.restorePasteboard()
            activePasteTransactionID = nil
            protectedPasteboardLease.finish()
            onPostPasteProofFailed(
                surfaceProof.surfaceID,
                pasteResult.reason,
                injectedTextID
            )
            recordInjectionRejected(
                pasteResult.reason,
                injection: injection,
                surfaceProof: surfaceProof,
                renderedSurfaceProof: renderedSurfaceProof
            )
            return .failedBeforePosting(reason: pasteResult.reason, attempted: true)
        }

        GoogleDocsSurfaceDiagnostics.recordSafariPasteDispatched(
            textLength: pasteResult.pastedText.count,
            surfaceID: surfaceProof.surfaceID,
            revisionId: surfaceProof.revisionId
        )
        didInject(injection, surfaceProof)
        startPostPasteProofTask(
            taskID: taskID,
            pasteResult: pasteResult,
            injectedTextID: injectedTextID,
            surfaceID: surfaceProof.surfaceID,
            revisionId: surfaceProof.revisionId,
            expectedDraftAfterPaste:
                surfaceProof.draft + pasteResult.pastedText,
            beforePlacement: livePlacement,
            protectedPasteboardLease: protectedPasteboardLease,
            processIdentifier: transactionProcessIdentifier,
            textMutationSnapshot: textMutationSnapshot,
            postAuthorization: postAuthorization
        )
        return .posted(reason: pasteResult.reason)
    }

    private func resolvedSurfaceProofForRender(
        matching surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        requiredInlineWidth: CGFloat
    ) -> GoogleDocsRenderProofAttempt {
        let currentSurface = liveSurfaceProvider(surfaceProof.revisionId)
        if surfaceProof.proofKind == .projected,
           !SuggestionTextBytes.equals(
               currentSurface?.draft,
               expectedDraft
           ) {
            guard let currentSurface else {
                return .rejected(.currentSurfaceMissing)
            }
            return .rejected(
                SuggestionRenderProofResolver.currentSurfaceDraftRejection(
                    expectedDraft: expectedDraft,
                    currentDraft: currentSurface.draft
                )
            )
        }
        return GoogleDocsRenderProofResolver.resolveAttempt(
            surfaceProof: surfaceProof,
            expectedDraft: expectedDraft,
            currentSurface: currentSurface,
            livePlacementProof: nil,
            requiredInlineWidth: requiredInlineWidth
        )
    }

    private func startPostPasteProofTask(
        taskID: UInt64,
        pasteResult: GoogleDocsSafariPasteInjectionResult,
        injectedTextID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        expectedDraftAfterPaste: String,
        beforePlacement: SuggestionPlacement,
        protectedPasteboardLease: SuggestionProtectedPasteboardLease,
        processIdentifier: pid_t?,
        textMutationSnapshot: HostTextMutationCaptureFence.Snapshot?,
        postAuthorization: SuggestionInjectionPostAuthorization
    ) {
        let proofLifecycleGeneration = pasteProofLifecycleGeneration
        let task = Task { @MainActor [weak self, pasteResult]
            () -> GoogleDocsSafariPostPasteProofOutcome in
            var unprovenFinishReason: String?
            var didRestorePasteboard = false
            let restorePasteboard = {
                guard !didRestorePasteboard else { return }
                didRestorePasteboard = true
                pasteResult.restorePasteboard()
                protectedPasteboardLease.finish()
            }
            defer {
                restorePasteboard()
                if self?.activePasteTransactionID == taskID {
                    self?.activePasteTransactionID = nil
                }
                self?.postPasteProofTasks[taskID] = nil
                if let unprovenFinishReason, let self {
                    self.onPostPasteTransactionFinishedWithoutConsumptionProof(
                        surfaceID,
                        injectedTextID,
                        unprovenFinishReason
                    )
                }
            }
            guard let self else {
                return .hostConsumptionUnproven(
                    reason: "outputExecutorDeallocated"
                )
            }
            var didReportHostConsumption = false
            let reportHostConsumption = {
                guard self.activePasteTransactionID == taskID,
                      protectedPasteboardLease.isCurrent() else {
                    return false
                }
                self.activePasteTransactionID = nil
                guard !didReportHostConsumption else { return true }
                didReportHostConsumption = true
                self.onPostPasteProofSucceeded(surfaceID, injectedTextID)
                restorePasteboard()
                return true
            }
            let outcome = await self.waitForPostPasteProof(
                surfaceID: surfaceID,
                text: pasteResult.pastedText,
                beforePlacement: beforePlacement,
                taskID: taskID,
                injectedTextID: injectedTextID,
                protectedPasteboardLease: protectedPasteboardLease,
                processIdentifier: processIdentifier,
                textMutationSnapshot: textMutationSnapshot,
                postAuthorization: postAuthorization,
                onPasteConsumed: reportHostConsumption
            )
            switch outcome {
            case .hostConsumptionProven:
                GoogleDocsSurfaceDiagnostics.recordSafariPasteAccepted(
                    textLength: pasteResult.pastedText.count,
                    surfaceID: surfaceID,
                    revisionId: revisionId
                )
            case .hostConsumptionUnproven(let reason):
                if self.pasteProofLifecycleGeneration ==
                    proofLifecycleGeneration {
                    unprovenFinishReason = reason
                    self.unprovenPasteBarrier =
                        GoogleDocsSafariUnprovenPasteBarrier(
                            surfaceID: surfaceID,
                            postedRevisionId: revisionId,
                            expectedDraftAfterPaste:
                                expectedDraftAfterPaste,
                            reason: reason
                        )
                }
                if Self.shouldInvalidateRetainedDraft(forPostPasteProofFailureReason: reason) {
                    self.onPostPasteProofFailed(surfaceID, reason, injectedTextID)
                }
            }
            return outcome
        }
        postPasteProofTasks[taskID] = (surfaceID: surfaceID, task: task)
    }

    private static func shouldInvalidateRetainedDraft(
        forPostPasteProofFailureReason reason: String
    ) -> Bool {
        // Synchronous posting failures roll back the pre-post journal
        // transaction immediately. Absence of later caret movement,
        // cancellation, and route changes are not proof that an already-posted
        // paste failed, so none may roll back the retained projection.
        _ = reason
        return false
    }

    private func cancelPostPasteProofTasks(surfaceID: String?) {
        let taskIDs = postPasteProofTasks.compactMap { taskID, proofTask in
            surfaceID == nil || proofTask.surfaceID == surfaceID ? taskID : nil
        }
        for taskID in taskIDs {
            postPasteProofTasks[taskID]?.task.cancel()
            postPasteProofTasks[taskID] = nil
        }
    }

    public func cancelPendingInjectionProofs(reason: String) {
        _ = reason
        pasteProofLifecycleGeneration &+= 1
        unprovenPasteBarrier = nil
        cancelPostPasteProofTasks(surfaceID: nil)
    }

    private func waitForPostPasteProof(
        surfaceID: String,
        text: String,
        beforePlacement: SuggestionPlacement,
        taskID: UInt64,
        injectedTextID: UInt64,
        protectedPasteboardLease: SuggestionProtectedPasteboardLease,
        processIdentifier: pid_t?,
        textMutationSnapshot: HostTextMutationCaptureFence.Snapshot?,
        postAuthorization: SuggestionInjectionPostAuthorization,
        onPasteConsumed: () -> Bool
    ) async -> GoogleDocsSafariPostPasteProofOutcome {
        var movedPlacement: SuggestionPlacement?
        let textLength = text.count
        let minimumMovement = max(
            proofConfiguration.minimumMovementPoints,
            (beforePlacement.lineHeight ?? beforePlacement.caretRect.height) *
                proofConfiguration.minimumMovementLineHeightFraction
        )
        let minimumConsumptionMovement =
            proofConfiguration.minimumConsumptionMovementPoints

        for _ in 0..<proofConfiguration.maxPollCount {
            guard postPasteTransactionIsCurrent(
                taskID: taskID,
                injectedTextID: injectedTextID,
                protectedPasteboardLease: protectedPasteboardLease,
                processIdentifier: processIdentifier,
                textMutationSnapshot: textMutationSnapshot,
                postAuthorization: postAuthorization
            ) else {
                recordPasteProof(
                    result: "failed",
                    reason: "transactionFenceAdvanced",
                    textLength: textLength,
                    surfaceID: surfaceID,
                    beforePlacement: beforePlacement,
                    afterPlacement: movedPlacement
                )
                return .hostConsumptionUnproven(
                    reason: "transactionFenceAdvanced"
                )
            }
            guard !Task.isCancelled else {
                recordPasteProof(
                    result: "cancelled",
                    reason: "cancelled",
                    textLength: textLength,
                    surfaceID: surfaceID,
                    beforePlacement: beforePlacement,
                    afterPlacement: movedPlacement
                )
                return .hostConsumptionUnproven(reason: "cancelled")
            }
            await sleepForPollInterval()
            guard postPasteTransactionIsCurrent(
                taskID: taskID,
                injectedTextID: injectedTextID,
                protectedPasteboardLease: protectedPasteboardLease,
                processIdentifier: processIdentifier,
                textMutationSnapshot: textMutationSnapshot,
                postAuthorization: postAuthorization
            ) else {
                recordPasteProof(
                    result: "failed",
                    reason: "transactionFenceAdvanced",
                    textLength: textLength,
                    surfaceID: surfaceID,
                    beforePlacement: beforePlacement,
                    afterPlacement: movedPlacement
                )
                return .hostConsumptionUnproven(
                    reason: "transactionFenceAdvanced"
                )
            }
            guard !Task.isCancelled else {
                recordPasteProof(
                    result: "cancelled",
                    reason: "cancelled",
                    textLength: textLength,
                    surfaceID: surfaceID,
                    beforePlacement: beforePlacement,
                    afterPlacement: movedPlacement
                )
                return .hostConsumptionUnproven(reason: "cancelled")
            }
            guard let proof = livePlacementProvider() else {
                continue
            }
            guard proof.surfaceID == surfaceID else {
                recordPasteProof(
                    result: "failed",
                    reason: "surfaceChanged",
                    textLength: textLength,
                    surfaceID: surfaceID,
                    beforePlacement: beforePlacement,
                    afterPlacement: proof.placement
                )
                return .hostConsumptionUnproven(reason: "surfaceChanged")
            }
            if caretMoved(
                from: beforePlacement,
                to: proof.placement,
                minimumMovement: minimumConsumptionMovement
            ) {
                movedPlacement = proof.placement
                guard onPasteConsumed() else {
                    recordPasteProof(
                        result: "failed",
                        reason: "transactionFenceAdvancedAtConsumption",
                        textLength: textLength,
                        surfaceID: surfaceID,
                        beforePlacement: beforePlacement,
                        afterPlacement: movedPlacement
                    )
                    return .hostConsumptionUnproven(
                        reason: "transactionFenceAdvancedAtConsumption"
                    )
                }
                recordPasteProof(
                    result: "succeeded",
                    reason: "caretMoved",
                    text: text,
                    textLength: textLength,
                    surfaceID: surfaceID,
                    beforePlacement: beforePlacement,
                    afterPlacement: proof.placement
                )
                if caretMoved(
                    from: beforePlacement,
                    to: proof.placement,
                    minimumMovement: minimumMovement
                ) {
                    recordFontSizeProof(
                        surfaceID,
                        text,
                        beforePlacement,
                        proof.placement
                    )
                }
                return .hostConsumptionProven
            }
        }

        recordPasteProof(
            result: "failed",
            reason: "caretDidNotMove",
            textLength: textLength,
            surfaceID: surfaceID,
            beforePlacement: beforePlacement,
            afterPlacement: nil
        )
        return .hostConsumptionUnproven(reason: "caretDidNotMove")
    }

    private func postPasteTransactionIsCurrent(
        taskID: UInt64,
        injectedTextID: UInt64,
        protectedPasteboardLease: SuggestionProtectedPasteboardLease,
        processIdentifier: pid_t?,
        textMutationSnapshot: HostTextMutationCaptureFence.Snapshot?,
        postAuthorization: SuggestionInjectionPostAuthorization
    ) -> Bool {
        guard injectedTextID > 0,
              activePasteTransactionID == taskID,
              protectedPasteboardLease.isCurrent(),
              postAuthorization.canDispatchKeyboardEvent() else {
            return false
        }
        guard let processIdentifier,
              let textMutationSnapshot else {
            return true
        }
        guard processIdentifierProvider() == processIdentifier else {
            return false
        }
        let currentSnapshot = HostTextMutationCaptureFence.snapshot(
            for: processIdentifier
        )
        // Captured input may advance while the protected lease holds it in the
        // ordered FIFO. Host delivery and runtime resolution must remain pinned
        // to this paste transaction until its caret movement is claimed.
        return currentSnapshot.hostDeliveryGeneration ==
                textMutationSnapshot.hostDeliveryGeneration &&
            currentSnapshot.runtimeResolutionGeneration ==
                textMutationSnapshot.runtimeResolutionGeneration
    }

    private func sleepForPollInterval() async {
        guard proofConfiguration.pollIntervalNanoseconds > 0 else {
            return
        }
        try? await Task.sleep(nanoseconds: proofConfiguration.pollIntervalNanoseconds)
    }

    private func caretMoved(
        from beforePlacement: SuggestionPlacement,
        to afterPlacement: SuggestionPlacement,
        minimumMovement: CGFloat
    ) -> Bool {
        let before = beforePlacement.caretRect
        let after = afterPlacement.caretRect
        let verticalMovement = abs(after.minY - before.minY)
        let verticalThreshold = max(1, (beforePlacement.lineHeight ?? before.height) * 0.5)
        return abs(after.minX - before.minX) >= minimumMovement ||
            verticalMovement >= verticalThreshold
    }

    private func recordInjectionRejected(
        _ reason: String,
        injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState
    ) {
        GoogleDocsSurfaceDiagnostics.recordInjectionRejected(
            reason: reason,
            injection: injection,
            surfaceProof: surfaceProof,
            renderedSurfaceProof: renderedSurfaceProof,
            appBundleId: "com.apple.Safari",
            browserKind: "safari"
        )
    }

    private func recordInjectionProofResolution(
        source: String,
        result: String,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        liveSurface: SuggestionSurfaceState?,
        proofResolution: GoogleDocsInjectionProofResolution?,
        proofRenewalAttempted: Bool,
        proofRenewalTrigger: String
    ) {
        #if DEBUG
        GoogleDocsSurfaceDiagnostics.recordInjectionProofResolution(
            source: source,
            result: result,
            currentProof: surfaceProof,
            renderedProof: renderedSurfaceProof,
            liveSurface: liveSurface,
            appBundleId: "com.apple.Safari",
            browserKind: "safari",
            additionalFields: proofDiagnosticFields(
                proofResolution: proofResolution,
                proofRenewalAttempted: proofRenewalAttempted,
                proofRenewalTrigger: proofRenewalTrigger
            )
        )
        #else
        _ = source
        _ = result
        _ = surfaceProof
        _ = renderedSurfaceProof
        _ = liveSurface
        _ = proofResolution
        _ = proofRenewalAttempted
        _ = proofRenewalTrigger
        #endif
    }

    private func proofDiagnosticFields(
        proofResolution: GoogleDocsInjectionProofResolution? = nil,
        pasteSettlementAttempted: Bool? = nil,
        proofRenewalAttempted: Bool? = nil,
        proofRenewalTrigger: String? = nil,
        proofRenewalResult: String? = nil,
        settlementPollCount: Int? = nil
    ) -> [String: String] {
        #if DEBUG
        var fields = proofResolution?.diagnosticFields ?? [:]
        if let pasteSettlementAttempted {
            fields["pasteSettlementAttempted"] = String(
                pasteSettlementAttempted
            )
        }
        if let proofRenewalAttempted {
            fields["proofRenewalAttempted"] = String(
                proofRenewalAttempted
            )
        }
        if let proofRenewalTrigger {
            fields["proofRenewalTrigger"] = proofRenewalTrigger
        }
        if let proofRenewalResult {
            fields["proofRenewalResult"] = proofRenewalResult
        }
        if let settlementPollCount {
            fields["pasteSettlementPollCount"] = String(
                settlementPollCount
            )
        }
        return fields
        #else
        _ = proofResolution
        _ = pasteSettlementAttempted
        _ = proofRenewalAttempted
        _ = proofRenewalTrigger
        _ = proofRenewalResult
        _ = settlementPollCount
        return [:]
        #endif
    }

    private func recordPasteProof(
        result: String,
        reason: String,
        text: String = "",
        textLength: Int,
        surfaceID: String,
        beforePlacement: SuggestionPlacement?,
        afterPlacement: SuggestionPlacement?
    ) {
        GoogleDocsSurfaceDiagnostics.recordSafariPasteProof(
            result: result,
            reason: reason,
            text: text,
            textLength: textLength,
            surfaceID: surfaceID,
            beforePlacement: beforePlacement,
            afterPlacement: afterPlacement
        )
    }
}
