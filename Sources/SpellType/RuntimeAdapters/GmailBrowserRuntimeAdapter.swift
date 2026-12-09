import AppKit
import ApplicationServices
import Darwin
import Foundation
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class GmailBrowserRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID: String

    private let runtime: NativeAppRuntimeAdapter<GmailSurfaceProductContract>
    private let browserHostObservationBinding:
        BrowserHostObservationBinding
    private static let defaultRefreshDelayNanoseconds: UInt64 = 0

    convenience init(
        browserKind: GmailBrowserKind,
        appBundleId: String,
        diagnosticNamespace: String,
        gmailPipeline: GmailPipeline,
        gmailSurfaceAdapter: GmailBrowserSurfaceAdapter,
        tabCaptureGate: RuntimeTabCaptureGate,
        gmailContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<GmailSurfaceProductContract>?)? = nil,
        gmailSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = GmailBrowserRuntimeAdapter.defaultRefreshDelayNanoseconds
    ) {
        let browserHostObservationBinding =
            BrowserHostObservationBinding()
        self.init(
            browserKind: browserKind,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            gmailPipeline: gmailPipeline,
            tabCaptureGate: tabCaptureGate,
            gmailContractsReader: gmailContractsReader ?? { root, revisionId in
                gmailSurfaceAdapter.surfaceContracts(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url,
                    revisionId: revisionId
                )
            },
            gmailSuggestionSurfaceReader: gmailSuggestionSurfaceReader ?? { root, revisionId in
                gmailSurfaceAdapter
                    .suggestionSurfaceState(
                        from: root,
                        pageURL:
                            browserHostObservationBinding
                                .routeProof?
                                .url,
                        revisionId:
                            revisionId
                    )
            },
            browserHostObservationBinding:
                browserHostObservationBinding,
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    private init(
        browserKind: GmailBrowserKind,
        appBundleId: String,
        diagnosticNamespace: String,
        gmailPipeline: GmailPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        gmailContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<GmailSurfaceProductContract>?,
        gmailSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        browserHostObservationBinding:
            BrowserHostObservationBinding,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64
    ) {
        let adapterID = "gmail.\(browserKind.rawValue).browser"
        self.runtimeAdapterID = adapterID
        self.browserHostObservationBinding =
            browserHostObservationBinding
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: adapterID,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            pipeline: gmailPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: {
                processIdentifier in
                browserHostObservationBinding
                    .validatedRoot(
                        processIdentifier:
                            processIdentifier
                    )
            },
            contractsReader: gmailContractsReader,
            suggestionSurfaceReader: gmailSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                GmailPipelineDiagnostics.productSurfaceHandoffFields(
                    product: contracts.product,
                    surface: contracts.suggestionSurface
                )
            },
            processTarget: processTarget,
            hostObservationIsCurrent: {
                processIdentifier in
                browserHostObservationBinding
                    .isCurrent(
                        processIdentifier:
                            processIdentifier
                    )
            },
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            projectedDisplayReadiness:
                GmailEnterProjectionPolicy.displayReadiness,
            projectEnterAsNewline:
                GmailEnterProjectionPolicy.projectsEnterAsNewline,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    public static func liveChrome(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> GmailBrowserRuntimeAdapter {
        live(
            browserKind: .chrome,
            appBundleId: ChromeHostAppIdentity.bundleId,
            diagnosticNamespace: "gmailChrome",
            tabCaptureGate: tabCaptureGate
        )
    }

    public static func liveSafari(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> GmailBrowserRuntimeAdapter {
        live(
            browserKind: .safari,
            appBundleId: SafariHostAppIdentity.bundleId,
            diagnosticNamespace: "gmailSafari",
            tabCaptureGate: tabCaptureGate
        )
    }

    private static func live(
        browserKind: GmailBrowserKind,
        appBundleId: String,
        diagnosticNamespace: String,
        tabCaptureGate: RuntimeTabCaptureGate
    ) -> GmailBrowserRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let browserHostObservationBinding =
            BrowserHostObservationBinding()
        let surfaceAdapter = GmailBrowserSurfaceAdapter(browserKind: browserKind)
        let outputExecutor = GmailBrowserOutputExecutor(
            surfaceAdapter: surfaceAdapter,
            rootProvider: {
                guard let processIdentifier =
                        processTarget
                            .processIdentifier else {
                    return nil
                }
                return browserHostObservationBinding
                    .validatedRoot(
                        processIdentifier:
                            processIdentifier
                    )
            },
            routeURLProvider: {
                browserHostObservationBinding
                    .routeProof?
                    .url
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID:
                "gmail.\(browserKind.rawValue).browser",
            appBundleId: appBundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let gmailPipeline = GmailPipeline(
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            autocomplete: autocomplete
        )
        return GmailBrowserRuntimeAdapter(
            browserKind: browserKind,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            gmailPipeline: gmailPipeline,
            tabCaptureGate: tabCaptureGate,
            gmailContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url,
                    revisionId: revisionId
                )
            },
            gmailSuggestionSurfaceReader: { root, revisionId in
                surfaceAdapter
                    .suggestionSurfaceState(
                        from: root,
                        pageURL:
                            browserHostObservationBinding
                                .routeProof?
                                .url,
                        revisionId:
                            revisionId
                    )
            },
            browserHostObservationBinding:
                browserHostObservationBinding,
            processTarget: processTarget,
            hostAccessibilityBridgeActivator: nil,
            refreshDelayNanoseconds: Self.defaultRefreshDelayNanoseconds
        )
    }

    public func canHandle(targetBundleId: String) -> Bool {
        runtime.canHandle(targetBundleId: targetBundleId)
    }

    public func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        _ = event
        _ = targetBundleId
        return .skip
    }

    public func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        _ = observation
        _ = targetBundleId
        return .skip
    }

    func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        guard browserRouteSnapshot.targetBundleId ==
                targetBundleId,
              event.targetProcessIdentifier ==
                browserRouteSnapshot.processIdentifier else {
            return .skip
        }
        return routingDecision(
            targetBundleId: targetBundleId,
            processIdentifier: event.targetProcessIdentifier,
            routeURL: browserRouteSnapshot.url
        )
    }

    func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        guard browserRouteSnapshot.targetBundleId ==
                targetBundleId,
              observation.targetProcessIdentifier ==
                browserRouteSnapshot.processIdentifier else {
            return .skip
        }
        return routingDecision(
            targetBundleId: targetBundleId,
            processIdentifier:
                observation.targetProcessIdentifier,
            routeURL: browserRouteSnapshot.url
        )
    }

    public func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        _ = refresh
        _ = targetBundleId
        return .skip
    }

    func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String,
        browserRouteSnapshot: RuntimeBrowserRouteSnapshot
    ) -> RuntimeAdapterRoutingDecision {
        guard browserRouteSnapshot.targetBundleId ==
                targetBundleId,
              refresh.targetProcessIdentifier ==
                browserRouteSnapshot.processIdentifier else {
            return .skip
        }
        return routingDecision(
            targetBundleId: targetBundleId,
            processIdentifier: refresh.targetProcessIdentifier,
            routeURL: browserRouteSnapshot.url
        )
    }

    public func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String
    ) async {
        await runtime.handle(
            event,
            suggestionOpportunity: suggestionOpportunity,
            targetBundleId: targetBundleId
        )
    }

    public func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        await runtime.refreshSurfaceProof(refresh)
    }

    public func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        await runtime.clearPhysicalSuggestionDisplay()
    }

    public func cancelPendingWork(reason: String) {
        runtime.cancelPendingWork(reason: reason)
    }

    public func reset(surfaceID: String? = nil, reason: String = "resetRequested") async {
        browserHostObservationBinding.clear()
        await runtime.reset(surfaceID: surfaceID, reason: reason)
    }

    func bindBrowserHostObservation(
        _ browserRouteSnapshot:
            RuntimeBrowserRouteSnapshot
    ) {
        browserHostObservationBinding.bind(
            browserRouteSnapshot.observation
        )
    }

    func clearBrowserHostObservation() {
        browserHostObservationBinding.clear()
    }

    private func routingDecision(
        targetBundleId: String,
        processIdentifier: pid_t?,
        routeURL: String?
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId),
              processIdentifier != nil,
              let routeURL else {
            return .skip
        }
        return GmailRuntimeRoutePolicy
            .isGmailURL(routeURL)
            ? .handle
            : .skip
    }
}

extension GmailBrowserRuntimeAdapter: RuntimeBrowserRoutingAdapter {}

private enum GmailEnterProjectionPolicy {
    static func displayReadiness(
        _ event: KeystrokeEvent
    ) -> SuggestionKeystrokeProjectionDisplayReadiness {
        projectsEnterAsNewline(event)
            ? .suspendUntilLiveProof
            : .preserveCurrent
    }

    static func projectsEnterAsNewline(_ event: KeystrokeEvent) -> Bool {
        guard case .enter = event.type else { return false }
        let allowedModifiers: NSEvent.ModifierFlags = [
            .shift,
            .capsLock,
            .numericPad,
        ]
        return event.modifiers.subtracting(allowedModifiers).isEmpty
    }
}

private enum GmailRuntimeRoutePolicy {
    static func isGmailURL(_ url: String) -> Bool {
        guard let normalizedURL = BrowserHostURLExtractor.normalizedURLString(url),
              let components = URLComponents(string: normalizedURL),
              let host = components.host?.lowercased() else {
            return false
        }
        return host == "mail.google.com"
    }
}
