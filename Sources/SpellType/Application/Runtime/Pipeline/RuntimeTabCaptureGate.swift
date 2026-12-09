import Darwin
import Foundation
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff

public struct RuntimeCapturedTabAcceptance: Sendable {
    public let acceptanceEpoch: UInt64
    public let acceptanceToken: SuggestionAcceptanceToken

    public init(
        acceptanceEpoch: UInt64,
        acceptanceToken: SuggestionAcceptanceToken
    ) {
        self.acceptanceEpoch = acceptanceEpoch
        self.acceptanceToken = acceptanceToken
    }
}

public struct RuntimeCapturedTabRoute: Equatable, Sendable {
    public let publisherID: String
    public let targetProcessIdentifier: pid_t?

    public init(
        publisherID: String,
        targetProcessIdentifier: pid_t?
    ) {
        self.publisherID = publisherID
        self.targetProcessIdentifier =
            targetProcessIdentifier
    }
}

private extension KeyboardEventReplayDelivery {
    var withoutSemanticKeyDown: KeyboardEventReplayDelivery {
        KeyboardEventReplayDelivery(
            replay: replay,
            destination: destination,
            hostTextMutationGeneration: hostTextMutationGeneration
        )
    }
}

private extension RuntimeOrderedInputDelivery {
    var withoutSemanticKeyDowns: RuntimeOrderedInputDelivery? {
        switch self {
        case .replayKeyboard(let deliveries):
            return .replayKeyboard(deliveries.map(\.withoutSemanticKeyDown))
        case .replayPointer(let replay):
            return .replayPointer(replay)
        case .emitCapturedTab:
            return nil
        }
    }

    var semanticKeyDowns: [KeystrokeEvent] {
        switch self {
        case .replayKeyboard(let deliveries):
            return deliveries.compactMap(\.semanticKeyDownToEmit)
        case .emitCapturedTab(let event):
            return [event]
        case .replayPointer:
            return []
        }
    }
}

fileprivate enum RuntimeBufferedPlainTabTarget: Sendable {
    /// The physical Tab arrived while a prior acceptance/output barrier still
    /// owned the screen. It may bind only to the next physical display commit.
    case futureSuccessor
    /// The physical Tab was pressed against this exact already-visible offer.
    /// A logical proof update may change readiness, but never authorization.
    case exact(SuggestionAcceptanceCaptureContract)
}

public struct RuntimeBufferedPlainTabRepeat: Sendable {
    public let event: KeystrokeEvent
    public let gestureID: KeyboardGestureID
    public let acceptanceEpoch: UInt64
    fileprivate var target: RuntimeBufferedPlainTabTarget
    fileprivate var hostReplayGestureID: KeyboardGestureID?

    public var isAutorepeat: Bool {
        event.isAutorepeat
    }

    public var acceptanceToken: SuggestionAcceptanceToken? {
        guard case .exact(let capture) = target else { return nil }
        return capture.token
    }

    fileprivate var dispatchReadiness:
        SuggestionAcceptanceDispatchReadiness? {
        guard case .exact(let capture) = target else { return nil }
        return capture.dispatchReadiness
    }

    public init(
        event: KeystrokeEvent,
        gestureID: KeyboardGestureID,
        acceptanceEpoch: UInt64
    ) {
        self.event = event
        self.gestureID = gestureID
        self.acceptanceEpoch = acceptanceEpoch
        self.target = .futureSuccessor
        self.hostReplayGestureID = gestureID
    }

    fileprivate init(
        event: KeystrokeEvent,
        gestureID: KeyboardGestureID,
        acceptanceEpoch: UInt64,
        exactCapture: SuggestionAcceptanceCaptureContract
    ) {
        self.event = event
        self.gestureID = gestureID
        self.acceptanceEpoch = acceptanceEpoch
        self.target = .exact(exactCapture)
        self.hostReplayGestureID = gestureID
    }

    fileprivate mutating func bindFutureSuccessor(
        to capture: SuggestionAcceptanceCaptureContract
    ) -> Bool {
        guard case .futureSuccessor = target else { return false }
        target = .exact(capture)
        return true
    }

    fileprivate mutating func updateExactReadiness(
        from capture: SuggestionAcceptanceCaptureContract
    ) -> Bool {
        guard case .exact(let current) = target,
              current.token == capture.token else {
            return false
        }
        target = .exact(capture)
        return true
    }
}

public enum RuntimeOrderedInputDelivery: Sendable {
    case replayKeyboard([KeyboardEventReplayDelivery])
    case replayPointer(PointerEventReplay)
    case emitCapturedTab(KeystrokeEvent)
}

public enum RuntimeOrderedInputResetReason: String, Sendable {
    case capacityExceeded = "orderedInputCapacityExceeded"
    case deliveryFailed = "orderedInputDeliveryFailed"
    case physicalSuggestionOwnerUnavailable =
        "physicalSuggestionOwnerUnavailable"
    case replayUnavailable = "orderedInputReplayUnavailable"
}

/// One exact asynchronous operation that must settle before retained physical
/// input may resume. Clearing an obsolete ghost is a visual transaction, not a
/// semantic runtime reset; keeping the two cases typed prevents a normal
/// Tab-followed-by-input gesture from destroying AutoComplete's reversible
/// acceptance state.
public enum RuntimeOrderedInputBarrierResolutionRequest: Sendable {
    case runtimeReset(RuntimeOrderedInputResetReason)
    case physicalSuggestionClear(publisherID: String)
}

public struct RuntimeOrderedInputBarrierResolution: Sendable {
    public let identifier: UInt64
    public let request: RuntimeOrderedInputBarrierResolutionRequest

    fileprivate init(
        identifier: UInt64,
        request: RuntimeOrderedInputBarrierResolutionRequest
    ) {
        self.identifier = identifier
        self.request = request
    }
}

/// Identifies one installed input-pipeline lifetime at the synchronous event
/// capture boundary. A callback from an older tap may finish late, but it may
/// not read or mutate the replacement pipeline's autocomplete state.
public struct RuntimeInputCaptureLease: Sendable {
    fileprivate let generation: UInt64
}

enum RuntimeOrderedInputInvalidationPolicy {
    static func deliveryInvalidatesPhysicalSuggestion(
        _ delivery: RuntimeOrderedInputDelivery,
        keyboardInvalidationFlags: [Bool]?
    ) -> Bool {
        switch delivery {
        case .replayKeyboard(let deliveries):
            guard let keyboardInvalidationFlags,
                  keyboardInvalidationFlags.count == deliveries.count else {
                // Missing provenance is unsafe to treat as inert. Every normal
                // keyboard work item carries one flag per delivery.
                return true
            }
            return keyboardInvalidationFlags.contains(true)
        case .replayPointer:
            return true
        case .emitCapturedTab:
            return false
        }
    }
}

public final class RuntimeTabCaptureGate: @unchecked Sendable {
    private static let maxBufferedPlainTabRepeatCount = 2
    private static let maxOrderedInputCount = 8

    struct AcceptanceEpochCurrentnessRegistration: Hashable, Sendable {
        fileprivate let id: UInt64
    }

    private struct SwallowedTabDiagnostic: Sendable {
        let appBundleId: String?
        let fields: [String: String]
    }

    #if DEBUG
    private enum SwallowedTabReason: String {
        case awaitingAcceptedDraftProof
        case bufferedAutocompleteRepeat
        case protectedAutocompleteAutorepeat
        case autocompleteRepeatCapacityExceeded
        case orderedHostInput
        case queuedAutocompleteSuccessor
        case waitingForCaptureStateChange
    }

    private struct AcceptanceDiagnosticScope: Sendable {
        let appBundleId: String
        let surfaceID: String
        let displayID: UInt64
        let revisionId: UInt64
        let nextAcceptedUnitCount: Int
        let acceptanceEpoch: UInt64
    }
    #endif

    private struct CapturedTab: Equatable {
        let gestureID: KeyboardGestureID
        let eventTargetProcessIdentifier: pid_t?
        let activeTargetProcessIdentifier: pid_t?
        let keyCode: UInt16
        let timestamp: CFAbsoluteTime
        let sourceTimestampUptimeNanoseconds: UInt64?
        let acceptanceEpoch: UInt64
        let acceptanceToken: SuggestionAcceptanceToken

        init(
            _ event: KeystrokeEvent,
            gestureID: KeyboardGestureID,
            activeTargetProcessIdentifier: pid_t?,
            acceptanceEpoch: UInt64,
            acceptanceToken: SuggestionAcceptanceToken
        ) {
            self.gestureID = gestureID
            self.eventTargetProcessIdentifier = event.targetProcessIdentifier
            self.activeTargetProcessIdentifier = activeTargetProcessIdentifier
            self.keyCode = event.keyCode
            self.timestamp = event.timestamp
            self.sourceTimestampUptimeNanoseconds = event.sourceTimestampUptimeNanoseconds
            self.acceptanceEpoch = acceptanceEpoch
            self.acceptanceToken = acceptanceToken
        }

        var runtimeTargetProcessIdentifier: pid_t? {
            eventTargetProcessIdentifier ?? activeTargetProcessIdentifier
        }

        func matches(_ event: KeystrokeEvent) -> Bool {
            targetMatches(event) &&
                keyCode == event.keyCode &&
                timestamp == event.timestamp &&
                sourceTimestampUptimeNanoseconds == event.sourceTimestampUptimeNanoseconds
        }

        private func targetMatches(_ event: KeystrokeEvent) -> Bool {
            if eventTargetProcessIdentifier == event.targetProcessIdentifier {
                return true
            }
            return eventTargetProcessIdentifier == nil &&
                activeTargetProcessIdentifier == event.targetProcessIdentifier
        }
    }

    private struct OrderedMutationIdentity: Hashable {
        let targetProcessIdentifier: pid_t?
        let keyCode: UInt16
        let timestamp: CFAbsoluteTime
        let sourceTimestampUptimeNanoseconds: UInt64?

        init(_ event: KeystrokeEvent) {
            self.targetProcessIdentifier = event.targetProcessIdentifier
            self.keyCode = event.keyCode
            self.timestamp = event.timestamp
            self.sourceTimestampUptimeNanoseconds = event.sourceTimestampUptimeNanoseconds
        }

        func matches(_ event: KeystrokeEvent) -> Bool {
            targetProcessIdentifier == event.targetProcessIdentifier &&
                keyCode == event.keyCode &&
                timestamp == event.timestamp &&
                sourceTimestampUptimeNanoseconds == event.sourceTimestampUptimeNanoseconds
        }
    }

    private enum OrderedKeyboardIntentPurpose: Sendable {
        case hostReplay
        case queuedAutocompleteTab
        case pendingAutocomplete
    }

    private struct OrderedKeyboardIntent: Sendable {
        let gestureID: KeyboardGestureID
        var delivery: KeyboardEventReplayDelivery
        var purpose: OrderedKeyboardIntentPurpose
        let invalidatesPhysicalSuggestion: Bool
    }

    private enum ConsumedKeyboardGestureMode: Sendable {
        case hostReplay
        case queuedAutocompleteTab
        case pendingAutocomplete
        case discardThroughKeyUp
    }

    private struct ConsumedKeyboardGesture: Sendable {
        let destination: KeyboardReplayDestination
        var mode: ConsumedKeyboardGestureMode
        var emitsSemanticKeyDowns: Bool
        let invalidatesPhysicalSuggestion: Bool
        var isClosed: Bool
    }

    private enum OrderedInputIntent {
        case keyboard(OrderedKeyboardIntent)
        case pointer(PointerEventReplay)
    }

    private struct OrderedDeliveryWork: Sendable {
        let delivery: RuntimeOrderedInputDelivery
        let authorizationProvider:
            (@Sendable () -> EventPostReplayAuthorization?)?
        let handler: @Sendable (
            RuntimeOrderedInputDelivery,
            EventPostReplayAuthorization?
        ) -> Bool
        let semanticGeneration: UInt64
        let terminalFallback: RuntimeOrderedInputDelivery?
        let keyboardInvalidationFlags: [Bool]?

        init(
            delivery: RuntimeOrderedInputDelivery,
            authorizationProvider:
                (@Sendable () -> EventPostReplayAuthorization?)?,
            handler: @escaping @Sendable (
                RuntimeOrderedInputDelivery,
                EventPostReplayAuthorization?
            ) -> Bool,
            semanticGeneration: UInt64,
            terminalFallback: RuntimeOrderedInputDelivery?,
            keyboardInvalidationFlags: [Bool]? = nil
        ) {
            self.delivery = delivery
            self.authorizationProvider = authorizationProvider
            self.handler = handler
            self.semanticGeneration = semanticGeneration
            self.terminalFallback = terminalFallback
            self.keyboardInvalidationFlags = keyboardInvalidationFlags
        }
    }

    private let lock = NSLock()
    private let orderedDeliveryQueue = DispatchQueue(
        label: "com.spelltype.ordered-input-delivery",
        qos: .userInteractive
    )
    private let pasteboardLeaseLock = NSLock()
    /// The runtime adapter currently authorized to publish logical acceptance
    /// state into this app-global gate.
    private var activePublisherID: String?
    /// The adapter whose overlay is physically visible. This can briefly differ
    /// from `activePublisherID` while retired adapter teardown clears its own
    /// panel after a route transition.
    private var physicalDisplayPublisherID: String?
    private var targetProcessIdentifier: pid_t?
    private var visibleAcceptanceCapture: SuggestionAcceptanceCaptureContract?
    private var deferredVisibleAcceptanceCapture:
        SuggestionAcceptanceCaptureContract?
    private var shouldSwallowPlainTabsUntilCaptureStateChanges = false
    private var shouldReleaseSwallowWhenCapturedTabsDrain = false
    private var capturedTabs: [CapturedTab] = []
    private var capturedAcceptanceInFlight = false
    private var capturedAcceptanceToken: SuggestionAcceptanceToken?
    private var capturedAcceptanceWasPosted = false
    private var capturedAcceptanceGestureID: KeyboardGestureID?
    private var claimedBufferedPlainTabRepeat: RuntimeBufferedPlainTabRepeat?
    private var claimedBufferedAcceptanceWasPosted = false
    private var bufferedPlainTabRepeats: [RuntimeBufferedPlainTabRepeat] = []
    private var orderedInputIntents: [OrderedInputIntent] = []
    private var consumedKeyboardGestures:
        [KeyboardGestureID: ConsumedKeyboardGesture] = [:]
    private var orderedMutationIdentitiesInFlight: [OrderedMutationIdentity] = []
    private var prefixPreservingMutationIdentitiesInFlight = Set<OrderedMutationIdentity>()
    private var capturedSemanticIdentitiesAwaitingProcessing = Set<OrderedMutationIdentity>()
    private var invalidatedOrderedMutationIdentities = Set<OrderedMutationIdentity>()
    private var orderedInputDeliveryHandler:
        (@Sendable (
            RuntimeOrderedInputDelivery,
            EventPostReplayAuthorization?
        ) -> Bool)?
    private var orderedInputReplayAuthorizationProvider:
        (@Sendable () -> EventPostReplayAuthorization?)?
    private var orderedInputBarrierResolutionHandler:
        (@Sendable (RuntimeOrderedInputBarrierResolution) -> Void)?
    private var pendingOrderedDeliveryWork: [OrderedDeliveryWork] = []
    private var orderedDeliveryInFlight = false
    private var orderedPhysicalInvalidationInFlight = false
    private var acceptancePostInProgress = false
    private var orderedDeliveryRecoveryBlocked = false
    private var orderedDeliveryRetryScheduled = false
    private var orderedDeliveryConsecutiveFailureCount = 0
    private var pendingOrderedInputBarrierResolution:
        RuntimeOrderedInputBarrierResolutionRequest?
    private var activeOrderedInputBarrierResolutionIdentifier: UInt64?
    private var nextOrderedInputBarrierResolutionIdentifier: UInt64 = 1
    private var inputCaptureGeneration: UInt64 = 1
    private var semanticDeliveryGeneration: UInt64 = 1
    /// A stopped semantic consumer must never receive a retained replay after
    /// its mutation generation has been reconciled. Raw host replay remains
    /// authorized; semantic emission resumes only when the replacement input
    /// pipeline installs its delivery handler.
    private var semanticDeliveryIsTerminalizedForStoppedPipeline = false
    private var waitingForProtectedPasteboardLease = false
    private var waitingForAcceptanceResolution = false
    private var holdsRevokedPlainTabsUntilAcceptanceResolution = false
    private var canBufferPlainTabRepeat = false
    private var requiresExplicitTargetAfterDeferredMismatch = false
    private var acceptanceEpoch: UInt64 = 1
    private var nextAcceptanceEpochCurrentnessRegistrationID: UInt64 = 0
    private var acceptanceEpochCurrentnessInvalidations:
        [UInt64: SuggestionAcceptanceCurrentnessInvalidation] = [:]
    #if DEBUG
    private var acceptanceDiagnosticScope: AcceptanceDiagnosticScope?
    #endif
    private var physicalDisplayGeneration: UInt64 = 1
    private var isPhysicalSuggestionVisible = false
    private var nextProtectedPasteboardLeaseID: UInt64 = 0
    private var protectedPasteboardLeaseIDs = Set<UInt64>()

    public init() {}

    /// Transfers the app-global acceptance contract to one routed adapter.
    ///
    /// Route ownership changes synchronously on MainActor, before the new
    /// adapter can handle input. Retired pipelines may still finish clearing
    /// their own physical overlay, but their later logical updates are ignored.
    @MainActor
    public func activatePublisher(_ publisherID: String?) {
        lock.lock()
        guard activePublisherID != publisherID else {
            lock.unlock()
            return
        }
        activePublisherID = publisherID
        clearLocked()
    }

    public func isPublisherActive(_ publisherID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activePublisherID == publisherID
    }

    @discardableResult
    public func setOrderedInputDeliveryHandler(
        authorizationProvider:
            (@Sendable () -> EventPostReplayAuthorization?)?,
        _ handler: (@Sendable (
            RuntimeOrderedInputDelivery,
            EventPostReplayAuthorization?
        ) -> Bool)?,
        onBarrierResolution:
            (@Sendable (RuntimeOrderedInputBarrierResolution) -> Void)? = nil
    ) -> RuntimeInputCaptureLease {
        lock.lock()
        if handler != nil {
            advanceInputCaptureGenerationLocked()
            semanticDeliveryIsTerminalizedForStoppedPipeline = false
        }
        let captureLease = RuntimeInputCaptureLease(
            generation: inputCaptureGeneration
        )
        orderedInputDeliveryHandler = handler
        orderedInputReplayAuthorizationProvider =
            authorizationProvider
        orderedInputBarrierResolutionHandler = onBarrierResolution
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        return captureLease
    }

    /// Ends semantic ownership for the current input-pipeline lifetime without
    /// dropping physical input.
    ///
    /// Existing queued work is invalidated onto its terminal fallback. Genuine
    /// host input remains raw host replay without a semantic key-down, while a
    /// Tab already captured as autocomplete intent is terminally consumed and
    /// can never become indentation or focus navigation in the replacement
    /// pipeline. Open host gestures keep their raw-only rule for later phases.
    /// This must run before HostTextMutationCaptureFence reconciles runtime
    /// resolution for the stopped pipeline.
    public func terminalizeSemanticInputForPipelineStop() {
        lock.lock()
        advanceInputCaptureGenerationLocked()
        semanticDeliveryIsTerminalizedForStoppedPipeline = true
        terminalizeKeyboardInputForBoundaryLocked()
        orderedInputIntents = orderedInputIntents.map { intent in
            guard case .keyboard(var keyboard) = intent else {
                return intent
            }
            keyboard.purpose = .hostReplay
            keyboard.delivery =
                keyboard.delivery.withoutSemanticKeyDown
            return .keyboard(keyboard)
        }
        for (gestureID, var gesture) in consumedKeyboardGestures {
            switch gesture.mode {
            case .discardThroughKeyUp:
                break
            case .hostReplay,
                 .queuedAutocompleteTab,
                 .pendingAutocomplete:
                gesture.mode = .hostReplay
            }
            gesture.emitsSemanticKeyDowns = false
            consumedKeyboardGestures[gestureID] = gesture
        }
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
    }

    @discardableResult
    public func updateTarget(
        processIdentifier: pid_t?,
        publisherID: String
    ) -> Bool {
        lock.lock()
        guard activePublisherID == publisherID else {
            lock.unlock()
            return false
        }
        if targetProcessIdentifier != processIdentifier {
            let protectsStillVisibleGhost = isPhysicalSuggestionVisible
            if protectsStillVisibleGhost {
                shouldSwallowPlainTabsUntilCaptureStateChanges = true
                waitingForAcceptanceResolution = true
                holdsRevokedPlainTabsUntilAcceptanceResolution = true
            }
            flushQueuedTextBeforeBoundaryLocked()
            advanceAcceptanceEpochLocked()
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = protectsStillVisibleGhost
            shouldReleaseSwallowWhenCapturedTabsDrain = false
            capturedTabs.removeAll()
            capturedAcceptanceInFlight = false
            capturedAcceptanceToken = nil
            capturedAcceptanceWasPosted = false
            capturedAcceptanceGestureID = nil
            claimedBufferedPlainTabRepeat = nil
            claimedBufferedAcceptanceWasPosted = false
            bufferedPlainTabRepeats.removeAll()
            orderedMutationIdentitiesInFlight.removeAll()
            prefixPreservingMutationIdentitiesInFlight.removeAll()
            canBufferPlainTabRepeat = false
            waitingForAcceptanceResolution = protectsStillVisibleGhost
            holdsRevokedPlainTabsUntilAcceptanceResolution = protectsStillVisibleGhost
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        }
        requiresExplicitTargetAfterDeferredMismatch = false
        targetProcessIdentifier = processIdentifier
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        return true
    }

    public func setVisibleAcceptanceAvailable(
        _ acceptanceCapture: SuggestionAcceptanceCaptureContract?,
        diagnosticAppBundleId: String? = nil
    ) {
        lock.lock()
        // A logical session update cannot prove that a revoked physical ghost
        // was cleared or safely repositioned. Only an atomic physical `.empty`
        // or `.visible` commit may release this hold and authorize Tab again.
        if preservesPhysicalInvalidationHold {
            #if !DEBUG
            _ = diagnosticAppBundleId
            #endif
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
            waitingForAcceptanceResolution = true
            canBufferPlainTabRepeat = false
            finishLockedAndPerformPendingDelivery()
            return
        }
        #if DEBUG
        if let acceptanceCapture,
           let diagnosticAppBundleId {
            updateAcceptanceDiagnosticScopeLocked(
                acceptanceCapture.token,
                appBundleId: diagnosticAppBundleId
            )
        }
        #else
        _ = diagnosticAppBundleId
        #endif
        let isAvailable = acceptanceCapture != nil
        waitingForAcceptanceResolution = false
        holdsRevokedPlainTabsUntilAcceptanceResolution = false
        let hasBufferedPlainTabRepeat = claimedBufferedPlainTabRepeat != nil ||
            !bufferedPlainTabRepeats.isEmpty
        let hasOrderedMutationInFlight = !orderedMutationIdentitiesInFlight.isEmpty
        if let acceptanceCapture,
           capturedAcceptanceInFlight || !capturedTabs.isEmpty ||
               hasBufferedPlainTabRepeat || hasOrderedMutationInFlight {
            visibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
            if hasOrderedMutationInFlight {
                deferredVisibleAcceptanceCapture = acceptanceCapture
                canBufferPlainTabRepeat = false
            } else if capturedAcceptanceInFlight || !capturedTabs.isEmpty {
                deferredVisibleAcceptanceCapture = acceptanceCapture
            } else if claimedBufferedPlainTabRepeat != nil {
                // The claimed head is already bound to the display it is
                // accepting. A newly available token belongs to the next
                // swallowed repeat, or becomes the next physical Tab token.
                if !bufferedPlainTabRepeats.isEmpty {
                    if bufferedPlainTabRepeats[0].bindFutureSuccessor(
                        to: acceptanceCapture
                    ) {
                        deferredVisibleAcceptanceCapture = nil
                    } else {
                        deferredVisibleAcceptanceCapture = acceptanceCapture
                    }
                } else {
                    deferredVisibleAcceptanceCapture = acceptanceCapture
                }
                canBufferPlainTabRepeat = canBufferPlainTabRepeat &&
                    canBufferAnotherPlainTabRepeat
            } else if hasBufferedPlainTabRepeat {
                // Logical availability may prove settlement for an exact offer,
                // but it may never retarget a physical Tab or bind a future
                // successor before the matching physical display commit.
                if bufferedPlainTabRepeats[0].updateExactReadiness(
                    from: acceptanceCapture
                ) {
                    deferredVisibleAcceptanceCapture = nil
                    waitingForAcceptanceResolution =
                        acceptanceCapture.dispatchReadiness != .ready
                } else if case .exact =
                            bufferedPlainTabRepeats[0].target {
                    consumeBufferedAutocompleteIntentsLocked()
                    waitingForAcceptanceResolution = true
                } else {
                    waitingForAcceptanceResolution = true
                }
                canBufferPlainTabRepeat = canBufferPlainTabRepeat &&
                    canBufferAnotherPlainTabRepeat
            }
        } else {
            visibleAcceptanceCapture = acceptanceCapture
            deferredVisibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = false
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
            waitingForAcceptanceResolution = false
        }
        if !isAvailable {
            consumeAutocompleteGesturesLocked()
            terminalizeKeyboardInputForBoundaryLocked()
            capturedTabs.removeAll()
            capturedAcceptanceInFlight = false
            capturedAcceptanceToken = nil
            capturedAcceptanceWasPosted = false
            capturedAcceptanceGestureID = nil
            claimedBufferedPlainTabRepeat = nil
            claimedBufferedAcceptanceWasPosted = false
            bufferedPlainTabRepeats.removeAll()
            canBufferPlainTabRepeat = false
            requiresExplicitTargetAfterDeferredMismatch = false
            deferredVisibleAcceptanceCapture = nil
            #if DEBUG
            acceptanceDiagnosticScope = nil
            #endif
        }
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
    }

    /// Settles readiness only for the immutable acceptance token that already
    /// owns the physical offer. Unlike general availability publication, a
    /// stale or different token is a no-op: it cannot replace newer capture
    /// state or consume a different buffered gesture.
    @discardableResult
    public func settleExactPhysicalAcceptance(
        _ acceptanceCapture: SuggestionAcceptanceCaptureContract,
        diagnosticAppBundleId: String? = nil
    ) -> Bool {
        lock.lock()
        guard acceptanceCapture.dispatchReadiness == .ready else {
            lock.unlock()
            return false
        }

        let settlementTarget: String?
        if !bufferedPlainTabRepeats.isEmpty {
            if bufferedPlainTabRepeats[0].updateExactReadiness(
                from: acceptanceCapture
            ) {
                waitingForAcceptanceResolution = false
                shouldSwallowPlainTabsUntilCaptureStateChanges = true
                shouldReleaseSwallowWhenCapturedTabsDrain =
                    hasOrderedInputBarrier
                settlementTarget = "bufferedExactHead"
            } else {
                settlementTarget = nil
            }
        } else if visibleAcceptanceCapture?.token ==
                    acceptanceCapture.token {
            visibleAcceptanceCapture = acceptanceCapture
            waitingForAcceptanceResolution = false
            holdsRevokedPlainTabsUntilAcceptanceResolution = false
            shouldSwallowPlainTabsUntilCaptureStateChanges = false
            shouldReleaseSwallowWhenCapturedTabsDrain =
                hasOrderedInputBarrier
            settlementTarget = "visibleExactCapture"
        } else if deferredVisibleAcceptanceCapture?.token ==
                    acceptanceCapture.token {
            deferredVisibleAcceptanceCapture = acceptanceCapture
            settlementTarget = "deferredExactCapture"
        } else {
            settlementTarget = nil
        }

        guard let settlementTarget else {
            lock.unlock()
            #if DEBUG
            recordExactPhysicalAcceptanceSettlement(
                acceptanceCapture,
                appBundleId: diagnosticAppBundleId,
                outcome: "ignored",
                target: "noExactTokenMatch"
            )
            #endif
            return false
        }
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        #if DEBUG
        recordExactPhysicalAcceptanceSettlement(
            acceptanceCapture,
            appBundleId: diagnosticAppBundleId,
            outcome: "settled",
            target: settlementTarget
        )
        #endif
        return true
    }

    @discardableResult
    public func clearVisibleAcceptance(
        captureLease: RuntimeInputCaptureLease? = nil,
        publisherID: String? = nil
    ) -> Bool {
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease),
              publisherID == nil ||
                activePublisherID == publisherID else {
            lock.unlock()
            return false
        }
        let protectsStillVisibleGhost = isPhysicalSuggestionVisible
        if protectsStillVisibleGhost {
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            waitingForAcceptanceResolution = true
            holdsRevokedPlainTabsUntilAcceptanceResolution = true
        }
        flushQueuedTextBeforeBoundaryLocked()
        advanceAcceptanceEpochLocked()
        visibleAcceptanceCapture = nil
        deferredVisibleAcceptanceCapture = nil
        shouldSwallowPlainTabsUntilCaptureStateChanges = protectsStillVisibleGhost
        shouldReleaseSwallowWhenCapturedTabsDrain = false
        capturedTabs.removeAll()
        capturedAcceptanceInFlight = false
        capturedAcceptanceToken = nil
        capturedAcceptanceWasPosted = false
        capturedAcceptanceGestureID = nil
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        orderedMutationIdentitiesInFlight.removeAll()
        prefixPreservingMutationIdentitiesInFlight.removeAll()
        canBufferPlainTabRepeat = false
        waitingForAcceptanceResolution = protectsStillVisibleGhost
        holdsRevokedPlainTabsUntilAcceptanceResolution = protectsStillVisibleGhost
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        requiresExplicitTargetAfterDeferredMismatch = false
        finishLockedAndPerformPendingDelivery()
        return true
    }

    public func noteDeferredFrontmostMismatch() {
        lock.lock()
        requiresExplicitTargetAfterDeferredMismatch = true
        lock.unlock()
    }

    public var hasCapturedOrBufferedTab: Bool {
        lock.lock()
        defer { lock.unlock() }
        return hasCapturedOrBufferedTabState
    }

    /// True while a claimed/captured acceptance transaction owns the current
    /// physical offer, or when live host proof has made an exact buffered Tab
    /// ready against that offer. Future or still-unproven buffered intent
    /// remains nonblocking because the next physical commit may be what binds
    /// or settles it.
    public var requiresPhysicalDisplayDeferral: Bool {
        lock.lock()
        defer { lock.unlock() }
        return (capturedAcceptanceInFlight && !capturedAcceptanceWasPosted) ||
            (claimedBufferedPlainTabRepeat != nil &&
                !claimedBufferedAcceptanceWasPosted) ||
            !capturedTabs.isEmpty ||
            hasReadyExactBufferedPlainTabRepeat
    }

    /// True only when an exact autocomplete transaction is guaranteed to
    /// complete against this immutable physical offer. Visibility or deferred
    /// capture state alone is not ownership: another input barrier can defer a
    /// render while no Tab completion exists to wake the retry.
    public func hasExactPhysicalAcceptanceOwner(
        for token: SuggestionAcceptanceToken
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if capturedAcceptanceInFlight,
           capturedAcceptanceToken == token {
            return true
        }
        if capturedTabs.contains(where: {
            $0.acceptanceToken == token
        }) {
            return true
        }
        if claimedBufferedPlainTabRepeat?.acceptanceToken == token {
            return true
        }
        guard let bufferedHead = bufferedPlainTabRepeats.first,
              case .exact(let capture) = bufferedHead.target else {
            return false
        }
        return capture.token == token &&
            capture.dispatchReadiness == .ready
    }

    /// True while a host text mutation is ahead of any replacement ghost.
    /// Chrome Docs uses this only to defer the physical swap until semantic
    /// processing has resolved; it does not broaden Tab-acceptance deferral.
    public var hasOrderedTextMutationInFlight: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !orderedMutationIdentitiesInFlight.isEmpty
    }

    public var hasBufferedPlainTabRepeat: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !bufferedPlainTabRepeats.isEmpty
    }

    public func hasVisibleAcceptance(for processIdentifier: pid_t?) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard let processIdentifier else {
            return false
        }
        return visibleAcceptanceCapture != nil && targetProcessIdentifier == processIdentifier
    }

    /// Returns the exact process protected by a physically visible suggestion
    /// or an acceptance transaction that began against it. Periodic runtime
    /// validation can use this event-target proof when macOS reports an
    /// indeterminate system frontmost application.
    public var acceptanceProtectedTargetProcessIdentifier: pid_t? {
        lock.lock()
        defer { lock.unlock() }

        guard visibleAcceptanceCapture != nil ||
                isPhysicalSuggestionVisible ||
                hasCapturedOrBufferedTabState ||
                acceptancePostInProgress ||
                waitingForProtectedPasteboardLease else {
            return nil
        }
        return targetProcessIdentifier
    }

    /// Captures the exact gate state before an executor performs AX reads and
    /// prepares an off-screen overlay. The later physical swap is accepted only
    /// if no input or visibility boundary changed this snapshot.
    public func capturePhysicalDisplayClaim() -> SuggestionPhysicalDisplayClaim {
        lock.lock()
        defer { lock.unlock() }
        return SuggestionPhysicalDisplayClaim(
            generation: physicalDisplayGeneration,
            acceptanceEpoch: acceptanceEpoch,
            targetProcessIdentifier: targetProcessIdentifier,
            visibleAcceptanceToken: visibleAcceptanceCapture?.token
        )
    }

    /// Performs only the final bounded panel visibility mutation while holding
    /// the physical-input lock, then publishes the matching Tab token before an
    /// event-tap callback can observe the new screen state.
    @MainActor
    public func commitPhysicalDisplayChange(
        claim: SuggestionPhysicalDisplayClaim,
        nextVisibleCapture: SuggestionAcceptanceCaptureContract?,
        publisherID: String,
        diagnosticAppBundleId: String? = nil,
        mutation: @MainActor () -> SuggestionPhysicalDisplayMutationOutcome
    ) -> SuggestionPhysicalDisplayCommitOutcome {
        lock.lock()
        if activePublisherID != publisherID {
            guard nextVisibleCapture == nil else {
                lock.unlock()
                return .rejectedClaim
            }
            // A retired adapter owns a distinct overlay instance. Let it hide
            // that panel, but mutate shared gate state only if it still owns the
            // physical display recorded by the gate.
            let outcome = mutation()
            if outcome == .empty,
               physicalDisplayPublisherID == publisherID {
                applyPhysicalEmptyLocked()
                advancePhysicalDisplayGenerationLocked()
                drainOrderedInputIfReadyLocked()
            }
            finishLockedAndPerformPendingDelivery()
            return .committed(outcome)
        }
        // A protected pasteboard lease serializes host input, not overlay
        // publication. The lease is already an ordered-input barrier, so a
        // repeat Tab cannot drain until the lease finishes; publishing the
        // successor token here lets that retained Tab bind to the next chunk.
        guard physicalDisplayGeneration == claim.generation,
              acceptanceEpoch == claim.acceptanceEpoch,
              targetProcessIdentifier == claim.targetProcessIdentifier,
              visibleAcceptanceCapture?.token == claim.visibleAcceptanceToken,
              !hasUnpostedCurrentDisplayAcceptance,
              !hasReadyExactBufferedPlainTabRepeat,
              !acceptancePostInProgress,
              orderedMutationIdentitiesInFlight.isEmpty,
              !orderedPhysicalInvalidationInFlight else {
            lock.unlock()
            return .rejectedClaim
        }
        guard canCommitDisplayForOrderedInputHead ||
                (nextVisibleCapture == nil &&
                    holdsRevokedPlainTabsUntilAcceptanceResolution) else {
            let requiresClearBeforeInputReplay = nextVisibleCapture != nil &&
                isPhysicalSuggestionVisible &&
                holdsRevokedPlainTabsUntilAcceptanceResolution
            lock.unlock()
            return requiresClearBeforeInputReplay
                ? .requiresClearBeforeInputReplay
                : .rejectedClaim
        }

        let outcome = mutation()
        switch outcome {
        case .visible:
            guard let nextVisibleCapture else {
                lock.unlock()
                return .committed(.cancelled)
            }
            #if DEBUG
            if let diagnosticAppBundleId {
                updateAcceptanceDiagnosticScopeLocked(
                    nextVisibleCapture.token,
                    appBundleId: diagnosticAppBundleId
                )
            }
            #else
            _ = diagnosticAppBundleId
            #endif
            installAtomicallyRenderedCaptureLocked(nextVisibleCapture)
            isPhysicalSuggestionVisible = true
            physicalDisplayPublisherID = publisherID

        case .empty:
            if physicalDisplayPublisherID == nil ||
                physicalDisplayPublisherID == publisherID {
                applyPhysicalEmptyLocked()
            }

        case .cancelled:
            break
        }
        if outcome != .cancelled {
            advancePhysicalDisplayGenerationLocked()
            // Publishing a token can make the FIFO-head successor Tab ready;
            // clearing can make it ready for lossless host replay. Stage that
            // work before releasing the same lock that guarded visibility.
            drainOrderedInputIfReadyLocked()
        }
        finishLockedAndPerformPendingDelivery()
        return .committed(outcome)
    }

    public func swallowPlainTabsUntilCaptureStateChanges() {
        lock.lock()
        if preservesPhysicalInvalidationHold {
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
            waitingForAcceptanceResolution = true
            canBufferPlainTabRepeat = false
            finishLockedAndPerformPendingDelivery()
            return
        }
        // If a physical ghost is still authorized, keep its exact token live
        // while a replacement render is resolving. A Tab pressed against that
        // visible ghost must be captured, not silently discarded.
        let hasStillVisibleAcceptance = visibleAcceptanceCapture != nil
        deferredVisibleAcceptanceCapture = nil
        shouldSwallowPlainTabsUntilCaptureStateChanges = !hasStillVisibleAcceptance
        shouldReleaseSwallowWhenCapturedTabsDrain = false
        waitingForAcceptanceResolution = true
        holdsRevokedPlainTabsUntilAcceptanceResolution = false
        lock.unlock()
    }

    /// Starts a replacement-render transaction atomically with Tab capture.
    /// An intent already captured against the old ghost keeps its epoch and
    /// repeat queue so the coordinator can defer physical replacement. An old
    /// token also remains live until replacement physically commits: while the
    /// user can still see that ghost, its exact Tab contract must still work.
    public func prepareReplacementAndSwallowPlainTabs() {
        lock.lock()
        if preservesPhysicalInvalidationHold {
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
            waitingForAcceptanceResolution = true
            canBufferPlainTabRepeat = false
            finishLockedAndPerformPendingDelivery()
            return
        }
        let preservesCapturedIntent = hasCapturedOrBufferedTabState
        let preservesVisibleAcceptance = visibleAcceptanceCapture != nil
        if !preservesCapturedIntent && !preservesVisibleAcceptance {
            advanceAcceptanceEpochLocked()
            deferredVisibleAcceptanceCapture = nil
        }
        shouldSwallowPlainTabsUntilCaptureStateChanges = preservesCapturedIntent
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        waitingForAcceptanceResolution = true
        holdsRevokedPlainTabsUntilAcceptanceResolution = false
        if preservesCapturedIntent {
            canBufferPlainTabRepeat = canBufferPlainTabRepeat &&
                !shouldReleaseSwallowWhenCapturedTabsDrain &&
                canBufferAnotherPlainTabRepeat
        } else {
            claimedBufferedPlainTabRepeat = nil
            claimedBufferedAcceptanceWasPosted = false
            bufferedPlainTabRepeats.removeAll()
            canBufferPlainTabRepeat = false
        }
        lock.unlock()
    }

    /// Used by physical clear transactions. The old ghost is no longer safe to
    /// accept, but can remain on screen while hide is pending. A plain Tab
    /// already captured as autocomplete intent is terminally consumed; it is
    /// never reinterpreted later as host navigation.
    public func revokeVisibleAcceptanceAndSwallowPlainTabs() {
        lock.lock()
        terminalizeKeyboardInputForBoundaryLocked()
        advanceAcceptanceEpochLocked()
        visibleAcceptanceCapture = nil
        deferredVisibleAcceptanceCapture = nil
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        canBufferPlainTabRepeat = false
        shouldSwallowPlainTabsUntilCaptureStateChanges = true
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        waitingForAcceptanceResolution = true
        holdsRevokedPlainTabsUntilAcceptanceResolution = true
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
    }

    public func allowBufferedPlainTabRepeatWhileSwallowing() {
        lock.lock()
        if shouldSwallowPlainTabsUntilCaptureStateChanges,
           canBufferAnotherPlainTabRepeat {
            canBufferPlainTabRepeat = true
        }
        lock.unlock()
    }

    /// Returns true when the physical key must be consumed and replayed after
    /// earlier captured Tab intent drains. Otherwise the host may receive it
    /// immediately.
    public func beginTextMutation(
        for capture: KeyboardEventCapture,
        captureLease: RuntimeInputCaptureLease
    ) -> Bool {
        guard let event = capture.semanticKeyDown else { return false }
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease) else {
            lock.unlock()
            return false
        }
        if hasPhysicalInputBarrier {
            guard retainKeyboardGestureLocked(
                capture,
                event: event,
                mode: .hostReplay,
                emitsSemanticKeyDowns: true,
                purpose: .hostReplay
            ) else {
                requestOrderedInputResetLocked(.replayUnavailable)
                flushQueuedTextBeforeBoundaryLocked()
                advanceAcceptanceEpochLocked()
                visibleAcceptanceCapture = nil
                deferredVisibleAcceptanceCapture = nil
                shouldSwallowPlainTabsUntilCaptureStateChanges = false
                shouldReleaseSwallowWhenCapturedTabsDrain = false
                waitingForAcceptanceResolution = false
                finishLockedAndPerformPendingDelivery()
                return false
            }
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = true
            waitingForAcceptanceResolution = true
            canBufferPlainTabRepeat = false
            _ = enforceOrderedInputCapacityLocked()
            finishLockedAndPerformPendingDelivery()
            return true
        }

        // Manual ghost consumption is a semantic Tab-order barrier, not a
        // physical typing barrier. Later ordinary text has already been ordered
        // by the serial HID callback, so let it reach the host immediately and
        // track only its semantic completion. A following Tab still waits.
        if !orderedMutationIdentitiesInFlight.isEmpty {
            let identity = OrderedMutationIdentity(event)
            let preservesPrefixChain =
                prefixPreservingMutationIdentitiesInFlight.count ==
                    orderedMutationIdentitiesInFlight.count &&
                eventCanContinueManualGhostConsumption(event)
            orderedMutationIdentitiesInFlight.append(identity)
            if preservesPrefixChain {
                prefixPreservingMutationIdentitiesInFlight.insert(identity)
            }
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = true
            waitingForAcceptanceResolution = true
            canBufferPlainTabRepeat = false
            finishLockedAndPerformPendingDelivery()
            return false
        }

        let preservesPendingManualGhost: Bool
        if case .character(let text) = event.type,
           !text.isEmpty,
           event.modifiers.intersection([.command, .control]).isEmpty,
           visibleAcceptanceCapture?.token.textToInject.hasPrefix(text) == true {
            preservesPendingManualGhost = true
        } else {
            preservesPendingManualGhost = false
        }
        let protectsRevokedPhysicalGhost =
            !preservesPendingManualGhost && isPhysicalSuggestionVisible
        advanceAcceptanceEpochLocked()
        bufferedPlainTabRepeats.removeAll()
        visibleAcceptanceCapture = nil
        deferredVisibleAcceptanceCapture = nil
        shouldSwallowPlainTabsUntilCaptureStateChanges =
            preservesPendingManualGhost || protectsRevokedPhysicalGhost
        shouldReleaseSwallowWhenCapturedTabsDrain = preservesPendingManualGhost
        waitingForAcceptanceResolution =
            preservesPendingManualGhost || protectsRevokedPhysicalGhost
        holdsRevokedPlainTabsUntilAcceptanceResolution =
            protectsRevokedPhysicalGhost
        canBufferPlainTabRepeat = false
        if preservesPendingManualGhost {
            let identity = OrderedMutationIdentity(event)
            orderedMutationIdentitiesInFlight.append(identity)
            prefixPreservingMutationIdentitiesInFlight.insert(identity)
        }
        finishLockedAndPerformPendingDelivery()
        return false
    }

    /// Holds a clipboard command while SpellType owns a temporary pasteboard
    /// value. The physical command is replayed to its original process after
    /// the protected lease ends, and subsequent input remains ordered behind it.
    public func holdClipboardCommandDuringProtectedPasteboardLease(
        _ capture: KeyboardEventCapture,
        captureLease: RuntimeInputCaptureLease
    ) -> Bool {
        guard let event = capture.semanticKeyDown else { return false }
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease) else {
            lock.unlock()
            return false
        }
        pasteboardLeaseLock.lock()
        let hasProtectedPasteboardLease = !protectedPasteboardLeaseIDs.isEmpty
        pasteboardLeaseLock.unlock()

        guard hasProtectedPasteboardLease else {
            finishLockedAndPerformPendingDelivery()
            return false
        }
        guard retainKeyboardGestureLocked(
            capture,
            event: event,
            mode: .hostReplay,
            emitsSemanticKeyDowns: event.requiresRuntimeTextMutationRefresh,
            purpose: .hostReplay,
            invalidatesPhysicalSuggestion:
                event.invalidatesSuggestionAcceptability
        ) else {
            advanceAcceptanceEpochLocked()
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
            requestOrderedInputResetLocked(.replayUnavailable)
            finishLockedAndPerformPendingDelivery()
            return false
        }

        let preservesEarlierAcceptance = hasUnpostedAcceptancePhysicalBarrier ||
            acceptancePostInProgress
        if !preservesEarlierAcceptance {
            advanceAcceptanceEpochLocked()
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
        }
        shouldSwallowPlainTabsUntilCaptureStateChanges = true
        shouldReleaseSwallowWhenCapturedTabsDrain = true
        waitingForAcceptanceResolution = true
        waitingForProtectedPasteboardLease = true
        canBufferPlainTabRepeat = false
        finishLockedAndPerformPendingDelivery()
        return true
    }

    /// Holds a non-Tab key behind an already ordered physical input batch.
    /// This covers navigation and command keys as well as text so they cannot
    /// overtake a consumed clipboard command or an acceptance transaction.
    public func holdNonTabEventBehindOrderedInputIfNeeded(
        _ capture: KeyboardEventCapture,
        captureLease: RuntimeInputCaptureLease
    ) -> Bool {
        guard let event = capture.semanticKeyDown else { return false }
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease) else {
            lock.unlock()
            return false
        }
        guard hasPhysicalInputBarrier else {
            finishLockedAndPerformPendingDelivery()
            return false
        }
        if case .tab = event.type,
           isPlainTab(event),
           let eventTargetProcessIdentifier = event.targetProcessIdentifier,
           eventTargetProcessIdentifier == targetProcessIdentifier {
            finishLockedAndPerformPendingDelivery()
            return false
        }
        guard retainKeyboardGestureLocked(
            capture,
            event: event,
            mode: .hostReplay,
            emitsSemanticKeyDowns: true,
            purpose: .hostReplay
        ) else {
            requestOrderedInputResetLocked(.replayUnavailable)
            finishLockedAndPerformPendingDelivery()
            return false
        }
        shouldSwallowPlainTabsUntilCaptureStateChanges = true
        shouldReleaseSwallowWhenCapturedTabsDrain = true
        waitingForAcceptanceResolution = true
        canBufferPlainTabRepeat = false
        _ = enforceOrderedInputCapacityLocked()
        finishLockedAndPerformPendingDelivery()
        return true
    }

    /// A runtime gate transition must not let a newer physical key overtake an
    /// acceptance post, protected paste, or retained replay. Unlike the normal
    /// autocomplete path, this deliberately queues plain Tab as host input too.
    public func holdPhysicalEventBehindOrderedInputIfNeeded(
        _ capture: KeyboardEventCapture,
        captureLease: RuntimeInputCaptureLease
    ) -> Bool {
        guard let event = capture.semanticKeyDown else { return false }
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease) else {
            lock.unlock()
            return false
        }
        guard hasPhysicalInputBarrier else {
            finishLockedAndPerformPendingDelivery()
            return false
        }
        guard retainKeyboardGestureLocked(
            capture,
            event: event,
            mode: .hostReplay,
            emitsSemanticKeyDowns: false,
            purpose: .hostReplay
        ) else {
            requestOrderedInputResetLocked(.replayUnavailable)
            finishLockedAndPerformPendingDelivery()
            return false
        }
        shouldSwallowPlainTabsUntilCaptureStateChanges = true
        shouldReleaseSwallowWhenCapturedTabsDrain = true
        waitingForAcceptanceResolution = true
        canBufferPlainTabRepeat = false
        _ = enforceOrderedInputCapacityLocked()
        finishLockedAndPerformPendingDelivery()
        return true
    }

    /// Retains raw-only keyboard phases that begin while a physical FIFO is
    /// active. In particular, modifier flags and an otherwise-untracked key-up
    /// must not overtake a swallowed Tab or protected paste transaction.
    public func holdRawKeyboardEventBehindOrderedInputIfNeeded(
        _ capture: KeyboardEventCapture,
        captureLease: RuntimeInputCaptureLease
    ) -> Bool {
        guard capture.semanticKeyDown == nil else { return false }
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease) else {
            lock.unlock()
            return false
        }
        guard hasPhysicalInputBarrier else {
            finishLockedAndPerformPendingDelivery()
            return false
        }

        let destination: KeyboardReplayDestination
        if capture.replay.requiresHIDReplay {
            destination = .hidEventTap
        } else {
            if let processIdentifier = capture.replay.targetProcessIdentifier,
               processIdentifier > 0 {
                destination = .processIdentifier(processIdentifier)
            } else {
                destination = .hidEventTap
            }
        }

        let gestureID = capture.replay.gestureID
        if !capture.replay.closesGesture {
            guard consumedKeyboardGestures[gestureID] == nil else {
                finishLockedAndPerformPendingDelivery()
                return false
            }
            consumedKeyboardGestures[gestureID] = ConsumedKeyboardGesture(
                destination: destination,
                mode: .hostReplay,
                emitsSemanticKeyDowns: false,
                invalidatesPhysicalSuggestion: false,
                isClosed: false
            )
        }
        orderedInputIntents.append(.keyboard(OrderedKeyboardIntent(
            gestureID: gestureID,
            delivery: KeyboardEventReplayDelivery(
                replay: capture.replay,
                destination: destination
                ),
            purpose: .hostReplay,
            invalidatesPhysicalSuggestion: false
        )))
        shouldSwallowPlainTabsUntilCaptureStateChanges = true
        shouldReleaseSwallowWhenCapturedTabsDrain = true
        waitingForAcceptanceResolution = true
        canBufferPlainTabRepeat = false
        _ = enforceOrderedInputCapacityLocked()
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        return true
    }

    /// Consumes raw repeats and the closing key-up only when their gesture's
    /// first retained key-down was consumed. Gesture IDs are unique across tap
    /// lifetimes, so this may settle an old raw-only gesture without granting
    /// that callback access to replacement autocomplete state. Raw-only events
    /// for gestures SpellType never retained continue through unchanged.
    public func dispositionForConsumedGestureContinuation(
        _ capture: KeyboardEventCapture
    ) -> KeystrokeEventDisposition? {
        lock.lock()
        guard var gesture = consumedKeyboardGestures[capture.replay.gestureID] else {
            lock.unlock()
            return nil
        }

        let closesGesture = capture.replay.closesGesture

        switch gesture.mode {
        case .discardThroughKeyUp:
            if closesGesture {
                consumedKeyboardGestures.removeValue(
                    forKey: capture.replay.gestureID
                )
            }
            finishLockedAndPerformPendingDelivery()
            return .consumeWithoutEmit

        case .hostReplay, .queuedAutocompleteTab, .pendingAutocomplete:
            let purpose: OrderedKeyboardIntentPurpose
            switch gesture.mode {
            case .hostReplay:
                purpose = .hostReplay
            case .queuedAutocompleteTab:
                purpose = .queuedAutocompleteTab
            case .pendingAutocomplete:
                purpose = .pendingAutocomplete
            case .discardThroughKeyUp:
                // The outer switch already returned for this mode. Keep a
                // non-trapping fallback because this code runs on the HID tap.
                purpose = .hostReplay
            }
            orderedInputIntents.append(.keyboard(OrderedKeyboardIntent(
                gestureID: capture.replay.gestureID,
                delivery: KeyboardEventReplayDelivery(
                    replay: capture.replay,
                    destination: gesture.destination,
                    semanticKeyDownToEmit: gesture.emitsSemanticKeyDowns
                        ? capture.semanticKeyDown
                        : nil
                ),
                purpose: purpose,
                invalidatesPhysicalSuggestion:
                    gesture.invalidatesPhysicalSuggestion
            )))
            if closesGesture {
                gesture.isClosed = true
                if case .hostReplay = gesture.mode {
                    consumedKeyboardGestures.removeValue(
                        forKey: capture.replay.gestureID
                    )
                } else {
                    consumedKeyboardGestures[capture.replay.gestureID] = gesture
                }
            } else {
                consumedKeyboardGestures[capture.replay.gestureID] = gesture
            }
            _ = enforceOrderedInputCapacityLocked()
            drainOrderedInputIfReadyLocked()
            finishLockedAndPerformPendingDelivery()
            return .consumeWithoutEmit
        }
    }

    /// Invalidates the visible acceptance before pointer delivery. When older
    /// consumed input is pending, the mouse or scroll event joins that physical
    /// FIFO and is replayed exactly after the earlier input has posted.
    public func pointerEventDisposition(
        for replay: PointerEventReplay,
        captureLease: RuntimeInputCaptureLease
    ) -> PointerEventDisposition {
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease) else {
            lock.unlock()
            return .passThrough
        }
        if hasPhysicalInputBarrier {
            orderedInputIntents.append(.pointer(replay))
            deferredVisibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = true
            waitingForAcceptanceResolution = true
            canBufferPlainTabRepeat = false
            _ = enforceOrderedInputCapacityLocked()
            finishLockedAndPerformPendingDelivery()
            return .consume
        }

        guard replay.phase == .down || replay.phase == .scroll else {
            finishLockedAndPerformPendingDelivery()
            return .passThrough
        }

        let protectsStillVisibleGhost = isPhysicalSuggestionVisible
        terminalizeKeyboardInputForBoundaryLocked()
        advanceAcceptanceEpochLocked()
        visibleAcceptanceCapture = nil
        deferredVisibleAcceptanceCapture = nil
        shouldSwallowPlainTabsUntilCaptureStateChanges = protectsStillVisibleGhost
        shouldReleaseSwallowWhenCapturedTabsDrain = false
        capturedTabs.removeAll()
        capturedAcceptanceInFlight = false
        capturedAcceptanceToken = nil
        capturedAcceptanceWasPosted = false
        capturedAcceptanceGestureID = nil
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        canBufferPlainTabRepeat = false
        waitingForAcceptanceResolution = protectsStillVisibleGhost
        holdsRevokedPlainTabsUntilAcceptanceResolution = protectsStillVisibleGhost
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        requiresExplicitTargetAfterDeferredMismatch = false
        finishLockedAndPerformPendingDelivery()
        return .passThrough
    }

    /// Completes semantic processing for a mutation that was deliberately kept
    /// ahead of a later autocomplete Tab intent.
    @discardableResult
    public func finishOrderedTextMutation(_ event: KeystrokeEvent) -> Bool {
        lock.lock()
        let identity = OrderedMutationIdentity(event)
        let wasPrefixPreserving =
            prefixPreservingMutationIdentitiesInFlight.contains(identity)
        capturedSemanticIdentitiesAwaitingProcessing.remove(identity)
        invalidatedOrderedMutationIdentities.remove(identity)
        prefixPreservingMutationIdentitiesInFlight.remove(identity)
        guard let index = orderedMutationIdentitiesInFlight.firstIndex(
            where: { $0.matches(event) }
        ) else {
            finishLockedAndPerformPendingDelivery()
            return false
        }
        orderedMutationIdentitiesInFlight.remove(at: index)
        let shouldRetryDeferredDisplay = wasPrefixPreserving &&
            orderedMutationIdentitiesInFlight.isEmpty
        if orderedMutationIdentitiesInFlight.isEmpty,
           !hasCapturedOrBufferedTabState {
            visibleAcceptanceCapture = deferredVisibleAcceptanceCapture
            deferredVisibleAcceptanceCapture = nil
        }
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        return shouldRetryDeferredDisplay
    }

    /// Rejects a semantic event whose physical replay was already terminalized
    /// by a newer focus/visibility/runtime boundary while it waited in the input
    /// stream. The raw event has still reached its captured host destination.
    public func shouldProcessSemanticEvent(_ event: KeystrokeEvent) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return invalidatedOrderedMutationIdentities.remove(
            OrderedMutationIdentity(event)
        ) == nil
    }

    public func clear() {
        lock.lock()
        clearLocked()
    }

    private func clearLocked() {
        let protectsStillVisibleGhost = isPhysicalSuggestionVisible
        let preservesRetainedHostMutationSemantics =
            protectsStillVisibleGhost ||
            orderedDeliveryRecoveryBlocked ||
            activeOrderedInputBarrierResolutionIdentifier != nil ||
            pendingOrderedInputBarrierResolution != nil
        let protectedTargetProcessIdentifier = protectsStillVisibleGhost
            ? targetProcessIdentifier
            : nil
        if protectsStillVisibleGhost {
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            waitingForAcceptanceResolution = true
            holdsRevokedPlainTabsUntilAcceptanceResolution = true
        }
        flushQueuedTextBeforeBoundaryLocked(
            preserveHostReplaySemantics:
                preservesRetainedHostMutationSemantics
        )
        advanceAcceptanceEpochLocked()
        targetProcessIdentifier = protectedTargetProcessIdentifier
        visibleAcceptanceCapture = nil
        deferredVisibleAcceptanceCapture = nil
        shouldSwallowPlainTabsUntilCaptureStateChanges = protectsStillVisibleGhost
        shouldReleaseSwallowWhenCapturedTabsDrain = false
        capturedTabs.removeAll()
        capturedAcceptanceInFlight = false
        capturedAcceptanceToken = nil
        capturedAcceptanceWasPosted = false
        capturedAcceptanceGestureID = nil
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        orderedMutationIdentitiesInFlight.removeAll()
        prefixPreservingMutationIdentitiesInFlight.removeAll()
        canBufferPlainTabRepeat = false
        waitingForAcceptanceResolution = protectsStillVisibleGhost
        holdsRevokedPlainTabsUntilAcceptanceResolution = protectsStillVisibleGhost
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        requiresExplicitTargetAfterDeferredMismatch = false
        finishLockedAndPerformPendingDelivery()
    }

    private func applyPhysicalEmptyLocked() {
        consumeAutocompleteGesturesLocked()
        terminalizeKeyboardInputForBoundaryLocked()
        visibleAcceptanceCapture = nil
        deferredVisibleAcceptanceCapture = nil
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        canBufferPlainTabRepeat = false
        waitingForAcceptanceResolution = false
        holdsRevokedPlainTabsUntilAcceptanceResolution = false
        shouldSwallowPlainTabsUntilCaptureStateChanges =
            capturedAcceptanceInFlight || !capturedTabs.isEmpty
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        isPhysicalSuggestionVisible = false
        physicalDisplayPublisherID = nil
        #if DEBUG
        if !capturedAcceptanceInFlight,
           capturedTabs.isEmpty {
            acceptanceDiagnosticScope = nil
        }
        #endif
    }

    private func advancePhysicalDisplayGenerationLocked() {
        physicalDisplayGeneration &+= 1
        if physicalDisplayGeneration == 0 {
            physicalDisplayGeneration = 1
        }
    }

    /// Releases retained physical input only after the exact asynchronous
    /// barrier operation has settled. The identifier prevents a stale clear or
    /// reset callback from acknowledging a newer ownership boundary.
    public func resumeOrderedInput(
        afterBarrierResolution identifier: UInt64
    ) {
        lock.lock()
        guard activeOrderedInputBarrierResolutionIdentifier ==
                identifier else {
            lock.unlock()
            return
        }
        activeOrderedInputBarrierResolutionIdentifier = nil
        if orderedDeliveryRecoveryBlocked {
            scheduleOrderedDeliveryRetryLocked()
        } else {
            drainOrderedInputIfReadyLocked()
        }
        finishLockedAndPerformPendingDelivery()
    }

    public func disposition(
        for capture: KeyboardEventCapture,
        captureLease: RuntimeInputCaptureLease
    ) -> KeystrokeEventDisposition {
        guard let event = capture.semanticKeyDown else {
            return .passThroughWithoutEmit
        }
        lock.lock()
        guard captureLeaseIsCurrentLocked(captureLease) else {
            lock.unlock()
            return .passThroughWithoutEmit
        }
        let disposition: KeystrokeEventDisposition
        let swallowedDiagnostic: SwallowedTabDiagnostic?

        if case .tab = event.type,
           isPlainTab(event),
           eventBelongsToActiveTarget(event) {
            let protectsAutocompleteIntent =
                visibleAcceptanceCapture != nil ||
                isPhysicalSuggestionVisible ||
                hasCapturedOrBufferedTabState ||
                shouldSwallowPlainTabsUntilCaptureStateChanges
            if event.isAutorepeat && protectsAutocompleteIntent {
                if !terminallyConsumeAutocompleteGestureLocked(
                    capture,
                    event: event
                ) {
                    requestOrderedInputResetLocked(.replayUnavailable)
                }
                #if DEBUG
                swallowedDiagnostic = RuntimePipelineDiagnostics.isEnabled
                    ? makeSwallowedTabDiagnostic(
                        event,
                        bufferedRepeat: false,
                        reason: .protectedAutocompleteAutorepeat
                    )
                    : nil
                #else
                swallowedDiagnostic = nil
                #endif
                disposition = .consumeWithoutEmit
            } else if hasOrderedInputBarrier {
                let retainsAsHostInput = hasEarlierPhysicalInvalidation
                let retained = retainKeyboardGestureLocked(
                    capture,
                    event: event,
                    mode: retainsAsHostInput
                        ? .hostReplay
                        : .queuedAutocompleteTab,
                    emitsSemanticKeyDowns: true,
                    purpose: retainsAsHostInput
                        ? .hostReplay
                        : .queuedAutocompleteTab
                )
                if !retained {
                    if !retainsAsHostInput {
                        _ = terminallyConsumeAutocompleteGestureLocked(
                            capture,
                            event: event
                        )
                        finishLockedAndPerformPendingDelivery()
                        return .consumeWithoutEmit
                    }
                    advanceAcceptanceEpochLocked()
                    visibleAcceptanceCapture = nil
                    deferredVisibleAcceptanceCapture = nil
                    requestOrderedInputResetLocked(.replayUnavailable)
                    finishLockedAndPerformPendingDelivery()
                    return .passThroughAndEmit
                }
                if !retainsAsHostInput {
                    // The retained Tab is future autocomplete intent. Lease or
                    // mutation completion must not replay it before the next
                    // physical display commit publishes or rejects its token.
                    waitingForAcceptanceResolution = true
                }
                shouldSwallowPlainTabsUntilCaptureStateChanges = true
                shouldReleaseSwallowWhenCapturedTabsDrain = true
                canBufferPlainTabRepeat = false
                _ = enforceOrderedInputCapacityLocked()
                #if DEBUG
                swallowedDiagnostic = RuntimePipelineDiagnostics.isEnabled
                    ? makeSwallowedTabDiagnostic(
                        event,
                        bufferedRepeat: false,
                        reason: retainsAsHostInput
                            ? .orderedHostInput
                            : .queuedAutocompleteSuccessor
                    )
                    : nil
                #else
                swallowedDiagnostic = nil
                #endif
                disposition = .consumeWithoutEmit
            } else if let acceptanceCapture = visibleAcceptanceCapture {
                if acceptanceCapture.dispatchReadiness ==
                        .awaitingAcceptedDraftProof,
                   !event.isAutorepeat {
                    guard bufferPlainTabUntilAcceptedDraftProof(
                        capture,
                        event: event,
                        acceptanceCapture: acceptanceCapture
                    ) else {
                        _ = terminallyConsumeAutocompleteGestureLocked(
                            capture,
                            event: event
                        )
                        finishLockedAndPerformPendingDelivery()
                        return .consumeWithoutEmit
                    }
                    visibleAcceptanceCapture = nil
                    shouldSwallowPlainTabsUntilCaptureStateChanges = true
                    shouldReleaseSwallowWhenCapturedTabsDrain = false
                    waitingForAcceptanceResolution = true
                    _ = enforceOrderedInputCapacityLocked()
                    #if DEBUG
                    swallowedDiagnostic = RuntimePipelineDiagnostics.isEnabled
                        ? makeSwallowedTabDiagnostic(
                            event,
                            bufferedRepeat: true,
                            reason: .awaitingAcceptedDraftProof
                        )
                        : nil
                    #else
                    swallowedDiagnostic = nil
                    #endif
                    disposition = .consumeWithoutEmit
                } else {
                    guard retainKeyboardGestureLocked(
                        capture,
                        event: event,
                        mode: .pendingAutocomplete,
                        emitsSemanticKeyDowns: true,
                        purpose: .pendingAutocomplete,
                        emitsCurrentSemanticKeyDown: false
                    ) else {
                        _ = terminallyConsumeAutocompleteGestureLocked(
                            capture,
                            event: event
                        )
                        finishLockedAndPerformPendingDelivery()
                        return .consumeWithoutEmit
                    }
                    visibleAcceptanceCapture = nil
                    shouldSwallowPlainTabsUntilCaptureStateChanges = true
                    shouldReleaseSwallowWhenCapturedTabsDrain = false
                    capturedTabs = [CapturedTab(
                        event,
                        gestureID: capture.replay.gestureID,
                        activeTargetProcessIdentifier: targetProcessIdentifier,
                        acceptanceEpoch: acceptanceEpoch,
                        acceptanceToken: acceptanceCapture.token
                    )]
                    capturedSemanticIdentitiesAwaitingProcessing.insert(
                        OrderedMutationIdentity(event)
                    )
                    canBufferPlainTabRepeat = true
                    swallowedDiagnostic = nil
                    disposition = .consumeAndEmit
                }
            } else if shouldSwallowPlainTabsUntilCaptureStateChanges {
                let bufferedRepeat = bufferPlainTabRepeatIfNeeded(
                    capture,
                    event: event
                )
                let exhaustedAutocompleteCapacity =
                    bufferedRepeat == nil &&
                    (hasCapturedOrBufferedTabState ||
                        isPhysicalSuggestionVisible ||
                        canBufferPlainTabRepeat)
                if exhaustedAutocompleteCapacity {
                    _ = terminallyConsumeAutocompleteGestureLocked(
                        capture,
                        event: event
                    )
                } else if bufferedRepeat == nil,
                          !retainKeyboardGestureLocked(
                              capture,
                              event: event,
                              mode: .hostReplay,
                              emitsSemanticKeyDowns: true,
                              purpose: .hostReplay
                          ) {
                    requestOrderedInputResetLocked(.replayUnavailable)
                }
                _ = enforceOrderedInputCapacityLocked()
                #if DEBUG
                if RuntimePipelineDiagnostics.isEnabled {
                    swallowedDiagnostic = makeSwallowedTabDiagnostic(
                        event,
                        bufferedRepeat: bufferedRepeat != nil,
                        reason: bufferedRepeat != nil
                            ? .bufferedAutocompleteRepeat
                            : exhaustedAutocompleteCapacity
                                ? .autocompleteRepeatCapacityExceeded
                                : .waitingForCaptureStateChange
                    )
                } else {
                    swallowedDiagnostic = nil
                }
                #else
                swallowedDiagnostic = nil
                #endif
                disposition = .consumeWithoutEmit
            } else {
                // A focus-navigation Tab that passed through while an initial
                // overlay was being prepared invalidates that nil-token claim.
                advanceAcceptanceEpochLocked()
                swallowedDiagnostic = nil
                disposition = .passThroughAndEmit
            }
        } else {
            swallowedDiagnostic = nil
            disposition = .passThroughAndEmit
        }

        finishLockedAndPerformPendingDelivery()
        if let swallowedDiagnostic {
            recordSwallowedTab(swallowedDiagnostic)
        }
        return disposition
    }

    public func takeCapturedTabAcceptance(
        _ event: KeystrokeEvent,
        publisherID: String
    ) -> RuntimeCapturedTabAcceptance? {
        lock.lock()
        defer { lock.unlock() }

        guard activePublisherID == publisherID,
              case .tab = event.type,
              let index = capturedTabs.firstIndex(where: { $0.matches(event) }) else {
            return nil
        }
        let capturedTab = capturedTabs[index]
        capturedSemanticIdentitiesAwaitingProcessing.remove(
            OrderedMutationIdentity(event)
        )
        capturedAcceptanceInFlight = true
        capturedAcceptanceToken = capturedTab.acceptanceToken
        capturedAcceptanceWasPosted = false
        capturedAcceptanceGestureID = capturedTab.gestureID
        let canStartRepeatBuffer = !shouldReleaseSwallowWhenCapturedTabsDrain
        capturedTabs.remove(at: index)
        canBufferPlainTabRepeat = canStartRepeatBuffer && canBufferAnotherPlainTabRepeat
        return RuntimeCapturedTabAcceptance(
            acceptanceEpoch: capturedTab.acceptanceEpoch,
            acceptanceToken: capturedTab.acceptanceToken
        )
    }

    public func isAcceptanceEpochCurrent(_ expectedEpoch: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return acceptanceEpoch == expectedEpoch
    }

    func registerAcceptanceEpochCurrentnessInvalidation(
        expectedEpoch: UInt64,
        invalidation: SuggestionAcceptanceCurrentnessInvalidation
    ) -> AcceptanceEpochCurrentnessRegistration? {
        lock.lock()
        guard acceptanceEpoch == expectedEpoch else {
            lock.unlock()
            invalidation.invalidate()
            return nil
        }
        repeat {
            nextAcceptanceEpochCurrentnessRegistrationID &+= 1
            if nextAcceptanceEpochCurrentnessRegistrationID == 0 {
                nextAcceptanceEpochCurrentnessRegistrationID = 1
            }
        } while acceptanceEpochCurrentnessInvalidations[
            nextAcceptanceEpochCurrentnessRegistrationID
        ] != nil
        let registration = AcceptanceEpochCurrentnessRegistration(
            id: nextAcceptanceEpochCurrentnessRegistrationID
        )
        acceptanceEpochCurrentnessInvalidations[registration.id] = invalidation
        lock.unlock()
        return registration
    }

    func removeAcceptanceEpochCurrentnessInvalidation(
        _ registration: AcceptanceEpochCurrentnessRegistration
    ) {
        lock.lock()
        acceptanceEpochCurrentnessInvalidations.removeValue(
            forKey: registration.id
        )
        lock.unlock()
    }

    public func finishCapturedTabAcceptance(
        expectedEpoch: UInt64,
        expectedToken: SuggestionAcceptanceToken,
        publisherID: String,
        retainedToken: SuggestionAcceptanceToken?
    ) -> Bool {
        lock.lock()
        guard activePublisherID == publisherID,
              acceptanceEpoch == expectedEpoch,
              capturedAcceptanceInFlight,
              capturedAcceptanceToken == expectedToken else {
            lock.unlock()
            return false
        }
        let acceptanceWasPosted = capturedAcceptanceWasPosted
        let acceptanceGestureID = capturedAcceptanceGestureID
        capturedAcceptanceInFlight = false
        capturedAcceptanceToken = nil
        capturedAcceptanceWasPosted = false
        capturedAcceptanceGestureID = nil
        if !acceptanceWasPosted, let acceptanceGestureID {
            // A Tab captured against a physical suggestion remains autocomplete
            // intent even when proof later rejects it. Replaying it into the
            // host would turn an acceptance attempt into indentation or focus
            // navigation.
            resolveGestureAsAcceptedLocked(acceptanceGestureID)
        }
        guard capturedTabs.isEmpty else {
            finishLockedAndPerformPendingDelivery()
            return true
        }

        let retainedCapture = retainedToken.map {
            SuggestionAcceptanceCaptureContract(
                token: $0,
                // Retaining immutable authorization does not prove that the
                // host draft has settled. Only a later typed AutoComplete
                // capture update may restore ready dispatch.
                dispatchReadiness: .awaitingAcceptedDraftProof
            )
        }
        let nextCapture = acceptanceWasPosted
            ? (deferredVisibleAcceptanceCapture ?? retainedCapture)
            : retainedCapture
        deferredVisibleAcceptanceCapture = nil
        if !bufferedPlainTabRepeats.isEmpty {
            if let nextCapture,
               !bufferedPlainTabRepeats[0].bindFutureSuccessor(
                   to: nextCapture
               ),
               !bufferedPlainTabRepeats[0].updateExactReadiness(
                   from: nextCapture
               ) {
                consumeBufferedAutocompleteIntentsLocked()
                visibleAcceptanceCapture = nextCapture
                shouldSwallowPlainTabsUntilCaptureStateChanges = false
                shouldReleaseSwallowWhenCapturedTabsDrain =
                    hasOrderedInputBarrier
                drainOrderedInputIfReadyLocked()
                finishLockedAndPerformPendingDelivery()
                return true
            }
            visibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
            finishLockedAndPerformPendingDelivery()
            return true
        }
        visibleAcceptanceCapture = nextCapture
        shouldSwallowPlainTabsUntilCaptureStateChanges = nextCapture == nil &&
            waitingForAcceptanceResolution
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        canBufferPlainTabRepeat = false
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        return true
    }

    /// Validates the captured Tab and installs a physical-input barrier before
    /// host preparation/posting. The operation runs outside the HID gate lock:
    /// later physical input is retained in FIFO instead of blocking the event
    /// tap behind AX, pasteboard, allocation, or CGEvent construction work.
    public func postIfAcceptanceEpochCurrent(
        _ expectedEpoch: UInt64,
        expectedTargetProcessIdentifier: pid_t,
        currentTargetProcessIdentifier: () -> pid_t?,
        _ post: () -> Bool
    ) -> Bool {
        guard currentTargetProcessIdentifier() == expectedTargetProcessIdentifier else {
            return false
        }
        lock.lock()
        guard acceptanceEpoch == expectedEpoch,
              targetProcessIdentifier == expectedTargetProcessIdentifier,
              !acceptancePostInProgress else {
            lock.unlock()
            return false
        }
        acceptancePostInProgress = true
        lock.unlock()

        let didPost = post()

        lock.lock()
        if didPost, capturedAcceptanceInFlight {
            capturedAcceptanceWasPosted = true
            if let capturedAcceptanceGestureID {
                resolveGestureAsAcceptedLocked(capturedAcceptanceGestureID)
            }
        }
        if didPost, claimedBufferedPlainTabRepeat != nil {
            claimedBufferedAcceptanceWasPosted = true
            if let gestureID =
                claimedBufferedPlainTabRepeat?.hostReplayGestureID {
                resolveGestureAsAcceptedLocked(gestureID)
            }
        }
        acceptancePostInProgress = false
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        return didPost
    }

    public func beginProtectedPasteboardLeaseIfAcceptanceEpochCurrent(
        _ expectedEpoch: UInt64,
        expectedTargetProcessIdentifier: pid_t,
        currentTargetProcessIdentifier: () -> pid_t?
    ) -> SuggestionProtectedPasteboardLease? {
        guard currentTargetProcessIdentifier() == expectedTargetProcessIdentifier else {
            return nil
        }
        lock.lock()
        guard acceptanceEpoch == expectedEpoch,
              targetProcessIdentifier == expectedTargetProcessIdentifier else {
            lock.unlock()
            return nil
        }
        pasteboardLeaseLock.lock()
        guard protectedPasteboardLeaseIDs.isEmpty else {
            pasteboardLeaseLock.unlock()
            lock.unlock()
            return nil
        }
        nextProtectedPasteboardLeaseID &+= 1
        if nextProtectedPasteboardLeaseID == 0 {
            nextProtectedPasteboardLeaseID = 1
        }
        let leaseID = nextProtectedPasteboardLeaseID
        protectedPasteboardLeaseIDs.insert(leaseID)
        pasteboardLeaseLock.unlock()
        waitingForProtectedPasteboardLease = true
        lock.unlock()

        return SuggestionProtectedPasteboardLease(
            isCurrent: { [weak self] in
                self?.protectedPasteboardLeaseIsCurrent(leaseID) == true
            },
            finish: { [weak self] in
                self?.finishProtectedPasteboardLease(leaseID)
            }
        )
    }

    public func hasCapturedTab(_ event: KeystrokeEvent) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        guard case .tab = event.type else {
            return false
        }
        return capturedTabs.contains(where: { $0.matches(event) })
    }

    public func capturedTabTargetProcessIdentifier(for event: KeystrokeEvent) -> pid_t? {
        lock.lock()
        defer { lock.unlock() }

        guard case .tab = event.type else {
            return nil
        }
        return capturedTabs
            .first(where: { $0.matches(event) })?
            .runtimeTargetProcessIdentifier
    }

    /// Returns the immutable runtime route already proven when this physical
    /// Tab was captured against a visible acceptance contract.
    ///
    /// Publisher changes clear captured tabs synchronously, so a returned
    /// route can never be rebound by a later AX host probe. Router must deliver
    /// this exact autocomplete intent to its publisher rather than asking a
    /// shared-bundle resolver to reinterpret it as ordinary focus navigation.
    public func capturedTabRoute(
        for event: KeystrokeEvent
    ) -> RuntimeCapturedTabRoute? {
        lock.lock()
        defer { lock.unlock() }

        guard case .tab = event.type,
              let capturedTab = capturedTabs.first(
                  where: { $0.matches(event) }
              ),
              let activePublisherID else {
            return nil
        }
        return RuntimeCapturedTabRoute(
            publisherID: activePublisherID,
            targetProcessIdentifier:
                capturedTab
                    .runtimeTargetProcessIdentifier
        )
    }

    /// Claims the ready head before any asynchronous acceptance work begins.
    /// Availability updates can then bind only the following repeat, never
    /// overwrite the in-flight head.
    public func claimReadyBufferedPlainTabRepeat() -> RuntimeBufferedPlainTabRepeat? {
        lock.lock()
        defer { lock.unlock() }

        guard claimedBufferedPlainTabRepeat == nil,
              bufferedPlainTabRepeats.first?.dispatchReadiness ==
                .ready else {
            canBufferPlainTabRepeat = false
            return nil
        }
        let bufferedTab = bufferedPlainTabRepeats.removeFirst()
        claimedBufferedPlainTabRepeat = bufferedTab
        claimedBufferedAcceptanceWasPosted = false
        canBufferPlainTabRepeat = shouldSwallowPlainTabsUntilCaptureStateChanges &&
            !shouldReleaseSwallowWhenCapturedTabsDrain &&
            canBufferAnotherPlainTabRepeat
        return bufferedTab
    }

    public func peekReadyBufferedPlainTabRepeat() -> RuntimeBufferedPlainTabRepeat? {
        lock.lock()
        defer { lock.unlock() }
        guard claimedBufferedPlainTabRepeat == nil,
              bufferedPlainTabRepeats.first?.dispatchReadiness ==
                .ready else {
            return nil
        }
        return bufferedPlainTabRepeats.first
    }

    public func finishClaimedBufferedPlainTabRepeat(
        acceptanceEpoch expectedEpoch: UInt64,
        requeue: Bool,
        retainedToken: SuggestionAcceptanceToken?
    ) {
        lock.lock()
        guard var claimed = claimedBufferedPlainTabRepeat,
              claimed.acceptanceEpoch == expectedEpoch else {
            finishLockedAndPerformPendingDelivery()
            return
        }
        let acceptanceWasPosted = claimedBufferedAcceptanceWasPosted
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        let canRetainWithoutReplay = requeue &&
            acceptanceEpoch == expectedEpoch
        if !acceptanceWasPosted,
           let hostReplayGestureID = claimed.hostReplayGestureID {
            // A buffered repeat is autocomplete intent regardless of whether
            // proof ultimately permits injection. It must never fall back to a
            // raw host Tab.
            resolveGestureAsAcceptedLocked(hostReplayGestureID)
            claimed.hostReplayGestureID = nil
        }

        guard acceptanceEpoch == expectedEpoch else {
            drainOrderedInputIfReadyLocked()
            finishLockedAndPerformPendingDelivery()
            return
        }

        if canRetainWithoutReplay,
           let retainedToken = retainedToken ?? claimed.acceptanceToken {
            claimed.target = .exact(SuggestionAcceptanceCaptureContract(
                token: retainedToken,
                dispatchReadiness: .awaitingAcceptedDraftProof
            ))
            bufferedPlainTabRepeats.insert(claimed, at: 0)
            waitingForAcceptanceResolution = true
        } else if !acceptanceWasPosted {
            consumeBufferedAutocompleteIntentsLocked()
        }

        let successorCapture = acceptanceWasPosted
            ? deferredVisibleAcceptanceCapture
            : nil
        deferredVisibleAcceptanceCapture = nil
        if !bufferedPlainTabRepeats.isEmpty {
            if let successorCapture,
               !bufferedPlainTabRepeats[0].bindFutureSuccessor(
                   to: successorCapture
               ),
               !bufferedPlainTabRepeats[0].updateExactReadiness(
                   from: successorCapture
               ) {
                consumeBufferedAutocompleteIntentsLocked()
                visibleAcceptanceCapture = successorCapture
                shouldSwallowPlainTabsUntilCaptureStateChanges = false
                shouldReleaseSwallowWhenCapturedTabsDrain =
                    hasOrderedInputBarrier
                drainOrderedInputIfReadyLocked()
                finishLockedAndPerformPendingDelivery()
                return
            }
            visibleAcceptanceCapture = nil
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        } else {
            visibleAcceptanceCapture = successorCapture
            shouldSwallowPlainTabsUntilCaptureStateChanges =
                visibleAcceptanceCapture == nil && waitingForAcceptanceResolution
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        }
        canBufferPlainTabRepeat = shouldSwallowPlainTabsUntilCaptureStateChanges &&
            !shouldReleaseSwallowWhenCapturedTabsDrain &&
            canBufferAnotherPlainTabRepeat
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
    }

    public func clearBufferedPlainTabRepeats() {
        lock.lock()
        let gestureIDs = bufferedPlainTabRepeats.compactMap(
            \.hostReplayGestureID
        ) + (claimedBufferedPlainTabRepeat?.hostReplayGestureID.map { [$0] }
            ?? [])
        for gestureID in gestureIDs {
            resolveGestureAsAcceptedLocked(gestureID)
        }
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        canBufferPlainTabRepeat = false
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
    }

    private func eventBelongsToActiveTarget(_ event: KeystrokeEvent) -> Bool {
        guard let targetProcessIdentifier else {
            return false
        }
        guard let eventTargetProcessIdentifier = event.targetProcessIdentifier else {
            return !requiresExplicitTargetAfterDeferredMismatch || hasProtectedCaptureState
        }
        if targetProcessIdentifier == eventTargetProcessIdentifier {
            requiresExplicitTargetAfterDeferredMismatch = false
            return true
        }
        return false
    }

    private var hasProtectedCaptureState: Bool {
        hasCapturedOrBufferedTabState ||
            hasOrderedInputBarrier ||
            shouldSwallowPlainTabsUntilCaptureStateChanges
    }

    private var preservesPhysicalInvalidationHold: Bool {
        isPhysicalSuggestionVisible &&
            holdsRevokedPlainTabsUntilAcceptanceResolution
    }

    private var hasCapturedOrBufferedTabState: Bool {
        capturedAcceptanceInFlight ||
            !capturedTabs.isEmpty ||
            claimedBufferedPlainTabRepeat != nil ||
            !bufferedPlainTabRepeats.isEmpty
    }

    private var hasOrderedInputBarrier: Bool {
        hasCapturedOrBufferedTabState ||
            !orderedMutationIdentitiesInFlight.isEmpty ||
            hasPhysicalInputBarrier
    }

    private var hasPhysicalInputBarrier: Bool {
        hasUnpostedAcceptancePhysicalBarrier ||
            acceptancePostInProgress ||
            !orderedInputIntents.isEmpty ||
            orderedDeliveryInFlight ||
            orderedDeliveryRecoveryBlocked ||
            activeOrderedInputBarrierResolutionIdentifier != nil ||
            pendingOrderedInputBarrierResolution != nil ||
            waitingForProtectedPasteboardLease
    }

    private var hasUnpostedAcceptancePhysicalBarrier: Bool {
        (capturedAcceptanceInFlight && !capturedAcceptanceWasPosted) ||
            !capturedTabs.isEmpty ||
            (claimedBufferedPlainTabRepeat != nil &&
                !claimedBufferedAcceptanceWasPosted) ||
            !bufferedPlainTabRepeats.isEmpty
    }

    private var hasEarlierPhysicalInvalidation: Bool {
        orderedPhysicalInvalidationInFlight ||
            orderedMutationIdentitiesInFlight.contains {
                !prefixPreservingMutationIdentitiesInFlight.contains($0)
            } ||
            orderedInputIntents.contains { intent in
                switch intent {
                case .pointer:
                    return true
                case .keyboard(let keyboard):
                    return keyboard.invalidatesPhysicalSuggestion
                }
            }
    }

    private var hasUnpostedCurrentDisplayAcceptance: Bool {
        (capturedAcceptanceInFlight && !capturedAcceptanceWasPosted) ||
            !capturedTabs.isEmpty ||
            (claimedBufferedPlainTabRepeat != nil &&
                !claimedBufferedAcceptanceWasPosted)
    }

    private var hasReadyExactBufferedPlainTabRepeat: Bool {
        guard claimedBufferedPlainTabRepeat == nil,
              let bufferedHead = bufferedPlainTabRepeats.first,
              case .exact(let capture) = bufferedHead.target else {
            return false
        }
        return capture.dispatchReadiness == .ready
    }

    /// A successor Tab at the FIFO head belongs to the draft state being
    /// rendered and may receive the next token. Physical invalidation queued
    /// after that Tab must wait its turn; only an invalidation before the Tab
    /// makes this render stale.
    private var canCommitDisplayForOrderedInputHead: Bool {
        guard let first = orderedInputIntents.first else { return true }
        guard case .keyboard(let keyboard) = first else { return false }
        switch keyboard.purpose {
        case .queuedAutocompleteTab:
            return true
        case .pendingAutocomplete:
            return bufferedPlainTabRepeats.first?.gestureID ==
                keyboard.gestureID
        case .hostReplay:
            return false
        }
    }

    private func installAtomicallyRenderedCaptureLocked(
        _ acceptanceCapture: SuggestionAcceptanceCaptureContract
    ) {
        waitingForAcceptanceResolution = false
        holdsRevokedPlainTabsUntilAcceptanceResolution = false
        if capturedAcceptanceInFlight || claimedBufferedPlainTabRepeat != nil {
            visibleAcceptanceCapture = nil
            if !bufferedPlainTabRepeats.isEmpty {
                if bufferedPlainTabRepeats[0].bindFutureSuccessor(
                    to: acceptanceCapture
                ) {
                    deferredVisibleAcceptanceCapture = nil
                } else {
                    deferredVisibleAcceptanceCapture = acceptanceCapture
                }
            } else {
                deferredVisibleAcceptanceCapture = acceptanceCapture
            }
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
            canBufferPlainTabRepeat = canBufferPlainTabRepeat &&
                canBufferAnotherPlainTabRepeat
            return
        }
        if !bufferedPlainTabRepeats.isEmpty {
            if bufferedPlainTabRepeats[0].bindFutureSuccessor(
                to: acceptanceCapture
            ) || bufferedPlainTabRepeats[0].updateExactReadiness(
                from: acceptanceCapture
            ) {
                visibleAcceptanceCapture = nil
                deferredVisibleAcceptanceCapture = nil
                waitingForAcceptanceResolution =
                    acceptanceCapture.dispatchReadiness != .ready
                shouldSwallowPlainTabsUntilCaptureStateChanges = true
                shouldReleaseSwallowWhenCapturedTabsDrain =
                    hasOrderedInputBarrier
                canBufferPlainTabRepeat = canBufferPlainTabRepeat &&
                    canBufferAnotherPlainTabRepeat
                return
            }

            // A physical replacement changed authorization beneath an exact
            // ghost-bound Tab. That Tab remains autocomplete intent, but it may
            // not be retargeted or replayed into the host.
            consumeBufferedAutocompleteIntentsLocked()
        }
        visibleAcceptanceCapture = acceptanceCapture
        deferredVisibleAcceptanceCapture = nil
        shouldSwallowPlainTabsUntilCaptureStateChanges = false
        shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
        canBufferPlainTabRepeat = false
    }

    private func consumeBufferedAutocompleteIntentsLocked() {
        let gestureIDs = bufferedPlainTabRepeats.compactMap(
            \.hostReplayGestureID
        ) + (claimedBufferedPlainTabRepeat?.hostReplayGestureID.map { [$0] }
            ?? [])
        for gestureID in Set(gestureIDs) {
            resolveGestureAsAcceptedLocked(gestureID)
        }
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        canBufferPlainTabRepeat = false
    }

    private func consumeAutocompleteGesturesLocked() {
        var gestureIDs = Set(
            bufferedPlainTabRepeats.compactMap(\.hostReplayGestureID)
        )
        if let gestureID = claimedBufferedPlainTabRepeat?.hostReplayGestureID {
            gestureIDs.insert(gestureID)
        }
        if let capturedAcceptanceGestureID {
            gestureIDs.insert(capturedAcceptanceGestureID)
        }
        gestureIDs.formUnion(capturedTabs.map(\.gestureID))
        for gestureID in gestureIDs {
            resolveGestureAsAcceptedLocked(gestureID)
        }
    }

    private func isPlainTab(_ event: KeystrokeEvent) -> Bool {
        event.modifiers.intersection([.shift, .control, .option, .command, .function]).isEmpty
    }

    private func eventCanContinueManualGhostConsumption(
        _ event: KeystrokeEvent
    ) -> Bool {
        guard case .character(let text) = event.type,
              !text.isEmpty else {
            return false
        }
        return event.modifiers.intersection([.command, .control]).isEmpty
    }

    private func hostReplayInvalidatesPhysicalSuggestion(
        _ event: KeystrokeEvent
    ) -> Bool {
        if case .tab = event.type, isPlainTab(event) {
            return true
        }
        if event.requiresRuntimeTextMutationRefresh ||
            event.invalidatesSuggestionPlacement {
            return true
        }
        return event.invalidatesSuggestionAcceptability
    }

    private func bufferPlainTabRepeatIfNeeded(
        _ capture: KeyboardEventCapture,
        event: KeystrokeEvent
    ) -> RuntimeBufferedPlainTabRepeat? {
        guard canBufferPlainTabRepeat,
              !event.isAutorepeat,
              !shouldReleaseSwallowWhenCapturedTabsDrain,
              canBufferAnotherPlainTabRepeat,
              retainKeyboardGestureLocked(
                  capture,
                  event: event,
                  mode: .pendingAutocomplete,
                  emitsSemanticKeyDowns: true,
                  purpose: .pendingAutocomplete
              ) else {
            return nil
        }
        let bufferedTab = RuntimeBufferedPlainTabRepeat(
            event: event,
            gestureID: capture.replay.gestureID,
            acceptanceEpoch: acceptanceEpoch
        )
        bufferedPlainTabRepeats.append(bufferedTab)
        canBufferPlainTabRepeat = canBufferAnotherPlainTabRepeat
        return bufferedTab
    }

    /// A Tab pressed while autocomplete still owns the interaction can never
    /// be reinterpreted later as host focus navigation or indentation. Retain
    /// enough gesture state to swallow its closing phases, then terminally
    /// resolve the key-down as autocomplete intent without emitting semantics.
    @discardableResult
    private func terminallyConsumeAutocompleteGestureLocked(
        _ capture: KeyboardEventCapture,
        event: KeystrokeEvent
    ) -> Bool {
        let gestureID = capture.replay.gestureID
        if consumedKeyboardGestures[gestureID] == nil {
            guard retainKeyboardGestureLocked(
                capture,
                event: event,
                mode: .pendingAutocomplete,
                emitsSemanticKeyDowns: false,
                purpose: .pendingAutocomplete,
                emitsCurrentSemanticKeyDown: false
            ) else {
                return false
            }
        }
        resolveGestureAsAcceptedLocked(gestureID)
        return true
    }

    private func bufferPlainTabUntilAcceptedDraftProof(
        _ capture: KeyboardEventCapture,
        event: KeystrokeEvent,
        acceptanceCapture: SuggestionAcceptanceCaptureContract
    ) -> Bool {
        guard acceptanceCapture.dispatchReadiness ==
                .awaitingAcceptedDraftProof,
              !event.isAutorepeat,
              canBufferAnotherPlainTabRepeat,
              retainKeyboardGestureLocked(
                  capture,
                  event: event,
                  mode: .pendingAutocomplete,
                  emitsSemanticKeyDowns: true,
                  purpose: .pendingAutocomplete,
                  emitsCurrentSemanticKeyDown: false
              ) else {
            return false
        }
        bufferedPlainTabRepeats.append(RuntimeBufferedPlainTabRepeat(
            event: event,
            gestureID: capture.replay.gestureID,
            acceptanceEpoch: acceptanceEpoch,
            exactCapture: acceptanceCapture
        ))
        canBufferPlainTabRepeat = canBufferAnotherPlainTabRepeat
        return true
    }

    private var canBufferAnotherPlainTabRepeat: Bool {
        bufferedPlainTabRepeats.count + (claimedBufferedPlainTabRepeat == nil ? 0 : 1) <
            Self.maxBufferedPlainTabRepeatCount
    }

    #if DEBUG
    private func makeSwallowedTabDiagnostic(
        _ event: KeystrokeEvent,
        bufferedRepeat: Bool,
        reason: SwallowedTabReason
    ) -> SwallowedTabDiagnostic {
        var fields = RuntimePipelineDiagnostics.eventFields(event)
        let diagnosticScope = acceptanceDiagnosticScope.flatMap {
            $0.acceptanceEpoch == acceptanceEpoch ? $0 : nil
        }
        fields["disposition"] = "consumeWithoutEmit"
        fields["reason"] = reason.rawValue
        fields["bufferedRepeat"] = RuntimePipelineDiagnostics.bool(bufferedRepeat)
        fields["bufferedRepeatCount"] = String(bufferedPlainTabRepeats.count)
        fields["claimedBufferedRepeat"] = RuntimePipelineDiagnostics.bool(
            claimedBufferedPlainTabRepeat != nil
        )
        fields["bufferedRepeatCapacity"] = String(Self.maxBufferedPlainTabRepeatCount)
        fields["bufferedRepeatIsAutorepeat"] = bufferedPlainTabRepeats.first
            .map { RuntimePipelineDiagnostics.bool($0.isAutorepeat) } ?? "nil"
        fields["activeTargetPid"] = targetProcessIdentifier.map(String.init) ?? "nil"
        fields["eventTimestamp"] = String(format: "%.6f", event.timestamp)
        fields["sourceTimestampUptimeNanoseconds"] = event.sourceTimestampUptimeNanoseconds.map(String.init) ?? "nil"
        fields["capturedUptimeNanoseconds"] = event.capturedUptimeNanoseconds.map(String.init) ?? "nil"
        fields["tapDeliveryDelayMs"] = event.tapDeliveryDelayMs.map { String(format: "%.2f", $0) } ?? "nil"
        fields["hasVisibleAcceptance"] = RuntimePipelineDiagnostics.bool(visibleAcceptanceCapture != nil)
        fields["swallowUntilCaptureStateChanges"] = RuntimePipelineDiagnostics.bool(
            shouldSwallowPlainTabsUntilCaptureStateChanges
        )
        fields["releaseSwallowWhenCapturedTabsDrain"] = RuntimePipelineDiagnostics.bool(
            shouldReleaseSwallowWhenCapturedTabsDrain
        )
        fields["capturedTabCount"] = String(capturedTabs.count)
        fields["capturedAcceptanceInFlight"] = RuntimePipelineDiagnostics.bool(
            capturedAcceptanceInFlight
        )
        fields["orderedInputCount"] = String(orderedInputIntents.count)
        fields["orderedMutationInFlightCount"] = String(
            orderedMutationIdentitiesInFlight.count
        )
        fields["acceptanceEpoch"] = String(acceptanceEpoch)
        if let diagnosticScope {
            fields["lifecycle.surfaceID"] = diagnosticScope.surfaceID
            fields["lifecycle.displayID"] = String(diagnosticScope.displayID)
            fields["revisionId"] = String(diagnosticScope.revisionId)
            fields["nextAcceptedUnitCount"] = String(
                diagnosticScope.nextAcceptedUnitCount
            )
            fields["scopeAcceptanceEpoch"] = String(
                diagnosticScope.acceptanceEpoch
            )
        }
        return SwallowedTabDiagnostic(
            appBundleId: diagnosticScope?.appBundleId,
            fields: fields
        )
    }

    private func recordExactPhysicalAcceptanceSettlement(
        _ acceptanceCapture: SuggestionAcceptanceCaptureContract,
        appBundleId: String?,
        outcome: String,
        target: String
    ) {
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.tabCapture.exactPhysicalAcceptanceSettlement",
            appBundleId: appBundleId,
            fields: [
                "outcome": outcome,
                "target": target,
                "displayID": String(
                    acceptanceCapture.token.displayID
                ),
                "surfaceID": acceptanceCapture.token.surfaceID,
                "revisionId": String(
                    acceptanceCapture.token.revisionId
                ),
                "nextAcceptedUnitCount": String(
                    acceptanceCapture.token.nextAcceptedUnitCount
                ),
                "dispatchReadiness": "ready",
            ]
        )
    }
    #endif

    private func advanceAcceptanceEpochLocked() {
        acceptanceEpoch &+= 1
        if acceptanceEpoch == 0 {
            acceptanceEpoch = 1
        }
        let currentnessInvalidations = Array(
            acceptanceEpochCurrentnessInvalidations.values
        )
        acceptanceEpochCurrentnessInvalidations.removeAll()
        for currentnessInvalidation in currentnessInvalidations {
            currentnessInvalidation.invalidate()
        }
        #if DEBUG
        acceptanceDiagnosticScope = nil
        #endif
    }

    #if DEBUG
    private func updateAcceptanceDiagnosticScopeLocked(
        _ acceptanceToken: SuggestionAcceptanceToken,
        appBundleId: String
    ) {
        guard !appBundleId.isEmpty else {
            acceptanceDiagnosticScope = nil
            return
        }
        acceptanceDiagnosticScope = AcceptanceDiagnosticScope(
            appBundleId: appBundleId,
            surfaceID: acceptanceToken.surfaceID,
            displayID: acceptanceToken.displayID,
            revisionId: acceptanceToken.revisionId,
            nextAcceptedUnitCount:
                acceptanceToken.nextAcceptedUnitCount,
            acceptanceEpoch: acceptanceEpoch
        )
    }
    #endif

    @discardableResult
    private func retainKeyboardGestureLocked(
        _ capture: KeyboardEventCapture,
        event: KeystrokeEvent,
        mode: ConsumedKeyboardGestureMode,
        emitsSemanticKeyDowns: Bool,
        purpose: OrderedKeyboardIntentPurpose,
        emitsCurrentSemanticKeyDown: Bool? = nil,
        invalidatesPhysicalSuggestion: Bool? = nil
    ) -> Bool {
        guard consumedKeyboardGestures[capture.replay.gestureID] == nil,
              let destination = replayDestinationLocked(
                  for: capture,
                  event: event
              ) else {
            return false
        }
        let effectiveEmitsSemanticKeyDowns =
            emitsSemanticKeyDowns &&
            !semanticDeliveryIsTerminalizedForStoppedPipeline
        let shouldEmitCurrentSemanticKeyDown =
            !semanticDeliveryIsTerminalizedForStoppedPipeline &&
            (emitsCurrentSemanticKeyDown ??
                effectiveEmitsSemanticKeyDowns)
        let semanticKeyDownToEmit = shouldEmitCurrentSemanticKeyDown
            ? event
            : nil
        let invalidatesPhysicalSuggestion = invalidatesPhysicalSuggestion ?? {
            guard case .hostReplay = mode else { return false }
            return hostReplayInvalidatesPhysicalSuggestion(event)
        }()
        consumedKeyboardGestures[capture.replay.gestureID] = ConsumedKeyboardGesture(
            destination: destination,
            mode: mode,
            emitsSemanticKeyDowns:
                effectiveEmitsSemanticKeyDowns,
            invalidatesPhysicalSuggestion: invalidatesPhysicalSuggestion,
            isClosed: false
        )
        orderedInputIntents.append(.keyboard(OrderedKeyboardIntent(
            gestureID: capture.replay.gestureID,
            delivery: KeyboardEventReplayDelivery(
                replay: capture.replay,
                destination: destination,
                semanticKeyDownToEmit: semanticKeyDownToEmit,
                hostTextMutationGeneration:
                    event.hostTextMutationGeneration
            ),
            purpose: purpose,
            invalidatesPhysicalSuggestion: invalidatesPhysicalSuggestion
        )))
        return true
    }

    private func replayDestinationLocked(
        for capture: KeyboardEventCapture,
        event: KeystrokeEvent
    ) -> KeyboardReplayDestination? {
        if capture.replay.requiresHIDReplay {
            return .hidEventTap
        }
        guard let processIdentifier = capture.replay.targetProcessIdentifier ??
                event.targetProcessIdentifier ?? targetProcessIdentifier,
              processIdentifier > 0 else {
            return nil
        }
        return .processIdentifier(processIdentifier)
    }

    private func resolveGestureAsAcceptedLocked(_ gestureID: KeyboardGestureID) {
        orderedInputIntents.removeAll { intent in
            guard case .keyboard(let keyboard) = intent else { return false }
            return keyboard.gestureID == gestureID
        }
        guard var gesture = consumedKeyboardGestures[gestureID] else { return }
        if gesture.isClosed {
            consumedKeyboardGestures.removeValue(forKey: gestureID)
        } else {
            gesture.mode = .discardThroughKeyUp
            gesture.emitsSemanticKeyDowns = false
            consumedKeyboardGestures[gestureID] = gesture
        }
    }

    private func resolveGestureForHostReplayLocked(
        _ gestureID: KeyboardGestureID,
        emitsSemanticKeyDowns: Bool? = nil
    ) {
        guard var gesture = consumedKeyboardGestures[gestureID] else { return }
        gesture.mode = .hostReplay
        if let emitsSemanticKeyDowns {
            gesture.emitsSemanticKeyDowns = emitsSemanticKeyDowns
        }
        orderedInputIntents = orderedInputIntents.map { intent in
            guard case .keyboard(var keyboard) = intent,
                  keyboard.gestureID == gestureID else {
                return intent
            }
            keyboard.purpose = .hostReplay
            if !gesture.emitsSemanticKeyDowns,
               keyboard.delivery.semanticKeyDownToEmit != nil {
                keyboard.delivery = KeyboardEventReplayDelivery(
                    replay: keyboard.delivery.replay,
                    destination: keyboard.delivery.destination,
                    hostTextMutationGeneration:
                        keyboard.delivery.hostTextMutationGeneration
                )
            }
            return .keyboard(keyboard)
        }
        if gesture.isClosed {
            consumedKeyboardGestures.removeValue(forKey: gestureID)
        } else {
            consumedKeyboardGestures[gestureID] = gesture
        }
    }

    private func markGesturePendingAfterSemanticEmissionLocked(
        _ gestureID: KeyboardGestureID
    ) {
        if var gesture = consumedKeyboardGestures[gestureID] {
            gesture.mode = .pendingAutocomplete
            gesture.emitsSemanticKeyDowns = false
            consumedKeyboardGestures[gestureID] = gesture
        }
        orderedInputIntents = orderedInputIntents.map { intent in
            guard case .keyboard(var keyboard) = intent,
                  keyboard.gestureID == gestureID else {
                return intent
            }
            keyboard.purpose = .pendingAutocomplete
            keyboard.delivery = keyboard.delivery.withoutSemanticKeyDown
            return .keyboard(keyboard)
        }
    }

    /// Converts a successor Tab retained behind an earlier acceptance into the
    /// same durable repeat representation used after the successor ghost is
    /// visible. The exact token is bound only after that physical commit, and no
    /// semantic Tab is emitted until live truth proves the prior accepted draft.
    private func deferQueuedAutocompleteTabUntilAcceptedDraftProofLocked(
        _ keyboard: OrderedKeyboardIntent,
        event: KeystrokeEvent,
        acceptanceCapture: SuggestionAcceptanceCaptureContract
    ) -> Bool {
        guard acceptanceCapture.dispatchReadiness ==
                .awaitingAcceptedDraftProof,
              !event.isAutorepeat,
              claimedBufferedPlainTabRepeat == nil,
              bufferedPlainTabRepeats.isEmpty,
              canBufferAnotherPlainTabRepeat,
              consumedKeyboardGestures[keyboard.gestureID] != nil else {
            return false
        }
        markGesturePendingAfterSemanticEmissionLocked(keyboard.gestureID)
        bufferedPlainTabRepeats.append(RuntimeBufferedPlainTabRepeat(
            event: event,
            gestureID: keyboard.gestureID,
            acceptanceEpoch: acceptanceEpoch,
            exactCapture: acceptanceCapture
        ))
        visibleAcceptanceCapture = nil
        shouldSwallowPlainTabsUntilCaptureStateChanges = true
        shouldReleaseSwallowWhenCapturedTabsDrain = false
        waitingForAcceptanceResolution = true
        canBufferPlainTabRepeat = canBufferAnotherPlainTabRepeat
        return true
    }

    /// A runtime boundary preserves genuine host input, but a Tab already
    /// captured as autocomplete intent remains autocomplete intent. It is
    /// terminally consumed rather than being reinterpreted later as indentation
    /// or focus navigation.
    private func terminalizeKeyboardInputForBoundaryLocked() {
        advanceSemanticDeliveryGenerationLocked()
        invalidateOrderedMutationIdentitiesLocked()
        let autocompleteGestureIDs = consumedKeyboardGestures.compactMap {
            gestureID, gesture -> KeyboardGestureID? in
            switch gesture.mode {
            case .pendingAutocomplete, .queuedAutocompleteTab:
                return gestureID
            case .hostReplay, .discardThroughKeyUp:
                return nil
            }
        }
        for gestureID in autocompleteGestureIDs {
            resolveGestureAsAcceptedLocked(gestureID)
        }
        orderedInputIntents.removeAll { intent in
            guard case .keyboard(let keyboard) = intent else { return false }
            switch keyboard.purpose {
            case .hostReplay:
                return false
            case .queuedAutocompleteTab, .pendingAutocomplete:
                return true
            }
        }

        let unresolvedGestures = consumedKeyboardGestures.map { ($0.key, $0.value) }
        for (gestureID, gesture) in unresolvedGestures {
            switch gesture.mode {
            case .hostReplay:
                resolveGestureForHostReplayLocked(gestureID)
            case .pendingAutocomplete, .queuedAutocompleteTab:
                resolveGestureAsAcceptedLocked(gestureID)
            case .discardThroughKeyUp:
                continue
            }
        }
    }

    /// The host post is already committed, so a later physical mutation owns
    /// the next screen state. Close only the gate-side transaction; the
    /// AutoComplete session deliberately keeps its pending accepted text until
    /// replayed host input or live proof resolves it.
    private func terminalizePostedAcceptanceForPhysicalInputLocked() {
        if capturedAcceptanceInFlight,
           capturedAcceptanceWasPosted {
            capturedAcceptanceInFlight = false
            capturedAcceptanceToken = nil
            capturedAcceptanceWasPosted = false
            capturedAcceptanceGestureID = nil
        }
        if claimedBufferedPlainTabRepeat != nil,
           claimedBufferedAcceptanceWasPosted {
            claimedBufferedPlainTabRepeat = nil
            claimedBufferedAcceptanceWasPosted = false
        }
    }

    private func invalidateOrderedMutationIdentitiesLocked() {
        invalidatedOrderedMutationIdentities.formUnion(
            orderedMutationIdentitiesInFlight
        )
        invalidatedOrderedMutationIdentities.formUnion(
            capturedSemanticIdentitiesAwaitingProcessing
        )
        orderedMutationIdentitiesInFlight.removeAll()
        prefixPreservingMutationIdentitiesInFlight.removeAll()
        capturedSemanticIdentitiesAwaitingProcessing.removeAll()
    }

    private func resolvedDeliveryLocked(
        for work: OrderedDeliveryWork
    ) -> RuntimeOrderedInputDelivery? {
        if work.semanticGeneration == semanticDeliveryGeneration {
            return work.delivery
        }
        // This fallback contains no semantic emissions. Remove identities that
        // were terminalized before the low-level handler had a chance to publish
        // them to the runtime stream.
        for event in work.delivery.semanticKeyDowns {
            invalidatedOrderedMutationIdentities.remove(
                OrderedMutationIdentity(event)
            )
        }
        return work.terminalFallback
    }

    private func advanceSemanticDeliveryGenerationLocked() {
        semanticDeliveryGeneration &+= 1
        if semanticDeliveryGeneration == 0 {
            semanticDeliveryGeneration = 1
        }
    }

    private func advanceInputCaptureGenerationLocked() {
        inputCaptureGeneration &+= 1
        if inputCaptureGeneration == 0 {
            inputCaptureGeneration = 1
        }
    }

    private func captureLeaseIsCurrentLocked(
        _ captureLease: RuntimeInputCaptureLease?
    ) -> Bool {
        guard let captureLease else { return true }
        return captureLease.generation == inputCaptureGeneration &&
            !semanticDeliveryIsTerminalizedForStoppedPipeline
    }

    @discardableResult
    private func enforceOrderedInputCapacityLocked() -> Bool {
        guard orderedInputIntents.count > Self.maxOrderedInputCount else { return false }
        // A reset already owns this overflow. Input captured while that async
        // reset runs extends the same retained FIFO; it must not enqueue an
        // endless chain of reset cycles under continuous typing.
        guard !orderedDeliveryRecoveryBlocked,
              activeOrderedInputBarrierResolutionIdentifier == nil,
              pendingOrderedInputBarrierResolution == nil else {
            return false
        }
        if isPhysicalSuggestionVisible {
            // Overflow is itself a semantic reset, but it still cannot replay a
            // Tab or key gesture beneath an on-screen ghost. Revoke every
            // autocomplete interpretation now, request the runtime clear, and
            // retain the exact FIFO until the atomic `.empty` commit releases it.
            terminalizeKeyboardInputForBoundaryLocked()
            advanceAcceptanceEpochLocked()
            visibleAcceptanceCapture = nil
            deferredVisibleAcceptanceCapture = nil
            capturedTabs.removeAll()
            capturedAcceptanceInFlight = false
            capturedAcceptanceToken = nil
            capturedAcceptanceWasPosted = false
            capturedAcceptanceGestureID = nil
            claimedBufferedPlainTabRepeat = nil
            claimedBufferedAcceptanceWasPosted = false
            bufferedPlainTabRepeats.removeAll()
            canBufferPlainTabRepeat = false
            waitingForAcceptanceResolution = true
            holdsRevokedPlainTabsUntilAcceptanceResolution = true
            shouldSwallowPlainTabsUntilCaptureStateChanges = true
            shouldReleaseSwallowWhenCapturedTabsDrain = true
            requestOrderedInputResetLocked(.capacityExceeded)
            return false
        }
        // Capacity recovery may replay only after an obsolete on-screen ghost
        // has physically cleared. That clear is already in flight, so permit a
        // short temporary FIFO expansion instead of exposing stale UI or losing
        // the user's exact input.
        guard !preservesPhysicalInvalidationHold else { return false }
        // A protected pasteboard lease is bounded by the surface executor. Keep
        // every physical command until that lease ends; replaying an overflow
        // while SpellType still owns the pasteboard would corrupt the command.
        // An earlier captured Tab is equally non-discardable: the event tap has
        // already consumed it, so overflow recovery cannot recreate that intent.
        // This includes a successor Tab already queued behind a posted acceptance;
        // it remains consumed even after the earlier acceptance leaves the
        // unposted-barrier state.
        guard !hasUnpostedAcceptancePhysicalBarrier,
              !waitingForProtectedPasteboardLease,
              !acceptancePostInProgress,
              !orderedDeliveryInFlight,
              !orderedDeliveryRecoveryBlocked else { return false }
        terminalizeKeyboardInputForBoundaryLocked()
        advanceAcceptanceEpochLocked()
        visibleAcceptanceCapture = nil
        deferredVisibleAcceptanceCapture = nil
        capturedTabs.removeAll()
        capturedAcceptanceInFlight = false
        capturedAcceptanceToken = nil
        capturedAcceptanceWasPosted = false
        capturedAcceptanceGestureID = nil
        claimedBufferedPlainTabRepeat = nil
        claimedBufferedAcceptanceWasPosted = false
        bufferedPlainTabRepeats.removeAll()
        canBufferPlainTabRepeat = false
        waitingForAcceptanceResolution = false
        holdsRevokedPlainTabsUntilAcceptanceResolution = false
        shouldSwallowPlainTabsUntilCaptureStateChanges = false
        shouldReleaseSwallowWhenCapturedTabsDrain = false
        // Capacity recovery is a semantic reset, never a physical-input drop.
        // Genuine host mutations re-enter the fresh runtime only after their
        // retained raw events post; stale autocomplete interpretations do not.
        requestOrderedInputResetLocked(.capacityExceeded)
        return true
    }

    /// Flushes genuine host input at a focus/navigation boundary. A Tab already
    /// captured as autocomplete intent is terminally consumed; all remaining
    /// retained host input is replayed to its captured destination in FIFO.
    private func flushQueuedTextBeforeBoundaryLocked(
        preserveHostReplaySemantics: Bool = false
    ) {
        terminalizeKeyboardInputForBoundaryLocked()
        flushQueuedTextLocked(
            emitReplayedEvents: preserveHostReplaySemantics
        )
    }

    private func flushQueuedTextLocked(emitReplayedEvents: Bool) {
        if !emitReplayedEvents {
            // A boundary revokes every queued autocomplete interpretation, but
            // not the physical input itself. Persist that terminal mode on the
            // intents so a deferred or failed delivery cannot re-enter the new
            // runtime session semantically on retry.
            orderedInputIntents = orderedInputIntents.map { intent in
                switch intent {
                case .keyboard(var keyboard):
                    keyboard.purpose = .hostReplay
                    keyboard.delivery = keyboard.delivery.withoutSemanticKeyDown
                    return .keyboard(keyboard)
                case .pointer:
                    return intent
                }
            }
        }

        // A terminal replay failure retains physical input and retries it with
        // backoff. Reset/clear work must not mutate the retained FIFO or
        // immediately restart the failed replay loop.
        guard !orderedDeliveryRecoveryBlocked else {
            return
        }
        guard activeOrderedInputBarrierResolutionIdentifier == nil,
              pendingOrderedInputBarrierResolution == nil else {
            return
        }

        // Do not let a held clipboard command observe SpellType's temporary
        // pasteboard contents. Keep the complete FIFO for the lease drain.
        guard !waitingForProtectedPasteboardLease else {
            return
        }
        // A revoked but still-visible ghost is itself a physical boundary. Its
        // clear commit releases this FIFO; replaying before that commit would let
        // a user Tab act while the obsolete ghost remains on screen.
        guard !holdsRevokedPlainTabsUntilAcceptanceResolution else {
            return
        }
        guard !acceptancePostInProgress else {
            return
        }
        // Work already posting is the FIFO head. Leave all successors in the
        // intent queue so a failed head can be restored ahead of them.
        guard !orderedDeliveryInFlight else {
            return
        }
        guard let orderedInputDeliveryHandler else {
            requestOrderedInputResetLocked(.replayUnavailable)
            return
        }

        var work: [OrderedDeliveryWork] = []
        var keyboardBatch: [KeyboardEventReplayDelivery] = []
        var keyboardInvalidationFlags: [Bool] = []
        func appendKeyboardBatch() {
            guard !keyboardBatch.isEmpty else { return }
            orderedMutationIdentitiesInFlight.append(
                contentsOf: keyboardBatch.compactMap { delivery in
                    delivery.semanticKeyDownToEmit.map(OrderedMutationIdentity.init)
                }
            )
            work.append(OrderedDeliveryWork(
                delivery: .replayKeyboard(keyboardBatch),
                authorizationProvider:
                    orderedInputReplayAuthorizationProvider,
                handler: orderedInputDeliveryHandler,
                semanticGeneration: semanticDeliveryGeneration,
                terminalFallback: .replayKeyboard(
                    keyboardBatch.map(\.withoutSemanticKeyDown)
                ),
                keyboardInvalidationFlags: keyboardInvalidationFlags
            ))
            keyboardBatch.removeAll(keepingCapacity: true)
            keyboardInvalidationFlags.removeAll(keepingCapacity: true)
        }
        for intent in orderedInputIntents {
            switch intent {
            case .keyboard(let keyboard):
                keyboardBatch.append(keyboard.delivery)
                keyboardInvalidationFlags.append(
                    keyboard.invalidatesPhysicalSuggestion
                )
            case .pointer(let replay):
                appendKeyboardBatch()
                work.append(OrderedDeliveryWork(
                    delivery: .replayPointer(replay),
                    authorizationProvider:
                        orderedInputReplayAuthorizationProvider,
                    handler: orderedInputDeliveryHandler,
                    semanticGeneration: semanticDeliveryGeneration,
                    terminalFallback: .replayPointer(replay)
                ))
            }
        }
        appendKeyboardBatch()
        orderedInputIntents.removeAll()
        pendingOrderedDeliveryWork.append(contentsOf: work)
    }

    private func drainOrderedInputIfReadyLocked() {
        guard !hasUnpostedAcceptancePhysicalBarrier,
              orderedMutationIdentitiesInFlight.isEmpty,
              !waitingForProtectedPasteboardLease,
              !acceptancePostInProgress,
              !holdsRevokedPlainTabsUntilAcceptanceResolution,
              !orderedDeliveryInFlight,
              !orderedDeliveryRecoveryBlocked,
              activeOrderedInputBarrierResolutionIdentifier == nil,
              pendingOrderedInputBarrierResolution == nil,
              let orderedInputDeliveryHandler else {
            return
        }

        while let first = orderedInputIntents.first {
            switch first {
            case .pointer(let replay):
                orderedInputIntents.removeFirst()
                let protectsStillVisibleGhost = isPhysicalSuggestionVisible
                advanceAcceptanceEpochLocked()
                visibleAcceptanceCapture = nil
                deferredVisibleAcceptanceCapture = nil
                waitingForAcceptanceResolution = protectsStillVisibleGhost
                holdsRevokedPlainTabsUntilAcceptanceResolution =
                    protectsStillVisibleGhost
                shouldSwallowPlainTabsUntilCaptureStateChanges = true
                shouldReleaseSwallowWhenCapturedTabsDrain = true
                canBufferPlainTabRepeat = false
                pendingOrderedDeliveryWork.append(OrderedDeliveryWork(
                    delivery: .replayPointer(replay),
                    authorizationProvider:
                        orderedInputReplayAuthorizationProvider,
                    handler: orderedInputDeliveryHandler,
                    semanticGeneration: semanticDeliveryGeneration,
                    terminalFallback: .replayPointer(replay)
                ))
                return

            case .keyboard(let keyboard):
                switch keyboard.purpose {
                case .hostReplay:
                    var batchInvalidatesPhysicalSuggestion = false
                    hostReplayBatchScan: for intent in orderedInputIntents {
                        switch intent {
                        case .keyboard(let candidate):
                            guard case .hostReplay = candidate.purpose else {
                                break hostReplayBatchScan
                            }
                            batchInvalidatesPhysicalSuggestion =
                                batchInvalidatesPhysicalSuggestion ||
                                candidate.invalidatesPhysicalSuggestion

                        case .pointer:
                            break hostReplayBatchScan
                        }
                    }
                    if batchInvalidatesPhysicalSuggestion,
                       isPhysicalSuggestionVisible {
                        // The raw host gesture cannot execute beneath the ghost
                        // it invalidates, even when a raw-only modifier phase is
                        // earlier in the same batch. Keep the exact FIFO untouched,
                        // request an atomic visual clear, then replay only after
                        // `.empty` releases this physical boundary. This is not a
                        // semantic reset: the accepted candidate must remain
                        // alive so the replayed edit can reverse still-pending
                        // Tab text.
                        terminalizeKeyboardInputForBoundaryLocked()
                        terminalizePostedAcceptanceForPhysicalInputLocked()
                        advanceAcceptanceEpochLocked()
                        visibleAcceptanceCapture = nil
                        deferredVisibleAcceptanceCapture = nil
                        shouldSwallowPlainTabsUntilCaptureStateChanges = true
                        shouldReleaseSwallowWhenCapturedTabsDrain = true
                        waitingForAcceptanceResolution = true
                        holdsRevokedPlainTabsUntilAcceptanceResolution = true
                        canBufferPlainTabRepeat = false
                        if let physicalDisplayPublisherID {
                            requestOrderedInputBarrierResolutionLocked(
                                .physicalSuggestionClear(
                                    publisherID:
                                        physicalDisplayPublisherID
                                )
                            )
                        } else {
                            requestOrderedInputResetLocked(
                                .physicalSuggestionOwnerUnavailable
                            )
                        }
                        return
                    }
                    var deliveries: [KeyboardEventReplayDelivery] = []
                    var invalidationFlags: [Bool] = []
                    while let next = orderedInputIntents.first,
                          case .keyboard(let nextKeyboard) = next,
                          case .hostReplay = nextKeyboard.purpose {
                        deliveries.append(nextKeyboard.delivery)
                        invalidationFlags.append(
                            nextKeyboard.invalidatesPhysicalSuggestion
                        )
                        orderedInputIntents.removeFirst()
                    }
                    guard !deliveries.isEmpty else { return }
                    let semanticEvents = deliveries.compactMap(\.semanticKeyDownToEmit)
                    if batchInvalidatesPhysicalSuggestion {
                        advanceAcceptanceEpochLocked()
                        visibleAcceptanceCapture = nil
                        deferredVisibleAcceptanceCapture = nil
                        waitingForAcceptanceResolution = !semanticEvents.isEmpty
                        shouldSwallowPlainTabsUntilCaptureStateChanges = true
                        shouldReleaseSwallowWhenCapturedTabsDrain = true
                        canBufferPlainTabRepeat = false
                    }
                    orderedMutationIdentitiesInFlight = semanticEvents.map(
                        OrderedMutationIdentity.init
                    )
                    prefixPreservingMutationIdentitiesInFlight.removeAll()
                    pendingOrderedDeliveryWork.append(OrderedDeliveryWork(
                        delivery: .replayKeyboard(deliveries),
                        authorizationProvider:
                            orderedInputReplayAuthorizationProvider,
                        handler: orderedInputDeliveryHandler,
                        semanticGeneration: semanticDeliveryGeneration,
                        terminalFallback: .replayKeyboard(
                            deliveries.map(\.withoutSemanticKeyDown)
                        ),
                        keyboardInvalidationFlags: invalidationFlags
                    ))
                    return

                case .queuedAutocompleteTab:
                    guard let semanticTab = keyboard.delivery.semanticKeyDownToEmit else {
                        resolveGestureForHostReplayLocked(
                            keyboard.gestureID,
                            emitsSemanticKeyDowns: false
                        )
                        continue
                    }
                    guard let acceptanceCapture = visibleAcceptanceCapture else {
                        // A posted acceptance still owns the next-display
                        // transaction until its session update finishes. Its
                        // successor token may already be deferred, so a queued
                        // physical Tab must not become host navigation in this
                        // narrow post-to-finish window.
                        guard !waitingForAcceptanceResolution,
                              !capturedAcceptanceInFlight,
                              claimedBufferedPlainTabRepeat == nil else {
                            return
                        }
                        resolveGestureForHostReplayLocked(keyboard.gestureID)
                        continue
                    }

                    if acceptanceCapture.dispatchReadiness ==
                            .awaitingAcceptedDraftProof {
                        guard deferQueuedAutocompleteTabUntilAcceptedDraftProofLocked(
                            keyboard,
                            event: semanticTab,
                            acceptanceCapture: acceptanceCapture
                        ) else {
                            requestOrderedInputResetLocked(.replayUnavailable)
                            return
                        }
                        return
                    }

                    // The raw gesture stays retained until acceptance commits or
                    // rejects. Its one semantic Tab is emitted now; all raw phases
                    // are then either discarded together or replayed without a
                    // duplicate semantic event.
                    markGesturePendingAfterSemanticEmissionLocked(keyboard.gestureID)
                    visibleAcceptanceCapture = nil
                    capturedTabs = [CapturedTab(
                        semanticTab,
                        gestureID: keyboard.gestureID,
                        activeTargetProcessIdentifier: targetProcessIdentifier,
                        acceptanceEpoch: acceptanceEpoch,
                        acceptanceToken: acceptanceCapture.token
                    )]
                    capturedSemanticIdentitiesAwaitingProcessing.insert(
                        OrderedMutationIdentity(semanticTab)
                    )
                    shouldSwallowPlainTabsUntilCaptureStateChanges = true
                    shouldReleaseSwallowWhenCapturedTabsDrain = hasOrderedInputBarrier
                    canBufferPlainTabRepeat = false
                    pendingOrderedDeliveryWork.append(OrderedDeliveryWork(
                        delivery: .emitCapturedTab(semanticTab),
                        authorizationProvider: nil,
                        handler: orderedInputDeliveryHandler,
                        semanticGeneration: semanticDeliveryGeneration,
                        terminalFallback: nil
                    ))
                    return

                case .pendingAutocomplete:
                    return
                }
            }
        }

        shouldReleaseSwallowWhenCapturedTabsDrain = false
        if visibleAcceptanceCapture != nil || !waitingForAcceptanceResolution {
            shouldSwallowPlainTabsUntilCaptureStateChanges = false
        }
    }

    /// Detaches posting/emission from the HID callback while retaining a physical
    /// delivery barrier. Tap callbacks queue behind that barrier, so boundary
    /// keys and complete pointer gestures cannot overtake the replay. Current
    /// delivery is all-or-nothing on failure; failed work is retained for the
    /// bounded recovery path instead of posting again under an expired access
    /// authorization.
    private func finishLockedAndPerformPendingDelivery() {
        guard !orderedDeliveryInFlight else {
            lock.unlock()
            return
        }

        guard activeOrderedInputBarrierResolutionIdentifier == nil else {
            lock.unlock()
            return
        }
        if let request = pendingOrderedInputBarrierResolution {
            guard let resolutionHandler =
                    orderedInputBarrierResolutionHandler else {
                lock.unlock()
                return
            }
            let identifier =
                nextOrderedInputBarrierResolutionIdentifier
            nextOrderedInputBarrierResolutionIdentifier &+= 1
            if nextOrderedInputBarrierResolutionIdentifier == 0 {
                nextOrderedInputBarrierResolutionIdentifier = 1
            }
            let resolution = RuntimeOrderedInputBarrierResolution(
                identifier: identifier,
                request: request
            )
            pendingOrderedInputBarrierResolution = nil
            activeOrderedInputBarrierResolutionIdentifier =
                identifier
            lock.unlock()
            orderedDeliveryQueue.async {
                resolutionHandler(resolution)
            }
            return
        }

        let work = pendingOrderedDeliveryWork
        pendingOrderedDeliveryWork.removeAll(keepingCapacity: true)
        guard !work.isEmpty else {
            lock.unlock()
            return
        }

        orderedDeliveryInFlight = true
        orderedPhysicalInvalidationInFlight = work.contains { item in
            RuntimeOrderedInputInvalidationPolicy
                .deliveryInvalidatesPhysicalSuggestion(
                    item.delivery,
                    keyboardInvalidationFlags:
                        item.keyboardInvalidationFlags
                )
        }
        lock.unlock()
        orderedDeliveryQueue.async { [weak self] in
            self?.performOrderedDelivery(work)
        }
    }

    private func performOrderedDelivery(_ work: [OrderedDeliveryWork]) {
        var failedWork: [OrderedDeliveryWork]?
        for (index, item) in work.enumerated() {
            // The TCC proof can block while macOS evaluates access. Do it before
            // entering the gate's ordering lock so the HID callback remains able
            // to enqueue later physical input behind this delivery barrier.
            let authorization = item.authorizationProvider?()
            lock.lock()
            guard let delivery = resolvedDeliveryLocked(for: item) else {
                lock.unlock()
                continue
            }
            if !item.handler(delivery, authorization) {
                var resolvedFailure: [OrderedDeliveryWork] = [
                    OrderedDeliveryWork(
                        delivery: delivery,
                        authorizationProvider: item.authorizationProvider,
                        handler: item.handler,
                        semanticGeneration: semanticDeliveryGeneration,
                        terminalFallback: delivery.withoutSemanticKeyDowns,
                        keyboardInvalidationFlags:
                            item.keyboardInvalidationFlags
                    ),
                ]
                if index + 1 < work.count {
                    resolvedFailure.append(contentsOf: work[(index + 1)...].compactMap {
                        unresolvedItem in
                        guard let unresolvedDelivery = resolvedDeliveryLocked(
                            for: unresolvedItem
                        ) else { return nil }
                        return OrderedDeliveryWork(
                            delivery: unresolvedDelivery,
                            authorizationProvider:
                                unresolvedItem.authorizationProvider,
                            handler: unresolvedItem.handler,
                            semanticGeneration: semanticDeliveryGeneration,
                            terminalFallback:
                                unresolvedDelivery.withoutSemanticKeyDowns,
                            keyboardInvalidationFlags:
                                unresolvedItem.keyboardInvalidationFlags
                        )
                    })
                }
                failedWork = resolvedFailure
                break
            }
            lock.unlock()
        }

        if failedWork == nil {
            lock.lock()
        }
        orderedDeliveryInFlight = false
        orderedPhysicalInvalidationInFlight = false
        if let failedWork {
            let restoredInputCount = restoreFailedDeliveryWorkLocked(failedWork[...])
            if restoredInputCount > 0 {
                orderedDeliveryConsecutiveFailureCount += 1
                orderedDeliveryRecoveryBlocked = true
                if orderedDeliveryConsecutiveFailureCount > 1 {
                    scheduleOrderedDeliveryRetryLocked()
                }
            }
            let shouldNotifyFailure = restoredInputCount == 0 ||
                orderedDeliveryConsecutiveFailureCount == 1
            if shouldNotifyFailure {
                requestOrderedInputResetLocked(.deliveryFailed)
            }
            let failureCount = orderedDeliveryConsecutiveFailureCount
            lock.unlock()
            recordOrderedDeliveryRecovery(
                event: "runtimePipeline.orderedInput.deliveryRetryScheduled",
                failureCount: failureCount,
                retainedInputCount: restoredInputCount
            )
            lock.lock()
            finishLockedAndPerformPendingDelivery()
            return
        }

        let recoveredFailureCount = orderedDeliveryConsecutiveFailureCount
        orderedDeliveryConsecutiveFailureCount = 0
        orderedDeliveryRecoveryBlocked = false
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
        if recoveredFailureCount > 0 {
            recordOrderedDeliveryRecovery(
                event: "runtimePipeline.orderedInput.deliveryRecovered",
                failureCount: recoveredFailureCount,
                retainedInputCount: 0
            )
        }
    }

    private func requestOrderedInputResetLocked(
        _ reason: RuntimeOrderedInputResetReason
    ) {
        requestOrderedInputBarrierResolutionLocked(
            .runtimeReset(reason)
        )
    }

    private func requestOrderedInputBarrierResolutionLocked(
        _ request: RuntimeOrderedInputBarrierResolutionRequest
    ) {
        switch (pendingOrderedInputBarrierResolution, request) {
        case (.none, _):
            pendingOrderedInputBarrierResolution = request

        case (.some(.physicalSuggestionClear), .runtimeReset):
            // A semantic/runtime failure is stronger than a visual clear that
            // has not started yet.
            pendingOrderedInputBarrierResolution = request

        case (
            .some(.physicalSuggestionClear(let existingPublisherID)),
            .physicalSuggestionClear(let incomingPublisherID)
        ) where existingPublisherID != incomingPublisherID:
            pendingOrderedInputBarrierResolution =
                .runtimeReset(.physicalSuggestionOwnerUnavailable)

        case (.some, _):
            break
        }
    }

    /// Delivery failure means no event in the failed item was posted. Put that
    /// item and every unattempted successor back ahead of input captured during
    /// the delivery window so the runtime reset can retry without losing text or
    /// pointer intent.
    private func restoreFailedDeliveryWorkLocked(
        _ failedWork: ArraySlice<OrderedDeliveryWork>
    ) -> Int {
        var restored: [OrderedInputIntent] = []
        for item in failedWork {
            switch item.delivery {
            case .replayKeyboard(let deliveries):
                restored.append(contentsOf: deliveries.enumerated().map {
                    index, delivery in
                    .keyboard(OrderedKeyboardIntent(
                        gestureID: delivery.replay.gestureID,
                        delivery: delivery,
                        purpose: .hostReplay,
                        invalidatesPhysicalSuggestion:
                            item.keyboardInvalidationFlags.flatMap { flags in
                                flags.indices.contains(index)
                                    ? flags[index]
                                    : nil
                            } ?? delivery.semanticKeyDownToEmit.map(
                                hostReplayInvalidatesPhysicalSuggestion
                            ) ?? true
                    ))
                })
                for delivery in deliveries {
                    guard let semanticEvent = delivery.semanticKeyDownToEmit else {
                        continue
                    }
                    if let index = orderedMutationIdentitiesInFlight.firstIndex(
                        where: { $0.matches(semanticEvent) }
                    ) {
                        let identity = orderedMutationIdentitiesInFlight.remove(at: index)
                        prefixPreservingMutationIdentitiesInFlight.remove(identity)
                    }
                }
            case .replayPointer(let replay):
                restored.append(.pointer(replay))
            case .emitCapturedTab(let event):
                capturedSemanticIdentitiesAwaitingProcessing.remove(
                    OrderedMutationIdentity(event)
                )
                guard let captured = capturedTabs.first(where: { $0.matches(event) }) else {
                    continue
                }
                capturedTabs.removeAll(where: { $0.gestureID == captured.gestureID })
                // This Tab was already bound to a physically visible
                // autocomplete contract. Failure to deliver its semantic
                // acceptance event can reset runtime state, but it must never
                // reinterpret the user's acceptance gesture as host focus
                // navigation or indentation.
                resolveGestureAsAcceptedLocked(captured.gestureID)
            }
        }
        orderedInputIntents.insert(contentsOf: restored, at: 0)
        return orderedInputIntents.count
    }

    private func scheduleOrderedDeliveryRetryLocked() {
        guard !orderedDeliveryRetryScheduled else { return }
        orderedDeliveryRetryScheduled = true
        let exponent = min(max(0, orderedDeliveryConsecutiveFailureCount - 1), 5)
        let delayMilliseconds = min(2_000, 100 * (1 << exponent))
        orderedDeliveryQueue.asyncAfter(
            deadline: .now() + .milliseconds(delayMilliseconds)
        ) { [weak self] in
            self?.retryRetainedOrderedInput()
        }
    }

    private func retryRetainedOrderedInput() {
        lock.lock()
        orderedDeliveryRetryScheduled = false
        guard orderedDeliveryRecoveryBlocked,
              !orderedDeliveryInFlight else {
            lock.unlock()
            return
        }
        if activeOrderedInputBarrierResolutionIdentifier != nil ||
            pendingOrderedInputBarrierResolution != nil {
            scheduleOrderedDeliveryRetryLocked()
            lock.unlock()
            return
        }
        orderedDeliveryRecoveryBlocked = false
        drainOrderedInputIfReadyLocked()
        if pendingOrderedDeliveryWork.isEmpty,
           !orderedInputIntents.isEmpty {
            orderedDeliveryRecoveryBlocked = true
            orderedDeliveryConsecutiveFailureCount += 1
            scheduleOrderedDeliveryRetryLocked()
        }
        finishLockedAndPerformPendingDelivery()
    }

    private func recordOrderedDeliveryRecovery(
        event: String,
        failureCount: Int,
        retainedInputCount: Int
    ) {
        #if DEBUG
        RuntimePipelineDiagnostics.record(
            event,
            fields: [
                "failureCount": String(failureCount),
                "retainedInputCount": String(retainedInputCount),
            ]
        )
        #else
        _ = event
        _ = failureCount
        _ = retainedInputCount
        #endif
    }

    private func finishProtectedPasteboardLease(_ leaseID: UInt64) {
        pasteboardLeaseLock.lock()
        let removedLease = protectedPasteboardLeaseIDs.remove(leaseID) != nil
        let didFinishFinalLease = protectedPasteboardLeaseIDs.isEmpty
        pasteboardLeaseLock.unlock()

        guard removedLease, didFinishFinalLease else { return }
        lock.lock()
        waitingForProtectedPasteboardLease = false
        drainOrderedInputIfReadyLocked()
        finishLockedAndPerformPendingDelivery()
    }

    private func protectedPasteboardLeaseIsCurrent(_ leaseID: UInt64) -> Bool {
        pasteboardLeaseLock.lock()
        defer { pasteboardLeaseLock.unlock() }
        return protectedPasteboardLeaseIDs == [leaseID]
    }

    private func recordSwallowedTab(_ diagnostic: SwallowedTabDiagnostic) {
        #if DEBUG
        Task.detached(priority: .utility) {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.tabCapture.swallowed",
                appBundleId: diagnostic.appBundleId,
                fields: diagnostic.fields
            )
        }
        #else
        _ = diagnostic
        #endif
    }

}
