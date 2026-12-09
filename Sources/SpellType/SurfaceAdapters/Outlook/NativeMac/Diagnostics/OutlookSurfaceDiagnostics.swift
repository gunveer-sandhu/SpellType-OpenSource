import Foundation
import SpellTypeDiagnostics

enum OutlookSurfaceDiagnostics {
    private static let subsystem = "surface.outlook.nativeMac"
    private static let appBundleId = "com.microsoft.Outlook"
    static var isEnabled: Bool {
        #if DEBUG
        DevelopmentDiagnostics.shared.isRecordingEnabled()
        #else
        false
        #endif
    }

    static func recordExtractionPhase(
        source: String,
        revisionId: UInt64,
        phase: String,
        outcome: String,
        durationMs: Double,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "outlook.surface.extraction.phase",
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields().merging([
                "source": source,
                "revisionId": String(revisionId),
                "phase": phase,
                "outcome": outcome,
                "durationMs": format(durationMs),
            ]) { existing, _ in existing }
        ))
        #else
        _ = source
        _ = revisionId
        _ = phase
        _ = outcome
        _ = durationMs
        _ = fields
        #endif
    }

    static func recordExtractionCompleted(
        source: String,
        revisionId: UInt64,
        outcome: String,
        durationMs: Double,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "outlook.surface.extraction.completed",
            subsystem: subsystem,
            appBundleId: appBundleId,
            fields: fields().merging([
                "source": source,
                "revisionId": String(revisionId),
                "outcome": outcome,
                "durationMs": format(durationMs),
            ]) { existing, _ in existing }
        ))
        #else
        _ = source
        _ = revisionId
        _ = outcome
        _ = durationMs
        _ = fields
        #endif
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
