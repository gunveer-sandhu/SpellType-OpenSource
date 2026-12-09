import Darwin
import SpellTypeAutoComplete
import SpellTypeInputEvents

public enum RuntimeAdapterRoutingDecision: Equatable, Sendable {
    case handle
    case skip
    case deferToBundleMatch
}

/// App-neutral route-publication truth used only by the bounded pretyping
/// acquisition loop. Product and host adapters map their own evidence into this
/// contract; Application never interprets AX or host-specific failure reasons.
public enum RuntimePretypingRouteAcquisitionState:
    Equatable,
    Sendable
{
    case notApplicable
    case available
    case transientlyUnavailable
    case definitivelyUnavailable
}

public enum RuntimeFocusBoundaryKind: Equatable, Sendable {
    case appSwitch
    /// The app switch was observed while an exact physical pointer route was
    /// already open. Runtime may reset the previous app while preserving only
    /// the adapter state owned by this gesture.
    case appSwitchWithinPointerGesture(
        gestureIdentifier: UInt64
    )
    case mouseFocusChanged
    /// A physical pointer gesture became a drag. The host may now own a
    /// selection, caret, or geometry state that was not true at mouse-down, so
    /// cached surface projection is no longer authoritative.
    case pointerDrag(gestureIdentifier: UInt64)
    /// The low-level event tap lost pointer-capture continuity before it could
    /// prove a physical up. Nil means no open gesture was visible to the
    /// capture fanout, so Runtime must still fail closed on any stale route.
    case pointerCaptureCancelled(
        gestureIdentifier: UInt64?
    )
}

public enum RuntimeResetKind: Equatable, Sendable {
    case requested
    case focusBoundary(RuntimeFocusBoundaryKind)
    case adapterSwitch(nextAdapterID: String)
    case targetUnavailable
    case other
}

/// Typed runtime reset meaning with a separate content-free diagnostic label.
/// Runtime adapters may make preservation decisions from `kind`; diagnostic
/// wording is not a behavioral contract.
public struct RuntimeResetContext: Equatable, Sendable {
    public let kind: RuntimeResetKind
    public let diagnosticReason: String

    public init(
        kind: RuntimeResetKind,
        diagnosticReason: String
    ) {
        self.kind = kind
        self.diagnosticReason = diagnosticReason
    }

    public static func legacy(_ diagnosticReason: String) -> Self {
        RuntimeResetContext(
            kind: .other,
            diagnosticReason: diagnosticReason
        )
    }
}

/// The target-state result of an ordered-input physical suggestion clear.
///
/// Callers care whether the overlay is proven empty, not whether this exact
/// invocation performed the mutation. Keeping `alreadyEmpty` distinct makes
/// that idempotent contract explicit and prevents a no-op acknowledgement from
/// being mistaken for a semantic runtime failure.
public enum RuntimePhysicalSuggestionClearSettlement:
    String,
    Equatable,
    Sendable {
    case cleared
    case alreadyEmpty
    case deferred
    case notCommitted

    public var confirmsPhysicalDisplayEmpty: Bool {
        switch self {
        case .cleared, .alreadyEmpty:
            true
        case .deferred, .notCommitted:
            false
        }
    }
}

@MainActor
public protocol RuntimeAdapter: AnyObject {
    var runtimeAdapterID: String { get }
    var supportsPretypingSurfaceAcquisition: Bool { get }
    /// Requests host settlement before a typed pretyping acquisition. The
    /// common input and routing layers treat this as generic adapter policy
    /// and do not identify concrete hosts or products.
    func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64
    /// Opts a supported host into one bounded retry when pretyping route
    /// publication is explicitly transient before adapter selection.
    func pretypingRouteAcquisitionRetryDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64
    /// Classifies the exact route observation cached for `refresh`. Only an
    /// explicit transient result is eligible for the bounded retry above.
    func pretypingRouteAcquisitionState(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> RuntimePretypingRouteAcquisitionState
    /// Opts into copying only provisional host-delivered drag proof before
    /// normal pointer routing has bound the gesture. Product behavior remains
    /// unavailable until the exact routed gesture reaches the adapter.
    var supportsPreRoutingHostDeliveredPointerDragCapture: Bool { get }
    /// Exact process ownership for one protected interaction lifecycle.
    /// Adapters must return nil as soon as that lifecycle ends.
    var protectedInteractionTargetProcessIdentifier: pid_t? {
        get
    }

    func canHandle(targetBundleId: String) -> Bool
    func routingDecision(for event: KeystrokeEvent, targetBundleId: String) -> RuntimeAdapterRoutingDecision
    func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision
    func routingDecision(for refresh: RuntimeSurfaceProofRefresh, targetBundleId: String) -> RuntimeAdapterRoutingDecision
    func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String
    ) async
    func observePointerEvent(
        _ observation: PointerEventObservation,
        targetBundleId: String
    ) async
    func observeHostDeliveredPointerDrag(
        _ observation: PointerEventObservation,
        targetBundleId: String
    )
    func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String
    )
    func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async
    /// Clears only the concrete suggestion overlay. This must not cancel model
    /// work, reset the semantic AutoComplete session, or discard reversible
    /// accepted-text state.
    func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement
    func cancelPendingWork(reason: String)
    func cancelPendingWork(context: RuntimeResetContext)
    func reset(surfaceID: String?, reason: String) async
    func reset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) async
}

/// Browser adapters consume event-local route truth through this narrower
/// contract so sibling adapters do not repeat the same host AX route read.
@MainActor
protocol RuntimeBrowserRoutingAdapter: RuntimeAdapter {
    func bindBrowserHostObservation(
        _ browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot
    )

    func clearBrowserHostObservation()

    func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision

    func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision

    func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision
}

public extension RuntimeAdapter {
    var protectedInteractionTargetProcessIdentifier: pid_t? {
        nil
    }

    /// Prove supported surfaces before the first character so the common
    /// engine can project locally without paying first-read latency. A host
    /// with a demonstrated incompatibility must opt out explicitly.
    var supportsPretypingSurfaceAcquisition: Bool { true }

    func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        _ = refresh
        return 0
    }

    func pretypingRouteAcquisitionRetryDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        _ = refresh
        return 0
    }

    func pretypingRouteAcquisitionState(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> RuntimePretypingRouteAcquisitionState {
        _ = refresh
        return .notApplicable
    }

    var supportsPreRoutingHostDeliveredPointerDragCapture: Bool {
        false
    }

    func routingDecision(for event: KeystrokeEvent, targetBundleId: String) -> RuntimeAdapterRoutingDecision {
        _ = event
        return canHandle(targetBundleId: targetBundleId) ? .deferToBundleMatch : .skip
    }

    func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        _ = observation
        return canHandle(targetBundleId: targetBundleId)
            ? .deferToBundleMatch
            : .skip
    }

    func routingDecision(for refresh: RuntimeSurfaceProofRefresh, targetBundleId: String) -> RuntimeAdapterRoutingDecision {
        _ = refresh
        return canHandle(targetBundleId: targetBundleId) ? .deferToBundleMatch : .skip
    }

    func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String
    ) {
        _ = event
        _ = targetBundleId
    }

    func observePointerEvent(
        _ observation: PointerEventObservation,
        targetBundleId: String
    ) async {
        _ = observation
        _ = targetBundleId
    }

    func observeHostDeliveredPointerDrag(
        _ observation: PointerEventObservation,
        targetBundleId: String
    ) {
        _ = observation
        _ = targetBundleId
    }

    func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        .notCommitted
    }

    func cancelPendingWork(context: RuntimeResetContext) {
        cancelPendingWork(reason: context.diagnosticReason)
    }

    func reset(
        surfaceID: String?,
        context: RuntimeResetContext
    ) async {
        await reset(
            surfaceID: surfaceID,
            reason: context.diagnosticReason
        )
    }

    func reset(surfaceID: String?) async {
        await reset(
            surfaceID: surfaceID,
            context: RuntimeResetContext(
                kind: .requested,
                diagnosticReason: "resetRequested"
            )
        )
    }
}
