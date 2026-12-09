import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class MessagesRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "messages.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<MessagesSurfaceProductContract>
    private static let adapterID = "messages.nativeMac"
    private static let defaultRefreshDelayNanoseconds: UInt64 = 0

    convenience init(
        messagesPipeline: MessagesPipeline,
        messagesSurfaceAdapter: MessagesNativeMacSurfaceAdapter = MessagesNativeMacSurfaceAdapter(),
        tabCaptureGate: RuntimeTabCaptureGate,
        messagesRootProvider: @escaping @MainActor (pid_t) -> AXUIElement? = { processIdentifier in
            AXUIElementCreateApplication(processIdentifier)
        },
        messagesContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<MessagesSurfaceProductContract>?)? = nil,
        messagesSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = MessagesRuntimeAdapter.defaultRefreshDelayNanoseconds
    ) {
        self.init(
            messagesPipeline: messagesPipeline,
            tabCaptureGate: tabCaptureGate,
            messagesRootProvider: messagesRootProvider,
            messagesContractsReader: messagesContractsReader ?? { root, revisionId in
                messagesSurfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            messagesSuggestionSurfaceReader: messagesSuggestionSurfaceReader ?? { root, revisionId in
                messagesSurfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    private init(
        messagesPipeline: MessagesPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        messagesRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        messagesContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<MessagesSurfaceProductContract>?,
        messagesSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64
    ) {
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: MessagesAppIdentity.bundleId,
            diagnosticNamespace: "messages",
            pipeline: messagesPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: messagesRootProvider,
            contractsReader: messagesContractsReader,
            suggestionSurfaceReader: messagesSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                MessagesPipelineDiagnostics.productSurfaceHandoffFields(
                    product: contracts.product,
                    surface: contracts.suggestionSurface
                )
            },
            processTarget: processTarget,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    public static func live(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> MessagesRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let outputExecutor = MessagesNativeMacOutputExecutor(
            rootProvider: {
                processTarget.root()
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: Self.adapterID,
            appBundleId: MessagesAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let messagesPipeline = MessagesPipeline(autocomplete: autocomplete)
        let surfaceAdapter = MessagesNativeMacSurfaceAdapter()
        return MessagesRuntimeAdapter(
            messagesPipeline: messagesPipeline,
            tabCaptureGate: tabCaptureGate,
            messagesRootProvider: { processIdentifier in
                AXUIElementCreateApplication(processIdentifier)
            },
            messagesContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            messagesSuggestionSurfaceReader: { root, revisionId in
                surfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: processTarget,
            hostAccessibilityBridgeActivator: nil,
            refreshDelayNanoseconds: Self.defaultRefreshDelayNanoseconds
        )
    }

    public func canHandle(targetBundleId: String) -> Bool {
        runtime.canHandle(targetBundleId: targetBundleId)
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
        await runtime.reset(surfaceID: surfaceID, reason: reason)
    }
}
