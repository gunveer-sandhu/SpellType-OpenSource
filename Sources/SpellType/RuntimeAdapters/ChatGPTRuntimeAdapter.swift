import ApplicationServices
import Darwin
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

/// Routes the ChatGPT surface embedded in the unified OpenAI desktop app.
/// Browser ChatGPT remains owned by `ChatGPTBrowserRuntimeAdapter`.
@MainActor
public final class ChatGPTRuntimeAdapter: RuntimeAdapter {
    private static let adapterID =
        "chatgpt.unifiedDesktop.nativeMac"
    public let runtimeAdapterID =
        "chatgpt.unifiedDesktop.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<ChatGPTSurfaceProductContract>
    private let routeResolver: OpenAIDesktopRuntimeRouteResolver
    static let defaultRefreshDelayNanoseconds: UInt64 = 0
    static let firstSurfaceAcquisitionRetryLimit: Int = 2

    convenience init(
        chatgptPipeline: ChatGPTPipeline,
        chatgptSurfaceAdapter: ChatGPTNativeMacSurfaceAdapter? = nil,
        tabCaptureGate: RuntimeTabCaptureGate,
        chatgptRootProvider:
            @escaping @MainActor (pid_t) -> AXUIElement?,
        chatgptContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<ChatGPTSurfaceProductContract>?)? = nil,
        chatgptSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        routeResolver: OpenAIDesktopRuntimeRouteResolver,
        refreshDelayNanoseconds: UInt64 = ChatGPTRuntimeAdapter.defaultRefreshDelayNanoseconds,
        firstSurfaceAcquisitionRetryLimit: Int = ChatGPTRuntimeAdapter.firstSurfaceAcquisitionRetryLimit
    ) {
        let surfaceAdapter = chatgptSurfaceAdapter ?? ChatGPTNativeMacSurfaceAdapter(
            host: .unifiedDesktop,
            diagnosticAppBundleId: OpenAIDesktopAppIdentity.bundleId
        )
        self.init(
            chatgptPipeline: chatgptPipeline,
            tabCaptureGate: tabCaptureGate,
            chatgptRootProvider: chatgptRootProvider,
            chatgptContractsReader: chatgptContractsReader ?? { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            chatgptSuggestionSurfaceReader: chatgptSuggestionSurfaceReader ?? { root, revisionId in
                surfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            activeProcessDidChange: nil,
            routeResolver: routeResolver,
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
        )
    }

    private init(
        chatgptPipeline: ChatGPTPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        chatgptRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        chatgptContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<ChatGPTSurfaceProductContract>?,
        chatgptSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        activeProcessDidChange:
            (@MainActor (pid_t?) -> Void)?,
        routeResolver: OpenAIDesktopRuntimeRouteResolver,
        refreshDelayNanoseconds: UInt64,
        firstSurfaceAcquisitionRetryLimit: Int
    ) {
        self.routeResolver = routeResolver
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: runtimeAdapterID,
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            diagnosticNamespace: "chatgpt.unifiedDesktop",
            pipeline: chatgptPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: chatgptRootProvider,
            contractsReader: chatgptContractsReader,
            suggestionSurfaceReader: chatgptSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                AgentChatPipelineSupport.productSurfaceHandoffFields(
                    product: contracts.product,
                    surface: contracts.suggestionSurface
                )
            },
            activeProcessDidChange:
                activeProcessDidChange,
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
        )
    }

    public static func liveUnifiedDesktop(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate(),
        routeResolver: OpenAIDesktopRuntimeRouteResolver
    ) -> ChatGPTRuntimeAdapter {
        live(tabCaptureGate: tabCaptureGate, routeResolver: routeResolver)
    }

    public static func live(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate(),
        routeResolver: OpenAIDesktopRuntimeRouteResolver
    ) -> ChatGPTRuntimeAdapter {
        let liveSurfaceHost =
            ChatGPTNativeMacLiveSurfaceHost()
        let surfaceAdapter = ChatGPTNativeMacSurfaceAdapter(
            host: .unifiedDesktop,
            diagnosticAppBundleId: OpenAIDesktopAppIdentity.bundleId
        )
        let outputExecutor = ChatGPTNativeMacOutputExecutor(
            surfaceAdapter: surfaceAdapter,
            diagnosticAppBundleId: OpenAIDesktopAppIdentity.bundleId,
            rootProvider: {
                liveSurfaceHost.rootForActiveProcess()
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: Self.adapterID,
            appBundleId: OpenAIDesktopAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let chatgptPipeline = ChatGPTPipeline(autocomplete: autocomplete)
        return ChatGPTRuntimeAdapter(
            chatgptPipeline: chatgptPipeline,
            tabCaptureGate: tabCaptureGate,
            chatgptRootProvider: { processIdentifier in
                liveSurfaceHost.root(
                    processIdentifier:
                        processIdentifier
                )
            },
            chatgptContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            chatgptSuggestionSurfaceReader: { root, revisionId in
                surfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            activeProcessDidChange: {
                processIdentifier in
                liveSurfaceHost.selectActiveProcess(
                    processIdentifier
                )
            },
            routeResolver: routeResolver,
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
        OpenAIDesktopRuntimeSchedulingPolicy
            .pretypingSurfaceAcquisitionDelayNanoseconds(
                for: refresh
            )
    }

    public func pretypingRouteAcquisitionRetryDelayNanoseconds(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> UInt64 {
        OpenAIDesktopRuntimeSchedulingPolicy
            .pretypingRouteAcquisitionRetryDelayNanoseconds(
                for: refresh
            )
    }

    public func pretypingRouteAcquisitionState(
        for refresh: RuntimeSurfaceProofRefresh
    ) -> RuntimePretypingRouteAcquisitionState {
        guard canHandle(
            targetBundleId: refresh.targetBundleId ?? ""
        ) else {
            return .notApplicable
        }
        return routeResolver
            .pretypingRouteAcquisitionState(
                for: refresh
            )
    }

    public func routingDecision(
        for event: KeystrokeEvent,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId) else { return .skip }
        return routeResolver.route(for: event) == .chatGPT ? .handle : .skip
    }

    public func routingDecision(
        for refresh: RuntimeSurfaceProofRefresh,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId) else { return .skip }
        return routeResolver.route(for: refresh) == .chatGPT ? .handle : .skip
    }

    public func routingDecision(
        for observation: PointerEventObservation,
        targetBundleId: String
    ) -> RuntimeAdapterRoutingDecision {
        guard canHandle(targetBundleId: targetBundleId) else { return .skip }
        return routeResolver.route(for: observation) == .chatGPT
            ? .handle
            : .skip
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

    public func inputResolutionDidComplete(
        _ event: KeystrokeEvent,
        targetBundleId: String
    ) {
        guard canHandle(targetBundleId: targetBundleId) else {
            return
        }
        routeResolver.inputResolutionDidComplete(
            event,
            handledRoute: .chatGPT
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
        await runtime.reset(surfaceID: surfaceID, reason: reason)
    }
}
