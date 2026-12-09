import CoreGraphics
import Darwin
import Foundation

/// Stable identity for one physical keyboard gesture. A non-repeat key-down
/// starts a gesture; its auto-repeat key-downs and closing key-up reuse it.
public struct KeyboardGestureID: Hashable, Sendable {
    /// Identifies the event-tap source lifetime. A restarted tap must never reuse
    /// an identity that the application gate can still be terminalizing.
    public let sourceIdentifier: UInt64
    public let rawValue: UInt64

    public init(rawValue: UInt64) {
        self.sourceIdentifier = 0
        self.rawValue = rawValue
    }

    init(sourceIdentifier: UInt64, rawValue: UInt64) {
        self.sourceIdentifier = sourceIdentifier
        self.rawValue = rawValue
    }
}

/// The raw phase represented by one event-tap keyboard callback.
public enum KeyboardEventPhase: Equatable, Sendable {
    case keyDown(isAutorepeat: Bool)
    case keyUp
    case flagsChanged

    public var isKeyDown: Bool {
        if case .keyDown = self { return true }
        return false
    }
}

/// Exact, flattened CoreGraphics representation of one captured keyboard
/// event. Application can retain and order this value without learning how to
/// reconstruct low-level event fields.
public struct KeyboardEventReplay: Sendable {
    public let gestureID: KeyboardGestureID
    public let phase: KeyboardEventPhase
    /// True for the raw event that closes this physical gesture. Key-up always
    /// closes; modifier closure is derived from that key's post-transition flags.
    public let closesGesture: Bool
    public let keyCode: UInt16
    public let targetProcessIdentifier: pid_t?
    /// The route chosen from the opening physical event and carried through
    /// every repeat/closing phase. System-owned gestures must return through
    /// WindowServer even when a later barrier retains only their key-up.
    public let requiresHIDReplay: Bool

    fileprivate let eventTypeRawValue: UInt32
    fileprivate let eventData: Data

    init?(
        _ event: CGEvent,
        gestureID: KeyboardGestureID,
        phase: KeyboardEventPhase,
        closesGesture: Bool,
        requiresHIDReplay: Bool
    ) {
        guard let eventData = event.__data(allocator: nil) as Data? else {
            return nil
        }
        let rawTargetProcessIdentifier = event.getIntegerValueField(
            .eventTargetUnixProcessID
        )

        self.gestureID = gestureID
        self.phase = phase
        self.closesGesture = closesGesture
        self.keyCode = UInt16(
            truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)
        )
        self.targetProcessIdentifier = rawTargetProcessIdentifier > 0
            ? pid_t(rawTargetProcessIdentifier)
            : nil
        self.requiresHIDReplay = requiresHIDReplay
        self.eventTypeRawValue = event.type.rawValue
        self.eventData = eventData
    }
}

/// Raw event plus the semantic key-down derived from the same callback. Key-up
/// and flags-changed captures intentionally have no semantic event.
public struct KeyboardEventCapture: Sendable {
    public let replay: KeyboardEventReplay
    public let semanticKeyDown: KeystrokeEvent?

    init(
        replay: KeyboardEventReplay,
        semanticKeyDown: KeystrokeEvent?
    ) {
        self.replay = replay
        self.semanticKeyDown = semanticKeyDown
    }
}

/// Destination selected once by Application when it retains a physical event.
/// App input stays bound to its original process; system-owned gestures return
/// through the HID route for WindowServer to resolve.
public enum KeyboardReplayDestination: Equatable, Sendable {
    case processIdentifier(pid_t)
    case hidEventTap
}

/// One exact physical replay and, when explicitly requested, the semantic
/// key-down that InputMonitor should publish after posting it. This keeps raw
/// delivery and semantic delivery ordered while preventing duplicate semantics
/// for a captured autocomplete Tab that was already emitted.
public struct KeyboardEventReplayDelivery: Sendable {
    public let replay: KeyboardEventReplay
    public let destination: KeyboardReplayDestination
    public let semanticKeyDownToEmit: KeystrokeEvent?
    public let hostTextMutationGeneration: UInt64?

    public init(
        replay: KeyboardEventReplay,
        destination: KeyboardReplayDestination,
        semanticKeyDownToEmit: KeystrokeEvent? = nil,
        hostTextMutationGeneration: UInt64? = nil
    ) {
        self.replay = replay
        self.destination = destination
        self.semanticKeyDownToEmit = semanticKeyDownToEmit
        self.hostTextMutationGeneration = hostTextMutationGeneration ??
            semanticKeyDownToEmit?.hostTextMutationGeneration
    }
}

/// Captures the facts needed to replay one consumed pointer event exactly in an
/// ordered gesture. Mouse and scroll events are retained individually.
public enum PointerEventPhase: Equatable, Sendable {
    case down
    case dragged
    case up
    case scroll
}

public enum PointerEventButton: Equatable, Sendable {
    case primary
    case secondary
    case other
}

/// Why the low-level event source had to cancel any pointer gesture whose
/// closing event may have been lost while the CoreGraphics tap was disabled.
public enum PointerCaptureCancellationReason: Equatable, Sendable {
    case eventTapDisabledByTimeout
    case eventTapDisabledByUserInput
    case eventTapHealthCheckRecovery
}

/// Content-free terminal observation for the pointer-capture lifecycle. It is
/// published under the same ordering lock as keyboard and pointer input while
/// post-recovery callback admission remains fenced, so Application observes the
/// cancellation before any callback from the restored tap.
public struct PointerCaptureCancellationObservation:
    Equatable,
    Sendable
{
    /// Monotonic among pointer lifecycle observations from one InputMonitor.
    public let sequence: UInt64
    /// The exact open gesture interrupted by the tap outage. Nil still records
    /// global physical-input continuity loss so Runtime can fail closed on
    /// keyboard or pointer input missed while the tap was disabled.
    public let gestureIdentifier: UInt64?
    /// The terminal focus-fence generation after every callback admitted before
    /// recovery has quiesced. Runtime may retire this cut only after completing
    /// its destructive continuity-loss reset.
    public let focusBoundaryCut:
        HostFocusBoundaryCaptureFence.Snapshot
    public let reason: PointerCaptureCancellationReason

    public init(
        sequence: UInt64,
        gestureIdentifier: UInt64?,
        focusBoundaryCut:
            HostFocusBoundaryCaptureFence.Snapshot,
        reason: PointerCaptureCancellationReason
    ) {
        self.sequence = sequence
        self.gestureIdentifier = gestureIdentifier
        self.focusBoundaryCut = focusBoundaryCut
        self.reason = reason
    }
}

/// Content-free global screen position captured from the physical pointer
/// event. Host adapters may use it only for target and geometry proof.
public struct PointerEventScreenLocation: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Content-free capture-time pointer lifecycle fact published outside the
/// event-tap callback. It identifies and routes the physical gesture; it does
/// not prove that the host has applied the event or changed focus. Application
/// owns a separate post-host-delivery focus refresh.
public struct PointerEventObservation: Equatable, Sendable {
    public let phase: PointerEventPhase
    public let targetProcessIdentifier: pid_t?
    public let button: PointerEventButton?
    public let hasAnyModifier: Bool
    /// CoreGraphics click-state count for mouse gestures. Drag and scroll
    /// observations use the count carried by their physical event.
    public let clickCount: Int
    /// Monotonic within one InputMonitor lifetime.
    public let sequence: UInt64
    /// Content-free physical gesture identity. Scroll observations use zero.
    public let gestureIdentifier: UInt64
    /// CoreGraphics mouse-event number. AppKit exposes the same content-free
    /// identifier as `NSEvent.eventNumber`, allowing Application to correlate
    /// capture with exact post-host delivery without FIFO timing assumptions.
    public let mouseEventNumber: Int64?
    /// Capture-time global position of this exact pointer event.
    public let screenLocation: PointerEventScreenLocation?
    /// Capture-time focus boundary after this exact pointer-down was recorded.
    /// Nil for non-down observations and manually constructed fixtures.
    public let focusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot?
    /// Fence token captured inside this exact pointer/scroll callback after its
    /// physical generation advanced and before disposition completed.
    public let physicalInputCaptureSnapshot:
        HostPhysicalInputCaptureFence.Snapshot?

    public init(
        phase: PointerEventPhase,
        targetProcessIdentifier: pid_t?,
        button: PointerEventButton?,
        hasAnyModifier: Bool,
        clickCount: Int = 0,
        sequence: UInt64,
        gestureIdentifier: UInt64,
        mouseEventNumber: Int64? = nil,
        screenLocation: PointerEventScreenLocation? = nil,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot? = nil,
        physicalInputCaptureSnapshot:
            HostPhysicalInputCaptureFence.Snapshot? = nil
    ) {
        self.phase = phase
        self.targetProcessIdentifier = targetProcessIdentifier
        self.button = button
        self.hasAnyModifier = hasAnyModifier
        self.clickCount = max(0, clickCount)
        self.sequence = sequence
        self.gestureIdentifier = gestureIdentifier
        self.mouseEventNumber = mouseEventNumber
        self.screenLocation = screenLocation
        self.focusBoundarySnapshot = focusBoundarySnapshot
        self.physicalInputCaptureSnapshot =
            physicalInputCaptureSnapshot
    }

    init?(
        capturing event: CGEvent,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot?,
        physicalInputCaptureSnapshot:
            HostPhysicalInputCaptureFence.Snapshot?
    ) {
        let phase: PointerEventPhase
        let button: PointerEventButton?
        switch event.type {
        case .leftMouseDown:
            phase = .down
            button = .primary
        case .rightMouseDown:
            phase = .down
            button = .secondary
        case .otherMouseDown:
            phase = .down
            button = .other
        case .leftMouseDragged:
            phase = .dragged
            button = .primary
        case .rightMouseDragged:
            phase = .dragged
            button = .secondary
        case .otherMouseDragged:
            phase = .dragged
            button = .other
        case .leftMouseUp:
            phase = .up
            button = .primary
        case .rightMouseUp:
            phase = .up
            button = .secondary
        case .otherMouseUp:
            phase = .up
            button = .other
        case .scrollWheel:
            phase = .scroll
            button = nil
        default:
            return nil
        }
        let rawTargetProcessIdentifier = event.getIntegerValueField(
            .eventTargetUnixProcessID
        )
        self.init(
            phase: phase,
            targetProcessIdentifier:
                rawTargetProcessIdentifier > 0
                    ? pid_t(rawTargetProcessIdentifier)
                    : nil,
            button: button,
            hasAnyModifier:
                !event.flags.intersection([
                    .maskAlphaShift,
                    .maskShift,
                    .maskControl,
                    .maskAlternate,
                    .maskCommand,
                    .maskHelp,
                    .maskSecondaryFn,
                    .maskNumericPad,
                ]).isEmpty,
            clickCount:
                max(
                    0,
                    Int(
                        event.getIntegerValueField(
                            .mouseEventClickState
                        )
                    )
                ),
            sequence: 0,
            gestureIdentifier: 0,
            mouseEventNumber:
                event.getIntegerValueField(
                    .mouseEventNumber
                ),
            screenLocation:
                PointerEventScreenLocation(
                    x: event.location.x,
                    y: event.location.y
                ),
            focusBoundarySnapshot:
                focusBoundarySnapshot,
            physicalInputCaptureSnapshot:
                physicalInputCaptureSnapshot
        )
    }

    func ordered(
        sequence: UInt64,
        gestureIdentifier: UInt64
    ) -> PointerEventObservation {
        PointerEventObservation(
            phase: phase,
            targetProcessIdentifier: targetProcessIdentifier,
            button: button,
            hasAnyModifier: hasAnyModifier,
            clickCount: clickCount,
            sequence: sequence,
            gestureIdentifier: gestureIdentifier,
            mouseEventNumber: mouseEventNumber,
            screenLocation: screenLocation,
            focusBoundarySnapshot: focusBoundarySnapshot,
            physicalInputCaptureSnapshot:
                physicalInputCaptureSnapshot
        )
    }
}

/// The one ordered low-level input transport consumed by Application.
/// Compatibility keyboard-only and pointer-only streams are filtered views of
/// this source; they do not own separate callback queues or ordering locks.
public enum PhysicalInputEvent: Sendable {
    case keyboard(KeystrokeEvent)
    case pointer(PointerEventObservation)
    case pointerCaptureCancelled(
        PointerCaptureCancellationObservation
    )
    case eventPostAccessChanged(EventPostAccessChange)
}

public struct PointerEventReplay: Sendable {
    public let phase: PointerEventPhase
    public let targetProcessIdentifier: pid_t?
    public let button: PointerEventButton?
    public let hasAnyModifier: Bool
    public let clickCount: Int
    /// Capture-time order assigned before Application may defer this replay.
    public let sequence: UInt64
    /// Capture-time gesture identity retained across deferred replay.
    public let gestureIdentifier: UInt64
    public let mouseEventNumber: Int64
    let screenLocation: PointerEventScreenLocation
    let focusBoundarySnapshot:
        HostFocusBoundaryCaptureFence.Snapshot?
    let physicalInputCaptureSnapshot:
        HostPhysicalInputCaptureFence.Snapshot?
    /// CoreGraphics' flattened event preserves high-resolution scroll deltas,
    /// continuous/momentum phases, tablet facts, timestamps, and every other
    /// input field without teaching Application how to reconstruct CGEvents.
    fileprivate let eventTypeRawValue: UInt32
    fileprivate let eventData: Data

    init?(
        _ event: CGEvent,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot? = nil,
        physicalInputCaptureSnapshot:
            HostPhysicalInputCaptureFence.Snapshot? = nil
    ) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            phase = .down
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            phase = .dragged
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            phase = .up
        case .scrollWheel:
            phase = .scroll
        default:
            return nil
        }
        switch event.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
            button = .primary
        case .rightMouseDown, .rightMouseDragged, .rightMouseUp:
            button = .secondary
        case .otherMouseDown, .otherMouseDragged, .otherMouseUp:
            button = .other
        case .scrollWheel:
            button = nil
        default:
            return nil
        }
        hasAnyModifier = !event.flags.intersection([
            .maskAlphaShift,
            .maskShift,
            .maskControl,
            .maskAlternate,
            .maskCommand,
            .maskHelp,
            .maskSecondaryFn,
            .maskNumericPad,
        ]).isEmpty
        clickCount = max(
            0,
            Int(
                event.getIntegerValueField(
                    .mouseEventClickState
                )
            )
        )
        sequence = 0
        gestureIdentifier = 0
        mouseEventNumber =
            event.getIntegerValueField(
                .mouseEventNumber
            )
        screenLocation = PointerEventScreenLocation(
            x: event.location.x,
            y: event.location.y
        )
        self.focusBoundarySnapshot = focusBoundarySnapshot
        self.physicalInputCaptureSnapshot =
            physicalInputCaptureSnapshot
        let rawTargetProcessIdentifier = event.getIntegerValueField(
            .eventTargetUnixProcessID
        )
        targetProcessIdentifier = rawTargetProcessIdentifier > 0
            ? pid_t(rawTargetProcessIdentifier)
            : nil
        guard let eventData = event.__data(allocator: nil) as Data? else { return nil }
        eventTypeRawValue = event.type.rawValue
        self.eventData = eventData
    }

    public var observation: PointerEventObservation {
        PointerEventObservation(
            phase: phase,
            targetProcessIdentifier: targetProcessIdentifier,
            button: button,
            hasAnyModifier: hasAnyModifier,
            clickCount: clickCount,
            sequence: sequence,
            gestureIdentifier: gestureIdentifier,
            mouseEventNumber: mouseEventNumber,
            screenLocation: screenLocation,
            focusBoundarySnapshot: focusBoundarySnapshot,
            physicalInputCaptureSnapshot:
                physicalInputCaptureSnapshot
        )
    }

    func ordered(
        sequence: UInt64,
        gestureIdentifier: UInt64
    ) -> PointerEventReplay {
        PointerEventReplay(
            phase: phase,
            targetProcessIdentifier:
                targetProcessIdentifier,
            button: button,
            hasAnyModifier: hasAnyModifier,
            clickCount: clickCount,
            sequence: sequence,
            gestureIdentifier: gestureIdentifier,
            mouseEventNumber: mouseEventNumber,
            screenLocation: screenLocation,
            focusBoundarySnapshot:
                focusBoundarySnapshot,
            physicalInputCaptureSnapshot:
                physicalInputCaptureSnapshot,
            eventTypeRawValue: eventTypeRawValue,
            eventData: eventData
        )
    }

    private init(
        phase: PointerEventPhase,
        targetProcessIdentifier: pid_t?,
        button: PointerEventButton?,
        hasAnyModifier: Bool,
        clickCount: Int,
        sequence: UInt64,
        gestureIdentifier: UInt64,
        mouseEventNumber: Int64,
        screenLocation: PointerEventScreenLocation,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot?,
        physicalInputCaptureSnapshot:
            HostPhysicalInputCaptureFence.Snapshot?,
        eventTypeRawValue: UInt32,
        eventData: Data
    ) {
        self.phase = phase
        self.targetProcessIdentifier =
            targetProcessIdentifier
        self.button = button
        self.hasAnyModifier = hasAnyModifier
        self.clickCount = clickCount
        self.sequence = sequence
        self.gestureIdentifier = gestureIdentifier
        self.mouseEventNumber = mouseEventNumber
        self.screenLocation = screenLocation
        self.focusBoundarySnapshot =
            focusBoundarySnapshot
        self.physicalInputCaptureSnapshot =
            physicalInputCaptureSnapshot
        self.eventTypeRawValue = eventTypeRawValue
        self.eventData = eventData
    }
}

struct PreparedKeyboardEventReplay {
    let post: () -> Void
}

/// Recreates and posts exact events captured by the HID tap. Preparation does
/// not post, allowing InputMonitor to validate a complete batch before any
/// physical event is committed.
public enum KeyboardEventReplayer {
    static func prepare(
        _ delivery: KeyboardEventReplayDelivery
    ) -> PreparedKeyboardEventReplay? {
        guard let event = CGEvent(
            withDataAllocator: nil,
            data: delivery.replay.eventData as CFData
        ),
              event.type.rawValue == delivery.replay.eventTypeRawValue,
              UInt16(
                  truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)
              ) == delivery.replay.keyCode else {
            return nil
        }

        switch delivery.destination {
        case .processIdentifier(let processIdentifier):
            guard processIdentifier > 0 else { return nil }
        case .hidEventTap:
            break
        }

        if let semanticKeyDown = delivery.semanticKeyDownToEmit {
            guard delivery.replay.phase.isKeyDown,
                  semanticKeyDown.keyCode == delivery.replay.keyCode else {
                return nil
            }
        }

        // Preserve the flattened event exactly except for the recursion guard.
        event.setIntegerValueField(
            .eventSourceUserData,
            value: SpellTypeEventUserData.generatedBySpellType
        )
        return PreparedKeyboardEventReplay {
            switch delivery.destination {
            case .processIdentifier(let processIdentifier):
                event.postToPid(processIdentifier)
            case .hidEventTap:
                event.post(tap: .cghidEventTap)
            }
        }
    }

    @discardableResult
    public static func post(_ replay: PointerEventReplay) -> Bool {
        guard let event = CGEvent(
            withDataAllocator: nil,
            data: replay.eventData as CFData
        ),
              event.type.rawValue == replay.eventTypeRawValue else {
            return false
        }
        event.setIntegerValueField(
            .eventSourceUserData,
            value: SpellTypeEventUserData.generatedBySpellType
        )
        event.post(tap: .cghidEventTap)
        return true
    }
}
