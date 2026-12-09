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
public final class ChatGPTBrowserRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID: String

    private let runtime: NativeAppRuntimeAdapter<ChatGPTSurfaceProductContract>
    private let browserHostObservationBinding:
        BrowserHostObservationBinding
    static let defaultRefreshDelayNanoseconds: UInt64 = 0
    private static let appSwitchPretypingAcquisitionDelayNanoseconds:
        UInt64 = 80_000_000
    static let firstSurfaceAcquisitionRetryLimit: Int = 2

    convenience init(
        browserKind: ChatGPTBrowserKind,
        appBundleId: String,
        diagnosticNamespace: String,
        chatgptPipeline: ChatGPTPipeline,
        chatgptSurfaceAdapter: ChatGPTBrowserSurfaceAdapter,
        tabCaptureGate: RuntimeTabCaptureGate,
        chatgptContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<ChatGPTSurfaceProductContract>?)? = nil,
        chatgptSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = ChatGPTBrowserRuntimeAdapter.defaultRefreshDelayNanoseconds,
        firstSurfaceAcquisitionRetryLimit: Int = ChatGPTBrowserRuntimeAdapter.firstSurfaceAcquisitionRetryLimit
    ) {
        let browserHostObservationBinding =
            BrowserHostObservationBinding()
        self.init(
            browserKind: browserKind,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            chatgptPipeline: chatgptPipeline,
            tabCaptureGate: tabCaptureGate,
            chatgptContractsReader: chatgptContractsReader ?? { root, revisionId in
                chatgptSurfaceAdapter.surfaceContracts(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url,
                    revisionId: revisionId
                )
            },
            chatgptSuggestionSurfaceReader: chatgptSuggestionSurfaceReader ?? { root, revisionId in
                chatgptSurfaceAdapter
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
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
        )
    }

    private init(
        browserKind: ChatGPTBrowserKind,
        appBundleId: String,
        diagnosticNamespace: String,
        chatgptPipeline: ChatGPTPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        chatgptContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<ChatGPTSurfaceProductContract>?,
        chatgptSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        browserHostObservationBinding:
            BrowserHostObservationBinding,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64,
        firstSurfaceAcquisitionRetryLimit: Int
    ) {
        let adapterID = "chatgpt.\(browserKind.rawValue).browser"
        self.runtimeAdapterID = adapterID
        self.browserHostObservationBinding =
            browserHostObservationBinding
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: adapterID,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            pipeline: chatgptPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: {
                processIdentifier in
                browserHostObservationBinding
                    .validatedRoot(
                        processIdentifier:
                            processIdentifier
                    )
            },
            contractsReader: chatgptContractsReader,
            suggestionSurfaceReader: chatgptSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                AgentChatPipelineSupport.productSurfaceHandoffFields(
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
            hostObservationCanAdvanceAfterTextMutation: {
                processIdentifier in
                browserHostObservationBinding
                    .advanceFocusedElementAfterTextMutation(
                        processIdentifier:
                            processIdentifier
                    )
            },
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
        )
    }

    public static func liveChrome(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> ChatGPTBrowserRuntimeAdapter {
        live(
            browserKind: .chrome,
            appBundleId: ChromeHostAppIdentity.bundleId,
            diagnosticNamespace: "chatgptChrome",
            tabCaptureGate: tabCaptureGate
        )
    }

    public static func liveSafari(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> ChatGPTBrowserRuntimeAdapter {
        live(
            browserKind: .safari,
            appBundleId: SafariHostAppIdentity.bundleId,
            diagnosticNamespace: "chatgptSafari",
            tabCaptureGate: tabCaptureGate
        )
    }

    private static func live(
        browserKind: ChatGPTBrowserKind,
        appBundleId: String,
        diagnosticNamespace: String,
        tabCaptureGate: RuntimeTabCaptureGate
    ) -> ChatGPTBrowserRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let browserHostObservationBinding =
            BrowserHostObservationBinding()
        let surfaceAdapter = ChatGPTBrowserSurfaceAdapter(browserKind: browserKind)
        let outputExecutor = ChatGPTBrowserOutputExecutor(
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
                "chatgpt.\(browserKind.rawValue).browser",
            appBundleId: appBundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let chatgptPipeline = ChatGPTPipeline(
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            autocomplete: autocomplete
        )
        return ChatGPTBrowserRuntimeAdapter(
            browserKind: browserKind,
            appBundleId: appBundleId,
            diagnosticNamespace: diagnosticNamespace,
            chatgptPipeline: chatgptPipeline,
            tabCaptureGate: tabCaptureGate,
            chatgptContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(
                    from: root,
                    pageURL:
                        browserHostObservationBinding
                            .routeProof?
                            .url,
                    revisionId: revisionId
                )
            },
            chatgptSuggestionSurfaceReader: { root, revisionId in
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
            refreshDelayNanoseconds: Self.defaultRefreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: Self.firstSurfaceAcquisitionRetryLimit
        )
    }

    public func canHandle(targetBundleId: String) -> Bool {
        runtime.canHandle(targetBundleId: targetBundleId)
    }

    public func pretypingSurfaceAcquisitionDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        guard refresh.isPretypingSurfaceAcquisition,
              refresh.reason == .appSwitch else {
            return 0
        }
        return Self.appSwitchPretypingAcquisitionDelayNanoseconds
    }

    public func pretypingRouteAcquisitionRetryDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        pretypingSurfaceAcquisitionDelayNanoseconds(
            for: refresh
        )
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
        return ChatGPTBrowserRuntimeRoutePolicy.isChatGPTURL(routeURL)
            ? .handle
            : .skip
    }
}

extension ChatGPTBrowserRuntimeAdapter: RuntimeBrowserRoutingAdapter {}

enum ChatGPTBrowserRuntimeRoutePolicy {
    static func isChatGPTURL(_ value: String) -> Bool {
        guard let normalizedURL = BrowserHostURLExtractor.normalizedURLString(value),
              let components = URLComponents(string: normalizedURL),
              let host = components.host?.lowercased() else {
            return false
        }
        return host == "chatgpt.com" ||
            host == "chat.openai.com"
    }
}
