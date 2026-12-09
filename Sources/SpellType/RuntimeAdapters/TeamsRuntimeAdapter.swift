import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class TeamsRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "teams.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<TeamsSurfaceProductContract>
    private static let adapterID = "teams.nativeMac"
    private static let defaultRefreshDelayNanoseconds: UInt64 = 0

    convenience init(
        teamsPipeline: TeamsPipeline,
        teamsSurfaceAdapter: TeamsNativeMacSurfaceAdapter = TeamsNativeMacSurfaceAdapter(),
        tabCaptureGate: RuntimeTabCaptureGate,
        teamsRootProvider: @escaping @MainActor (pid_t) -> AXUIElement? = { processIdentifier in
            AXUIElementCreateApplication(processIdentifier)
        },
        teamsContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<TeamsSurfaceProductContract>?)? = nil,
        teamsSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = TeamsRuntimeAdapter.defaultRefreshDelayNanoseconds
    ) {
        self.init(
            teamsPipeline: teamsPipeline,
            tabCaptureGate: tabCaptureGate,
            teamsRootProvider: teamsRootProvider,
            teamsContractsReader: teamsContractsReader ?? { root, revisionId in
                teamsSurfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            teamsSuggestionSurfaceReader: teamsSuggestionSurfaceReader ?? { root, revisionId in
                teamsSurfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    private init(
        teamsPipeline: TeamsPipeline,
        tabCaptureGate: RuntimeTabCaptureGate,
        teamsRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        teamsContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<TeamsSurfaceProductContract>?,
        teamsSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64
    ) {
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: TeamsAppIdentity.bundleId,
            diagnosticNamespace: "teams",
            pipeline: teamsPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: teamsRootProvider,
            contractsReader: teamsContractsReader,
            suggestionSurfaceReader: teamsSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                TeamsPipelineDiagnostics.productSurfaceHandoffFields(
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
    ) -> TeamsRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let bridgeActivator = LiveAXHostAccessibilityBridgeActivator()
        let surfaceAdapter = TeamsNativeMacSurfaceAdapter()
        let outputExecutor = TeamsNativeMacOutputExecutor(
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
            appBundleId: TeamsAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let teamsPipeline = TeamsPipeline(autocomplete: autocomplete)
        return TeamsRuntimeAdapter(
            teamsPipeline: teamsPipeline,
            tabCaptureGate: tabCaptureGate,
            teamsRootProvider: { processIdentifier in
                AXUIElementCreateApplication(processIdentifier)
            },
            teamsContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            teamsSuggestionSurfaceReader: { root, revisionId in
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
