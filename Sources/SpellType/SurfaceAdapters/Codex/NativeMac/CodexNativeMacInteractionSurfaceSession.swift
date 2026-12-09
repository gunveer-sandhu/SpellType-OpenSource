import ApplicationServices
import Darwin
import Dispatch
import Foundation
import SpellTypeAccessibility
import SpellTypeInputEvents

private struct CodexUncheckedAXRoot: @unchecked Sendable {
    let element: AXUIElement
}

/// App-neutral, content-free facts about Codex' currently focused writing
/// surface. Runtime orchestration can make lifecycle decisions from this value
/// without receiving live AX elements.
public struct CodexFocusedWritingSurfaceState: Equatable, Sendable {
    public let rootProcessMatched: Bool
    public let route: OpenAIDesktopSurfaceRoute
    public let writingTarget: OpenAIDesktopWritingTarget?

    public var isResponseAnnotationComment: Bool {
        rootProcessMatched &&
            route == .codex &&
            writingTarget == .responseAnnotationComment
    }

    public var isTaskComposer: Bool {
        rootProcessMatched &&
            route == .codex &&
            writingTarget == .taskComposer
    }
}

/// One atomic read of the focused surface plus the result of binding the
/// pending response selection when that surface is Codex' annotation editor.
public struct CodexResponseAnnotationPopupInspection: Sendable {
    public let surface: CodexFocusedWritingSurfaceState
    public let bindingResult: CodexResponseAnnotationPopupBindingResult?
    /// Present only when the physical focus-boundary generation stayed stable
    /// across the focused-surface read and popup binding operation.
    public let stableFocusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot?
}

/// Content-free evidence about a pointer target. SurfaceAdapters owns both the
/// live hit test and the cached AX proof; Runtime only consumes the result.
public struct CodexResponseAnnotationActivationTargetEvaluation:
    Equatable,
    Sendable
{
    public let cachedTargetWasAvailable: Bool
    public let cachedTargetPhysicalInputWasAdjacent: Bool
    public let cachedTargetMatched: Bool
    public let liveTargetMatched: Bool
    public let alreadyPublishedAnnotationTarget: Bool

    public init(
        cachedTargetWasAvailable: Bool,
        cachedTargetPhysicalInputWasAdjacent: Bool,
        cachedTargetMatched: Bool,
        liveTargetMatched: Bool,
        alreadyPublishedAnnotationTarget: Bool
    ) {
        self.cachedTargetWasAvailable =
            cachedTargetWasAvailable
        self.cachedTargetPhysicalInputWasAdjacent =
            cachedTargetPhysicalInputWasAdjacent
        self.cachedTargetMatched = cachedTargetMatched
        self.liveTargetMatched = liveTargetMatched
        self.alreadyPublishedAnnotationTarget =
            alreadyPublishedAnnotationTarget
    }

    public var targetWasProven: Bool {
        cachedTargetMatched || liveTargetMatched
    }
}

/// Aggregate output from the bounded AX settlement pass. The selected content
/// remains inside the capture store; diagnostics receive content-free facts.
public struct CodexResponseSelectionSettlementResult: Sendable {
    public let sealed: Bool
    public let capturedAny: Bool
    public let attempts: Int
    public let facts: CodexResponseSelectionSettlementFacts
    public let captureAttemptOutcome:
        CodexResponseSelectionCaptureAttemptOutcome?
    public let activationTargetProofAvailable: Bool
    public let activationTargetProofAttempts: Int
    public let clearedOwnedCapture: Bool
}

public struct CodexResponseSelectionGesture: Sendable {
    public let selectionIdentifier: UInt64
    public let physicalGestureIdentifier: UInt64
    public let processIdentifier: pid_t
    public let focusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot
}

public struct CodexResponseSelectionSettlementCompletion: Sendable {
    public let clearedResponseSelection: Bool
}

/// Immutable handoff created synchronously when pointer-up closes the physical
/// gesture. Runtime can schedule the bounded AX settlement without keeping the
/// ordered physical-input stream behind its retry delays.
public struct CodexResponseSelectionSettlementRequest: Sendable {
    public let gesture: CodexResponseSelectionGesture
    public let observationSequence: UInt64
    fileprivate let allowsPostReleaseCapture: Bool
    fileprivate let confirmsFinalDeliveredDrag: Bool
    fileprivate let deliveredDragCaptureTask:
        Task<CodexResponseSelectionCaptureAttemptOutcome, Never>?
    fileprivate let completedDeliveredDragCaptureOutcome:
        CodexResponseSelectionCaptureAttemptOutcome?
}

public enum CodexResponseSelectionPointerDownDisposition:
    Equatable,
    Sendable
{
    case captureCurrentSelection
    case invalidate
}

public enum CodexResponseAnnotationActivationAbandonReason:
    String,
    Equatable,
    Sendable
{
    case incompatible
    case cancelled
    case superseded
}

/// A host-owned terminal fact from Codex annotation activation. Runtime may
/// decide how a writing-context transition responds to this fact, but Surface
/// never performs or sequences that transition.
public enum CodexResponseAnnotationActivationDisposition:
    Equatable,
    Sendable
{
    case popupBound
    case timedOut
    case abandoned(
        CodexResponseAnnotationActivationAbandonReason
    )

    var diagnosticOutcome: String {
        switch self {
        case .popupBound:
            return "success"
        case .timedOut:
            return "timeout"
        case .abandoned(let reason):
            return reason.rawValue
        }
    }
}

public struct CodexResponseAnnotationActivationCompletion:
    Sendable
{
    public let disposition:
        CodexResponseAnnotationActivationDisposition
    public let processIdentifier: pid_t
    public let clearedResponseSelection: Bool
    /// The immutable focus proof owned by the successful popup inspection.
    /// Runtime must not replace it with a snapshot taken at completion time.
    public let stableFocusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot?
}

public struct CodexResponseAnnotationActivationGesture:
    Sendable
{
    public let processIdentifier: pid_t
    public let physicalGestureIdentifier: UInt64
    public let pointerSequence: UInt64
    public let focusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot?
    public let selectionIdentity:
        CodexResponseSelectionCaptureIdentity?

    init(
        processIdentifier: pid_t,
        physicalGestureIdentifier: UInt64,
        pointerSequence: UInt64,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot?,
        selectionIdentity:
            CodexResponseSelectionCaptureIdentity?
    ) {
        self.processIdentifier = processIdentifier
        self.physicalGestureIdentifier =
            physicalGestureIdentifier
        self.pointerSequence = pointerSequence
        self.focusBoundarySnapshot =
            focusBoundarySnapshot
        self.selectionIdentity = selectionIdentity
    }
}

public struct CodexPointerDownInteractionResult: Sendable {
    public enum Kind: Equatable, Sendable {
        case boundAnnotationEditing
        case invalid
        case responseSelectionStarted
        case annotationActivationStarted
        case annotationTargetAlreadyPublished
    }

    public let kind: Kind
    public let activationGesture:
        CodexResponseAnnotationActivationGesture?
    public let clearedResponseSelection: Bool

    fileprivate init(
        kind: Kind,
        activationGesture:
            CodexResponseAnnotationActivationGesture? = nil,
        clearedResponseSelection: Bool = false
    ) {
        self.kind = kind
        self.activationGesture = activationGesture
        self.clearedResponseSelection =
            clearedResponseSelection
    }
}

public enum CodexPointerDragInteractionResult:
    Equatable,
    Sendable
{
    case boundAnnotationEditing
    case invalid
    case selectionContinued
    case annotationActivationBecameSelection
}

public struct CodexPointerUpInteractionResult: Sendable {
    public enum Kind: Equatable, Sendable {
        case boundAnnotationEditing
        case invalid
        case annotationActivationReleased
        case responseSelectionSettlementRequested
        case ignored
    }

    public let kind: Kind
    public let activationGesture:
        CodexResponseAnnotationActivationGesture?
    public let selectionSettlementRequest:
        CodexResponseSelectionSettlementRequest?
    public let clearedResponseSelection: Bool

    fileprivate init(
        kind: Kind,
        activationGesture:
            CodexResponseAnnotationActivationGesture? = nil,
        selectionSettlementRequest:
            CodexResponseSelectionSettlementRequest? = nil,
        clearedResponseSelection: Bool = false
    ) {
        self.kind = kind
        self.activationGesture = activationGesture
        self.selectionSettlementRequest =
            selectionSettlementRequest
        self.clearedResponseSelection =
            clearedResponseSelection
    }
}

/// Stateful host boundary for Codex response selection and response-annotation
/// interaction. It owns the AX root, capture store, cached activation proof,
/// focused-window binding, and settlement reads. Cross-layer product-context
/// transitions remain in CodexRuntimeAdapter.
@MainActor
public final class CodexNativeMacInteractionSurfaceSession {
    private enum AnnotationActivationAttemptDisposition {
        case bindPopup
        case retry
        case incompatible
        case timeout
    }

    private struct StableAnnotationActivationTarget {
        let selectionIdentifier: UInt64
        let processIdentifier: pid_t
        let selectionObservationSequence: UInt64
        let physicalInputSnapshot:
            HostPhysicalInputCaptureFence.Snapshot
        let proof: CodexResponseAnnotationActivationTargetProof
    }

    private struct PendingDeliveredSelectionDragCapture:
        @unchecked Sendable
    {
        let observation: PointerEventObservation
        let selectionIdentifier: UInt64
        let snapshotAttemptOutcome:
            CodexResponseSelectionCaptureAttemptOutcome
        let snapshot:
            CodexResponseSelectionCaptureReader.DeliveredDragSnapshot?
    }

    /// AX proof captured at exact host delivery before ordered Application
    /// routing has necessarily reached this gesture. It remains provisional
    /// until the same event number, sequence, gesture, and process arrive
    /// through the normal routed pointer lifecycle.
    private struct ProvisionalDeliveredSelectionDragCapture:
        @unchecked Sendable
    {
        let observation: PointerEventObservation
        let snapshotAttemptOutcome:
            CodexResponseSelectionCaptureAttemptOutcome
        let snapshot:
            CodexResponseSelectionCaptureReader.DeliveredDragSnapshot?
    }

    private let rootProvider: @MainActor (pid_t) -> AXUIElement?
    private let responseSelectionStore:
        CodexResponseSelectionCaptureStore
    private var stableSelectionFocusBoundary:
        (
            processIdentifier: pid_t,
            snapshot: HostFocusBoundaryCaptureFence.Snapshot
        )?
    private var stableAnnotationActivationTarget:
        StableAnnotationActivationTarget?
    private var activePhysicalPointerGestureIdentifier: UInt64?
    private var settlingPhysicalPointerGestureIdentifier: UInt64?
    private var activeSelectionIdentifier: UInt64?
    private var activeSelectionFocusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot?
    private var hadSelectionDrag = false
    private var latestSelectionDragObservationSequence: UInt64?
    private var pendingHostDeliveredSelectionDrag:
        PendingDeliveredSelectionDragCapture?
    private var provisionalDeliveredSelectionDragCaptures:
        [Int64: ProvisionalDeliveredSelectionDragCapture] = [:]
    private static let provisionalDeliveredSelectionDragCaptureLimit = 32
    /// A routed pointer-up/reset is terminal for drag proof from that physical
    /// gesture. This bounded fence rejects any AppKit callback that was queued
    /// before the terminal but reaches Surface afterward.
    private var closedPhysicalPointerGestureIdentifiers:
        Set<UInt64> = []
    private var closedPhysicalPointerGestureIdentifierOrder:
        [UInt64] = []
    private static let closedPhysicalPointerGestureIdentifierLimit = 64
    private var inFlightSelectionDragObservationSequence: UInt64?
    private var completedSelectionDragCaptureObservationSequence: UInt64?
    private var completedSelectionDragCaptureOutcome:
        CodexResponseSelectionCaptureAttemptOutcome?
    private var selectionDragCaptureTask:
        Task<CodexResponseSelectionCaptureAttemptOutcome, Never>?
    private var selectionDragCaptureGeneration: UInt64 = 1
    private var pendingAnnotationActivationGestureIdentifier: UInt64?
    private var releasedAnnotationActivationGestureIdentifier: UInt64?
    private var boundAnnotationEditingPointerGestureIdentifier: UInt64?
    private var nextKeyboardSelectionGestureIdentifier =
        UInt64.max / 2
    private var selectionSettlementTask: Task<Void, Never>?
    private var selectionSettlementGeneration: UInt64 = 1
    private var annotationActivationValidationTask:
        Task<Void, Never>?
    private var annotationActivationValidationGeneration:
        UInt64 = 1
    private static let annotationActivationRetryDelayNanoseconds:
        UInt64 = 100_000_000
    private static let annotationActivationAttemptLimit = 8
    private static let annotationActivationTaskComposerAttemptLimit =
        8

    public init(
        rootProvider:
            @escaping @MainActor (pid_t) -> AXUIElement?,
        responseSelectionStore:
            CodexResponseSelectionCaptureStore
    ) {
        self.rootProvider = rootProvider
        self.responseSelectionStore = responseSelectionStore
    }

    public static func responseSelectionPointerDownDisposition(
        _ observation: PointerEventObservation
    ) -> CodexResponseSelectionPointerDownDisposition {
        guard observation.phase == .down,
              observation.button == .primary,
              !observation.hasAnyModifier,
              (observation.targetProcessIdentifier ?? 0) > 0,
              observation.gestureIdentifier > 0 else {
            return .invalidate
        }
        return .captureCurrentSelection
    }

    public static func mayCreateKeyboardResponseSelection(
        _ event: KeystrokeEvent
    ) -> Bool {
        guard event.modifiers.contains(.shift) else {
            return false
        }
        if case .navigation = event.type {
            return true
        }
        return false
    }

    public func shouldAttemptResponseAnnotationActivation(
        clickCount: Int
    ) -> Bool {
        clickCount < 2 &&
            responseSelectionStore.hasStablePendingCapture
    }

    public func beginPointerDownInteraction(
        _ observation: PointerEventObservation,
        route: OpenAIDesktopSurfaceRoute,
        targetIsSupported: Bool
    ) -> CodexPointerDownInteractionResult {
        reopenPhysicalPointerGesture(
            observation.gestureIdentifier
        )
        // A new physical gesture supersedes settlement work transferred by the
        // preceding pointer-up, including clicks that route to an annotation
        // editor or to an unsupported surface.
        cancelPendingResponseSelectionSettlement()
        if targetIsSupported,
           beginBoundAnnotationEditingPointerGestureIfPossible(
               observation
           ) {
            return CodexPointerDownInteractionResult(
                kind: .boundAnnotationEditing
            )
        }

        cancelResponseAnnotationActivationValidation()
        prepareForPointerDown()
        guard targetIsSupported,
              route != .chatGPT,
              Self.responseSelectionPointerDownDisposition(
                  observation
              ) == .captureCurrentSelection,
              let processIdentifier =
                observation.targetProcessIdentifier else {
            return CodexPointerDownInteractionResult(
                kind: .invalid
            )
        }

        let shouldAttemptActivation =
            shouldAttemptResponseAnnotationActivation(
                clickCount: observation.clickCount
            )
        let evaluation = shouldAttemptActivation
            ? responseAnnotationActivationTargetEvaluation(
                processIdentifier: processIdentifier,
                screenLocation: observation.screenLocation,
                physicalInputSnapshot:
                    observation.physicalInputCaptureSnapshot
            )
            : nil
        if let evaluation {
            CodexSurfaceDiagnostics
                .recordAnnotationActivationTargetEvaluation(
                    pointerSequence:
                        observation.sequence,
                    processIdentifier:
                        processIdentifier,
                    hadScreenLocation:
                        observation.screenLocation != nil,
                    evaluation: evaluation
                )
        }
        if let evaluation,
           evaluation.targetWasProven {
            guard let selectionIdentity =
                    stablePendingResponseSelectionIdentity(
                        processIdentifier:
                            processIdentifier
                    ) else {
                clearResponseSelection()
                return CodexPointerDownInteractionResult(
                    kind: .invalid,
                    clearedResponseSelection: true
                )
            }
            beginAnnotationActivationPointerGesture(
                observation
            )
            return CodexPointerDownInteractionResult(
                kind: .annotationActivationStarted,
                activationGesture:
                    CodexResponseAnnotationActivationGesture(
                        processIdentifier:
                            processIdentifier,
                        physicalGestureIdentifier:
                            observation.gestureIdentifier,
                        pointerSequence:
                            observation.sequence,
                        focusBoundarySnapshot:
                            observation
                                .focusBoundarySnapshot,
                        selectionIdentity:
                            selectionIdentity
                    )
            )
        }
        if let evaluation,
           evaluation.alreadyPublishedAnnotationTarget {
            beginAnnotationActivationPointerGesture(
                observation
            )
            return CodexPointerDownInteractionResult(
                kind:
                    .annotationTargetAlreadyPublished,
                activationGesture:
                    CodexResponseAnnotationActivationGesture(
                        processIdentifier:
                            processIdentifier,
                        physicalGestureIdentifier:
                            observation.gestureIdentifier,
                        pointerSequence:
                            observation.sequence,
                        focusBoundarySnapshot:
                            observation
                                .focusBoundarySnapshot,
                        selectionIdentity: nil
                    )
            )
        }
        let started = beginPointerResponseSelection(
            observation: observation,
            processIdentifier: processIdentifier
        )
        return CodexPointerDownInteractionResult(
            kind: started
                ? .responseSelectionStarted
                : .invalid
        )
    }

    public func continuePointerDragInteraction(
        _ observation: PointerEventObservation,
        targetIsSupported: Bool
    ) -> CodexPointerDragInteractionResult {
        if boundAnnotationEditingPointerGestureIsActive(
            observation.gestureIdentifier
        ) {
            return .boundAnnotationEditing
        }
        guard targetIsSupported,
              observation.button == .primary,
              !observation.hasAnyModifier,
              let processIdentifier =
                observation.targetProcessIdentifier,
              processIdentifier > 0,
              observation.gestureIdentifier > 0 else {
            return .invalid
        }
        let becameSelection =
            pointerDragRequiresSelectionStart(
                observation.gestureIdentifier
            )
        if becameSelection {
            guard beginPointerResponseSelection(
                    observation: observation,
                    processIdentifier:
                        processIdentifier
                  ) else {
                return .invalid
            }
        }
        notePointerDrag(
            observation.gestureIdentifier
        )
        hadSelectionDrag = true
        latestSelectionDragObservationSequence =
            observation.sequence
        return becameSelection
            ? .annotationActivationBecameSelection
            : .selectionContinued
    }

    /// Captures Codex' selected-marker proof while the physical drag still
    /// owns it. Codex clears that WebArea marker at mouse-up when it publishes
    /// the selection action, so post-release settlement is only a fallback for
    /// non-drag selections. A later drag observation supersedes an earlier
    /// proof even when its read fails; pointer-up may seal only the exact final
    /// drag observation.
    public func captureHostDeliveredResponseSelectionDrag(
        _ observation: PointerEventObservation
    ) {
        guard observation.phase == .dragged,
              observation.button == .primary,
              !observation.hasAnyModifier,
              let processIdentifier =
                observation.targetProcessIdentifier,
              processIdentifier > 0,
              observation.gestureIdentifier > 0 else {
            return
        }
        guard !closedPhysicalPointerGestureIdentifiers
                .contains(
                    observation.gestureIdentifier
                ) else {
            discardProvisionalDeliveredSelectionDragCaptures(
                gestureIdentifier:
                    observation.gestureIdentifier
            )
            return
        }

        let routedInteractionIsReady =
            activePhysicalPointerGestureIdentifier ==
                observation.gestureIdentifier &&
            activeSelectionIdentifier != nil &&
            latestSelectionDragObservationSequence ==
                observation.sequence
        let cachedProvisionalCapture =
            takeProvisionalDeliveredSelectionDragCapture(
                matching: observation
            )
        let reusableCachedProvisionalCapture =
            cachedProvisionalCapture.flatMap {
                $0.snapshot == nil ? nil : $0
            }
        guard routedInteractionIsReady else {
            let provisionalCapture =
                reusableCachedProvisionalCapture ??
                makeProvisionalDeliveredSelectionDragCapture(
                    observation,
                    processIdentifier: processIdentifier
                )
            storeProvisionalDeliveredSelectionDragCapture(
                provisionalCapture
            )
            return
        }
        if pendingHostDeliveredSelectionDrag?
                .observation.sequence == observation.sequence ||
            inFlightSelectionDragObservationSequence ==
                observation.sequence ||
            completedSelectionDragCaptureObservationSequence ==
                observation.sequence {
            return
        }
        guard let selectionIdentifier =
                activeSelectionIdentifier else {
            return
        }
        let provisionalCapture =
            reusableCachedProvisionalCapture ??
            makeProvisionalDeliveredSelectionDragCapture(
                observation,
                processIdentifier: processIdentifier
            )
        pendingHostDeliveredSelectionDrag =
            PendingDeliveredSelectionDragCapture(
                observation: observation,
                selectionIdentifier: selectionIdentifier,
                snapshotAttemptOutcome:
                    provisionalCapture.snapshotAttemptOutcome,
                snapshot: provisionalCapture.snapshot
            )
        guard selectionDragCaptureTask == nil else { return }
        let generation = selectionDragCaptureGeneration
        selectionDragCaptureTask =
            Task { @MainActor [weak self] in
                guard let self else {
                    return .storeMissingGesture
                }
                var lastOutcome:
                    CodexResponseSelectionCaptureAttemptOutcome =
                        .storeMissingGesture
                var lastObservationSequence: UInt64?
                while selectionDragCaptureGeneration == generation,
                      !Task.isCancelled,
                      let next = pendingHostDeliveredSelectionDrag {
                    pendingHostDeliveredSelectionDrag = nil
                    lastObservationSequence = next.observation.sequence
                    inFlightSelectionDragObservationSequence =
                        next.observation.sequence
                    if let snapshot = next.snapshot {
                        lastOutcome =
                            await captureDeliveredResponseSelectionOffMain(
                                snapshot: snapshot,
                                selectionIdentifier:
                                    next.selectionIdentifier,
                                physicalGestureIdentifier:
                                    next.observation.gestureIdentifier,
                                observationSequence:
                                    next.observation.sequence
                            )
                    } else {
                        lastOutcome = next.snapshotAttemptOutcome
                    }
                    guard selectionDragCaptureGeneration == generation else {
                        return lastOutcome
                    }
                    if inFlightSelectionDragObservationSequence ==
                            next.observation.sequence {
                        inFlightSelectionDragObservationSequence = nil
                    }
                }
                guard selectionDragCaptureGeneration == generation else {
                    return lastOutcome
                }
                inFlightSelectionDragObservationSequence = nil
                completedSelectionDragCaptureObservationSequence =
                    lastObservationSequence
                completedSelectionDragCaptureOutcome = lastOutcome
                selectionDragCaptureTask = nil
                return lastOutcome
            }
    }

    private func makeProvisionalDeliveredSelectionDragCapture(
        _ observation: PointerEventObservation,
        processIdentifier: pid_t
    ) -> ProvisionalDeliveredSelectionDragCapture {
        let snapshotAttempt =
            CodexResponseSelectionCaptureReader
                .deliveredDragSnapshotAttempt(
                    from: rootProvider(processIdentifier),
                    processIdentifier: processIdentifier,
                    allowsWindowScan: false
                )
        return ProvisionalDeliveredSelectionDragCapture(
            observation: observation,
            snapshotAttemptOutcome: snapshotAttempt.outcome,
            snapshot: snapshotAttempt.snapshot
        )
    }

    private func takeProvisionalDeliveredSelectionDragCapture(
        matching observation: PointerEventObservation
    ) -> ProvisionalDeliveredSelectionDragCapture? {
        guard let mouseEventNumber =
                observation.mouseEventNumber,
              let capture =
                provisionalDeliveredSelectionDragCaptures
                    .removeValue(forKey: mouseEventNumber),
              capture.observation.sequence == observation.sequence,
              capture.observation.gestureIdentifier ==
                observation.gestureIdentifier,
              capture.observation.targetProcessIdentifier ==
                observation.targetProcessIdentifier else {
            return nil
        }
        return capture
    }

    private func storeProvisionalDeliveredSelectionDragCapture(
        _ capture: ProvisionalDeliveredSelectionDragCapture
    ) {
        guard let mouseEventNumber =
                capture.observation.mouseEventNumber else {
            return
        }
        provisionalDeliveredSelectionDragCaptures[
            mouseEventNumber
        ] = capture
        guard provisionalDeliveredSelectionDragCaptures.count >
                Self.provisionalDeliveredSelectionDragCaptureLimit else {
            return
        }
        let overflow =
            provisionalDeliveredSelectionDragCaptures.count -
            Self.provisionalDeliveredSelectionDragCaptureLimit
        let oldestKeys = provisionalDeliveredSelectionDragCaptures
            .sorted {
                $0.value.observation.sequence <
                    $1.value.observation.sequence
            }
            .prefix(overflow)
            .map(\.key)
        for key in oldestKeys {
            provisionalDeliveredSelectionDragCaptures
                .removeValue(forKey: key)
        }
    }

    private func discardProvisionalDeliveredSelectionDragCaptures(
        gestureIdentifier: UInt64
    ) {
        provisionalDeliveredSelectionDragCaptures =
            provisionalDeliveredSelectionDragCaptures.filter {
                $0.value.observation.gestureIdentifier !=
                    gestureIdentifier
            }
    }

    private func closePhysicalPointerGesture(
        _ gestureIdentifier: UInt64
    ) {
        guard gestureIdentifier > 0 else { return }
        discardProvisionalDeliveredSelectionDragCaptures(
            gestureIdentifier: gestureIdentifier
        )
        guard closedPhysicalPointerGestureIdentifiers
                .insert(gestureIdentifier)
                .inserted else {
            return
        }
        closedPhysicalPointerGestureIdentifierOrder.append(
            gestureIdentifier
        )
        if closedPhysicalPointerGestureIdentifierOrder.count >
                Self
                    .closedPhysicalPointerGestureIdentifierLimit {
            let overflow =
                closedPhysicalPointerGestureIdentifierOrder.count -
                Self
                    .closedPhysicalPointerGestureIdentifierLimit
            let removed = Array(
                closedPhysicalPointerGestureIdentifierOrder
                    .prefix(overflow)
            )
            closedPhysicalPointerGestureIdentifierOrder.removeFirst(
                overflow
            )
            for identifier in removed {
                closedPhysicalPointerGestureIdentifiers.remove(
                    identifier
                )
            }
        }
    }

    private func reopenPhysicalPointerGesture(
        _ gestureIdentifier: UInt64
    ) {
        guard closedPhysicalPointerGestureIdentifiers.remove(
            gestureIdentifier
        ) != nil else {
            return
        }
        closedPhysicalPointerGestureIdentifierOrder.removeAll {
            $0 == gestureIdentifier
        }
    }

    private func closeKnownPhysicalPointerGestures() {
        var gestureIdentifiers = Set(
            [
                activePhysicalPointerGestureIdentifier,
                settlingPhysicalPointerGestureIdentifier,
                pendingAnnotationActivationGestureIdentifier,
                releasedAnnotationActivationGestureIdentifier,
                boundAnnotationEditingPointerGestureIdentifier,
                pendingHostDeliveredSelectionDrag?
                    .observation.gestureIdentifier,
            ].compactMap { $0 }
        )
        gestureIdentifiers.formUnion(
            provisionalDeliveredSelectionDragCaptures.values
                .map {
                    $0.observation.gestureIdentifier
                }
        )
        for gestureIdentifier in gestureIdentifiers {
            closePhysicalPointerGesture(
                gestureIdentifier
            )
        }
    }

    public func completePointerUpInteraction(
        _ observation: PointerEventObservation,
        targetIsSupported: Bool
    ) -> CodexPointerUpInteractionResult {
        closePhysicalPointerGesture(
            observation.gestureIdentifier
        )
        defer {
            discardProvisionalDeliveredSelectionDragCaptures(
                gestureIdentifier: observation.gestureIdentifier
            )
        }
        if finishBoundAnnotationEditingPointerGestureIfOwned(
            observation.gestureIdentifier
        ) {
            return CodexPointerUpInteractionResult(
                kind: .boundAnnotationEditing
            )
        }
        guard targetIsSupported,
              let processIdentifier =
                observation.targetProcessIdentifier,
              processIdentifier > 0,
              observation.gestureIdentifier > 0 else {
            return CodexPointerUpInteractionResult(
                kind: .invalid
            )
        }
        if releaseAnnotationActivationPointerGestureIfPending(
            observation.gestureIdentifier
        ) {
            guard activePointerGestureMatches(
                observation.gestureIdentifier
            ) else {
                return CodexPointerUpInteractionResult(
                    kind: .ignored
                )
            }
            return CodexPointerUpInteractionResult(
                kind: .annotationActivationReleased,
                activationGesture:
                    CodexResponseAnnotationActivationGesture(
                        processIdentifier:
                            processIdentifier,
                        physicalGestureIdentifier:
                            observation.gestureIdentifier,
                        pointerSequence:
                            observation.sequence,
                        focusBoundarySnapshot:
                            observation
                                .focusBoundarySnapshot,
                        selectionIdentity:
                            stablePendingResponseSelectionIdentity(
                                processIdentifier:
                                    processIdentifier
                            )
                    )
            )
        }
        let latestDragObservationSequence =
            latestSelectionDragObservationSequence
        guard let gesture =
                takePointerResponseSelectionForCompletion(
                    gestureIdentifier:
                        observation.gestureIdentifier,
                    processIdentifier:
                        processIdentifier
                ) else {
            return CodexPointerUpInteractionResult(
                kind: .ignored
            )
        }
        let settlementRequest:
            CodexResponseSelectionSettlementRequest
        if hadSelectionDrag {
            guard let finalDragObservationSequence =
                    latestDragObservationSequence else {
                cancelPendingSelectionDragCapture()
                hadSelectionDrag = false
                clearResponseSelection()
                abandonSettlingPointerResponseSelection(
                    gestureIdentifier:
                        gesture.physicalGestureIdentifier
                )
                return CodexPointerUpInteractionResult(
                    kind: .ignored,
                    clearedResponseSelection: true
                )
            }
            let facts = responseSelectionStore.settlementFacts(
                selectionIdentifier: gesture.selectionIdentifier,
                processIdentifier: gesture.processIdentifier,
                observationSequence: finalDragObservationSequence
            )
            let captureTaskCoversFinalDrag =
                selectionDragCaptureTask != nil &&
                (
                    inFlightSelectionDragObservationSequence ==
                        finalDragObservationSequence ||
                    pendingHostDeliveredSelectionDrag?
                        .observation.sequence ==
                        finalDragObservationSequence
                )
            let completedAttemptCoversFinalDrag =
                completedSelectionDragCaptureObservationSequence ==
                    finalDragObservationSequence
            guard (
                facts.sequenceMatchedLatest &&
                    facts.hasCorroboratedWindow
            ) || captureTaskCoversFinalDrag ||
                    completedAttemptCoversFinalDrag else {
                cancelPendingSelectionDragCapture()
                hadSelectionDrag = false
                latestSelectionDragObservationSequence = nil
                _ = responseSelectionStore.clearIfOwned(
                    selectionIdentifier: gesture.selectionIdentifier,
                    processIdentifier: gesture.processIdentifier,
                    physicalGestureIdentifier:
                        gesture.physicalGestureIdentifier
                )
                stableSelectionFocusBoundary = nil
                stableAnnotationActivationTarget = nil
                abandonSettlingPointerResponseSelection(
                    gestureIdentifier:
                        gesture.physicalGestureIdentifier
                )
                return CodexPointerUpInteractionResult(
                    kind: .ignored,
                    clearedResponseSelection: true
                )
            }
            settlementRequest =
                CodexResponseSelectionSettlementRequest(
                    gesture: gesture,
                    observationSequence:
                        finalDragObservationSequence,
                    allowsPostReleaseCapture: false,
                    confirmsFinalDeliveredDrag: true,
                    deliveredDragCaptureTask:
                        captureTaskCoversFinalDrag
                            ? selectionDragCaptureTask
                            : nil,
                    completedDeliveredDragCaptureOutcome:
                        completedAttemptCoversFinalDrag
                            ? completedSelectionDragCaptureOutcome
                            : nil
                )
        } else {
            cancelPendingSelectionDragCapture()
            settlementRequest =
                CodexResponseSelectionSettlementRequest(
                    gesture: gesture,
                    observationSequence: observation.sequence,
                    allowsPostReleaseCapture: true,
                    confirmsFinalDeliveredDrag: false,
                    deliveredDragCaptureTask: nil,
                    completedDeliveredDragCaptureOutcome: nil
                )
        }
        latestSelectionDragObservationSequence = nil
        hadSelectionDrag = false
        return CodexPointerUpInteractionResult(
            kind:
                .responseSelectionSettlementRequested,
            selectionSettlementRequest:
                settlementRequest
        )
    }

    public func annotationActivationGestureIsCurrent(
        _ gesture:
            CodexResponseAnnotationActivationGesture,
        requiresPointerDown: Bool
    ) -> Bool {
        guard activePhysicalPointerGestureIdentifier ==
                gesture.physicalGestureIdentifier else {
            return false
        }
        if requiresPointerDown,
           pendingAnnotationActivationGestureIdentifier !=
            gesture.physicalGestureIdentifier {
            return false
        }
        guard let selectionIdentity =
                gesture.selectionIdentity else {
            return true
        }
        return stablePendingResponseSelectionIdentity(
            processIdentifier:
                gesture.processIdentifier
        ) == selectionIdentity
    }

    public var hasStablePendingResponseSelection: Bool {
        responseSelectionStore.hasStablePendingCapture
    }

    /// Content-free process ownership for the exact post-pointer settlement,
    /// sealed selection, or bound annotation-popup lifecycle. The router owns
    /// the still-open physical gesture itself.
    public var protectedInteractionTargetProcessIdentifier: pid_t? {
        if let settlingPhysicalPointerGestureIdentifier,
           let processIdentifier = responseSelectionStore
                .processIdentifier(
                    owningPhysicalGesture:
                        settlingPhysicalPointerGestureIdentifier
                ) {
            return processIdentifier
        }
        guard let processIdentifier =
                responseSelectionStore.protectedTargetProcessIdentifier else {
            return nil
        }
        // An indeterminate system frontmost reading is not contrary host
        // evidence. The bound store is already process-, window-, editor-, and
        // popup-identity constrained, and every context read revalidates those
        // identities. Concrete lifecycle resets own invalidation. Do not
        // destroy that proof because one periodic AX focus read fails.
        return processIdentifier
    }

    public func ownsPhysicalPointerGesture(
        _ gestureIdentifier: UInt64
    ) -> Bool {
        guard gestureIdentifier > 0 else { return false }
        return responseSelectionStore
                .ownsPhysicalGesture(
                    gestureIdentifier
                ) ||
            activePhysicalPointerGestureIdentifier ==
                gestureIdentifier ||
            settlingPhysicalPointerGestureIdentifier ==
                gestureIdentifier ||
            pendingAnnotationActivationGestureIdentifier ==
                gestureIdentifier ||
            releasedAnnotationActivationGestureIdentifier ==
                gestureIdentifier ||
            boundAnnotationEditingPointerGestureIdentifier ==
                gestureIdentifier
    }

    public var hasBoundResponseAnnotationPopup: Bool {
        responseSelectionStore.hasBoundPopupCapture
    }

    public func stablePendingResponseSelectionIdentity(
        processIdentifier: pid_t
    ) -> CodexResponseSelectionCaptureIdentity? {
        responseSelectionStore.stablePendingCaptureIdentity(
            processIdentifier: processIdentifier
        )
    }

    /// Creates the non-pointer activation request used after a separately
    /// captured focus boundary. The Surface session owns the internal sentinel
    /// values and re-proves that Runtime still refers to the same selection.
    public func capturedFocusBoundaryAnnotationActivationGesture(
        processIdentifier: pid_t,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot,
        expectedSelectionIdentity:
            CodexResponseSelectionCaptureIdentity
    ) -> CodexResponseAnnotationActivationGesture? {
        guard processIdentifier > 0,
              stablePendingResponseSelectionIdentity(
                  processIdentifier: processIdentifier
              ) == expectedSelectionIdentity else {
            return nil
        }
        return CodexResponseAnnotationActivationGesture(
            processIdentifier: processIdentifier,
            physicalGestureIdentifier: 0,
            pointerSequence: 0,
            focusBoundarySnapshot:
                focusBoundarySnapshot,
            selectionIdentity:
                expectedSelectionIdentity
        )
    }

    public func beginKeyboardResponseSelection(
        processIdentifier: pid_t,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot?
    ) -> CodexResponseSelectionGesture? {
        cancelPendingResponseSelectionSettlement()
        let physicalGestureIdentifier =
            nextKeyboardSelectionGestureIdentifier
        nextKeyboardSelectionGestureIdentifier &+= 1
        if nextKeyboardSelectionGestureIdentifier == 0 {
            nextKeyboardSelectionGestureIdentifier =
                UInt64.max / 2
        }
        guard let selectionIdentifier =
                beginResponseSelectionGesture(
                    processIdentifier: processIdentifier,
                    physicalGestureIdentifier:
                        physicalGestureIdentifier
                ) else {
            return nil
        }
        return CodexResponseSelectionGesture(
            selectionIdentifier: selectionIdentifier,
            physicalGestureIdentifier:
                physicalGestureIdentifier,
            processIdentifier: processIdentifier,
            focusBoundarySnapshot:
                focusBoundarySnapshot ??
                HostFocusBoundaryCaptureFence.snapshot(
                    for: processIdentifier
                )
        )
    }

    @discardableResult
    public func beginResponseSelectionGesture(
        processIdentifier: pid_t,
        physicalGestureIdentifier: UInt64
    ) -> UInt64? {
        cancelPendingSelectionDragCapture()
        stableSelectionFocusBoundary = nil
        stableAnnotationActivationTarget = nil
        hadSelectionDrag = false
        latestSelectionDragObservationSequence = nil
        return responseSelectionStore.beginSelectionGesture(
            processIdentifier: processIdentifier,
            physicalGestureIdentifier: physicalGestureIdentifier
        )
    }

    @discardableResult
    public func beginPointerResponseSelection(
        observation: PointerEventObservation,
        processIdentifier: pid_t
    ) -> Bool {
        cancelPendingResponseSelectionSettlement()
        guard let selectionIdentifier =
                beginResponseSelectionGesture(
                    processIdentifier: processIdentifier,
                    physicalGestureIdentifier:
                        observation.gestureIdentifier
                ) else {
            activePhysicalPointerGestureIdentifier = nil
            activeSelectionIdentifier = nil
            activeSelectionFocusBoundarySnapshot = nil
            return false
        }
        activeSelectionFocusBoundarySnapshot =
            observation.focusBoundarySnapshot ??
                HostFocusBoundaryCaptureFence.snapshot(
                    for: processIdentifier
                )
        activePhysicalPointerGestureIdentifier =
            observation.gestureIdentifier
        activeSelectionIdentifier = selectionIdentifier
        pendingAnnotationActivationGestureIdentifier = nil
        return true
    }

    public func prepareForPointerDown() {
        cancelPendingSelectionDragCapture()
        activePhysicalPointerGestureIdentifier = nil
        settlingPhysicalPointerGestureIdentifier = nil
        activeSelectionIdentifier = nil
        activeSelectionFocusBoundarySnapshot = nil
        hadSelectionDrag = false
        latestSelectionDragObservationSequence = nil
        pendingAnnotationActivationGestureIdentifier = nil
        boundAnnotationEditingPointerGestureIdentifier = nil
        releasedAnnotationActivationGestureIdentifier = nil
    }

    public func beginBoundAnnotationEditingPointerGestureIfPossible(
        _ observation: PointerEventObservation
    ) -> Bool {
        guard let processIdentifier =
                observation.targetProcessIdentifier,
              processIdentifier > 0,
              responseSelectionStore.hasBoundPopupCapture,
              focusedBoundResponseAnnotationEditorMatches(
                  processIdentifier: processIdentifier
              ) else {
            return false
        }
        boundAnnotationEditingPointerGestureIdentifier =
            observation.gestureIdentifier
        releasedAnnotationActivationGestureIdentifier = nil
        return true
    }

    public func boundAnnotationEditingPointerGestureIsActive(
        _ gestureIdentifier: UInt64
    ) -> Bool {
        boundAnnotationEditingPointerGestureIdentifier ==
            gestureIdentifier
    }

    @discardableResult
    public func finishBoundAnnotationEditingPointerGestureIfOwned(
        _ gestureIdentifier: UInt64
    ) -> Bool {
        guard boundAnnotationEditingPointerGestureIdentifier ==
                gestureIdentifier else {
            return false
        }
        boundAnnotationEditingPointerGestureIdentifier = nil
        return true
    }

    public func beginAnnotationActivationPointerGesture(
        _ observation: PointerEventObservation
    ) {
        activePhysicalPointerGestureIdentifier =
            observation.gestureIdentifier
        pendingAnnotationActivationGestureIdentifier =
            observation.gestureIdentifier
        releasedAnnotationActivationGestureIdentifier = nil
    }

    public func annotationActivationPointerGestureIsPending(
        _ gestureIdentifier: UInt64
    ) -> Bool {
        pendingAnnotationActivationGestureIdentifier ==
            gestureIdentifier
    }

    public func releaseAnnotationActivationPointerGestureIfPending(
        _ gestureIdentifier: UInt64
    ) -> Bool {
        guard pendingAnnotationActivationGestureIdentifier ==
                gestureIdentifier else {
            return false
        }
        releasedAnnotationActivationGestureIdentifier =
            gestureIdentifier
        pendingAnnotationActivationGestureIdentifier = nil
        return true
    }

    public func activePointerGestureMatches(
        _ gestureIdentifier: UInt64
    ) -> Bool {
        activePhysicalPointerGestureIdentifier ==
            gestureIdentifier
    }

    public func finishAnnotationActivationPointerGesture(
        _ gestureIdentifier: UInt64
    ) {
        if activePhysicalPointerGestureIdentifier ==
            gestureIdentifier {
            activePhysicalPointerGestureIdentifier = nil
        }
        if pendingAnnotationActivationGestureIdentifier ==
            gestureIdentifier {
            pendingAnnotationActivationGestureIdentifier = nil
        }
        if releasedAnnotationActivationGestureIdentifier ==
            gestureIdentifier {
            releasedAnnotationActivationGestureIdentifier = nil
        }
    }

    public func pointerDragRequiresSelectionStart(
        _ gestureIdentifier: UInt64
    ) -> Bool {
        pendingAnnotationActivationGestureIdentifier ==
            gestureIdentifier ||
            activeSelectionIdentifier == nil
    }

    public func notePointerDrag(
        _ gestureIdentifier: UInt64
    ) {
        activePhysicalPointerGestureIdentifier =
            gestureIdentifier
    }

    public func takePointerResponseSelectionForCompletion(
        gestureIdentifier: UInt64,
        processIdentifier: pid_t
    ) -> CodexResponseSelectionGesture? {
        guard activePhysicalPointerGestureIdentifier ==
                gestureIdentifier,
              let selectionIdentifier =
                activeSelectionIdentifier else {
            return nil
        }
        activePhysicalPointerGestureIdentifier = nil
        settlingPhysicalPointerGestureIdentifier =
            gestureIdentifier
        activeSelectionIdentifier = nil
        let focusBoundarySnapshot =
            activeSelectionFocusBoundarySnapshot ??
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        activeSelectionFocusBoundarySnapshot = nil
        return CodexResponseSelectionGesture(
            selectionIdentifier: selectionIdentifier,
            physicalGestureIdentifier: gestureIdentifier,
            processIdentifier: processIdentifier,
            focusBoundarySnapshot: focusBoundarySnapshot
        )
    }

    private func abandonSettlingPointerResponseSelection(
        gestureIdentifier: UInt64
    ) {
        guard settlingPhysicalPointerGestureIdentifier ==
                gestureIdentifier else {
            return
        }
        settlingPhysicalPointerGestureIdentifier = nil
    }

    public func responseSelectionSettlementFacts(
        selectionIdentifier: UInt64,
        processIdentifier: pid_t,
        observationSequence: UInt64
    ) -> CodexResponseSelectionSettlementFacts {
        responseSelectionStore.settlementFacts(
            selectionIdentifier: selectionIdentifier,
            processIdentifier: processIdentifier,
            observationSequence: observationSequence
        )
    }

    public func hasInterveningCapturedFocusBoundary(
        processIdentifier: pid_t,
        currentSnapshot:
            HostFocusBoundaryCaptureFence.Snapshot? = nil
    ) -> Bool {
        guard let stableSelectionFocusBoundary,
              stableSelectionFocusBoundary.processIdentifier ==
                processIdentifier else {
            return false
        }
        return (
            currentSnapshot ??
                HostFocusBoundaryCaptureFence.snapshot(
                    for: processIdentifier
                )
        ) != stableSelectionFocusBoundary.snapshot
    }

    public func focusedWritingSurface(
        processIdentifier: pid_t
    ) -> CodexFocusedWritingSurfaceState {
        let root = rootProvider(processIdentifier)
        guard Self.processIdentifier(of: root) ==
                processIdentifier else {
            return CodexFocusedWritingSurfaceState(
                rootProcessMatched: false,
                route: .unsupported,
                writingTarget: nil
            )
        }
        let resolution =
            OpenAIDesktopSurfaceRouter.liveResolution(from: root)
        return CodexFocusedWritingSurfaceState(
            rootProcessMatched: true,
            route: resolution.route,
            writingTarget: resolution.writingTarget
        )
    }

    public func inspectAndBindFocusedResponseAnnotationPopup(
        processIdentifier: pid_t
    ) -> CodexResponseAnnotationPopupInspection {
        let focusBoundarySnapshotBeforeInspection =
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        let root = rootProvider(processIdentifier)
        guard Self.processIdentifier(of: root) ==
                processIdentifier else {
            return Self.popupInspection(
                surface: CodexFocusedWritingSurfaceState(
                    rootProcessMatched: false,
                    route: .unsupported,
                    writingTarget: nil
                ),
                bindingResult: nil,
                processIdentifier: processIdentifier,
                focusBoundarySnapshotBeforeInspection:
                    focusBoundarySnapshotBeforeInspection
            )
        }
        let resolution =
            OpenAIDesktopSurfaceRouter.liveResolution(from: root)
        let surface = CodexFocusedWritingSurfaceState(
            rootProcessMatched: true,
            route: resolution.route,
            writingTarget: resolution.writingTarget
        )
        guard surface.isResponseAnnotationComment,
              let annotationEditor = resolution.focusedEditable,
              let annotationIdentity =
                resolution.responseAnnotationIdentity else {
            return Self.popupInspection(
                surface: surface,
                bindingResult: nil,
                processIdentifier: processIdentifier,
                focusBoundarySnapshotBeforeInspection:
                    focusBoundarySnapshotBeforeInspection
            )
        }
        let result =
            responseSelectionStore.bindToResponseAnnotationPopup(
                processIdentifier: processIdentifier,
                focusedWindow: Self.focusedWindow(
                    for: annotationEditor
                ),
                annotationEditor: annotationEditor,
                annotationIdentity: annotationIdentity
            )
        if result.isBound {
            stableSelectionFocusBoundary = nil
        }
        return Self.popupInspection(
            surface: surface,
            bindingResult: result,
            processIdentifier: processIdentifier,
            focusBoundarySnapshotBeforeInspection:
                focusBoundarySnapshotBeforeInspection
        )
    }

    private static func popupInspection(
        surface: CodexFocusedWritingSurfaceState,
        bindingResult: CodexResponseAnnotationPopupBindingResult?,
        processIdentifier: pid_t,
        focusBoundarySnapshotBeforeInspection:
            HostFocusBoundaryCaptureFence.Snapshot
    ) -> CodexResponseAnnotationPopupInspection {
        let focusBoundarySnapshotAfterInspection =
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        return CodexResponseAnnotationPopupInspection(
            surface: surface,
            bindingResult: bindingResult,
            stableFocusBoundarySnapshot:
                focusBoundarySnapshotBeforeInspection ==
                    focusBoundarySnapshotAfterInspection
                    ? focusBoundarySnapshotBeforeInspection
                    : nil
        )
    }

    public func focusedBoundResponseAnnotationEditorMatches(
        processIdentifier: pid_t?
    ) -> Bool {
        guard responseSelectionStore.hasBoundPopupCapture,
              let processIdentifier,
              processIdentifier > 0,
              let root = rootProvider(processIdentifier),
              Self.processIdentifier(of: root) ==
                processIdentifier else {
            return false
        }
        let resolution =
            OpenAIDesktopSurfaceRouter.liveResolution(from: root)
        let boundWindowMatches =
            responseSelectionStore.boundPopupCaptureMatches(
                processIdentifier: processIdentifier,
                focusedWindow: Self.focusedWindow(
                    for: resolution.focusedEditable
                ),
                annotationEditor: resolution.focusedEditable,
                annotationIdentity:
                    resolution.responseAnnotationIdentity
            )
        return responseSelectionStore.hasBoundPopupCapture &&
            resolution.route == .codex &&
            resolution.writingTarget ==
                .responseAnnotationComment &&
            boundWindowMatches
    }

    public func responseAnnotationActivationTargetEvaluation(
        processIdentifier: pid_t,
        screenLocation: PointerEventScreenLocation?,
        physicalInputSnapshot:
            HostPhysicalInputCaptureFence.Snapshot?
    ) -> CodexResponseAnnotationActivationTargetEvaluation {
        let cachedTargetWasAvailable =
            stableAnnotationActivationTarget != nil
        guard let screenLocation else {
            return CodexResponseAnnotationActivationTargetEvaluation(
                cachedTargetWasAvailable:
                    cachedTargetWasAvailable,
                cachedTargetPhysicalInputWasAdjacent: false,
                cachedTargetMatched: false,
                liveTargetMatched: false,
                alreadyPublishedAnnotationTarget: false
            )
        }
        let root = rootProvider(processIdentifier)
        var cachedTargetPhysicalInputWasAdjacent = false
        let cachedTargetMatched =
            stableAnnotationActivationTarget.map {
                cachedTargetPhysicalInputWasAdjacent =
                    Self.isImmediateResolvedPhysicalInputSuccessor(
                        physicalInputSnapshot,
                        processIdentifier: processIdentifier,
                        of: $0.physicalInputSnapshot
                    )
                guard $0.processIdentifier ==
                        processIdentifier,
                      cachedTargetPhysicalInputWasAdjacent else {
                    return false
                }
                return CodexResponseAnnotationActivationTargetReader
                    .matches(
                        $0.proof,
                        root: root,
                        processIdentifier: processIdentifier,
                        screenX: screenLocation.x,
                        screenY: screenLocation.y
                    )
            } == true
        let liveTargetMatched =
            !cachedTargetMatched &&
            CodexResponseAnnotationActivationTargetReader
                .isProvenAddToChatTarget(
                    root: root,
                    processIdentifier: processIdentifier,
                    screenX: screenLocation.x,
                    screenY: screenLocation.y
                )
        let alreadyPublishedAnnotationTarget: Bool
        if cachedTargetMatched || liveTargetMatched {
            alreadyPublishedAnnotationTarget = false
        } else {
            let resolution =
                OpenAIDesktopSurfaceRouter.liveResolution(from: root)
            alreadyPublishedAnnotationTarget =
                resolution.route == .codex &&
                resolution.writingTarget ==
                    .responseAnnotationComment
        }
        return CodexResponseAnnotationActivationTargetEvaluation(
            cachedTargetWasAvailable:
                cachedTargetWasAvailable,
            cachedTargetPhysicalInputWasAdjacent:
                cachedTargetPhysicalInputWasAdjacent,
            cachedTargetMatched: cachedTargetMatched,
            liveTargetMatched: liveTargetMatched,
            alreadyPublishedAnnotationTarget:
                alreadyPublishedAnnotationTarget
        )
    }

    public func scheduleResponseSelectionSettlement(
        gesture: CodexResponseSelectionGesture,
        observationSequence: UInt64,
        completion:
            @escaping @MainActor @Sendable (
                CodexResponseSelectionSettlementCompletion
            ) -> Void
    ) {
        scheduleResponseSelectionSettlement(
            request:
                CodexResponseSelectionSettlementRequest(
                    gesture: gesture,
                    observationSequence: observationSequence,
                    allowsPostReleaseCapture: true,
                    confirmsFinalDeliveredDrag: false,
                    deliveredDragCaptureTask: nil,
                    completedDeliveredDragCaptureOutcome: nil
                ),
            completion: completion
        )
    }

    public func scheduleResponseSelectionSettlement(
        request: CodexResponseSelectionSettlementRequest,
        completion:
            @escaping @MainActor @Sendable (
                CodexResponseSelectionSettlementCompletion
            ) -> Void
    ) {
        let gesture = request.gesture
        let observationSequence = request.observationSequence
        invalidatePendingResponseSelectionSettlement(
            preservingSettlingGestureIdentifier:
                gesture.physicalGestureIdentifier
        )
        let settlementGeneration =
            selectionSettlementGeneration
        selectionSettlementTask =
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Pointer-up has already returned to the ordered input stream.
                // Yield once so an already-captured next physical event can run
                // before the first synchronous AX read.
                await Task.yield()
                guard self.selectionSettlementGeneration ==
                        settlementGeneration else {
                    return
                }
                let startedAt =
                    DispatchTime.now().uptimeNanoseconds
                let result =
                    await performResponseSelectionSettlement(
                        gesture: gesture,
                        observationSequence:
                            observationSequence,
                        allowsPostReleaseCapture:
                            request.allowsPostReleaseCapture,
                        confirmsFinalDeliveredDrag:
                            request.confirmsFinalDeliveredDrag,
                        deliveredDragCaptureTask:
                            request.deliveredDragCaptureTask,
                        completedDeliveredDragCaptureOutcome:
                            request
                                .completedDeliveredDragCaptureOutcome
                    )
                guard self.selectionSettlementGeneration ==
                        settlementGeneration else {
                    return
                }
                selectionSettlementTask = nil
                if settlingPhysicalPointerGestureIdentifier ==
                        gesture
                            .physicalGestureIdentifier {
                    settlingPhysicalPointerGestureIdentifier =
                        nil
                }
                CodexSurfaceDiagnostics
                    .recordSelectionSettlement(
                        gesture: gesture,
                        observationSequence:
                            observationSequence,
                        startedAtUptimeNanoseconds:
                            startedAt,
                        result: result
                    )
                completion(
                    CodexResponseSelectionSettlementCompletion(
                        clearedResponseSelection:
                            result.clearedOwnedCapture
                    )
                )
            }
    }

    public func cancelPendingResponseSelectionSettlement() {
        invalidatePendingResponseSelectionSettlement(
            preservingSettlingGestureIdentifier: nil
        )
    }

    private func cancelPendingSelectionDragCapture() {
        selectionDragCaptureGeneration &+= 1
        if selectionDragCaptureGeneration == 0 {
            selectionDragCaptureGeneration = 1
        }
        selectionDragCaptureTask?.cancel()
        selectionDragCaptureTask = nil
        pendingHostDeliveredSelectionDrag = nil
        inFlightSelectionDragObservationSequence = nil
        completedSelectionDragCaptureObservationSequence = nil
        completedSelectionDragCaptureOutcome = nil
    }

    private func invalidatePendingResponseSelectionSettlement(
        preservingSettlingGestureIdentifier:
            UInt64?
    ) {
        selectionSettlementGeneration &+= 1
        if selectionSettlementGeneration == 0 {
            selectionSettlementGeneration = 1
        }
        selectionSettlementTask?.cancel()
        selectionSettlementTask = nil
        if settlingPhysicalPointerGestureIdentifier !=
                preservingSettlingGestureIdentifier {
            settlingPhysicalPointerGestureIdentifier =
                nil
        }
    }

    public func scheduleResponseAnnotationActivationValidation(
        processIdentifier: pid_t,
        physicalGestureIdentifier: UInt64,
        pointerSequence: UInt64,
        selectionIdentity:
            CodexResponseSelectionCaptureIdentity,
        completion:
            @escaping @MainActor @Sendable (
                CodexResponseAnnotationActivationCompletion
            ) -> Void
    ) {
        cancelResponseAnnotationActivationValidation()
        let validationGeneration =
            annotationActivationValidationGeneration
        annotationActivationValidationTask =
            Task { @MainActor [weak self] in
                guard let self,
                      annotationActivationValidationGeneration ==
                        validationGeneration else {
                    return
                }

                let startedAt =
                    DispatchTime.now().uptimeNanoseconds
                var attempts = 0
                var postReleaseAttempts = 0
                var terminalDisposition:
                    CodexResponseAnnotationActivationDisposition =
                        .timedOut
                var lastSurface =
                    CodexFocusedWritingSurfaceState(
                        rootProcessMatched: false,
                        route: .unsupported,
                        writingTarget: nil
                    )
                var bindingResult:
                    CodexResponseAnnotationPopupBindingResult?
                var stableFocusBoundarySnapshot:
                    HostFocusBoundaryCaptureFence.Snapshot?
                var clearedResponseSelection = false

                while !Task.isCancelled {
                    guard annotationActivationValidationGeneration ==
                            validationGeneration,
                          (
                            clearedResponseSelection ||
                                stablePendingResponseSelectionIdentity(
                                    processIdentifier:
                                        processIdentifier
                                ) == selectionIdentity
                          ) else {
                        terminalDisposition =
                            .abandoned(.superseded)
                        break
                    }
                    attempts += 1
                    let physicalGestureWasReleased =
                        annotationActivationPointerGestureWasReleased(
                            physicalGestureIdentifier
                        )
                    if physicalGestureWasReleased {
                        postReleaseAttempts += 1
                    }
                    let inspection =
                        inspectAndBindFocusedResponseAnnotationPopup(
                            processIdentifier:
                                processIdentifier
                        )
                    lastSurface = inspection.surface
                    guard lastSurface.rootProcessMatched else {
                        terminalDisposition =
                            .abandoned(.incompatible)
                        clearResponseSelection()
                        clearedResponseSelection = true
                        break
                    }

                    switch annotationActivationAttemptDisposition(
                        surface: lastSurface,
                        attempt: physicalGestureWasReleased
                            ? postReleaseAttempts
                            : attempts,
                        allowsEarlyTaskComposerTimeout:
                            physicalGestureWasReleased,
                        allowsTerminalTimeout:
                            physicalGestureWasReleased
                    ) {
                    case .bindPopup:
                        guard let result =
                                inspection.bindingResult else {
                            terminalDisposition =
                                .abandoned(.incompatible)
                            clearResponseSelection()
                            clearedResponseSelection = true
                            break
                        }
                        bindingResult = result
                        if result.isBound {
                            stableFocusBoundarySnapshot =
                                inspection
                                    .stableFocusBoundarySnapshot
                            terminalDisposition =
                                .popupBound
                        } else {
                            terminalDisposition =
                                .abandoned(
                                    .incompatible
                                )
                            clearResponseSelection()
                            clearedResponseSelection = true
                        }
                    case .retry:
                        do {
                            try await
                                waitForPrimaryPointerReleaseOrRetryDelay(
                                    physicalGestureIdentifier:
                                        physicalGestureIdentifier,
                                    physicalGestureWasReleased:
                                        physicalGestureWasReleased,
                                    retryDelayNanoseconds:
                                        Self
                                            .annotationActivationRetryDelayNanoseconds
                                )
                        } catch {
                            terminalDisposition =
                                .abandoned(.cancelled)
                        }
                        if terminalDisposition ==
                            .abandoned(.cancelled) {
                            break
                        }
                        continue
                    case .incompatible:
                        terminalDisposition =
                            .abandoned(.incompatible)
                        clearResponseSelection()
                        clearedResponseSelection = true
                    case .timeout:
                        terminalDisposition = .timedOut
                        clearResponseSelection()
                        clearedResponseSelection = true
                    }
                    break
                }

                guard annotationActivationValidationGeneration ==
                        validationGeneration else {
                    return
                }
                if attempts >=
                        Self.annotationActivationAttemptLimit,
                   terminalDisposition == .timedOut,
                   !clearedResponseSelection {
                    clearResponseSelection()
                    clearedResponseSelection = true
                }

                finishAnnotationActivationPointerGesture(
                    physicalGestureIdentifier
                )
                annotationActivationValidationTask = nil
                CodexSurfaceDiagnostics
                    .recordAnnotationActivation(
                        disposition:
                            terminalDisposition,
                        attempts: attempts,
                        startedAtUptimeNanoseconds:
                            startedAt,
                        physicalGestureIdentifier:
                            physicalGestureIdentifier,
                        pointerSequence:
                            pointerSequence,
                        processIdentifier:
                            processIdentifier,
                        surface: lastSurface,
                        bindingResult:
                            bindingResult
                    )
                completion(
                    CodexResponseAnnotationActivationCompletion(
                        disposition:
                            terminalDisposition,
                        processIdentifier:
                            processIdentifier,
                        clearedResponseSelection:
                            clearedResponseSelection,
                        stableFocusBoundarySnapshot:
                            stableFocusBoundarySnapshot
                    )
                )
            }
    }

    public func cancelResponseAnnotationActivationValidation() {
        annotationActivationValidationGeneration &+= 1
        if annotationActivationValidationGeneration == 0 {
            annotationActivationValidationGeneration = 1
        }
        annotationActivationValidationTask?.cancel()
        annotationActivationValidationTask = nil
    }

    private func performResponseSelectionSettlement(
        gesture: CodexResponseSelectionGesture,
        observationSequence: UInt64,
        allowsPostReleaseCapture: Bool,
        confirmsFinalDeliveredDrag: Bool,
        deliveredDragCaptureTask:
            Task<CodexResponseSelectionCaptureAttemptOutcome, Never>?,
        completedDeliveredDragCaptureOutcome:
            CodexResponseSelectionCaptureAttemptOutcome?
    ) async -> CodexResponseSelectionSettlementResult {
        let selectionIdentifier =
            gesture.selectionIdentifier
        let processIdentifier =
            gesture.processIdentifier
        let physicalGestureIdentifier =
            gesture.physicalGestureIdentifier
        var attempts = 0
        var capturedAny = false
        var captureAttemptOutcome:
            CodexResponseSelectionCaptureAttemptOutcome? =
                completedDeliveredDragCaptureOutcome
        if let deliveredDragCaptureTask {
            captureAttemptOutcome =
                await withTaskCancellationHandler {
                    await deliveredDragCaptureTask.value
                } onCancel: {
                    deliveredDragCaptureTask.cancel()
                }
        }
        if confirmsFinalDeliveredDrag {
            _ = responseSelectionStore.confirmFinalDeliveredDrag(
                selectionIdentifier: selectionIdentifier,
                physicalGestureIdentifier:
                    physicalGestureIdentifier,
                processIdentifier: processIdentifier,
                observationSequence: observationSequence
            )
        }
        var facts = responseSelectionStore.settlementFacts(
            selectionIdentifier: selectionIdentifier,
            processIdentifier: processIdentifier,
            observationSequence: observationSequence
        )
        capturedAny =
            facts.hasCorroboratedWindow ||
            captureAttemptOutcome == .captured

        while allowsPostReleaseCapture,
              attempts < 4,
              !facts.isStableSuccessfulProof,
              !Task.isCancelled {
            if attempts > 0 {
                do {
                    try await Task.sleep(nanoseconds: 25_000_000)
                } catch {
                    break
                }
            }
            attempts += 1
            let attemptOutcome =
                await captureCurrentResponseSelectionOffMain(
                    processIdentifier: processIdentifier,
                    selectionIdentifier: selectionIdentifier,
                    physicalGestureIdentifier:
                        physicalGestureIdentifier,
                    observationSequence: observationSequence
                )
            captureAttemptOutcome = attemptOutcome
            capturedAny =
                capturedAny || attemptOutcome == .captured
            facts = responseSelectionStore.settlementFacts(
                selectionIdentifier: selectionIdentifier,
                processIdentifier: processIdentifier,
                observationSequence: observationSequence
            )
            if facts.isStableSuccessfulProof {
                break
            }
        }

        facts = responseSelectionStore.settlementFacts(
            selectionIdentifier: selectionIdentifier,
            processIdentifier: processIdentifier,
            observationSequence: observationSequence
        )
        let sealed = facts.isStableSuccessfulProof &&
            responseSelectionStore.sealCompletedSelection(
                processIdentifier: processIdentifier
            )
        var activationTargetProofAttempts = 0
        if sealed {
            stableSelectionFocusBoundary = (
                processIdentifier: processIdentifier,
                snapshot: gesture.focusBoundarySnapshot
            )
            activationTargetProofAttempts =
                await acquireAnnotationActivationTargetProof(
                    selectionIdentifier: selectionIdentifier,
                    processIdentifier: processIdentifier,
                    observationSequence: observationSequence
                )
        }
        let activationTargetProofAvailable =
            stableAnnotationActivationTarget?
                .selectionIdentifier == selectionIdentifier &&
            stableAnnotationActivationTarget?
                .processIdentifier == processIdentifier &&
            stableAnnotationActivationTarget?
                .selectionObservationSequence ==
                    observationSequence
        let clearedOwnedCapture: Bool
        if sealed {
            clearedOwnedCapture = false
        } else {
            clearedOwnedCapture =
                responseSelectionStore.clearIfOwned(
                    selectionIdentifier:
                        selectionIdentifier,
                    processIdentifier:
                        processIdentifier,
                    physicalGestureIdentifier:
                        physicalGestureIdentifier
                )
            if clearedOwnedCapture {
                stableSelectionFocusBoundary = nil
                stableAnnotationActivationTarget = nil
            }
        }
        return CodexResponseSelectionSettlementResult(
            sealed: sealed,
            capturedAny: capturedAny,
            attempts: attempts,
            facts: facts,
            captureAttemptOutcome: captureAttemptOutcome,
            activationTargetProofAvailable:
                activationTargetProofAvailable,
            activationTargetProofAttempts:
                activationTargetProofAttempts,
            clearedOwnedCapture: clearedOwnedCapture
        )
    }

    private func captureDeliveredResponseSelectionOffMain(
        snapshot:
            CodexResponseSelectionCaptureReader.DeliveredDragSnapshot,
        selectionIdentifier: UInt64,
        physicalGestureIdentifier: UInt64,
        observationSequence: UInt64
    ) async -> CodexResponseSelectionCaptureAttemptOutcome {
        let responseSelectionStore = responseSelectionStore
        let captureTask =
            Task.detached(priority: .userInitiated) {
                let attempt =
                    CodexResponseSelectionCaptureReader.captureAttempt(
                        fromDeliveredDragSnapshot: snapshot
                    )
                guard let candidate = attempt.candidate else {
                    return attempt.outcome
                }
                return responseSelectionStore.recordOutcome(
                    candidate,
                    selectionIdentifier: selectionIdentifier,
                    physicalGestureIdentifier:
                        physicalGestureIdentifier,
                    observationSequence: observationSequence
                )
            }
        return await withTaskCancellationHandler {
            await captureTask.value
        } onCancel: {
            captureTask.cancel()
        }
    }

    private func captureCurrentResponseSelectionOffMain(
        processIdentifier: pid_t,
        selectionIdentifier: UInt64,
        physicalGestureIdentifier: UInt64,
        observationSequence: UInt64
    ) async -> CodexResponseSelectionCaptureAttemptOutcome {
        guard let root =
                rootProvider(processIdentifier) else {
            return .invalidRootProcess
        }
        let uncheckedRoot =
            CodexUncheckedAXRoot(element: root)
        let responseSelectionStore =
            responseSelectionStore
        let captureTask =
            Task.detached(priority: .userInitiated) {
                responseSelectionStore
                    .captureCurrentSelection(
                        from: uncheckedRoot.element,
                        processIdentifier:
                            processIdentifier,
                        selectionIdentifier:
                            selectionIdentifier,
                        physicalGestureIdentifier:
                            physicalGestureIdentifier,
                        observationSequence:
                            observationSequence
                    )
            }
        return await withTaskCancellationHandler {
            await captureTask.value
        } onCancel: {
            captureTask.cancel()
        }
    }

    private func annotationActivationAttemptDisposition(
        surface: CodexFocusedWritingSurfaceState,
        attempt: Int,
        allowsEarlyTaskComposerTimeout: Bool,
        allowsTerminalTimeout: Bool
    ) -> AnnotationActivationAttemptDisposition {
        if surface.isResponseAnnotationComment {
            return .bindPopup
        }
        if surface.route == .chatGPT {
            return .incompatible
        }
        if surface.isTaskComposer,
           allowsEarlyTaskComposerTimeout,
           attempt >= min(
               Self
                .annotationActivationTaskComposerAttemptLimit,
               Self.annotationActivationAttemptLimit
           ) {
            return .timeout
        }
        return allowsTerminalTimeout &&
                attempt >=
                    Self.annotationActivationAttemptLimit
            ? .timeout
            : .retry
    }

    private var isPrimaryPointerButtonPressed: Bool {
        HostPointerButtonState.isPrimaryButtonPressed
    }

    public func annotationActivationPointerGestureWasReleased(
        _ physicalGestureIdentifier: UInt64
    ) -> Bool {
        if physicalGestureIdentifier == 0 {
            return true
        }
        if releasedAnnotationActivationGestureIdentifier ==
            physicalGestureIdentifier {
            return true
        }
        guard isPrimaryPointerButtonPressed else {
            releasedAnnotationActivationGestureIdentifier =
                physicalGestureIdentifier
            return true
        }
        return false
    }

    public func waitForPrimaryPointerReleaseOrRetryDelay(
        physicalGestureIdentifier: UInt64,
        physicalGestureWasReleased: Bool,
        retryDelayNanoseconds: UInt64
    ) async throws {
        guard physicalGestureIdentifier > 0,
              !physicalGestureWasReleased else {
            try await Task.sleep(
                nanoseconds: retryDelayNanoseconds
            )
            return
        }

        let pollDelayNanoseconds: UInt64 = 10_000_000
        let deadline =
            DispatchTime.now().uptimeNanoseconds +
            retryDelayNanoseconds
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if releasedAnnotationActivationGestureIdentifier ==
                    physicalGestureIdentifier ||
                !isPrimaryPointerButtonPressed {
                releasedAnnotationActivationGestureIdentifier =
                    physicalGestureIdentifier
                return
            }
            try await Task.sleep(
                nanoseconds: pollDelayNanoseconds
            )
        }
    }

    public func clearResponseSelection() {
        responseSelectionStore.clear()
        stableSelectionFocusBoundary = nil
        stableAnnotationActivationTarget = nil
    }

    public func resetResponseSelectionInteraction() {
        closeKnownPhysicalPointerGestures()
        cancelPendingResponseSelectionSettlement()
        cancelPendingSelectionDragCapture()
        cancelResponseAnnotationActivationValidation()
        activePhysicalPointerGestureIdentifier = nil
        settlingPhysicalPointerGestureIdentifier = nil
        activeSelectionIdentifier = nil
        activeSelectionFocusBoundarySnapshot = nil
        hadSelectionDrag = false
        latestSelectionDragObservationSequence = nil
        pendingAnnotationActivationGestureIdentifier = nil
        releasedAnnotationActivationGestureIdentifier = nil
        boundAnnotationEditingPointerGestureIdentifier = nil
        provisionalDeliveredSelectionDragCaptures.removeAll(
            keepingCapacity: true
        )
        clearResponseSelection()
    }

    public static func processIdentifier(
        of element: AXUIElement?
    ) -> pid_t? {
        guard let element else { return nil }
        var processIdentifier = pid_t(0)
        guard AXUIElementGetPid(
                  element,
                  &processIdentifier
              ) == .success,
              processIdentifier > 0 else {
            return nil
        }
        return processIdentifier
    }

    private func acquireAnnotationActivationTargetProof(
        selectionIdentifier: UInt64,
        processIdentifier: pid_t,
        observationSequence: UInt64
    ) async -> Int {
        var attempts = 0
        while attempts < 10, !Task.isCancelled {
            if attempts > 0 {
                do {
                    try await Task.sleep(
                        nanoseconds: 25_000_000
                    )
                } catch {
                    break
                }
            }
            attempts += 1
            let facts = responseSelectionStore.settlementFacts(
                selectionIdentifier: selectionIdentifier,
                processIdentifier: processIdentifier,
                observationSequence: observationSequence
            )
            guard facts.selectionIdentifierMatched,
                  facts.processIdentifierMatched,
                  facts.sequenceMatchedLatest,
                  responseSelectionStore.hasStablePendingCapture else {
                return attempts
            }
            let physicalInputSnapshot =
                HostPhysicalInputCaptureFence.snapshot(
                    for: processIdentifier
                )
            guard physicalInputSnapshot.isSettled else {
                continue
            }
            if let proof =
                    CodexResponseAnnotationActivationTargetReader
                        .currentProof(
                            root:
                                rootProvider(
                                    processIdentifier
                                ),
                            processIdentifier:
                                processIdentifier
                        ),
               HostPhysicalInputCaptureFence.snapshot(
                    for: processIdentifier
               ) == physicalInputSnapshot {
                stableAnnotationActivationTarget =
                    StableAnnotationActivationTarget(
                        selectionIdentifier:
                            selectionIdentifier,
                        processIdentifier:
                            processIdentifier,
                        selectionObservationSequence:
                            observationSequence,
                        physicalInputSnapshot:
                            physicalInputSnapshot,
                        proof: proof
                    )
                return attempts
            }
        }
        return attempts
    }

    private static func focusedWindow(
        for focusedEditable: AXUIElement?
    ) -> AXUIElement? {
        guard let focusedEditable else { return nil }
        return LiveAXReader().elementAttribute(
            kAXWindowAttribute,
            from: focusedEditable,
            timeout: 0.03
        )
    }

    private static func isImmediateResolvedPhysicalInputSuccessor(
        _ current:
            HostPhysicalInputCaptureFence.Snapshot?,
        processIdentifier: pid_t,
        of previous: HostPhysicalInputCaptureFence.Snapshot
    ) -> Bool {
        guard let current else { return false }
        return previous.isSettled &&
            current.globalCapturedGeneration ==
                nextFenceGeneration(
                    after: previous.globalCapturedGeneration
                ) &&
            current.processCapturedGeneration ==
                nextFenceGeneration(
                    after:
                        previous.processCapturedGeneration
                ) &&
            HostPhysicalInputCaptureFence
                .dispositionHasResolved(
                    current,
                    for: processIdentifier
                )
    }

    private static func nextFenceGeneration(
        after generation: UInt64
    ) -> UInt64 {
        let advanced = generation &+ 1
        return advanced == 0 ? 1 : advanced
    }
}
