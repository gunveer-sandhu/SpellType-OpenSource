import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeSurfaceProductContracts

@MainActor
public final class NotesRuntimeAdapter: RuntimeAdapter {
    public let runtimeAdapterID = "notes.nativeMac"

    private let runtime: NativeAppRuntimeAdapter<NotesSurfaceProductContract>
    private let notesSurfaceAdapter: NotesNativeMacSurfaceAdapter
    private static let adapterID = "notes.nativeMac"
    private static let defaultRefreshDelayNanoseconds: UInt64 = 0

    convenience init(
        notesPipeline: NotesPipeline,
        notesSurfaceAdapter: NotesNativeMacSurfaceAdapter = NotesNativeMacSurfaceAdapter(),
        tabCaptureGate: RuntimeTabCaptureGate,
        notesRootProvider: @escaping @MainActor (pid_t) -> AXUIElement? = { processIdentifier in
            AXUIElementCreateApplication(processIdentifier)
        },
        notesContractsReader: (@MainActor (AXUIElement?, UInt64) -> SurfaceContracts<NotesSurfaceProductContract>?)? = nil,
        notesSuggestionSurfaceReader: (@MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?)? = nil,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        refreshDelayNanoseconds: UInt64 = NotesRuntimeAdapter.defaultRefreshDelayNanoseconds
    ) {
        self.init(
            notesPipeline: notesPipeline,
            notesSurfaceAdapter: notesSurfaceAdapter,
            tabCaptureGate: tabCaptureGate,
            notesRootProvider: notesRootProvider,
            notesContractsReader: notesContractsReader ?? { root, revisionId in
                notesSurfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            notesSuggestionSurfaceReader: notesSuggestionSurfaceReader ?? { root, revisionId in
                notesSurfaceAdapter.suggestionSurfaceState(from: root, revisionId: revisionId)
            },
            processTarget: nil,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    private init(
        notesPipeline: NotesPipeline,
        notesSurfaceAdapter: NotesNativeMacSurfaceAdapter,
        tabCaptureGate: RuntimeTabCaptureGate,
        notesRootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        notesContractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<NotesSurfaceProductContract>?,
        notesSuggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        processTarget: RuntimeAXProcessTarget?,
        hostAccessibilityBridgeActivator:
            (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?,
        refreshDelayNanoseconds: UInt64
    ) {
        self.notesSurfaceAdapter = notesSurfaceAdapter
        self.runtime = NativeAppRuntimeAdapter(
            runtimeAdapterID: Self.adapterID,
            appBundleId: NotesAppIdentity.bundleId,
            diagnosticNamespace: "notes",
            pipeline: notesPipeline,
            tabCaptureGate: tabCaptureGate,
            rootProvider: notesRootProvider,
            contractsReader: notesContractsReader,
            suggestionSurfaceReader: notesSuggestionSurfaceReader,
            contractsDiagnosticFields: { contracts in
                NotesPipelineDiagnostics.productSurfaceHandoffFields(
                    product: contracts.product,
                    surface: contracts.suggestionSurface
                )
            },
            processTarget: processTarget,
            hostAccessibilityBridgeActivator: hostAccessibilityBridgeActivator,
            textMutationProjectionDidResolve: {
                resolution in
                switch resolution {
                case .committed(
                    let processIdentifier,
                    let previous,
                    let projected
                ):
                    notesSurfaceAdapter
                        .applyRuntimeDraftProjection(
                            processIdentifier:
                                processIdentifier,
                            previous: previous,
                            projected: projected
                        )
                case .unavailable:
                    notesSurfaceAdapter
                        .invalidateDraftTruth()
                }
            },
            refreshDelayNanoseconds: refreshDelayNanoseconds
        )
    }

    public static func live(
        tabCaptureGate: RuntimeTabCaptureGate = RuntimeTabCaptureGate()
    ) -> NotesRuntimeAdapter {
        let processTarget = RuntimeAXProcessTarget()
        let surfaceAdapter = NotesNativeMacSurfaceAdapter()
        let outputExecutor = NotesNativeMacOutputExecutor(
            surfaceAdapter: surfaceAdapter,
            rootProvider: {
                processTarget.root()
            }
        )
        let autocomplete = RuntimeAutocompleteLiveWiring.makeAutocompletePipeline(
            runtimeAdapterID: Self.adapterID,
            appBundleId: NotesAppIdentity.bundleId,
            tabCaptureGate: tabCaptureGate,
            outputExecutor: outputExecutor
        )
        let notesPipeline = NotesPipeline(autocomplete: autocomplete)
        return NotesRuntimeAdapter(
            notesPipeline: notesPipeline,
            notesSurfaceAdapter: surfaceAdapter,
            tabCaptureGate: tabCaptureGate,
            notesRootProvider: { processIdentifier in
                AXUIElementCreateApplication(processIdentifier)
            },
            notesContractsReader: { root, revisionId in
                surfaceAdapter.surfaceContracts(from: root, revisionId: revisionId)
            },
            notesSuggestionSurfaceReader: { root, revisionId in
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
        if case .navigation = event.type {
            notesSurfaceAdapter.invalidateDraftTruth()
        }
        await runtime.handle(
            event,
            suggestionOpportunity: suggestionOpportunity,
            targetBundleId: targetBundleId
        )
    }

    public func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        switch refresh.reason {
        case .appSwitch,
             .mouseFocusChanged,
             .caretMoved,
             .hostTextSettled:
            notesSurfaceAdapter.invalidateDraftTruth()
        case .viewportChanged,
             .nonTextKeyCommand:
            break
        }
        await runtime.refreshSurfaceProof(refresh)
    }

    public func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        await runtime.clearPhysicalSuggestionDisplay()
    }

    public func cancelPendingWork(reason: String) {
        notesSurfaceAdapter.invalidateDraftTruth()
        runtime.cancelPendingWork(reason: reason)
    }

    public func reset(surfaceID: String? = nil, reason: String = "resetRequested") async {
        notesSurfaceAdapter.invalidateDraftTruth()
        await runtime.reset(surfaceID: surfaceID, reason: reason)
    }

}
