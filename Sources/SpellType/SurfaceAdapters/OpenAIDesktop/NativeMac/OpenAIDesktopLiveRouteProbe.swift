import ApplicationServices
import Darwin
import SpellTypeAccessibility

/// Opaque proof that a specific OpenAI Desktop editable, focus owner, and
/// focused window were structurally consistent during a route read. AX
/// elements never leave SurfaceAdapters through this type.
public final class OpenAIDesktopRouteFocusToken {
    fileprivate let processIdentifier: pid_t
    fileprivate let element: AXUIElement
    fileprivate let window: AXUIElement
    fileprivate let focusOwner: AXUIElement
    fileprivate let focusOwnerProof:
        OpenAIDesktopFocusOwnerProof

    fileprivate init(
        processIdentifier: pid_t,
        element: AXUIElement,
        window: AXUIElement,
        focusOwner: AXUIElement,
        focusOwnerProof: OpenAIDesktopFocusOwnerProof
    ) {
        self.processIdentifier = processIdentifier
        self.element = element
        self.window = window
        self.focusOwner = focusOwner
        self.focusOwnerProof = focusOwnerProof
    }
}

public struct OpenAIDesktopRouteProbe {
    public let route: OpenAIDesktopSurfaceRoute
    public let acquisitionDisposition:
        OpenAIDesktopRouteAcquisitionDisposition
    public let focusToken: OpenAIDesktopRouteFocusToken?
    public let routeProofVariant: OpenAIDesktopRouteProofVariant?

    public init(
        route: OpenAIDesktopSurfaceRoute,
        acquisitionDisposition:
            OpenAIDesktopRouteAcquisitionDisposition,
        focusToken: OpenAIDesktopRouteFocusToken?,
        routeProofVariant: OpenAIDesktopRouteProofVariant? = nil
    ) {
        self.route = route
        switch (route, acquisitionDisposition) {
        case (.unsupported, .available):
            // Fail closed if an injected or future reader violates the typed
            // contract. An unsupported route is never proof of availability.
            self.acquisitionDisposition =
                .definitivelyUnsupported
        case (.unsupported, _):
            self.acquisitionDisposition =
                acquisitionDisposition
        case (.codex, _), (.chatGPT, _):
            self.acquisitionDisposition = .available
        }
        self.focusToken = focusToken
        self.routeProofVariant =
            route == .unsupported ? nil : routeProofVariant
    }
}

public enum OpenAIDesktopCachedFocusValidation: Equatable {
    case valid
    case routeChanged(OpenAIDesktopSurfaceRoute)
    case invalid
}

/// Product-neutral scheduling intent for an OpenAI Desktop route read.
/// Interactive reads stay on the shortest bounded bridge allowance, while a
/// guarded pretyping acquisition may spend the settled allowance before any
/// physical key depends on the result.
public enum OpenAIDesktopRouteReadIntent: String, Equatable, Sendable {
    case interactive
    case pretypingSurfaceAcquisition
}

/// Executes OpenAI Desktop AX route reads and validates the opaque focus proof.
/// RuntimeAdapters retain only cache and event-routing policy.
@MainActor
public final class OpenAIDesktopLiveRouteProbe {
    typealias AccessibilityBridgeActivation =
        @MainActor (
            pid_t,
            Float
        ) -> AXEnhancedUserInterfaceActivationReport
    typealias RouteProbeReader =
        @MainActor (pid_t) -> OpenAIDesktopRouteProbe

    private struct AccessibilityBridgeState {
        let report: AXEnhancedUserInterfaceActivationReport
    }

    private let accessibilityBridgeActivation:
        AccessibilityBridgeActivation
    private let routeProbeReader: RouteProbeReader
    private static let interactiveBridgeActivationTimeout: Float =
        0.05
    /// Matches the Codex encyclopedia probe's proven activation allowance.
    /// This larger ceiling is used only before typing, never while dispatching
    /// a physical key.
    private static let settledBridgeActivationTimeout: Float =
        0.2

    public init() {
        let bridgeActivator =
            LiveAXHostAccessibilityBridgeActivator()
        accessibilityBridgeActivation = {
            processIdentifier,
            activationTimeout in
            let root =
                AXUIElementCreateApplication(
                    processIdentifier
                )
            return bridgeActivator
                .ensureChromiumEnhancedUserInterface(
                    on: root,
                    activationTimeout: activationTimeout
                )
        }
        routeProbeReader = { processIdentifier in
            Self.liveRouteProbe(
                processIdentifier: processIdentifier
            )
        }
    }

    init(
        accessibilityBridgeActivation:
            @escaping AccessibilityBridgeActivation,
        routeProbeReader: @escaping RouteProbeReader
    ) {
        self.accessibilityBridgeActivation =
            accessibilityBridgeActivation
        self.routeProbeReader = routeProbeReader
    }

    public func read(
        processIdentifier: pid_t,
        intent: OpenAIDesktopRouteReadIntent = .interactive
    ) -> OpenAIDesktopRouteProbe {
        let bridgeActivationTimeout =
            intent == .pretypingSurfaceAcquisition
                ? Self.settledBridgeActivationTimeout
                : Self.interactiveBridgeActivationTimeout
        let initialBridge = activateAccessibilityBridge(
            processIdentifier: processIdentifier,
            activationTimeout: bridgeActivationTimeout
        )
        var probe = routeProbeReader(processIdentifier)
        let routeWasRetried =
            probe.route == .unsupported &&
            probe.acquisitionDisposition.isTransient &&
            initialBridge.report.didEnable
        if routeWasRetried {
            // A successful transition can publish Chromium's tree after the
            // activation call returns. Retry only the route traversal; never
            // multiply the long activation write in one acquisition.
            probe = routeProbeReader(processIdentifier)
        }
        if probe.route == .unsupported,
           !initialBridge.report.isEnabled {
            probe = OpenAIDesktopRouteProbe(
                route: .unsupported,
                acquisitionDisposition:
                    .transientlyUnavailable(
                        .accessibilityBridgeUnavailable
                    ),
                focusToken: nil
            )
        }
        OpenAIDesktopSurfaceDiagnostics
            .recordRouteBridgeActivation(
                processIdentifier: processIdentifier,
                beforeValue:
                    initialBridge.report.beforeValue,
                beforeReadErrorCode:
                    initialBridge.report.beforeReadErrorCode,
                setErrorCode:
                    initialBridge.report.setErrorCode,
                afterValue:
                    initialBridge.report.afterValue,
                afterReadErrorCode:
                    initialBridge.report.afterReadErrorCode,
                isEnabled:
                    initialBridge.report.isEnabled,
                didEnable:
                    initialBridge.report.didEnable,
                routeWasRetried: routeWasRetried,
                route: probe.route,
                routeAcquisitionDisposition:
                    probe.acquisitionDisposition,
                routeProofVariant: probe.routeProofVariant,
                readIntent: intent,
                bridgeActivationTimeoutMilliseconds:
                    Int(bridgeActivationTimeout * 1_000)
            )
        return probe
    }

    public func validate(
        _ token: OpenAIDesktopRouteFocusToken,
        processIdentifier: pid_t,
        expectedRoute: OpenAIDesktopSurfaceRoute
    ) -> OpenAIDesktopCachedFocusValidation {
        guard token.processIdentifier == processIdentifier,
              Self.pid(of: token.element) ==
                processIdentifier,
              Self.pid(of: token.focusOwner) ==
                processIdentifier else {
            return .invalid
        }
        let reader = LiveAXReader()
        let root =
            AXUIElementCreateApplication(processIdentifier)
        guard let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute,
                  from: root,
                  timeout: 0.03
              ),
              let elementWindow = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: token.element,
                  timeout: 0.03
              ),
              reader.elementsEqual(
                  focusedWindow,
                  token.window
              ),
              reader.elementsEqual(
                  elementWindow,
                  token.window
              ),
              OpenAIDesktopSurfaceRouter.focusOwnerIsCurrent(
                  token.focusOwner,
                  proof: token.focusOwnerProof,
                  root: root,
                  focusedWindow: focusedWindow,
                  reader: reader
              ),
              Self.isElement(
                  token.element,
                  equalToOrDescendantOf:
                    token.focusOwner,
                  reader: reader
              ),
              let uniqueComposer =
                OpenAIDesktopSurfaceRouter.uniqueComposer(
                    inFocusOwner: token.focusOwner,
                    reader: reader
                ),
              reader.elementsEqual(
                  uniqueComposer,
                  token.element
              ) else {
            return .invalid
        }
        let currentRoute =
            OpenAIDesktopSurfaceRouter.route(
                forFocusedEditable: token.element,
                reader: reader
            )
        return currentRoute == expectedRoute
            ? .valid
            : .routeChanged(currentRoute)
    }

    private static func liveRouteProbe(
        processIdentifier: pid_t
    ) -> OpenAIDesktopRouteProbe {
        let root =
            AXUIElementCreateApplication(processIdentifier)
        let resolution =
            OpenAIDesktopSurfaceRouter.liveResolution(
                from: root
            )
        let token: OpenAIDesktopRouteFocusToken?
        if let element: AXUIElement =
                resolution.focusedEditable,
           let focusOwner = resolution.focusOwner,
           let focusOwnerProof =
                resolution.focusOwnerProof {
            token = Self.liveFocusToken(
                processIdentifier:
                    processIdentifier,
                element: element,
                focusOwner: focusOwner,
                focusOwnerProof: focusOwnerProof,
                root: root
            )
        } else {
            token = nil
        }
        return OpenAIDesktopRouteProbe(
            route: resolution.route,
            acquisitionDisposition:
                resolution.routeAcquisitionDisposition,
            focusToken: token,
            routeProofVariant: resolution.routeProofVariant
        )
    }

    private func activateAccessibilityBridge(
        processIdentifier: pid_t,
        activationTimeout: Float
    ) -> AccessibilityBridgeState {
        let report = accessibilityBridgeActivation(
            processIdentifier,
            activationTimeout
        )
        return AccessibilityBridgeState(report: report)
    }

    private static func liveFocusToken(
        processIdentifier: pid_t,
        element: AXUIElement,
        focusOwner: AXUIElement,
        focusOwnerProof:
            OpenAIDesktopFocusOwnerProof,
        root: AXUIElement
    ) -> OpenAIDesktopRouteFocusToken? {
        let reader = LiveAXReader()
        guard pid(of: element) == processIdentifier,
              pid(of: focusOwner) == processIdentifier,
              let window = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: element,
                  timeout: 0.03
              ),
              let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute,
                  from: root,
                  timeout: 0.03
              ),
              reader.elementsEqual(
                  focusedWindow,
                  window
              ),
              isElement(
                  element,
                  equalToOrDescendantOf: focusOwner,
                  reader: reader
              ),
              isElement(
                  focusOwner,
                  equalToOrDescendantOf: window,
                  reader: reader
              ) else {
            return nil
        }
        return OpenAIDesktopRouteFocusToken(
            processIdentifier: processIdentifier,
            element: element,
            window: window,
            focusOwner: focusOwner,
            focusOwnerProof: focusOwnerProof
        )
    }

    private static func isElement(
        _ element: AXUIElement,
        equalToOrDescendantOf ancestor: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        var current = element
        for _ in 0..<48 {
            if reader.elementsEqual(current, ancestor) {
                return true
            }
            guard let parent = reader.elementAttribute(
                kAXParentAttribute,
                from: current,
                timeout: 0.03
            ) else {
                return false
            }
            current = parent
        }
        return false
    }

    private static func pid(
        of element: AXUIElement
    ) -> pid_t? {
        var processIdentifier: pid_t = 0
        guard AXUIElementGetPid(
                  element,
                  &processIdentifier
              ) == .success else {
            return nil
        }
        return processIdentifier
    }
}

private extension OpenAIDesktopRouteAcquisitionDisposition {
    var isTransient: Bool {
        if case .transientlyUnavailable = self {
            return true
        }
        return false
    }
}
