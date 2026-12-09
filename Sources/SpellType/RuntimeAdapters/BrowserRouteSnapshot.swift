import Darwin
import SpellTypeSurfaceAdapters

enum RuntimeBrowserRouteUnavailableReason:
    String,
    Equatable,
    Sendable {
    case processUnavailable
    case processLaunchIdentityUnavailable
    case processBundleMismatch
    case focusedElementMissing
    case focusedWindowMissing
    case focusedWebAreaMissing
    case focusedIdentityUnavailable
    case routeURLMissing
}

enum RuntimeBrowserRouteAvailability:
    Equatable,
    Sendable {
    case available(url: String)
    case unavailable(
        RuntimeBrowserRouteUnavailableReason
    )

    var pretypingRouteAcquisitionState:
        RuntimePretypingRouteAcquisitionState {
        switch self {
        case .available:
            return .available
        case .unavailable(.focusedWindowMissing):
            return .transientlyUnavailable
        case .unavailable:
            return .definitivelyUnavailable
        }
    }
}

/// App-neutral runtime handoff for one focus-scoped browser observation.
///
/// SurfaceAdapters own the host root, route lookup, process/focus identity, and
/// validation. Runtime owns only the observation lifecycle and adapter
/// selection.
@MainActor
struct RuntimeBrowserRouteSnapshot {
    let observation: BrowserHostObservation

    var processIdentifier: pid_t {
        observation.processIdentity
            .processIdentifier
    }

    var targetBundleId: String {
        observation.processIdentity
            .targetBundleId
    }

    var availability:
        RuntimeBrowserRouteAvailability {
        switch observation.routeEvidence {
        case .available(let proof):
            return .available(url: proof.url)
        case .unavailable(let reason):
            let runtimeReason:
                RuntimeBrowserRouteUnavailableReason
            switch reason {
            case .processUnavailable:
                runtimeReason =
                    .processUnavailable
            case .processLaunchIdentityUnavailable:
                runtimeReason =
                    .processLaunchIdentityUnavailable
            case .processBundleMismatch:
                runtimeReason =
                    .processBundleMismatch
            case .focusedElementMissing:
                runtimeReason =
                    .focusedElementMissing
            case .focusedWindowMissing:
                runtimeReason =
                    .focusedWindowMissing
            case .focusedWebAreaMissing:
                runtimeReason =
                    .focusedWebAreaMissing
            case .focusedIdentityUnavailable:
                runtimeReason =
                    .focusedIdentityUnavailable
            case .routeURLMissing:
                runtimeReason =
                    .routeURLMissing
            }
            return .unavailable(runtimeReason)
        }
    }

    var url: String? {
        guard case .available(let url) =
                availability else {
            return nil
        }
        return url
    }

    /// Host-specific route-publication evidence is translated below the
    /// Application boundary. RuntimePipelineRouter consumes only the common
    /// acquisition state and never interprets browser AX failure reasons.
    var pretypingRouteAcquisitionState:
        RuntimePretypingRouteAcquisitionState {
        availability.pretypingRouteAcquisitionState
    }

    func hasSameHostIdentity(
        as other: RuntimeBrowserRouteSnapshot
    ) -> Bool {
        guard observation.processIdentity ==
                other.observation.processIdentity,
              let focusedWindowIdentity =
                observation.focusIdentity
                    .focusedWindowIdentity,
              focusedWindowIdentity ==
                other.observation.focusIdentity
                    .focusedWindowIdentity else {
            return false
        }
        if let retainedSelectedRouteIdentity =
                other.observation.focusIdentity
                    .selectedRouteIdentity {
            guard observation.focusIdentity
                    .focusedElementIdentity ==
                        other.observation
                            .focusIdentity
                            .focusedElementIdentity,
                  observation.focusIdentity
                    .selectedRouteIdentity ==
                        retainedSelectedRouteIdentity else {
                return false
            }
            if let retainedSelectedTabIdentity =
                    other.observation
                        .focusIdentity
                        .selectedTabIdentity {
                return observation
                    .focusIdentity
                    .selectedTabIdentity ==
                        retainedSelectedTabIdentity
            }
            return true
        }
        guard let focusedElementIdentity =
                observation.focusIdentity
                    .focusedElementIdentity,
              focusedElementIdentity ==
                other.observation.focusIdentity
                    .focusedElementIdentity else {
            return false
        }
        // This comparison is intentionally asymmetric: `self` is the fresh
        // failed observation and `other` is retained available proof. For a
        // focused-content route, failure to recover the web area does not
        // disprove exact process/window/element identity. Selected-address
        // fallback above instead requires its stable route element identity.
        if let focusedWebAreaIdentity =
                observation.focusIdentity
                    .focusedWebAreaIdentity {
            return focusedWebAreaIdentity ==
                other.observation.focusIdentity
                    .focusedWebAreaIdentity
        }
        return true
    }
}

@MainActor
enum RuntimeBrowserRouteSnapshotProvider {
    static func read(
        processIdentifier: pid_t,
        targetBundleId: String
    ) -> RuntimeBrowserRouteSnapshot {
        let observation =
            BrowserHostObservationProvider.observe(
            processIdentifier: processIdentifier,
            targetBundleId: targetBundleId
        )
        return RuntimeBrowserRouteSnapshot(
            observation: observation
        )
    }
}
