import Foundation

private final class OrderedPhysicalInputFanout: @unchecked Sendable {
    private let emissionLock = NSLock()
    private let listenersLock = NSLock()
    private var continuations:
        [UUID: AsyncStream<PhysicalInputEvent>.Continuation] = [:]
    private var nextPointerSequence: UInt64 = 1
    private var nextPointerGestureIdentifier: UInt64 = 1
    private var activePointerGestureIdentifier: UInt64?
    /// Keeps post-recovery drag/up packets attached to the gesture that already
    /// received a cancellation terminal, so they cannot reopen it as gesture 0.
    private var cancelledActivePointerGestureIdentifier:
        UInt64?
    private var cancelledPointerGestureIdentifiers:
        Set<UInt64> = []
    private let eventPostAuthorization: EventPostAuthorizationState

    init(eventPostAuthorization: EventPostAuthorizationState) {
        self.eventPostAuthorization = eventPostAuthorization
    }

    func add(
        id: UUID,
        continuation: AsyncStream<PhysicalInputEvent>.Continuation
    ) {
        listenersLock.lock()
        continuations[id] = continuation
        listenersLock.unlock()
    }

    func remove(id: UUID) {
        listenersLock.lock()
        continuations.removeValue(forKey: id)
        listenersLock.unlock()
    }

    func yieldKeyboard(_ event: KeystrokeEvent) {
        emissionLock.lock()
        publishLocked(.keyboard(event))
        emissionLock.unlock()
    }

    func yieldKeyboard(_ events: [KeystrokeEvent]) {
        guard !events.isEmpty else { return }
        emissionLock.lock()
        for event in events {
            publishLocked(.keyboard(event))
        }
        emissionLock.unlock()
    }

    func yieldPointer(_ event: PointerEventObservation) {
        // Scroll invalidation is handled synchronously by the disposition
        // provider, while Application's coalesced viewport monitor owns the
        // post-host surface refresh. Publishing every wheel packet here would
        // create an unbounded duplicate stream that Runtime intentionally
        // discards.
        guard event.phase != .scroll else { return }
        emissionLock.lock()
        publishPointerObservationLocked(event)
        emissionLock.unlock()
    }

    func yieldEventPostAccessChange(
        _ change: EventPostAccessChange
    ) {
        emissionLock.lock()
        publishLocked(.eventPostAccessChanged(change))
        emissionLock.unlock()
    }

    /// Freezes pointer order and gesture ownership before Application can
    /// defer the raw event behind an earlier physical-input transaction.
    func orderCapturedPointerReplay(
        _ replay: PointerEventReplay
    ) -> PointerEventReplay {
        guard replay.phase != .scroll,
              replay.sequence == 0 else {
            return replay
        }
        emissionLock.lock()
        let orderedReplay =
            orderPointerReplayLocked(replay)
        emissionLock.unlock()
        return orderedReplay
    }

    func cancelPointerCapture(
        reason: PointerCaptureCancellationReason,
        focusBoundaryCut:
            HostFocusBoundaryCaptureFence.Snapshot
    ) {
        emissionLock.lock()
        let gestureIdentifier =
            activePointerGestureIdentifier
        let cancellation =
            PointerCaptureCancellationObservation(
                sequence: nextPointerSequence,
                gestureIdentifier: gestureIdentifier,
                focusBoundaryCut: focusBoundaryCut,
                reason: reason
            )
        nextPointerSequence &+= 1
        activePointerGestureIdentifier = nil
        if let gestureIdentifier {
            cancelledActivePointerGestureIdentifier =
                gestureIdentifier
            cancelledPointerGestureIdentifiers.insert(
                gestureIdentifier
            )
        }
        publishLocked(
            .pointerCaptureCancelled(cancellation)
        )
        emissionLock.unlock()
    }

    func replayKeyboard(
        _ deliveries: [KeyboardEventReplayDelivery],
        authorization: EventPostReplayAuthorization?
    ) -> KeyboardEventReplayResult {
        guard !deliveries.isEmpty else { return .posted }
        emissionLock.lock()
        defer { emissionLock.unlock() }

        guard let authorization else {
            terminalizeDeniedKeyboardReplay(deliveries)
            return .discardedPostAccessDenied
        }

        var preparedReplays: [PreparedKeyboardEventReplay] = []
        preparedReplays.reserveCapacity(deliveries.count)
        var preparationSucceeded = true
        for delivery in deliveries {
            guard let prepared = KeyboardEventReplayer.prepare(delivery) else {
                preparationSucceeded = false
                break
            }
            preparedReplays.append(prepared)
        }

        let result = eventPostAuthorization.withAuthorizedReplay(
            authorization
        ) {
            guard preparationSucceeded else {
                return KeyboardEventReplayResult.failed
            }

            // Every flattened event in the batch is valid before the first
            // post. Publish only semantic key-downs that Application attached.
            for (prepared, delivery) in zip(preparedReplays, deliveries) {
                prepared.post()
                HostTextMutationCaptureFence.recordHostDeliveryDispatched(
                    generation: delivery.hostTextMutationGeneration,
                    for: delivery.replay.targetProcessIdentifier
                )
                if delivery.hostTextMutationGeneration != nil,
                   delivery.semanticKeyDownToEmit == nil {
                    HostTextMutationCaptureFence.recordRuntimeResolution(
                        generation: delivery.hostTextMutationGeneration,
                        for: delivery.replay.targetProcessIdentifier
                    )
                }
                if let semanticKeyDown = delivery.semanticKeyDownToEmit {
                    publishLocked(
                        .keyboard(semanticKeyDown)
                    )
                }
            }
            return KeyboardEventReplayResult.posted
        }
        guard let result else {
            terminalizeDeniedKeyboardReplay(deliveries)
            return .discardedPostAccessDenied
        }
        return result
    }

    func replayPointer(
        _ replay: PointerEventReplay,
        authorization: EventPostReplayAuthorization?,
        prepareHostDelivery:
            @Sendable (PointerEventReplay) -> Void
    ) -> PointerEventReplayResult {
        emissionLock.lock()
        defer { emissionLock.unlock() }
        let orderedReplay: PointerEventReplay
        if replay.phase != .scroll,
           replay.sequence == 0 {
            orderedReplay =
                orderPointerReplayLocked(replay)
        } else {
            orderedReplay = replay
        }
        if orderedReplay.gestureIdentifier != 0,
           cancelledPointerGestureIdentifiers.contains(
                orderedReplay.gestureIdentifier
           ) {
            // The physical gesture lost capture before its terminal event.
            // Draining retained work as success prevents ordered-input recovery
            // from reposting an orphan down or drag after cancellation.
            return .discardedCancelledGesture
        }
        guard let authorization else {
            return .discardedPostAccessDenied
        }
        let result = eventPostAuthorization.withAuthorizedReplay(
            authorization
        ) {
            prepareHostDelivery(orderedReplay)
            guard KeyboardEventReplayer.post(orderedReplay) else {
                return PointerEventReplayResult.failed
            }
            if orderedReplay.phase != .scroll {
                publishPointerObservationLocked(
                    orderedReplay.observation
                )
            }
            return PointerEventReplayResult.posted
        }
        return result ?? .discardedPostAccessDenied
    }

    private func terminalizeDeniedKeyboardReplay(
        _ deliveries: [KeyboardEventReplayDelivery]
    ) {
        for delivery in deliveries {
            HostTextMutationCaptureFence
                .recordTerminalReplayDiscard(
                    generation:
                        delivery.hostTextMutationGeneration,
                    for:
                        delivery.replay.targetProcessIdentifier
                )
        }
    }

    private func orderPointerReplayLocked(
        _ replay: PointerEventReplay
    ) -> PointerEventReplay {
        let sequence = nextPointerSequence
        nextPointerSequence &+= 1
        return replay.ordered(
            sequence: sequence,
            gestureIdentifier:
                capturePointerGestureIdentifierLocked(
                    for: replay.phase
                )
        )
    }

    private func publishPointerObservationLocked(
        _ event: PointerEventObservation
    ) {
        let orderedEvent: PointerEventObservation
        if event.sequence == 0 {
            let sequence = nextPointerSequence
            nextPointerSequence &+= 1
            orderedEvent = event.ordered(
                sequence: sequence,
                gestureIdentifier:
                    capturePointerGestureIdentifierLocked(
                        for: event.phase
                    )
            )
        } else {
            orderedEvent = event
        }
        guard orderedEvent.gestureIdentifier == 0 ||
                !cancelledPointerGestureIdentifiers
                    .contains(
                        orderedEvent.gestureIdentifier
                    ) else {
            return
        }
        publishLocked(.pointer(orderedEvent))
    }

    private func capturePointerGestureIdentifierLocked(
        for phase: PointerEventPhase
    ) -> UInt64 {
        switch phase {
        case .down:
            let gestureIdentifier =
                nextPointerGestureIdentifier
            nextPointerGestureIdentifier &+= 1
            cancelledActivePointerGestureIdentifier = nil
            activePointerGestureIdentifier =
                gestureIdentifier
            return gestureIdentifier
        case .dragged:
            return activePointerGestureIdentifier ??
                cancelledActivePointerGestureIdentifier ??
                0
        case .up:
            let gestureIdentifier =
                activePointerGestureIdentifier ??
                cancelledActivePointerGestureIdentifier ??
                0
            activePointerGestureIdentifier = nil
            cancelledActivePointerGestureIdentifier = nil
            return gestureIdentifier
        case .scroll:
            return 0
        }
    }

    private func publishLocked(_ event: PhysicalInputEvent) {
        listenersLock.lock()
        let listeners = Array(continuations.values)
        listenersLock.unlock()
        for continuation in listeners {
            continuation.yield(event)
        }
    }

    func finishAll() {
        emissionLock.lock()
        activePointerGestureIdentifier = nil
        cancelledActivePointerGestureIdentifier = nil
        cancelledPointerGestureIdentifiers.removeAll()
        listenersLock.lock()
        let listeners = Array(continuations.values)
        continuations.removeAll()
        listenersLock.unlock()
        for continuation in listeners {
            continuation.finish()
        }
        emissionLock.unlock()
    }
}

/// Owns the physical-input event tap and distributes one ordered event stream.
public actor InputMonitor: KeystrokeEventSource {

    private enum LifecycleState: Sendable {
        case idle
        case running
    }

    // MARK: - Properties

    /// Lifecycle state of the monitor. Used to prevent multiple start/stop calls.
    private var state: LifecycleState = .idle

    /// The CoreGraphics event-tap bridge.
    private var tapBridge: InputTapBridge?

    /// InputMonitor outlives individual event taps. Retaining the tracker here
    /// preserves a held key's gesture identity when the tap is recreated.
    private let keyboardGestureTracker = KeyboardGestureTracker()

    private let eventPostAuthorization: EventPostAuthorizationState

    /// Lock-backed bridge from the serial event-tap callback into AsyncStream.
    /// Yielding directly preserves the exact callback order without creating a
    /// separately scheduled task for every physical key.
    private let physicalInputFanout: OrderedPhysicalInputFanout

    /// Cheap synchronous event decision. Must not perform AX work or other
    /// blocking calls.
    private var eventDispositionProvider:
        (@Sendable (KeyboardEventCapture) -> KeystrokeEventDisposition)?
    private var pointerEventDispositionProvider:
        (@Sendable (PointerEventReplay) -> PointerEventDisposition)?

    // MARK: - Initialization

    public init() {
        let eventPostAuthorization =
            EventPostAuthorizationState()
        self.eventPostAuthorization =
            eventPostAuthorization
        self.physicalInputFanout =
            OrderedPhysicalInputFanout(
                eventPostAuthorization:
                    eventPostAuthorization
            )
    }

    init(eventPostAuthorization: EventPostAuthorizationState) {
        self.eventPostAuthorization = eventPostAuthorization
        self.physicalInputFanout = OrderedPhysicalInputFanout(
            eventPostAuthorization: eventPostAuthorization
        )
    }

    // MARK: - Public API

    /// Starts physical-input monitoring.
    ///
    /// This method is `nonisolated` so it can be called from any context without blocking,
    /// but it immediately hops into the actor's isolated `_start()` to perform the work.
    ///
    /// - Throws: `InputMonitorError` if the monitor is already running.
    nonisolated public func start() async throws {
        try await _start()
    }
    /// Internal isolated implementation of the start logic.
    private func _start() async throws {
        guard state == .idle else {
            throw InputMonitorError.alreadyRunning
        }

        let bridge = InputTapBridge(
            keyboardGestureTracker: keyboardGestureTracker,
            eventPostAuthorization: eventPostAuthorization
        )

        eventPostAuthorization.startMonitoring {
            [weak physicalInputFanout] change in
            physicalInputFanout?.yieldEventPostAccessChange(
                change
            )
        }

        bridge.onEvent = { [physicalInputFanout] event in
            physicalInputFanout.yieldKeyboard(event)
            return true
        }
        bridge.onPointerEvent = {
            [physicalInputFanout] event in
            physicalInputFanout.yieldPointer(event)
            return true
        }
        bridge.pointerEventOrderer = {
            [physicalInputFanout] replay in
            physicalInputFanout
                .orderCapturedPointerReplay(replay)
        }
        bridge.onPointerCaptureCancellation = {
            [physicalInputFanout] reason, focusBoundaryCut in
            physicalInputFanout.cancelPointerCapture(
                reason: reason,
                focusBoundaryCut: focusBoundaryCut
            )
        }

        bridge.eventDispositionProvider = eventDispositionProvider
        bridge.pointerEventDispositionProvider = pointerEventDispositionProvider

        do {
            try bridge.start()
        } catch {
            eventPostAuthorization.stopMonitoring()
            throw error
        }
        self.tapBridge = bridge
        state = .running
    }
    /// Stops physical-input monitoring and closes all active event streams.
    @discardableResult
    nonisolated public func stop() async -> Bool {
        await _stop()
    }

    nonisolated public func eventPostAccessStatus()
        -> EventPostAccessStatus
    {
        eventPostAuthorization.eventPostAccessStatus()
    }

    nonisolated public func acquireEventPostReplayAuthorization()
        -> EventPostReplayAuthorization?
    {
        eventPostAuthorization.acquireReplayAuthorization()
    }

    nonisolated public func replayConsumedKeyboardEvents(
        _ deliveries: [KeyboardEventReplayDelivery],
        authorization: EventPostReplayAuthorization?
    ) -> KeyboardEventReplayResult {
        defer { authorization?.finish() }
        guard !deliveries.isEmpty else { return .posted }
        return physicalInputFanout.replayKeyboard(
            deliveries,
            authorization: authorization
        )
    }

    nonisolated public func replayConsumedPointerEvent(
        _ replay: PointerEventReplay,
        authorization: EventPostReplayAuthorization?,
        prepareHostDelivery:
            @Sendable (PointerEventReplay) -> Void
    ) -> PointerEventReplayResult {
        defer { authorization?.finish() }
        return physicalInputFanout.replayPointer(
            replay,
            authorization: authorization,
            prepareHostDelivery:
                prepareHostDelivery
        )
    }

    nonisolated public func emitConsumedEvents(_ events: [KeystrokeEvent]) {
        physicalInputFanout.yieldKeyboard(events)
    }

    /// Internal isolated implementation of the stop logic.
    private func _stop() async -> Bool {
        guard state == .running else { return true }

        eventPostAuthorization.endCaptureSession()
        guard tapBridge?.stop() != false else {
            return false
        }
        tapBridge = nil
        eventPostAuthorization.stopMonitoring()

        // Notify all active observers that the stream is closing.
        physicalInputFanout.finishAll()

        state = .idle
        return true
    }

    public func setEventDispositionProvider(
        _ provider: @escaping @Sendable (
            KeyboardEventCapture
        ) -> KeystrokeEventDisposition
    ) {
        self.eventDispositionProvider = provider
        tapBridge?.eventDispositionProvider = provider
    }

    public func setPointerEventDispositionProvider(
        _ provider: @escaping @Sendable (PointerEventReplay) -> PointerEventDisposition
    ) {
        pointerEventDispositionProvider = provider
        tapBridge?.pointerEventDispositionProvider = provider
    }

    /// Returns the authoritative asynchronous physical-input stream. Each call
    /// registers synchronously inside actor isolation so no callback can fire
    /// between stream construction and listener registration.
    public func physicalInputEvents()
        async -> AsyncStream<PhysicalInputEvent>
    {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: PhysicalInputEvent.self
        )

        physicalInputFanout.add(
            id: id,
            continuation: continuation
        )
        continuation.onTermination = {
            [physicalInputFanout] _ in
            physicalInputFanout.remove(id: id)
        }

        return stream
    }

}
