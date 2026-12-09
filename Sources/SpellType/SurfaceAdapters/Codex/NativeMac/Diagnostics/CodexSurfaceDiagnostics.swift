import Darwin
import SpellTypeAccessibility
import Dispatch
import Foundation
import SpellTypeDiagnostics
import SpellTypeSuggestionHandoff

enum CodexPlacementRecoveryDiagnosticKind {
    case started
    case bridgeRefreshed
    case recovered
    case unresolved
    case reset
}

enum CodexSurfaceDiagnostics {
    private static let subsystem = "surface.codex.nativeMac"
    private static let appBundleId = "com.openai.codex"

    static func recordAccessibilityBridgeActivation(
        report: AXHostAccessibilityBridgeActivationReport,
        processIdentifier: pid_t,
        attempt: Int
    ) {
        #if DEBUG
        guard DevelopmentDiagnostics.shared
            .isRecordingEnabled() else {
            return
        }
        var fields: [String: String] = [
            "processIdentifier":
                String(processIdentifier),
            "attempt": String(attempt),
            "enabled": String(report.isEnabled),
            "attributeCount":
                String(report.attributeReports.count),
        ]
        for attribute in report.attributeReports {
            let prefix = attribute.attributeName
            fields["\(prefix).beforeValue"] =
                attribute.beforeValue.map { String($0) } ??
                "nil"
            fields["\(prefix).beforeReadErrorCode"] =
                String(attribute.beforeReadErrorCode)
            fields["\(prefix).beforeReadErrorName"] =
                attribute.beforeReadErrorName
            fields["\(prefix).isSettable"] =
                attribute.isSettable.map { String($0) } ??
                "nil"
            fields["\(prefix).settableErrorCode"] =
                String(attribute.settableErrorCode)
            fields["\(prefix).settableErrorName"] =
                attribute.settableErrorName
            fields["\(prefix).setErrorCode"] =
                attribute.setErrorCode.map(String.init) ??
                "nil"
            fields["\(prefix).setErrorName"] =
                attribute.setErrorName ?? "nil"
            fields["\(prefix).afterValue"] =
                attribute.afterValue.map { String($0) } ??
                "nil"
            fields["\(prefix).afterReadErrorCode"] =
                String(attribute.afterReadErrorCode)
            fields["\(prefix).afterReadErrorName"] =
                attribute.afterReadErrorName
        }
        DevelopmentDiagnostics.shared.record(
            DevelopmentDiagnosticEvent(
                name:
                    "codex.surface.accessibilityBridge.activation",
                subsystem: subsystem,
                appBundleId: appBundleId,
                fields: fields
            )
        )
        #else
        _ = report
        _ = processIdentifier
        _ = attempt
        #endif
    }

    static func recordTranscriptBoundaryFailure(
        reason: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        record(
            "codex.surface.transcript.boundary.failure",
            fields: fields().merging([
                "boundaryPolicy": "structuralUserBubbleV1",
                "reason": reason,
            ]) { existing, _ in existing }
        )
    }

    static func recordTranscriptOmission(
        fields: @autoclosure () -> [String: String]
    ) {
        record(
            "codex.surface.transcript.partial",
            fields: fields()
        )
    }

    static func recordSelectionSettlement(
        gesture: CodexResponseSelectionGesture,
        observationSequence: UInt64,
        startedAtUptimeNanoseconds: UInt64,
        result: CodexResponseSelectionSettlementResult
    ) {
        let settlement = result
        let facts = settlement.facts
        record(
            "codex.surface.responseSelection.gestureCompleted",
            fields: [
                "outcome": settlement.sealed
                    ? "selectionStable"
                    : settlement.capturedAny
                        ? "selectionUnstable"
                        : "selectionProofMissing",
                "attempts": String(settlement.attempts),
                "elapsedMs": elapsedMilliseconds(
                    since: startedAtUptimeNanoseconds
                ),
                "selectionIdentifier":
                    String(gesture.selectionIdentifier),
                "physicalGestureIdentifier":
                    String(
                        gesture.physicalGestureIdentifier
                    ),
                "observationSequence":
                    String(observationSequence),
                "capturedObservationSequence":
                    facts.latestObservationSequence
                        .map(String.init) ?? "nil",
                "processIdentifier":
                    String(gesture.processIdentifier),
                "selectionIdentifierMatched":
                    bool(facts.selectionIdentifierMatched),
                "processIdentifierMatched":
                    bool(facts.processIdentifierMatched),
                "sequenceMatchedLatest":
                    bool(facts.sequenceMatchedLatest),
                "windowMatched":
                    facts.hasCorroboratedWindow
                        ? bool(true)
                        : "unknown",
                "captureAttemptOutcome":
                    settlement.captureAttemptOutcome?
                        .rawValue ?? "notAttempted",
                "activationTargetProofAvailable":
                    bool(
                        settlement
                            .activationTargetProofAvailable
                    ),
                "activationTargetProofAttempts":
                    String(
                        settlement
                            .activationTargetProofAttempts
                    ),
            ]
        )
    }

    static func recordAnnotationActivationTargetEvaluation(
        pointerSequence: UInt64,
        processIdentifier: pid_t,
        hadScreenLocation: Bool,
        evaluation:
            CodexResponseAnnotationActivationTargetEvaluation
    ) {
        record(
            "codex.surface.responseSelection.activationTargetEvaluated",
            fields: [
                "pointerSequence":
                    String(pointerSequence),
                "processIdentifier":
                    String(processIdentifier),
                "hadScreenLocation":
                    bool(hadScreenLocation),
                "cachedTargetWasAvailable":
                    bool(evaluation.cachedTargetWasAvailable),
                "cachedTargetPhysicalInputWasAdjacent":
                    bool(
                        evaluation
                            .cachedTargetPhysicalInputWasAdjacent
                    ),
                "cachedTargetMatched":
                    bool(evaluation.cachedTargetMatched),
                "liveTargetMatched":
                    bool(evaluation.liveTargetMatched),
                "alreadyPublishedAnnotationTarget":
                    bool(
                        evaluation
                            .alreadyPublishedAnnotationTarget
                    ),
                "targetWasProven":
                    bool(evaluation.targetWasProven),
            ]
        )
    }

    static func recordAnnotationActivation(
        disposition:
            CodexResponseAnnotationActivationDisposition,
        attempts: Int,
        startedAtUptimeNanoseconds: UInt64,
        physicalGestureIdentifier: UInt64,
        pointerSequence: UInt64,
        processIdentifier: pid_t,
        surface: CodexFocusedWritingSurfaceState,
        bindingResult:
            CodexResponseAnnotationPopupBindingResult?
    ) {
        record(
            "codex.surface.responseSelection.activationCompleted",
            fields: [
                "outcome":
                    disposition
                        .diagnosticOutcome,
                "attempts":
                    String(attempts),
                "elapsedMs": elapsedMilliseconds(
                    since: startedAtUptimeNanoseconds
                ),
                "physicalGestureIdentifier":
                    String(physicalGestureIdentifier),
                "pointerSequence":
                    String(pointerSequence),
                "captureObservationSequence":
                    bindingResult?
                        .latestObservationSequence
                        .map(String.init) ?? "nil",
                "processIdentifier":
                    String(processIdentifier),
                "rootProcessMatched":
                    bool(surface.rootProcessMatched),
                "captureProcessMatched":
                    bindingResult.map {
                        bool($0.captureProcessMatched)
                    } ?? "unknown",
                "focusedWindowProcessMatched":
                    bindingResult.map {
                        bool(
                            $0
                                .focusedWindowProcessMatched
                        )
                    } ?? "unknown",
                "windowMatched":
                    bindingResult.map {
                        bool($0.windowMatched)
                    } ?? "unknown",
                "bindingOutcome":
                    bindingResult?.outcome.rawValue ??
                    "notAttempted",
                "route":
                    String(describing: surface.route),
                "writingTarget":
                    surface.writingTarget.map {
                        String(describing: $0)
                    } ?? "nil",
            ]
        )
    }

    static func recordPlacementRecovery(
        kind: CodexPlacementRecoveryDiagnosticKind,
        surface: SuggestionSurfaceState? = nil,
        revisionID: UInt64? = nil,
        processIdentifier: pid_t? = nil,
        missCount: Int? = nil,
        attempt: Int? = nil,
        forcedBridgeRefresh: Bool? = nil,
        bridgeEnabled: Bool? = nil,
        bridgeAttributeCount: Int? = nil,
        source: String? = nil,
        unresolvedAttemptCount: Int? = nil,
        resetReason: String? = nil
    ) {
        let name: String
        switch kind {
        case .started:
            name =
                "codex.surface.placementRecovery.started"
        case .bridgeRefreshed:
            name =
                "codex.surface.placementRecovery.bridgeRefreshed"
        case .recovered:
            name =
                "codex.surface.placementRecovery.recovered"
        case .unresolved:
            name =
                "codex.surface.placementRecovery.unresolved"
        case .reset:
            name =
                "codex.surface.placementRecovery.reset"
        }

        var fields = surface.map(surfaceFields) ?? [:]
        if let revisionID {
            fields["recoveryRevisionId"] =
                String(revisionID)
        }
        if let processIdentifier {
            fields["processIdentifier"] =
                String(processIdentifier)
        }
        if let missCount {
            fields["missCount"] = String(missCount)
        }
        if let attempt {
            fields["attempt"] = String(attempt)
        }
        if let forcedBridgeRefresh {
            fields["forceBridgeRefresh"] =
                bool(forcedBridgeRefresh)
        }
        if let bridgeEnabled {
            fields["bridgeEnabled"] =
                bool(bridgeEnabled)
        }
        if let bridgeAttributeCount {
            fields["bridgeAttributeCount"] =
                String(bridgeAttributeCount)
        }
        if let source {
            fields["source"] = source
        }
        if let unresolvedAttemptCount {
            fields["unresolvedRecoveryAttempts"] =
                String(unresolvedAttemptCount)
        }
        if let resetReason {
            fields["reason"] = resetReason
        }
        record(name, fields: fields)
    }

    private static func record(
        _ name: String,
        fields: @autoclosure () -> [String: String]
    ) {
        #if DEBUG
        guard DevelopmentDiagnostics.shared.isRecordingEnabled() else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: name,
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields()
        ))
        #else
        _ = name
        _ = fields
        #endif
    }

    private static func surfaceFields(
        _ surface: SuggestionSurfaceState
    ) -> [String: String] {
        var fields: [String: String] = [
            "surfaceID": surface.surfaceID,
            "revisionId": String(surface.revisionId),
            "draftLength": String(surface.draft.count),
            "hasPlacement": bool(surface.placement != nil),
            "placementReadiness":
                surface
                    .placementReadiness
                    .diagnosticDescription,
            "canInject": bool(surface.canInject),
            "proofKind": surface.proofKind.rawValue,
        ]
        if let projectionBaseDraft =
                surface.projectionBaseDraft {
            fields["projectionBaseDraftLength"] =
                String(projectionBaseDraft.count)
        }
        if let placement = surface.placement {
            fields["remainingInlineWidth"] =
                String(
                    format: "%.3f",
                    placement.remainingInlineWidth
                )
            fields["lineHeight"] =
                placement.lineHeight.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["fontName"] =
                placement.fontName ?? "nil"
            fields["fontSize"] =
                placement.fontSize.map {
                    String(format: "%.3f", $0)
                } ?? "nil"
            fields["composeFrame"] =
                NSStringFromRect(placement.composeFrame)
            fields["caretRect"] =
                NSStringFromRect(placement.caretRect)
        }
        return fields
    }

    private static func elapsedMilliseconds(
        since startedAtUptimeNanoseconds: UInt64
    ) -> String {
        let now =
            DispatchTime.now().uptimeNanoseconds
        let elapsedNanoseconds =
            now >= startedAtUptimeNanoseconds
                ? now - startedAtUptimeNanoseconds
                : 0
        return String(
            format: "%.3f",
            Double(elapsedNanoseconds) / 1_000_000
        )
    }

    private static func bool(_ value: Bool) -> String {
        value ? "true" : "false"
    }
}
