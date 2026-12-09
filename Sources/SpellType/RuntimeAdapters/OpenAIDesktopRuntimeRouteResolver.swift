import Dispatch
import Foundation
import SpellTypeInputEvents
import SpellTypeSurfaceAdapters

enum OpenAIDesktopRuntimeSchedulingPolicy {
    /// Chromium can report the newly frontmost OpenAI app before its focused
    /// accessibility subtree is published. This off-main scheduling window
    /// is shared by both unified-desktop product adapters and paid only on an
    /// app switch, before physical typing depends on the route.
    static let appSwitchPretypingAcquisitionDelayNanoseconds: UInt64 =
        80_000_000

    static func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        guard refresh.isPretypingSurfaceAcquisition,
              refresh.reason == .appSwitch else {
            return 0
        }
        return appSwitchPretypingAcquisitionDelayNanoseconds
    }

    static func pretypingRouteAcquisitionRetryDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        pretypingSurfaceAcquisitionDelayNanoseconds(
            for: refresh
        )
    }
}

@MainActor
public final class OpenAIDesktopRuntimeRouteResolver {
    public typealias RouteReader = @MainActor (pid_t) -> OpenAIDesktopSurfaceRoute

    typealias RouteProbeReader =
        @MainActor (
            pid_t,
            OpenAIDesktopRouteReadIntent
        ) -> OpenAIDesktopRouteProbe
    typealias CachedFocusValidator = @MainActor (
        pid_t,
        OpenAIDesktopSurfaceRoute,
        OpenAIDesktopRouteFocusToken
    ) -> OpenAIDesktopCachedFocusValidation

    private struct EventKey: Equatable {
        let processIdentifier: pid_t
        let timestamp: CFAbsoluteTime
        let sourceTimestampUptimeNanoseconds: UInt64?
        let keyCode: UInt16
    }

    private struct RefreshKey: Equatable {
        let routingIdentifier: UUID
        let processIdentifier: pid_t
    }

    private struct CachedRefreshRoute {
        let key: RefreshKey
        let route: OpenAIDesktopSurfaceRoute
        let acquisitionDisposition:
            OpenAIDesktopRouteAcquisitionDisposition
        /// The route read may prime typing only when no physical focus
        /// boundary was captured during that read. Cache the original proof;
        /// never re-stamp this immutable refresh fact after an await.
        let stableFocusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot?
    }

    private struct ResolvedRoute {
        let route: OpenAIDesktopSurfaceRoute
        let acquisitionDisposition:
            OpenAIDesktopRouteAcquisitionDisposition
    }

    private struct TypingRouteCache {
        let processIdentifier: pid_t
        let route: OpenAIDesktopSurfaceRoute
        let focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot
        let expiresAtUptimeNanoseconds: UInt64
    }

    private struct PointerRouteSnapshot {
        let observation: PointerEventObservation
        let route: OpenAIDesktopSurfaceRoute
    }

    private let routeProbeReader: RouteProbeReader
    private let cachedFocusValidator: CachedFocusValidator
    private var cachedEventRoute: (key: EventKey, route: OpenAIDesktopSurfaceRoute)?
    private var cachedRefreshRoute: CachedRefreshRoute?
    private var cachedPointerRoute: PointerRouteSnapshot?
    private var typingRouteCache: TypingRouteCache?
    private var cachedFocusRoute: (
        processIdentifier: pid_t,
        route: OpenAIDesktopSurfaceRoute,
        token: OpenAIDesktopRouteFocusToken
    )?
    private static let typingRouteCacheIdleNanoseconds: UInt64 =
        30_000_000_000
    public convenience init() {
        let liveRouteProbe =
            OpenAIDesktopLiveRouteProbe()
        self.init(
            routeProbeReader: {
                processIdentifier,
                intent in
                liveRouteProbe.read(
                    processIdentifier:
                        processIdentifier,
                    intent: intent
                )
            },
            cachedFocusValidator: { processIdentifier, route, token in
                liveRouteProbe.validate(
                    token,
                    processIdentifier: processIdentifier,
                    expectedRoute: route
                )
            }
        )
    }

    public convenience init(routeReader: @escaping RouteReader) {
        self.init(
            routeProbeReader: { processIdentifier, _ in
                OpenAIDesktopRouteProbe(
                    route: routeReader(processIdentifier),
                    acquisitionDisposition:
                        .definitivelyUnsupported,
                    focusToken: nil
                )
            },
            cachedFocusValidator: { _, _, _ in .invalid }
        )
    }

    init(
        routeProbeReader: @escaping RouteProbeReader,
        cachedFocusValidator: @escaping CachedFocusValidator
    ) {
        self.routeProbeReader = routeProbeReader
        self.cachedFocusValidator = cachedFocusValidator
    }

    public func route(for event: KeystrokeEvent) -> OpenAIDesktopSurfaceRoute {
        guard let processIdentifier = event.targetProcessIdentifier else {
            return .unsupported
        }
        let key = EventKey(
            processIdentifier: processIdentifier,
            timestamp: event.timestamp,
            sourceTimestampUptimeNanoseconds: event.sourceTimestampUptimeNanoseconds,
            keyCode: event.keyCode
        )
        if let cachedEventRoute, cachedEventRoute.key == key {
            return cachedEventRoute.route
        }
        let canReuseRouteDuringTyping =
            Self.canReuseRouteDuringTyping(event)
        let now = DispatchTime.now().uptimeNanoseconds
        let currentFocusBoundarySnapshot =
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        if canReuseRouteDuringTyping,
           let typingRouteCache,
           typingRouteCache.processIdentifier == processIdentifier,
           typingRouteCache.focusBoundarySnapshot ==
                currentFocusBoundarySnapshot,
           now <= typingRouteCache.expiresAtUptimeNanoseconds,
           Self.isSupportedTypingRoute(typingRouteCache.route) {
            cachedEventRoute = (key, typingRouteCache.route)
            rememberTypingRoute(
                typingRouteCache.route,
                processIdentifier: processIdentifier,
                focusBoundarySnapshot:
                    currentFocusBoundarySnapshot,
                now: now
            )
            RuntimePipelineDiagnostics.record(
                "openAIDesktop.route.typingCacheHit",
                appBundleId:
                    OpenAIDesktopAppIdentity.bundleId,
                fields: [
                    "processIdentifier":
                        String(processIdentifier),
                    "route":
                        String(
                            describing:
                                typingRouteCache.route
                        ),
                ]
            )
            return typingRouteCache.route
        }
        if canReuseRouteDuringTyping,
           let typingRouteCache {
            let rejectionReason: String
            if typingRouteCache.processIdentifier !=
                processIdentifier {
                rejectionReason = "processMismatch"
            } else if typingRouteCache.focusBoundarySnapshot !=
                        currentFocusBoundarySnapshot {
                rejectionReason = "focusBoundaryAdvanced"
            } else if now >
                        typingRouteCache.expiresAtUptimeNanoseconds {
                rejectionReason = "expired"
            } else {
                rejectionReason = "unsupportedRoute"
            }
            RuntimePipelineDiagnostics.record(
                "openAIDesktop.route.typingCacheRejected",
                appBundleId:
                    OpenAIDesktopAppIdentity.bundleId,
                fields: [
                    "processIdentifier":
                        String(processIdentifier),
                    "reason": rejectionReason,
                ]
            )
        }
        typingRouteCache = nil
        let focusBoundarySnapshotBeforeRead =
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        let resolvedRoute = resolvedRoute(
            processIdentifier: processIdentifier,
            source: "event"
        )
        let focusBoundarySnapshotAfterRead =
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        let route = focusBoundarySnapshotBeforeRead ==
            focusBoundarySnapshotAfterRead
            ? resolvedRoute
            : .unsupported
        if canReuseRouteDuringTyping,
           Self.isSupportedTypingRoute(route),
           focusBoundarySnapshotBeforeRead ==
                focusBoundarySnapshotAfterRead {
            rememberTypingRoute(
                route,
                processIdentifier: processIdentifier,
                focusBoundarySnapshot:
                    focusBoundarySnapshotBeforeRead
            )
        } else if focusBoundarySnapshotBeforeRead !=
                    focusBoundarySnapshotAfterRead {
            cachedFocusRoute = nil
        }
        cachedEventRoute = (key, route)
        return route
    }

    public func route(
        for observation: PointerEventObservation
    ) -> OpenAIDesktopSurfaceRoute {
        // InputMonitor assigns a non-zero sequence exactly once to every live
        // observation. All adapters participating in routing, plus the chosen
        // adapter's event handler, must consume the same route fact even if
        // the host changes focus while the event is being dispatched.
        if observation.sequence > 0,
           let cachedPointerRoute,
           cachedPointerRoute.observation == observation {
            return cachedPointerRoute.route
        }
        // A pointer observation carries capture-time identity, not proof that
        // host focus has settled by the time Application consumes it. Never
        // prime subsequent typing from this route; the explicit post-delivery
        // focus refresh establishes that route.
        typingRouteCache = nil
        guard let processIdentifier = observation.targetProcessIdentifier else {
            return .unsupported
        }
        let route = resolvedRoute(
            processIdentifier: processIdentifier,
            source: "pointerEvent"
        )
        if observation.sequence > 0 {
            cachedPointerRoute = PointerRouteSnapshot(
                observation: observation,
                route: route
            )
        }
        return route
    }

    public func route(for refresh: RuntimeSurfaceProofRefresh) -> OpenAIDesktopSurfaceRoute {
        refreshRoute(for: refresh).route
    }

    public func pretypingRouteAcquisitionState(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> RuntimePretypingRouteAcquisitionState {
        guard refresh.isPretypingSurfaceAcquisition,
              refresh.reason == .appSwitch else {
            return .notApplicable
        }
        guard refresh.targetProcessIdentifier != nil else {
            return .definitivelyUnavailable
        }
        let refreshRoute = refreshRoute(for: refresh)
        guard refreshRoute.stableFocusBoundarySnapshot != nil else {
            return .transientlyUnavailable
        }
        switch refreshRoute.acquisitionDisposition {
        case .available:
            return .available
        case .transientlyUnavailable:
            return .transientlyUnavailable
        case .definitivelyUnsupported:
            return .definitivelyUnavailable
        }
    }

    private func refreshRoute(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> CachedRefreshRoute {
        // A guarded pretyping acquisition is the authoritative route proof
        // after app, pointer-focus, or non-text focus boundaries. Prime the
        // focus-fenced typing cache from that proof so the next character does
        // not repeat surface acquisition work on the physical-input path.
        let shouldPrimeTypingRoute =
            refresh.isPretypingSurfaceAcquisition
        switch refresh.reason {
        case .viewportChanged, .caretMoved, .hostTextSettled:
            break
        case .appSwitch, .mouseFocusChanged, .nonTextKeyCommand:
            typingRouteCache = nil
        }
        guard let processIdentifier = refresh.targetProcessIdentifier else {
            return CachedRefreshRoute(
                key: RefreshKey(
                    routingIdentifier:
                        refresh.routingIdentifier,
                    processIdentifier: 0
                ),
                route: .unsupported,
                acquisitionDisposition:
                    .definitivelyUnsupported,
                stableFocusBoundarySnapshot: nil
            )
        }
        let key = RefreshKey(
            routingIdentifier: refresh.routingIdentifier,
            processIdentifier: processIdentifier
        )
        if let cachedRefreshRoute, cachedRefreshRoute.key == key {
            let currentFocusBoundarySnapshot =
                HostFocusBoundaryCaptureFence.snapshot(
                    for: processIdentifier
                )
            let cachedRefreshRoute =
                revalidatedCachedRefreshRoute(
                    cachedRefreshRoute,
                    currentFocusBoundarySnapshot:
                        currentFocusBoundarySnapshot
                )
            self.cachedRefreshRoute = cachedRefreshRoute
            primeTypingRouteIfCurrent(
                cachedRefreshRoute,
                processIdentifier: processIdentifier,
                shouldPrime: shouldPrimeTypingRoute
            )
            return cachedRefreshRoute
        }
        let focusBoundarySnapshotBeforeRead =
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        let resolvedRoute = resolvedRouteWithDisposition(
            processIdentifier: processIdentifier,
            source: "surfaceProofRefresh",
            readIntent:
                refresh.isPretypingSurfaceAcquisition
                    ? .pretypingSurfaceAcquisition
                    : .interactive
        )
        let focusBoundarySnapshotAfterRead =
            HostFocusBoundaryCaptureFence.snapshot(
                for: processIdentifier
            )
        let stableFocusBoundarySnapshot =
            focusBoundarySnapshotBeforeRead ==
                focusBoundarySnapshotAfterRead
                ? focusBoundarySnapshotBeforeRead
                : nil
        let route = stableFocusBoundarySnapshot == nil
            ? OpenAIDesktopSurfaceRoute.unsupported
            : resolvedRoute.route
        let acquisitionDisposition =
            resolvedRoute.acquisitionDisposition
        if stableFocusBoundarySnapshot == nil {
            cachedFocusRoute = nil
        }
        let cachedRefreshRoute = CachedRefreshRoute(
            key: key,
            route: route,
            acquisitionDisposition:
                acquisitionDisposition,
            stableFocusBoundarySnapshot:
                stableFocusBoundarySnapshot
        )
        primeTypingRouteIfCurrent(
            cachedRefreshRoute,
            processIdentifier: processIdentifier,
            shouldPrime: shouldPrimeTypingRoute
        )
        self.cachedRefreshRoute = cachedRefreshRoute
        return cachedRefreshRoute
    }

    /// A refresh route is one immutable observation shared by the sibling
    /// Codex and ChatGPT adapters. If a physical focus boundary advances after
    /// that observation, invalidate the shared fact in place; never reread it
    /// under the same routing identity or let either sibling replay ownership
    /// from the stale proof.
    private func revalidatedCachedRefreshRoute(
        _ cachedRefreshRoute: CachedRefreshRoute,
        currentFocusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot
    ) -> CachedRefreshRoute {
        guard let stableFocusBoundarySnapshot =
                cachedRefreshRoute
                    .stableFocusBoundarySnapshot,
              stableFocusBoundarySnapshot !=
                currentFocusBoundarySnapshot else {
            return cachedRefreshRoute
        }
        cachedFocusRoute = nil
        typingRouteCache = nil
        return CachedRefreshRoute(
            key: cachedRefreshRoute.key,
            route: .unsupported,
            acquisitionDisposition:
                cachedRefreshRoute
                    .acquisitionDisposition,
            stableFocusBoundarySnapshot: nil
        )
    }

    /// Records a route proven by a product-specific focused-editor binding.
    /// The cache remains process-, focus-boundary-, and idle-time-bound.
    public func noteProvenFocusedRoute(
        _ route: OpenAIDesktopSurfaceRoute,
        processIdentifier: pid_t,
        stableFocusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot
    ) {
        guard processIdentifier > 0,
              Self.isSupportedTypingRoute(route),
              HostFocusBoundaryCaptureFence.snapshot(
                  for: processIdentifier
              ) == stableFocusBoundarySnapshot else {
            typingRouteCache = nil
            return
        }
        rememberTypingRoute(
            route,
            processIdentifier: processIdentifier,
            focusBoundarySnapshot:
                stableFocusBoundarySnapshot
        )
    }

    /// Captured acceptance Tab bypasses ordinary adapter selection so it can
    /// be delivered to the exact display publisher. Once that ordered input
    /// resolves, retire only the typing shortcut: a subsequent character may
    /// belong to the unified app's sibling surface even when macOS did not
    /// publish a separate pointer focus boundary. Keep the opaque focus token
    /// so the next route can still use guarded validation.
    func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        handledRoute: OpenAIDesktopSurfaceRoute
    ) {
        guard case .tab = event.type,
              Self.isSupportedTypingRoute(handledRoute),
              let cachedTypingRoute = typingRouteCache else {
            return
        }
        // InputController may repair a missing target PID before delivering
        // the captured Tab, while its completion callback intentionally keeps
        // the original capture fact. The resolver owns only one typing cache,
        // so clearing that shortcut is both conservative and sufficient.
        typingRouteCache = nil
        RuntimePipelineDiagnostics.record(
            "openAIDesktop.route.typingCacheRetired",
            appBundleId:
                OpenAIDesktopAppIdentity.bundleId,
            fields: [
                "processIdentifier":
                    String(
                        cachedTypingRoute
                            .processIdentifier
                    ),
                "reason": "capturedTabResolved",
                "handledRoute":
                    String(describing: handledRoute),
                "eventHasProcessIdentifier":
                    RuntimePipelineDiagnostics.bool(
                        event.targetProcessIdentifier != nil
                    ),
            ]
        )
    }

    private func resolvedRoute(
        processIdentifier: pid_t,
        source: String,
        readIntent: OpenAIDesktopRouteReadIntent = .interactive
    ) -> OpenAIDesktopSurfaceRoute {
        resolvedRouteWithDisposition(
            processIdentifier: processIdentifier,
            source: source,
            readIntent: readIntent
        ).route
    }

    private func resolvedRouteWithDisposition(
        processIdentifier: pid_t,
        source: String,
        readIntent: OpenAIDesktopRouteReadIntent = .interactive
    ) -> ResolvedRoute {
        if let cachedRoute = validatedCachedRoute(
            processIdentifier: processIdentifier,
            source: source
        ) {
            return ResolvedRoute(
                route: cachedRoute,
                acquisitionDisposition: .available
            )
        }
        let probe = readRoute(
            processIdentifier: processIdentifier,
            source: source,
            intent: readIntent
        )
        switch probe.route {
        case .codex, .chatGPT:
            if let token = probe.focusToken {
                cachedFocusRoute = (processIdentifier, probe.route, token)
            } else {
                cachedFocusRoute = nil
            }
        case .unsupported:
            cachedFocusRoute = nil
        }
        return ResolvedRoute(
            route: probe.route,
            acquisitionDisposition:
                probe.acquisitionDisposition
        )
    }

    private static func canReuseRouteDuringTyping(
        _ event: KeystrokeEvent
    ) -> Bool {
        guard event.modifiers.intersection([
            .command,
            .control,
            .option,
        ]).isEmpty else {
            return false
        }
        switch event.type {
        case .character, .backspace:
            return true
        case .enter, .tab, .escape, .navigation, .modifier,
             .systemKey:
            return false
        }
    }

    private static func isSupportedTypingRoute(
        _ route: OpenAIDesktopSurfaceRoute
    ) -> Bool {
        route == .codex || route == .chatGPT
    }

    private func rememberTypingRoute(
        _ route: OpenAIDesktopSurfaceRoute,
        processIdentifier: pid_t,
        focusBoundarySnapshot:
            HostFocusBoundaryCaptureFence.Snapshot,
        now: UInt64? = nil
    ) {
        guard Self.isSupportedTypingRoute(route) else {
            typingRouteCache = nil
            return
        }
        let now = now ??
            DispatchTime.now().uptimeNanoseconds
        typingRouteCache = TypingRouteCache(
            processIdentifier: processIdentifier,
            route: route,
            focusBoundarySnapshot: focusBoundarySnapshot,
            expiresAtUptimeNanoseconds:
                now &+
                Self.typingRouteCacheIdleNanoseconds
        )
    }

    private func primeTypingRouteIfCurrent(
        _ cachedRefreshRoute: CachedRefreshRoute,
        processIdentifier: pid_t,
        shouldPrime: Bool
    ) {
        guard shouldPrime,
              Self.isSupportedTypingRoute(
                  cachedRefreshRoute.route
              ),
              let provenSnapshot =
                cachedRefreshRoute
                    .stableFocusBoundarySnapshot,
              HostFocusBoundaryCaptureFence.snapshot(
                  for: processIdentifier
              ) == provenSnapshot else {
            return
        }
        rememberTypingRoute(
            cachedRefreshRoute.route,
            processIdentifier: processIdentifier,
            focusBoundarySnapshot: provenSnapshot
        )
    }

    private func validatedCachedRoute(
        processIdentifier: pid_t,
        source: String
    ) -> OpenAIDesktopSurfaceRoute? {
        guard let cachedFocusRoute,
              cachedFocusRoute.processIdentifier == processIdentifier else {
            self.cachedFocusRoute = nil
            return nil
        }
        switch cachedFocusValidator(
            processIdentifier,
            cachedFocusRoute.route,
            cachedFocusRoute.token
        ) {
        case .valid:
            RuntimePipelineDiagnostics.record(
                "openAIDesktop.route.cacheHit",
                appBundleId: OpenAIDesktopAppIdentity.bundleId,
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "source": source,
                    "route": String(describing: cachedFocusRoute.route),
                ]
            )
            return cachedFocusRoute.route
        case .routeChanged(let currentRoute):
            let requiresFullRead: Bool
            switch currentRoute {
            case .codex, .chatGPT:
                requiresFullRead = false
                self.cachedFocusRoute = (
                    processIdentifier,
                    currentRoute,
                    cachedFocusRoute.token
                )
            case .unsupported:
                requiresFullRead = true
                self.cachedFocusRoute = nil
            }
            RuntimePipelineDiagnostics.record(
                "openAIDesktop.route.cacheRouteChanged",
                appBundleId: OpenAIDesktopAppIdentity.bundleId,
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "source": source,
                    "previousRoute": String(describing: cachedFocusRoute.route),
                    "route": String(describing: currentRoute),
                ]
            )
            return requiresFullRead ? nil : currentRoute
        case .invalid:
            self.cachedFocusRoute = nil
            return nil
        }
    }

    private func readRoute(
        processIdentifier: pid_t,
        source: String,
        intent: OpenAIDesktopRouteReadIntent
    ) -> OpenAIDesktopRouteProbe {
        #if DEBUG
        let span = RuntimePipelineDiagnostics.beginSpan(
            "openAIDesktop.route.read",
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            budgetMs:
                intent == .pretypingSurfaceAcquisition
                    ? 200
                    : 8,
            fields: [
                "processIdentifier": String(processIdentifier),
                "source": source,
                "readIntent": intent.rawValue,
            ]
        )
        #endif
        let probe = routeProbeReader(
            processIdentifier,
            intent
        )
        #if DEBUG
        span.end(
            status: String(describing: probe.route),
            fields: [
                "processIdentifier": String(processIdentifier),
                "source": source,
                "route": String(describing: probe.route),
                "routeAcquisitionDisposition": String(
                    describing:
                        probe.acquisitionDisposition
                ),
                "hasFocusToken": RuntimePipelineDiagnostics.bool(probe.focusToken != nil),
                "readIntent": intent.rawValue,
            ]
        )
        #endif
        return probe
    }
}
