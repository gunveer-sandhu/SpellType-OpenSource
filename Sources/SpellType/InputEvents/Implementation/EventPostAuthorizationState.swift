import ApplicationServices
import Darwin
import Dispatch
import Foundation

/// A process-wide event-posting access transition observed by the low-level
/// input source. Revocation is authoritative for the current capture session;
/// restoration only means a fresh session may be started after Runtime has
/// reset retained input.
public enum EventPostAccessChange: Equatable, Sendable {
    case revoked(EventPostAccessRevocationReason)
    case restorationAvailable
}

public enum EventPostAccessRevocationReason: String, Equatable, Sendable {
    case systemAccessDenied
    case processImageChanged
}

/// Typed result used at capture startup and by Application's suspended-input
/// recovery poll. A changed process image is not a permission prompt: the
/// current process must terminate because it can no longer prove the identity
/// macOS authorized.
public enum EventPostAccessStatus: Equatable, Sendable {
    case available
    case denied(EventPostAccessRevocationReason)
}

public final class EventPostReplayAuthorization: @unchecked Sendable {
    private let owner: EventPostAuthorizationState
    fileprivate let stateIdentifier: UUID
    fileprivate let captureSessionGeneration: UInt64
    fileprivate let commitLease: EventPostAuthorizationCommitLease

    fileprivate init(
        owner: EventPostAuthorizationState,
        stateIdentifier: UUID,
        captureSessionGeneration: UInt64,
        commitLease: EventPostAuthorizationCommitLease
    ) {
        self.owner = owner
        self.stateIdentifier = stateIdentifier
        self.captureSessionGeneration = captureSessionGeneration
        self.commitLease = commitLease
    }

    func finish() {
        commitLease.finish()
    }

    deinit {
        commitLease.finish()
    }
}

/// Reader/writer admission around capture decisions, replay commits, and
/// authorization transitions. Readers never hold this condition's own lock
/// while entering Runtime or posting events, so the ordering is
/// authorization-admission -> Runtime gate -> input fanout -> state lock.
private final class EventPostAuthorizationCommitGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var activeCommitCount = 0
    private var exclusiveWaiterCount = 0
    private var exclusiveIsActive = false

    func beginCommit() -> EventPostAuthorizationCommitLease {
        condition.lock()
        while exclusiveIsActive || exclusiveWaiterCount > 0 {
            condition.wait()
        }
        activeCommitCount += 1
        condition.unlock()
        return EventPostAuthorizationCommitLease(gate: self)
    }

    func withExclusive<Result>(_ operation: () -> Result) -> Result {
        condition.lock()
        exclusiveWaiterCount += 1
        while exclusiveIsActive || activeCommitCount > 0 {
            condition.wait()
        }
        exclusiveWaiterCount -= 1
        exclusiveIsActive = true
        condition.unlock()

        let result = operation()

        condition.lock()
        exclusiveIsActive = false
        condition.broadcast()
        condition.unlock()
        return result
    }

    fileprivate func endCommit() {
        condition.lock()
        precondition(activeCommitCount > 0)
        activeCommitCount -= 1
        if activeCommitCount == 0 {
            condition.broadcast()
        }
        condition.unlock()
    }
}

private final class EventPostAuthorizationCommitLease: @unchecked Sendable {
    private let lock = NSLock()
    private let gate: EventPostAuthorizationCommitGate
    private var isFinished = false

    init(gate: EventPostAuthorizationCommitGate) {
        self.gate = gate
    }

    func withActive<Result>(_ operation: () -> Result) -> Result? {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return nil }
        return operation()
    }

    func finish() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        lock.unlock()
        gate.endCommit()
    }
}

/// Lock-backed authorization shared by the event-tap callback and replay
/// queue. `captureIsAuthorized()` never performs a TCC query: it reads cached
/// access and compares two warm filesystem identities. The slower system
/// preflight runs at startup, on the background timer, and immediately before
/// replay.
final class EventPostAuthorizationState: @unchecked Sendable {
    typealias AccessPreflight = @Sendable () -> Bool
    typealias ProcessImageValidator = @Sendable () -> Bool

    private static let refreshInterval: DispatchTimeInterval = .seconds(1)

    private let lock = NSLock()
    private let commitGate = EventPostAuthorizationCommitGate()
    /// TCC preflight can take milliseconds. Serialize those evaluations without
    /// holding `lock`, which is read by the event-tap callback.
    private let evaluationLock = NSLock()
    private let monitorQueue = DispatchQueue(
        label: "com.spelltype.event-post-access",
        qos: .utility
    )
    private let accessPreflight: AccessPreflight
    private let processImageValidator: ProcessImageValidator
    private let watchedPaths: [String]
    private let stateIdentifier = UUID()

    private var systemAccessAvailable: Bool?
    /// Once revoked, one capture lifetime stays fail-open even if the system
    /// permission rebounds. Runtime must reset and start a fresh tap before
    /// consumption is authorized again.
    private var captureSessionRevoked = true
    private var captureSessionGeneration: UInt64 = 0
    /// Replacing either the executable or CodeResources is irreversible for
    /// this process lifetime. A later TCC success must never downgrade it.
    private var processImageWasChanged = false
    private var currentRevocationReason:
        EventPostAccessRevocationReason?
    private var changeHandler:
        (@Sendable (EventPostAccessChange) -> Void)?
    private var monitorTimer: DispatchSourceTimer?
    private var fileSystemSources: [DispatchSourceFileSystemObject] = []
    private var isMonitoring = false
    private var monitorGeneration: UInt64 = 0

    convenience init() {
        let processImage = ProcessImageIdentity.current()
        self.init(
            accessPreflight: {
                CGPreflightPostEventAccess()
            },
            processImageValidator: {
                processImage?.matchesCurrentFiles() == true
            },
            watchedPaths: processImage?.watchedPaths ?? []
        )
    }

    init(
        accessPreflight: @escaping AccessPreflight,
        processImageValidator:
            @escaping ProcessImageValidator = { true },
        watchedPaths: [String] = []
    ) {
        self.accessPreflight = accessPreflight
        self.processImageValidator = processImageValidator
        self.watchedPaths = Array(Set(watchedPaths)).sorted()
    }

    deinit {
        stopMonitoring()
    }

    /// Starts a new capture lifetime only after both the process image and TCC
    /// post access have been proven synchronously off the event-tap thread.
    func beginCaptureSession() -> EventPostAccessStatus {
        let generation = commitGate.withExclusive {
            lock.lock()
            captureSessionGeneration = nextGeneration(
                captureSessionGeneration
            )
            let generation = captureSessionGeneration
            captureSessionRevoked = true
            lock.unlock()
            return generation
        }

        evaluationLock.lock()
        let evaluation = evaluateSystemAvailability()
        let result: EventPostAccessStatus = commitGate.withExclusive {
            let result: EventPostAccessStatus
            lock.lock()
            if captureSessionGeneration != generation {
                result = captureStatusLocked()
            } else {
                switch effectiveStatusLocked(for: evaluation) {
                case .available:
                    systemAccessAvailable = true
                    captureSessionRevoked = false
                    currentRevocationReason = nil
                    result = .available
                case .denied(let reason):
                    _ = applyDenialLocked(reason, notify: false)
                    result = .denied(reason)
                }
            }
            lock.unlock()
            return result
        }
        evaluationLock.unlock()
        return result
    }

    /// Invalidates every replay authorization from the ending tap lifetime.
    /// This happens before shutdown waits so an old replay cannot finish under
    /// a replacement capture session.
    func endCaptureSession() {
        commitGate.withExclusive {
            lock.lock()
            captureSessionGeneration = nextGeneration(
                captureSessionGeneration
            )
            captureSessionRevoked = true
            lock.unlock()
        }
    }

    /// Hot-path decision used before invoking any disposition provider. The
    /// file identity checks are warm `lstat` calls; there is no TCC IPC here.
    func captureIsAuthorized() -> Bool {
        guard processImageValidator() else {
            applyProcessImageRevocation(notify: true)
            return false
        }

        lock.lock()
        let isAuthorized =
            systemAccessAvailable == true &&
            !captureSessionRevoked
        lock.unlock()
        return isAuthorized
    }

    /// Executes a disposition provider only while capture is authorized. This
    /// ordering is the core fail-open invariant: a denied callback cannot
    /// mutate Runtime into retaining an event that the process cannot replay.
    func authorizedCaptureDecision<Result>(
        _ decision: () -> Result
    ) -> Result? {
        guard processImageValidator() else {
            applyProcessImageRevocation(notify: true)
            return nil
        }
        let commitLease = commitGate.beginCommit()
        guard processImageValidator() else {
            commitLease.finish()
            applyProcessImageRevocation(notify: true)
            return nil
        }
        defer { commitLease.finish() }
        lock.lock()
        let isAuthorized =
            systemAccessAvailable == true &&
            !captureSessionRevoked &&
            !processImageWasChanged
        lock.unlock()
        guard isAuthorized else { return nil }
        return decision()
    }

    /// Performs the only slow replay proof. Callers acquire this before taking
    /// the fanout ordering lock so a delayed TCC response cannot stall the
    /// event-tap callback's pass-through path.
    func acquireReplayAuthorization()
        -> EventPostReplayAuthorization?
    {
        guard let generation = authorizeReplayGeneration() else {
            return nil
        }
        return EventPostReplayAuthorization(
            owner: self,
            stateIdentifier: stateIdentifier,
            captureSessionGeneration: generation.generation,
            commitLease: generation.commitLease
        )
    }

    /// Cheap final validation plus physical commit. Holding the state lock
    /// across `commit` makes capture-session replacement/revocation linearize
    /// before or after the complete post batch. No slow TCC work runs here.
    func withAuthorizedReplay<Result>(
        _ authorization: EventPostReplayAuthorization,
        commit: () -> Result
    ) -> Result? {
        authorization.commitLease.withActive {
            let result: Result?
            lock.lock()
            if authorization.stateIdentifier != stateIdentifier ||
                authorization.captureSessionGeneration !=
                    captureSessionGeneration ||
                captureSessionRevoked ||
                systemAccessAvailable != true ||
                processImageWasChanged {
                result = nil
            } else {
                result = commit()
            }
            lock.unlock()
            return result
        } ?? nil
    }

    /// Background, typed proof for Application recovery while no tap is
    /// running. It never authorizes capture by itself.
    func eventPostAccessStatus() -> EventPostAccessStatus {
        let generation = captureGenerationSnapshot()
        evaluationLock.lock()
        let evaluation = evaluateSystemAvailability()
        let result = applyRefreshEvaluation(
            evaluation,
            requiredGeneration: generation,
            notify: true
        )
        evaluationLock.unlock()
        return result
    }

    func startMonitoring(
        onChange: @escaping @Sendable (
            EventPostAccessChange
        ) -> Void
    ) {
        lock.lock()
        if isMonitoring {
            changeHandler = onChange
            lock.unlock()
            return
        }
        monitorGeneration = nextGeneration(monitorGeneration)
        let startingGeneration = monitorGeneration
        isMonitoring = true
        changeHandler = onChange
        lock.unlock()

        let timer = DispatchSource.makeTimerSource(
            queue: monitorQueue
        )
        timer.schedule(
            deadline: .now() + Self.refreshInterval,
            repeating: Self.refreshInterval,
            leeway: .milliseconds(100)
        )
        timer.setEventHandler { [weak self] in
            guard self?.monitorIsCurrent(
                generation: startingGeneration
            ) == true else {
                return
            }
            self?.refreshSystemAvailability()
        }

        let sources = watchedPaths.compactMap(
            { path in
                makeFileSystemSource(
                    path: path,
                    monitorGeneration: startingGeneration
                )
            }
        )

        // Sources must be resumed before another thread can cancel them.
        // This also keeps an interrupted start from releasing suspended
        // Dispatch sources.
        for source in sources {
            source.resume()
        }
        timer.resume()

        lock.lock()
        guard isMonitoring,
              monitorGeneration == startingGeneration else {
            lock.unlock()
            timer.cancel()
            for source in sources {
                source.cancel()
            }
            return
        }
        monitorTimer = timer
        fileSystemSources = sources
        lock.unlock()
    }

    func stopMonitoring() {
        endCaptureSession()
        lock.lock()
        guard isMonitoring else {
            lock.unlock()
            return
        }
        isMonitoring = false
        monitorGeneration = nextGeneration(monitorGeneration)
        changeHandler = nil
        let timer = monitorTimer
        monitorTimer = nil
        let sources = fileSystemSources
        fileSystemSources.removeAll()
        lock.unlock()

        timer?.cancel()
        for source in sources {
            source.cancel()
        }
    }

    /// Deterministic refresh hook for the focused safety tests.
    func refreshSystemAvailability() {
        let generation = captureGenerationSnapshot()
        evaluationLock.lock()
        let evaluation = evaluateSystemAvailability()
        _ = applyRefreshEvaluation(
            evaluation,
            requiredGeneration: generation,
            notify: true
        )
        evaluationLock.unlock()
    }

    private func evaluateSystemAvailability() -> EventPostAccessStatus {
        guard processImageValidator() else {
            return .denied(.processImageChanged)
        }
        return accessPreflight()
            ? .available
            : .denied(.systemAccessDenied)
    }

    private func authorizeReplayGeneration() -> (
        generation: UInt64,
        commitLease: EventPostAuthorizationCommitLease
    )? {
        let generation: UInt64
        lock.lock()
        guard !captureSessionRevoked,
              systemAccessAvailable == true,
              !processImageWasChanged else {
            lock.unlock()
            return nil
        }
        generation = captureSessionGeneration
        lock.unlock()

        evaluationLock.lock()
        let evaluation = evaluateSystemAvailability()
        if case .denied(let reason) = evaluation {
            let notification: PendingNotification? =
                commitGate.withExclusive {
                    lock.lock()
                    let notification: PendingNotification?
                    if captureSessionGeneration == generation ||
                        reason == .processImageChanged {
                        notification = applyDenialLocked(
                            reason,
                            notify: true
                        )
                    } else {
                        notification = nil
                    }
                    lock.unlock()
                    return notification
                }
            evaluationLock.unlock()
            dispatch(notification)
            return nil
        }

        let commitLease = commitGate.beginCommit()
        guard processImageValidator() else {
            commitLease.finish()
            let notification: PendingNotification? =
                commitGate.withExclusive {
                    lock.lock()
                    let notification = applyDenialLocked(
                        .processImageChanged,
                        notify: true
                    )
                    lock.unlock()
                    return notification
                }
            evaluationLock.unlock()
            dispatch(notification)
            return nil
        }
        let authorized: Bool
        lock.lock()
        if captureSessionGeneration != generation {
            authorized = false
        } else {
            switch effectiveStatusLocked(for: evaluation) {
            case .available:
                systemAccessAvailable = true
                authorized = !captureSessionRevoked
            case .denied:
                authorized = false
            }
        }
        lock.unlock()
        evaluationLock.unlock()
        guard authorized else {
            commitLease.finish()
            return nil
        }
        return (generation, commitLease)
    }

    private func applyRefreshEvaluation(
        _ evaluation: EventPostAccessStatus,
        requiredGeneration: UInt64,
        notify: Bool
    ) -> EventPostAccessStatus {
        let outcome: (
            result: EventPostAccessStatus,
            notification: PendingNotification?
        ) = commitGate.withExclusive {
            var notification: PendingNotification?
            let result: EventPostAccessStatus
            lock.lock()
            if captureSessionGeneration != requiredGeneration {
                if evaluation == .denied(.processImageChanged) {
                    notification = applyDenialLocked(
                        .processImageChanged,
                        notify: notify
                    )
                    result = .denied(.processImageChanged)
                } else {
                    result = processImageWasChanged
                        ? .denied(.processImageChanged)
                        : .denied(.systemAccessDenied)
                }
            } else {
                switch effectiveStatusLocked(for: evaluation) {
                case .available:
                    let previousAvailability = systemAccessAvailable
                    systemAccessAvailable = true
                    if notify,
                       previousAvailability != true,
                       !processImageWasChanged {
                        notification = pendingNotificationLocked(
                            .restorationAvailable
                        )
                    }
                    result = .available
                case .denied(let reason):
                    notification = applyDenialLocked(
                        reason,
                        notify: notify
                    )
                    result = .denied(reason)
                }
            }
            lock.unlock()
            return (result, notification)
        }
        dispatch(outcome.notification)
        return outcome.result
    }

    private func applyProcessImageRevocation(notify: Bool) {
        let notification: PendingNotification? =
            commitGate.withExclusive {
                lock.lock()
                let notification = applyDenialLocked(
                    .processImageChanged,
                    notify: notify
                )
                lock.unlock()
                return notification
            }
        dispatch(notification)
    }

    private func effectiveStatusLocked(
        for evaluation: EventPostAccessStatus
    ) -> EventPostAccessStatus {
        if processImageWasChanged {
            return .denied(.processImageChanged)
        }
        return evaluation
    }

    private func captureStatusLocked() -> EventPostAccessStatus {
        if processImageWasChanged {
            return .denied(.processImageChanged)
        }
        if systemAccessAvailable == true,
           !captureSessionRevoked {
            return .available
        }
        return .denied(
            currentRevocationReason ?? .systemAccessDenied
        )
    }

    private func applyDenialLocked(
        _ reason: EventPostAccessRevocationReason,
        notify: Bool
    ) -> PendingNotification? {
        let effectiveReason: EventPostAccessRevocationReason
        if processImageWasChanged || reason == .processImageChanged {
            processImageWasChanged = true
            effectiveReason = .processImageChanged
        } else {
            effectiveReason = reason
        }
        let shouldAdvanceGeneration =
            !captureSessionRevoked ||
            currentRevocationReason != effectiveReason
        let shouldNotify =
            notify &&
            (systemAccessAvailable != false ||
             currentRevocationReason != effectiveReason)
        systemAccessAvailable = false
        captureSessionRevoked = true
        currentRevocationReason = effectiveReason
        if shouldAdvanceGeneration {
            captureSessionGeneration = nextGeneration(
                captureSessionGeneration
            )
        }
        guard shouldNotify else { return nil }
        return pendingNotificationLocked(
            .revoked(effectiveReason)
        )
    }

    private struct PendingNotification {
        let transition: EventPostAccessChange
        let handler:
            @Sendable (EventPostAccessChange) -> Void
        let monitorGeneration: UInt64
    }

    private func pendingNotificationLocked(
        _ transition: EventPostAccessChange
    ) -> PendingNotification? {
        guard let handler = changeHandler else { return nil }
        return PendingNotification(
            transition: transition,
            handler: handler,
            monitorGeneration: monitorGeneration
        )
    }

    private func dispatch(_ notification: PendingNotification?) {
        guard let notification else { return }
        monitorQueue.async { [weak self] in
            guard self?.handlerIsCurrent(
                generation: notification.monitorGeneration
            ) == true else {
                return
            }
            notification.handler(notification.transition)
        }
    }

    private func captureGenerationSnapshot() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return captureSessionGeneration
    }

    private func nextGeneration(_ current: UInt64) -> UInt64 {
        let advanced = current &+ 1
        return advanced == 0 ? 1 : advanced
    }

    private func handlerIsCurrent(generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isMonitoring && monitorGeneration == generation
    }

    private func monitorIsCurrent(generation: UInt64) -> Bool {
        handlerIsCurrent(generation: generation)
    }

    private func makeFileSystemSource(
        path: String,
        monitorGeneration: UInt64
    ) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [
                .write,
                .delete,
                .rename,
                .attrib,
                .extend,
                .link,
                .revoke,
            ],
            queue: monitorQueue
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.monitorIsCurrent(
                generation: monitorGeneration
            ) else {
                return
            }
            guard self.processImageValidator() else {
                self.applyProcessImageRevocation(notify: true)
                return
            }
            self.refreshSystemAvailability()
        }
        source.setCancelHandler {
            close(descriptor)
        }
        return source
    }
}

private struct ProcessImageIdentity: Sendable {
    let executablePath: String
    let executableIdentity: FileSystemIdentity
    let codeResourcesPath: String
    let codeResourcesIdentity: FileSystemIdentity

    static func current() -> ProcessImageIdentity? {
        guard let executableURL = Bundle.main.executableURL else {
            return nil
        }
        let executablePath = executableURL.path
        let codeResourcesPath = Bundle.main.bundleURL
            .appendingPathComponent("Contents/_CodeSignature/CodeResources")
            .path
        let executableIdentity = FileSystemIdentity.capture(
            path: executablePath
        )
        let codeResourcesIdentity = FileSystemIdentity.capture(
            path: codeResourcesPath
        )
        guard case .present = executableIdentity,
              case .present = codeResourcesIdentity else {
            return nil
        }
        return ProcessImageIdentity(
            executablePath: executablePath,
            executableIdentity: executableIdentity,
            codeResourcesPath: codeResourcesPath,
            codeResourcesIdentity: codeResourcesIdentity
        )
    }

    var watchedPaths: [String] {
        [
            executablePath,
            URL(fileURLWithPath: executablePath)
                .deletingLastPathComponent().path,
            codeResourcesPath,
            URL(fileURLWithPath: codeResourcesPath)
                .deletingLastPathComponent().path,
        ]
    }

    func matchesCurrentFiles() -> Bool {
        FileSystemIdentity.capture(path: executablePath) ==
            executableIdentity &&
        FileSystemIdentity.capture(path: codeResourcesPath) ==
            codeResourcesIdentity
    }
}

private enum FileSystemIdentity: Equatable, Sendable {
    case missing
    case present(
        device: UInt64,
        inode: UInt64,
        size: Int64,
        modifiedSeconds: Int64,
        modifiedNanoseconds: Int64,
        changedSeconds: Int64,
        changedNanoseconds: Int64
    )

    static func capture(path: String) -> FileSystemIdentity {
        var information = stat()
        guard path.withCString({ lstat($0, &information) }) == 0 else {
            return .missing
        }
        return .present(
            device: UInt64(information.st_dev),
            inode: UInt64(information.st_ino),
            size: Int64(information.st_size),
            modifiedSeconds: Int64(
                information.st_mtimespec.tv_sec
            ),
            modifiedNanoseconds: Int64(
                information.st_mtimespec.tv_nsec
            ),
            changedSeconds: Int64(
                information.st_ctimespec.tv_sec
            ),
            changedNanoseconds: Int64(
                information.st_ctimespec.tv_nsec
            )
        )
    }
}
