import ApplicationServices
import Dispatch
import Foundation

/// Wraps macOS `CGEventTap` setup and relays low-level key events.
final class InputTapBridge: @unchecked Sendable {

    // MARK: - Types

    /// Handler invoked from the CGEvent tap thread.
    typealias EventHandler = @Sendable (KeystrokeEvent) -> Bool
    typealias PointerEventHandler =
        @Sendable (PointerEventObservation) -> Bool
    typealias PointerEventOrderer =
        @Sendable (PointerEventReplay) -> PointerEventReplay
    typealias PointerCaptureCancellationHandler =
        @Sendable (
            PointerCaptureCancellationReason,
            HostFocusBoundaryCaptureFence.Snapshot
        ) -> Void

    /// Cheap synchronous event decision. Must not perform AX work or block.
    typealias EventDispositionProvider = @Sendable (
        KeyboardEventCapture
    ) -> KeystrokeEventDisposition
    typealias PointerEventDispositionProvider = @Sendable (
        PointerEventReplay
    ) -> PointerEventDisposition

    private enum TapRunLoopStartResult {
        case started
        case failed(cleanupSafe: Bool)
    }

    private static let healthCheckInterval: DispatchTimeInterval = .seconds(10)
    private static let startupFailureQuarantine = InputTapStartupFailureQuarantine()

    // MARK: - Properties

    /// The CGEventTap kernel object; nil when not running.
    private var eventTap: CFMachPort?

    /// Run loop source that keeps the event tap active on the tap run loop.
    private var runLoopSource: CFRunLoopSource?

    /// Dedicated run loop for the blocking event tap. Keeping the tap callback
    /// off the main run loop prevents caller work from delaying normal key
    /// delivery to other processes.
    private var tapRunLoop: CFRunLoop?

    /// Thread that owns `tapRunLoop`.
    private var tapThread: Thread?

    /// Signals when the tap thread has exited, so `stop()` can avoid releasing
    /// callback storage while a callback might still be in flight.
    private var tapThreadStopped: DispatchSemaphore?

    /// Protects tap run-loop pointers shared between the owner thread and stop.
    /// The condition also lets shutdown join an already-started health recovery
    /// before the owning InputMonitor closes or replaces its ordered stream.
    private let stateLock = NSCondition()

    /// Protects callbacks that may be updated by the owner actor while the tap
    /// thread is reading them.
    private let callbackLock = NSLock()

    /// Retained Swift wrapper for our C-compatible callbacks.
    /// Kept alive for the entire tap lifetime — the C callback receives it as a raw pointer.
    private var callbackWrapper: CallbackWrapper?

    /// Retained unmanaged reference passed to `CGEventTapCreate`.
    /// Using `passRetained` ensures the wrapper stays alive as long as the CGEvent tap holds
    /// a reference to it — independent of the Swift `callbackWrapper` property lifecycle.
    /// Released in `stop()` after the tap is removed from the run loop.
    private var retainedWrapperRef: Unmanaged<CallbackWrapper>?

    /// Periodic timer that detects when macOS disables the tap and re-enables it.
    private var healthCheckTimer: DispatchSourceTimer?
    /// Guards recovery against intentional stop and coalesces the tap callback
    /// with the periodic health check into one cancellation observation.
    private var tapRecoveryEnabled = false
    private var tapRecoveryInProgress = false
    /// A timed-out stop must be cancellable before its run-loop block performs
    /// any irreversible action. Otherwise the block can kill a bridge whose
    /// caller retained ownership after `stop()` returned false.
    private var nextTapStopRequestIdentifier: UInt64 = 1
    private var committedTapStopRequestIdentifier: UInt64?
    private var appliedTapStopRequestIdentifier: UInt64?

    /// Handler called for each captured keystroke event.
    var onEvent: EventHandler? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return eventHandler
        }
        set {
            callbackLock.lock()
            eventHandler = newValue
            callbackLock.unlock()
        }
    }

    /// Content-free pointer observation. The handler may enqueue work only;
    /// host reads are forbidden on the event-tap callback.
    var onPointerEvent: PointerEventHandler? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return pointerEventHandler
        }
        set {
            callbackLock.lock()
            pointerEventHandler = newValue
            callbackLock.unlock()
        }
    }

    /// Freezes pointer order and gesture identity before the raw event reaches
    /// the disposition provider, which may retain it for deferred replay.
    var pointerEventOrderer: PointerEventOrderer? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return storedPointerEventOrderer
        }
        set {
            callbackLock.lock()
            storedPointerEventOrderer = newValue
            callbackLock.unlock()
        }
    }

    /// Publishes a typed pointer-lifecycle cancellation while callbacks from a
    /// newly re-enabled event tap remain blocked at the recovery admission cut.
    var onPointerCaptureCancellation:
        PointerCaptureCancellationHandler?
    {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return pointerCaptureCancellationHandler
        }
        set {
            callbackLock.lock()
            pointerCaptureCancellationHandler = newValue
            callbackLock.unlock()
        }
    }

    /// Cheap pass-through/consume decision. Must not perform AX work.
    var eventDispositionProvider: EventDispositionProvider? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return dispositionProvider
        }
        set {
            callbackLock.lock()
            dispositionProvider = newValue
            callbackLock.unlock()
        }
    }

    /// Pre-delivery pointer decision used for immediate validity invalidation
    /// and ordered consumption behind an earlier physical input transaction.
    var pointerEventDispositionProvider: PointerEventDispositionProvider? {
        get {
            callbackLock.lock()
            defer { callbackLock.unlock() }
            return pointerDispositionProvider
        }
        set {
            callbackLock.lock()
            pointerDispositionProvider = newValue
            callbackLock.unlock()
        }
    }

    private var eventHandler: EventHandler?
    private var pointerEventHandler: PointerEventHandler?
    private var storedPointerEventOrderer:
        PointerEventOrderer?
    private var pointerCaptureCancellationHandler:
        PointerCaptureCancellationHandler?
    private var dispositionProvider: EventDispositionProvider?
    private var pointerDispositionProvider: PointerEventDispositionProvider?

    /// Survives event-tap recreation when supplied by `InputMonitor`, so the
    /// closing phase of a key held across a stop/start cycle keeps the exact
    /// gesture identity and fate chosen for its opening phase.
    private let keyboardGestureTracker: KeyboardGestureTracker

    /// Shared fail-open authorization checked before any callback can ask
    /// Runtime to retain physical input.
    private let eventPostAuthorization: EventPostAuthorizationState


    // MARK: - Initialization

    init(
        keyboardGestureTracker: KeyboardGestureTracker = KeyboardGestureTracker(),
        eventPostAuthorization:
            EventPostAuthorizationState = EventPostAuthorizationState()
    ) {
        self.keyboardGestureTracker = keyboardGestureTracker
        self.eventPostAuthorization = eventPostAuthorization
    }

    deinit {
        // Safety cleanup in case stop() was never called.
        stop()
    }

    // MARK: - Public API

    /// Starts the event tap and begins capturing keystrokes.
    ///
    /// - Throws: `InputMonitorError.alreadyRunning` if a tap is already active.
    /// - Throws: `InputMonitorError.eventTapCreationFailed` if permissions are missing or the system fails.
    func start() throws {
        stateLock.lock()
        let isRunning = eventTap != nil
        stateLock.unlock()
        guard !isRunning else {
            throw InputMonitorError.alreadyRunning
        }

        // TCC preflight is synchronous but too expensive for the event-tap
        // callback. Prove it once here, then let the callback use the cached
        // result plus warm process-image identity checks.
        switch eventPostAuthorization.beginCaptureSession() {
        case .available:
            break
        case .denied(.systemAccessDenied):
            throw InputMonitorError.eventPostAccessDenied
        case .denied(.processImageChanged):
            throw InputMonitorError.processImageChanged
        }

        // 1. Create the callback wrapper (C-callbacks require a stable pointer; weak self prevents retain cycle).
        let wrapper = CallbackWrapper(
            keyboardGestureTracker: keyboardGestureTracker,
            eventPostAuthorization: eventPostAuthorization,
            onEvent: { [weak self] event in
                self?.emit(event) ?? false
            },
            eventDispositionProvider: { [weak self] event in
                self?.disposition(for: event) ?? .passThroughAndEmit
            },
            pointerEventDispositionProvider: { [weak self] replay in
                self?.pointerDisposition(for: replay) ?? .passThrough
            },
            pointerEventOrderer: { [weak self] replay in
                self?.orderPointerEvent(replay) ?? replay
            },
            onPointerEvent: { [weak self] observation in
                self?.emitPointerEvent(observation) ?? false
            },
            onTapDisabled: { [weak self] reason in
                // Re-enable the tap using the stored CFMachPort — the C callback proxy
                // is not a CFMachPort and cannot be passed to tapEnable(tap:enable:).
                self?.reenableTapIfNeeded(reason: reason)
            }
        )
        stateLock.lock()
        callbackWrapper = wrapper
        stateLock.unlock()

        // 2. Create the event tap hook.
        guard let tap = createEventTap(with: wrapper) else {
            cleanupTapResources()
            throw InputMonitorError.eventTapCreationFailed
        }

        // 3. Register the tap with its own run loop so caller/main-thread work
        // cannot delay pass-through key delivery.
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            cleanupTapResources()
            throw InputMonitorError.eventTapCreationFailed
        }
        stateLock.lock()
        eventTap = tap
        runLoopSource = source
        // Recovery must already be armed when the tap is first enabled on its
        // run loop. Otherwise an immediate disable notification can fall into
        // the startup gap before `startTapRunLoop` returns.
        tapRecoveryEnabled = true
        tapRecoveryInProgress = false
        stateLock.unlock()

        switch startTapRunLoop(tap: tap, source: source) {
        case .started:
            break

        case .failed(cleanupSafe: true):
            cleanupTapResources()
            throw InputMonitorError.eventTapCreationFailed

        case .failed(cleanupSafe: false):
            let callbacksQuiesced =
                quarantineUnsafeStartupFailure()
            throw callbacksQuiesced
                ? InputMonitorError.eventTapCreationFailed
                : InputMonitorError
                    .eventTapStartupQuarantineNotQuiesced
        }

        startHealthCheckTimer()
    }

    private func emit(_ event: KeystrokeEvent) -> Bool {
        let handler: EventHandler?
        callbackLock.lock()
        handler = eventHandler
        callbackLock.unlock()
        return handler?(event) ?? false
    }

    private func emitPointerEvent(
        _ event: PointerEventObservation
    ) -> Bool {
        let handler: PointerEventHandler?
        callbackLock.lock()
        handler = pointerEventHandler
        callbackLock.unlock()
        return handler?(event) ?? false
    }

    private func orderPointerEvent(
        _ replay: PointerEventReplay
    ) -> PointerEventReplay {
        let orderer: PointerEventOrderer?
        callbackLock.lock()
        orderer = storedPointerEventOrderer
        callbackLock.unlock()
        return orderer?(replay) ?? replay
    }

    private func emitPointerCaptureCancellation(
        _ reason: PointerCaptureCancellationReason,
        focusBoundaryCut:
            HostFocusBoundaryCaptureFence.Snapshot
    ) {
        let handler: PointerCaptureCancellationHandler?
        callbackLock.lock()
        handler = pointerCaptureCancellationHandler
        callbackLock.unlock()
        handler?(reason, focusBoundaryCut)
    }

    private func disposition(
        for capture: KeyboardEventCapture
    ) -> KeystrokeEventDisposition {
        let provider: EventDispositionProvider?
        callbackLock.lock()
        provider = dispositionProvider
        callbackLock.unlock()
        return provider?(capture) ?? .passThroughAndEmit
    }

    private func pointerDisposition(
        for replay: PointerEventReplay
    ) -> PointerEventDisposition {
        let provider: PointerEventDispositionProvider?
        callbackLock.lock()
        provider = pointerDispositionProvider
        callbackLock.unlock()
        return provider?(replay) ?? .passThrough
    }

    // MARK: - Private Helpers

    /// Configures the low-level `CGEventTap` with our Swift-to-C bridge.
    private func createEventTap(with wrapper: CallbackWrapper) -> CFMachPort? {
        let eventMask = [
            CGEventType.keyDown,
            .keyUp,
            .flagsChanged,
            .leftMouseDown,
            .rightMouseDown,
            .otherMouseDown,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged,
            .leftMouseUp,
            .rightMouseUp,
            .otherMouseUp,
            .scrollWheel,
        ].reduce(CGEventMask(0)) { mask, eventType in
            mask | (CGEventMask(1) << eventType.rawValue)
        }

        // Use passRetained so the CGEvent tap holds its own strong reference to the wrapper.
        // passUnretained would create a use-after-free risk if stop() nils callbackWrapper
        // while a callback is in-flight. The retained reference is released in stop().
        let retained = Unmanaged.passRetained(wrapper)
        stateLock.lock()
        retainedWrapperRef = retained
        stateLock.unlock()
        let userInfo = retained.toOpaque()

        return CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: InputTapBridge.tapCallback,
            userInfo: userInfo
        )
    }

    private func startTapRunLoop(tap: CFMachPort, source: CFRunLoopSource) -> TapRunLoopStartResult {
        let started = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        let resources = TapRunLoopResources(tap: tap, source: source)
        stateLock.lock()
        tapThreadStopped = stopped
        stateLock.unlock()

        let thread = Thread { [weak self, resources] in
            autoreleasepool {
                Thread.current.name = "SpellType.EventTap"
                let runLoop = CFRunLoopGetCurrent()
                self?.stateLock.lock()
                self?.tapRunLoop = runLoop
                self?.stateLock.unlock()

                guard !resources.isStartupCancelled else {
                    self?.stateLock.lock()
                    if self?.tapRunLoop === runLoop {
                        self?.tapRunLoop = nil
                    }
                    self?.stateLock.unlock()
                    started.signal()
                    stopped.signal()
                    return
                }

                CFRunLoopAddSource(runLoop, resources.source, .commonModes)
                CGEvent.tapEnable(tap: resources.tap, enable: true)
                started.signal()

                CFRunLoopRun()

                CGEvent.tapEnable(tap: resources.tap, enable: false)
                self?.stateLock.lock()
                if self?.tapRunLoop === runLoop {
                    self?.tapRunLoop = nil
                }
                self?.stateLock.unlock()
                stopped.signal()
            }
        }
        thread.name = "SpellType.EventTap"
        stateLock.lock()
        tapThread = thread
        stateLock.unlock()
        thread.start()

        guard started.wait(timeout: .now() + .seconds(1)) == .success else {
            resources.cancelStartup()
            let cleanupSafe = stopTapRunLoopAfterStartupFailure(tap: tap, source: source, stopped: stopped)
            return .failed(cleanupSafe: cleanupSafe)
        }
        return resources.isStartupCancelled ? .failed(cleanupSafe: true) : .started
    }

    private func stopTapRunLoopAfterStartupFailure(
        tap: CFMachPort,
        source: CFRunLoopSource,
        stopped: DispatchSemaphore
    ) -> Bool {
        stateLock.lock()
        let runLoop = tapRunLoop
        stateLock.unlock()

        if let runLoop {
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
                CGEvent.tapEnable(tap: tap, enable: false)
                CFRunLoopRemoveSource(runLoop, source, .commonModes)
                CFRunLoopStop(runLoop)
            }
            CFRunLoopWakeUp(runLoop)
            return stopped.wait(timeout: .now() + .seconds(1)) == .success
        } else {
            CGEvent.tapEnable(tap: tap, enable: false)
            return true
        }
    }

    private func startHealthCheckTimer() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + Self.healthCheckInterval, repeating: Self.healthCheckInterval)
        timer.setEventHandler { [weak self] in
            self?.reenableTapIfNeeded(
                reason: .eventTapHealthCheckRecovery
            )
        }
        timer.resume()
        healthCheckTimer = timer
    }

    /// The static relay function triggered by the macOS kernel.
    ///
    /// This is the "bridge" point. Because it's static, it has no 'self'.
    /// It receives a raw pointer (`refcon`), which we turn back into our Swift `CallbackWrapper`.
    private static let tapCallback: CGEventTapCallBack = { _, eventType, cgEvent, refcon in
        // macOS disables the tap when the callback is too slow (~60s).
        // Signal the wrapper to re-enable — the proxy is not a CFMachPort, so we can't
        // call tapEnable directly here; the wrapper routes it back to reenableTapIfNeeded().
        if eventType == .tapDisabledByTimeout || eventType == .tapDisabledByUserInput {
            if let refcon = refcon {
                let wrapper = Unmanaged<CallbackWrapper>.fromOpaque(refcon).takeUnretainedValue()
                let reason: PointerCaptureCancellationReason =
                    eventType == .tapDisabledByTimeout
                        ? .eventTapDisabledByTimeout
                        : .eventTapDisabledByUserInput
                wrapper.onTapDisabled?(reason)
            }
            return nil  // No event to pass through for disable notifications
        }

        guard let refcon = refcon else {
            return Unmanaged.passUnretained(cgEvent)
        }

        // "Unbox" the Swift object from the raw memory address.
        let wrapper = Unmanaged<CallbackWrapper>.fromOpaque(refcon).takeUnretainedValue()

        // Skip events tagged as generated by SpellType so OS-level input
        // monitoring only emits user keystrokes.
        if cgEvent.getIntegerValueField(.eventSourceUserData) == SpellTypeEventUserData.generatedBySpellType {
            return Unmanaged.passUnretained(cgEvent)
        }
        guard let captureLease = wrapper.beginCaptureCallback() else {
            return Unmanaged.passUnretained(cgEvent)
        }
        defer { wrapper.endCaptureCallback() }

        if InputTapBridge.isPointerGestureEvent(eventType) {
            guard captureLease.isPointerCaptureEnabled else {
                return Unmanaged.passUnretained(cgEvent)
            }
            let invalidatesVisibleSuggestion: Bool
            switch eventType {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown,
                 .scrollWheel:
                invalidatesVisibleSuggestion = true
            default:
                invalidatesVisibleSuggestion = false
            }
            let rawTargetProcessIdentifier = cgEvent.getIntegerValueField(
                .eventTargetUnixProcessID
            )
            let targetProcessIdentifier = rawTargetProcessIdentifier > 0
                ? pid_t(rawTargetProcessIdentifier)
                : nil
            let focusBoundarySnapshot:
                HostFocusBoundaryCaptureFence.Snapshot?
            switch eventType {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                focusBoundarySnapshot =
                    HostFocusBoundaryCaptureFence.recordBoundary(
                    for: targetProcessIdentifier
                )
            default:
                focusBoundarySnapshot = nil
                break
            }
            let physicalInputCaptureSnapshot =
                invalidatesVisibleSuggestion
                    ? HostPhysicalInputCaptureFence
                        .recordPointerBoundary(
                            for: targetProcessIdentifier
                        )
                    : nil
            guard let replay = PointerEventReplay(
                cgEvent,
                focusBoundarySnapshot: focusBoundarySnapshot,
                physicalInputCaptureSnapshot:
                    physicalInputCaptureSnapshot
            ) else {
                if let observation =
                        PointerEventObservation(
                            capturing: cgEvent,
                            focusBoundarySnapshot:
                                focusBoundarySnapshot,
                            physicalInputCaptureSnapshot:
                                physicalInputCaptureSnapshot
                        ) {
                    if invalidatesVisibleSuggestion {
                        HostPhysicalInputCaptureFence
                            .recordDispositionResolved(
                                for: targetProcessIdentifier
                            )
                    }
                    _ = wrapper.deliverPointerEvent(
                        observation,
                        under: captureLease
                    )
                } else {
                    if invalidatesVisibleSuggestion {
                        HostPhysicalInputCaptureFence
                            .recordDispositionResolved(
                                for: targetProcessIdentifier
                            )
                    }
                }
                return Unmanaged.passUnretained(cgEvent)
            }
            guard let pointerResolution =
                    wrapper.resolvePointerEvent(
                        replay,
                        under: captureLease
                    ) else {
                if invalidatesVisibleSuggestion {
                    HostPhysicalInputCaptureFence
                        .recordDispositionResolved(
                            for: targetProcessIdentifier
                        )
                }
                return Unmanaged.passUnretained(cgEvent)
            }
            let pointerDisposition: PointerEventDisposition
            switch pointerResolution {
            case .postAccessDenied:
                // Runtime never sees a consume decision after authorization
                // loss. Publish the ordinary pass-through observation only.
                _ = wrapper.deliverPointerEvent(
                    replay.observation,
                    under: captureLease
                )
                if invalidatesVisibleSuggestion {
                    HostPhysicalInputCaptureFence
                        .recordDispositionResolved(
                            for: targetProcessIdentifier
                        )
                }
                return Unmanaged.passUnretained(cgEvent)
            case .resolved(let disposition):
                pointerDisposition = disposition
            }
            if invalidatesVisibleSuggestion {
                HostPhysicalInputCaptureFence
                    .recordDispositionResolved(
                        for: targetProcessIdentifier
                    )
            }
            switch pointerDisposition {
            case .passThrough:
                return Unmanaged.passUnretained(cgEvent)
            case .consume:
                return nil
            }
        }

        if let phase = InputTapBridge.keyboardEventPhase(
            eventType,
            event: cgEvent
        ) {
            // A quarantined tap may overlap its replacement. Once disabled it
            // must become a pure pass-through before recording either physical
            // input or host-mutation generations.
            guard captureLease.isKeyboardCaptureEnabled else {
                return Unmanaged.passUnretained(cgEvent)
            }
            let rawTargetProcessIdentifier = cgEvent.getIntegerValueField(
                .eventTargetUnixProcessID
            )
            let targetProcessIdentifier = rawTargetProcessIdentifier > 0
                ? pid_t(rawTargetProcessIdentifier)
                : nil
            if phase.isKeyDown {
                HostPhysicalInputCaptureFence.recordKeyDown(
                    for: targetProcessIdentifier
                )
            }
            defer {
                if phase.isKeyDown {
                    HostPhysicalInputCaptureFence.recordDispositionResolved(
                        for: targetProcessIdentifier
                    )
                }
            }
            // Keep this conversion CoreGraphics-only. The tap runs off-main,
            // and AppKit keyboard decoding can assert inside HIToolbox here.
            let keyCode = UInt16(
                truncatingIfNeeded: cgEvent.getIntegerValueField(
                    .keyboardEventKeycode
                )
            )
            let semanticKeyDown = phase.isKeyDown
                ? KeystrokeEvent(from: cgEvent)
                : nil
            let requiresHIDReplay = semanticKeyDown.map(
                InputTapBridge.requiresHIDReplay
            ) ?? InputTapBridge.requiresHIDReplay(
                keyCode: keyCode,
                flags: cgEvent.flags,
                phase: phase
            )
            guard wrapper.authorizeKeyboardGestureTracking() else {
                if let semanticKeyDown {
                    let wasDelivered = wrapper.deliverKeyboardEvent(
                        semanticKeyDown,
                        under: captureLease
                    )
                    InputTapBridge.recordHostDeliveryAfterCallback(
                        semanticKeyDown,
                        resolvesWithoutRuntime: !wasDelivered
                    )
                }
                return Unmanaged.passUnretained(cgEvent)
            }
            guard let gesture = wrapper.trackKeyboardGesture(
                keyCode: keyCode,
                phase: phase,
                requiresHIDReplay: requiresHIDReplay,
                modifierIsActive: phase == .flagsChanged
                    ? InputTapBridge.modifierKeyIsActive(
                        keyCode: keyCode,
                        flags: cgEvent.flags
                    )
                    : nil,
                under: captureLease
            ) else {
                if let semanticKeyDown {
                    InputTapBridge.recordHostDeliveryAfterCallback(
                        semanticKeyDown,
                        resolvesWithoutRuntime: true
                    )
                }
                return Unmanaged.passUnretained(cgEvent)
            }
            guard let replay = KeyboardEventReplay(
                cgEvent,
                gestureID: gesture.id,
                phase: phase,
                closesGesture: gesture.closesGesture,
                requiresHIDReplay: gesture.requiresHIDReplay
            ) else {
                // Never consume an event that cannot be retained exactly.
                if let semanticKeyDown {
                    let wasDelivered =
                        wrapper.deliverKeyboardEvent(
                            semanticKeyDown,
                            under: captureLease
                        )
                    InputTapBridge.recordHostDeliveryAfterCallback(
                        semanticKeyDown,
                        resolvesWithoutRuntime: !wasDelivered
                    )
                }
                return Unmanaged.passUnretained(cgEvent)
            }
            let capture = KeyboardEventCapture(
                replay: replay,
                semanticKeyDown: semanticKeyDown
            )
            guard let captureResolution =
                    wrapper.resolveKeyboardEvent(
                        for: capture,
                        under: captureLease
                    ) else {
                if let semanticKeyDown {
                    InputTapBridge.recordHostDeliveryAfterCallback(
                        semanticKeyDown,
                        resolvesWithoutRuntime: true
                    )
                }
                return Unmanaged.passUnretained(cgEvent)
            }
            let eventResolution: KeyboardCaptureCallbackResolution
            switch captureResolution {
            case .postAccessDenied:
                wrapper.resetKeyboardGesturesAfterPostAccessDenial()
                if let semanticKeyDown {
                    let wasDelivered =
                        wrapper.deliverKeyboardEvent(
                            semanticKeyDown,
                            under: captureLease
                        )
                    InputTapBridge.recordHostDeliveryAfterCallback(
                        semanticKeyDown,
                        resolvesWithoutRuntime: !wasDelivered
                    )
                }
                return Unmanaged.passUnretained(cgEvent)
            case .resolved(let resolution):
                eventResolution = resolution
            }
            let eventDisposition =
                eventResolution.disposition
            switch eventDisposition {
            case .passThroughAndEmit:
                if let semanticKeyDown {
                    InputTapBridge.recordHostDeliveryAfterCallback(
                        semanticKeyDown,
                        resolvesWithoutRuntime:
                            !eventResolution
                                .wasSemanticKeyDownDelivered
                    )
                }
                return Unmanaged.passUnretained(cgEvent)

            case .passThroughWithoutEmit:
                if let semanticKeyDown {
                    InputTapBridge.recordHostDeliveryAfterCallback(
                        semanticKeyDown,
                        resolvesWithoutRuntime: true
                    )
                }
                return Unmanaged.passUnretained(cgEvent)

            case .consumeAndEmit:
                // The disposition provider retained the exact raw event. If
                // semantic delivery shuts down after admission, shutdown
                // terminalization replays that retained event once. Passing
                // through the original here would deliver it twice.
                return nil

            case .consumeWithoutEmit:
                return nil
            }
        }

        // Pass the event through so the user can still type in other apps.
        return Unmanaged.passUnretained(cgEvent)
    }

    private static func recordHostDeliveryAfterCallback(
        _ event: KeystrokeEvent,
        resolvesWithoutRuntime: Bool
    ) {
        guard event.hostTextMutationGeneration != nil,
              event.targetProcessIdentifier != nil else {
            return
        }
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopPerformBlock(
            runLoop,
            CFRunLoopMode.commonModes.rawValue
        ) {
            HostTextMutationCaptureFence.recordHostDeliveryDispatched(
                generation: event.hostTextMutationGeneration,
                for: event.targetProcessIdentifier
            )
            if resolvesWithoutRuntime {
                HostTextMutationCaptureFence.recordRuntimeResolution(
                    of: event
                )
            }
        }
        CFRunLoopWakeUp(runLoop)
    }

    private static func keyboardEventPhase(
        _ eventType: CGEventType,
        event: CGEvent
    ) -> KeyboardEventPhase? {
        switch eventType {
        case .keyDown:
            return .keyDown(
                isAutorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            )
        case .keyUp:
            return .keyUp
        case .flagsChanged:
            return .flagsChanged
        default:
            return nil
        }
    }

    /// Device-specific flag bits from IOKit/hidsystem/IOLLEvent.h distinguish
    /// left/right modifier release even while its sibling remains held. Caps
    /// Lock is latched rather than held, so its transitions remain one-shot.
    private static func modifierKeyIsActive(
        keyCode: UInt16,
        flags: CGEventFlags
    ) -> Bool? {
        let deviceMask: UInt64
        switch keyCode {
        case 59: deviceMask = 0x00000001 // left Control
        case 56: deviceMask = 0x00000002 // left Shift
        case 60: deviceMask = 0x00000004 // right Shift
        case 55: deviceMask = 0x00000008 // left Command
        case 54: deviceMask = 0x00000010 // right Command
        case 58: deviceMask = 0x00000020 // left Option
        case 61: deviceMask = 0x00000040 // right Option
        case 62: deviceMask = 0x00002000 // right Control
        case 63:
            return flags.contains(.maskSecondaryFn)
        case 57:
            return nil
        default:
            return nil
        }
        return flags.rawValue & deviceMask != 0
    }

    private static func requiresHIDReplay(_ event: KeystrokeEvent) -> Bool {
        let modifiers = event.modifiers
        switch event.type {
        case .tab:
            return modifiers.contains(.command)
        case .navigation:
            return modifiers.contains(.control) &&
                (123...126).contains(Int(event.keyCode))
        case .escape:
            return modifiers.contains([.command, .option])
        case .systemKey:
            // Standard F-keys are ordinary host-application commands. Media
            // and other consumer controls arrive as system-defined events,
            // which this keyboard tap does not subscribe to.
            return false
        case .character:
            if event.keyCode == 49,
               modifiers.contains(.command) {
                return true
            }
            if [20, 21, 23].contains(event.keyCode),
               modifiers.contains([.command, .shift]) {
                return true
            }
            return event.keyCode == 12 &&
                modifiers.contains([.control, .command])
        case .backspace, .enter, .modifier:
            return false
        }
    }

    /// Fallback for a closing phase whose opening was not observed. Normal
    /// repeats/key-up use the opening route retained by KeyboardGestureTracker.
    private static func requiresHIDReplay(
        keyCode: UInt16,
        flags: CGEventFlags,
        phase: KeyboardEventPhase
    ) -> Bool {
        if case .flagsChanged = phase { return true }
        if keyCode == 48, flags.contains(.maskCommand) { return true }
        if (123...126).contains(Int(keyCode)),
           flags.contains(.maskControl) {
            return true
        }
        if keyCode == 53,
           flags.contains([.maskCommand, .maskAlternate]) {
            return true
        }
        if keyCode == 49, flags.contains(.maskCommand) { return true }
        if [20, 21, 23].contains(keyCode),
           flags.contains([.maskCommand, .maskShift]) {
            return true
        }
        if keyCode == 12,
           flags.contains([.maskControl, .maskCommand]) {
            return true
        }
        return false
    }

    private static func isPointerGestureEvent(_ eventType: CGEventType) -> Bool {
        switch eventType {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .leftMouseUp, .rightMouseUp, .otherMouseUp,
             .scrollWheel:
            return true
        default:
            return false
        }
    }

    /// Re-enables a tap that macOS disabled while callback admission remains
    /// fenced, then terminalizes the active pointer capture under unified input
    /// ordering before releasing new callbacks. The callback notification and
    /// periodic health check may race; only the first observer publishes.
    private func reenableTapIfNeeded(
        reason: PointerCaptureCancellationReason
    ) {
        stateLock.lock()
        guard tapRecoveryEnabled,
              !tapRecoveryInProgress,
              let tap = eventTap,
              !CGEvent.tapIsEnabled(tap: tap) else {
            stateLock.unlock()
            return
        }
        tapRecoveryInProgress = true
        let callbackWrapper = callbackWrapper
        stateLock.unlock()

        // Suspend new callback admission, revoke the preceding generation, and
        // wait for every already-admitted callback to finish all capture-fence
        // side effects. The cancellation then carries the exact terminal focus
        // cut, including a down that was retained or revoked before it emitted
        // a pointer observation.
        let focusBoundaryCut =
            callbackWrapper?
                .beginTapRecoveryCut() ??
                HostFocusBoundaryCaptureFence.snapshot(
                    for: 0
                )
        // Re-enable while callback admission is still suspended. A physical
        // event that reaches the restored tap waits at admission until the
        // cancellation has been published, so the cancellation is the exact
        // semantic end of the disabled interval.
        stateLock.lock()
        if tapRecoveryEnabled,
           eventTap === tap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        stateLock.unlock()

        emitPointerCaptureCancellation(
            reason,
            focusBoundaryCut: focusBoundaryCut
        )
        callbackWrapper?.endTapRecoveryCut()

        stateLock.lock()
        tapRecoveryInProgress = false
        stateLock.broadcast()
        stateLock.unlock()
    }

    /// Stops the event tap and releases all resources.
    @discardableResult
    func stop() -> Bool {
        stateLock.lock()
        tapRecoveryEnabled = false
        let recoveryDeadline = Date(
            timeIntervalSinceNow: 2
        )
        while tapRecoveryInProgress {
            guard stateLock.wait(
                until: recoveryDeadline
            ) else {
                // Shutdown did not obtain recovery quiescence, so ownership
                // remains with this live bridge. Restore health recovery just
                // as the later run-loop-stop failure path does.
                tapRecoveryEnabled = eventTap != nil
                stateLock.unlock()
                return false
            }
        }
        let tap = eventTap
        let source = runLoopSource
        let runLoop = tapRunLoop
        let stoppedSemaphore = tapThreadStopped
        let stopRequestIdentifier: UInt64?
        if runLoop != nil {
            guard stoppedSemaphore != nil else {
                tapRecoveryEnabled = eventTap != nil
                stateLock.unlock()
                return false
            }
            stopRequestIdentifier =
                nextTapStopRequestIdentifier
            nextTapStopRequestIdentifier =
                nextIdentifier(
                    nextTapStopRequestIdentifier
                )
            committedTapStopRequestIdentifier =
                stopRequestIdentifier
            appliedTapStopRequestIdentifier = nil
        } else {
            stopRequestIdentifier = nil
        }
        stateLock.unlock()

        let stopped: Bool
        if let runLoop,
           let stopRequestIdentifier,
           let stoppedSemaphore {
            CFRunLoopPerformBlock(
                runLoop,
                CFRunLoopMode.commonModes.rawValue
            ) { [weak self] in
                self?.applyTapStopRequestIfCommitted(
                    stopRequestIdentifier,
                    tap: tap,
                    source: source,
                    runLoop: runLoop
                )
            }
            CFRunLoopWakeUp(runLoop)
            let initialWait =
                stoppedSemaphore.wait(
                    timeout: .now() + .seconds(1)
                )
            if initialWait == .success {
                stopped = true
            } else {
                stateLock.lock()
                if appliedTapStopRequestIdentifier ==
                        stopRequestIdentifier {
                    // The run-loop block crossed its irreversible commit while
                    // this thread was timing out. It already disabled/removed/
                    // stopped under `stateLock`; join the imminent thread exit.
                    stateLock.unlock()
                    stoppedSemaphore.wait()
                    stopped = true
                } else {
                    // Invalidate the queued request before returning ownership
                    // to the still-live bridge. A delayed block must now no-op.
                    if committedTapStopRequestIdentifier ==
                            stopRequestIdentifier {
                        committedTapStopRequestIdentifier = nil
                    }
                    tapRecoveryEnabled = eventTap != nil
                    stateLock.unlock()
                    return false
                }
            }
        } else if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            stopped = true
        } else {
            stopped = true
        }

        guard stopped else {
            stateLock.lock()
            tapRecoveryEnabled = eventTap != nil
            stateLock.unlock()
            return false
        }

        healthCheckTimer?.cancel()
        healthCheckTimer = nil
        cleanupTapResources()
        return true
    }

    /// Executes the destructive half of one stop only while its caller still
    /// owns the request. Holding `stateLock` across the commit and CoreFoundation
    /// operations makes timeout cancellation and irreversible stop mutually
    /// exclusive.
    private func applyTapStopRequestIfCommitted(
        _ requestIdentifier: UInt64,
        tap: CFMachPort?,
        source: CFRunLoopSource?,
        runLoop: CFRunLoop
    ) {
        stateLock.lock()
        guard committedTapStopRequestIdentifier ==
                requestIdentifier,
              tapRunLoop === runLoop,
              eventTap === tap else {
            stateLock.unlock()
            return
        }
        committedTapStopRequestIdentifier = nil
        appliedTapStopRequestIdentifier =
            requestIdentifier
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source {
            CFRunLoopRemoveSource(
                runLoop,
                source,
                .commonModes
            )
        }
        CFRunLoopStop(runLoop)
        stateLock.unlock()
    }

    private func nextIdentifier(
        _ current: UInt64
    ) -> UInt64 {
        let advanced = current &+ 1
        return advanced == 0 ? 1 : advanced
    }

    private func cleanupTapResources() {
        stateLock.lock()
        let retainedWrapperRef = retainedWrapperRef
        self.retainedWrapperRef = nil
        eventTap = nil
        runLoopSource = nil
        self.callbackWrapper = nil
        tapThread = nil
        tapThreadStopped = nil
        tapRunLoop = nil
        tapRecoveryEnabled = false
        tapRecoveryInProgress = false
        committedTapStopRequestIdentifier = nil
        appliedTapStopRequestIdentifier = nil
        stateLock.unlock()
        retainedWrapperRef?.release()
    }

    private func quarantineUnsafeStartupFailure() -> Bool {
        stateLock.lock()
        let callbackWrapper = callbackWrapper
        stateLock.unlock()
        // Close admission first. Existing callbacks finish under the capture
        // capabilities leased at entry; callbacks arriving after this point
        // remain pure pass-through.
        let callbacksQuiesced =
            callbackWrapper?.disableCaptureCallbacksAndWait(
                timeout: 2
            ) ?? true
        callbackWrapper?.disableKeyboardGestureTracking()
        callbackWrapper?.disablePointerCapture()

        callbackLock.lock()
        eventHandler = nil
        pointerEventHandler = nil
        storedPointerEventOrderer = nil
        pointerCaptureCancellationHandler = nil
        dispositionProvider = nil
        pointerDispositionProvider = nil
        callbackLock.unlock()

        stateLock.lock()
        let quarantined = QuarantinedInputTapResources(
            retainedWrapperRef: retainedWrapperRef,
            eventTap: eventTap,
            runLoopSource: runLoopSource,
            callbackWrapper: callbackWrapper,
            tapThread: tapThread,
            tapThreadStopped: tapThreadStopped
        )
        retainedWrapperRef = nil
        eventTap = nil
        runLoopSource = nil
        self.callbackWrapper = nil
        tapThread = nil
        tapThreadStopped = nil
        tapRunLoop = nil
        tapRecoveryEnabled = false
        tapRecoveryInProgress = false
        stateLock.unlock()

        Self.startupFailureQuarantine.store(quarantined)
        return callbacksQuiesced
    }
}

private final class TapRunLoopResources: @unchecked Sendable {
    let tap: CFMachPort
    let source: CFRunLoopSource
    private let lock = NSLock()
    private var startupCancelled = false

    var isStartupCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return startupCancelled
    }

    init(tap: CFMachPort, source: CFRunLoopSource) {
        self.tap = tap
        self.source = source
    }

    func cancelStartup() {
        lock.lock()
        startupCancelled = true
        lock.unlock()
    }
}

private struct QuarantinedInputTapResources: @unchecked Sendable {
    let retainedWrapperRef: Unmanaged<CallbackWrapper>?
    let eventTap: CFMachPort?
    let runLoopSource: CFRunLoopSource?
    let callbackWrapper: CallbackWrapper?
    let tapThread: Thread?
    let tapThreadStopped: DispatchSemaphore?
}

private final class InputTapStartupFailureQuarantine: @unchecked Sendable {
    private let lock = NSLock()
    private var resources: [QuarantinedInputTapResources] = []

    func store(_ resource: QuarantinedInputTapResources) {
        lock.lock()
        resources.append(resource)
        lock.unlock()
    }
}

// MARK: - Callback Wrapper

private struct KeyboardCaptureCallbackResolution {
    let disposition: KeystrokeEventDisposition
    let wasSemanticKeyDownDelivered: Bool
}

private enum EventPostAuthorizedKeyboardResolution {
    case postAccessDenied
    case resolved(KeyboardCaptureCallbackResolution)
}

private enum EventPostAuthorizedPointerResolution {
    case postAccessDenied
    case resolved(PointerEventDisposition)
}

/// A container that bridges the C-style callback pointer to our Swift world.
///
/// macOS C-APIs don't understand Swift closures that capture variables.
/// We use this class as a stable "box" in memory. We pass a pointer to this box
/// to C, and then C passes it back to us when an event occurs.
/// @unchecked Sendable because this is passed as a raw pointer to C's CGEventTapCallBack.
/// Closures are `@Sendable` — they run on the CGEvent tap thread.
private final class CallbackWrapper: @unchecked Sendable {
    let onEvent: (@Sendable (KeystrokeEvent) -> Bool)?
    let eventDispositionProvider:
        (@Sendable (KeyboardEventCapture) -> KeystrokeEventDisposition)?
    let pointerEventDispositionProvider:
        (@Sendable (PointerEventReplay) -> PointerEventDisposition)?
    let pointerEventOrderer:
        @Sendable (PointerEventReplay) -> PointerEventReplay
    let onPointerEvent:
        (@Sendable (PointerEventObservation) -> Bool)?
    let keyboardGestureTracker: KeyboardGestureTracker
    let eventPostAuthorization: EventPostAuthorizationState
    private let gestureTrackingLock = NSLock()
    private var isKeyboardGestureTrackingEnabled = true
    private let pointerCaptureLock = NSLock()
    private var isPointerCaptureEnabledStorage = true
    private let callbackLifecycle = NSCondition()
    private var acceptsCaptureCallbacks = true
    /// Blocks callbacks that arrive during the recovery cut from leasing the
    /// newly advanced generation before its cancellation has been published.
    private var tapRecoveryAdmissionSuspended = false
    private var activeCaptureCallbackCount = 0
    /// Revokes capture leases admitted before event-tap recovery. Recovery
    /// advances this under `callbackLifecycle` before publishing its ordered
    /// cancellation, establishing one explicit semantic cut in the input stream.
    private var tapRecoveryGeneration: UInt64 = 0
    /// Called when macOS sends tapDisabledByTimeout/tapDisabledByUserInput.
    /// Routes back to InputTapBridge.reenableTapIfNeeded() which holds the CFMachPort.
    let onTapDisabled:
        (@Sendable (PointerCaptureCancellationReason) -> Void)?

    init(
        keyboardGestureTracker: KeyboardGestureTracker,
        eventPostAuthorization: EventPostAuthorizationState,
        onEvent: @escaping @Sendable (KeystrokeEvent) -> Bool,
        eventDispositionProvider: @escaping @Sendable (
            KeyboardEventCapture
        ) -> KeystrokeEventDisposition,
        pointerEventDispositionProvider: @escaping @Sendable (
            PointerEventReplay
        ) -> PointerEventDisposition,
        pointerEventOrderer: @escaping @Sendable (
            PointerEventReplay
        ) -> PointerEventReplay,
        onPointerEvent:
            @escaping @Sendable (PointerEventObservation) -> Bool,
        onTapDisabled: @escaping @Sendable (
            PointerCaptureCancellationReason
        ) -> Void
    ) {
        self.keyboardGestureTracker = keyboardGestureTracker
        self.eventPostAuthorization = eventPostAuthorization
        self.onEvent = onEvent
        self.eventDispositionProvider = eventDispositionProvider
        self.pointerEventDispositionProvider = pointerEventDispositionProvider
        self.pointerEventOrderer = pointerEventOrderer
        self.onPointerEvent = onPointerEvent
        self.onTapDisabled = onTapDisabled
    }

    /// Cuts any held-key identity before a denied callback passes through. A
    /// fresh capture session must not reuse a gesture opened before or during
    /// the fail-open interval (for example, a held Tab autorepeat).
    func authorizeKeyboardGestureTracking() -> Bool {
        guard eventPostAuthorization.captureIsAuthorized() else {
            keyboardGestureTracker.reset()
            return false
        }
        return true
    }

    func resetKeyboardGesturesAfterPostAccessDenial() {
        keyboardGestureTracker.reset()
    }

    func trackKeyboardGesture(
        keyCode: UInt16,
        phase: KeyboardEventPhase,
        requiresHIDReplay: Bool,
        modifierIsActive: Bool?,
        under captureLease: CaptureCallbackLease
    ) -> (
        id: KeyboardGestureID,
        closesGesture: Bool,
        requiresHIDReplay: Bool
    )? {
        callbackLifecycle.lock()
        defer { callbackLifecycle.unlock() }
        guard captureLease.isKeyboardCaptureEnabled,
              captureLease.tapRecoveryGeneration ==
                tapRecoveryGeneration else {
            return nil
        }
        return keyboardGestureTracker.track(
            keyCode: keyCode,
            phase: phase,
            requiresHIDReplay: requiresHIDReplay,
            modifierIsActive: modifierIsActive
        )
    }

    func beginCaptureCallback() -> CaptureCallbackLease? {
        callbackLifecycle.lock()
        defer { callbackLifecycle.unlock() }
        while acceptsCaptureCallbacks,
              tapRecoveryAdmissionSuspended {
            callbackLifecycle.wait()
        }
        guard acceptsCaptureCallbacks else { return nil }

        gestureTrackingLock.lock()
        let isKeyboardCaptureEnabled =
            isKeyboardGestureTrackingEnabled
        gestureTrackingLock.unlock()
        pointerCaptureLock.lock()
        let isPointerCaptureEnabled =
            isPointerCaptureEnabledStorage
        pointerCaptureLock.unlock()

        activeCaptureCallbackCount += 1
        return CaptureCallbackLease(
            isKeyboardCaptureEnabled:
                isKeyboardCaptureEnabled,
            isPointerCaptureEnabled:
                isPointerCaptureEnabled,
            tapRecoveryGeneration:
                tapRecoveryGeneration
        )
    }

    func endCaptureCallback() {
        callbackLifecycle.lock()
        activeCaptureCallbackCount = max(
            0,
            activeCaptureCallbackCount - 1
        )
        if activeCaptureCallbackCount == 0 {
            callbackLifecycle.broadcast()
        }
        callbackLifecycle.unlock()
    }

    func disableCaptureCallbacksAndWait(
        timeout: TimeInterval
    ) -> Bool {
        let deadline = Date(
            timeIntervalSinceNow: max(0, timeout)
        )
        callbackLifecycle.lock()
        acceptsCaptureCallbacks = false
        callbackLifecycle.broadcast()
        while activeCaptureCallbackCount > 0 {
            guard callbackLifecycle.wait(until: deadline) else {
                break
            }
        }
        let quiesced = activeCaptureCallbackCount == 0
        callbackLifecycle.unlock()
        return quiesced
    }

    /// Revokes the previous callback generation and waits for every callback
    /// admitted before that cut to quiesce. Because callback admission remains
    /// suspended, the returned focus snapshot is the exact terminal watermark
    /// for every low-level focus-fence side effect preceding cancellation.
    func beginTapRecoveryCut()
        -> HostFocusBoundaryCaptureFence.Snapshot
    {
        callbackLifecycle.lock()
        tapRecoveryAdmissionSuspended = true
        tapRecoveryGeneration &+= 1
        while activeCaptureCallbackCount > 0 {
            callbackLifecycle.wait()
        }
        let focusBoundaryCut =
            HostFocusBoundaryCaptureFence.snapshot(
                for: 0
            )
        callbackLifecycle.unlock()
        return focusBoundaryCut
    }

    /// Reopens callback admission only after the ordered recovery cancellation
    /// has been published. Permanent shutdown remains authoritative.
    func endTapRecoveryCut() {
        callbackLifecycle.lock()
        tapRecoveryAdmissionSuspended = false
        callbackLifecycle.broadcast()
        callbackLifecycle.unlock()
    }

    /// Orders, decides, and (for pass-through) publishes one pointer callback
    /// under the recovery-generation lock. Recovery therefore cannot insert its
    /// cancellation between pointer ordering and semantic publication.
    func resolvePointerEvent(
        _ replay: PointerEventReplay,
        under captureLease: CaptureCallbackLease
    ) -> EventPostAuthorizedPointerResolution? {
        callbackLifecycle.lock()
        defer { callbackLifecycle.unlock() }
        guard captureLease.isPointerCaptureEnabled,
              captureLease.tapRecoveryGeneration ==
                tapRecoveryGeneration else {
            return nil
        }
        guard let disposition =
                eventPostAuthorization
                    .authorizedCaptureDecision({
                        let orderedReplay =
                            pointerEventOrderer(replay)
                        let disposition =
                            pointerEventDispositionProvider?(
                                orderedReplay
                            ) ?? .passThrough
                        if disposition == .passThrough {
                            _ = onPointerEvent?(
                                orderedReplay.observation
                            )
                        }
                        return disposition
                    }) else {
            return .postAccessDenied
        }
        return .resolved(disposition)
    }

    /// Decides and publishes one keyboard callback as one generation-atomic
    /// operation. A recovery that wins this lock first turns the entire callback
    /// into host pass-through without invoking either semantic closure.
    func resolveKeyboardEvent(
        for capture: KeyboardEventCapture,
        under captureLease: CaptureCallbackLease
    ) -> EventPostAuthorizedKeyboardResolution? {
        callbackLifecycle.lock()
        defer { callbackLifecycle.unlock() }
        guard captureLease.isKeyboardCaptureEnabled,
              captureLease.tapRecoveryGeneration ==
                tapRecoveryGeneration else {
            return nil
        }
        guard let resolution =
                eventPostAuthorization
                    .authorizedCaptureDecision({
                        let disposition =
                            eventDispositionProvider?(capture) ??
                                .passThroughAndEmit
                        let wasSemanticKeyDownDelivered: Bool
                        switch disposition {
                        case .passThroughAndEmit, .consumeAndEmit:
                            wasSemanticKeyDownDelivered =
                                capture.semanticKeyDown.map {
                                    onEvent?($0) == true
                                } ?? false
                        case .passThroughWithoutEmit,
                             .consumeWithoutEmit:
                            wasSemanticKeyDownDelivered = false
                        }
                        return KeyboardCaptureCallbackResolution(
                            disposition: disposition,
                            wasSemanticKeyDownDelivered:
                                wasSemanticKeyDownDelivered
                        )
                    }) else {
            return .postAccessDenied
        }
        return .resolved(resolution)
    }

    func deliverKeyboardEvent(
        _ event: KeystrokeEvent,
        under captureLease: CaptureCallbackLease
    ) -> Bool {
        callbackLifecycle.lock()
        defer { callbackLifecycle.unlock() }
        guard captureLease.isKeyboardCaptureEnabled,
              captureLease.tapRecoveryGeneration ==
                tapRecoveryGeneration else {
            return false
        }
        return onEvent?(event) == true
    }

    func disableKeyboardGestureTracking() {
        gestureTrackingLock.lock()
        isKeyboardGestureTrackingEnabled = false
        gestureTrackingLock.unlock()
    }

    func deliverPointerEvent(
        _ observation: PointerEventObservation,
        under captureLease: CaptureCallbackLease
    ) -> Bool {
        callbackLifecycle.lock()
        defer { callbackLifecycle.unlock() }
        guard captureLease.isPointerCaptureEnabled,
              captureLease.tapRecoveryGeneration ==
                tapRecoveryGeneration else {
            return false
        }
        return onPointerEvent?(observation) == true
    }

    func disablePointerCapture() {
        pointerCaptureLock.lock()
        isPointerCaptureEnabledStorage = false
        pointerCaptureLock.unlock()
    }
}

/// Immutable admission snapshot for one capture callback. Shutdown quarantine
/// preserves the leased capabilities, while event-tap recovery revokes the
/// snapshot by advancing its generation before publishing cancellation.
private struct CaptureCallbackLease: Sendable {
    let isKeyboardCaptureEnabled: Bool
    let isPointerCaptureEnabled: Bool
    let tapRecoveryGeneration: UInt64
}

/// One live event tap invokes its callback serially. A quarantined tap whose
/// run loop did not stop can briefly overlap a replacement tap, so the shared
/// tracker protects gesture identity across both callback threads.
final class KeyboardGestureTracker: @unchecked Sendable {
    private struct ActiveGesture {
        let id: KeyboardGestureID
        let requiresHIDReplay: Bool
    }

    private let lock = NSLock()
    private let sourceIdentifier = KeyboardGestureSourceIdentifier.next()
    private var nextGestureID: UInt64 = 0
    private var activeGestureByKeyCode: [UInt16: ActiveGesture] = [:]

    func track(
        keyCode: UInt16,
        phase: KeyboardEventPhase,
        requiresHIDReplay: Bool,
        modifierIsActive: Bool?
    ) -> (
        id: KeyboardGestureID,
        closesGesture: Bool,
        requiresHIDReplay: Bool
    ) {
        lock.lock()
        defer { lock.unlock() }
        switch phase {
        case .keyDown(isAutorepeat: true):
            if let activeGesture = activeGestureByKeyCode[keyCode] {
                return (
                    activeGesture.id,
                    false,
                    activeGesture.requiresHIDReplay
                )
            }
            let gestureID = makeGestureID()
            activeGestureByKeyCode[keyCode] = ActiveGesture(
                id: gestureID,
                requiresHIDReplay: requiresHIDReplay
            )
            return (gestureID, false, requiresHIDReplay)

        case .keyDown(isAutorepeat: false):
            let gestureID = makeGestureID()
            activeGestureByKeyCode[keyCode] = ActiveGesture(
                id: gestureID,
                requiresHIDReplay: requiresHIDReplay
            )
            return (gestureID, false, requiresHIDReplay)

        case .keyUp:
            if let activeGesture = activeGestureByKeyCode.removeValue(
                forKey: keyCode
            ) {
                return (
                    activeGesture.id,
                    true,
                    activeGesture.requiresHIDReplay
                )
            }
            return (makeGestureID(), true, requiresHIDReplay)

        case .flagsChanged:
            guard let modifierIsActive else {
                return (makeGestureID(), true, true)
            }
            if modifierIsActive {
                // An active transition is a fresh physical press. Replace any
                // stale opening retained across an interval in which the tap was
                // stopped and the old release passed the host unobserved.
                let gestureID = makeGestureID()
                activeGestureByKeyCode[keyCode] = ActiveGesture(
                    id: gestureID,
                    requiresHIDReplay: true
                )
                return (gestureID, false, true)
            }
            if let activeGesture = activeGestureByKeyCode.removeValue(
                forKey: keyCode
            ) {
                return (
                    activeGesture.id,
                    true,
                    activeGesture.requiresHIDReplay
                )
            }
            return (makeGestureID(), true, true)
        }
    }

    func reset() {
        lock.lock()
        activeGestureByKeyCode.removeAll()
        lock.unlock()
    }

    private func makeGestureID() -> KeyboardGestureID {
        nextGestureID &+= 1
        if nextGestureID == 0 {
            nextGestureID = 1
        }
        return KeyboardGestureID(
            sourceIdentifier: sourceIdentifier,
            rawValue: nextGestureID
        )
    }
}

private enum KeyboardGestureSourceIdentifier {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var nextValue: UInt64 = 0

    static func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        nextValue &+= 1
        if nextValue == 0 {
            nextValue = 1
        }
        return nextValue
    }
}
