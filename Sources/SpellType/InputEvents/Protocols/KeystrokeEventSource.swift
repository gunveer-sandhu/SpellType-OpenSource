import Foundation

/// Result of replaying one pointer packet that an ordered-input barrier held.
/// A cancelled physical gesture is a successful drain, but it did not reach
/// the host and therefore must not create post-delivery correlation state.
public enum PointerEventReplayResult: Equatable, Sendable {
    case posted
    case discardedCancelledGesture
    case discardedPostAccessDenied
    case failed

    public var completesOrderedDelivery: Bool {
        switch self {
        case .posted, .discardedCancelledGesture,
             .discardedPostAccessDenied:
            true
        case .failed:
            false
        }
    }
}

/// Result of releasing one ordered keyboard batch. Post-access denial is a
/// terminal discard: retrying cannot deliver the retained physical packet and
/// would keep subsequent user input trapped behind the barrier.
public enum KeyboardEventReplayResult: Equatable, Sendable {
    case posted
    case discardedPostAccessDenied
    case failed

    public var completesOrderedDelivery: Bool {
        switch self {
        case .posted, .discardedPostAccessDenied:
            true
        case .failed:
            false
        }
    }
}

/// Provides low-level keystroke events from the host OS.
public protocol KeystrokeEventSource: Sendable {
    /// Returns the single ordered stream of keyboard, pointer, and pointer
    /// capture-lifecycle events. Async registration lets actor-isolated
    /// implementations install the continuation before returning.
    func physicalInputEvents() async -> AsyncStream<PhysicalInputEvent>

    /// Compatibility keyboard-only view. New runtime code should consume
    /// `physicalInputEvents()` so pointer and keyboard order cannot diverge.
    func events() async -> AsyncStream<KeystrokeEvent>

    /// Compatibility pointer-only view. New runtime code should consume
    /// `physicalInputEvents()` so pointer and keyboard order cannot diverge.
    func pointerEvents() async -> AsyncStream<PointerEventObservation>

    /// Starts monitoring for keystrokes.
    nonisolated func start() async throws

    /// Stops monitoring for keystrokes.
    /// Returns false if the low-level event source could not be stopped safely.
    @discardableResult
    nonisolated func stop() async -> Bool

    /// Performs a typed, read-only event-post proof while capture may be
    /// suspended. Application uses this to distinguish a recoverable TCC denial
    /// from an on-disk process-image replacement that requires termination.
    nonisolated func eventPostAccessStatus() -> EventPostAccessStatus

    /// Performs the slow TCC proof before Application enters any ordered-input
    /// lock. The returned value is valid only for a final replay commit on this
    /// event source and capture lifetime.
    nonisolated func acquireEventPostReplayAuthorization()
        -> EventPostReplayAuthorization?

    /// Replays input that the event tap held behind an earlier autocomplete
    /// intent. Implementations must post and enqueue the complete batch under
    /// one ordering lock so later physical input cannot overtake it.
    nonisolated func replayConsumedKeyboardEvents(
        _ deliveries: [KeyboardEventReplayDelivery],
        authorization: EventPostReplayAuthorization?
    ) -> KeyboardEventReplayResult

    /// Replays one consumed pointer event in its original ordered gesture.
    /// `prepareHostDelivery` runs after cancellation is ruled out and directly
    /// before posting, allowing Application to install exact delivery
    /// correlation without reopening a cancelled gesture.
    nonisolated func replayConsumedPointerEvent(
        _ replay: PointerEventReplay,
        authorization: EventPostReplayAuthorization?,
        prepareHostDelivery:
            @Sendable (PointerEventReplay) -> Void
    ) -> PointerEventReplayResult

    /// Enqueues an already-consumed event for semantic processing without
    /// posting a second physical key.
    nonisolated func emitConsumedEvents(_ events: [KeystrokeEvent])

    /// Sets a cheap synchronous decision used by the event tap to pass through,
    /// emit, or consume key events.
    /// The handler must not perform AX work or other blocking calls.
    func setEventDispositionProvider(
        _ provider: @escaping @Sendable (
            KeyboardEventCapture
        ) -> KeystrokeEventDisposition
    ) async

    /// Sets a pre-delivery pointer-down decision. The callback runs on the
    /// event-tap thread and must remain lock-only and non-blocking. It may hold
    /// the click behind previously consumed input by returning `.consume`.
    func setPointerEventDispositionProvider(
        _ provider: @escaping @Sendable (PointerEventReplay) -> PointerEventDisposition
    ) async
}

public extension KeystrokeEventSource {
    func events() async -> AsyncStream<KeystrokeEvent> {
        let physicalInputStream = await physicalInputEvents()
        return AsyncStream { continuation in
            let forwardingTask = Task {
                for await event in physicalInputStream {
                    guard !Task.isCancelled else { break }
                    if case .keyboard(let keystroke) = event {
                        continuation.yield(keystroke)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                forwardingTask.cancel()
            }
        }
    }

    func pointerEvents() async -> AsyncStream<PointerEventObservation> {
        let physicalInputStream = await physicalInputEvents()
        return AsyncStream { continuation in
            let forwardingTask = Task {
                for await event in physicalInputStream {
                    guard !Task.isCancelled else { break }
                    if case .pointer(let observation) = event {
                        continuation.yield(observation)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                forwardingTask.cancel()
            }
        }
    }
}
