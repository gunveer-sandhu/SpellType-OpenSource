import Foundation

/// Whole-run completeness for canonical development-diagnostic evidence.
///
/// Recomputable snapshot and report writes are projections of this evidence;
/// their persistence does not recursively change the integrity of the facts
/// they describe.
public struct DevelopmentDiagnosticsEvidenceIntegrity:
    Codable,
    Equatable,
    Sendable
{
    public let isComplete: Bool
    public let recorderDroppedRecordCount: Int
    public let writerFailedWriteCount: Int
    public let writerFailedWriteByteCount: UInt64
    public let writerFailedEncodingCount: Int
    public let writerQueuedOperationCount: Int
    public let writerPendingWriteBytes: Int
    public let writerEvidenceEvictionCount: Int
    public let writerEvidenceEvictionByteCount: UInt64

    public init(
        recorderDroppedRecordCount: Int,
        writerFailedWriteCount: Int,
        writerFailedWriteByteCount: UInt64,
        writerFailedEncodingCount: Int,
        writerQueuedOperationCount: Int,
        writerPendingWriteBytes: Int,
        writerEvidenceEvictionCount: Int,
        writerEvidenceEvictionByteCount: UInt64
    ) {
        self.recorderDroppedRecordCount = max(
            0,
            recorderDroppedRecordCount
        )
        self.writerFailedWriteCount = max(0, writerFailedWriteCount)
        self.writerFailedWriteByteCount = writerFailedWriteByteCount
        self.writerFailedEncodingCount = max(
            0,
            writerFailedEncodingCount
        )
        self.writerQueuedOperationCount = max(
            0,
            writerQueuedOperationCount
        )
        self.writerPendingWriteBytes = max(0, writerPendingWriteBytes)
        self.writerEvidenceEvictionCount = max(
            0,
            writerEvidenceEvictionCount
        )
        self.writerEvidenceEvictionByteCount =
            writerEvidenceEvictionByteCount
        self.isComplete =
            self.recorderDroppedRecordCount == 0 &&
            self.writerFailedWriteCount == 0 &&
            self.writerFailedEncodingCount == 0 &&
            self.writerQueuedOperationCount == 0 &&
            self.writerPendingWriteBytes == 0 &&
            self.writerEvidenceEvictionCount == 0 &&
            self.writerEvidenceEvictionByteCount == 0
    }
}

/// Persistence health for recomputable development-diagnostic projections.
///
/// Projection failures do not make the underlying raw evidence incomplete, but
/// they do mean files such as `latest-state.json` and `health-summary.md` cannot
/// be trusted as current views of that evidence.
public struct DevelopmentDiagnosticsProjectionIntegrity:
    Codable,
    Equatable,
    Sendable
{
    public let isComplete: Bool
    public let writerFailedWriteCount: Int
    public let writerFailedWriteByteCount: UInt64
    public let writerFailedEncodingCount: Int
    public let writerQueuedOperationCount: Int
    public let writerPendingWriteBytes: Int
    public let writerProjectionEvictionCount: Int
    public let writerProjectionEvictionByteCount: UInt64

    public init(
        writerFailedWriteCount: Int,
        writerFailedWriteByteCount: UInt64,
        writerFailedEncodingCount: Int,
        writerQueuedOperationCount: Int,
        writerPendingWriteBytes: Int,
        writerProjectionEvictionCount: Int,
        writerProjectionEvictionByteCount: UInt64
    ) {
        self.writerFailedWriteCount = max(0, writerFailedWriteCount)
        self.writerFailedWriteByteCount = writerFailedWriteByteCount
        self.writerFailedEncodingCount = max(
            0,
            writerFailedEncodingCount
        )
        self.writerQueuedOperationCount = max(
            0,
            writerQueuedOperationCount
        )
        self.writerPendingWriteBytes = max(0, writerPendingWriteBytes)
        self.writerProjectionEvictionCount = max(
            0,
            writerProjectionEvictionCount
        )
        self.writerProjectionEvictionByteCount =
            writerProjectionEvictionByteCount
        self.isComplete =
            self.writerFailedWriteCount == 0 &&
            self.writerFailedEncodingCount == 0 &&
            self.writerQueuedOperationCount == 0 &&
            self.writerPendingWriteBytes == 0 &&
            self.writerProjectionEvictionCount == 0 &&
            self.writerProjectionEvictionByteCount == 0
    }
}

public struct ProductAutocompleteHealthSummary: Codable, Equatable, Sendable {
    public let scope: String
    public let evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity
    public let projectionIntegrity:
        DevelopmentDiagnosticsProjectionIntegrity
    public let totalEvents: Int
    public let warningCount: Int
    public let topPrimaryBlocker: String?
    public let topPrimaryBlockerCount: Int
    public let modelRequestsStarted: Int
    public let modelRequestsCompleted: Int
    public let modelCancelCommands: Int
    public let modelContinuationsNonEmpty: Int
    public let modelContinuationsEmpty: Int
    public let healingReplayExhausted: Int
    public let displayApplyRequested: Int
    public let displayRendered: Int
    public let displayRenderRejected: Int
    public let displayDropped: Int
    public let topRenderRejection: String?
    public let topRenderRejectionCount: Int
    public let topDisplayDrop: String?
    public let topDisplayDropCount: Int
    public let cacheReuseRate: Double?
    public let modelLatencyP90Ms: Double?
    public let tabAcceptances: Int
    public let manualGhostConsumptions: Int
    public let findings: [String]

    public init(
        scope: String,
        evidenceIntegrity: DevelopmentDiagnosticsEvidenceIntegrity,
        projectionIntegrity:
            DevelopmentDiagnosticsProjectionIntegrity,
        totalEvents: Int,
        warningCount: Int,
        topPrimaryBlocker: String?,
        topPrimaryBlockerCount: Int,
        modelRequestsStarted: Int,
        modelRequestsCompleted: Int,
        modelCancelCommands: Int,
        modelContinuationsNonEmpty: Int,
        modelContinuationsEmpty: Int,
        healingReplayExhausted: Int,
        displayApplyRequested: Int,
        displayRendered: Int,
        displayRenderRejected: Int,
        displayDropped: Int,
        topRenderRejection: String?,
        topRenderRejectionCount: Int,
        topDisplayDrop: String?,
        topDisplayDropCount: Int,
        cacheReuseRate: Double?,
        modelLatencyP90Ms: Double?,
        tabAcceptances: Int,
        manualGhostConsumptions: Int,
        findings: [String]
    ) {
        self.scope = scope
        self.evidenceIntegrity = evidenceIntegrity
        self.projectionIntegrity = projectionIntegrity
        self.totalEvents = totalEvents
        self.warningCount = warningCount
        self.topPrimaryBlocker = topPrimaryBlocker
        self.topPrimaryBlockerCount = topPrimaryBlockerCount
        self.modelRequestsStarted = modelRequestsStarted
        self.modelRequestsCompleted = modelRequestsCompleted
        self.modelCancelCommands = modelCancelCommands
        self.modelContinuationsNonEmpty = modelContinuationsNonEmpty
        self.modelContinuationsEmpty = modelContinuationsEmpty
        self.healingReplayExhausted = healingReplayExhausted
        self.displayApplyRequested = displayApplyRequested
        self.displayRendered = displayRendered
        self.displayRenderRejected = displayRenderRejected
        self.displayDropped = displayDropped
        self.topRenderRejection = topRenderRejection
        self.topRenderRejectionCount = topRenderRejectionCount
        self.topDisplayDrop = topDisplayDrop
        self.topDisplayDropCount = topDisplayDropCount
        self.cacheReuseRate = cacheReuseRate
        self.modelLatencyP90Ms = modelLatencyP90Ms
        self.tabAcceptances = tabAcceptances
        self.manualGhostConsumptions = manualGhostConsumptions
        self.findings = findings
    }
}
