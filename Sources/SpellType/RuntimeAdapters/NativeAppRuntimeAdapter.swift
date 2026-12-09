import AppKit
import ApplicationServices
import Darwin
import SpellTypeAccessibility
import SpellTypeAutoComplete
import SpellTypeInputEvents
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters

@MainActor
final class RuntimeAXProcessTarget {
    var processIdentifier: pid_t?

    func root() -> AXUIElement? {
        guard let processIdentifier else { return nil }
        return AXUIElementCreateApplication(processIdentifier)
    }
}

enum NativeAppEnterProjectionPolicy {
    static func modifiedEnterInsertsNewline(_ event: KeystrokeEvent) -> Bool {
        guard case .enter = event.type else { return false }
        return modifiedEnterInsertsNewline(
            isEnter: true,
            modifiers: event.modifiers
        )
    }

    static func modifiedEnterInsertsNewline(
        isEnter: Bool,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        guard isEnter else { return false }
        let insertsNewline = !modifiers.intersection([.shift, .option]).isEmpty
        let commandLike = !modifiers.intersection([.command, .control]).isEmpty
        return insertsNewline && !commandLike
    }
}

enum NativeAppBufferedTabRepeatAcceptancePolicy {
    case immediateAndAfterRefresh
    case liveSurfaceAfterRefresh

    var acceptsImmediatelyAfterTab: Bool {
        switch self {
        case .immediateAndAfterRefresh:
            return true
        case .liveSurfaceAfterRefresh:
            return false
        }
    }

    var requiresLiveSurface: Bool {
        switch self {
        case .immediateAndAfterRefresh:
            return false
        case .liveSurfaceAfterRefresh:
            return true
        }
    }

    func allowsBufferedRepeatSurface(_ surface: SuggestionSurfaceState?) -> Bool {
        guard requiresLiveSurface else { return true }
        return surface?.proofKind == .live
    }
}

enum NativeAppTextMutationProjectionResolution:
    Equatable,
    Sendable {
    case committed(
        processIdentifier: pid_t,
        previous: SuggestionSurfaceState,
        projected: SuggestionSurfaceState
    )
    case unavailable(
        processIdentifier: pid_t
    )
}

@MainActor
final class NativeAppRuntimeAdapter<SurfaceProduct: Equatable & Sendable>: RuntimeAdapter {
    private enum PretypingWritingContextBoundaryPhase: Equatable {
        case awaitingHostBinding
        case resolvingFullContext
        case invalidating
    }

    private struct PretypingWritingContextBoundary: Equatable {
        let identifier: UInt64
        let processIdentifier: pid_t
        var phase: PretypingWritingContextBoundaryPhase
        var mutationGeneration: UInt64
    }

    let runtimeAdapterID: String

    private let appBundleId: String
    private let diagnosticNamespace: String
    private let pipeline: WritingAutocompleteRuntimePipeline<SurfaceProduct>
    private let tabCaptureGate: RuntimeTabCaptureGate
    private let rootProvider: @MainActor (pid_t) -> AXUIElement?
    private let contractsReader:
        @MainActor (AXUIElement?, UInt64) async -> RuntimeSurfaceContractsReadResult<SurfaceContracts<SurfaceProduct>>
    private let suggestionSurfaceReader: @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?
    private let contractsDiagnosticFields: (SurfaceContracts<SurfaceProduct>) -> [String: String]
    private let processTarget: RuntimeAXProcessTarget?
    private let activeProcessDidChange:
        (@MainActor (pid_t?) -> Void)?
    private let hostObservationIsCurrent:
        @MainActor (pid_t) -> Bool
    private let hostObservationCanAdvanceAfterTextMutation:
        @MainActor (pid_t) -> Bool
    private let hostAccessibilityBridgeActivator:
        (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)?
    private let unsupportedTextMutationBoundary: (KeystrokeEvent) -> Bool
    private let unsupportedProjectionBehavior: (KeystrokeEvent) -> SuggestionKeystrokeUnsupportedProjectionBehavior
    private let projectedDisplayReadiness: (KeystrokeEvent) -> SuggestionKeystrokeProjectionDisplayReadiness
    private let projectEnterAsNewline: (KeystrokeEvent) -> Bool
    private let textMutationProjectionDidResolve:
        @MainActor (
            NativeAppTextMutationProjectionResolution
        ) -> Void
    private let acceptedSuggestionUsageRecorder: any AcceptedSuggestionUsageRecording
    private let refreshDelayNanoseconds: UInt64
    private let firstSurfaceAcquisitionRetryLimit: Int
    private let bufferedTabRepeatAcceptancePolicy: NativeAppBufferedTabRepeatAcceptancePolicy

    private var revisionId: UInt64
    private var activeProcessIdentifier: pid_t?
    private var lifecycleGeneration: UInt64
    private var nextLifecycleCurrentnessRegistrationID: UInt64 = 0
    private var lifecycleCurrentnessInvalidations:
        [UInt64: SuggestionAcceptanceCurrentnessInvalidation] = [:]
    private var pretypingWritingContextBoundary:
        PretypingWritingContextBoundary?
    private var pretypingWritingContextValidator:
        (@MainActor () -> Bool)?
    private var pretypingWritingContextRefreshTask:
        Task<Bool, Never>?
    private var pretypingWritingContextInvalidationTask:
        Task<Void, Never>?
    private var nextPretypingWritingContextBoundaryIdentifier: UInt64
    private var bufferedRepeatRequiresLiveRefresh = false
    private var bufferedRepeatRetryAfterRevision: UInt64?
    private var hostAccessibilityBridgePreparedProcessIdentifiers = Set<pid_t>()
    private var hostAccessibilityBridgeActivationAttempts: [pid_t: Int] = [:]
    private static var defaultRefreshDelayNanoseconds: UInt64 { 0 }

    private lazy var autocompleteCoordinator = RuntimeAutocompleteCoordinator(
        pipeline: pipeline,
        diagnosticNamespace: diagnosticNamespace,
        appBundleId: appBundleId,
        appBundleIdProvider: { [weak self] in
            self?.currentDiagnosticAppBundleId
        },
        rootProvider: { [weak self] processIdentifier in
            guard let self,
                  let root = self.rootProvider(processIdentifier) else {
                return nil
            }
            self.prepareHostAccessibilityBridgeIfNeeded(
                root: root,
                processIdentifier: processIdentifier,
                context: "coordinatorRootProvider"
            )
            return root
        },
        activeProcessIdentifier: { [weak self] in
            self?.activeProcessIdentifier
        },
        hostObservationIsCurrent: {
            [weak self] processIdentifier in
            self?.hostObservationIsCurrent(
                processIdentifier
            ) ?? false
        },
        contractsReader: { [weak self] root, revisionId in
            guard let self else {
                return .unavailable(
                    allowsFirstSurfaceAcquisitionRetry: false,
                    reason: "runtimeAdapterDeallocated"
                )
            }
            return await self.contractsReader(root, revisionId)
        },
        suggestionSurfaceReader: { [weak self] root, revisionId in
            self?.suggestionSurfaceReader(root, revisionId)
        },
        contractsDiagnosticFields: { [weak self] contracts in
            self?.contractsDiagnosticFields(contracts) ?? [:]
        },
        makeRevisionId: { [weak self] in
            self?.makeRevisionId() ?? 1
        },
        resetRuntime: { [weak self] surfaceID, reason in
            await self?.reset(surfaceID: surfaceID, reason: reason)
        },
        refreshDidComplete: { [weak self] processIdentifier, reason in
            guard let self else { return }
            if let boundary =
                    self.pretypingWritingContextBoundary,
               boundary.processIdentifier == processIdentifier {
                if boundary.phase == .resolvingFullContext {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        _ = await self.refreshPretypingWritingContext(
                            processIdentifier: processIdentifier,
                            boundaryIdentifier: boundary.identifier,
                            reason:
                                "scheduledBoundaryRefreshValidation:\(reason)"
                        )
                    }
                }
                return
            }
            let repeatGeneration = self.lifecycleGeneration
            await self.acceptReadyBufferedPlainTabRepeats(
                processIdentifier: processIdentifier,
                trigger: "scheduledRefresh:\(reason)",
                lifecycleGeneration: repeatGeneration
            )
        },
        defaultRefreshDelayNanoseconds: refreshDelayNanoseconds,
        firstSurfaceAcquisitionRetryLimit: firstSurfaceAcquisitionRetryLimit
    )

    init(
        runtimeAdapterID: String,
        appBundleId: String,
        diagnosticNamespace: String,
        pipeline: WritingAutocompleteRuntimePipeline<SurfaceProduct>,
        tabCaptureGate: RuntimeTabCaptureGate,
        rootProvider: @escaping @MainActor (pid_t) -> AXUIElement?,
        contractsReader: @escaping @MainActor (AXUIElement?, UInt64) -> SurfaceContracts<SurfaceProduct>?,
        contractsAsyncReader:
            (@MainActor (AXUIElement?, UInt64) async -> SurfaceContracts<SurfaceProduct>?)? = nil,
        contractsReadResultReader:
            (@MainActor (AXUIElement?, UInt64) -> RuntimeSurfaceContractsReadResult<SurfaceContracts<SurfaceProduct>>)? = nil,
        suggestionSurfaceReader: @escaping @MainActor (AXUIElement?, UInt64) -> SuggestionSurfaceState?,
        contractsDiagnosticFields: @escaping (SurfaceContracts<SurfaceProduct>) -> [String: String],
        processTarget: RuntimeAXProcessTarget? = nil,
        activeProcessDidChange:
            (@MainActor (pid_t?) -> Void)? = nil,
        hostObservationIsCurrent:
            @escaping @MainActor (pid_t) -> Bool = {
                _ in true
            },
        hostObservationCanAdvanceAfterTextMutation:
            @escaping @MainActor (pid_t) -> Bool = {
                _ in false
            },
        hostAccessibilityBridgeActivator:
        (@MainActor (AXUIElement, pid_t) -> AXHostAccessibilityBridgeActivationReport)? = nil,
        unsupportedTextMutationBoundary: @escaping (KeystrokeEvent) -> Bool = { _ in false },
        unsupportedProjectionBehavior:
        @escaping (KeystrokeEvent) -> SuggestionKeystrokeUnsupportedProjectionBehavior = { _ in .preserveSurface },
        projectedDisplayReadiness:
        @escaping (KeystrokeEvent) -> SuggestionKeystrokeProjectionDisplayReadiness = { _ in .preserveCurrent },
        projectEnterAsNewline: @escaping (KeystrokeEvent) -> Bool = { _ in false },
        textMutationProjectionDidResolve:
            @escaping @MainActor (
                NativeAppTextMutationProjectionResolution
            ) -> Void = { _ in },
        acceptedSuggestionUsageRecorder: any AcceptedSuggestionUsageRecording = AcceptedSuggestionUsageRecorder.shared,
        refreshDelayNanoseconds: UInt64 = NativeAppRuntimeAdapter.defaultRefreshDelayNanoseconds,
        firstSurfaceAcquisitionRetryLimit: Int = 2,
        bufferedTabRepeatAcceptancePolicy: NativeAppBufferedTabRepeatAcceptancePolicy = .immediateAndAfterRefresh
    ) {
        self.runtimeAdapterID = runtimeAdapterID
        self.appBundleId = appBundleId
        self.diagnosticNamespace = diagnosticNamespace
        self.pipeline = pipeline
        self.tabCaptureGate = tabCaptureGate
        self.rootProvider = rootProvider
        if let contractsReadResultReader {
            self.contractsReader = { root, revisionId in
                contractsReadResultReader(root, revisionId)
            }
        } else if let contractsAsyncReader {
            self.contractsReader = { root, revisionId in
                if let contracts = await contractsAsyncReader(
                    root,
                    revisionId
                ) {
                    return .available(contracts)
                }
                return .unavailable(
                    allowsFirstSurfaceAcquisitionRetry: true,
                    reason: "asyncContractsReaderMissing"
                )
            }
        } else {
            self.contractsReader = { root, revisionId in
                if let contracts = contractsReader(root, revisionId) {
                    return .available(contracts)
                }
                return .unavailable(
                    allowsFirstSurfaceAcquisitionRetry: true,
                    reason: "legacyContractsReaderMissing"
                )
            }
        }
        self.suggestionSurfaceReader = suggestionSurfaceReader
        self.contractsDiagnosticFields = contractsDiagnosticFields
        self.processTarget = processTarget
        self.activeProcessDidChange =
            activeProcessDidChange
        self.hostObservationIsCurrent =
            hostObservationIsCurrent
        self.hostObservationCanAdvanceAfterTextMutation =
            hostObservationCanAdvanceAfterTextMutation
        self.hostAccessibilityBridgeActivator = hostAccessibilityBridgeActivator
        self.unsupportedTextMutationBoundary = unsupportedTextMutationBoundary
        self.unsupportedProjectionBehavior = unsupportedProjectionBehavior
        self.projectedDisplayReadiness = projectedDisplayReadiness
        self.projectEnterAsNewline = projectEnterAsNewline
        self.textMutationProjectionDidResolve =
            textMutationProjectionDidResolve
        self.acceptedSuggestionUsageRecorder = acceptedSuggestionUsageRecorder
        self.refreshDelayNanoseconds = refreshDelayNanoseconds
        self.firstSurfaceAcquisitionRetryLimit = max(0, firstSurfaceAcquisitionRetryLimit)
        self.bufferedTabRepeatAcceptancePolicy = bufferedTabRepeatAcceptancePolicy
        self.revisionId = 1
        self.lifecycleGeneration = 1
        self.pretypingWritingContextBoundary = nil
        self.pretypingWritingContextValidator = nil
        self.pretypingWritingContextRefreshTask = nil
        self.pretypingWritingContextInvalidationTask = nil
        self.nextPretypingWritingContextBoundaryIdentifier = 1
        pipeline.addTabCaptureUpdateObserver { [weak self] update in
            self?.handleAutocompleteTabCaptureUpdate(update)
        }
    }

    func canHandle(targetBundleId: String) -> Bool {
        targetBundleId == appBundleId
    }

    func handle(
        _ event: KeystrokeEvent,
        suggestionOpportunity: SuggestionOpportunity?,
        targetBundleId: String
    ) async {
        let handleGeneration = lifecycleGeneration
        guard canHandle(targetBundleId: targetBundleId) else {
            RuntimePipelineDiagnostics.record(
                "\(eventPrefix).ignored",
                fields: RuntimePipelineDiagnostics.eventFields(event)
                    .merging([
                        "reason": "targetNotHandled",
                        "targetBundleId": targetBundleId,
                        "expectedBundleId": appBundleId,
                        "hasProcessIdentifier": RuntimePipelineDiagnostics.bool(event.targetProcessIdentifier != nil),
                    ]) { event, _ in event }
            )
            await reset(surfaceID: nil, reason: "eventTargetNotHandled:\(targetBundleId)")
            return
        }
        guard let processIdentifier = event.targetProcessIdentifier ?? activeProcessIdentifier else {
            RuntimePipelineDiagnostics.record(
                "\(eventPrefix).ignored",
                fields: RuntimePipelineDiagnostics.eventFields(event)
                    .merging([
                        "reason": "missingProcessIdentifier",
                        "targetBundleId": targetBundleId,
                        "expectedBundleId": appBundleId,
                        "hasActiveProcessIdentifier": RuntimePipelineDiagnostics.bool(activeProcessIdentifier != nil),
                    ]) { event, _ in event }
            )
            await reset(surfaceID: nil, reason: "eventMissingProcessIdentifier")
            return
        }
        let hostObservationWasCurrent =
            hostObservationIsCurrent(
                processIdentifier
            )
        let hostObservationAdvancedAfterTextMutation =
            !hostObservationWasCurrent &&
            event.requiresRuntimeTextMutationRefresh &&
            hostObservationCanAdvanceAfterTextMutation(
                processIdentifier
            )
        guard hostObservationWasCurrent ||
                hostObservationAdvancedAfterTextMutation else {
            cancelPendingRefresh()
            tabCaptureGate.clearVisibleAcceptance(
                publisherID: runtimeAdapterID
            )
            _ =
                await clearPhysicalSuggestionDisplay()
            autocompleteCoordinator
                .resumePendingWritingProjectionLeaseRevalidationIfNeeded(
                    processIdentifier: processIdentifier
                )
            RuntimePipelineDiagnostics.record(
                "\(eventPrefix).ignored",
                appBundleId: appBundleId,
                fields:
                    RuntimePipelineDiagnostics
                        .eventFields(event)
                        .merging([
                            "reason":
                                "hostObservationNotCurrent",
                            "processIdentifier":
                                String(
                                    processIdentifier
                                ),
                        ]) { event, _ in event }
            )
            return
        }
        if hostObservationAdvancedAfterTextMutation {
            RuntimePipelineDiagnostics.record(
                "\(eventPrefix).hostObservationAdvancedAfterTextMutation",
                appBundleId: appBundleId,
                fields:
                    RuntimePipelineDiagnostics
                        .eventFields(event)
                        .merging([
                            "processIdentifier":
                                String(
                                    processIdentifier
                                ),
                        ]) { event, _ in event }
            )
        }

        updatePipelineDiagnosticAppBundleId()
        setActiveProcessIdentifier(processIdentifier)
        prepareHostAccessibilityBridgeIfNeeded(
            processIdentifier: processIdentifier,
            context: "event"
        )
        RuntimePipelineDiagnostics.record(
            "\(eventPrefix).received",
            appBundleId: appBundleId,
            fields: RuntimePipelineDiagnostics.eventFields(event)
                .merging([
                    "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                ]) { event, _ in event }
        )

        if event.requiresRuntimeTextMutationRefresh,
           var boundary = pretypingWritingContextBoundary,
           boundary.processIdentifier == processIdentifier {
            boundary.mutationGeneration &+= 1
            if boundary.mutationGeneration == 0 {
                boundary.mutationGeneration = 1
            }
            pretypingWritingContextBoundary = boundary
            tabCaptureGate.clearVisibleAcceptance(
                publisherID: runtimeAdapterID
            )
            RuntimePipelineDiagnostics.record(
                "\(eventPrefix).pretypingWritingContextBoundaryHeld",
                appBundleId: appBundleId,
                fields: RuntimePipelineDiagnostics.eventFields(event)
                    .merging([
                        "processIdentifier": String(processIdentifier),
                        "boundaryIdentifier":
                            String(boundary.identifier),
                        "boundaryPhase":
                            String(describing: boundary.phase),
                        "boundaryMutationGeneration":
                            String(boundary.mutationGeneration),
                        "reason": "awaitingAuthoritativeFullContext",
                    ]) { event, _ in event }
            )
            if boundary.phase == .resolvingFullContext {
                abandonPretypingWritingContextTransition(
                    boundaryIdentifier: boundary.identifier,
                    reason:
                        "textMutationDuringAuthoritativeContextRead",
                    recoversCurrentWritingContext: true
                )
            }
            return
        }

        if let refreshReason = RuntimeSurfaceProofRefreshTrigger.reason(for: event) {
            if pretypingWritingContextBoundary?.processIdentifier ==
                    processIdentifier {
                let boundary =
                    pretypingWritingContextBoundary
                RuntimePipelineDiagnostics.record(
                    "\(eventPrefix).pretypingWritingContextRefreshHeld",
                    appBundleId: appBundleId,
                    fields: RuntimePipelineDiagnostics.eventFields(event)
                        .merging([
                            "processIdentifier": String(processIdentifier),
                            "boundaryIdentifier":
                                pretypingWritingContextBoundary.map {
                                    String($0.identifier)
                                } ?? "nil",
                            "refreshReason": refreshReason.rawValue,
                        ]) { event, _ in event }
                )
                if boundary?.phase == .resolvingFullContext,
                   let boundary {
                    abandonPretypingWritingContextTransition(
                        boundaryIdentifier: boundary.identifier,
                        reason:
                            "placementRefreshDuringAuthoritativeContextRead:\(refreshReason.rawValue)",
                        recoversCurrentWritingContext: true
                    )
                }
                return
            }
            await refreshSurfaceProof(RuntimeSurfaceProofRefresh(
                reason: refreshReason,
                targetBundleId: targetBundleId,
                targetProcessIdentifier: processIdentifier
            ))
            return
        }

        if event.requiresRuntimeTextMutationRefresh {
            let previousSurface = pipeline.currentSurfaceProof
            let mutation = textMutation(for: event)
            if mutation.kind == "unsupportedTextMutation",
               unsupportedTextMutationBoundary(event) {
                textMutationProjectionDidResolve(
                    .unavailable(
                        processIdentifier:
                            processIdentifier
                    )
                )
                recordUnsupportedTextMutationIfNeeded(
                    event: event,
                    mutationKind: mutation.kind,
                    previousSurface: previousSurface
                )
                cancelPendingRefresh()
                tabCaptureGate.clearVisibleAcceptance(
                    publisherID: runtimeAdapterID
                )
                await pipeline.handleSurfaceProofUnavailable(
                    surfaceID: previousSurface?.surfaceID,
                    reason: "unsupportedTextMutationBoundary:\(event.type)",
                    isTextMutation: true
                )
                return
            }
            if !shouldAcquireInitialSurface(for: mutation, event: event, previousSurface: previousSurface) {
                textMutationProjectionDidResolve(
                    .unavailable(
                        processIdentifier:
                            processIdentifier
                    )
                )
                recordUnsupportedTextMutationIfNeeded(
                    event: event,
                    mutationKind: mutation.kind,
                    previousSurface: previousSurface
                )
                cancelPendingRefresh()
                tabCaptureGate.clearVisibleAcceptance(
                    publisherID: runtimeAdapterID
                )
                await pipeline.handleSurfaceProofUnavailable(
                    surfaceID: nil,
                    reason: "initialUnsupportedTextMutation",
                    isTextMutation: true
                )
                return
            }
            if let suggestionOpportunity {
                pipeline.noteSuggestionOpportunity(
                    suggestionOpportunity
                )
            }
            if let previousSurface {
                let toRevisionId = makeRevisionId()
                let modifiers = mappedModifiers(for: event.modifiers)
                let projectionDisplayReadiness =
                    projectedDisplayReadiness(event)
                let projectedSurfaceProof =
                    SurfaceAdapterSuggestionSurfaceProjector
                        .projectKeystroke(
                            from: previousSurface,
                            toRevisionId: toRevisionId,
                            insertedText:
                                mutation.insertedText,
                            deletedCount:
                                mutation.deletedCount,
                            displayReadiness:
                                projectionDisplayReadiness
                        )
                let projectedSurface =
                    await pipeline.handleKeystroke(
                    surfaceID: previousSurface.surfaceID,
                    fromRevisionId: previousSurface.revisionId,
                    toRevisionId: toRevisionId,
                    insertedText: mutation.insertedText,
                    deletedCount: mutation.deletedCount,
                    capturedUptimeNanoseconds:
                        event.capturedUptimeNanoseconds,
                    modifiers: modifiers,
                    projectedSurfaceProof:
                        projectedSurfaceProof,
                    projectedDisplayReadiness:
                        projectionDisplayReadiness,
                    unsupportedProjectionBehavior: unsupportedProjectionBehavior(event),
                    surfaceProof: previousSurface
                )
                guard lifecycleIsCurrent(
                    handleGeneration,
                    processIdentifier: processIdentifier
                ) else {
                    textMutationProjectionDidResolve(
                        .unavailable(
                            processIdentifier:
                                processIdentifier
                        )
                    )
                    RuntimePipelineDiagnostics.record(
                        "\(eventPrefix).continuationDiscarded",
                        appBundleId: appBundleId,
                        fields: RuntimePipelineDiagnostics.eventFields(event)
                            .merging([
                                "reason": "staleLifecycleAfterKeystrokeProjection",
                                "handleGeneration": String(handleGeneration),
                                "currentLifecycleGeneration": String(lifecycleGeneration),
                                "processIdentifier": String(processIdentifier),
                            ]) { event, _ in event }
                    )
                    return
                }
                let hasConcreteMutationProjection =
                    mutation.insertedText?.isEmpty ==
                        false ||
                    mutation.deletedCount > 0
                if let projectedSurface,
                   hasConcreteMutationProjection,
                   projectedSurface.proofKind ==
                    .projected,
                   projectedSurface.surfaceID ==
                    previousSurface.surfaceID,
                   projectedSurface.revisionId ==
                    toRevisionId {
                    textMutationProjectionDidResolve(
                        .committed(
                            processIdentifier:
                                processIdentifier,
                            previous:
                                previousSurface,
                            projected:
                                projectedSurface
                        )
                    )
                } else {
                    textMutationProjectionDidResolve(
                        .unavailable(
                            processIdentifier:
                                processIdentifier
                        )
                    )
                }
            } else {
                textMutationProjectionDidResolve(
                    .unavailable(
                        processIdentifier:
                            processIdentifier
                    )
                )
            }
            if mutation.kind == "unsupportedDelete" || mutation.kind == "unsupportedTextMutation" {
                recordUnsupportedTextMutationIfNeeded(
                    event: event,
                    mutationKind: mutation.kind,
                    previousSurface: previousSurface
                )
            }
            cancelPendingRefreshBeforeTextMutation(previousSurface: previousSurface)
            scheduleRefresh(
                processIdentifier: processIdentifier,
                reason: "textMutation",
                purpose: .textMutation
            )
            return
        }

        if let boundary = pretypingWritingContextBoundary,
           boundary.processIdentifier == processIdentifier {
            switch event.type {
            case .escape:
                abandonPretypingWritingContextTransition(
                    boundaryIdentifier: boundary.identifier,
                    reason: "escapeDuringPretypingWritingContextBoundary",
                    recoversCurrentWritingContext: true
                )
                return

            case .navigation:
                RuntimePipelineDiagnostics.record(
                    "\(eventPrefix).pretypingWritingContextNavigationHeld",
                    appBundleId: appBundleId,
                    fields: RuntimePipelineDiagnostics.eventFields(event)
                        .merging([
                            "processIdentifier":
                                String(processIdentifier),
                            "boundaryIdentifier":
                                String(boundary.identifier),
                            "boundaryPhase":
                                String(describing: boundary.phase),
                        ]) { event, _ in event }
                )
                if boundary.phase != .invalidating {
                    abandonPretypingWritingContextTransition(
                        boundaryIdentifier: boundary.identifier,
                        reason:
                            "navigationDuringAuthoritativeContextRead",
                        recoversCurrentWritingContext: true
                    )
                }
                return

            case .tab:
                tabCaptureGate.clearBufferedPlainTabRepeats()
                tabCaptureGate.clearVisibleAcceptance(
                    publisherID: runtimeAdapterID
                )
                RuntimePipelineDiagnostics.record(
                    "\(eventPrefix).pretypingWritingContextTabHeld",
                    appBundleId: appBundleId,
                    fields: [
                        "processIdentifier":
                            String(processIdentifier),
                        "boundaryIdentifier":
                            String(boundary.identifier),
                        "boundaryPhase":
                            String(describing: boundary.phase),
                    ]
                )
                return

            case .character, .backspace, .enter, .modifier,
                 .systemKey:
                break
            }
        }

        switch event.type {
        case .tab:
            guard let capturedAcceptance =
                    tabCaptureGate.takeCapturedTabAcceptance(
                        event,
                        publisherID: runtimeAdapterID
                    ) else {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.tab.rejectedBeforeAcceptance",
                    appBundleId: appBundleId,
                    fields: [
                        "reason": "noAcceptedTabEpoch",
                        "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                    ]
                )
                tabCaptureGate.clearBufferedPlainTabRepeats()
                await reset(surfaceID: pipeline.currentSurfaceProof?.surfaceID, reason: "tabWithoutCapturedAcceptance")
                return
            }
            guard shouldAcceptCapturedTab(event) else {
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.tab.autorepeatDropped",
                    appBundleId: appBundleId,
                    fields: RuntimePipelineDiagnostics.eventFields(event)
                        .merging([
                            "reason": "heldKeyAutorepeat",
                            "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                        ]) { event, _ in event }
                )
                tabCaptureGate.clearBufferedPlainTabRepeats()
                _ = await finishCapturedTabAcceptanceAndReconcileDisplay(
                    expectedEpoch: capturedAcceptance.acceptanceEpoch,
                    expectedToken: capturedAcceptance.acceptanceToken,
                    retainedToken: capturedAcceptance.acceptanceToken,
                    processIdentifier: processIdentifier,
                    lifecycleGeneration: handleGeneration
                )
                return
            }
            cancelPendingRefresh()
            await acceptTab(
                processIdentifier: processIdentifier,
                acceptanceEpoch: capturedAcceptance.acceptanceEpoch,
                acceptanceToken: capturedAcceptance.acceptanceToken,
                lifecycleGeneration: handleGeneration
            )

        case .escape, .navigation:
            cancelPendingRefresh()
            await dismissSurface(reason: "dismissalKey:\(event.type)")

        case .character, .backspace, .enter, .modifier, .systemKey:
            break
        }
    }

    private func shouldAcquireInitialSurface(
        for mutation: (insertedText: String?, deletedCount: Int, kind: String),
        event: KeystrokeEvent,
        previousSurface: SuggestionSurfaceState?
    ) -> Bool {
        guard previousSurface == nil else { return true }
        if case .enter = event.type {
            return true
        }
        switch mutation.kind {
        case "insertedText", "deleteBackward":
            return true
        default:
            return false
        }
    }

    private func shouldAcceptCapturedTab(_ event: KeystrokeEvent) -> Bool {
        !event.isAutorepeat
    }

    private func recordUnsupportedTextMutationIfNeeded(
        event: KeystrokeEvent,
        mutationKind: String,
        previousSurface: SuggestionSurfaceState?
    ) {
        guard mutationKind == "unsupportedDelete" || mutationKind == "unsupportedTextMutation" else {
            return
        }
        RuntimePipelineDiagnostics.record(
            "\(eventPrefix).unsupportedTextMutation",
            appBundleId: appBundleId,
            fields: RuntimePipelineDiagnostics.eventFields(event)
                .merging([
                    "mutationKind": mutationKind,
                    "lastSurfaceID": previousSurface?.surfaceID ?? "nil",
                ]) { event, _ in event }
        )
    }

    func refreshSurfaceProof(_ refresh: RuntimeSurfaceProofRefresh) async {
        guard refresh.targetBundleId == nil ||
            refresh.targetBundleId == appBundleId else {
            RuntimePipelineDiagnostics.record(
                "\(surfaceProofRefreshPrefix).ignored",
                appBundleId: appBundleId,
                fields: [
                    "reason": refresh.reason.rawValue,
                    "targetBundleId": refresh.targetBundleId ?? "nil",
                    "targetPid": refresh.targetProcessIdentifier.map(String.init) ?? "nil",
                    "ignoredReason": "targetNotHandled",
                ]
            )
            await reset(surfaceID: pipeline.currentSurfaceProof?.surfaceID, reason: "surfaceProofRefreshTargetNotHandled")
            return
        }

        guard let processIdentifier = refresh.targetProcessIdentifier ?? activeProcessIdentifier else {
            RuntimePipelineDiagnostics.record(
                "\(surfaceProofRefreshPrefix).ignored",
                appBundleId: appBundleId,
                fields: [
                    "reason": refresh.reason.rawValue,
                    "targetBundleId": refresh.targetBundleId ?? "nil",
                    "targetPid": "nil",
                    "ignoredReason": "missingProcessIdentifier",
                    "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                ]
            )
            await reset(surfaceID: pipeline.currentSurfaceProof?.surfaceID, reason: "surfaceProofRefreshMissingProcessIdentifier")
            return
        }

        if pretypingWritingContextBoundary?.processIdentifier ==
                processIdentifier {
            RuntimePipelineDiagnostics.record(
                "\(surfaceProofRefreshPrefix).pretypingWritingContextBoundaryHeld",
                appBundleId: appBundleId,
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "boundaryIdentifier":
                        pretypingWritingContextBoundary.map {
                            String($0.identifier)
                        } ?? "nil",
                    "reason": refresh.reason.rawValue,
                ]
            )
            return
        }

        advanceLifecycleGeneration()
        let refreshGeneration = lifecycleGeneration
        updatePipelineDiagnosticAppBundleId()
        setActiveProcessIdentifier(processIdentifier)
        prepareHostAccessibilityBridgeIfNeeded(
            processIdentifier: processIdentifier,
            context: "surfaceProofRefresh:\(refresh.reason.rawValue)"
        )
        await autocompleteCoordinator.refreshVisibleSurfaceProof(
            processIdentifier: processIdentifier,
            reason: refresh.reason,
            shouldContinue: { [weak self] in
                self?.lifecycleGeneration == refreshGeneration
            }
        )
        guard lifecycleGeneration == refreshGeneration else { return }
        if let token = refresh.idleModelPreparationToken,
           pipeline.currentSurfaceProof?.proofKind == .live {
            pipeline.noteProvenSupportedSurfaceFocus(token: token)
        }
        await acceptReadyBufferedPlainTabRepeats(
            processIdentifier: processIdentifier,
            trigger: "surfaceRefresh:\(refresh.reason.rawValue)",
            lifecycleGeneration: refreshGeneration
        )
    }

    @discardableResult
    func beginPretypingWritingContextTransition(
        processIdentifier: pid_t,
        reason: String,
        shouldContinue:
            @escaping @MainActor () -> Bool = {
                true
            }
    ) async -> UInt64? {
        // Route/reset cancellation must be observed before this method mutates
        // adapter lifecycle or the app-global Tab/display gate. A retired
        // adapter may clean its own surface, but it cannot retarget or clear the
        // publisher that Router has already activated.
        guard !Task.isCancelled,
              shouldContinue(),
              tabCaptureGate.isPublisherActive(
                runtimeAdapterID
              ) else {
            return nil
        }
        advanceLifecycleGeneration()
        let transitionLifecycleGeneration = lifecycleGeneration
        let boundaryIdentifier =
            nextPretypingWritingContextBoundaryIdentifier
        nextPretypingWritingContextBoundaryIdentifier &+= 1
        if nextPretypingWritingContextBoundaryIdentifier == 0 {
            nextPretypingWritingContextBoundaryIdentifier = 1
        }
        let boundary = PretypingWritingContextBoundary(
            identifier: boundaryIdentifier,
            processIdentifier: processIdentifier,
            phase: .awaitingHostBinding,
            mutationGeneration: 0
        )
        if let existingBoundary =
                pretypingWritingContextBoundary {
            autocompleteCoordinator
                .clearPretypingWritingContextValidation(
                    processIdentifier:
                        existingBoundary.processIdentifier
                )
        }
        pretypingWritingContextRefreshTask?.cancel()
        pretypingWritingContextRefreshTask = nil
        pretypingWritingContextInvalidationTask?.cancel()
        pretypingWritingContextInvalidationTask = nil
        pretypingWritingContextBoundary = boundary
        pretypingWritingContextValidator = nil
        updatePipelineDiagnosticAppBundleId()
        setActiveProcessIdentifier(processIdentifier)
        prepareHostAccessibilityBridgeIfNeeded(
            processIdentifier: processIdentifier,
            context: "pretypingWritingContextTransition:\(reason)"
        )
        autocompleteCoordinator.cancelPendingRefresh()
        tabCaptureGate.clearVisibleAcceptance(
            publisherID: runtimeAdapterID
        )
        let priorSurface = pipeline.currentSurfaceProof
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryStarted",
            appBundleId: appBundleId,
            fields: [
                "processIdentifier": String(processIdentifier),
                "boundaryIdentifier": String(boundaryIdentifier),
                "reason": reason,
                "hadPriorSurface":
                    RuntimePipelineDiagnostics.bool(priorSurface != nil),
                "priorDraftLength":
                    priorSurface.map { String($0.draft.count) } ?? "nil",
            ]
        )
        let invalidated =
            await pipeline.resetForWritingContextBoundary(
            surfaceID: nil,
            reason: "pretypingWritingContextTransition:\(reason)",
            shouldContinue: { [weak self] in
                guard let self else { return false }
                return !Task.isCancelled &&
                    shouldContinue() &&
                    self.tabCaptureGate
                        .isPublisherActive(
                            self.runtimeAdapterID
                        ) &&
                    self.lifecycleGeneration ==
                        transitionLifecycleGeneration &&
                    self.pretypingWritingContextBoundary?.identifier ==
                        boundary.identifier &&
                    self.pretypingWritingContextBoundary?
                        .processIdentifier ==
                        boundary.processIdentifier
            }
        )
        guard !Task.isCancelled,
              shouldContinue(),
              tabCaptureGate.isPublisherActive(
                runtimeAdapterID
              ),
              lifecycleGeneration == transitionLifecycleGeneration,
              pretypingWritingContextBoundary?.identifier ==
                boundary.identifier,
              pretypingWritingContextBoundary?.processIdentifier ==
                boundary.processIdentifier else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryStartDiscarded",
                appBundleId: appBundleId,
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "boundaryIdentifier": String(boundaryIdentifier),
                    "reason": reason,
                ]
            )
            if pretypingWritingContextBoundary?
                    .identifier ==
                    boundary.identifier {
                abandonPretypingWritingContextTransition(
                    boundaryIdentifier:
                        boundary.identifier,
                    reason:
                        "transitionStartSuperseded:\(reason)"
                )
            }
            return nil
        }
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryReady",
            appBundleId: appBundleId,
            fields: [
                "processIdentifier": String(processIdentifier),
                "boundaryIdentifier": String(boundaryIdentifier),
                "reason": reason,
                "priorContextInvalidated":
                    RuntimePipelineDiagnostics.bool(invalidated),
                "hasCurrentSurface":
                    RuntimePipelineDiagnostics.bool(
                        pipeline.currentSurfaceProof != nil
                    ),
            ]
        )
        return boundaryIdentifier
    }

    @discardableResult
    func refreshPretypingWritingContext(
        processIdentifier: pid_t,
        boundaryIdentifier: UInt64,
        reason: String,
        authoritativeContextIsCurrent:
            (@MainActor () -> Bool)? = nil
    ) async -> Bool {
        guard var boundary = pretypingWritingContextBoundary,
              boundary.identifier == boundaryIdentifier,
              boundary.processIdentifier == processIdentifier else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryRefreshSkipped",
                appBundleId: appBundleId,
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "boundaryIdentifier": String(boundaryIdentifier),
                    "reason": reason,
                    "skippedReason": "staleBoundary",
                ]
            )
            return false
        }
        if let authoritativeContextIsCurrent {
            pretypingWritingContextValidator =
                authoritativeContextIsCurrent
        }
        guard let authoritativeContextValidator =
                pretypingWritingContextValidator else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryRefreshSkipped",
                appBundleId: appBundleId,
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "boundaryIdentifier": String(boundaryIdentifier),
                    "reason": reason,
                    "skippedReason":
                        "missingAuthoritativeContextValidator",
                ]
            )
            abandonPretypingWritingContextTransition(
                boundaryIdentifier: boundaryIdentifier,
                reason:
                    "missingAuthoritativeContextValidator:\(reason)",
                recoversCurrentWritingContext: true
            )
            return false
        }
        boundary.phase = .resolvingFullContext
        pretypingWritingContextBoundary = boundary
        advanceLifecycleGeneration()
        let refreshGeneration = lifecycleGeneration
        updatePipelineDiagnosticAppBundleId()
        setActiveProcessIdentifier(processIdentifier)
        prepareHostAccessibilityBridgeIfNeeded(
            processIdentifier: processIdentifier,
            context: "pretypingWritingContext:\(reason)"
        )
        pretypingWritingContextRefreshTask?.cancel()
        let refreshTask = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.autocompleteCoordinator
                .refreshPretypingWritingContext(
                    processIdentifier: processIdentifier,
                    reason: reason,
                    validateBeforeApply:
                        authoritativeContextValidator,
                    shouldContinue: { [weak self] in
                        guard let self else { return false }
                        return self.lifecycleGeneration ==
                                refreshGeneration &&
                            self.pretypingWritingContextBoundary ==
                                boundary
                    }
                )
        }
        pretypingWritingContextRefreshTask = refreshTask
        let applied = await refreshTask.value
        if lifecycleGeneration == refreshGeneration {
            pretypingWritingContextRefreshTask = nil
        }
        if applied,
           lifecycleGeneration == refreshGeneration,
           pretypingWritingContextBoundary == boundary {
            guard authoritativeContextValidator() else {
                let rejectedSurface = pipeline.currentSurfaceProof
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryValidationRejected",
                    appBundleId: appBundleId,
                    fields: [
                        "processIdentifier":
                            String(processIdentifier),
                        "boundaryIdentifier":
                            String(boundaryIdentifier),
                        "reason": reason,
                        "hadAppliedSurface":
                            RuntimePipelineDiagnostics.bool(
                                rejectedSurface != nil
                            ),
                        "appliedDraftLength":
                            rejectedSurface.map {
                                String($0.draft.count)
                            } ?? "nil",
                        ]
                )
                abandonPretypingWritingContextTransition(
                    boundaryIdentifier: boundaryIdentifier,
                    reason:
                        "authoritativeContextValidationRejected:\(reason)",
                    recoversCurrentWritingContext: true
                )
                return false
            }
            resolvePretypingWritingContextBoundary(
                boundary,
                reason: "\(reason):directRefreshApplied"
            )
            return true
        }
        if pretypingWritingContextBoundary?.identifier ==
                boundaryIdentifier,
           pretypingWritingContextBoundary?.processIdentifier ==
                processIdentifier {
            abandonPretypingWritingContextTransition(
                boundaryIdentifier: boundaryIdentifier,
                reason: applied
                    ? "authoritativeContextRefreshSuperseded:\(reason)"
                    : "authoritativeContextRefreshNotApplied:\(reason)",
                recoversCurrentWritingContext: true
            )
        }
        return false
    }

    func abandonPretypingWritingContextTransition(
        boundaryIdentifier: UInt64,
        reason: String,
        recoversCurrentWritingContext: Bool = false
    ) {
        guard var boundary = pretypingWritingContextBoundary,
              boundary.identifier == boundaryIdentifier else {
            return
        }
        advanceLifecycleGeneration()
        let invalidationGeneration = lifecycleGeneration
        boundary.phase = .invalidating
        pretypingWritingContextBoundary = boundary
        let invalidatingBoundary = boundary
        autocompleteCoordinator.cancelPendingRefresh()
        autocompleteCoordinator
            .clearPretypingWritingContextValidation(
                processIdentifier: boundary.processIdentifier
            )
        pretypingWritingContextRefreshTask?.cancel()
        pretypingWritingContextRefreshTask = nil
        pretypingWritingContextValidator = nil
        pretypingWritingContextInvalidationTask?.cancel()
        let priorSurface = pipeline.currentSurfaceProof
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryInvalidating",
            appBundleId: appBundleId,
            fields: [
                "processIdentifier": String(boundary.processIdentifier),
                "boundaryIdentifier": String(boundary.identifier),
                "reason": reason,
                "recoversCurrentWritingContext":
                    RuntimePipelineDiagnostics.bool(
                        recoversCurrentWritingContext
                    ),
                "hasCurrentSurface":
                    RuntimePipelineDiagnostics.bool(
                        priorSurface != nil
                    ),
            ]
        )
        let invalidationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.pipeline.resetForWritingContextBoundary(
                surfaceID: nil,
                reason:
                    "pretypingWritingContextBoundaryAbandoned:\(reason)",
                shouldContinue: { [weak self] in
                    guard let self,
                          let current =
                            self.pretypingWritingContextBoundary else {
                        return false
                    }
                    return self.lifecycleGeneration ==
                            invalidationGeneration &&
                        current.identifier ==
                            invalidatingBoundary.identifier &&
                        current.processIdentifier ==
                            invalidatingBoundary.processIdentifier &&
                        current.phase == .invalidating
                }
            )
            guard self.lifecycleGeneration ==
                    invalidationGeneration,
                  let current =
                    self.pretypingWritingContextBoundary,
                  current.identifier ==
                    invalidatingBoundary.identifier,
                  current.processIdentifier ==
                    invalidatingBoundary.processIdentifier,
                  current.phase == .invalidating else {
                return
            }
            self.pretypingWritingContextInvalidationTask = nil
            self.pretypingWritingContextBoundary = nil
            self.pretypingWritingContextValidator = nil
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(self.diagnosticNamespace).pretypingWritingContextBoundaryAbandoned",
                appBundleId: self.appBundleId,
                fields: [
                    "processIdentifier":
                        String(invalidatingBoundary.processIdentifier),
                    "boundaryIdentifier":
                        String(invalidatingBoundary.identifier),
                    "reason": reason,
                    "hasCurrentSurface":
                        RuntimePipelineDiagnostics.bool(
                            self.pipeline.currentSurfaceProof != nil
                        ),
                ]
            )
            guard recoversCurrentWritingContext,
                  self.activeProcessIdentifier ==
                    invalidatingBoundary.processIdentifier else {
                return
            }
            self.autocompleteCoordinator.scheduleRefresh(
                processIdentifier:
                    invalidatingBoundary.processIdentifier,
                reason:
                    "pretypingWritingContextBoundaryRecovery:\(reason)",
                purpose: .fullContextRecovery,
                readIntent: .fullContext
            )
        }
        pretypingWritingContextInvalidationTask = invalidationTask
    }

    @discardableResult
    func clearPhysicalSuggestionDisplay() async
        -> RuntimePhysicalSuggestionClearSettlement {
        await pipeline.clearPhysicalSuggestionDisplay()
    }

    func cancelPendingWork(reason: String) {
        cancelPendingWork(
            reason: reason,
            preservesPretypingWritingContextBoundary: false
        )
    }

    func cancelPendingWork(
        reason: String,
        preservesPretypingWritingContextBoundary: Bool
    ) {
        if preservesPretypingWritingContextBoundary,
           let boundary = pretypingWritingContextBoundary {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(diagnosticNamespace).pendingWork.cancelled",
                appBundleId: currentDiagnosticAppBundleId,
                fields: [
                    "reason": reason,
                    "pretypingWritingContextBoundaryPreserved":
                        RuntimePipelineDiagnostics.bool(true),
                    "boundaryIdentifier": String(boundary.identifier),
                ]
            )
            return
        }
        if let boundary = pretypingWritingContextBoundary {
            abandonPretypingWritingContextTransition(
                boundaryIdentifier: boundary.identifier,
                reason: "pendingWorkCancelled:\(reason)",
                recoversCurrentWritingContext: false
            )
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.\(diagnosticNamespace).pendingWork.cancelled",
                appBundleId: currentDiagnosticAppBundleId,
                fields: [
                    "reason": reason,
                    "pretypingWritingContextBoundaryInvalidated":
                        RuntimePipelineDiagnostics.bool(true),
                ]
            )
            return
        }
        advanceLifecycleGeneration()
        autocompleteCoordinator.cancelPendingRefresh()
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).pendingWork.cancelled",
            appBundleId: currentDiagnosticAppBundleId,
            fields: ["reason": reason]
        )
    }

    @discardableResult
    func retryDeferredDisplayCommit(
        processIdentifier: pid_t
    ) async -> Bool {
        let retryGeneration = lifecycleGeneration
        guard lifecycleIsCurrent(
            retryGeneration,
            processIdentifier: processIdentifier
        ),
        pipeline.currentSurfaceProof != nil else {
            return false
        }
        let retried = await pipeline.retryDeferredDisplayCommit()
        return retried && lifecycleIsCurrent(
            retryGeneration,
            processIdentifier: processIdentifier
        )
    }

    func reset(
        surfaceID: String? = nil,
        reason: String = "resetRequested"
    ) async {
        await reset(
            surfaceID: surfaceID,
            reason: reason,
            preservesPretypingWritingContextBoundary: false
        )
    }

    func reset(
        surfaceID: String? = nil,
        reason: String = "resetRequested",
        preservesPretypingWritingContextBoundary: Bool
    ) async {
        if preservesPretypingWritingContextBoundary,
           let boundary = pretypingWritingContextBoundary {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.reset.preservedPretypingWritingContextBoundary",
                appBundleId: currentDiagnosticAppBundleId,
                fields: [
                    "surfaceID": surfaceID ?? "nil",
                    "reason": reason,
                    "boundaryIdentifier": String(boundary.identifier),
                    "processIdentifier":
                        String(boundary.processIdentifier),
                ]
            )
            return
        }
        let resetDiagnosticAppBundleId =
            currentDiagnosticAppBundleId
        let resetGeneration: UInt64
        if let boundary = pretypingWritingContextBoundary {
            abandonPretypingWritingContextTransition(
                boundaryIdentifier: boundary.identifier,
                reason: "runtimeReset:\(reason)",
                recoversCurrentWritingContext: false
            )
            // Abandoning the boundary advances lifecycleGeneration before it
            // starts asynchronous invalidation. That generation is this
            // reset's ownership lease: input that arrives while invalidation
            // is suspended supersedes the reset instead of being erased when
            // the old reset resumes.
            resetGeneration = lifecycleGeneration
            let invalidationTask =
                pretypingWritingContextInvalidationTask
            await invalidationTask?.value
            guard lifecycleGeneration == resetGeneration else {
                recordResetSkipped(
                    surfaceID: surfaceID,
                    reason: reason
                )
                return
            }
        } else {
            advanceLifecycleGeneration()
            resetGeneration = lifecycleGeneration
        }
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.reset",
            appBundleId: resetDiagnosticAppBundleId,
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "reason": reason,
            ]
        )
        cancelPendingRefresh()
        clearPretypingWritingContextBoundary(
            reason: "runtimeResetAfterInvalidation:\(reason)"
        )
        if surfaceID == nil {
            pipeline.setDiagnosticAppBundleId(resetDiagnosticAppBundleId)
        }
        setActiveProcessIdentifier(nil)
        if surfaceID == nil {
            hostAccessibilityBridgePreparedProcessIdentifiers.removeAll()
            hostAccessibilityBridgeActivationAttempts.removeAll()
        }
        guard lifecycleGeneration == resetGeneration else {
            recordResetSkipped(surfaceID: surfaceID, reason: reason)
            return
        }
        await pipeline.reset(
            surfaceID: surfaceID,
            reason: reason,
            shouldContinue: { [weak self] in
                self?.lifecycleGeneration == resetGeneration
            }
        )
        if surfaceID == nil {
            updatePipelineDiagnosticAppBundleId()
        }
    }

    private var eventPrefix: String {
        "runtimePipeline.\(diagnosticNamespace)Event"
    }

    private var surfaceProofRefreshPrefix: String {
        "runtimePipeline.\(diagnosticNamespace)SurfaceProofRefresh"
    }

    private var currentDiagnosticAppBundleId: String {
        appBundleId
    }

    private func recordResetSkipped(surfaceID: String?, reason: String) {
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.reset.skipped",
            appBundleId: currentDiagnosticAppBundleId,
            fields: [
                "surfaceID": surfaceID ?? "nil",
                "reason": reason,
                "skippedReason": "staleRuntimeGeneration",
            ]
        )
    }

    private func updatePipelineDiagnosticAppBundleId() {
        pipeline.setDiagnosticAppBundleId(currentDiagnosticAppBundleId)
    }

    private func resolvePretypingWritingContextBoundary(
        _ boundary: PretypingWritingContextBoundary,
        reason: String
    ) {
        guard pretypingWritingContextBoundary == boundary else { return }
        autocompleteCoordinator
            .clearPretypingWritingContextValidation(
                processIdentifier: boundary.processIdentifier
            )
        pretypingWritingContextRefreshTask?.cancel()
        pretypingWritingContextRefreshTask = nil
        pretypingWritingContextInvalidationTask?.cancel()
        pretypingWritingContextInvalidationTask = nil
        pretypingWritingContextBoundary = nil
        pretypingWritingContextValidator = nil
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryResolved",
            appBundleId: appBundleId,
            fields: [
                "processIdentifier": String(boundary.processIdentifier),
                "boundaryIdentifier": String(boundary.identifier),
                "reason": reason,
                "hasCurrentSurface":
                    RuntimePipelineDiagnostics.bool(
                        pipeline.currentSurfaceProof != nil
                    ),
                "currentDraftLength":
                    pipeline.currentSurfaceProof.map {
                        String($0.draft.count)
                    } ?? "nil",
            ]
        )
    }

    private func clearPretypingWritingContextBoundary(reason: String) {
        guard let boundary = pretypingWritingContextBoundary else { return }
        autocompleteCoordinator
            .clearPretypingWritingContextValidation(
                processIdentifier: boundary.processIdentifier
            )
        pretypingWritingContextRefreshTask?.cancel()
        pretypingWritingContextRefreshTask = nil
        pretypingWritingContextInvalidationTask?.cancel()
        pretypingWritingContextInvalidationTask = nil
        pretypingWritingContextBoundary = nil
        pretypingWritingContextValidator = nil
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.\(diagnosticNamespace).pretypingWritingContextBoundaryCleared",
            appBundleId: appBundleId,
            fields: [
                "processIdentifier": String(boundary.processIdentifier),
                "boundaryIdentifier": String(boundary.identifier),
                "reason": reason,
            ]
        )
    }

    private func setActiveProcessIdentifier(_ processIdentifier: pid_t?) {
        activeProcessIdentifier = processIdentifier
        processTarget?.processIdentifier = processIdentifier
        activeProcessDidChange?(processIdentifier)
        if let processIdentifier {
            tabCaptureGate.updateTarget(
                processIdentifier: processIdentifier,
                publisherID: runtimeAdapterID
            )
        }
    }

    @discardableResult
    private func advanceLifecycleGeneration() -> UInt64 {
        lifecycleGeneration &+= 1
        if lifecycleGeneration == 0 {
            lifecycleGeneration = 1
        }
        let currentnessInvalidations = Array(
            lifecycleCurrentnessInvalidations.values
        )
        lifecycleCurrentnessInvalidations.removeAll()
        for currentnessInvalidation in currentnessInvalidations {
            currentnessInvalidation.invalidate()
        }
        return lifecycleGeneration
    }

    private func registerLifecycleCurrentnessInvalidation(
        expectedGeneration: UInt64,
        invalidation: SuggestionAcceptanceCurrentnessInvalidation
    ) -> UInt64? {
        guard lifecycleGeneration == expectedGeneration else {
            invalidation.invalidate()
            return nil
        }
        repeat {
            nextLifecycleCurrentnessRegistrationID &+= 1
            if nextLifecycleCurrentnessRegistrationID == 0 {
                nextLifecycleCurrentnessRegistrationID = 1
            }
        } while lifecycleCurrentnessInvalidations[
            nextLifecycleCurrentnessRegistrationID
        ] != nil
        lifecycleCurrentnessInvalidations[
            nextLifecycleCurrentnessRegistrationID
        ] = invalidation
        return nextLifecycleCurrentnessRegistrationID
    }

    private func removeLifecycleCurrentnessInvalidation(
        _ registrationID: UInt64
    ) {
        lifecycleCurrentnessInvalidations.removeValue(forKey: registrationID)
    }

    private func lifecycleIsCurrent(
        _ expectedGeneration: UInt64,
        processIdentifier: pid_t
    ) -> Bool {
        lifecycleGeneration == expectedGeneration &&
            activeProcessIdentifier == processIdentifier &&
            tabCaptureGate.isPublisherActive(runtimeAdapterID)
    }

    private func currentAcceptanceTargetProcessIdentifier(
        expected processIdentifier: pid_t,
        tabCaptureGate: RuntimeTabCaptureGate
    ) -> pid_t? {
        guard activeProcessIdentifier == processIdentifier else {
            return nil
        }

        let observedFrontmostApplication =
            NSWorkspace.shared.frontmostApplication
        if observedFrontmostApplication?.processIdentifier ==
            processIdentifier {
            return processIdentifier
        }

        let observedBundleId =
            observedFrontmostApplication?.bundleIdentifier?
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                )
        guard observedBundleId == nil ||
                observedBundleId == "com.apple.loginwindow",
              tabCaptureGate
                .acceptanceProtectedTargetProcessIdentifier ==
                processIdentifier else {
            return nil
        }
        return processIdentifier
    }

    private func prepareHostAccessibilityBridgeIfNeeded(
        processIdentifier: pid_t,
        context: String
    ) {
        guard hostAccessibilityBridgeActivator != nil else { return }
        guard !hostAccessibilityBridgePreparedProcessIdentifiers.contains(processIdentifier) else { return }

        guard let root = rootProvider(processIdentifier) else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.hostAccessibilityBridge.rootMissing",
                appBundleId: appBundleId,
                fields: [
                    "context": context,
                    "processIdentifier": String(processIdentifier),
                    "nextAttemptCount": String((hostAccessibilityBridgeActivationAttempts[processIdentifier] ?? 0) + 1),
                ]
            )
            return
        }
        prepareHostAccessibilityBridgeIfNeeded(
            root: root,
            processIdentifier: processIdentifier,
            context: context
        )
    }

    private func prepareHostAccessibilityBridgeIfNeeded(
        root: AXUIElement,
        processIdentifier: pid_t,
        context: String
    ) {
        guard let hostAccessibilityBridgeActivator else { return }
        guard !hostAccessibilityBridgePreparedProcessIdentifiers.contains(processIdentifier) else { return }

        let attemptCount = (hostAccessibilityBridgeActivationAttempts[processIdentifier] ?? 0) + 1
        hostAccessibilityBridgeActivationAttempts[processIdentifier] = attemptCount

        let report = hostAccessibilityBridgeActivator(root, processIdentifier)
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.hostAccessibilityBridge.activation",
            appBundleId: appBundleId,
            fields: hostAccessibilityBridgeFields(
                report,
                processIdentifier: processIdentifier,
                context: context,
                attemptCount: attemptCount
            )
        )
        if report.isEnabled {
            hostAccessibilityBridgePreparedProcessIdentifiers.insert(processIdentifier)
        }
    }

    private func hostAccessibilityBridgeFields(
        _ report: AXHostAccessibilityBridgeActivationReport,
        processIdentifier: pid_t,
        context: String,
        attemptCount: Int
    ) -> [String: String] {
        var fields: [String: String] = [
            "context": context,
            "processIdentifier": String(processIdentifier),
            "attemptCount": String(attemptCount),
            "enabled": RuntimePipelineDiagnostics.bool(report.isEnabled),
            "attributeCount": String(report.attributeReports.count),
        ]
        for attribute in report.attributeReports {
            let prefix = attribute.attributeName
            fields["\(prefix).beforeValue"] = attribute.beforeValue.map(RuntimePipelineDiagnostics.bool) ?? "nil"
            fields["\(prefix).beforeReadErrorCode"] = String(attribute.beforeReadErrorCode)
            fields["\(prefix).beforeReadErrorName"] = attribute.beforeReadErrorName
            fields["\(prefix).isSettable"] = attribute.isSettable.map(RuntimePipelineDiagnostics.bool) ?? "nil"
            fields["\(prefix).settableErrorCode"] = String(attribute.settableErrorCode)
            fields["\(prefix).settableErrorName"] = attribute.settableErrorName
            fields["\(prefix).setErrorCode"] = attribute.setErrorCode.map(String.init) ?? "nil"
            fields["\(prefix).setErrorName"] = attribute.setErrorName ?? "nil"
            fields["\(prefix).afterValue"] = attribute.afterValue.map(RuntimePipelineDiagnostics.bool) ?? "nil"
            fields["\(prefix).afterReadErrorCode"] = String(attribute.afterReadErrorCode)
            fields["\(prefix).afterReadErrorName"] = attribute.afterReadErrorName
        }
        return fields
    }

    private func scheduleRefresh(
        processIdentifier: pid_t,
        reason: String,
        purpose: RuntimeAutocompleteRefreshPurpose,
        timing: AutocompleteSurfaceRefreshRetryTiming = .normal
    ) {
        autocompleteCoordinator.scheduleRefresh(
            processIdentifier: processIdentifier,
            reason: reason,
            purpose: purpose,
            timing: timing
        )
    }

    private func cancelPendingRefresh() {
        autocompleteCoordinator.cancelPendingRefresh()
    }

    private func cancelPendingRefreshBeforeTextMutation(previousSurface: SuggestionSurfaceState?) {
        guard previousSurface != nil else { return }
        cancelPendingRefresh()
    }

    private enum TabAcceptanceOutcome {
        case accepted
        case rejected(retainedVisibleAcceptance: Bool)
    }

    private func handleAutocompleteTabCaptureUpdate(_ update: AutocompleteTabCaptureUpdate) {
        let canWakeBufferedAcceptance: Bool
        switch update {
        case .available, .settleExactPhysicalAcceptance:
            canWakeBufferedAcceptance = true
        case .unchanged,
             .swallowUntilNextState,
             .prepareReplacementAndSwallowUntilNextState,
             .revokeAndSwallowUntilNextState,
             .unavailable:
            canWakeBufferedAcceptance = false
        }
        guard canWakeBufferedAcceptance,
              tabCaptureGate.isPublisherActive(runtimeAdapterID),
              bufferedTabRepeatAcceptancePolicy.acceptsImmediatelyAfterTab,
              tabCaptureGate.hasBufferedPlainTabRepeat,
              let processIdentifier = activeProcessIdentifier else {
            return
        }
        let drainGeneration = lifecycleGeneration
        Task { @MainActor [weak self] in
            guard let self,
                  self.tabCaptureGate.isPublisherActive(
                      self.runtimeAdapterID
                  ),
                  self.lifecycleGeneration == drainGeneration else {
                return
            }
            await self.acceptReadyBufferedPlainTabRepeats(
                processIdentifier: processIdentifier,
                trigger: "tabCaptureAvailable",
                lifecycleGeneration: drainGeneration
            )
        }
    }

    private func acceptTab(
        processIdentifier: pid_t,
        acceptanceEpoch: UInt64,
        acceptanceToken: SuggestionAcceptanceToken,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async {
        defer {
            autocompleteCoordinator
                .resumePendingWritingProjectionLeaseRevalidationIfNeeded(
                    processIdentifier: processIdentifier
                )
        }
        bufferedRepeatRequiresLiveRefresh = false
        bufferedRepeatRetryAfterRevision = nil
        let outcome = await acceptSingleTab(
            processIdentifier: processIdentifier,
            source: .capturedTab,
            acceptanceEpoch: acceptanceEpoch,
            acceptanceToken: acceptanceToken,
            lifecycleGeneration: expectedLifecycleGeneration
        )
        let lifecycleRemainsCurrent = lifecycleIsCurrent(
            expectedLifecycleGeneration,
            processIdentifier: processIdentifier
        )
        let retainedToken: SuggestionAcceptanceToken?
        if lifecycleRemainsCurrent,
           case .rejected(retainedVisibleAcceptance: true) = outcome {
            retainedToken = acceptanceToken
        } else {
            retainedToken = nil
        }
        guard await finishCapturedTabAcceptanceAndReconcileDisplay(
            expectedEpoch: acceptanceEpoch,
            expectedToken: acceptanceToken,
            retainedToken: retainedToken,
            processIdentifier: processIdentifier,
            lifecycleGeneration: expectedLifecycleGeneration
        ) else {
            return
        }
        let trigger: String
        switch outcome {
        case .accepted:
            trigger = "acceptLoop"
        case .rejected(retainedVisibleAcceptance: true):
            trigger = "retainedRejection"
        case .rejected(retainedVisibleAcceptance: false):
            // A replacement render can authorize an already-swallowed repeat
            // even when the older captured token can no longer be accepted.
            trigger = "replacementAfterRejectedCapture"
        }
        await acceptReadyBufferedPlainTabRepeatsAfterCapturedTab(
            processIdentifier: processIdentifier,
            trigger: trigger,
            lifecycleGeneration: expectedLifecycleGeneration
        )
    }

    private func acceptReadyBufferedPlainTabRepeatsAfterCapturedTab(
        processIdentifier: pid_t,
        trigger: String,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async {
        guard lifecycleIsCurrent(
            expectedLifecycleGeneration,
            processIdentifier: processIdentifier
        ), bufferedTabRepeatAcceptancePolicy.acceptsImmediatelyAfterTab else {
            return
        }
        await acceptReadyBufferedPlainTabRepeats(
            processIdentifier: processIdentifier,
            trigger: trigger,
            lifecycleGeneration: expectedLifecycleGeneration
        )
    }

    private func acceptReadyBufferedPlainTabRepeats(
        processIdentifier: pid_t,
        trigger: String,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async {
        while lifecycleIsCurrent(
            expectedLifecycleGeneration,
            processIdentifier: processIdentifier
        ), let pendingRepeat = tabCaptureGate.peekReadyBufferedPlainTabRepeat() {
            guard let acceptanceToken = pendingRepeat.acceptanceToken,
                  let suggestionSurface = bufferedRepeatAcceptanceSurface(
                    processIdentifier: processIdentifier,
                    acceptanceToken: acceptanceToken
                  ),
                  let bufferedRepeat = tabCaptureGate.claimReadyBufferedPlainTabRepeat() else {
                return
            }
            guard !bufferedRepeat.isAutorepeat else {
                _ = await finishClaimedBufferedPlainTabRepeatAndReconcileDisplay(
                    acceptanceEpoch: bufferedRepeat.acceptanceEpoch,
                    requeue: false,
                    retainedToken: nil,
                    processIdentifier: processIdentifier,
                    lifecycleGeneration: expectedLifecycleGeneration
                )
                RuntimePipelineDiagnostics.record(
                    "runtimePipeline.tab.bufferedRepeatDropped",
                    appBundleId: appBundleId,
                    fields: bufferedRepeatDiagnosticFields(
                        bufferedRepeat,
                        processIdentifier: processIdentifier,
                        reason: "heldKeyAutorepeat"
                    )
                )
                return
            }
            let outcome = await acceptBufferedPlainTabRepeat(
                bufferedRepeat,
                processIdentifier: processIdentifier,
                suggestionSurface: suggestionSurface,
                trigger: trigger,
                lifecycleGeneration: expectedLifecycleGeneration
            )
            guard lifecycleIsCurrent(
                expectedLifecycleGeneration,
                processIdentifier: processIdentifier
            ) else {
                _ = await finishClaimedBufferedPlainTabRepeatAndReconcileDisplay(
                    acceptanceEpoch: bufferedRepeat.acceptanceEpoch,
                    requeue: false,
                    retainedToken: nil,
                    processIdentifier: processIdentifier,
                    lifecycleGeneration: expectedLifecycleGeneration
                )
                return
            }
            switch outcome {
            case .accepted:
                guard await finishClaimedBufferedPlainTabRepeatAndReconcileDisplay(
                    acceptanceEpoch: bufferedRepeat.acceptanceEpoch,
                    requeue: false,
                    retainedToken: nil,
                    processIdentifier: processIdentifier,
                    lifecycleGeneration: expectedLifecycleGeneration
                ) else {
                    return
                }
                bufferedRepeatRequiresLiveRefresh = false
                bufferedRepeatRetryAfterRevision = nil

            case .rejected(retainedVisibleAcceptance: true):
                // Keep the swallowed intent until the host catches up to the
                // first post and a fresh live proof can authorize the repeat.
                bufferedRepeatRequiresLiveRefresh = true
                bufferedRepeatRetryAfterRevision = pipeline.currentSurfaceProof?.revisionId
                _ = await finishClaimedBufferedPlainTabRepeatAndReconcileDisplay(
                    acceptanceEpoch: bufferedRepeat.acceptanceEpoch,
                    requeue: true,
                    retainedToken: bufferedRepeat.acceptanceToken,
                    processIdentifier: processIdentifier,
                    lifecycleGeneration: expectedLifecycleGeneration
                )
                return

            case .rejected(retainedVisibleAcceptance: false):
                _ = await finishClaimedBufferedPlainTabRepeatAndReconcileDisplay(
                    acceptanceEpoch: bufferedRepeat.acceptanceEpoch,
                    requeue: false,
                    retainedToken: nil,
                    processIdentifier: processIdentifier,
                    lifecycleGeneration: expectedLifecycleGeneration
                )
                bufferedRepeatRequiresLiveRefresh = false
                bufferedRepeatRetryAfterRevision = nil
                return
            }
        }
    }

    /// A Tab transaction may advance AutoComplete's desired display while its
    /// physical show or clear is deliberately deferred behind that same input
    /// transaction. Finish the gate transaction first, then re-derive the
    /// current physical display from AutoComplete state so no deferred clear
    /// or successor render is lost.
    private func finishCapturedTabAcceptanceAndReconcileDisplay(
        expectedEpoch: UInt64,
        expectedToken: SuggestionAcceptanceToken,
        retainedToken: SuggestionAcceptanceToken?,
        processIdentifier: pid_t,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async -> Bool {
        guard tabCaptureGate.finishCapturedTabAcceptance(
            expectedEpoch: expectedEpoch,
            expectedToken: expectedToken,
            publisherID: runtimeAdapterID,
            retainedToken: retainedToken
        ) else {
            return false
        }
        return await reconcileDeferredDisplayAfterTabCompletion(
            processIdentifier: processIdentifier,
            lifecycleGeneration: expectedLifecycleGeneration
        )
    }

    private func finishClaimedBufferedPlainTabRepeatAndReconcileDisplay(
        acceptanceEpoch: UInt64,
        requeue: Bool,
        retainedToken: SuggestionAcceptanceToken?,
        processIdentifier: pid_t,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async -> Bool {
        tabCaptureGate.finishClaimedBufferedPlainTabRepeat(
            acceptanceEpoch: acceptanceEpoch,
            requeue: requeue,
            retainedToken: retainedToken
        )
        return await reconcileDeferredDisplayAfterTabCompletion(
            processIdentifier: processIdentifier,
            lifecycleGeneration: expectedLifecycleGeneration
        )
    }

    private func reconcileDeferredDisplayAfterTabCompletion(
        processIdentifier: pid_t,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async -> Bool {
        // Physical settlement belongs to the gate transaction, not to the
        // lifecycle generation that started semantic acceptance. A newer
        // lifecycle may supersede the old semantics, but it cannot strand the
        // old on-screen ghost or the session-mutation FIFO behind that ghost.
        // Pipeline re-derives the current display under its serialized
        // settlement ticket, so this remains safe after a lifecycle change.
        _ = await pipeline.retryDeferredDisplayCommit()
        return lifecycleIsCurrent(
            expectedLifecycleGeneration,
            processIdentifier: processIdentifier
        )
    }

    private func acceptBufferedPlainTabRepeat(
        _ bufferedRepeat: RuntimeBufferedPlainTabRepeat,
        processIdentifier: pid_t,
        suggestionSurface: SuggestionSurfaceState,
        trigger: String,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async -> TabAcceptanceOutcome {
        guard let acceptanceToken = bufferedRepeat.acceptanceToken else {
            return .rejected(retainedVisibleAcceptance: false)
        }
        #if DEBUG
        let traceId = RuntimePipelineDiagnostics.nextTraceId(prefix: "buffered-tab")
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.tab.bufferedRepeatAttempted",
            appBundleId: appBundleId,
            traceId: traceId,
            fields: bufferedRepeatDiagnosticFields(
                bufferedRepeat,
                processIdentifier: processIdentifier,
                reason: "intentionalRepeat:\(trigger)"
            )
        )
        return await RuntimePipelineDiagnostics.withCurrentTrace(traceId) {
            await acceptSingleTab(
                processIdentifier: processIdentifier,
                source: .bufferedRepeat,
                acceptanceEpoch: bufferedRepeat.acceptanceEpoch,
                acceptanceToken: acceptanceToken,
                suggestionSurface: suggestionSurface,
                lifecycleGeneration: expectedLifecycleGeneration
            )
        }
        #else
        return await acceptSingleTab(
            processIdentifier: processIdentifier,
            source: .bufferedRepeat,
            acceptanceEpoch: bufferedRepeat.acceptanceEpoch,
            acceptanceToken: acceptanceToken,
            suggestionSurface: suggestionSurface,
            lifecycleGeneration: expectedLifecycleGeneration
        )
        #endif
    }

    private func bufferedRepeatAcceptanceSurface(
        processIdentifier: pid_t,
        acceptanceToken: SuggestionAcceptanceToken
    ) -> SuggestionSurfaceState? {
        let retrySurfaceIsFresh: Bool
        if bufferedRepeatRequiresLiveRefresh {
            retrySurfaceIsFresh = pipeline.currentSurfaceProof?.proofKind == .live &&
                (pipeline.currentSurfaceProof?.revisionId ?? 0) >
                (bufferedRepeatRetryAfterRevision ?? 0)
        } else {
            retrySurfaceIsFresh = true
        }
        guard tabCaptureGate.hasBufferedPlainTabRepeat,
              retrySurfaceIsFresh,
              bufferedTabRepeatAcceptancePolicy.allowsBufferedRepeatSurface(pipeline.currentSurfaceProof),
              let suggestionSurface = autocompleteCoordinator.suggestionSurfaceForAcceptance(
                  processIdentifier: processIdentifier
              ),
              pipeline.canAcceptNext(
                suggestionSurface: suggestionSurface,
                expectedToken: acceptanceToken
              ) else {
            return nil
        }
        return suggestionSurface
    }

    private func bufferedRepeatDiagnosticFields(
        _ bufferedRepeat: RuntimeBufferedPlainTabRepeat,
        processIdentifier: pid_t,
        reason: String
    ) -> [String: String] {
        RuntimePipelineDiagnostics.eventFields(bufferedRepeat.event)
            .merging([
                "reason": reason,
                "processIdentifier": String(processIdentifier),
                "lastSurfaceID": pipeline.currentSurfaceProof?.surfaceID ?? "nil",
                "acceptanceEpoch": String(bufferedRepeat.acceptanceEpoch),
            ]) { event, _ in event }
    }

    private func acceptSingleTab(
        processIdentifier: pid_t,
        source: AcceptedSuggestionSource,
        acceptanceEpoch: UInt64,
        acceptanceToken: SuggestionAcceptanceToken,
        suggestionSurface prevalidatedSuggestionSurface: SuggestionSurfaceState? = nil,
        lifecycleGeneration expectedLifecycleGeneration: UInt64
    ) async -> TabAcceptanceOutcome {
        guard lifecycleIsCurrent(
            expectedLifecycleGeneration,
            processIdentifier: processIdentifier
        ), tabCaptureGate.isAcceptanceEpochCurrent(acceptanceEpoch) else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.tab.rejectedBeforeProofRead",
                appBundleId: appBundleId,
                fields: [
                    "processIdentifier": String(processIdentifier),
                    "source": source.diagnosticLabel,
                    "reason": "staleAcceptanceEpoch",
                ]
            )
            return .rejected(retainedVisibleAcceptance: false)
        }
        let currentnessInvalidation =
            SuggestionAcceptanceCurrentnessInvalidation()
        guard let lifecycleCurrentnessRegistrationID =
                registerLifecycleCurrentnessInvalidation(
                    expectedGeneration: expectedLifecycleGeneration,
                    invalidation: currentnessInvalidation
                ) else {
            return .rejected(retainedVisibleAcceptance: false)
        }
        guard let acceptanceEpochCurrentnessRegistration =
                tabCaptureGate.registerAcceptanceEpochCurrentnessInvalidation(
                    expectedEpoch: acceptanceEpoch,
                    invalidation: currentnessInvalidation
                ) else {
            removeLifecycleCurrentnessInvalidation(
                lifecycleCurrentnessRegistrationID
            )
            return .rejected(retainedVisibleAcceptance: false)
        }
        defer {
            removeLifecycleCurrentnessInvalidation(
                lifecycleCurrentnessRegistrationID
            )
            tabCaptureGate.removeAcceptanceEpochCurrentnessInvalidation(
                acceptanceEpochCurrentnessRegistration
            )
        }
        guard let acceptanceStartLease =
            await pipeline.waitUntilAcceptanceCanStart(
            expectedSurfaceID: acceptanceToken.surfaceID,
            currentnessInvalidation: currentnessInvalidation,
            shouldContinue: { [weak self, tabCaptureGate] in
                guard let self else { return false }
                return self.lifecycleIsCurrent(
                    expectedLifecycleGeneration,
                    processIdentifier: processIdentifier
                ) && tabCaptureGate.isAcceptanceEpochCurrent(acceptanceEpoch)
            }
        ) else {
            return .rejected(retainedVisibleAcceptance: false)
        }
        defer {
            pipeline.cancelAcceptanceStartReservation(
                acceptanceStartLease
            )
        }
        guard !currentnessInvalidation.isInvalidated,
              lifecycleIsCurrent(
                expectedLifecycleGeneration,
                processIdentifier: processIdentifier
              ),
              tabCaptureGate.isAcceptanceEpochCurrent(acceptanceEpoch) else {
            return .rejected(retainedVisibleAcceptance: false)
        }
        let visibleSurfaceID = pipeline.currentSurfaceProof?.surfaceID
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.tab.acceptStarted",
            appBundleId: appBundleId,
            fields: [
                "surfaceID": visibleSurfaceID ?? "nil",
                "processIdentifier": String(processIdentifier),
                "source": source.diagnosticLabel,
            ]
        )
        guard activeProcessIdentifier == processIdentifier,
              let root = rootProvider(processIdentifier) else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.tab.rootMissing",
                appBundleId: appBundleId,
                fields: [
                    "surfaceID": visibleSurfaceID ?? "nil",
                    "activeProcessIdentifier": activeProcessIdentifier.map { String($0) } ?? "nil",
                    "requestedProcessIdentifier": String(processIdentifier),
                ]
            )
            await pipeline.handleSurfaceProofUnavailable(
                surfaceID: visibleSurfaceID,
                reason: "tabAcceptanceRootMissing",
                acceptanceStartLease: acceptanceStartLease
            )
            return .rejected(retainedVisibleAcceptance: false)
        }
        prepareHostAccessibilityBridgeIfNeeded(
            root: root,
            processIdentifier: processIdentifier,
            context: "tabAcceptance"
        )
        guard tabCaptureGate.isAcceptanceEpochCurrent(acceptanceEpoch) else {
            return .rejected(retainedVisibleAcceptance: false)
        }

        guard let suggestionSurface = prevalidatedSuggestionSurface ??
            autocompleteCoordinator.suggestionSurfaceForAcceptance(
                processIdentifier: processIdentifier,
                root: root
            ) else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.tab.surfaceMissing",
                appBundleId: appBundleId,
                fields: [
                    "surfaceID": visibleSurfaceID ?? "nil",
                ]
            )
            await pipeline.handleSurfaceProofUnavailable(
                surfaceID: visibleSurfaceID,
                reason: "tabAcceptanceSurfaceMissing",
                acceptanceStartLease: acceptanceStartLease,
                retainAcceptanceStartLeaseDuringRecovery: true
            )
            return .rejected(retainedVisibleAcceptance: false)
        }
        guard pipeline.canAcceptNext(
            suggestionSurface: suggestionSurface,
            expectedToken: acceptanceToken
        ) else {
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.tab.acceptanceNotReady",
                appBundleId: appBundleId,
                fields: RuntimePipelineDiagnostics.surfaceFields(suggestionSurface)
                    .merging([
                        "source": source.diagnosticLabel,
                        "surfaceID": visibleSurfaceID ?? "nil",
                    ]) { surface, _ in surface }
            )
            await pipeline.handleSurfaceProofUnavailable(
                surfaceID: visibleSurfaceID,
                reason: "tabAcceptanceNotReady",
                acceptanceStartLease: acceptanceStartLease,
                retainAcceptanceStartLeaseDuringRecovery: true
            )
            return .rejected(retainedVisibleAcceptance: false)
        }
        let postAuthorization = SuggestionInjectionPostAuthorization(
            keyboardEventPostDestination: .processIdentifier(processIdentifier),
            authorize: { [weak self, tabCaptureGate] operation in
                guard let self,
                      self.lifecycleIsCurrent(
                          expectedLifecycleGeneration,
                          processIdentifier: processIdentifier
                      ) else {
                    return false
                }
                return tabCaptureGate.postIfAcceptanceEpochCurrent(
                    acceptanceEpoch,
                    expectedTargetProcessIdentifier: processIdentifier,
                    currentTargetProcessIdentifier: {
                        self.currentAcceptanceTargetProcessIdentifier(
                            expected: processIdentifier,
                            tabCaptureGate: tabCaptureGate
                        )
                    },
                    {
                        guard self.pipeline.writingProjectionLeaseAllowsAcceptance(
                                  surfaceID: acceptanceToken.surfaceID
                              ) else {
                            return false
                        }
                        return operation()
                    }
                )
            },
            validateKeyboardEventDestination: { [weak self] in
                guard let self,
                      self.lifecycleIsCurrent(
                        expectedLifecycleGeneration,
                        processIdentifier: processIdentifier
                      ),
                      tabCaptureGate.isAcceptanceEpochCurrent(
                        acceptanceEpoch
                      ),
                      self.currentAcceptanceTargetProcessIdentifier(
                        expected: processIdentifier,
                        tabCaptureGate: tabCaptureGate
                      ) != nil else {
                    return false
                }
                return true
            },
            beginProtectedPasteboardLease: { [weak self, tabCaptureGate] in
                guard let self,
                      self.lifecycleIsCurrent(
                        expectedLifecycleGeneration,
                        processIdentifier: processIdentifier
                      ),
                      self.pipeline
                        .writingProjectionLeaseAllowsAcceptance(
                            surfaceID: acceptanceToken.surfaceID
                        ) else {
                    return nil
                }
                return tabCaptureGate.beginProtectedPasteboardLeaseIfAcceptanceEpochCurrent(
                    acceptanceEpoch,
                    expectedTargetProcessIdentifier: processIdentifier,
                    currentTargetProcessIdentifier: {
                        self.currentAcceptanceTargetProcessIdentifier(
                            expected: processIdentifier,
                            tabCaptureGate: tabCaptureGate
                        )
                    }
                )
            }
        )
        switch await pipeline.acceptNext(
            suggestionSurface: suggestionSurface,
            expectedToken: acceptanceToken,
            postAuthorization: postAuthorization,
            acceptanceStartLease: acceptanceStartLease,
            currentnessInvalidation: currentnessInvalidation,
            shouldContinue: { [weak self, tabCaptureGate] in
                guard let self else { return false }
                return self.lifecycleIsCurrent(
                    expectedLifecycleGeneration,
                    processIdentifier: processIdentifier
                ) && tabCaptureGate.isAcceptanceEpochCurrent(acceptanceEpoch)
            }
        ) {
        case .accepted(let acceptedText, let acceptedSurface):
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.tab.accepted",
                appBundleId: appBundleId,
                fields: RuntimePipelineDiagnostics.surfaceFields(acceptedSurface)
                    .merging([
                        "acceptedText": RuntimePipelineDiagnostics.text(acceptedText),
                        "acceptedTextLength": String(acceptedText.count),
                        "source": source.diagnosticLabel,
                    ]) { surface, _ in surface }
            )
            acceptedSuggestionUsageRecorder.recordAcceptedSuggestion(
                acceptedText: acceptedText,
                surface: acceptedSurface,
                appBundleId: appBundleId,
                source: source
            )
            guard lifecycleIsCurrent(
                expectedLifecycleGeneration,
                processIdentifier: processIdentifier
            ) else {
                return .accepted
            }
            scheduleRefresh(
                processIdentifier: processIdentifier,
                reason: "tabAccepted",
                purpose: .acceptance
            )
            tabCaptureGate.allowBufferedPlainTabRepeatWhileSwallowing()
            return .accepted

        case .rejected(let rejection):
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.tab.rejected",
                appBundleId: appBundleId,
                fields: RuntimePipelineDiagnostics.surfaceFields(suggestionSurface)
                    .merging([
                        "source": source.diagnosticLabel,
                        "reason": rejection.reason,
                        "injectionAttempted": rejection.injectionAttempted
                            .map(RuntimePipelineDiagnostics.bool) ?? "nil",
                        "injectionPosted": rejection.injectionPosted
                            .map(RuntimePipelineDiagnostics.bool) ?? "nil",
                        "retainedVisibleAcceptance": RuntimePipelineDiagnostics.bool(
                            rejection.retainedVisibleAcceptance
                        ),
                    ]) { surface, _ in surface }
            )
            guard lifecycleIsCurrent(
                expectedLifecycleGeneration,
                processIdentifier: processIdentifier
            ) else {
                return .rejected(retainedVisibleAcceptance: false)
            }
            if rejection.retainedVisibleAcceptance {
                scheduleRefresh(
                    processIdentifier: processIdentifier,
                    reason: "tabAcceptanceRetainedAfterNoAttempt",
                    purpose: .acceptance,
                    timing: .typingFlow
                )
            }
            return .rejected(retainedVisibleAcceptance: rejection.retainedVisibleAcceptance)

        }
    }

    private func dismissSurface(reason: String) async {
        guard let surface = pipeline.currentSurfaceProof else {
            await reset(surfaceID: nil, reason: reason)
            return
        }
        RuntimePipelineDiagnostics.record(
            "\(eventPrefix).dismiss",
            appBundleId: currentDiagnosticAppBundleId,
            fields: RuntimePipelineDiagnostics.surfaceFields(surface)
                .merging([
                    "reason": reason,
                ]) { surface, _ in surface }
        )
        _ = await pipeline.handleSurfaceInteraction(
            .dismiss(surfaceID: surface.surfaceID, revisionId: surface.revisionId),
            surfaceProof: surface
        )
    }

    private func textMutation(for event: KeystrokeEvent) -> (
        insertedText: String?,
        deletedCount: Int,
        kind: String
    ) {
        switch event.type {
        case .character(let text):
            return (text, 0, "insertedText")
        case .enter where projectEnterAsNewline(event):
            return ("\n", 0, "insertedText")
        case .backspace:
            return (nil, event.keyCode == 51 ? 1 : 0, event.keyCode == 51 ? "deleteBackward" : "unsupportedDelete")
        default:
            return (nil, 0, "unsupportedTextMutation")
        }
    }

    private func mappedModifiers(for modifiers: NSEvent.ModifierFlags) -> SuggestionKeystrokeModifiers {
        var result: SuggestionKeystrokeModifiers = []
        if modifiers.contains(.shift) {
            result.insert(.shift)
        }
        if modifiers.contains(.control) {
            result.insert(.control)
        }
        if modifiers.contains(.option) {
            result.insert(.option)
        }
        if modifiers.contains(.command) {
            result.insert(.command)
        }
        if modifiers.contains(.capsLock) {
            result.insert(.capsLock)
        }
        if modifiers.contains(.numericPad) {
            result.insert(.numericPad)
        }
        return result
    }

    private func makeRevisionId() -> UInt64 {
        let current = revisionId
        revisionId &+= 1
        if revisionId == 0 {
            // Avoid 0 as it usually represents uninitialized.
            revisionId = 1
        }
        return current
    }
}
