import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class OutlookRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "outlook.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<OutlookSurfaceProductContract>
    private static let adapterID = "outlook.nativeMac"
    private static let defaultRefreshDelayNanoseconds: UInt64 = 0

    convenience init(
        outlookPipeline: OutlookPipeline,
        outlookSurfaceAdapter: OutlookNativeMacSurfaceAdapter = OutlookNativeMacSurfaceAdapter(),
        tabCaptureGate: RuntimeTabCaptureGate,
        outlookRootProvider: @escaping @MainActor (pid_t) -> AXUIElement? = { processIdentifier in
            AXUIElementCreateApplication(processIdentifier)
        },
        outlookContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<OutlookSurfaceProductContract>?)? = nil,
        outlookSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = OutlookRuntimeAdapter.defaultRefreshDelayNanoseconds
    ) {
        self.init(
            outlookPipeline: outlookPipeline,
            tabCaptureGate: tabCaptureGate,
            outlookRootProvider: outlookRootProvider,
            outlookContractsReader: outlookContractsReader ?? { root, revisionId in
                outlookSurfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            outlookSuggestionSurfaceReader: outlookSuggestionSurfaceReader ?? { root, revisionId in
                outlookSurfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    private init(
        outlookPipeline: OutlookPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        outlookRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        outlookContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<OutlookSurfaceProductContract>?,
        outlookSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64
    ) {
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: OutlookAppIdentity.bundleId,
            diagnosticNamespace: "outlook",
            pipeline: outlookPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: outlookRootProvider,
            contractsReader: outlookContractsReader,
            suggestionSurfaceReader: outlookSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                OutlookPipelineDiagnostics.productSurfaceHandoffFields(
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
    ) -> OutlookRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let outputExecutor = OutlookNativeMacOutputExecutor(
            rootProvider: {
                processTarget.root()
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: Self.adapterID,
            appBundleId: OutlookAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let outlookPipeline = OutlookPipeline(autocomplete: autocomplete)
        let surfaceAdapter = OutlookNativeMacSurfaceAdapter()
        return OutlookRuntimeAdapter(
            outlookPipeline: outlookPipeline,
            tabCaptureGate: tabCaptureGate,
            outlookRootProvider: { processIdentifier in
                AXUIElementCreateApplication(processIdentifier)
            },
            outlookContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            outlookSuggestionSurfaceReader: { root, revisionId in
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
