import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class ClaudeRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "claude.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<ClaudeSurfaceProductContract>
    private static let adapterID = "claude.nativeMac"
    static let defaultRefreshDelayNanoseconds: UInt64 = 0
    static let firstSurfaceAcquisitionRetryLimit: Int = 2

    convenience init(
        claudePipeline: ClaudePipeline,
        claudeSurfaceAdapter: ClaudeNativeMacSurfaceAdapter = ClaudeNativeMacSurfaceAdapter(),
        tabCaptureGate: RuntimeTabCaptureGate,
        claudeRootProvider: @escaping @MainActor (pid_t) -> AXUIElement? = { processIdentifier in
            AXUIElementCreateApplication(processIdentifier)
        },
        claudeContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<ClaudeSurfaceProductContract>?)? = nil,
        claudeSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = ClaudeRuntimeAdapter.defaultRefreshDelayNanoseconds,
        firstSurfaceAcquisitionRetryLimit: Int = ClaudeRuntimeAdapter.firstSurfaceAcquisitionRetryLimit
    ) {
        self.init(
            claudePipeline: claudePipeline,
            tabCaptureGate: tabCaptureGate,
            claudeRootProvider: claudeRootProvider,
            claudeContractsReader: claudeContractsReader ?? { root, revisionId in
                claudeSurfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            claudeSuggestionSurfaceReader: claudeSuggestionSurfaceReader ?? { root, revisionId in
                claudeSurfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
        )
    }

    private init(
        claudePipeline: ClaudePipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        claudeRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        claudeContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<ClaudeSurfaceProductContract>?,
        claudeSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64,
        firstSurfaceAcquisitionRetryLimit: Int
    ) {
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: ClaudeAppIdentity.bundleId,
            diagnosticNamespace: "claude",
            pipeline: claudePipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: claudeRootProvider,
            contractsReader: claudeContractsReader,
            suggestionSurfaceReader: claudeSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                AgentChatPipelineSupport.productSurfaceHandoffFields(
                    product: contracts.product,
                    surface: contracts.suggestionSurface
                )
            },
            processTarget: processTarget,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit,
            bufferedTabRepeatAcceptancePolicy: .liveSurfaceAfterRefresh
        )
    }

    public static func live(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> ClaudeRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let bridgeActivator = LiveAXHostAccessibilityBridgeActivator()
        let surfaceAdapter = ClaudeNativeMacSurfaceAdapter()
        let outputExecutor = ClaudeNativeMacOutputExecutor(
            surfaceAdapter: surfaceAdapter,
            rootProvider: {
                guard let root = processTarget.root() else {
                    return nil
                }
                _ = bridgeActivator.activateChromiumAccessibility(on: root)
                return root
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: Self.adapterID,
            appBundleId: ClaudeAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let claudePipeline = ClaudePipeline(autocomplete: autocomplete)
        return ClaudeRuntimeAdapter(
            claudePipeline: claudePipeline,
            tabCaptureGate: tabCaptureGate,
            claudeRootProvider: { processIdentifier in
                AXUIElementCreateApplication(processIdentifier)
            },
            claudeContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            claudeSuggestionSurfaceReader: { root, revisionId in
                surfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: processTarget,
            hostAccessibilityBridgeActivator: { root, _ in
                bridgeActivator.activateChromiumAccessibility(on: root)
            },
            refreshDelayNanoseconds: Self.defaultRefreshDelayNanoseconds,
            firstSurfaceAcquisitionRetryLimit: Self.firstSurfaceAcquisitionRetryLimit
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
