import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class SlackRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "slack.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<SlackSurfaceProductContract>
    private static let adapterID = "slack.nativeMac"
    /// Slack's Chromium AX geometry settles asynchronously. Yielding alone
    /// spins repeated reads in the same host update window, so follow-up proof
    /// reads use a short host-settlement cadence. Initial reads remain immediate.
    private static let defaultRefreshDelayNanoseconds: UInt64 = 35_000_000
    convenience init(
        slackPipeline: SlackPipeline,
        slackSurfaceAdapter: SlackNativeMacSurfaceAdapter = SlackNativeMacSurfaceAdapter(),
        tabCaptureGate: RuntimeTabCaptureGate,
        slackRootProvider: @escaping @MainActor (pid_t) -> AXUIElement? = { processIdentifier in
            AXUIElementCreateApplication(processIdentifier)
        },
        slackContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<SlackSurfaceProductContract>?)? = nil,
        slackSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = SlackRuntimeAdapter.defaultRefreshDelayNanoseconds
    ) {
        self.init(
            slackPipeline: slackPipeline,
            tabCaptureGate: tabCaptureGate,
            slackRootProvider: slackRootProvider,
            slackContractsReader: slackContractsReader ?? { root, revisionId in
                slackSurfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            slackSuggestionSurfaceReader: slackSuggestionSurfaceReader ?? { root, revisionId in
                slackSurfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    private init(
        slackPipeline: SlackPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        slackRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        slackContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<SlackSurfaceProductContract>?,
        slackSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64
    ) {
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: SlackAppIdentity.bundleId,
            diagnosticNamespace: "slack",
            pipeline: slackPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: slackRootProvider,
            contractsReader: slackContractsReader,
            suggestionSurfaceReader: slackSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                SlackPipelineDiagnostics.productSurfaceHandoffFields(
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
    ) -> SlackRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let bridgeActivator = LiveAXHostAccessibilityBridgeActivator()
        let surfaceAdapter = SlackNativeMacSurfaceAdapter()
        let outputExecutor = SlackNativeMacOutputExecutor(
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
            appBundleId: SlackAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let slackPipeline = SlackPipeline(autocomplete: autocomplete)
        return SlackRuntimeAdapter(
            slackPipeline: slackPipeline,
            tabCaptureGate: tabCaptureGate,
            slackRootProvider: { processIdentifier in
                AXUIElementCreateApplication(processIdentifier)
            },
            slackContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            slackSuggestionSurfaceReader: { root, revisionId in
                surfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: processTarget,
            hostAccessibilityBridgeActivator: { root, _ in
                bridgeActivator.activateChromiumAccessibility(on: root)
            },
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
