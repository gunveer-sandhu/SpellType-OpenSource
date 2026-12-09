import AppKit
import Darwin
import Dispatch
import Foundation
import SpellTypeAutoComplete
import SpellTypeDiagnostics
import SpellTypeInputEvents

/// Bridges exact event-tap drag identity to AppKit's post-host delivery
/// callback without depending on main-actor stream-consumption timing.
private final class PointerDragDeliveryCaptureRegistry:
    @unchecked Sendable
{
    enum TakeResult {
        case captured(PointerEventObservation)
        case terminated
        case missing
    }

    private let lock = NSLock()
    private var activeTargetProcessIdentifierByGesture:
        [UInt64: pid_t] = [:]
    private var capturedDragByMouseEventNumber:
        [Int64: PointerEventObservation] = [:]
    private var dragMouseEventNumbersByGesture:
        [UInt64: Set<Int64>] = [:]
    private var upGestureByMouseEventNumber:
        [Int64: UInt64] = [:]
    private var terminatedDragMouseEventNumbers: Set<Int64> = []
    private var terminatedDragMouseEventNumberOrder: [Int64] = []
    private static let capacity = 64

    func register(_ replay: PointerEventReplay) {
        lock.lock()
        defer { lock.unlock() }

        switch replay.phase {
        case .down:
            guard replay.gestureIdentifier > 0,
                  replay.button == .primary,
                  replay.targetProcessIdentifier != getpid() else {
                return
            }
            activeTargetProcessIdentifierByGesture[
                replay.gestureIdentifier
            ] = replay.targetProcessIdentifier

        case .dragged:
            guard replay.button == .primary,
                  replay.gestureIdentifier > 0,
                  let targetProcessIdentifier =
                    replay.targetProcessIdentifier ??
                    activeTargetProcessIdentifierByGesture[
                        replay.gestureIdentifier
                    ],
                  targetProcessIdentifier != getpid() else {
                return
            }
            let observation: PointerEventObservation
            if replay.targetProcessIdentifier == nil {
                observation = PointerEventObservation(
                    phase: replay.phase,
                    targetProcessIdentifier:
                        targetProcessIdentifier,
                    button: replay.button,
                    hasAnyModifier: replay.hasAnyModifier,
                    clickCount: replay.clickCount,
                    sequence: replay.sequence,
                    gestureIdentifier: replay.gestureIdentifier,
                    mouseEventNumber: replay.mouseEventNumber,
                    screenLocation:
                        replay.observation.screenLocation,
                    focusBoundarySnapshot:
                        replay.observation.focusBoundarySnapshot,
                    physicalInputCaptureSnapshot:
                        replay.observation
                            .physicalInputCaptureSnapshot
                )
            } else {
                observation = replay.observation
            }
            removeTerminatedDragMouseEventNumber(
                replay.mouseEventNumber
            )
            capturedDragByMouseEventNumber[
                replay.mouseEventNumber
            ] = observation
            dragMouseEventNumbersByGesture[
                replay.gestureIdentifier,
                default: []
            ].insert(replay.mouseEventNumber)
            trimIfNeeded()

        case .up:
            guard replay.button == .primary,
                  replay.gestureIdentifier > 0,
                  dragMouseEventNumbersByGesture[
                    replay.gestureIdentifier
                  ]?.isEmpty == false else {
                activeTargetProcessIdentifierByGesture.removeValue(
                    forKey: replay.gestureIdentifier
                )
                return
            }
            // Capture-time up may still be retained behind an ordered input
            // barrier. Terminate only when AppKit reports exact host delivery.
            upGestureByMouseEventNumber[
                replay.mouseEventNumber
            ] = replay.gestureIdentifier

        case .scroll:
            return
        }
    }

    func takeDrag(
        mouseEventNumber: Int64
    ) -> TakeResult {
        lock.lock()
        defer { lock.unlock() }
        if terminatedDragMouseEventNumbers.contains(
            mouseEventNumber
        ) {
            return .terminated
        }
        guard let observation =
                capturedDragByMouseEventNumber.removeValue(
                    forKey: mouseEventNumber
                ) else {
            return .missing
        }
        dragMouseEventNumbersByGesture[
            observation.gestureIdentifier
        ]?.remove(mouseEventNumber)
        if dragMouseEventNumbersByGesture[
            observation.gestureIdentifier
        ]?.isEmpty == true {
            dragMouseEventNumbersByGesture.removeValue(
                forKey: observation.gestureIdentifier
            )
        }
        return .captured(observation)
    }

    func hostDeliveredPointerUp(mouseEventNumber: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard let gestureIdentifier =
                upGestureByMouseEventNumber.removeValue(
                    forKey: mouseEventNumber
                ) else {
            return
        }
        terminateGesture(gestureIdentifier)
    }

    func cancel(gestureIdentifier: UInt64?) {
        lock.lock()
        defer { lock.unlock() }
        if let gestureIdentifier,
           gestureIdentifier > 0 {
            terminateGesture(gestureIdentifier)
            return
        }
        terminateAllGestures()
    }

    /// Rolls back only one pointer replay that failed before reaching the
    /// host. Preserve the gesture's down-route repair state so an ordered
    /// retry of a nil-PID drag can reconstruct the same exact observation.
    func cancelFailedReplay(_ replay: PointerEventReplay) {
        lock.lock()
        defer { lock.unlock() }
        switch replay.phase {
        case .down:
            terminateGesture(replay.gestureIdentifier)
        case .dragged:
            capturedDragByMouseEventNumber.removeValue(
                forKey: replay.mouseEventNumber
            )
            dragMouseEventNumbersByGesture[
                replay.gestureIdentifier
            ]?.remove(replay.mouseEventNumber)
            if dragMouseEventNumbersByGesture[
                replay.gestureIdentifier
            ]?.isEmpty == true {
                dragMouseEventNumbersByGesture.removeValue(
                    forKey: replay.gestureIdentifier
                )
            }
            markTerminated(replay.mouseEventNumber)
        case .up:
            upGestureByMouseEventNumber.removeValue(
                forKey: replay.mouseEventNumber
            )
        case .scroll:
            return
        }
    }

    func clear() {
        lock.lock()
        terminateAllGestures()
        lock.unlock()
    }

    private func trimIfNeeded() {
        guard capturedDragByMouseEventNumber.count >
                Self.capacity else {
            return
        }
        let overflow =
            capturedDragByMouseEventNumber.count - Self.capacity
        let oldestKeys = capturedDragByMouseEventNumber
            .sorted { $0.value.sequence < $1.value.sequence }
            .prefix(overflow)
            .map(\.key)
        for key in oldestKeys {
            guard let observation =
                    capturedDragByMouseEventNumber.removeValue(
                        forKey: key
                    ) else {
                continue
            }
            dragMouseEventNumbersByGesture[
                observation.gestureIdentifier
            ]?.remove(key)
            if dragMouseEventNumbersByGesture[
                observation.gestureIdentifier
            ]?.isEmpty == true {
                dragMouseEventNumbersByGesture.removeValue(
                    forKey: observation.gestureIdentifier
                )
            }
            markTerminated(key)
        }
    }

    private func terminateGesture(_ gestureIdentifier: UInt64) {
        let mouseEventNumbers =
            dragMouseEventNumbersByGesture.removeValue(
                forKey: gestureIdentifier
            ) ?? []
        for mouseEventNumber in mouseEventNumbers {
            capturedDragByMouseEventNumber.removeValue(
                forKey: mouseEventNumber
            )
            markTerminated(mouseEventNumber)
        }
        upGestureByMouseEventNumber =
            upGestureByMouseEventNumber.filter {
                $0.value != gestureIdentifier
            }
        activeTargetProcessIdentifierByGesture.removeValue(
            forKey: gestureIdentifier
        )
    }

    private func terminateAllGestures() {
        let gestureIdentifiers = Set(
            activeTargetProcessIdentifierByGesture.keys
        ).union(dragMouseEventNumbersByGesture.keys)
        for gestureIdentifier in gestureIdentifiers {
            terminateGesture(gestureIdentifier)
        }
        for mouseEventNumber in capturedDragByMouseEventNumber.keys {
            markTerminated(mouseEventNumber)
        }
        activeTargetProcessIdentifierByGesture.removeAll(
            keepingCapacity: true
        )
        capturedDragByMouseEventNumber.removeAll(
            keepingCapacity: true
        )
        dragMouseEventNumbersByGesture.removeAll(
            keepingCapacity: true
        )
        upGestureByMouseEventNumber.removeAll(
            keepingCapacity: true
        )
    }

    private func markTerminated(_ mouseEventNumber: Int64) {
        guard terminatedDragMouseEventNumbers.insert(
            mouseEventNumber
        ).inserted else {
            return
        }
        terminatedDragMouseEventNumberOrder.append(
            mouseEventNumber
        )
        if terminatedDragMouseEventNumberOrder.count >
                Self.capacity {
            let overflow =
                terminatedDragMouseEventNumberOrder.count -
                Self.capacity
            let removed = Array(
                terminatedDragMouseEventNumberOrder.prefix(
                    overflow
                )
            )
            terminatedDragMouseEventNumberOrder.removeFirst(
                overflow
            )
            for eventNumber in removed {
                terminatedDragMouseEventNumbers.remove(
                    eventNumber
                )
            }
        }
    }

    private func removeTerminatedDragMouseEventNumber(
        _ mouseEventNumber: Int64
    ) {
        guard terminatedDragMouseEventNumbers.remove(
            mouseEventNumber
        ) != nil else {
            return
        }
        terminatedDragMouseEventNumberOrder.removeAll {
            $0 == mouseEventNumber
        }
    }
}

/// Runtime gateway for low-level input events, focus changes, and global gates.
@MainActor
public final class InputController {
    private enum AccessibilitySuspensionReason {
        case accessNeeded
        case refreshNeeded
        case postEventAccessNeeded
        case processImageChanged
        case inputError
    }

    private struct RuntimeTargetIdentity {
        let bundleId: String?
        let processIdentifier: pid_t?
    }

    private struct PendingPointerFocusBoundary {
        let snapshot: HostFocusBoundaryCaptureFence.Snapshot
        let gestureIdentifier: UInt64
        let mouseEventNumber: Int64?
        /// The event-tap target and the exact AppKit delivery together prove
        /// the host for this pointer boundary. A fresh workspace lookup may
        /// transiently report loginwindow while the click is settling.
        let targetBundleId: String?
        let targetProcessIdentifier: pid_t?
        var captureRoutingCompleted: Bool
        var hostDeliveryObserved: Bool
        var becameDrag: Bool
        var captureContinuityLost: Bool
        var runtimeDispositionCompleted: Bool
    }

    private struct PendingPointerDragDelivery {
        let observation: PointerEventObservation
        let targetBundleId: String?
        var captureRoutingCompleted: Bool
        var hostDeliveryObserved: Bool
    }

    private enum PointerUpHostDeliveryWaitResult: Equatable {
        case delivered
        case timedOut
        case cancelled
    }

    private struct PendingPointerUpHostDeliveryWait {
        let gestureIdentifier: UInt64
        let continuation:
            CheckedContinuation<
                PointerUpHostDeliveryWaitResult,
                Never
            >
    }

    private struct PendingFocusBoundaryReset {
        let runtimeTaskGeneration: UInt64
        let context: RuntimeResetContext
        let resetLeases: [RuntimeResetLease]
    }

    private struct PendingPointerCaptureRecovery {
        let cancellationSequence: UInt64
        let focusBoundaryCut:
            HostFocusBoundaryCaptureFence.Snapshot
        let gestureIdentifier: UInt64?
        let resetGeneration: UInt64
        var resetCompleted: Bool
    }

    private struct PendingAppSwitchFocusBoundary {
        let snapshot:
            HostFocusBoundaryCaptureFence.Snapshot
        let resetLease: RuntimeResetLease
    }

    private struct FocusBoundaryRuntimeOrder {
        private(set) var resolvedThroughGlobalGeneration:
            UInt64 = 0
        private var resolvedOutOfOrderGenerations:
            Set<UInt64> = []

        mutating func resetBaseline(
            to snapshot:
                HostFocusBoundaryCaptureFence.Snapshot
        ) {
            resolvedThroughGlobalGeneration =
                snapshot.globalGeneration
            resolvedOutOfOrderGenerations.removeAll(
                keepingCapacity: true
            )
        }

        func contains(
            _ snapshot:
                HostFocusBoundaryCaptureFence.Snapshot
        ) -> Bool {
            snapshot.globalGeneration <=
                resolvedThroughGlobalGeneration
        }

        mutating func resolve(
            _ snapshot:
                HostFocusBoundaryCaptureFence.Snapshot
        ) {
            let generation = snapshot.globalGeneration
            guard generation >
                    resolvedThroughGlobalGeneration else {
                return
            }
            if generation ==
                resolvedThroughGlobalGeneration &+ 1 {
                resolvedThroughGlobalGeneration =
                    generation
                advanceThroughResolvedOutOfOrderGenerations()
            } else {
                resolvedOutOfOrderGenerations.insert(
                    generation
                )
            }
        }

        mutating func discardThrough(
            _ snapshot:
                HostFocusBoundaryCaptureFence.Snapshot
        ) {
            guard snapshot.globalGeneration >
                    resolvedThroughGlobalGeneration else {
                return
            }
            resolvedThroughGlobalGeneration =
                snapshot.globalGeneration
            resolvedOutOfOrderGenerations =
                Set(
                    resolvedOutOfOrderGenerations
                        .filter {
                            $0 >
                                resolvedThroughGlobalGeneration
                        }
                )
            advanceThroughResolvedOutOfOrderGenerations()
        }

        private mutating func advanceThroughResolvedOutOfOrderGenerations() {
            while resolvedOutOfOrderGenerations.remove(
                resolvedThroughGlobalGeneration &+ 1
            ) != nil {
                resolvedThroughGlobalGeneration &+= 1
            }
        }
    }

    // MARK: - Properties

    /// Source of low-level keystroke events.
    private let inputMonitor: any KeystrokeEventSource

    /// Receives gated input events and drives the active app pipeline.
    private let runtimeEventHandler: any RuntimeInputEventHandling

    /// App-visible state updated by input gates.
    private weak var appState: AppState?

    /// Resolves the app bundle that macOS targeted for a keystroke. Kept
    /// injectable so synthetic event sources can exercise input targeting
    /// without requiring a live foreground app.
    private let eventTargetBundleResolver: @MainActor (KeystrokeEvent) -> String?
    private let pointerTargetBundleResolver:
        @MainActor (PointerEventObservation) -> String?

    private let frontmostBundleIdProvider: @MainActor () -> String?

    /// Cached frontmost-app dedicated-support state used by runtime gates.
    private let frontmostSupportState: FrontmostAppSupportState

    /// Cached pause/accessibility suspension state read by the event tap.
    private let inputSuspensionState: InputSuspensionState
    private let userPauseState: InputSuspensionState

    /// Cheap event-tap state for consuming Tab only when a suggestion surface has
    /// an acceptable rendered suggestion for the target process.
    private let tabCaptureGate: RuntimeTabCaptureGate

    /// Runtime proof that macOS will allow the default keyboard event tap path.
    private let inputEventAccessProbe: @MainActor () -> InputEventAccessProbeReport

    /// The long-running task that pulls events from the input monitor's stream.
    private var processingTask: Task<Void, Never>?

    /// Lifecycle observers for app switches and mouse-focus changes.
    private let lifecycleObservers = InputLifecycleObservers()
    private let pointerDragDeliveryCaptureRegistry =
        PointerDragDeliveryCaptureRegistry()

    /// Periodic validator for Accessibility trust and frontmost-app gates.
    private let periodicValidator = InputPeriodicValidator()

    /// Tracks in-flight keystroke dispatch and the short-lived bundle that
    /// actually received recent typed text.
    private let typingTargetCoordinator = TypingTargetCoordinator()
    private var runtimeTaskGeneration: UInt64 = 1
    private var pendingFocusBoundaryReset:
        PendingFocusBoundaryReset?
    private var focusBoundaryAllowsNextExplicitRefreshActivation = false
    /// Pointer capture and host-delivered focus are separate phases. The event
    /// tap publishes capture facts; the global mouse monitor proves that the
    /// pass-through click has reached AppKit and schedules post-focus refresh.
    private var pendingPointerFocusBoundaries:
        [PendingPointerFocusBoundary] = []
    /// A recovery cut cannot advance past a pass-through mouse-down until the
    /// exact AppKit delivery and a reset registered after that delivery have
    /// both completed.
    private var pendingPointerCaptureRecoveries:
        [PendingPointerCaptureRecovery] = []
    /// If the generic one-second fail-closed path wins before an exact
    /// pass-through delivery, retain its identity so a genuinely late host
    /// focus change still registers a fresh destructive reset.
    private var lateCancelledPointerHostDeliveryEventNumbers:
        [Int64] = []
    /// Host delivery can beat ordered capture consumption. Keep exact AppKit
    /// mouse-event identities rather than FIFO credits so tap recovery cannot
    /// erase a new click or let an old callback prove a later one.
    private var unmatchedHostPointerDeliveryEventNumbers:
        [Int64] = []
    private static let unmatchedHostPointerDeliveryLimit =
        32
    /// Text selection must be read after Codex has received the drag event but
    /// before mouse-up clears its WebArea marker. Correlate the tap capture and
    /// AppKit delivery by exact mouse-event number; neither side alone proves
    /// that boundary.
    private var pendingPointerDragDeliveries:
        [Int64: PendingPointerDragDelivery] = [:]
    private var unmatchedHostPointerDragDeliveryEventNumbers:
        [Int64] = []
    private static let pendingPointerDragDeliveryLimit = 64
    /// Capture-time mouse-up can enter the ordered stream before AppKit has
    /// invoked its delivered-drag callbacks. Keep the route alive until the
    /// exact delivered mouse-up proves every preceding callback has run.
    private var targetProcessIdentifierByPointerGesture:
        [UInt64: pid_t] = [:]
    private var externallyDeliveredDragGestureIdentifiers:
        Set<UInt64> = []
    private var deliveredPointerUpEventNumbers: [Int64] = []
    private var pendingPointerUpHostDeliveryWaits:
        [Int64: PendingPointerUpHostDeliveryWait] = [:]
    private var pointerUpHostDeliveryTimeoutTasks:
        [Int64: Task<Void, Never>] = [:]
    private static let deliveredPointerUpEventNumberLimit = 64
    private static let pointerUpHostDeliveryTimeoutNanoseconds:
        UInt64 = 250_000_000
    /// The first drag packet invalidates the mouse-down surface proof. Later
    /// packets in the same physical gesture must not repeatedly reset runtime.
    private var surfaceInvalidatedPointerDragGestureIdentifier: UInt64?
    private var pendingAppSwitchFocusBoundaries:
        [PendingAppSwitchFocusBoundary] = []
    private var focusBoundaryRuntimeOrder =
        FocusBoundaryRuntimeOrder()
    private static let postFocusBoundaryAcquisitionDelayNanoseconds: UInt64 =
        80_000_000
    private static let focusBoundaryResolutionTimeoutNanoseconds: UInt64 =
        1_000_000_000

    /// Whether the input path is paused by the user.
    /// When true, all keystroke processing and downstream work is skipped.
    /// The CGEvent tap remains active so the pause can be toggled at any time.
    private(set) var isPaused: Bool = false
    private var accessibilitySuspensionReason: AccessibilitySuspensionReason?
    private var inputLifecycleGeneration: UInt64 = 0
    private var isStopping = false
    private var eventPostAccessRecoveryTask: Task<Void, Never>?
    private var eventPostAccessRecoveryIdentifier: UInt64 = 0
    private var processImageTerminationTask: Task<Void, Never>?

    // MARK: - Initialization

    public convenience init(
        inputMonitor: any KeystrokeEventSource = InputMonitor(),
        runtimeEventHandler: (any RuntimeInputEventHandling)? = nil,
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate(),
        inputEventAccessProbe: @escaping @MainActor () -> InputEventAccessProbeReport = {
            InputEventAccessProbe.evaluate()
        }
    ) {
        self.init(
            inputMonitor: inputMonitor,
            runtimeEventHandler: runtimeEventHandler ?? NoOpRuntimeInputEventHandler(),
            tabCaptureGate: tabCaptureGate,
            eventTargetBundleResolver: nil,
            dependencies: InputGateDependencies(),
            inputEventAccessProbe: inputEventAccessProbe
        )
    }

    init(
        inputMonitor: any KeystrokeEventSource = InputMonitor(),
        runtimeEventHandler: any RuntimeInputEventHandling = NoOpRuntimeInputEventHandler(),
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate(),
        eventTargetBundleResolver: (@MainActor (KeystrokeEvent) -> String?)? = nil,
        pointerTargetBundleResolver:
            (@MainActor (PointerEventObservation) -> String?)? = nil,
        dependencies: InputGateDependencies,
        inputEventAccessProbe: @escaping @MainActor () -> InputEventAccessProbeReport = {
            InputEventAccessProbe.evaluate()
        }
    ) {
        self.inputMonitor = inputMonitor
        self.runtimeEventHandler = runtimeEventHandler
        self.tabCaptureGate = tabCaptureGate
        self.inputEventAccessProbe = inputEventAccessProbe
        self.eventTargetBundleResolver = eventTargetBundleResolver ?? Self.defaultEventTargetBundleId
        self.pointerTargetBundleResolver =
            pointerTargetBundleResolver ?? Self.defaultPointerTargetBundleId
        self.frontmostBundleIdProvider = dependencies.frontmostBundleIdProvider
        self.frontmostSupportState = dependencies.frontmostSupportState
        self.inputSuspensionState = dependencies.inputSuspensionState
        self.userPauseState = dependencies.userPauseState
    }

    // MARK: - Runtime Controls

    func start(
        initialState: InputStartPreflightReport,
        appState: AppState,
        userPaused: Bool
    ) async throws {
        guard processingTask == nil else {
            DiagnosticLog.log("[Input] start skipped: already running")
            return
        }

        isStopping = false
        inputLifecycleGeneration &+= 1
        if inputLifecycleGeneration == 0 {
            inputLifecycleGeneration = 1
        }
        eventPostAccessRecoveryTask?.cancel()
        eventPostAccessRecoveryTask = nil
        eventPostAccessRecoveryIdentifier &+= 1
        resetFocusBoundaryRuntimeTracking()
        self.appState = appState
        isPaused = userPaused
        accessibilitySuspensionReason = nil
        inputSuspensionState.update(blocked: userPaused)
        userPauseState.update(blocked: userPaused)
        applyInitialGateState(initialState)

        do {
            try await startInputMonitorPipeline()
        } catch InputMonitorError.processImageChanged {
            enterProcessImageChangedTerminalState(
                source: "inputStartup"
            )
            throw InputMonitorError.processImageChanged
        }

        lifecycleObservers.start(
            onAppSwitchObserved: { [weak self] in
                self?.observeAppSwitchBoundary()
            },
            onAppSwitch: { [weak self] in
                guard let self,
                      self.handleAppSwitch() else {
                    return
                }
                self.resolvePendingAppSwitchBoundaries()
            },
            onMouseFocusChanged: {
                [weak self] mouseEventNumber in
                self?.handleMouseFocusChanged(
                    mouseEventNumber:
                        mouseEventNumber
                )
            },
            onPointerDragDelivered: {
                [weak self] mouseEventNumber in
                self?.handlePointerDragHostDelivery(
                    mouseEventNumber:
                        mouseEventNumber
                )
            },
            onPointerUpDelivered: {
                [weak self] mouseEventNumber in
                self?.handlePointerUpHostDelivery(
                    mouseEventNumber:
                        mouseEventNumber
                )
            },
            onViewportChanged: { [weak self] in
                self?.handleViewportChanged()
            }
        )

        periodicValidator.start(
            isInputSuspended: { [weak self] in
                self?.isInputSuspended ?? true
            },
            onSuspendedValidation: { [weak self] in
                self?.scheduleEventPostAccessRecoveryAttempt(
                    trigger: "periodicValidation"
                )
            },
            onAccessibilityRevoked: { [weak self] in
                self?.handleAccessibilityRevoked()
            },
            onAccessibilityRestored: { [weak self] in
                Task { @MainActor in
                    await self?.handleAccessibilityRestored()
                }
            },
            frontmostSupportIsSupported: { [frontmostSupportState] in
                frontmostSupportState.isSupported
            },
            updateFrontmostSupport: { [weak self] in
                self?.updateFrontmostSupportState() ?? false
            },
            frontmostSupportBundleId: { [frontmostSupportState] in
                frontmostSupportState.snapshot().bundleId
            }
        )

        applyLiveInputState(reason: "start")
        scheduleInitialSurfaceProofRefreshIfNeeded(
            frontmostBundleId: initialState.frontmostBundleId
        )
        DiagnosticLog.log("[Input] Input controller started")
    }

    /// Pauses input handling. Skips all event processing until `resume()` is
    /// called.
    func pause() {
        isPaused = true
        inputSuspensionState.update(blocked: true)
        userPauseState.update(blocked: true)
        applyLiveInputState(reason: "pause")
        scheduleRuntimeReset(reason: "inputPaused")
        #if DEBUG
        InputGatewayDiagnostics.record("input.pause")
        #endif
    }

    /// Resumes input handling after a `pause()`.
    func resume() {
        isPaused = false
        inputSuspensionState.update(blocked: isAccessibilitySuspended)
        userPauseState.update(blocked: false)
        applyLiveInputState(reason: "resume")
        scheduleCurrentTargetPretypingAcquisitionAfterRuntimeReset(
            reason: "inputResumed"
        )
        #if DEBUG
        InputGatewayDiagnostics.record("input.resume")
        #endif
    }

    /// Stops live input and cancels pending input work.
    ///
    /// This immediately stops the event loop and clears any pending input work.
    func stop() async {
        isStopping = true
        inputLifecycleGeneration &+= 1
        if inputLifecycleGeneration == 0 {
            inputLifecycleGeneration = 1
        }
        eventPostAccessRecoveryTask?.cancel()
        eventPostAccessRecoveryTask = nil
        eventPostAccessRecoveryIdentifier &+= 1
        guard await inputMonitor.stop() else {
            DiagnosticLog.log("[Input] Input monitor stop timed out; keeping input state active")
            return
        }

        await cancelAndAwaitInputProcessingTasks()
        tabCaptureGate
            .terminalizeSemanticInputForPipelineStop()
        HostTextMutationCaptureFence.reconcileAfterPipelineStop()
        resetFocusBoundaryRuntimeTracking()
        periodicValidator.stop()
        lifecycleObservers.stop()
        typingTargetCoordinator.clearTypingTarget()
        await resetRuntimeNow(reason: "inputStopped")
        inputSuspensionState.update(blocked: false)
        userPauseState.update(blocked: false)
        appState = nil
        DiagnosticLog.log("[Input] Input controller stopped")
        #if DEBUG
        InputGatewayDiagnostics.record("input.stop", includeResource: true)
        #endif
    }

    // MARK: - Internal Logic

    private static func defaultEventTargetBundleId(for event: KeystrokeEvent) -> String? {
        guard let processIdentifier = event.targetProcessIdentifier,
              processIdentifier > 0 else {
            return nil
        }

        // The event-target PID is captured in the event-tap callback. Prefer
        // the exact frontmost application snapshot when it still names that
        // process: NSRunningApplication(processIdentifier:) can transiently
        // omit bundle metadata for an otherwise live target between adjacent
        // keystrokes.
        if let frontmostApp = NSWorkspace.shared.frontmostApplication,
           frontmostApp.processIdentifier == processIdentifier,
           let bundleId = normalizedBundleId(frontmostApp.bundleIdentifier) {
            return bundleId
        }

        guard let app = NSRunningApplication(
                  processIdentifier: processIdentifier
              ) else {
            return nil
        }
        return normalizedBundleId(app.bundleIdentifier)
    }

    private static func defaultPointerTargetBundleId(
        for observation: PointerEventObservation
    ) -> String? {
        guard let processIdentifier = observation.targetProcessIdentifier,
              processIdentifier > 0 else {
            return nil
        }

        if let frontmostApp = NSWorkspace.shared.frontmostApplication,
           frontmostApp.processIdentifier == processIdentifier,
           let bundleId = normalizedBundleId(frontmostApp.bundleIdentifier) {
            return bundleId
        }

        guard let app = NSRunningApplication(
                  processIdentifier: processIdentifier
              ) else {
            return nil
        }
        return normalizedBundleId(app.bundleIdentifier)
    }

    private static func normalizedBundleId(_ bundleId: String?) -> String? {
        guard let bundleId = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bundleId.isEmpty else {
            return nil
        }
        return bundleId
    }

    private func applyInitialGateState(_ initialState: InputStartPreflightReport) {
        frontmostSupportState.update(
            bundleId: initialState.frontmostBundleId,
            supported: Self.hasDedicatedRuntimeSupport(bundleId: initialState.frontmostBundleId)
        )

        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.startPreflightApplied",
            appBundleId: initialState.frontmostBundleId,
            fields: [
                "frontmostBundleId": initialState.frontmostBundleId ?? "nil",
                "frontmostSupported": "\(frontmostSupportState.isSupported)",
            ]
        )
        #endif
    }

    @discardableResult
    func updateFrontmostSupportState() -> Bool {
        let observedBundleId = Self.normalizedBundleId(
            frontmostBundleIdProvider()
        )
        let currentSupport = frontmostSupportState.snapshot()
        if currentSupport.supported,
           !Self.hasDedicatedRuntimeSupport(bundleId: observedBundleId),
           Self.isIndeterminateSystemFrontmostBundleId(observedBundleId),
           let targetEvidence =
                supportedTargetEvidenceForFrontmostValidation(),
           targetEvidence.bundleId == currentSupport.bundleId {
            #if DEBUG
            InputGatewayDiagnostics.record(
                "input.frontmostValidation.targetEvidencePreserved",
                appBundleId: targetEvidence.bundleId,
                fields: [
                    "observedBundleId": observedBundleId ?? "nil",
                    "resolvedBundleId": targetEvidence.bundleId,
                    "evidenceSource": targetEvidence.source,
                ]
            )
            #endif
            return updateFrontmostSupportState(
                bundleId: targetEvidence.bundleId,
                reason: "frontmostValidationTargetEvidence"
            )
        }
        return updateFrontmostSupportState(
            bundleId: observedBundleId,
            reason: "frontmostValidation"
        )
    }

    @discardableResult
    func updateFrontmostSupportState(
        bundleId: String?,
        reason: String,
        resetOnEnteringUnsupported: Bool = true
    ) -> Bool {
        let wasSupported = frontmostSupportState.isSupported
        let isSupported = Self.hasDedicatedRuntimeSupport(bundleId: bundleId)
        frontmostSupportState.update(bundleId: bundleId, supported: isSupported)
        applyLiveInputState(reason: reason)
        if resetOnEnteringUnsupported, !isSupported, wasSupported {
            scheduleRuntimeReset(reason: "frontmostUnsupported:\(reason):\(bundleId ?? "nil")")
        }
        return isSupported
    }

    private static func hasDedicatedRuntimeSupport(bundleId: String?) -> Bool {
        guard let bundleId,
              !bundleId.isEmpty else {
            return false
        }
        if bundleId == Bundle.main.bundleIdentifier {
            return true
        }
        return hasDedicatedRuntimeSupportForEventTarget(bundleId: bundleId)
    }

    private static func hasDedicatedRuntimeSupportForEventTarget(bundleId: String?) -> Bool {
        guard let bundleId,
              !bundleId.isEmpty else {
            return false
        }
        return AppProfileRegistry
            .runtimeHostProfile(for: bundleId)
            .runtimeSupportMode == .dedicatedIntegration
    }

    private static func isIndeterminateSystemFrontmostBundleId(
        _ bundleId: String?
    ) -> Bool {
        bundleId == nil || bundleId == "com.apple.loginwindow"
    }

    private func supportedTargetEvidenceForFrontmostValidation()
        -> (bundleId: String, source: String)? {
        if let processIdentifier =
                tabCaptureGate.acceptanceProtectedTargetProcessIdentifier,
           let bundleId = Self.normalizedBundleId(
                NSRunningApplication(
                    processIdentifier: processIdentifier
                )?.bundleIdentifier
           ),
           Self.hasDedicatedRuntimeSupportForEventTarget(
                bundleId: bundleId
           ) {
            return (
                bundleId: bundleId,
                source: "acceptanceProtectedEventTarget"
            )
        }

        if let lock = typingTargetCoordinator.activeTypingTargetLock(),
           Self.hasDedicatedRuntimeSupportForEventTarget(
                bundleId: lock.bundleId
           ) {
            return (
                bundleId: lock.bundleId,
                source: "recentTypingEventTarget"
            )
        }

        if let processIdentifier = runtimeEventHandler
                .protectedTargetProcessIdentifierForIndeterminateFrontmost(),
           let bundleId = Self.normalizedBundleId(
                NSRunningApplication(
                    processIdentifier: processIdentifier
                )?.bundleIdentifier
           ),
           Self.hasDedicatedRuntimeSupportForEventTarget(
                bundleId: bundleId
           ) {
            return (
                bundleId: bundleId,
                source: "runtimeProtectedEventTarget"
            )
        }
        return nil
    }

    private func scheduleRuntimeReset(
        surfaceID: String? = nil,
        reason: String = "resetRequested"
    ) {
        tabCaptureGate.clear()
        pendingFocusBoundaryReset = nil
        focusBoundaryAllowsNextExplicitRefreshActivation = false
        runtimeTaskGeneration += 1
        let taskGeneration = runtimeTaskGeneration
        let resetLease = runtimeEventHandler.beginReset(
            surfaceID: surfaceID,
            context: .legacy(reason)
        )
        Task { @MainActor [weak self] in
            guard let self else { return }
            await resetLease.waitForCompletion()
            guard self.runtimeTaskGeneration == taskGeneration else {
                self.recordStaleRuntimeResetIgnored(
                    surfaceID: surfaceID,
                    reason: reason,
                    taskGeneration: taskGeneration
                )
                return
            }
        }
    }

    @discardableResult
    private func scheduleRuntimeActiveReset(
        reason: String,
        context: RuntimeResetContext? = nil,
        pretypingSurfaceProofRefresh: RuntimeSurfaceProofRefresh? = nil,
        pretypingAcquisitionDelayNanoseconds: UInt64 = 0
    ) -> PendingFocusBoundaryReset {
        let resetContext = context ?? .legacy(reason)
        tabCaptureGate.clear()
        runtimeTaskGeneration += 1
        let taskGeneration = runtimeTaskGeneration
        let resetLeases:
            [RuntimeResetLease]
        if case .focusBoundary(.appSwitch) =
                resetContext.kind,
           !pendingAppSwitchFocusBoundaries.isEmpty {
            resetLeases = [
                runtimeEventHandler.beginActiveReset(
                    context: resetContext,
                    extending:
                        pendingAppSwitchFocusBoundaries
                            .map(\.resetLease)
                ),
            ]
        } else {
            resetLeases = [
                runtimeEventHandler.beginActiveReset(
                    context: resetContext
                ),
            ]
        }
        let pendingReset = PendingFocusBoundaryReset(
            runtimeTaskGeneration: taskGeneration,
            context: resetContext,
            resetLeases: resetLeases
        )
        pendingFocusBoundaryReset = pendingReset
        focusBoundaryAllowsNextExplicitRefreshActivation = true
        Task { @MainActor [weak self, runtimeEventHandler] in
            guard let self else { return }
            defer {
                if self.pendingFocusBoundaryReset?
                        .runtimeTaskGeneration ==
                        taskGeneration {
                    self.pendingFocusBoundaryReset = nil
                }
            }
            guard self.runtimeTaskGeneration == taskGeneration else {
                self.recordStaleRuntimeResetIgnored(
                    surfaceID: nil,
                    reason: reason,
                    taskGeneration: taskGeneration
                )
                return
            }
            for resetLease in resetLeases {
                await resetLease.waitForCompletion()
            }
            guard self.runtimeTaskGeneration == taskGeneration else {
                self.recordStaleRuntimeResetIgnored(
                    surfaceID: nil,
                    reason: reason,
                    taskGeneration: taskGeneration
                )
                return
            }
            if let pretypingSurfaceProofRefresh {
                if pretypingAcquisitionDelayNanoseconds > 0 {
                    do {
                        try await Task.sleep(
                            nanoseconds: pretypingAcquisitionDelayNanoseconds
                        )
                    } catch {
                        return
                    }
                }
                guard self.runtimeTaskGeneration == taskGeneration else {
                    self.recordStaleRuntimeSurfaceProofRefreshIgnored(
                        reason: pretypingSurfaceProofRefresh.reason,
                        targetBundleId: pretypingSurfaceProofRefresh.targetBundleId,
                        targetProcessIdentifier:
                            pretypingSurfaceProofRefresh.targetProcessIdentifier,
                        taskGeneration: taskGeneration
                    )
                    return
                }
                if let skipReason = self.pretypingAcquisitionSkipReason(
                    targetBundleId: pretypingSurfaceProofRefresh.targetBundleId,
                    targetProcessIdentifier:
                        pretypingSurfaceProofRefresh.targetProcessIdentifier
                ) {
                    self.recordSurfaceProofRefreshSkipped(
                        reason: pretypingSurfaceProofRefresh.reason,
                        targetBundleId: pretypingSurfaceProofRefresh.targetBundleId,
                        targetProcessIdentifier:
                            pretypingSurfaceProofRefresh.targetProcessIdentifier,
                        skipReason: skipReason
                    )
                    return
                }
                await runtimeEventHandler.refreshSurfaceProof(
                    pretypingSurfaceProofRefresh
                )
            }
        }
        return pendingReset
    }

    private func scheduleRuntimeSurfaceProofRefresh(
        reason: RuntimeSurfaceProofRefreshReason,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?,
        preserveTabCaptureGate: Bool = false,
        allowsAdapterActivation: Bool = false,
        isPretypingSurfaceAcquisition: Bool = false,
        delayNanoseconds: UInt64 = 0
    ) {
        if !preserveTabCaptureGate {
            tabCaptureGate.clear()
        }
        if reason == .appSwitch {
            pendingFocusBoundaryReset = nil
            focusBoundaryAllowsNextExplicitRefreshActivation = false
            runtimeTaskGeneration += 1
        }
        let taskGeneration = runtimeTaskGeneration
        let idleModelPreparationCancellationGeneration =
            isPretypingSurfaceAcquisition
                ? LocalAutocompleteModelExecutor.idlePreparationCancellationGeneration
                : nil
        let hostTextMutationGenerationFence = targetProcessIdentifier.flatMap {
            HostTextMutationCaptureFence.latestGeneration(for: $0)
        }
        let hostTextMutationResolutionFence = targetProcessIdentifier.flatMap {
            HostTextMutationCaptureFence.latestRuntimeResolutionGeneration(
                for: $0
            )
        }
        Task { @MainActor [weak self, runtimeEventHandler] in
            guard let self else { return }
            if delayNanoseconds > 0 {
                do {
                    try await Task.sleep(nanoseconds: delayNanoseconds)
                } catch {
                    return
                }
            }
            guard self.runtimeTaskGeneration == taskGeneration else {
                self.recordStaleRuntimeSurfaceProofRefreshIgnored(
                    reason: reason,
                    targetBundleId: targetBundleId,
                    targetProcessIdentifier: targetProcessIdentifier,
                    taskGeneration: taskGeneration
                )
                return
            }
            if isPretypingSurfaceAcquisition,
               let skipReason = self.pretypingAcquisitionSkipReason(
                   targetBundleId: targetBundleId,
                   targetProcessIdentifier: targetProcessIdentifier
               ) {
                self.recordSurfaceProofRefreshSkipped(
                    reason: reason,
                    targetBundleId: targetBundleId,
                    targetProcessIdentifier: targetProcessIdentifier,
                    skipReason: skipReason
                )
                return
            }
            let settledHostTextMutationGenerationFence = delayNanoseconds > 0
                ? targetProcessIdentifier.flatMap {
                    HostTextMutationCaptureFence.latestGeneration(for: $0)
                }
                : hostTextMutationGenerationFence
            let settledHostTextMutationResolutionFence = delayNanoseconds > 0
                ? targetProcessIdentifier.flatMap {
                    HostTextMutationCaptureFence
                        .latestRuntimeResolutionGeneration(for: $0)
                }
                : hostTextMutationResolutionFence
            await runtimeEventHandler.refreshSurfaceProof(RuntimeSurfaceProofRefresh(
                reason: reason,
                targetBundleId: targetBundleId,
                targetProcessIdentifier: targetProcessIdentifier,
                allowsAdapterActivation: allowsAdapterActivation,
                isPretypingSurfaceAcquisition: isPretypingSurfaceAcquisition,
                idleModelPreparationCancellationGeneration:
                    idleModelPreparationCancellationGeneration,
                hostTextMutationGenerationFence:
                    settledHostTextMutationGenerationFence,
                hostTextMutationResolutionFence:
                    settledHostTextMutationResolutionFence
            ))
        }
    }

    private func recordStaleRuntimeSurfaceProofRefreshIgnored(
        reason: RuntimeSurfaceProofRefreshReason,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?,
        taskGeneration: UInt64
    ) {
        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.surfaceProofRefresh.ignored",
            appBundleId: targetBundleId,
            fields: [
                "reason": reason.rawValue,
                "targetBundleId": targetBundleId ?? "nil",
                "targetPid": targetProcessIdentifier.map(String.init) ?? "nil",
                "ignoredReason": "staleRuntimeTaskGeneration",
                "taskGeneration": String(taskGeneration),
                "currentGeneration": String(runtimeTaskGeneration),
            ]
        )
        #else
        _ = reason
        _ = targetBundleId
        _ = targetProcessIdentifier
        _ = taskGeneration
        #endif
    }

    private func recordStaleRuntimeResetIgnored(
        surfaceID: String?,
        reason: String,
        taskGeneration: UInt64
    ) {
        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.runtimeReset.ignored",
            appBundleId: frontmostBundleIdForDiagnostics(),
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "reason": reason,
                "ignoredReason": "staleRuntimeTaskGeneration",
                "taskGeneration": String(taskGeneration),
                "currentGeneration": String(runtimeTaskGeneration),
            ]
        )
        #else
        _ = surfaceID
        _ = reason
        _ = taskGeneration
        #endif
    }

    private func scheduleInitialSurfaceProofRefreshIfNeeded(
        frontmostBundleId: String?
    ) {
        scheduleGuardedPretypingSurfaceAcquisition(
            reason: .appSwitch,
            targetBundleId: frontmostBundleId,
            targetProcessIdentifier:
                NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
    }

    private func scheduleGuardedPretypingSurfaceAcquisition(
        reason: RuntimeSurfaceProofRefreshReason,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?,
        delayNanoseconds: UInt64 = 0
    ) {
        guard let refresh = pretypingSurfaceProofRefreshIfAllowed(
            reason: reason,
            targetBundleId: targetBundleId,
            targetProcessIdentifier: targetProcessIdentifier
        ) else {
            return
        }
        scheduleRuntimeSurfaceProofRefresh(
            reason: refresh.reason,
            targetBundleId: refresh.targetBundleId,
            targetProcessIdentifier: refresh.targetProcessIdentifier,
            allowsAdapterActivation: true,
            isPretypingSurfaceAcquisition: true,
            delayNanoseconds: delayNanoseconds
        )
    }

    private func pretypingSurfaceProofRefreshIfAllowed(
        reason: RuntimeSurfaceProofRefreshReason,
        origin: RuntimeSurfaceProofRefreshOrigin = .independent,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?
    ) -> RuntimeSurfaceProofRefresh? {
        if let skipReason = pretypingAcquisitionSkipReason(
            targetBundleId: targetBundleId,
            targetProcessIdentifier: targetProcessIdentifier
        ) {
            recordSurfaceProofRefreshSkipped(
                reason: reason,
                targetBundleId: targetBundleId,
                targetProcessIdentifier: targetProcessIdentifier,
                skipReason: skipReason
            )
            return nil
        }
        return runtimeSurfaceProofRefresh(
            reason: reason,
            origin: origin,
            eventTargetBundleId: targetBundleId,
            eventTargetProcessIdentifier: targetProcessIdentifier,
            allowsAdapterActivation: true,
            isPretypingSurfaceAcquisition: true
        )
    }

    private func pretypingAcquisitionSkipReason(
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?
    ) -> String? {
        if isInputSuspended { return "inputSuspended" }
        guard frontmostSupportState.isSupported,
              Self.hasDedicatedRuntimeSupport(bundleId: targetBundleId) else {
            return "unsupportedApp"
        }
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let currentBundleId = Self.normalizedBundleId(frontmostBundleIdProvider())
            ?? Self.normalizedBundleId(frontmostApp?.bundleIdentifier)
        if let targetBundleId = Self.normalizedBundleId(targetBundleId),
           currentBundleId != targetBundleId {
            return "staleTargetBundle"
        }
        if let targetProcessIdentifier,
           let currentProcessIdentifier = frontmostApp?.processIdentifier,
           currentProcessIdentifier != targetProcessIdentifier {
            return "staleTargetProcess"
        }
        return nil
    }

    private func scheduleCurrentTargetPretypingAcquisitionAfterRuntimeReset(
        reason: String
    ) {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostBundleId = Self.normalizedBundleId(frontmostBundleIdProvider())
            ?? Self.normalizedBundleId(frontmostApp?.bundleIdentifier)
        _ = updateFrontmostSupportState(
            bundleId: frontmostBundleId,
            reason: reason,
            resetOnEnteringUnsupported: false
        )
        let refresh = pretypingSurfaceProofRefreshIfAllowed(
            reason: .appSwitch,
            targetBundleId: frontmostBundleId,
            targetProcessIdentifier: frontmostApp?.processIdentifier
        )
        scheduleRuntimeActiveReset(
            reason: "\(reason)PretypingSurfaceAcquisition",
            pretypingSurfaceProofRefresh: refresh
        )
    }

    private func runtimeSurfaceProofRefresh(
        reason: RuntimeSurfaceProofRefreshReason,
        origin: RuntimeSurfaceProofRefreshOrigin = .independent,
        eventTargetBundleId: String?,
        eventTargetProcessIdentifier: pid_t?,
        allowsAdapterActivation: Bool = false,
        isPretypingSurfaceAcquisition: Bool = false
    ) -> RuntimeSurfaceProofRefresh {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let identity = runtimeTargetIdentity(
            eventTargetBundleId: eventTargetBundleId,
            eventTargetProcessIdentifier:
                eventTargetProcessIdentifier,
            frontmostBundleId:
                Self.normalizedBundleId(
                    frontmostBundleIdProvider()
                ) ??
                Self.normalizedBundleId(
                    frontmostApp?.bundleIdentifier
                ),
            frontmostProcessIdentifier:
                frontmostApp?.processIdentifier
        )
        let targetBundleId = identity.bundleId
        let targetProcessIdentifier = identity.processIdentifier
        return RuntimeSurfaceProofRefresh(
            reason: reason,
            origin: origin,
            targetBundleId: targetBundleId,
            targetProcessIdentifier: targetProcessIdentifier,
            allowsAdapterActivation: allowsAdapterActivation,
            isPretypingSurfaceAcquisition: isPretypingSurfaceAcquisition,
            idleModelPreparationCancellationGeneration:
                isPretypingSurfaceAcquisition
                    ? LocalAutocompleteModelExecutor.idlePreparationCancellationGeneration
                    : nil,
            hostTextMutationGenerationFence: targetProcessIdentifier.flatMap {
                HostTextMutationCaptureFence.latestGeneration(for: $0)
            },
            hostTextMutationResolutionFence: targetProcessIdentifier.flatMap {
                HostTextMutationCaptureFence.latestRuntimeResolutionGeneration(
                    for: $0
                )
            }
        )
    }

    /// Resolves one bundle/PID pair without combining an event's process with
    /// a different frontmost application's bundle during activation races.
    private func runtimeTargetIdentity(
        eventTargetBundleId: String?,
        eventTargetProcessIdentifier: pid_t?,
        frontmostBundleId: String?,
        frontmostProcessIdentifier: pid_t?
    ) -> RuntimeTargetIdentity {
        let eventBundleId = Self.normalizedBundleId(
            eventTargetBundleId
        )
        let frontmostBundleId = Self.normalizedBundleId(
            frontmostBundleId
        )

        switch (
            eventBundleId,
            eventTargetProcessIdentifier
        ) {
        case let (.some(bundleId), .some(processIdentifier)):
            return RuntimeTargetIdentity(
                bundleId: bundleId,
                processIdentifier: processIdentifier
            )

        case let (.some(bundleId), .none):
            return RuntimeTargetIdentity(
                bundleId: bundleId,
                processIdentifier:
                    bundleId == frontmostBundleId
                        ? frontmostProcessIdentifier
                        : nil
            )

        case let (.none, .some(processIdentifier)):
            guard processIdentifier ==
                    frontmostProcessIdentifier else {
                return RuntimeTargetIdentity(
                    bundleId: nil,
                    processIdentifier: processIdentifier
                )
            }
            return RuntimeTargetIdentity(
                bundleId: frontmostBundleId,
                processIdentifier: processIdentifier
            )

        case (.none, .none):
            return RuntimeTargetIdentity(
                bundleId: frontmostBundleId,
                processIdentifier: frontmostProcessIdentifier
            )
        }
    }

    private func resetRuntimeNow(
        surfaceID: String? = nil,
        reason: String = "resetRequested"
    ) async {
        tabCaptureGate.clear()
        pendingFocusBoundaryReset = nil
        focusBoundaryAllowsNextExplicitRefreshActivation = false
        runtimeTaskGeneration += 1
        await runtimeEventHandler.beginReset(
            surfaceID: surfaceID,
            context: .legacy(reason)
        ).waitForCompletion()
    }

    private func cancelAndAwaitInputProcessingTasks() async {
        let physicalInputTask = processingTask
        processingTask = nil
        physicalInputTask?.cancel()
        await physicalInputTask?.value
    }

    private func startInputMonitorPipeline() async throws {
        let inputCaptureLease =
            tabCaptureGate.setOrderedInputDeliveryHandler(
            authorizationProvider: { [inputMonitor] in
                inputMonitor.acquireEventPostReplayAuthorization()
            },
            {
                [
                    inputMonitor,
                    pointerDragDeliveryCaptureRegistry,
                ] delivery, authorization in
                switch delivery {
                case .replayKeyboard(let deliveries):
                    return inputMonitor
                        .replayConsumedKeyboardEvents(
                            deliveries,
                            authorization: authorization
                        )
                        .completesOrderedDelivery
                case .replayPointer(let replay):
                    let result = inputMonitor
                        .replayConsumedPointerEvent(
                            replay,
                            authorization: authorization,
                            prepareHostDelivery: {
                                replay in
                                pointerDragDeliveryCaptureRegistry
                                    .register(replay)
                            }
                        )
                    switch result {
                    case .posted:
                        break
                    case .discardedCancelledGesture:
                        pointerDragDeliveryCaptureRegistry
                            .cancel(
                                gestureIdentifier:
                                    replay.gestureIdentifier
                            )
                    case .discardedPostAccessDenied:
                        pointerDragDeliveryCaptureRegistry
                            .cancel(
                                gestureIdentifier:
                                    replay.gestureIdentifier
                            )
                    case .failed:
                        pointerDragDeliveryCaptureRegistry
                            .cancelFailedReplay(replay)
                    }
                    return result.completesOrderedDelivery
                case .emitCapturedTab(let event):
                    inputMonitor.emitConsumedEvents([event])
                    return true
                }
            },
            onBarrierResolution: {
                [weak self, tabCaptureGate] resolution in
                Task { @MainActor [weak self, tabCaptureGate] in
                    guard let self else { return }
                    switch resolution.request {
                    case .runtimeReset(let reason):
                        await self.resetRuntimeNow(
                            reason: reason.rawValue
                        )
                        self.resetFocusBoundaryRuntimeTracking()

                    case .physicalSuggestionClear(
                        let publisherID
                    ):
                        let settlement =
                            await self.runtimeEventHandler
                                .clearPhysicalSuggestionDisplay(
                                    publisherID:
                                        publisherID
                                )
                        if !settlement
                            .confirmsPhysicalDisplayEmpty {
                            await self.resetRuntimeNow(
                                reason:
                                    "physicalSuggestionClearUnsettled:"
                                    + settlement.rawValue
                                    + ":"
                                    + publisherID
                            )
                            self
                                .resetFocusBoundaryRuntimeTracking()
                        }
                    }
                    tabCaptureGate.resumeOrderedInput(
                        afterBarrierResolution:
                            resolution.identifier
                    )
                }
            }
        )
        await inputMonitor.setPointerEventDispositionProvider { [
            tabCaptureGate,
            pointerDragDeliveryCaptureRegistry,
            inputCaptureLease
        ] replay in
            pointerDragDeliveryCaptureRegistry.register(replay)
            return tabCaptureGate.pointerEventDisposition(
                for: replay,
                captureLease: inputCaptureLease
            )
        }
        await inputMonitor.setEventDispositionProvider { [
            inputSuspensionState,
            tabCaptureGate,
            inputCaptureLease
        ] capture in
            if let continuationDisposition =
                tabCaptureGate.dispositionForConsumedGestureContinuation(capture) {
                return continuationDisposition
            }
            if tabCaptureGate.holdRawKeyboardEventBehindOrderedInputIfNeeded(
                capture,
                captureLease: inputCaptureLease
            ) {
                return .consumeWithoutEmit
            }
            guard let event = capture.semanticKeyDown else {
                return .passThroughWithoutEmit
            }
            if event.isClipboardCommandThatMustWaitForProtectedLease,
               tabCaptureGate
                   .holdClipboardCommandDuringProtectedPasteboardLease(
                       capture,
                       captureLease: inputCaptureLease
                   ) {
                return .consumeWithoutEmit
            }
            let inputSuspended = inputSuspensionState.isBlocked
            if inputSuspended {
                if tabCaptureGate
                    .holdPhysicalEventBehindOrderedInputIfNeeded(
                        capture,
                        captureLease: inputCaptureLease
                    ) {
                    return .consumeWithoutEmit
                }
                // A blocked event still reaches the host. Revoke any captured
                // acceptance before that physical key is delivered.
                tabCaptureGate.clearVisibleAcceptance(
                    captureLease: inputCaptureLease
                )
                return .passThroughWithoutEmit
            }
            if !event.requiresRuntimeTextMutationRefresh,
               tabCaptureGate
                   .holdNonTabEventBehindOrderedInputIfNeeded(
                       capture,
                       captureLease: inputCaptureLease
                   ) {
                return .consumeWithoutEmit
            }
            if event.requiresRuntimeTextMutationRefresh {
                if tabCaptureGate.beginTextMutation(
                    for: capture,
                    captureLease: inputCaptureLease
                ) {
                    return .consumeWithoutEmit
                }
            } else if event.invalidatesSuggestionAcceptability ||
                event.invalidatesSuggestionPlacement {
                tabCaptureGate.clearVisibleAcceptance(
                    captureLease: inputCaptureLease
                )
            }
            return tabCaptureGate.disposition(
                for: capture,
                captureLease: inputCaptureLease
            )
        }

        let physicalInputStream =
            await inputMonitor.physicalInputEvents()
        let physicalInputTask = Task { [weak self] in
            guard let self else { return }
            for await event in physicalInputStream {
                switch event {
                case .keyboard(let keystroke):
                    await self.processEvent(keystroke)
                case .pointer(let observation):
                    await self.processCapturedPointerEvent(
                        observation
                    )
                case .pointerCaptureCancelled(
                    let cancellation
                ):
                    await self.processPointerCaptureCancellation(
                        cancellation
                    )
                case .eventPostAccessChanged(let change):
                    self.processEventPostAccessChange(change)
                }
            }
        }
        processingTask = physicalInputTask

        do {
            try await inputMonitor.start()
        } catch {
            await cancelAndAwaitInputProcessingTasks()
            tabCaptureGate
                .terminalizeSemanticInputForPipelineStop()
            tabCaptureGate.clear()
            if let inputMonitorError =
                    error as? InputMonitorError,
               case .eventTapStartupQuarantineNotQuiesced =
                    inputMonitorError {
                // Capture was disabled, but an already-entered callback did
                // not finish within the bounded quarantine wait. Do not
                // terminalize its mutation generation without that proof.
            } else {
                HostTextMutationCaptureFence
                    .reconcileAfterPipelineStop()
            }
            resetFocusBoundaryRuntimeTracking()
            throw error
        }
    }

    /// Applies capture-time pointer facts. Host focus has not been refreshed at
    /// this stage; `handleMouseFocusChanged()` is the post-delivery phase.
    private func processCapturedPointerEvent(
        _ observation: PointerEventObservation
    ) async {
        if observation.phase == .down {
            // A new physical gesture supersedes every delayed follow-up from
            // the preceding focus boundary before any route lookup or await.
            // The reset itself owns an immutable adapter lease and continues
            // independently; only stale token activation and refresh work are
            // revoked here.
            pendingFocusBoundaryReset = nil
            focusBoundaryAllowsNextExplicitRefreshActivation =
                false
            runtimeTaskGeneration += 1
            surfaceInvalidatedPointerDragGestureIdentifier =
                nil
        }
        registerCapturedPointerGestureTarget(
            observation
        )
        let targetBundleId = pointerTargetBundleResolver(observation)
        let pointerDragDeliveryEventNumber =
            registerCapturedPointerDragDelivery(
                observation,
                targetBundleId: targetBundleId
            )
        let focusBoundaryGeneration = registerCapturedPointerFocusBoundary(
            observation,
            targetBundleId: targetBundleId
        )
        if observation.phase == .dragged {
            markPendingPointerFocusBoundaryAsDragged(
                gestureIdentifier:
                    observation.gestureIdentifier
            )
        }
        if let mouseEventNumber =
                pointerUpEventNumberRequiringHostDelivery(
                    observation
                ) {
            let waitResult =
                await waitForPointerUpHostDelivery(
                    mouseEventNumber:
                        mouseEventNumber,
                    gestureIdentifier:
                        observation.gestureIdentifier
                )
            if waitResult == .cancelled {
                finishCapturedPointerGestureTracking(
                    observation.gestureIdentifier
                )
                return
            }
            if waitResult == .timedOut {
                // No delivered-up proof means AppKit callbacks can still be
                // queued. Tombstone the gesture before routed up closes its
                // Surface ownership so no late drag can reopen provisional
                // selection state.
                pointerDragDeliveryCaptureRegistry.cancel(
                    gestureIdentifier:
                        observation.gestureIdentifier
                )
                pendingPointerDragDeliveries =
                    pendingPointerDragDeliveries.filter {
                        $0.value.observation.gestureIdentifier !=
                            observation.gestureIdentifier
                    }
            }
            #if DEBUG
            if waitResult == .timedOut {
                InputGatewayDiagnostics.record(
                    "input.pointerUp.hostDeliveryTimedOut",
                    appBundleId: targetBundleId,
                    fields: [
                        "gestureIdentifier":
                            String(
                                observation
                                    .gestureIdentifier
                            ),
                        "mouseEventNumber":
                            String(mouseEventNumber),
                    ]
                )
            }
            #endif
        }
        await runtimeEventHandler.observePointerEvent(
            observation,
            targetBundleId: targetBundleId
        )
        invalidateSurfaceProjectionForPointerDragIfNeeded(
            observation,
            targetBundleId: targetBundleId
        )
        if let pointerDragDeliveryEventNumber,
           let deliveredDrag =
                completeCapturedPointerDragRouting(
                    mouseEventNumber:
                        pointerDragDeliveryEventNumber
                ) {
            runtimeEventHandler
                .observeHostDeliveredPointerDrag(
                    deliveredDrag.observation,
                    targetBundleId:
                        deliveredDrag.targetBundleId
                )
        }
        if observation.phase == .up,
           surfaceInvalidatedPointerDragGestureIdentifier ==
                observation.gestureIdentifier {
            surfaceInvalidatedPointerDragGestureIdentifier = nil
        }
        if observation.phase == .up {
            pendingPointerDragDeliveries =
                pendingPointerDragDeliveries.filter {
                    $0.value.observation.gestureIdentifier !=
                        observation.gestureIdentifier
                }
            finishCapturedPointerGestureTracking(
                observation.gestureIdentifier
            )
        }
        if let focusBoundaryGeneration {
            completeCapturedPointerRouting(
                globalGeneration: focusBoundaryGeneration
            )
        }
    }

    private func processPointerCaptureCancellation(
        _ cancellation:
            PointerCaptureCancellationObservation
    ) async {
        pointerDragDeliveryCaptureRegistry.cancel(
            gestureIdentifier:
                cancellation.gestureIdentifier
        )
        cancelPointerUpHostDeliveryWait(
            gestureIdentifier:
                cancellation.gestureIdentifier
        )
        deliveredPointerUpEventNumbers.removeAll(
            keepingCapacity: true
        )
        if let gestureIdentifier =
                cancellation.gestureIdentifier {
            finishCapturedPointerGestureTracking(
                gestureIdentifier
            )
        } else {
            targetProcessIdentifierByPointerGesture
                .removeAll(keepingCapacity: true)
            externallyDeliveredDragGestureIdentifiers
                .removeAll(keepingCapacity: true)
        }
        surfaceInvalidatedPointerDragGestureIdentifier =
            nil
        pendingPointerDragDeliveries =
            pendingPointerDragDeliveries.filter {
                $0.value.observation.gestureIdentifier !=
                    cancellation.gestureIdentifier
            }
        let reason =
            "pointerCaptureContinuityLost"
        let pendingReset = scheduleRuntimeActiveReset(
            reason: reason,
            context: RuntimeResetContext(
                kind: .focusBoundary(
                    .pointerCaptureCancelled(
                        gestureIdentifier:
                            cancellation
                                .gestureIdentifier
                    )
                ),
                diagnosticReason: reason
            )
        )
        pendingPointerCaptureRecoveries.append(
            PendingPointerCaptureRecovery(
                cancellationSequence:
                    cancellation.sequence,
                focusBoundaryCut:
                    cancellation.focusBoundaryCut,
                gestureIdentifier:
                    cancellation.gestureIdentifier,
                resetGeneration:
                    pendingReset.runtimeTaskGeneration,
                resetCompleted: false
            )
        )
        markCancelledPointerFocusBoundaries(
            through:
                cancellation.focusBoundaryCut
        )
        // Orphan and retained captures are covered by this reset. Any emitted
        // pass-through down remains an explicit barrier until its exact AppKit
        // delivery and a second reset registered after that delivery complete.
        for resetLease in pendingReset.resetLeases {
            await resetLease.waitForCompletion()
        }
        if let index =
                pendingPointerCaptureRecoveries.firstIndex(
                    where: {
                        $0.cancellationSequence ==
                            cancellation.sequence
                    }
                ) {
            pendingPointerCaptureRecoveries[index]
                .resetCompleted = true
        }
        completePointerCaptureRecoveriesIfReady()
        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.pointerCapture.cancelled",
            appBundleId:
                frontmostBundleIdForDiagnostics(),
            fields: [
                "sequence":
                    String(cancellation.sequence),
                "gestureIdentifier":
                    cancellation
                        .gestureIdentifier
                        .map(String.init) ?? "nil",
                "reason":
                    String(
                        describing:
                            cancellation.reason
                    ),
                "focusBoundaryCut":
                    String(
                        cancellation
                            .focusBoundaryCut
                            .globalGeneration
                    ),
            ]
        )
        #endif
    }

    private func markCancelledPointerFocusBoundaries(
        through terminalSnapshot:
            HostFocusBoundaryCaptureFence.Snapshot
    ) {
        for index in pendingPointerFocusBoundaries.indices {
            guard pendingPointerFocusBoundaries[index]
                    .snapshot.globalGeneration <=
                    terminalSnapshot
                        .globalGeneration else {
                continue
            }
            pendingPointerFocusBoundaries[index]
                .captureContinuityLost = true
        }
    }

    private func terminalizeCancelledPointerFocusBoundary(
        gestureIdentifier: UInt64?,
        through terminalSnapshot:
            HostFocusBoundaryCaptureFence.Snapshot,
        resetGeneration: UInt64
    ) {
        let terminalizedBoundaries:
            [PendingPointerFocusBoundary]
        terminalizedBoundaries =
            pendingPointerFocusBoundaries.filter {
                $0.snapshot.globalGeneration <=
                    terminalSnapshot.globalGeneration
            }
        // Capture continuity was lost globally while the tap was disabled. The
        // completed reset covers every focus-fence side effect through the
        // recovery watermark, including generations that never emitted a
        // pointer observation and therefore have no pending entry here.
        focusBoundaryRuntimeOrder.discardThrough(
            terminalSnapshot
        )
        pendingPointerFocusBoundaries.removeAll {
            $0.snapshot.globalGeneration <=
                terminalSnapshot.globalGeneration
        }
        pendingAppSwitchFocusBoundaries.removeAll {
            $0.snapshot.globalGeneration <=
                terminalSnapshot.globalGeneration
        }
        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.pointerCapture.focusBoundaryTerminalized",
            fields: [
                "gestureIdentifier":
                    gestureIdentifier
                        .map(String.init) ?? "nil",
                "scope":
                    "recoveryFocusBoundaryCut",
                "boundaryCount":
                    String(terminalizedBoundaries.count),
                "discardedThroughGlobalGeneration":
                    String(
                        terminalSnapshot.globalGeneration
                    ),
                "resetGeneration":
                    String(resetGeneration),
            ]
        )
        #else
        _ = resetGeneration
        #endif
    }

    private func completePointerCaptureRecoveriesIfReady() {
        while let recovery =
                pendingPointerCaptureRecoveries.first {
            guard recovery.resetCompleted else {
                return
            }
            let unsettledPassThroughBoundary =
                pendingPointerFocusBoundaries
                    .contains {
                        $0.snapshot.globalGeneration <=
                            recovery
                                .focusBoundaryCut
                                .globalGeneration &&
                            $0.captureContinuityLost &&
                            (!$0.hostDeliveryObserved ||
                                !$0.runtimeDispositionCompleted)
                    }
            guard !unsettledPassThroughBoundary else {
                return
            }
            pendingPointerCaptureRecoveries.removeFirst()
            terminalizeCancelledPointerFocusBoundary(
                gestureIdentifier:
                    recovery.gestureIdentifier,
                through:
                    recovery.focusBoundaryCut,
                resetGeneration:
                    recovery.resetGeneration
            )
        }
    }

    private func invalidateSurfaceProjectionForPointerDragIfNeeded(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) {
        guard observation.phase == .dragged,
              observation.gestureIdentifier > 0,
              surfaceInvalidatedPointerDragGestureIdentifier !=
                observation.gestureIdentifier else {
            return
        }
        surfaceInvalidatedPointerDragGestureIdentifier =
            observation.gestureIdentifier
        let reason = "pointerDragInvalidatedSurfaceProjection"
        scheduleRuntimeActiveReset(
            reason: reason,
            context: RuntimeResetContext(
                kind: .focusBoundary(
                    .pointerDrag(
                        gestureIdentifier:
                            observation.gestureIdentifier
                    )
                ),
                diagnosticReason: reason
            )
        )
        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.pointerDrag.surfaceProjectionInvalidated",
            appBundleId: targetBundleId,
            fields: [
                "gestureIdentifier":
                    String(observation.gestureIdentifier),
                "targetPid":
                    observation.targetProcessIdentifier
                        .map(String.init) ?? "nil",
            ]
        )
        #endif
    }

    private func registerCapturedPointerFocusBoundary(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) -> UInt64? {
        guard observation.phase == .down,
              let snapshot = observation.focusBoundarySnapshot else {
            return nil
        }

        let hostDeliveryWasAlreadyObserved: Bool
        let postHostRefreshWasAlreadyCompleted: Bool
        if observation.targetProcessIdentifier == getpid() {
            // Global NSEvent monitors intentionally do not receive events
            // delivered to this process.
            hostDeliveryWasAlreadyObserved = true
            postHostRefreshWasAlreadyCompleted = true
        } else if let mouseEventNumber =
                    observation.mouseEventNumber,
                  consumeUnmatchedHostPointerDelivery(
                    mouseEventNumber:
                        mouseEventNumber
                  ) {
            hostDeliveryWasAlreadyObserved = true
            postHostRefreshWasAlreadyCompleted = false
            #if DEBUG
            recordPointerHostDeliveryCorrelation(
                outcome: "hostFirstMatchedAtCapture",
                mouseEventNumber:
                    mouseEventNumber,
                gestureIdentifier:
                    observation.gestureIdentifier
            )
            #endif
        } else {
            hostDeliveryWasAlreadyObserved = false
            postHostRefreshWasAlreadyCompleted = false
        }

        pendingPointerFocusBoundaries.append(
            PendingPointerFocusBoundary(
                snapshot: snapshot,
                gestureIdentifier:
                    observation.gestureIdentifier,
                mouseEventNumber:
                    observation.mouseEventNumber,
                targetBundleId:
                    targetBundleId,
                targetProcessIdentifier:
                    observation.targetProcessIdentifier,
                captureRoutingCompleted: false,
                hostDeliveryObserved:
                    hostDeliveryWasAlreadyObserved,
                becameDrag: false,
                captureContinuityLost: false,
                runtimeDispositionCompleted:
                    postHostRefreshWasAlreadyCompleted
            )
        )
        return snapshot.globalGeneration
    }

    private func registerCapturedPointerGestureTarget(
        _ observation: PointerEventObservation
    ) {
        guard observation.gestureIdentifier > 0 else {
            return
        }
        switch observation.phase {
        case .down:
            guard observation.button == .primary,
                  let processIdentifier =
                    observation.targetProcessIdentifier,
                  processIdentifier > 0 else {
                targetProcessIdentifierByPointerGesture
                    .removeValue(
                        forKey:
                            observation
                                .gestureIdentifier
                    )
                return
            }
            targetProcessIdentifierByPointerGesture[
                observation.gestureIdentifier
            ] = processIdentifier

        case .dragged:
            guard observation.button == .primary else {
                externallyDeliveredDragGestureIdentifiers
                    .remove(
                        observation.gestureIdentifier
                    )
                return
            }
            let processIdentifier =
                observation.targetProcessIdentifier ??
                targetProcessIdentifierByPointerGesture[
                    observation.gestureIdentifier
                ]
            guard let processIdentifier,
                  processIdentifier > 0,
                  processIdentifier != getpid() else {
                externallyDeliveredDragGestureIdentifiers
                    .remove(
                        observation.gestureIdentifier
                    )
                return
            }
            externallyDeliveredDragGestureIdentifiers.insert(
                observation.gestureIdentifier
            )

        case .up, .scroll:
            return
        }
    }

    private func pointerUpEventNumberRequiringHostDelivery(
        _ observation: PointerEventObservation
    ) -> Int64? {
        guard observation.phase == .up,
              observation.button == .primary,
              observation.gestureIdentifier > 0,
              externallyDeliveredDragGestureIdentifiers
                .contains(
                    observation.gestureIdentifier
                ) else {
            return nil
        }
        return observation.mouseEventNumber
    }

    private func finishCapturedPointerGestureTracking(
        _ gestureIdentifier: UInt64
    ) {
        guard gestureIdentifier > 0 else { return }
        targetProcessIdentifierByPointerGesture.removeValue(
            forKey: gestureIdentifier
        )
        externallyDeliveredDragGestureIdentifiers.remove(
            gestureIdentifier
        )
    }

    private func waitForPointerUpHostDelivery(
        mouseEventNumber: Int64,
        gestureIdentifier: UInt64
    ) async -> PointerUpHostDeliveryWaitResult {
        if consumeDeliveredPointerUpEventNumber(
            mouseEventNumber
        ) {
            return .delivered
        }
        return await withCheckedContinuation {
            continuation in
            // MainActor isolation makes the check-and-install atomic with the
            // AppKit global-monitor callback.
            if consumeDeliveredPointerUpEventNumber(
                mouseEventNumber
            ) {
                continuation.resume(
                    returning: .delivered
                )
                return
            }
            pendingPointerUpHostDeliveryWaits[
                mouseEventNumber
            ] = PendingPointerUpHostDeliveryWait(
                gestureIdentifier:
                    gestureIdentifier,
                continuation:
                    continuation
            )
            pointerUpHostDeliveryTimeoutTasks[
                mouseEventNumber
            ] = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(
                        nanoseconds:
                            Self
                                .pointerUpHostDeliveryTimeoutNanoseconds
                    )
                } catch {
                    return
                }
                self?.resolvePointerUpHostDeliveryWait(
                    mouseEventNumber:
                        mouseEventNumber,
                    gestureIdentifier:
                        gestureIdentifier,
                    result: .timedOut
                )
            }
        }
    }

    private func handlePointerUpHostDelivery(
        mouseEventNumber: Int64?
    ) {
        guard let mouseEventNumber else { return }
        pointerDragDeliveryCaptureRegistry
            .hostDeliveredPointerUp(
                mouseEventNumber: mouseEventNumber
            )
        guard let pending =
                pendingPointerUpHostDeliveryWaits[
                    mouseEventNumber
                ] else {
            rememberDeliveredPointerUpEventNumber(
                mouseEventNumber
            )
            return
        }
        resolvePointerUpHostDeliveryWait(
            mouseEventNumber:
                mouseEventNumber,
            gestureIdentifier:
                pending.gestureIdentifier,
            result: .delivered
        )
    }

    private func resolvePointerUpHostDeliveryWait(
        mouseEventNumber: Int64,
        gestureIdentifier: UInt64,
        result: PointerUpHostDeliveryWaitResult
    ) {
        guard let pending =
                pendingPointerUpHostDeliveryWaits[
                    mouseEventNumber
                ],
              pending.gestureIdentifier ==
                gestureIdentifier else {
            return
        }
        pendingPointerUpHostDeliveryWaits.removeValue(
            forKey: mouseEventNumber
        )
        let timeoutTask =
            pointerUpHostDeliveryTimeoutTasks.removeValue(
                forKey: mouseEventNumber
            )
        if result != .timedOut {
            timeoutTask?.cancel()
        }
        pending.continuation.resume(
            returning: result
        )
    }

    private func rememberDeliveredPointerUpEventNumber(
        _ mouseEventNumber: Int64
    ) {
        guard !deliveredPointerUpEventNumbers.contains(
            mouseEventNumber
        ) else {
            return
        }
        deliveredPointerUpEventNumbers.append(
            mouseEventNumber
        )
        if deliveredPointerUpEventNumbers.count >
                Self
                    .deliveredPointerUpEventNumberLimit {
            deliveredPointerUpEventNumbers.removeFirst(
                deliveredPointerUpEventNumbers.count -
                    Self
                        .deliveredPointerUpEventNumberLimit
            )
        }
    }

    private func consumeDeliveredPointerUpEventNumber(
        _ mouseEventNumber: Int64
    ) -> Bool {
        guard let index =
                deliveredPointerUpEventNumbers.firstIndex(
                    of: mouseEventNumber
                ) else {
            return false
        }
        deliveredPointerUpEventNumbers.remove(at: index)
        return true
    }

    private func cancelPointerUpHostDeliveryWaits() {
        let waits = Array(
            pendingPointerUpHostDeliveryWaits.values
        )
        pendingPointerUpHostDeliveryWaits.removeAll(
            keepingCapacity: true
        )
        for task in pointerUpHostDeliveryTimeoutTasks.values {
            task.cancel()
        }
        pointerUpHostDeliveryTimeoutTasks.removeAll(
            keepingCapacity: true
        )
        for wait in waits {
            wait.continuation.resume(
                returning: .cancelled
            )
        }
    }

    private func cancelPointerUpHostDeliveryWait(
        gestureIdentifier: UInt64?
    ) {
        guard let gestureIdentifier,
              gestureIdentifier > 0 else {
            cancelPointerUpHostDeliveryWaits()
            return
        }
        let eventNumbers =
            pendingPointerUpHostDeliveryWaits.compactMap {
                eventNumber,
                pending in
                pending.gestureIdentifier ==
                    gestureIdentifier
                    ? eventNumber
                    : nil
            }
        for eventNumber in eventNumbers {
            guard let pending =
                    pendingPointerUpHostDeliveryWaits
                        .removeValue(
                            forKey: eventNumber
                        ) else {
                continue
            }
            pointerUpHostDeliveryTimeoutTasks
                .removeValue(forKey: eventNumber)?
                .cancel()
            pending.continuation.resume(
                returning: .cancelled
            )
        }
    }

    private func registerCapturedPointerDragDelivery(
        _ observation: PointerEventObservation,
        targetBundleId: String?
    ) -> Int64? {
        guard observation.phase == .dragged,
              observation.button == .primary,
              let mouseEventNumber = observation.mouseEventNumber else {
            return nil
        }
        let hostDeliveryObserved: Bool
        if let index =
                unmatchedHostPointerDragDeliveryEventNumbers
                    .firstIndex(of: mouseEventNumber) {
            unmatchedHostPointerDragDeliveryEventNumbers
                .remove(at: index)
            hostDeliveryObserved = true
        } else {
            hostDeliveryObserved = false
        }
        pendingPointerDragDeliveries[mouseEventNumber] =
            PendingPointerDragDelivery(
                observation: observation,
                targetBundleId: targetBundleId,
                captureRoutingCompleted: false,
                hostDeliveryObserved: hostDeliveryObserved
            )
        trimPendingPointerDragDeliveriesIfNeeded()
        return mouseEventNumber
    }

    private func completeCapturedPointerDragRouting(
        mouseEventNumber: Int64
    ) -> PendingPointerDragDelivery? {
        guard var pending =
                pendingPointerDragDeliveries[
                    mouseEventNumber
                ] else {
            return nil
        }
        pending.captureRoutingCompleted = true
        guard pending.hostDeliveryObserved else {
            pendingPointerDragDeliveries[mouseEventNumber] =
                pending
            return nil
        }
        pendingPointerDragDeliveries.removeValue(
            forKey: mouseEventNumber
        )
        return pending
    }

    private func handlePointerDragHostDelivery(
        mouseEventNumber: Int64?
    ) {
        guard let mouseEventNumber else { return }
        let deliveredObservation:
            PointerEventObservation?
        switch pointerDragDeliveryCaptureRegistry.takeDrag(
                mouseEventNumber: mouseEventNumber
            ) {
        case .captured(let observation):
            deliveredObservation = observation
        case .terminated:
            pendingPointerDragDeliveries.removeValue(
                forKey: mouseEventNumber
            )
            unmatchedHostPointerDragDeliveryEventNumbers
                .removeAll { $0 == mouseEventNumber }
            return
        case .missing:
            deliveredObservation = nil
        }
        if let deliveredObservation {
            runtimeEventHandler.observeHostDeliveredPointerDrag(
                deliveredObservation,
                targetBundleId:
                    pointerTargetBundleResolver(
                        deliveredObservation
                    )
            )
        }
        guard var pending =
                pendingPointerDragDeliveries[
                    mouseEventNumber
                ] else {
            if !unmatchedHostPointerDragDeliveryEventNumbers
                .contains(mouseEventNumber) {
                unmatchedHostPointerDragDeliveryEventNumbers
                    .append(mouseEventNumber)
            }
            if unmatchedHostPointerDragDeliveryEventNumbers.count >
                    Self.pendingPointerDragDeliveryLimit {
                unmatchedHostPointerDragDeliveryEventNumbers
                    .removeFirst(
                        unmatchedHostPointerDragDeliveryEventNumbers
                            .count -
                            Self.pendingPointerDragDeliveryLimit
                    )
            }
            return
        }
        pending.hostDeliveryObserved = true
        guard pending.captureRoutingCompleted else {
            pendingPointerDragDeliveries[mouseEventNumber] =
                pending
            return
        }
        pendingPointerDragDeliveries.removeValue(
            forKey: mouseEventNumber
        )
        if deliveredObservation == nil {
            runtimeEventHandler.observeHostDeliveredPointerDrag(
                pending.observation,
                targetBundleId: pending.targetBundleId
            )
        }
    }

    private func trimPendingPointerDragDeliveriesIfNeeded() {
        guard pendingPointerDragDeliveries.count >
                Self.pendingPointerDragDeliveryLimit else {
            return
        }
        let overflow = pendingPointerDragDeliveries.count -
            Self.pendingPointerDragDeliveryLimit
        let oldestKeys = pendingPointerDragDeliveries
            .sorted {
                $0.value.observation.sequence <
                    $1.value.observation.sequence
            }
            .prefix(overflow)
            .map(\.key)
        for key in oldestKeys {
            pendingPointerDragDeliveries.removeValue(
                forKey: key
            )
        }
    }

    private func markPendingPointerFocusBoundaryAsDragged(
        gestureIdentifier: UInt64
    ) {
        guard gestureIdentifier > 0,
              let index =
                pendingPointerFocusBoundaries.firstIndex(
                    where: {
                        $0.gestureIdentifier ==
                            gestureIdentifier
                    }
                ) else {
            return
        }
        pendingPointerFocusBoundaries[index]
            .becameDrag = true
    }

    private func completeCapturedPointerRouting(
        globalGeneration: UInt64
    ) {
        guard let index = pendingPointerFocusBoundaries.firstIndex(
            where: {
                $0.snapshot.globalGeneration == globalGeneration
            }
        ) else {
            return
        }
        pendingPointerFocusBoundaries[index]
            .captureRoutingCompleted = true
        completePostHostMouseFocusRefreshIfReady(
            at: index
        )
        resolveCompletedPointerFocusBoundaries()
    }

    private func observeHostDeliveredPointerBoundary(
        mouseEventNumber: Int64?
    ) {
        guard let mouseEventNumber else {
            // A callback without the exact AppKit/CGEvent identity cannot prove
            // delivery for any captured boundary.
            #if DEBUG
            recordPointerHostDeliveryCorrelation(
                outcome: "missingExactIdentity",
                mouseEventNumber: nil,
                gestureIdentifier: nil
            )
            #endif
            return
        }
        if let index =
                pendingPointerFocusBoundaries.firstIndex(
                    where: {
                        $0.mouseEventNumber ==
                            mouseEventNumber
                    }
                ) {
            guard !pendingPointerFocusBoundaries[index]
                    .hostDeliveryObserved else {
                #if DEBUG
                recordPointerHostDeliveryCorrelation(
                    outcome: "duplicateDelivery",
                    mouseEventNumber:
                        mouseEventNumber,
                    gestureIdentifier:
                        pendingPointerFocusBoundaries[
                            index
                        ].gestureIdentifier
                )
                #endif
                return
            }
            pendingPointerFocusBoundaries[index]
                .hostDeliveryObserved = true
            if pendingPointerFocusBoundaries[index]
                    .captureContinuityLost {
                #if DEBUG
                recordPointerHostDeliveryCorrelation(
                    outcome:
                        "captureFirstMatchedAfterContinuityLoss",
                    mouseEventNumber:
                        mouseEventNumber,
                    gestureIdentifier:
                        pendingPointerFocusBoundaries[
                            index
                        ].gestureIdentifier
                )
                #endif
                settleCancelledPointerFocusBoundaryAfterHostDelivery(
                    globalGeneration:
                        pendingPointerFocusBoundaries[
                            index
                        ].snapshot.globalGeneration
                )
            } else {
                #if DEBUG
                recordPointerHostDeliveryCorrelation(
                    outcome: "captureFirstMatchedAtHost",
                    mouseEventNumber:
                        mouseEventNumber,
                    gestureIdentifier:
                        pendingPointerFocusBoundaries[
                            index
                        ].gestureIdentifier
                )
                #endif
                completePostHostMouseFocusRefreshIfReady(
                    at: index
                )
            }
        } else if consumeLateCancelledPointerHostDelivery(
            mouseEventNumber: mouseEventNumber
        ) {
            // A prior one-second fail-closed reset allowed input to resume, but
            // this exact pass-through click has now changed host focus. Register
            // a new post-delivery reset before any later routed input can settle.
            _ = applyPostHostMouseFocusChanged()
            #if DEBUG
            recordPointerHostDeliveryCorrelation(
                outcome:
                    "lateContinuityLossDeliveryResetRegistered",
                mouseEventNumber:
                    mouseEventNumber,
                gestureIdentifier: nil
            )
            #endif
        } else {
            // The AppKit global monitor and pointer AsyncStream are independent.
            // Preserve the exact event identity when AppKit wins the race.
            rememberUnmatchedHostPointerDelivery(
                mouseEventNumber:
                    mouseEventNumber
            )
            #if DEBUG
            recordPointerHostDeliveryCorrelation(
                outcome: "awaitingCapturedDown",
                mouseEventNumber:
                    mouseEventNumber,
                gestureIdentifier: nil
            )
            #endif
        }
        resolveCompletedPointerFocusBoundaries()
    }

    private func settleCancelledPointerFocusBoundaryAfterHostDelivery(
        globalGeneration: UInt64
    ) {
        let boundary = pendingPointerFocusBoundaries.first {
            $0.snapshot.globalGeneration == globalGeneration
        }
        let postHostReset =
            applyPostHostMouseFocusChanged(
                gestureIdentifier:
                    boundary?.gestureIdentifier,
                capturedTargetBundleId:
                    boundary?.targetBundleId,
                capturedTargetProcessIdentifier:
                    boundary?.targetProcessIdentifier
            )
        Task { @MainActor [weak self] in
            for resetLease in postHostReset.resetLeases {
                await resetLease.waitForCompletion()
            }
            guard let self,
                  let index =
                    self.pendingPointerFocusBoundaries
                        .firstIndex(
                            where: {
                                $0.snapshot
                                    .globalGeneration ==
                                    globalGeneration &&
                                    $0.captureContinuityLost
                            }
                        ) else {
                return
            }
            self.pendingPointerFocusBoundaries[index]
                .runtimeDispositionCompleted = true
            self.completePointerCaptureRecoveriesIfReady()
        }
    }

    #if DEBUG
    private func recordPointerHostDeliveryCorrelation(
        outcome: String,
        mouseEventNumber: Int64?,
        gestureIdentifier: UInt64?
    ) {
        InputGatewayDiagnostics.record(
            "input.pointerFocus.hostDeliveryCorrelation",
            fields: [
                "outcome": outcome,
                "mouseEventNumber":
                    mouseEventNumber
                        .map(String.init) ?? "nil",
                "gestureIdentifier":
                    gestureIdentifier
                        .map(String.init) ?? "nil",
                "unmatchedExactIdentityCount":
                    String(
                        unmatchedHostPointerDeliveryEventNumbers
                            .count
                ),
            ]
        )
    }
    #endif

    private func consumeUnmatchedHostPointerDelivery(
        mouseEventNumber: Int64
    ) -> Bool {
        guard let index =
                unmatchedHostPointerDeliveryEventNumbers
                    .firstIndex(
                        of: mouseEventNumber
                    ) else {
            return false
        }
        unmatchedHostPointerDeliveryEventNumbers
            .remove(at: index)
        return true
    }

    private func rememberUnmatchedHostPointerDelivery(
        mouseEventNumber: Int64
    ) {
        guard !unmatchedHostPointerDeliveryEventNumbers
                .contains(mouseEventNumber) else {
            return
        }
        unmatchedHostPointerDeliveryEventNumbers
            .append(mouseEventNumber)
        if unmatchedHostPointerDeliveryEventNumbers.count >
                Self
                    .unmatchedHostPointerDeliveryLimit {
            unmatchedHostPointerDeliveryEventNumbers
                .removeFirst(
                    unmatchedHostPointerDeliveryEventNumbers
                        .count -
                        Self
                            .unmatchedHostPointerDeliveryLimit
                )
        }
    }

    private func consumeLateCancelledPointerHostDelivery(
        mouseEventNumber: Int64
    ) -> Bool {
        guard let index =
                lateCancelledPointerHostDeliveryEventNumbers
                    .firstIndex(
                        of: mouseEventNumber
                    ) else {
            return false
        }
        lateCancelledPointerHostDeliveryEventNumbers
            .remove(at: index)
        return true
    }

    private func rememberLateCancelledPointerHostDelivery(
        mouseEventNumber: Int64
    ) {
        guard !lateCancelledPointerHostDeliveryEventNumbers
                .contains(mouseEventNumber) else {
            return
        }
        lateCancelledPointerHostDeliveryEventNumbers
            .append(mouseEventNumber)
        if lateCancelledPointerHostDeliveryEventNumbers.count >
                Self.unmatchedHostPointerDeliveryLimit {
            lateCancelledPointerHostDeliveryEventNumbers
                .removeFirst(
                    lateCancelledPointerHostDeliveryEventNumbers
                        .count -
                        Self
                            .unmatchedHostPointerDeliveryLimit
                )
        }
    }

    private func completePostHostMouseFocusRefreshIfReady(
        at index: Int
    ) {
        guard pendingPointerFocusBoundaries.indices
                .contains(index),
              !pendingPointerFocusBoundaries[index]
                .captureContinuityLost,
              pendingPointerFocusBoundaries[index]
                .captureRoutingCompleted,
              pendingPointerFocusBoundaries[index]
                .hostDeliveryObserved,
              !pendingPointerFocusBoundaries[index]
                .runtimeDispositionCompleted else {
            return
        }
        pendingPointerFocusBoundaries[index]
            .runtimeDispositionCompleted = true
        if !pendingPointerFocusBoundaries[index]
                .becameDrag {
            applyPostHostMouseFocusChanged(
                gestureIdentifier:
                    pendingPointerFocusBoundaries[index]
                        .gestureIdentifier,
                capturedTargetBundleId:
                    pendingPointerFocusBoundaries[index]
                        .targetBundleId,
                capturedTargetProcessIdentifier:
                    pendingPointerFocusBoundaries[index]
                        .targetProcessIdentifier
            )
        } else {
            #if DEBUG
            InputGatewayDiagnostics.record(
                "input.pointerDrag.mouseDownAcquisitionSuppressed",
                fields: [
                    "gestureIdentifier":
                        String(
                            pendingPointerFocusBoundaries[
                                index
                            ].gestureIdentifier
                        ),
                ]
            )
            #endif
        }
    }

    private func resolveCompletedPointerFocusBoundaries() {
        var unresolved: [PendingPointerFocusBoundary] = []
        unresolved.reserveCapacity(
            pendingPointerFocusBoundaries.count
        )
        for boundary in pendingPointerFocusBoundaries {
            guard !boundary.captureContinuityLost,
                  boundary.captureRoutingCompleted,
                  boundary.hostDeliveryObserved,
                  boundary.runtimeDispositionCompleted else {
                unresolved.append(boundary)
                continue
            }
            focusBoundaryRuntimeOrder.resolve(
                boundary.snapshot
            )
        }
        pendingPointerFocusBoundaries = unresolved
    }

    private func observeAppSwitchBoundary() {
        let processIdentifier =
            NSWorkspace.shared.frontmostApplication?
                .processIdentifier
        let resetContext = RuntimeResetContext(
            kind: .focusBoundary(.appSwitch),
            diagnosticReason: "appSwitchObserved"
        )
        pendingAppSwitchFocusBoundaries.append(
            PendingAppSwitchFocusBoundary(
                snapshot:
                    HostFocusBoundaryCaptureFence
                        .recordBoundary(
                            for: processIdentifier
                        ),
                resetLease:
                    runtimeEventHandler
                        .beginActiveReset(
                            context: resetContext
                        )
            )
        )
        tabCaptureGate.clearVisibleAcceptance()
    }

    private func resolvePendingAppSwitchBoundaries() {
        for boundary in pendingAppSwitchFocusBoundaries {
            focusBoundaryRuntimeOrder.resolve(
                boundary.snapshot
            )
        }
        pendingAppSwitchFocusBoundaries.removeAll(
            keepingCapacity: true
        )
    }

    private func resetFocusBoundaryRuntimeTracking() {
        pendingFocusBoundaryReset = nil
        focusBoundaryAllowsNextExplicitRefreshActivation = false
        pendingPointerFocusBoundaries.removeAll(
            keepingCapacity: true
        )
        pendingPointerCaptureRecoveries.removeAll(
            keepingCapacity: true
        )
        unmatchedHostPointerDeliveryEventNumbers
            .removeAll(keepingCapacity: true)
        pendingPointerDragDeliveries.removeAll(
            keepingCapacity: true
        )
        unmatchedHostPointerDragDeliveryEventNumbers
            .removeAll(keepingCapacity: true)
        cancelPointerUpHostDeliveryWaits()
        deliveredPointerUpEventNumbers.removeAll(
            keepingCapacity: true
        )
        targetProcessIdentifierByPointerGesture.removeAll(
            keepingCapacity: true
        )
        externallyDeliveredDragGestureIdentifiers.removeAll(
            keepingCapacity: true
        )
        pointerDragDeliveryCaptureRegistry.clear()
        lateCancelledPointerHostDeliveryEventNumbers
            .removeAll(keepingCapacity: true)
        surfaceInvalidatedPointerDragGestureIdentifier = nil
        pendingAppSwitchFocusBoundaries.removeAll(
            keepingCapacity: true
        )
        focusBoundaryRuntimeOrder.resetBaseline(
            to: HostFocusBoundaryCaptureFence.snapshot(
                for: 0
            )
        )
    }

    private func applyLiveInputState(reason: String) {
        guard let appState else { return }
        let desiredStatus: AppState.Status
        let desiredModeLabel: String
        let desiredPermissionRequirement: AppState.PermissionRequirement?

        if let accessibilitySuspensionReason {
            desiredStatus = .disabled
            switch accessibilitySuspensionReason {
            case .accessNeeded:
                desiredModeLabel = "Text Field & Keyboard Access Needed"
                desiredPermissionRequirement = .accessibility
            case .refreshNeeded:
                desiredModeLabel = "Text Field & Keyboard Access Refresh Needed"
                desiredPermissionRequirement = .textFieldAccessRefresh
            case .postEventAccessNeeded:
                desiredModeLabel = "Text Field & Keyboard Access Refresh Needed"
                desiredPermissionRequirement = .textFieldAccessRefresh
            case .processImageChanged:
                desiredModeLabel = "SpellType Changed on Disk — Reopen Required"
                desiredPermissionRequirement = nil
            case .inputError:
                desiredModeLabel = "Input Error"
                desiredPermissionRequirement = nil
            }
        } else if isPaused {
            desiredStatus = .paused
            desiredModeLabel = AppStateModeLabels.autocompletePaused
            desiredPermissionRequirement = nil
        } else {
            desiredStatus = .ready
            desiredModeLabel = AppStateModeLabels.suggestionsReady
            desiredPermissionRequirement = nil
        }

        guard
            appState.status != desiredStatus
                || appState.modeLabel != desiredModeLabel
                || appState.permissionRequirement != desiredPermissionRequirement
        else {
            return
        }

        if let accessibilitySuspensionReason {
            switch accessibilitySuspensionReason {
            case .accessNeeded:
                appState.setDisabled(
                    reason: "Text Field & Keyboard Access Needed",
                    permissionRequirement: .accessibility
                )
            case .refreshNeeded:
                appState.setDisabled(
                    reason: "Text Field & Keyboard Access Refresh Needed",
                    permissionRequirement: .textFieldAccessRefresh
                )
            case .postEventAccessNeeded:
                appState.setDisabled(
                    reason: "Text Field & Keyboard Access Refresh Needed",
                    permissionRequirement: .textFieldAccessRefresh
                )
            case .processImageChanged:
                appState.setDisabled(
                    reason: "SpellType Changed on Disk — Reopen Required"
                )
            case .inputError:
                appState.setDisabled(reason: "Input Error")
            }
        } else if isPaused {
            appState.setPaused()
        } else {
            appState.setReady()
        }

        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.visibleStateApplied",
            appBundleId: frontmostBundleIdForDiagnostics(),
            fields: [
                "reason": reason,
                "paused": "\(isPaused)",
                "accessibilitySuspended": "\(isAccessibilitySuspended)",
                "accessibilitySuspensionReason": "\(String(describing: accessibilitySuspensionReason))",
                "frontmostSupported": "\(frontmostSupportState.isSupported)",
            ]
        )
        #endif
    }

    /// Entry point for every keystroke from the input monitor stream.
    ///
    /// This gateway owns global input gates and keeps typing-target state current.
    private func processEvent(_ capturedEvent: KeystrokeEvent) async {
        var completedEventTargetBundleId: String?
        var processedSemanticEvent = false
        defer {
            HostTextMutationCaptureFence.recordRuntimeResolution(
                of: capturedEvent
            )
            let shouldRetryDeferredDisplay =
                tabCaptureGate.finishOrderedTextMutation(capturedEvent)
            let completedCapturedTab: Bool
            if case .tab = capturedEvent.type {
                completedCapturedTab = true
            } else {
                completedCapturedTab = false
            }
            if processedSemanticEvent,
               shouldRetryDeferredDisplay || completedCapturedTab {
                runtimeEventHandler.inputResolutionDidComplete(
                    capturedEvent,
                    targetBundleId: completedEventTargetBundleId
                )
            }
        }
        guard tabCaptureGate.shouldProcessSemanticEvent(capturedEvent) else {
            return
        }
        processedSemanticEvent = true
        guard await capturedFocusBoundaryRuntimeWasResolved(
            for: capturedEvent
        ) else {
            return
        }
        runtimeEventHandler.cancelIdleModelPreparationForInteractiveInput()
        let event = runtimeRoutableEvent(for: capturedEvent)
        let eventTargetBundleId = resolvedEventTargetBundleId(for: event)
        completedEventTargetBundleId = eventTargetBundleId

        if frontmostSupportState.isUnsupported {
            guard let eventTargetBundleId,
                  Self.hasDedicatedRuntimeSupportForEventTarget(bundleId: eventTargetBundleId) else {
                return
            }
            updateFrontmostSupportState(
                bundleId: eventTargetBundleId,
                reason: "eventTargetSupportCorrection"
            )
        }

        if let eventTargetBundleId,
           !Self.hasDedicatedRuntimeSupportForEventTarget(bundleId: eventTargetBundleId) {
            updateFrontmostSupportState(
                bundleId: eventTargetBundleId,
                reason: "eventTargetUnsupported",
                resetOnEnteringUnsupported: false
            )
            await resetRuntimeNow(reason: "eventTargetUnsupported")
            return
        }

        typingTargetCoordinator.beginKeystrokeProcessing()
        defer {
            if let deferredAppSwitchObservations =
                typingTargetCoordinator
                    .endKeystrokeProcessingDeferredAppSwitchObservations() {
                // The deferred app-switch refresh snapshots the target's
                // captured/resolved mutation baseline. Resolve this semantic
                // event before constructing that refresh; the outer defer is
                // intentionally idempotent for every other exit path.
                HostTextMutationCaptureFence.recordRuntimeResolution(
                    of: capturedEvent
                )
                if handleAppSwitch(
                    deferredActivationObservations:
                        deferredAppSwitchObservations
                ) {
                    resolvePendingAppSwitchBoundaries()
                }
            }
        }

        #if DEBUG
        let traceId = InputGatewayDiagnostics.nextTraceId(prefix: "key")
        let processSpan = InputGatewayDiagnostics.beginSpan(
            "processEvent",
            traceId: traceId,
            appBundleId: eventTargetBundleId,
            budgetMs: 20,
            fields: InputGatewayDiagnostics.keystroke(event)
        )
        if InputGatewayDiagnostics.isEnabled {
            var receivedFields = InputGatewayDiagnostics.keystroke(event)
            if let eventTargetBundleId {
                receivedFields["targetBundleId"] = eventTargetBundleId
            }
            InputGatewayDiagnostics.record(
                "keystroke.received",
                traceId: traceId,
                appBundleId: eventTargetBundleId,
                fields: receivedFields
            )
        }
        #endif

        if isInputSuspended {
            #if DEBUG
            let dropReason = inputSuspensionReason
            InputGatewayDiagnostics.record(
                "keystroke.dropped",
                traceId: traceId,
                appBundleId: eventTargetBundleId,
                fields: [
                    "reason": dropReason,
                    "eventType": InputGatewayDiagnostics.keystrokeType(event),
                ]
            )
            processSpan.end(status: "dropped", fields: ["reason": dropReason])
            #endif
            return
        }

        let pendingFocusBoundaryResetForEvent =
            pendingFocusBoundaryReset
        pendingFocusBoundaryReset = nil
        runtimeTaskGeneration += 1
        var consumedFocusBoundaryForEvent = false
        let explicitRefreshCanActivateAfterFocusBoundary =
            focusBoundaryAllowsNextExplicitRefreshActivation
        let isCapturedAcceptanceTab: Bool
        if case .tab = event.type {
            isCapturedAcceptanceTab = tabCaptureGate.hasCapturedTab(event) ||
                tabCaptureGate.hasCapturedOrBufferedTab
        } else {
            isCapturedAcceptanceTab = false
        }
        let requiresPostFocusBoundaryAcquisition =
            RuntimeSurfaceProofRefreshTrigger
                .requiresPostFocusBoundaryAcquisition(event) &&
            !isCapturedAcceptanceTab
        if let eventTargetBundleId {
            typingTargetCoordinator.rememberTypingTarget(bundleId: eventTargetBundleId)
        }

        if let pendingFocusBoundaryResetForEvent {
            consumedFocusBoundaryForEvent = true
            let pendingFocusBoundaryResetContext =
                pendingFocusBoundaryResetForEvent.context
            let pendingFocusBoundaryResetReason =
                pendingFocusBoundaryResetContext
                    .diagnosticReason
            let resetContext = RuntimeResetContext(
                kind: pendingFocusBoundaryResetContext.kind,
                diagnosticReason:
                    "focusBoundaryBeforeInput:\(pendingFocusBoundaryResetReason)"
            )
            let resetReason = resetContext.diagnosticReason
            #if DEBUG
            InputGatewayDiagnostics.record(
                "input.focusBoundary.resetBeforeInput",
                traceId: traceId,
                appBundleId: eventTargetBundleId,
                fields: [
                    "eventType": InputGatewayDiagnostics.keystrokeType(event),
                    "pendingReason": pendingFocusBoundaryResetReason,
                ]
            )
            let runtimeSpan = InputGatewayDiagnostics.beginSpan(
                "runtimeDispatch",
                traceId: traceId,
                appBundleId: eventTargetBundleId,
                budgetMs: 35,
                fields: [
                    "handler": "resetActive",
                    "reason": resetReason,
                    "pendingReason": pendingFocusBoundaryResetReason,
                    "eventType": InputGatewayDiagnostics.keystrokeType(event),
                    "targetBundleId": eventTargetBundleId ?? "nil",
                    "targetPid": event.targetProcessIdentifier.map(String.init) ?? "nil",
                ]
            )
            await InputGatewayDiagnostics.withCurrentTrace(traceId) {
                for resetLease in
                    pendingFocusBoundaryResetForEvent
                        .resetLeases {
                    await resetLease
                        .waitForCompletion()
                }
            }
            runtimeSpan.end(
                status: "completed",
                fields: [
                    "handler": "resetActive",
                    "reason": resetReason,
                    "pendingReason": pendingFocusBoundaryResetReason,
                ]
            )
            #else
            for resetLease in
                pendingFocusBoundaryResetForEvent
                    .resetLeases {
                await resetLease.waitForCompletion()
            }
            #endif
        }

        #if DEBUG
        var passedInputGateFields = InputGatewayDiagnostics.keystroke(event)
        passedInputGateFields["bundleId"] = eventTargetBundleId ?? "nil"
        passedInputGateFields["isCapturedAcceptanceTab"] = String(
            isCapturedAcceptanceTab
        )
        InputGatewayDiagnostics.record(
            "keystroke.passedInputGates",
            traceId: traceId,
            appBundleId: eventTargetBundleId,
            fields: passedInputGateFields
        )
        processSpan.end(status: "passedInputGates")
        #endif

        if let refreshReason = RuntimeSurfaceProofRefreshTrigger.reason(for: event) {
            tabCaptureGate.clear()
            focusBoundaryAllowsNextExplicitRefreshActivation = false
            let allowsAdapterActivation = consumedFocusBoundaryForEvent ||
                (
                    refreshReason == .nonTextKeyCommand &&
                        explicitRefreshCanActivateAfterFocusBoundary
                )
            let refresh = runtimeSurfaceProofRefresh(
                reason: refreshReason,
                eventTargetBundleId: eventTargetBundleId,
                eventTargetProcessIdentifier: event.targetProcessIdentifier,
                allowsAdapterActivation: allowsAdapterActivation
            )
            #if DEBUG
            InputGatewayDiagnostics.record(
                "keystroke.surfaceProofRefreshRequested",
                traceId: traceId,
                appBundleId: refresh.targetBundleId,
                fields: [
                    "reason": refresh.reason.rawValue,
                    "eventType": InputGatewayDiagnostics.keystrokeType(event),
                    "targetBundleId": refresh.targetBundleId ?? "nil",
                    "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                    "allowsAdapterActivation": RuntimePipelineDiagnostics.bool(refresh.allowsAdapterActivation),
                ]
            )
            let runtimeSpan = InputGatewayDiagnostics.beginSpan(
                "runtimeDispatch",
                traceId: traceId,
                appBundleId: refresh.targetBundleId,
                budgetMs: 35,
                fields: [
                    "handler": "refreshSurfaceProof",
                    "reason": refresh.reason.rawValue,
                    "eventType": InputGatewayDiagnostics.keystrokeType(event),
                    "targetBundleId": refresh.targetBundleId ?? "nil",
                    "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                    "allowsAdapterActivation": RuntimePipelineDiagnostics.bool(refresh.allowsAdapterActivation),
                ]
            )
            await InputGatewayDiagnostics.withCurrentTrace(traceId) {
                await runtimeEventHandler.refreshSurfaceProof(refresh)
            }
            runtimeSpan.end(
                status: "completed",
                fields: [
                    "handler": "refreshSurfaceProof",
                    "reason": refresh.reason.rawValue,
                ]
            )
            #else
            await runtimeEventHandler.refreshSurfaceProof(refresh)
            #endif
            return
        }

        focusBoundaryAllowsNextExplicitRefreshActivation = false
        if event.invalidatesSuggestionAcceptability,
           !event.requiresRuntimeTextMutationRefresh {
            #if DEBUG
            let runtimeSpan = InputGatewayDiagnostics.beginSpan(
                "runtimeDispatch",
                traceId: traceId,
                appBundleId: eventTargetBundleId,
                budgetMs: 35,
                fields: [
                    "handler": "reset",
                    "reason": "eventInvalidatedSuggestionAcceptability",
                    "eventType": InputGatewayDiagnostics.keystrokeType(event),
                    "surfaceID": "nil",
                    "targetBundleId": eventTargetBundleId ?? "nil",
                    "targetPid": event.targetProcessIdentifier.map(String.init) ?? "nil",
                ]
            )
            #endif
            #if DEBUG
            await InputGatewayDiagnostics.withCurrentTrace(traceId) {
                await resetRuntimeNow(reason: "eventInvalidatedSuggestionAcceptability")
            }
            #else
            await resetRuntimeNow(reason: "eventInvalidatedSuggestionAcceptability")
            #endif
            if requiresPostFocusBoundaryAcquisition {
                scheduleGuardedPretypingSurfaceAcquisition(
                    reason: .nonTextKeyCommand,
                    targetBundleId: eventTargetBundleId,
                    targetProcessIdentifier: event.targetProcessIdentifier,
                    delayNanoseconds:
                        Self.postFocusBoundaryAcquisitionDelayNanoseconds
                )
            }
            #if DEBUG
            runtimeSpan.end(
                status: "completed",
                fields: [
                    "handler": "reset",
                    "reason": "eventInvalidatedSuggestionAcceptability",
                    "surfaceID": "nil",
                ]
            )
            #endif
            return
        }

        let suggestionOpportunity =
            event.requiresRuntimeTextMutationRefresh
                ? event.sourceTimestampUptimeNanoseconds.map {
                    SuggestionOpportunity(
                        physicalInputTimestampUptimeNanoseconds: $0
                    )
                }
                : nil

        #if DEBUG
        let runtimeSpan = InputGatewayDiagnostics.beginSpan(
            "runtimeDispatch",
            traceId: traceId,
            appBundleId: eventTargetBundleId,
            budgetMs: 35,
            fields: [
                "handler": "handle",
                "eventType": InputGatewayDiagnostics.keystrokeType(event),
                "targetBundleId": eventTargetBundleId ?? "nil",
                "targetPid": event.targetProcessIdentifier.map(String.init) ?? "nil",
            ]
        )
        await InputGatewayDiagnostics.withCurrentTrace(traceId) {
            await runtimeEventHandler.handle(
                event,
                suggestionOpportunity: suggestionOpportunity,
                targetBundleId: eventTargetBundleId
            )
        }
        runtimeSpan.end(
            status: "completed",
            fields: [
                "handler": "handle",
                "eventType": InputGatewayDiagnostics.keystrokeType(event),
            ]
        )
        #else
        await runtimeEventHandler.handle(
            event,
            suggestionOpportunity: suggestionOpportunity,
            targetBundleId: eventTargetBundleId
        )
        #endif
        if requiresPostFocusBoundaryAcquisition {
            scheduleGuardedPretypingSurfaceAcquisition(
                reason: .nonTextKeyCommand,
                targetBundleId: eventTargetBundleId,
                targetProcessIdentifier: event.targetProcessIdentifier,
                delayNanoseconds:
                    Self.postFocusBoundaryAcquisitionDelayNanoseconds
            )
        }
    }

    private func capturedFocusBoundaryRuntimeWasResolved(
        for event: KeystrokeEvent
    ) async -> Bool {
        guard let focusBoundarySnapshot =
                event.hostFocusBoundarySnapshot else {
            return true
        }
        let processIdentifier =
            event.targetProcessIdentifier ?? 0
        let deadline =
            DispatchTime.now().uptimeNanoseconds &+
            Self.focusBoundaryResolutionTimeoutNanoseconds
        while !Task.isCancelled {
            if focusBoundaryRuntimeOrder.contains(
                focusBoundarySnapshot
            ) {
                return true
            }
            if DispatchTime.now().uptimeNanoseconds >=
                deadline {
                await failClosedFocusBoundaryResolution(
                    through: focusBoundarySnapshot,
                    processIdentifier: processIdentifier
                )
                return false
            }
            do {
                try await Task.sleep(
                    nanoseconds: 5_000_000
                )
            } catch {
                return false
            }
        }
        return false
    }

    private func failClosedFocusBoundaryResolution(
        through snapshot:
            HostFocusBoundaryCaptureFence.Snapshot,
        processIdentifier: pid_t
    ) async {
        let context = RuntimeResetContext(
            kind: .targetUnavailable,
            diagnosticReason:
                "focusBoundaryRuntimeResolutionTimedOut"
        )
        tabCaptureGate.clear()
        await runtimeEventHandler.beginActiveReset(
            context: context
        ).waitForCompletion()
        focusBoundaryRuntimeOrder.discardThrough(
            snapshot
        )
        let lateCancelledDeliveries =
            pendingPointerFocusBoundaries
                .filter {
                    $0.captureContinuityLost &&
                        !$0.hostDeliveryObserved &&
                        $0.snapshot.globalGeneration <=
                            snapshot.globalGeneration
                }
                .compactMap(\.mouseEventNumber)
        for mouseEventNumber in lateCancelledDeliveries {
            rememberLateCancelledPointerHostDelivery(
                mouseEventNumber:
                    mouseEventNumber
            )
        }
        pendingPointerFocusBoundaries.removeAll {
            $0.snapshot.globalGeneration <=
                snapshot.globalGeneration
        }
        pendingPointerCaptureRecoveries.removeAll {
            $0.focusBoundaryCut.globalGeneration <=
                snapshot.globalGeneration
        }
        pendingAppSwitchFocusBoundaries.removeAll {
            $0.snapshot.globalGeneration <=
                snapshot.globalGeneration
        }
        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.focusBoundary.runtimeResolutionTimedOut",
            fields: [
                "targetPid": String(processIdentifier),
                "globalGeneration":
                    String(snapshot.globalGeneration),
                "processGeneration":
                    String(snapshot.processGeneration),
                "lateCancelledDeliveryCount":
                    String(lateCancelledDeliveries.count),
            ]
        )
        #endif
    }

    // MARK: - App Switch Handling

    /// Called proactively by NSWorkspace observer when any app becomes active.
    /// Refreshes frontmost-app gates and defers updates that race an in-flight keystroke.
    @discardableResult
    func handleAppSwitch(
        deferredActivationObservations:
            [DeferredAppSwitchObservation] = []
    ) -> Bool {
        let switchStart = CFAbsoluteTimeGetCurrent()
        let immediateActivationUptimeNanoseconds =
            DispatchTime.now().uptimeNanoseconds
        let isDeferredFromKeystroke =
            !deferredActivationObservations.isEmpty
        #if DEBUG
        let switchTraceId = InputGatewayDiagnostics.nextTraceId(prefix: "switch")
        let switchSpan = InputGatewayDiagnostics.beginSpan(
            "handleAppSwitch",
            traceId: switchTraceId,
            budgetMs: 25
        )
        #endif
        defer {
            let switchMs = (CFAbsoluteTimeGetCurrent() - switchStart) * 1000
            if switchMs > 5.0 { DiagnosticLog.log("[Input] handleAppSwitch took \(String(format: "%.1f", switchMs))ms") }
            #if DEBUG
            switchSpan.end(
                status: "completed",
                fields: [
                    "bundleId": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil",
                ]
            )
            #endif
        }

        let observedFrontmostApp = NSWorkspace.shared.frontmostApplication
        let observedFrontmostBundleId = Self.normalizedBundleId(
            frontmostBundleIdProvider()
        ) ?? Self.normalizedBundleId(observedFrontmostApp?.bundleIdentifier)
        let matchingDeferredObservation = deferredActivationObservations
            .last {
                $0.bundleId == observedFrontmostBundleId
            }
        let activationUptimeNanoseconds =
            matchingDeferredObservation?.capturedAtUptimeNanoseconds ??
            immediateActivationUptimeNanoseconds
        let activationObservationMatchedFrontmost =
            matchingDeferredObservation != nil

        // This queue is drained only by the matching semantic-keystroke
        // finalizer. A physically captured or buffered Tab is owned by the
        // observation-time reset instead, so it must continue through the
        // immediate app-switch path even when that reset terminalizes it
        // before semantic processing begins.
        if typingTargetCoordinator.isProcessingKeystroke {
            let observationsToPreserve =
                deferredActivationObservations.isEmpty
                    ? [
                        DeferredAppSwitchObservation(
                            bundleId: observedFrontmostBundleId,
                            capturedAtUptimeNanoseconds:
                                immediateActivationUptimeNanoseconds
                        ),
                    ]
                    : deferredActivationObservations
            for observation in observationsToPreserve {
                typingTargetCoordinator.deferAppSwitchUntilKeystrokeCompletes(
                    bundleId: observation.bundleId,
                    capturedAtUptimeNanoseconds:
                        observation.capturedAtUptimeNanoseconds
                )
            }
            #if DEBUG
            InputGatewayDiagnostics.record(
                "appSwitch.deferredDuringKeystroke",
                traceId: switchTraceId,
                fields: [
                    "depth": "\(typingTargetCoordinator.processingDepth)",
                    "capturedOrBufferedTab":
                        "\(tabCaptureGate.hasCapturedOrBufferedTab)",
                ],
                includeResource: true
            )
            #endif
            return false
        }

        let frontmostApp = observedFrontmostApp
        let frontmostBid = observedFrontmostBundleId
        let hasDedicatedRuntimeSupport =
            Self.hasDedicatedRuntimeSupportForEventTarget(
                bundleId: frontmostBid
            )
        let preservesVisibleAcceptance = tabCaptureGate.hasVisibleAcceptance(
            for: frontmostApp?.processIdentifier
        )
        DiagnosticLog.log("[Input] App switch entry: frontmostBid=\(frontmostBid ?? "nil")")

        if isDeferredFromKeystroke,
           let lock = typingTargetCoordinator.activeTypingTargetLock(now: switchStart),
           frontmostBid != lock.bundleId {
            #if DEBUG
            InputGatewayDiagnostics.record(
                "appSwitch.deferredFrontmostMismatchCaptured",
                traceId: switchTraceId,
                appBundleId: frontmostBid,
                fields: [
                    "bundleId": frontmostBid ?? "nil",
                    "frontmostBundleId": frontmostBid ?? "nil",
                    "typingTargetBundleId": lock.bundleId,
                    "isDeferredFromKeystroke": "true",
                    "activationUptimeNanoseconds": String(
                        activationUptimeNanoseconds
                    ),
                    "activationObservationMatchedFrontmost": String(
                        activationObservationMatchedFrontmost
                    ),
                    "hasDedicatedRuntimeSupport": String(
                        hasDedicatedRuntimeSupport
                    ),
                    "resolution": "typingTargetLock",
                ],
                includeResource: true
            )
            #endif
            tabCaptureGate.noteDeferredFrontmostMismatch()
            // The immediate activation callback already revoked the physically
            // visible ghost. Even when this activation is ignored in favor of
            // the typing-target lock, complete that revocation so the gate cannot
            // remain held waiting for a clear that will never be scheduled.
            scheduleRuntimeActiveReset(
                reason: "deferredAppSwitchMismatchAfterVisibleRevocation:\(frontmostBid ?? "nil")",
                context: RuntimeResetContext(
                    kind: .focusBoundary(.appSwitch),
                    diagnosticReason:
                        "deferredAppSwitchMismatchAfterVisibleRevocation:\(frontmostBid ?? "nil")"
                )
            )
            DiagnosticLog.log("[Input] Ignoring app switch to \(frontmostBid ?? "nil") while typing target is \(lock.bundleId)")
            #if DEBUG
            InputGatewayDiagnostics.record(
                "appSwitch.ignoredDuringTypingTarget",
                traceId: switchTraceId,
                appBundleId: lock.bundleId,
                fields: [
                    "frontmostBundleId": frontmostBid ?? "nil",
                    "typingTargetBundleId": lock.bundleId,
                ],
                includeResource: true
            )
            #endif
            return true
        }

        if frontmostBid == nil, preservesVisibleAcceptance {
            DiagnosticLog.log("[Input] Ignoring app switch with missing bundle while visible acceptance is still armed")
            #if DEBUG
            InputGatewayDiagnostics.record(
                "appSwitch.ignoredDuringVisibleAcceptance",
                traceId: switchTraceId,
                fields: [
                    "frontmostBundleId": "nil",
                    "frontmostPid": frontmostApp?.processIdentifier.description ?? "nil",
                ],
                includeResource: true
            )
            #endif
            return true
        }

        #if DEBUG
        InputGatewayDiagnostics.record(
            "appSwitch.detected",
            traceId: switchTraceId,
            appBundleId: frontmostBid,
            fields: [
                "bundleId": frontmostBid ?? "nil",
                "appName": frontmostApp?.localizedName ?? "nil",
                "isDeferredFromKeystroke": String(isDeferredFromKeystroke),
                "activationUptimeNanoseconds": String(
                    activationUptimeNanoseconds
                ),
                "activationObservationMatchedFrontmost": String(
                    activationObservationMatchedFrontmost
                ),
                "hasDedicatedRuntimeSupport": String(
                    hasDedicatedRuntimeSupport
                ),
                "resolution": isDeferredFromKeystroke
                    ? (
                        activationObservationMatchedFrontmost
                            ? "deferredFrontmostMatchedObservation"
                            : "deferredFrontmostObservedAtDrain"
                    )
                    : "immediateFrontmost",
            ],
            includeResource: true
        )
        #endif

        let isSupported = updateFrontmostSupportState(
            bundleId: frontmostBid,
            reason: "appSwitch",
            resetOnEnteringUnsupported: false
        )

        if !isSupported {
            scheduleRuntimeActiveReset(
                reason: "frontmostUnsupported:appSwitch:\(frontmostBid ?? "nil")",
                context: RuntimeResetContext(
                    kind: .focusBoundary(.appSwitch),
                    diagnosticReason:
                        "frontmostUnsupported:appSwitch:\(frontmostBid ?? "nil")"
                )
            )
            DiagnosticLog.log("[Input] App switch to unsupported app → pass-through fast path [\(frontmostBid ?? "unknown")]")
            #if DEBUG
            InputGatewayDiagnostics.record(
                "unsupportedApp.passThroughActivated",
                traceId: switchTraceId,
                appBundleId: frontmostBid,
                fields: [
                    "bundleId": frontmostBid ?? "nil",
                    "reason": "noDedicatedIntegration",
                ]
            )
            #endif
            return true
        }

        guard let pretypingSurfaceProofRefresh = pretypingSurfaceProofRefreshIfAllowed(
            reason: .appSwitch,
            targetBundleId: frontmostBid,
            targetProcessIdentifier: frontmostApp?.processIdentifier
        ) else {
            scheduleRuntimeActiveReset(
                reason: "appSwitchPretypingAcquisitionBlocked:\(frontmostBid ?? "nil")",
                context: RuntimeResetContext(
                    kind: .focusBoundary(.appSwitch),
                    diagnosticReason:
                        "appSwitchPretypingAcquisitionBlocked:\(frontmostBid ?? "nil")"
                )
            )
            return true
        }

        if preservesVisibleAcceptance {
            recordSurfaceProofRefreshSkipped(
                reason: .appSwitch,
                targetBundleId: frontmostBid,
                targetProcessIdentifier: frontmostApp?.processIdentifier,
                skipReason: "visibleAcceptancePreserved"
            )
            return true
        }

        scheduleRuntimeActiveReset(
            reason: "appSwitchPretypingSurfaceAcquisition:\(frontmostBid ?? "nil")",
            context: RuntimeResetContext(
                kind: .focusBoundary(.appSwitch),
                diagnosticReason:
                    "appSwitchPretypingSurfaceAcquisition:\(frontmostBid ?? "nil")"
            ),
            pretypingSurfaceProofRefresh: pretypingSurfaceProofRefresh,
            pretypingAcquisitionDelayNanoseconds:
                runtimeEventHandler
                    .pretypingSurfaceAcquisitionDelayNanoseconds(
                        for: pretypingSurfaceProofRefresh
                    )
        )
        return true
    }

    private func resolvedEventTargetBundleId(for event: KeystrokeEvent) -> String? {
        if let rawBundleId = eventTargetBundleResolver(event)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawBundleId.isEmpty {
            return rawBundleId
        }

        if let capturedTargetProcessIdentifier = tabCaptureGate.capturedTabTargetProcessIdentifier(for: event),
           let app = NSRunningApplication(processIdentifier: capturedTargetProcessIdentifier),
           let bundleId = Self.normalizedBundleId(app.bundleIdentifier) {
            return bundleId
        }

        guard event.targetProcessIdentifier == nil,
              tabCaptureGate.hasCapturedTab(event) else {
            return nil
        }
        return typingTargetCoordinator.activeTypingTargetLock()?.bundleId
            ?? frontmostBundleIdProvider()
    }

    private func runtimeRoutableEvent(for event: KeystrokeEvent) -> KeystrokeEvent {
        guard event.targetProcessIdentifier == nil,
              let processIdentifier = tabCaptureGate.capturedTabTargetProcessIdentifier(for: event) else {
            return event
        }
        return KeystrokeEvent(
            timestamp: event.timestamp,
            sourceTimestampUptimeNanoseconds: event.sourceTimestampUptimeNanoseconds,
            capturedUptimeNanoseconds: event.capturedUptimeNanoseconds,
            targetProcessIdentifier: processIdentifier,
            hostTextMutationGeneration: event.hostTextMutationGeneration,
            hostFocusBoundarySnapshot:
                event.hostFocusBoundarySnapshot,
            keyCode: event.keyCode,
            characters: event.characters,
            modifiers: event.modifiers,
            type: event.type,
            isAutorepeat: event.isAutorepeat
        )
    }

    private func frontmostBundleIdForDiagnostics() -> String? {
        frontmostSupportState.snapshot().bundleId
            ?? frontmostBundleIdProvider()
    }

    private var isInputSuspended: Bool {
        isPaused || isAccessibilitySuspended
    }

    private var isAccessibilitySuspended: Bool {
        accessibilitySuspensionReason != nil
    }

    private var inputSuspensionReason: String {
        switch accessibilitySuspensionReason {
        case .accessNeeded:
            return "accessibilitySuspended"
        case .refreshNeeded:
            return "textFieldAccessRefreshNeeded"
        case .postEventAccessNeeded:
            return "eventPostAccessNeeded"
        case .processImageChanged:
            return "processImageChanged"
        case .inputError:
            return "inputError"
        case nil:
            return "paused"
        }
    }

    func handleAccessibilityRevoked() {
        guard accessibilitySuspensionReason != .accessNeeded,
              accessibilitySuspensionReason != .processImageChanged else {
            return
        }
        DiagnosticLog.log("[Input] Accessibility permission revoked mid-session")
        accessibilitySuspensionReason = .accessNeeded
        inputSuspensionState.update(blocked: true)
        applyLiveInputState(reason: "accessibilityRevoked")
        scheduleRuntimeReset(reason: "accessibilityRevoked")
    }

    func handleAccessibilityRestored() async {
        guard accessibilitySuspensionReason == .accessNeeded ||
                accessibilitySuspensionReason == .refreshNeeded else {
            return
        }
        DiagnosticLog.log("[Input] Accessibility permission re-granted")
        let accessReport = inputEventAccessProbe()
        guard accessReport.isAvailable else {
            if accessReport.failure == .processImageChanged {
                enterProcessImageChangedTerminalState(
                    source: "accessibilityRestoreProbe"
                )
                return
            }
            DiagnosticLog.log(
                "[Input] Accessibility re-granted but input event tap proof failed: \(String(describing: accessReport.failure))"
            )
            accessibilitySuspensionReason =
                accessReport.failure == .eventPostAccessDenied
                    ? .postEventAccessNeeded
                    : .refreshNeeded
            applyLiveInputState(reason: "accessibilityRestoreTapProofFailed")
            scheduleEventPostAccessRecoveryAttempt(
                trigger: "accessibilityRestoreTapProofFailed"
            )
            return
        }

        let lifecycleGeneration = inputLifecycleGeneration
        guard await restartInputMonitorAfterAccessibilityRestore(
            requiredLifecycleGeneration: lifecycleGeneration
        ),
              recoveryLifecycleIsCurrent(lifecycleGeneration),
              accessibilitySuspensionReason != .processImageChanged else {
            return
        }

        accessibilitySuspensionReason = nil
        inputSuspensionState.update(blocked: isPaused)
        applyLiveInputState(reason: "accessibilityRestored")
        scheduleCurrentTargetPretypingAcquisitionAfterRuntimeReset(
            reason: "accessibilityRestored"
        )
    }

    private func processEventPostAccessChange(
        _ change: EventPostAccessChange
    ) {
        switch change {
        case .revoked(let reason):
            if reason == .processImageChanged {
                enterProcessImageChangedTerminalState(
                    source: "authorizationMonitor"
                )
                return
            }
            let suspensionReason: AccessibilitySuspensionReason
            switch reason {
            case .systemAccessDenied:
                suspensionReason = .postEventAccessNeeded
            case .processImageChanged:
                return
            }
            guard accessibilitySuspensionReason != suspensionReason else {
                return
            }
            DiagnosticLog.log(
                "[Input] Event-post access revoked mid-session: \(reason.rawValue)"
            )
            accessibilitySuspensionReason = suspensionReason
            inputSuspensionState.update(blocked: true)
            applyLiveInputState(reason: "eventPostAccessRevoked")
            scheduleRuntimeReset(
                reason: "eventPostAccessRevoked:\(reason.rawValue)"
            )
            scheduleEventPostAccessRecoveryAttempt(
                trigger: "authorizationRevoked"
            )

        case .restorationAvailable:
            guard accessibilitySuspensionReason ==
                    .postEventAccessNeeded else {
                return
            }
            // Do not restart from the input stream's own processing task: the
            // restart cancels and awaits that task. A separate MainActor task
            // keeps teardown bounded and non-self-referential.
            scheduleEventPostAccessRecoveryAttempt(
                trigger: "authorizationRestorationAvailable"
            )
        }
    }

    private func scheduleEventPostAccessRecoveryAttempt(
        trigger: String
    ) {
        guard !isStopping,
              accessibilitySuspensionReason ==
                .postEventAccessNeeded,
              eventPostAccessRecoveryTask == nil else {
            return
        }

        eventPostAccessRecoveryIdentifier &+= 1
        if eventPostAccessRecoveryIdentifier == 0 {
            eventPostAccessRecoveryIdentifier = 1
        }
        let attemptIdentifier = eventPostAccessRecoveryIdentifier
        let lifecycleGeneration = inputLifecycleGeneration
        DiagnosticLog.log(
            "[Input] Scheduling event-post recovery attempt: \(trigger)"
        )
        eventPostAccessRecoveryTask = Task {
            [weak self] in
            guard let self else { return }
            await self.performEventPostAccessRecoveryAttempt(
                lifecycleGeneration: lifecycleGeneration
            )
            if self.eventPostAccessRecoveryIdentifier ==
                    attemptIdentifier {
                self.eventPostAccessRecoveryTask = nil
            }
        }
    }

    private func performEventPostAccessRecoveryAttempt(
        lifecycleGeneration: UInt64
    ) async {
        guard eventPostRecoveryIsCurrent(lifecycleGeneration) else {
            return
        }
        let inputMonitor = inputMonitor
        let postAccessStatus = await Task.detached(
            priority: .utility
        ) {
            inputMonitor.eventPostAccessStatus()
        }.value
        guard eventPostRecoveryIsCurrent(lifecycleGeneration) else {
            return
        }
        switch postAccessStatus {
        case .available:
            break
        case .denied(.systemAccessDenied):
            return
        case .denied(.processImageChanged):
            enterProcessImageChangedTerminalState(
                source: "suspendedRecoveryProbe"
            )
            return
        }

        let accessReport = inputEventAccessProbe()
        guard accessReport.isAvailable else {
            if accessReport.failure == .processImageChanged {
                enterProcessImageChangedTerminalState(
                    source: "suspendedFullProbe"
                )
                return
            }
            DiagnosticLog.log(
                "[Input] Event-post restoration proof failed: \(String(describing: accessReport.failure))"
            )
            return
        }

        guard await restartInputMonitorAfterAccessibilityRestore(
            requiredLifecycleGeneration: lifecycleGeneration
        ),
              eventPostRecoveryIsCurrent(lifecycleGeneration) else {
            return
        }
        accessibilitySuspensionReason = nil
        inputSuspensionState.update(blocked: isPaused)
        applyLiveInputState(reason: "eventPostAccessRestored")
        scheduleCurrentTargetPretypingAcquisitionAfterRuntimeReset(
            reason: "eventPostAccessRestored"
        )
        DiagnosticLog.log("[Input] Event-post access restored")
    }

    private func eventPostRecoveryIsCurrent(
        _ lifecycleGeneration: UInt64
    ) -> Bool {
        !Task<Never, Never>.isCancelled &&
        recoveryLifecycleIsCurrent(lifecycleGeneration) &&
        accessibilitySuspensionReason == .postEventAccessNeeded
    }

    private func recoveryLifecycleIsCurrent(
        _ lifecycleGeneration: UInt64
    ) -> Bool {
        !isStopping &&
        inputLifecycleGeneration == lifecycleGeneration
    }

    private func restartInputMonitorAfterAccessibilityRestore(
        requiredLifecycleGeneration: UInt64
    ) async -> Bool {
        guard recoveryLifecycleIsCurrent(
            requiredLifecycleGeneration
        ),
              accessibilitySuspensionReason != .processImageChanged else {
            return false
        }
        let recoveringEventPostAccess =
            accessibilitySuspensionReason == .postEventAccessNeeded
        DiagnosticLog.log("[Input] Restarting input monitor after Accessibility restore")
        guard await inputMonitor.stop() else {
            DiagnosticLog.log("[Input] Input monitor stop timed out during Accessibility restore")
            accessibilitySuspensionReason = .inputError
            applyLiveInputState(reason: "accessibilityRestoreInputStopTimedOut")
            return false
        }
        guard recoveryLifecycleIsCurrent(
            requiredLifecycleGeneration
        ),
              accessibilitySuspensionReason != .processImageChanged else {
            return false
        }
        await cancelAndAwaitInputProcessingTasks()
        guard recoveryLifecycleIsCurrent(
            requiredLifecycleGeneration
        ),
              accessibilitySuspensionReason != .processImageChanged else {
            return false
        }
        tabCaptureGate
            .terminalizeSemanticInputForPipelineStop()
        tabCaptureGate.clear()
        HostTextMutationCaptureFence.reconcileAfterPipelineStop()
        resetFocusBoundaryRuntimeTracking()

        do {
            try await startInputMonitorPipeline()
            guard recoveryLifecycleIsCurrent(
                requiredLifecycleGeneration
            ),
                  accessibilitySuspensionReason != .processImageChanged else {
                _ = await inputMonitor.stop()
                return false
            }
            DiagnosticLog.log("[Input] Input monitor restarted after Accessibility restore")
            return true
        } catch InputMonitorError.eventTapCreationFailed {
            DiagnosticLog.log("[Input] Input monitor restart failed after Accessibility restore: event tap creation failed")
            accessibilitySuspensionReason =
                recoveringEventPostAccess
                    ? .postEventAccessNeeded
                    : .refreshNeeded
            applyLiveInputState(reason: "accessibilityRestoreInputRestartFailed")
            return false
        } catch InputMonitorError.eventPostAccessDenied {
            DiagnosticLog.log(
                "[Input] Input monitor restart failed: event-post access denied"
            )
            accessibilitySuspensionReason =
                .postEventAccessNeeded
            applyLiveInputState(
                reason: "eventPostAccessRestoreInputRestartFailed"
            )
            return false
        } catch InputMonitorError.processImageChanged {
            enterProcessImageChangedTerminalState(
                source: "inputMonitorRestart"
            )
            return false
        } catch {
            DiagnosticLog.log("[Input] Input monitor restart failed after Accessibility restore: \(error.localizedDescription)")
            accessibilitySuspensionReason = .inputError
            applyLiveInputState(reason: "accessibilityRestoreInputRestartError")
            return false
        }
    }

    func enterProcessImageChangedTerminalState(
        source: String
    ) {
        guard processImageTerminationTask == nil else { return }
        inputLifecycleGeneration &+= 1
        if inputLifecycleGeneration == 0 {
            inputLifecycleGeneration = 1
        }
        eventPostAccessRecoveryIdentifier &+= 1
        eventPostAccessRecoveryTask?.cancel()
        eventPostAccessRecoveryTask = nil
        accessibilitySuspensionReason = .processImageChanged
        inputSuspensionState.update(blocked: true)
        applyLiveInputState(reason: "processImageChanged")
        DiagnosticLog.log(
            "[Input] Process image changed; stopping input before termination: \(source)"
        )

        // `applicationWillTerminate` cannot await its cleanup task. Complete the
        // bounded input stop here, then terminate through AppKit regardless of
        // whether the low-level stop reported a timeout.
        processImageTerminationTask = Task { @MainActor [weak self] in
            if let self {
                await self.stop()
            }
            NSApplication.shared.terminate(nil)
        }
    }

    func handleMouseFocusChanged(
        mouseEventNumber: Int64?
    ) {
        // NSEvent proves host delivery, but its MainActor callback can race the
        // independently consumed capture stream. The coordinator schedules the
        // refresh only after routing the exact captured down.
        observeHostDeliveredPointerBoundary(
            mouseEventNumber:
                mouseEventNumber
        )
    }

    @discardableResult
    private func applyPostHostMouseFocusChanged(
        gestureIdentifier: UInt64? = nil,
        capturedTargetBundleId: String? = nil,
        capturedTargetProcessIdentifier: pid_t? = nil
    )
        -> PendingFocusBoundaryReset
    {
        typingTargetCoordinator.clearTypingTarget()
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let resolvedBundleId = Self.normalizedBundleId(
            capturedTargetBundleId
        ) ?? Self.normalizedBundleId(
            frontmostBundleIdProvider()
        ) ?? Self.normalizedBundleId(
            frontmostApp?.bundleIdentifier
        )
        let resolvedProcessIdentifier =
            capturedTargetProcessIdentifier.flatMap {
                $0 > 0 ? $0 : nil
            } ?? frontmostApp?.processIdentifier
        guard updateFrontmostSupportState(
            bundleId: resolvedBundleId,
            reason: "mouseFocusChanged",
            resetOnEnteringUnsupported: false
        ) else {
            let resetReason =
                "mouseFocusUnsupportedApp:"
                + (resolvedBundleId ?? "nil")
            let pendingReset =
                scheduleRuntimeActiveReset(
                    reason: resetReason,
                    context: RuntimeResetContext(
                        kind: .focusBoundary(
                            .mouseFocusChanged
                        ),
                        diagnosticReason: resetReason
                    )
                )
            recordSurfaceProofRefreshSkipped(
                reason: .mouseFocusChanged,
                targetBundleId: resolvedBundleId,
                targetProcessIdentifier:
                    resolvedProcessIdentifier,
                skipReason: "unsupportedApp"
            )
            return pendingReset
        }

        let pretypingSurfaceProofRefresh = pretypingSurfaceProofRefreshIfAllowed(
            reason: .mouseFocusChanged,
            origin: gestureIdentifier.map {
                .pointerHostDelivery(
                    gestureIdentifier: $0
                )
            } ?? .independent,
            targetBundleId: resolvedBundleId,
            targetProcessIdentifier:
                resolvedProcessIdentifier
        )
        let resetReason =
            "mouseFocusChangedPretypingSurfaceAcquisition:"
            + (resolvedBundleId ?? "nil")
        return scheduleRuntimeActiveReset(
            reason: resetReason,
            context: RuntimeResetContext(
                kind: .focusBoundary(.mouseFocusChanged),
                diagnosticReason: resetReason
            ),
            pretypingSurfaceProofRefresh: pretypingSurfaceProofRefresh
        )
    }

    /// Scroll changes placement/visibility, not the user's writing context.
    /// Re-read only surface proof so AutoComplete can keep its live chunks and
    /// re-fit or hide the ghost at the new viewport position.
    func handleViewportChanged() {
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let frontmostBundleId = frontmostBundleIdProvider()
        guard frontmostSupportState.isSupported,
              !isInputSuspended else {
            recordSurfaceProofRefreshSkipped(
                reason: .viewportChanged,
                targetBundleId: frontmostBundleId,
                targetProcessIdentifier: frontmostApp?.processIdentifier,
                skipReason: "runtimeGateBlocked"
            )
            return
        }
        scheduleRuntimeSurfaceProofRefresh(
            reason: .viewportChanged,
            targetBundleId: frontmostBundleId,
            targetProcessIdentifier: frontmostApp?.processIdentifier
        )
    }

    private func recordSurfaceProofRefreshSkipped(
        reason: RuntimeSurfaceProofRefreshReason,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?,
        skipReason: String
    ) {
        #if DEBUG
        InputGatewayDiagnostics.record(
            "input.surfaceProofRefresh.skipped",
            appBundleId: targetBundleId,
            fields: [
                "reason": reason.rawValue,
                "targetBundleId": targetBundleId ?? "nil",
                "targetPid": targetProcessIdentifier.map(String.init) ?? "nil",
                "skipReason": skipReason,
            ]
        )
        #else
        _ = reason
        _ = targetBundleId
        _ = targetProcessIdentifier
        _ = skipReason
        #endif
    }
}
