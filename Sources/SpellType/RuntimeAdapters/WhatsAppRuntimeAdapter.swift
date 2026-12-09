import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class WhatsAppRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "whatsapp.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<WhatsAppSurfaceProductContract>
    private static let adapterID = "whatsapp.nativeMac"
    private static let defaultRefreshDelayNanoseconds: UInt64 = 0

    convenience init(
        whatsAppPipeline: WhatsAppPipeline,
        whatsAppSurfaceAdapter: WhatsAppNativeMacSurfaceAdapter = WhatsAppNativeMacSurfaceAdapter(),
        tabCaptureGate: RuntimeTabCaptureGate,
        whatsAppRootProvider: @escaping @MainActor (pid_t) -> AXUIElement? = { processIdentifier in
            AXUIElementCreateApplication(processIdentifier)
        },
        whatsAppContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<WhatsAppSurfaceProductContract>?)? = nil,
        whatsAppSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = WhatsAppRuntimeAdapter.defaultRefreshDelayNanoseconds
    ) {
        self.init(
            whatsAppPipeline: whatsAppPipeline,
            tabCaptureGate: tabCaptureGate,
            whatsAppRootProvider: whatsAppRootProvider,
            whatsAppContractsReader: whatsAppContractsReader ?? { root, revisionId in
                whatsAppSurfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            whatsAppSuggestionSurfaceReader: whatsAppSuggestionSurfaceReader ?? { root, revisionId in
                whatsAppSurfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    private init(
        whatsAppPipeline: WhatsAppPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        whatsAppRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        whatsAppContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<WhatsAppSurfaceProductContract>?,
        whatsAppSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64
    ) {
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: WhatsAppAppIdentity.bundleId,
            diagnosticNamespace: "whatsapp",
            pipeline: whatsAppPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: whatsAppRootProvider,
            contractsReader: whatsAppContractsReader,
            suggestionSurfaceReader: whatsAppSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                WhatsAppPipelineDiagnostics.productSurfaceHandoffFields(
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
    ) -> WhatsAppRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let outputExecutor = WhatsAppNativeMacOutputExecutor(
            rootProvider: {
                processTarget.root()
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: Self.adapterID,
            appBundleId: WhatsAppAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let whatsAppPipeline = WhatsAppPipeline(autocomplete: autocomplete)
        let surfaceAdapter = WhatsAppNativeMacSurfaceAdapter()
        return WhatsAppRuntimeAdapter(
            whatsAppPipeline: whatsAppPipeline,
            tabCaptureGate: tabCaptureGate,
            whatsAppRootProvider: { processIdentifier in
                AXUIElementCreateApplication(processIdentifier)
            },
            whatsAppContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            whatsAppSuggestionSurfaceReader: { root, revisionId in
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
