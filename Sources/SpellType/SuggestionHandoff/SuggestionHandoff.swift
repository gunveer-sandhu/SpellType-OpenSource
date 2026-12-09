import CoreGraphics
import Darwin
import Foundation

/// A one-shot, thread-safe wake source for acceptance work whose external
/// ownership can become stale while an actor is suspended.
public final class SuggestionAcceptanceCurrentnessInvalidation: @unchecked Sendable {
    public struct Observation: Hashable, Sendable {
        fileprivate let id: UInt64
    }

    private let lock = NSLock()
    private var invalidated = false
    private var nextObservationID: UInt64 = 0
    private var observers: [UInt64: @Sendable () -> Void] = [:]

    public init() {}

    public var isInvalidated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return invalidated
    }

    /// Registers atomically with invalidation. A `nil` result means the source
    /// was already invalidated, so callers must not suspend.
    public func observe(
        _ observer: @escaping @Sendable () -> Void
    ) -> Observation? {
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return nil
        }
        repeat {
            nextObservationID &+= 1
            if nextObservationID == 0 {
                nextObservationID = 1
            }
        } while observers[nextObservationID] != nil
        let observation = Observation(id: nextObservationID)
        observers[observation.id] = observer
        lock.unlock()
        return observation
    }

    public func removeObservation(_ observation: Observation) {
        lock.lock()
        observers.removeValue(forKey: observation.id)
        lock.unlock()
    }

    public func invalidate() {
        let observersToNotify: [@Sendable () -> Void]
        lock.lock()
        guard !invalidated else {
            lock.unlock()
            return
        }
        invalidated = true
        observersToNotify = Array(observers.values)
        observers.removeAll()
        lock.unlock()

        for observer in observersToNotify {
            observer()
        }
    }
}

public enum SuggestionSurfaceProofKind: String, Equatable, Sendable {
    case live
    case projected
}

public enum SuggestionPlacementReadiness: Equatable, Sendable {
    case ready(SuggestionPlacement)
    /// The same host observation can become renderable after bounded settling.
    case retryableUnavailable
    /// Waiting cannot make this observation renderable. A later host or user
    /// event can still produce a different readiness result.
    case definitiveUnavailable

    public var placement: SuggestionPlacement? {
        guard case .ready(let placement) = self else { return nil }
        return placement
    }

    public var diagnosticDescription: String {
        switch self {
        case .ready:
            return "ready"
        case .retryableUnavailable:
            return "retryableUnavailable"
        case .definitiveUnavailable:
            return "definitiveUnavailable"
        }
    }
}

public struct SuggestionSurfaceState: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    /// Opaque, content-free revision for the surrounding host context observed
    /// with this surface. `nil` means the fast surface read could not observe
    /// context currentness; it never proves that retained context is current.
    public let surroundingContextObservationRevision: UInt64?
    public let draft: String
    public let placementReadiness: SuggestionPlacementReadiness
    public let canInject: Bool
    public let proofKind: SuggestionSurfaceProofKind
    public let projectionBaseDraft: String?

    public var placement: SuggestionPlacement? {
        placementReadiness.placement
    }

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        draft: String,
        placement: SuggestionPlacement?,
        canInject: Bool,
        proofKind: SuggestionSurfaceProofKind = .live,
        projectionBaseDraft: String? = nil
    ) {
        self.init(
            surfaceID: surfaceID,
            revisionId: revisionId,
            surroundingContextObservationRevision:
                surroundingContextObservationRevision,
            draft: draft,
            placementReadiness: placement.map(SuggestionPlacementReadiness.ready)
                ?? .retryableUnavailable,
            canInject: canInject,
            proofKind: proofKind,
            projectionBaseDraft: projectionBaseDraft
        )
    }

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        draft: String,
        placementReadiness: SuggestionPlacementReadiness,
        canInject: Bool,
        proofKind: SuggestionSurfaceProofKind = .live,
        projectionBaseDraft: String? = nil
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.surroundingContextObservationRevision =
            surroundingContextObservationRevision
        self.draft = draft
        self.placementReadiness = placementReadiness
        self.canInject = canInject
        self.proofKind = proofKind
        self.projectionBaseDraft = projectionBaseDraft
    }

    public static func == (
        lhs: SuggestionSurfaceState,
        rhs: SuggestionSurfaceState
    ) -> Bool {
        lhs.surfaceID == rhs.surfaceID &&
            lhs.revisionId == rhs.revisionId &&
            lhs.surroundingContextObservationRevision ==
                rhs.surroundingContextObservationRevision &&
            SuggestionTextBytes.equals(lhs.draft, rhs.draft) &&
            lhs.placementReadiness == rhs.placementReadiness &&
            lhs.canInject == rhs.canInject &&
            lhs.proofKind == rhs.proofKind &&
            SuggestionTextBytes.equals(
                lhs.projectionBaseDraft,
                rhs.projectionBaseDraft
            )
    }
}

public struct SuggestionDisplayPlan: Equatable, Sendable {
    public let displayID: UInt64
    public let surfaceID: String
    public let revisionId: UInt64
    public let expectedDraft: String
    public let suggestionText: String
    public let acceptanceUnits: [String]
    /// Width measured by AutoComplete for the complete, already-authorized
    /// suggestion. Renderers may use this only to prove that unchanged units
    /// still fit after a fresher placement narrows total capacity slightly.
    public let requiredInlineWidth: CGFloat
    /// The exact next unit a physical Tab may accept once this plan is visible,
    /// plus AutoComplete's dispatch readiness for that physical offer. Keeping
    /// the two together at publication prevents runtime wiring from
    /// reconstructing either state after the overlay has changed.
    public let nextAcceptanceCapture: SuggestionAcceptanceCaptureContract

    /// Immutable authorization identity for the next unit. Settlement
    /// readiness deliberately does not participate in token equality.
    public var nextAcceptanceToken: SuggestionAcceptanceToken {
        nextAcceptanceCapture.token
    }

    public init?(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        expectedDraft: String,
        suggestionText: String,
        acceptanceUnits: [String],
        requiredInlineWidth: CGFloat,
        nextAcceptanceCapture: SuggestionAcceptanceCaptureContract
    ) {
        let nextAcceptanceToken = nextAcceptanceCapture.token
        guard !surfaceID.isEmpty,
              !suggestionText.isEmpty,
              !acceptanceUnits.isEmpty,
              acceptanceUnits.allSatisfy({ !$0.isEmpty }),
              SuggestionTextBytes.equals(
                  acceptanceUnits.joined(),
                  suggestionText
              ),
              requiredInlineWidth.isFinite,
              requiredInlineWidth >= 0,
              nextAcceptanceToken.displayID == displayID,
              nextAcceptanceToken.surfaceID == surfaceID,
              nextAcceptanceToken.revisionId == revisionId,
              nextAcceptanceToken.nextAcceptedUnitCount > 0,
              nextAcceptanceToken.nextAcceptedUnitCount <= acceptanceUnits.count,
              SuggestionTextBytes.equals(
                  nextAcceptanceToken.textToInject,
                  acceptanceUnits[
                      nextAcceptanceToken.nextAcceptedUnitCount - 1
                  ]
              ) else {
            return nil
        }
        self.displayID = displayID
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.expectedDraft = expectedDraft
        self.suggestionText = suggestionText
        self.acceptanceUnits = acceptanceUnits
        self.requiredInlineWidth = requiredInlineWidth
        self.nextAcceptanceCapture = nextAcceptanceCapture
    }

    public static func == (
        lhs: SuggestionDisplayPlan,
        rhs: SuggestionDisplayPlan
    ) -> Bool {
        lhs.displayID == rhs.displayID &&
            lhs.surfaceID == rhs.surfaceID &&
            lhs.revisionId == rhs.revisionId &&
            SuggestionTextBytes.equals(
                lhs.expectedDraft,
                rhs.expectedDraft
            ) &&
            SuggestionTextBytes.equals(
                lhs.suggestionText,
                rhs.suggestionText
            ) &&
            SuggestionTextBytes.equals(
                lhs.acceptanceUnits,
                rhs.acceptanceUnits
            ) &&
            lhs.requiredInlineWidth == rhs.requiredInlineWidth &&
            lhs.nextAcceptanceToken == rhs.nextAcceptanceToken
    }
}

/// Byte-exact identity and prefix operations for causal draft, suggestion,
/// and injection text crossing the autocomplete/surface boundary.
///
/// Swift `String` equality and prefix operations intentionally treat canonically
/// equivalent Unicode spellings as equal. That is useful for human text, but it
/// is not proof that a host draft, model prefix, or authorized injection still
/// contains the exact bytes represented by a handoff contract.
public enum SuggestionTextBytes {
    public static func equals(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    public static func equals(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case (.some(let lhs), .some(let rhs)):
            return equals(lhs, rhs)
        case (.none, .some), (.some, .none):
            return false
        }
    }

    public static func equals(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count &&
            zip(lhs, rhs).allSatisfy { equals($0, $1) }
    }

    public static func hasPrefix(_ value: String, _ prefix: String) -> Bool {
        value.utf8.starts(with: prefix.utf8)
    }

    public static func hasSuffix(_ value: String, _ suffix: String) -> Bool {
        let suffixByteCount = suffix.utf8.count
        guard value.utf8.count >= suffixByteCount else { return false }
        return value.utf8.suffix(suffixByteCount).elementsEqual(suffix.utf8)
    }

    public static func droppingPrefix(
        _ prefix: String,
        from value: String
    ) -> String? {
        guard hasPrefix(value, prefix) else { return nil }
        return String(
            decoding: value.utf8.dropFirst(prefix.utf8.count),
            as: UTF8.self
        )
    }

    public static func droppingSuffix(
        _ suffix: String,
        from value: String
    ) -> String? {
        guard hasSuffix(value, suffix) else { return nil }
        return String(
            decoding: value.utf8.dropLast(suffix.utf8.count),
            as: UTF8.self
        )
    }

    public static func count(_ value: String) -> Int {
        value.utf8.count
    }
}

/// Immutable authorization identity for the exact rendered acceptance unit
/// that a physical Tab was pressed against. Capturing this token with the key
/// event prevents a later render from silently changing what that
/// already-consumed Tab will inject.
public struct SuggestionAcceptanceToken: Equatable, Sendable {
    public let displayID: UInt64
    public let surfaceID: String
    public let revisionId: UInt64
    public let nextAcceptedUnitCount: Int
    public let textToInject: String

    public init?(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        nextAcceptedUnitCount: Int,
        textToInject: String
    ) {
        guard !surfaceID.isEmpty,
              nextAcceptedUnitCount > 0,
              !textToInject.isEmpty else {
            return nil
        }
        self.displayID = displayID
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.nextAcceptedUnitCount = nextAcceptedUnitCount
        self.textToInject = textToInject
    }

    public static func == (
        lhs: SuggestionAcceptanceToken,
        rhs: SuggestionAcceptanceToken
    ) -> Bool {
        lhs.displayID == rhs.displayID &&
            lhs.surfaceID == rhs.surfaceID &&
            lhs.revisionId == rhs.revisionId &&
            lhs.nextAcceptedUnitCount == rhs.nextAcceptedUnitCount &&
            SuggestionTextBytes.equals(lhs.textToInject, rhs.textToInject)
    }
}

/// AutoComplete's host-settlement fact for an otherwise immutable acceptance
/// authorization. Runtime may retain a Tab while proof is outstanding, but
/// only `.ready` may dispatch the token into an acceptance transaction.
public enum SuggestionAcceptanceDispatchReadiness: Equatable, Sendable {
    /// Live surface truth includes every previously posted accepted unit.
    case ready
    /// The unit is visibly authorized, but an earlier accepted host mutation
    /// has not yet been observed in live surface truth.
    case awaitingAcceptedDraftProof
}

public struct SuggestionAcceptanceCaptureContract: Equatable, Sendable {
    public let token: SuggestionAcceptanceToken
    public let dispatchReadiness: SuggestionAcceptanceDispatchReadiness

    public init(
        token: SuggestionAcceptanceToken,
        dispatchReadiness: SuggestionAcceptanceDispatchReadiness
    ) {
        self.token = token
        self.dispatchReadiness = dispatchReadiness
    }
}

public struct SuggestionAuthorizedInjection: Equatable, Sendable {
    public let displayID: UInt64
    public let surfaceID: String
    public let revisionId: UInt64
    public let acceptedUnitCount: Int
    public let acceptedText: String
    public let textToInject: String

    public init?(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        acceptedUnitCount: Int,
        acceptedText: String,
        textToInject: String
    ) {
        guard !surfaceID.isEmpty,
              acceptedUnitCount > 0,
              !acceptedText.isEmpty,
              !textToInject.isEmpty,
              SuggestionTextBytes.hasSuffix(acceptedText, textToInject) else {
            return nil
        }
        self.displayID = displayID
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.acceptedUnitCount = acceptedUnitCount
        self.acceptedText = acceptedText
        self.textToInject = textToInject
    }

    public static func == (
        lhs: SuggestionAuthorizedInjection,
        rhs: SuggestionAuthorizedInjection
    ) -> Bool {
        lhs.displayID == rhs.displayID &&
            lhs.surfaceID == rhs.surfaceID &&
            lhs.revisionId == rhs.revisionId &&
            lhs.acceptedUnitCount == rhs.acceptedUnitCount &&
            SuggestionTextBytes.equals(lhs.acceptedText, rhs.acceptedText) &&
            SuggestionTextBytes.equals(lhs.textToInject, rhs.textToInject)
    }
}

public enum SuggestionRenderPreflight: Equatable, Sendable {
    case ready
    case rejected(reason: SuggestionRenderRejectionReason)
}

/// A renderer reports only the fact that prevented an exact display commit.
/// AutoComplete owns the recovery and candidate-lifetime policy for that fact.
public enum SuggestionRenderRejectionReason: Equatable, Sendable {
    case surfaceIDMismatch
    case revisionMismatch
    case expectedDraftMismatch
    case missingPlacement
    case cannotInject
    case renderRejected
    case surfaceReadMissing
    case renderProofRejected
    case overlayRejected
    case invalidRenderedSurfaceProof
    case supersededRenderClearedPriorDisplay
    case inputReplayRequiredClear
    case renderProof(SuggestionRenderProofRejection)

    public var rawValue: String {
        switch self {
        case .surfaceIDMismatch:
            return "surfaceIDMismatch"
        case .revisionMismatch:
            return "revisionMismatch"
        case .expectedDraftMismatch:
            return "expectedDraftMismatch"
        case .missingPlacement:
            return "missingPlacement"
        case .cannotInject:
            return "cannotInject"
        case .renderRejected:
            return "renderRejected"
        case .surfaceReadMissing:
            return "surfaceReadMissing"
        case .renderProofRejected:
            return "renderProofRejected"
        case .overlayRejected:
            return "overlayRejected"
        case .invalidRenderedSurfaceProof:
            return "invalidRenderedSurfaceProof"
        case .supersededRenderClearedPriorDisplay:
            return "supersededRenderClearedPriorDisplay"
        case .inputReplayRequiredClear:
            return "inputReplayRequiredClear"
        case .renderProof(let rejection):
            return "renderProof.\(rejection.rawValue)"
        }
    }
}

public struct SuggestionKeystrokeModifiers: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let shift = SuggestionKeystrokeModifiers(rawValue: 1 << 0)
    public static let control = SuggestionKeystrokeModifiers(rawValue: 1 << 1)
    public static let option = SuggestionKeystrokeModifiers(rawValue: 1 << 2)
    public static let command = SuggestionKeystrokeModifiers(rawValue: 1 << 3)
    public static let capsLock = SuggestionKeystrokeModifiers(rawValue: 1 << 4)
    public static let numericPad = SuggestionKeystrokeModifiers(rawValue: 1 << 5)
}

public enum SuggestionKeystrokeProjectionDisplayReadiness: Equatable, Sendable {
    case preserveCurrent
    case suspendUntilLiveProof
}

public enum SuggestionKeystrokeUnsupportedProjectionBehavior: Equatable, Sendable {
    case preserveSurface
    case invalidateSurface
}

public enum SuggestionInteraction: Equatable, Sendable {
    case displayRendered(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        renderedDisplayPlan: SuggestionDisplayPlan,
        renderedSurfaceProof: SuggestionSurfaceState
    )
    case displayRenderRejected(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        reason: SuggestionRenderRejectionReason
    )
    case displayPlacementChanged(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        currentSurfaceProof: SuggestionSurfaceState
    )
    case acceptedRenderedPrefix(
        displayID: UInt64,
        surfaceID: String,
        revisionId: UInt64,
        acceptedUnitCount: Int,
        acceptedText: String
    )
    case surfaceTextChanged(before: SuggestionSurfaceState, after: SuggestionSurfaceState)
    case dismiss(surfaceID: String, revisionId: UInt64)

    /// Represents a raw keystroke text mutation captured by the event tap
    case keystroke(
        surfaceID: String,
        fromRevisionId: UInt64,
        toRevisionId: UInt64,
        insertedText: String?,
        deletedCount: Int,
        capturedUptimeNanoseconds: UInt64?,
        modifiers: SuggestionKeystrokeModifiers,
        /// SurfaceAdapter-authorized draft and placement projection for this
        /// exact mutation. AutoComplete may validate and consume this proof;
        /// it must not synthesize host geometry when the proof is absent.
        projectedSurfaceProof: SuggestionSurfaceState?,
        projectedDisplayReadiness: SuggestionKeystrokeProjectionDisplayReadiness,
        unsupportedProjectionBehavior: SuggestionKeystrokeUnsupportedProjectionBehavior
    )
}

public enum SuggestionDisplayCommand: Equatable, Sendable {
    case unchanged
    case show(SuggestionDisplayPlan)
    case clear
}

public enum SuggestionDisplayApplyOutcome: Equatable, Sendable {
    case unchanged
    case resolved(SuggestionInteraction)
    case deferredForAcceptance
}

/// The physical result of a requested overlay clear.
///
/// A deferred clear still protects ordered physical input and must keep the
/// rendered acceptance contract alive. An uncommitted clear changed nothing
/// physically, but does not authorize rolling semantic autocomplete state
/// backward to the rendered contract.
public enum SuggestionClearOutcome: String, Equatable, Sendable {
    case cleared
    case deferredForPhysicalInput
    case notCommitted

    public var didClear: Bool {
        self == .cleared
    }
}

public struct SuggestionAcceptanceReservation: Equatable, Sendable {
    let id: UInt64

    init(id: UInt64) {
        self.id = id
    }
}

public struct SuggestionRenderResult: Equatable, Sendable {
    public let renderedSurfaceProof: SuggestionSurfaceState?
    public let changedPlacementSurfaceProof: SuggestionSurfaceState?
    public let rejectionReason: SuggestionRenderRejectionReason?
    public let wasCancelledBeforeCommit: Bool

    public init(
        renderedSurfaceProof: SuggestionSurfaceState?,
        changedPlacementSurfaceProof: SuggestionSurfaceState? = nil,
        rejectionReason: SuggestionRenderRejectionReason? = nil,
        wasCancelledBeforeCommit: Bool = false
    ) {
        self.renderedSurfaceProof = renderedSurfaceProof
        self.changedPlacementSurfaceProof = changedPlacementSurfaceProof
        self.rejectionReason = rejectionReason
        self.wasCancelledBeforeCommit = wasCancelledBeforeCommit
    }

    public static func rendered(
        surfaceProof: SuggestionSurfaceState
    ) -> SuggestionRenderResult {
        SuggestionRenderResult(renderedSurfaceProof: surfaceProof)
    }

    public static func rejected(reason: SuggestionRenderRejectionReason) -> SuggestionRenderResult {
        SuggestionRenderResult(renderedSurfaceProof: nil, rejectionReason: reason)
    }

    public static func placementChanged(
        surfaceProof: SuggestionSurfaceState
    ) -> SuggestionRenderResult {
        SuggestionRenderResult(
            renderedSurfaceProof: nil,
            changedPlacementSurfaceProof: surfaceProof
        )
    }

    public static let rejected = SuggestionRenderResult.rejected(reason: .renderRejected)
    public static let cancelledBeforeCommit = SuggestionRenderResult(
        renderedSurfaceProof: nil,
        wasCancelledBeforeCommit: true
    )

    public var rendered: Bool {
        renderedSurfaceProof != nil
    }
}

/// Opaque runtime snapshot used to compare-and-swap a prepared overlay against
/// the physical-input state that existed before its asynchronous preparation.
public struct SuggestionPhysicalDisplayClaim: Equatable, Sendable {
    public let generation: UInt64
    public let acceptanceEpoch: UInt64
    public let targetProcessIdentifier: pid_t?
    public let visibleAcceptanceToken: SuggestionAcceptanceToken?

    public init(
        generation: UInt64,
        acceptanceEpoch: UInt64,
        targetProcessIdentifier: pid_t?,
        visibleAcceptanceToken: SuggestionAcceptanceToken?
    ) {
        self.generation = generation
        self.acceptanceEpoch = acceptanceEpoch
        self.targetProcessIdentifier = targetProcessIdentifier
        self.visibleAcceptanceToken = visibleAcceptanceToken
    }

    public static let unrestricted = SuggestionPhysicalDisplayClaim(
        generation: 0,
        acceptanceEpoch: 0,
        targetProcessIdentifier: nil,
        visibleAcceptanceToken: nil
    )
}

public enum SuggestionPhysicalDisplayMutationOutcome: Equatable, Sendable {
    /// The prepared overlay is now visible and must receive its matching
    /// acceptance capture contract.
    case visible
    /// The overlay is physically empty and no Tab token may remain armed.
    case empty
    /// Nothing physical changed; retain the prior overlay and token.
    case cancelled
}

public enum SuggestionPhysicalDisplayCommitOutcome: Equatable, Sendable {
    case committed(SuggestionPhysicalDisplayMutationOutcome)
    case rejectedClaim
    /// A revoked visible overlay must clear before retained physical input can
    /// replay; a replacement show cannot safely leapfrog that input.
    case requiresClearBeforeInputReplay
}

public typealias SuggestionPhysicalDisplayClaimProvider =
    @MainActor () -> SuggestionPhysicalDisplayClaim
public typealias SuggestionPhysicalDisplayCommitter = @MainActor (
    _ claim: SuggestionPhysicalDisplayClaim,
    _ nextVisibleCapture: SuggestionAcceptanceCaptureContract?,
    _ mutation: @MainActor () -> SuggestionPhysicalDisplayMutationOutcome
) -> SuggestionPhysicalDisplayCommitOutcome

/// One-shot render transaction. Executors prepare surface proof, layout, and an
/// off-screen overlay before calling this handle. Its physical closures must be
/// bounded to the final visibility swap; the runtime executes that swap
/// under the same lock that captures physical Tab.
@MainActor
public final class SuggestionRenderCommit {
    public typealias ShowHandler = @MainActor (
        _ renderedSurfaceProof: SuggestionSurfaceState,
        _ physicalShow: @MainActor () -> Bool,
        _ rollbackToEmpty: @MainActor () -> Void
    ) -> SuggestionRenderResult
    public typealias RejectionHandler = @MainActor (
        _ reason: SuggestionRenderRejectionReason,
        _ physicalClear: @MainActor () -> Void
    ) -> SuggestionRenderResult
    public typealias PlacementChangeHandler = @MainActor (
        _ currentSurfaceProof: SuggestionSurfaceState,
        _ physicalClear: @MainActor () -> Void
    ) -> SuggestionRenderResult

    private var wasConsumed = false
    private let showHandler: ShowHandler
    private let rejectionHandler: RejectionHandler
    private let placementChangeHandler: PlacementChangeHandler

    public init(
        show: @escaping ShowHandler,
        reject: @escaping RejectionHandler,
        placementChanged: @escaping PlacementChangeHandler = {
            surfaceProof,
            physicalClear in
            physicalClear()
            return .placementChanged(surfaceProof: surfaceProof)
        }
    ) {
        self.showHandler = show
        self.rejectionHandler = reject
        self.placementChangeHandler = placementChanged
    }

    public func show(
        renderedSurfaceProof: SuggestionSurfaceState,
        physicalShow: @escaping @MainActor () -> Bool,
        rollbackToEmpty: @escaping @MainActor () -> Void
    ) -> SuggestionRenderResult {
        guard !wasConsumed else { return .cancelledBeforeCommit }
        wasConsumed = true
        return showHandler(renderedSurfaceProof, physicalShow, rollbackToEmpty)
    }

    public func reject(
        reason: SuggestionRenderRejectionReason,
        physicalClear: @escaping @MainActor () -> Void
    ) -> SuggestionRenderResult {
        guard !wasConsumed else { return .cancelledBeforeCommit }
        wasConsumed = true
        return rejectionHandler(reason, physicalClear)
    }

    public func reportPlacementChange(
        currentSurfaceProof: SuggestionSurfaceState,
        physicalClear: @escaping @MainActor () -> Void
    ) -> SuggestionRenderResult {
        guard !wasConsumed else { return .cancelledBeforeCommit }
        wasConsumed = true
        return placementChangeHandler(currentSurfaceProof, physicalClear)
    }
}

/// One-shot physical clear transaction using the same visibility CAS as show.
@MainActor
public final class SuggestionClearCommit {
    private var wasConsumed = false
    private let handler: @MainActor (@MainActor () -> Void) -> Bool

    public init(
        _ handler: @escaping @MainActor (@MainActor () -> Void) -> Bool
    ) {
        self.handler = handler
    }

    @discardableResult
    public func perform(
        physicalClear: @escaping @MainActor () -> Void
    ) -> Bool {
        guard !wasConsumed else { return false }
        wasConsumed = true
        return handler(physicalClear)
    }
}

public struct SuggestionInjectionResult: Equatable, Sendable {
    public let attempted: Bool
    public let posted: Bool
    public let succeeded: Bool
    public let reason: String
    #if DEBUG
    public let diagnosticFields: [String: String]
    #endif

    public init(
        attempted: Bool,
        posted: Bool,
        succeeded: Bool,
        reason: String,
        diagnosticFields: [String: String] = [:]
    ) {
        let normalizedReason = reason.isEmpty ? "unknown" : reason
        self.succeeded = succeeded
        self.posted = posted || succeeded
        self.attempted = attempted || posted || succeeded
        self.reason = normalizedReason
        #if DEBUG
        self.diagnosticFields = diagnosticFields
        #endif
    }

    public static func posted(
        reason: String = "posted",
        diagnosticFields: [String: String] = [:]
    ) -> SuggestionInjectionResult {
        SuggestionInjectionResult(
            attempted: true,
            posted: true,
            succeeded: true,
            reason: reason,
            diagnosticFields: diagnosticFields
        )
    }

    public static func notAttempted(
        reason: String,
        diagnosticFields: [String: String] = [:]
    ) -> SuggestionInjectionResult {
        SuggestionInjectionResult(
            attempted: false,
            posted: false,
            succeeded: false,
            reason: reason,
            diagnosticFields: diagnosticFields
        )
    }

    public static func failedBeforePosting(
        reason: String,
        attempted: Bool = true,
        diagnosticFields: [String: String] = [:]
    ) -> SuggestionInjectionResult {
        SuggestionInjectionResult(
            attempted: attempted,
            posted: false,
            succeeded: false,
            reason: reason,
            diagnosticFields: diagnosticFields
        )
    }

    public static func failedAfterPosting(
        reason: String,
        diagnosticFields: [String: String] = [:]
    ) -> SuggestionInjectionResult {
        SuggestionInjectionResult(
            attempted: true,
            posted: true,
            succeeded: false,
            reason: reason,
            diagnosticFields: diagnosticFields
        )
    }

    #if DEBUG
    public func addingDiagnosticFields(_ fields: [String: String]) -> SuggestionInjectionResult {
        guard !fields.isEmpty else { return self }
        return SuggestionInjectionResult(
            attempted: attempted,
            posted: posted,
            succeeded: succeeded,
            reason: reason,
            diagnosticFields: diagnosticFields.merging(fields) { existing, _ in existing }
        )
    }
    #endif

    public var completionKind: String {
        if succeeded {
            return "posted"
        }
        if posted {
            return "postedThenFailed"
        }
        if attempted {
            return "attemptedBeforePostFailed"
        }
        return "notAttempted"
    }
}

@MainActor
public protocol SuggestionSurfaceRendering: AnyObject {
    func render(
        _ displayPlan: SuggestionDisplayPlan,
        surfaceProof: SuggestionSurfaceState,
        commit: SuggestionRenderCommit
    ) async -> SuggestionRenderResult

    func clear(_ displayPlan: SuggestionDisplayPlan, commit: SuggestionClearCommit) async -> Bool
    func clearSuggestion(surfaceID: String?, commit: SuggestionClearCommit) async -> Bool
}

@MainActor
public protocol SuggestionSurfaceInjecting: AnyObject {
    func inject(
        _ injection: SuggestionAuthorizedInjection,
        surfaceProof: SuggestionSurfaceState,
        renderedSurfaceProof: SuggestionSurfaceState,
        postAuthorization: SuggestionInjectionPostAuthorization,
        shouldContinue: () -> Bool
    ) async -> SuggestionInjectionResult
}

/// Keeps the final host mutation behind an exact acceptance claim. Live runtime
/// authorization installs a physical-input barrier while the executor prepares
/// and posts, so later HID input stays ordered without holding the event gate's
/// lock across host reads, clipboard work, or physical event posting.
public enum SuggestionKeyboardEventPostDestination: Equatable, Sendable {
    case processIdentifier(pid_t)
    case sessionEventTap
}

public struct SuggestionProtectedPasteboardLease: Sendable {
    private let isCurrentHandler: @Sendable () -> Bool
    private let finishHandler: @Sendable () -> Void

    public init(
        isCurrent: @escaping @Sendable () -> Bool,
        finish: @escaping @Sendable () -> Void
    ) {
        self.isCurrentHandler = isCurrent
        self.finishHandler = finish
    }

    public func isCurrent() -> Bool {
        isCurrentHandler()
    }

    public func finish() {
        finishHandler()
    }

    public static let unrestricted = SuggestionProtectedPasteboardLease(
        isCurrent: { true },
        finish: {}
    )
}

@MainActor
public final class SuggestionInjectionPostAuthorization {
    private let authorize: (() -> Bool) -> Bool
    private let keyboardEventPostDestination: SuggestionKeyboardEventPostDestination
    private let validateKeyboardEventDestination: () -> Bool
    private let beginProtectedPasteboardLeaseHandler:
        () -> SuggestionProtectedPasteboardLease?

    public init(
        keyboardEventPostDestination: SuggestionKeyboardEventPostDestination = .sessionEventTap,
        authorize: @escaping (() -> Bool) -> Bool,
        validateKeyboardEventDestination: @escaping () -> Bool = { true },
        beginProtectedPasteboardLease: @escaping () -> SuggestionProtectedPasteboardLease? = {
            .unrestricted
        }
    ) {
        self.authorize = authorize
        self.keyboardEventPostDestination = keyboardEventPostDestination
        self.validateKeyboardEventDestination = validateKeyboardEventDestination
        self.beginProtectedPasteboardLeaseHandler = beginProtectedPasteboardLease
    }

    @discardableResult
    public func post(_ operation: () -> Bool) -> Bool {
        authorize(operation)
    }

    /// Supplies an explicit post destination only while the acceptance claim's
    /// physical-input barrier is active. Live app acceptance always uses a PID
    /// destination; the session stream is an explicit demo and validation
    /// fallback, never an implicit live fallback.
    @discardableResult
    public func postKeyboardEvent(
        _ operation: (SuggestionKeyboardEventPostDestination) -> Bool
    ) -> Bool {
        let authorized = authorize { [keyboardEventPostDestination] in
            guard self.validateKeyboardEventDestination() else { return false }
            return operation(keyboardEventPostDestination)
        }
        return authorized
    }

    public func canDispatchKeyboardEvent() -> Bool {
        validateKeyboardEventDestination()
    }

    /// Protects the user's clipboard while a synthetic paste command is in
    /// flight. The returned completion must run immediately after the original
    /// pasteboard has been restored.
    public func beginProtectedPasteboardLease() -> SuggestionProtectedPasteboardLease? {
        beginProtectedPasteboardLeaseHandler()
    }

    public static let unrestricted = SuggestionInjectionPostAuthorization { operation in
        operation()
    }
}

public struct SuggestionPlacement: Equatable, Sendable {
    public let composeFrame: CGRect
    public let caretRect: CGRect
    public let remainingInlineWidth: CGFloat
    public let lineHeight: CGFloat?
    public let fontName: String?
    public let fontSize: CGFloat?
    #if DEBUG
    public let diagnosticFields: [String: String]
    #endif

    public init(
        composeFrame: CGRect,
        caretRect: CGRect,
        remainingInlineWidth: CGFloat,
        lineHeight: CGFloat?,
        fontName: String?,
        fontSize: CGFloat?
    ) {
        self.composeFrame = composeFrame
        self.caretRect = caretRect
        self.remainingInlineWidth = remainingInlineWidth
        self.lineHeight = lineHeight
        self.fontName = fontName
        self.fontSize = fontSize
        #if DEBUG
        self.diagnosticFields = [:]
        #endif
    }

    #if DEBUG
    public init(
        composeFrame: CGRect,
        caretRect: CGRect,
        remainingInlineWidth: CGFloat,
        lineHeight: CGFloat?,
        fontName: String?,
        fontSize: CGFloat?,
        diagnosticFields: [String: String]
    ) {
        self.composeFrame = composeFrame
        self.caretRect = caretRect
        self.remainingInlineWidth = remainingInlineWidth
        self.lineHeight = lineHeight
        self.fontName = fontName
        self.fontSize = fontSize
        self.diagnosticFields = diagnosticFields
    }
    #endif

    public static func == (lhs: SuggestionPlacement, rhs: SuggestionPlacement) -> Bool {
        lhs.composeFrame == rhs.composeFrame &&
            lhs.caretRect == rhs.caretRect &&
            lhs.remainingInlineWidth == rhs.remainingInlineWidth &&
            lhs.lineHeight == rhs.lineHeight &&
            lhs.fontName == rhs.fontName &&
            lhs.fontSize == rhs.fontSize
    }
}

public enum SuggestionPlacementCompatibility {
    public static func isCompatible(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> Bool {
        guard hasCompatiblePositionAndStyle(current, rendered) else {
            return false
        }
        let scale = compatibilityScale(current, rendered)
        let widthTolerance = max(3, scale * 0.5)
        return abs(current.remainingInlineWidth - rendered.remainingInlineWidth) <= widthTolerance
    }

    static func hasCompatiblePositionAndStyle(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> Bool {
        guard fontNamesAreCompatible(current.fontName, rendered.fontName),
              fontSizesAreCompatible(current.fontSize, rendered.fontSize),
              lineHeightsAreCompatible(current.lineHeight, rendered.lineHeight) else {
            return false
        }

        let scale = compatibilityScale(current, rendered)
        let positionTolerance = max(2, scale * 0.25)

        return abs(current.caretRect.minX - rendered.caretRect.minX) <= positionTolerance &&
            abs(current.caretRect.minY - rendered.caretRect.minY) <= positionTolerance &&
            abs(current.caretRect.width - rendered.caretRect.width) <= positionTolerance &&
            abs(current.caretRect.height - rendered.caretRect.height) <= positionTolerance
    }

    private static func compatibilityScale(
        _ lhs: SuggestionPlacement,
        _ rhs: SuggestionPlacement
    ) -> CGFloat {
        max(
            lhs.lineHeight ?? 0,
            rhs.lineHeight ?? 0,
            lhs.fontSize ?? 0,
            rhs.fontSize ?? 0,
            12
        )
    }

    private static func fontNamesAreCompatible(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.caseInsensitiveCompare(rhs) == .orderedSame
        default:
            return false
        }
    }

    private static func fontSizesAreCompatible(_ lhs: CGFloat?, _ rhs: CGFloat?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            let tolerance = max(0.5, min(lhs, rhs) * 0.05)
            return abs(lhs - rhs) <= tolerance
        default:
            return false
        }
    }

    private static func lineHeightsAreCompatible(_ lhs: CGFloat?, _ rhs: CGFloat?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            let tolerance = max(1, min(lhs, rhs) * 0.1)
            return abs(lhs - rhs) <= tolerance
        default:
            return false
        }
    }
}

/// Render compatibility is stricter than injection compatibility: text was
/// fitted against the authorized placement, so a live proof may not reduce the
/// width or enlarge the font behind AutoComplete's back.
public enum SuggestionRenderPlacementCompatibility {
    public static func isCompatible(
        _ current: SuggestionPlacement,
        _ fitted: SuggestionPlacement
    ) -> Bool {
        hasCompatibleRenderPositionAndStyle(current, fitted) &&
            preservesFittedCapacity(current, fitted: fitted)
    }

    public static func isCompatible(
        _ current: SuggestionPlacement,
        _ fitted: SuggestionPlacement,
        requiredInlineWidth: CGFloat
    ) -> Bool {
        guard hasCompatibleRenderPositionAndStyle(
            current,
            fitted
        ) else {
            return false
        }
        if preservesFittedCapacity(current, fitted: fitted) {
            return true
        }
        guard requiredInlineWidth.isFinite,
              requiredInlineWidth >= 0,
              current.remainingInlineWidth + 0.5 >= requiredInlineWidth else {
            return false
        }
        switch (current.fontSize, fitted.fontSize) {
        case (nil, nil):
            return true
        case let (current?, fitted?):
            return current <= fitted + 0.1
        default:
            return false
        }
    }

    public static func preservesFittedCapacity(
        _ current: SuggestionPlacement,
        fitted: SuggestionPlacement
    ) -> Bool {
        guard current.remainingInlineWidth + 0.5 >= fitted.remainingInlineWidth else {
            return false
        }
        switch (current.fontSize, fitted.fontSize) {
        case (nil, nil):
            return true
        case let (current?, fitted?):
            return current <= fitted + 0.1
        default:
            return false
        }
    }

    /// A physically rendered panel may tolerate subpixel caret movement, but
    /// not a font-metric change. Generic placement reconciliation deliberately
    /// allows wider style jitter; reusing a panel across that tolerance would
    /// leave glyph metrics and fitted width stale on screen.
    private static func hasCompatibleRenderPositionAndStyle(
        _ current: SuggestionPlacement,
        _ fitted: SuggestionPlacement
    ) -> Bool {
        guard SuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(
            current,
            fitted
        ),
              renderFontNameIsStable(current.fontName, fitted.fontName),
              renderMetricIsStable(current.fontSize, fitted.fontSize),
              renderMetricIsStable(current.lineHeight, fitted.lineHeight) else {
            return false
        }
        return true
    }

    private static func renderFontNameIsStable(
        _ current: String?,
        _ fitted: String?
    ) -> Bool {
        switch (current, fitted) {
        case (nil, nil):
            return true
        case let (current?, fitted?):
            return current.caseInsensitiveCompare(fitted) == .orderedSame
        default:
            return false
        }
    }

    private static func renderMetricIsStable(
        _ current: CGFloat?,
        _ fitted: CGFloat?
    ) -> Bool {
        switch (current, fitted) {
        case (nil, nil):
            return true
        case let (current?, fitted?):
            return abs(current - fitted) <= 0.05
        default:
            return false
        }
    }
}

/// Preservation performs no physical redraw, so it uses a backing-pixel-scale
/// caret tolerance and accepts no inline-capacity shortage. Broader placement
/// tolerances belong only to paths that prepare and commit a fresh overlay.
public enum SuggestionRenderedPlacementPreservationCompatibility {
    public static func isCompatible(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement,
        requiredInlineWidth: CGFloat
    ) -> Bool {
        guard requiredInlineWidth.isFinite,
              requiredInlineWidth >= 0,
              current.remainingInlineWidth >= requiredInlineWidth,
              stableFontName(current.fontName, rendered.fontName),
              stableMetric(current.fontSize, rendered.fontSize),
              stableMetric(current.lineHeight, rendered.lineHeight) else {
            return false
        }
        let tolerance: CGFloat = 0.25
        return abs(current.caretRect.minX - rendered.caretRect.minX) <= tolerance &&
            abs(current.caretRect.minY - rendered.caretRect.minY) <= tolerance &&
            abs(current.caretRect.width - rendered.caretRect.width) <= tolerance &&
            abs(current.caretRect.height - rendered.caretRect.height) <= tolerance
    }

    private static func stableFontName(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs.caseInsensitiveCompare(rhs) == .orderedSame
        default:
            return false
        }
    }

    private static func stableMetric(_ lhs: CGFloat?, _ rhs: CGFloat?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return abs(lhs - rhs) <= 0.05
        default:
            return false
        }
    }
}

/// Injection keeps the rendered caret/style proof exact while allowing a live
/// surface to gain inline capacity. Widening cannot invalidate text that was
/// already fitted; shrinking still rejects before Tab mutates the host.
public enum SuggestionInjectionPlacementCompatibility {
    public static func isCompatible(
        _ current: SuggestionPlacement,
        _ rendered: SuggestionPlacement
    ) -> Bool {
        SuggestionPlacementCompatibility.hasCompatiblePositionAndStyle(current, rendered) &&
            SuggestionRenderPlacementCompatibility.preservesFittedCapacity(
                current,
                fitted: rendered
            )
    }
}

public typealias SuggestionPlacementCompatibilityCheck =
    @Sendable (SuggestionPlacement, SuggestionPlacement) -> Bool

public enum SuggestionRenderProofRejection: String, Equatable, Sendable {
    case currentSurfaceMissing
    case wrongSurface
    case surfaceCannotRender
    case surfacePlacementMissing
    case expectedDraftMismatch
    case projectedDraftMismatch
    case projectedSurfaceProofMissing
    case currentSurfaceDraftLaggingExpected
    case currentSurfaceDraftDiverged
    case surroundingContextChanged
    case placementChangedRequiresRefit

}

public enum SuggestionRenderProofResolution: Equatable, Sendable {
    case ready(SuggestionSurfaceState)
    case placementChanged(SuggestionSurfaceState)
    case rejected(SuggestionRenderProofRejection)
}

public enum SuggestionRenderProofResolver {
    public static func currentSurfaceDraftRejection(
        expectedDraft: String,
        currentDraft: String
    ) -> SuggestionRenderProofRejection {
        if SuggestionTextBytes.hasPrefix(expectedDraft, currentDraft),
           SuggestionTextBytes.count(currentDraft) <
               SuggestionTextBytes.count(expectedDraft) {
            return .currentSurfaceDraftLaggingExpected
        }
        return .currentSurfaceDraftDiverged
    }

    /// `requiredInlineWidth` is the exact width authorized on the
    /// `SuggestionDisplayPlan`; renderers must not substitute total fitted
    /// capacity or omit it when reconciling a fresher placement.
    public static func resolve(
        surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState?,
        requiredInlineWidth: CGFloat
    ) -> SuggestionRenderProofResolution {
        guard surfaceProof.canInject else {
            return .rejected(.surfaceCannotRender)
        }
        guard surfaceProof.placement != nil else {
            return .rejected(.surfacePlacementMissing)
        }
        guard let currentSurface else {
            return .rejected(.currentSurfaceMissing)
        }
        guard currentSurface.surfaceID == surfaceProof.surfaceID else {
            return .rejected(.wrongSurface)
        }
        if let observedRevision =
            currentSurface.surroundingContextObservationRevision,
           surfaceProof.surroundingContextObservationRevision !=
               observedRevision {
            return .rejected(.surroundingContextChanged)
        }
        guard currentSurface.canInject else {
            return .rejected(.surfaceCannotRender)
        }
        guard currentSurface.placement != nil else {
            return .rejected(.surfacePlacementMissing)
        }

        switch surfaceProof.proofKind {
        case .live:
            return resolveLive(
                surfaceProof: surfaceProof,
                expectedDraft: expectedDraft,
                currentSurface: currentSurface,
                requiredInlineWidth: requiredInlineWidth
            )

        case .projected:
            return resolveProjected(
                surfaceProof: surfaceProof,
                expectedDraft: expectedDraft,
                currentSurface: currentSurface,
                requiredInlineWidth: requiredInlineWidth
            )
        }
    }

    private static func resolveLive(
        surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState,
        requiredInlineWidth: CGFloat
    ) -> SuggestionRenderProofResolution {
        guard SuggestionTextBytes.equals(
            surfaceProof.draft,
            expectedDraft
        ) else {
            return .rejected(.expectedDraftMismatch)
        }
        guard SuggestionTextBytes.equals(
            currentSurface.draft,
            expectedDraft
        ) else {
            return .rejected(
                currentSurfaceDraftRejection(
                    expectedDraft: expectedDraft,
                    currentDraft: currentSurface.draft
                )
            )
        }
        guard let fittedPlacement = surfaceProof.placement,
              let currentPlacement = currentSurface.placement,
              renderPlacementIsCompatible(
                  currentPlacement,
                  fittedPlacement,
                  requiredInlineWidth: requiredInlineWidth
              ) else {
            return .placementChanged(currentSurface)
        }
        return .ready(currentSurface)
    }

    private static func resolveProjected(
        surfaceProof: SuggestionSurfaceState,
        expectedDraft: String,
        currentSurface: SuggestionSurfaceState,
        requiredInlineWidth: CGFloat
    ) -> SuggestionRenderProofResolution {
        guard SuggestionTextBytes.equals(
            surfaceProof.draft,
            expectedDraft
        ) else {
            return .rejected(.projectedDraftMismatch)
        }
        if SuggestionTextBytes.equals(
            currentSurface.draft,
            expectedDraft
        ) {
            guard let fittedPlacement = surfaceProof.placement,
                  let currentPlacement = currentSurface.placement,
                  renderPlacementIsCompatible(
                      currentPlacement,
                      fittedPlacement,
                      requiredInlineWidth: requiredInlineWidth
                  ) else {
                return .placementChanged(currentSurface)
            }
            return .ready(currentSurface)
        }
        guard let projectionBaseDraft = surfaceProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty,
              SuggestionTextBytes.hasPrefix(
                  expectedDraft,
                  projectionBaseDraft
              ) else {
            return .rejected(.projectedSurfaceProofMissing)
        }

        guard SuggestionTextBytes.hasPrefix(
                  expectedDraft,
                  currentSurface.draft
              ),
              SuggestionTextBytes.count(currentSurface.draft) >=
                  SuggestionTextBytes.count(projectionBaseDraft),
              SuggestionTextBytes.hasPrefix(
                  currentSurface.draft,
                  projectionBaseDraft
              ),
              SuggestionTextBytes.count(currentSurface.draft) <
                  SuggestionTextBytes.count(expectedDraft) else {
            return .rejected(
                currentSurfaceDraftRejection(
                    expectedDraft: expectedDraft,
                    currentDraft: currentSurface.draft
                )
            )
        }
        guard let projectedPlacement = surfaceProof.placement,
              let currentPlacement = currentSurface.placement,
              projectedLagPlacementIsCompatible(
                  currentPlacement,
                  projected: projectedPlacement,
                  requiredInlineWidth: requiredInlineWidth
              ) else {
            return .rejected(.placementChangedRequiresRefit)
        }
        return .ready(surfaceProof)
    }

    private static func renderPlacementIsCompatible(
        _ current: SuggestionPlacement,
        _ fitted: SuggestionPlacement,
        requiredInlineWidth: CGFloat
    ) -> Bool {
        return SuggestionRenderPlacementCompatibility.isCompatible(
            current,
            fitted,
            requiredInlineWidth: requiredInlineWidth
        )
    }

    /// A projected proof may be ahead of a lagging live draft, so the two caret X
    /// positions are expected to differ. Reuse is safe only while both
    /// placements still prove the same host line endpoint, frame, exact style,
    /// and enough width for the already-authorized display plan.
    private static func projectedLagPlacementIsCompatible(
        _ current: SuggestionPlacement,
        projected: SuggestionPlacement,
        requiredInlineWidth: CGFloat
    ) -> Bool {
        guard requiredInlineWidth.isFinite,
              requiredInlineWidth >= 0,
              projected.remainingInlineWidth + 0.5 >= requiredInlineWidth,
              current.remainingInlineWidth + 0.5 >= projected.remainingInlineWidth,
              stableRenderFontName(current.fontName, projected.fontName),
              stableRenderMetric(current.fontSize, projected.fontSize),
              stableRenderMetric(current.lineHeight, projected.lineHeight) else {
            return false
        }

        // The projected placement itself is reused rather than rebased, so
        // geometry may drift by less than half a backing pixel only.
        let positionTolerance: CGFloat = 0.25
        let currentInlineEnd = current.caretRect.maxX + current.remainingInlineWidth
        let projectedInlineEnd =
            projected.caretRect.maxX + projected.remainingInlineWidth

        return rectIsStable(
            current.composeFrame,
            projected.composeFrame,
            tolerance: positionTolerance
        ) &&
            abs(current.caretRect.minY - projected.caretRect.minY) <= positionTolerance &&
            abs(current.caretRect.width - projected.caretRect.width) <= positionTolerance &&
            abs(current.caretRect.height - projected.caretRect.height) <= positionTolerance &&
            abs(currentInlineEnd - projectedInlineEnd) <= positionTolerance
    }

    private static func rectIsStable(
        _ current: CGRect,
        _ projected: CGRect,
        tolerance: CGFloat
    ) -> Bool {
        abs(current.minX - projected.minX) <= tolerance &&
            abs(current.minY - projected.minY) <= tolerance &&
            abs(current.width - projected.width) <= tolerance &&
            abs(current.height - projected.height) <= tolerance
    }

    private static func stableRenderFontName(
        _ current: String?,
        _ projected: String?
    ) -> Bool {
        switch (current, projected) {
        case (nil, nil):
            return true
        case let (current?, projected?):
            return current.caseInsensitiveCompare(projected) == .orderedSame
        default:
            return false
        }
    }

    private static func stableRenderMetric(
        _ current: CGFloat?,
        _ projected: CGFloat?
    ) -> Bool {
        switch (current, projected) {
        case (nil, nil):
            return true
        case let (current?, projected?):
            return abs(current - projected) <= 0.05
        default:
            return false
        }
    }
}

public enum SuggestionInjectionProofResolver {
    public static func canInject(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        placementCompatibility: SuggestionPlacementCompatibilityCheck =
            SuggestionInjectionPlacementCompatibility.isCompatible
    ) -> Bool {
        if let liveObservation =
            liveSurface.surroundingContextObservationRevision,
           currentProof.surroundingContextObservationRevision !=
               liveObservation ||
               renderedProof.surroundingContextObservationRevision !=
               liveObservation {
            return false
        }
        if currentProof.proofKind == .projected {
            return canInjectProjectedProof(
                liveSurface: liveSurface,
                currentProof: currentProof,
                renderedProof: renderedProof,
                placementCompatibility: placementCompatibility
            )
        }

        guard let currentPlacement = currentProof.placement,
              let renderedPlacement = renderedProof.placement else {
            return false
        }
        return liveSurface.surfaceID == currentProof.surfaceID &&
            currentProof.surfaceID == renderedProof.surfaceID &&
            SuggestionTextBytes.equals(
                liveSurface.draft,
                currentProof.draft
            ) &&
            currentProof.canInject &&
            renderedProof.canInject &&
            liveSurface.canInject &&
            placementCompatibility(currentPlacement, renderedPlacement) &&
            liveSurface.placement.map {
                placementCompatibility($0, renderedPlacement)
            } == true
    }

    private static func canInjectProjectedProof(
        liveSurface: SuggestionSurfaceState,
        currentProof: SuggestionSurfaceState,
        renderedProof: SuggestionSurfaceState,
        placementCompatibility: SuggestionPlacementCompatibilityCheck
    ) -> Bool {
        guard let currentPlacement = currentProof.placement,
              let renderedPlacement = renderedProof.placement,
              let livePlacement = liveSurface.placement,
              currentProof.canInject,
              renderedProof.canInject,
              liveSurface.canInject,
              liveSurface.surfaceID == currentProof.surfaceID,
              renderedProof.surfaceID == currentProof.surfaceID,
              placementCompatibility(currentPlacement, renderedPlacement),
              placementCompatibility(livePlacement, renderedPlacement) else {
            return false
        }
        if SuggestionTextBytes.equals(
            liveSurface.draft,
            currentProof.draft
        ),
           SuggestionTextBytes.equals(
               renderedProof.draft,
               currentProof.draft
           ) {
            return true
        }

        guard let projectionBaseDraft = currentProof.projectionBaseDraft,
              !projectionBaseDraft.isEmpty,
              SuggestionTextBytes.hasPrefix(
                  currentProof.draft,
                  projectionBaseDraft
              ),
              SuggestionTextBytes.count(liveSurface.draft) >=
                  SuggestionTextBytes.count(projectionBaseDraft),
              SuggestionTextBytes.hasPrefix(
                  liveSurface.draft,
                  projectionBaseDraft
              ),
              SuggestionTextBytes.hasPrefix(
                  currentProof.draft,
                  liveSurface.draft
              ),
              SuggestionTextBytes.equals(
                  currentProof.draft,
                  renderedProof.draft
              ) || SuggestionTextBytes.hasPrefix(
                  currentProof.draft,
                  renderedProof.draft
              ) else {
            return false
        }
        return true
    }
}
