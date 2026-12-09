import AppKit
import Foundation
import SpellTypeDiagnostics

public struct SupportReportDraft: Equatable {
    public let appName: String
    public let bundleId: String
    public let macOSVersion: String
    public let spellTypeVersion: String
    public let axHealthSummary: String?
    public let suppressionReasons: [String: Int]?
    public let keystrokeCount: Int?
    public let inferenceRequestCount: Int?
    public let suggestionsShown: Int?
    public let autocompleteHealthSummary: ProductAutocompleteHealthSummary?

    public init(
        appName: String,
        bundleId: String,
        macOSVersion: String,
        spellTypeVersion: String,
        axHealthSummary: String?,
        suppressionReasons: [String: Int]?,
        keystrokeCount: Int?,
        inferenceRequestCount: Int?,
        suggestionsShown: Int?,
        autocompleteHealthSummary: ProductAutocompleteHealthSummary?
    ) {
        self.appName = appName
        self.bundleId = bundleId
        self.macOSVersion = macOSVersion
        self.spellTypeVersion = spellTypeVersion
        self.axHealthSummary = axHealthSummary
        self.suppressionReasons = suppressionReasons
        self.keystrokeCount = keystrokeCount
        self.inferenceRequestCount = inferenceRequestCount
        self.suggestionsShown = suggestionsShown
        self.autocompleteHealthSummary = autocompleteHealthSummary
    }
}

@MainActor
final class SupportReportService {
    static let shared = SupportReportService()

    private init() {}

    func makeIssueReportDraft(
        appName: String,
        bundleId: String,
        axHealthSummary: String? = nil,
        suppressionReasons: [String: Int]? = nil,
        keystrokeCount: Int? = nil,
        inferenceRequestCount: Int? = nil,
        suggestionsShown: Int? = nil,
        autocompleteHealthSummary: ProductAutocompleteHealthSummary? = nil
    ) -> SupportReportDraft {
        let resolvedAutocompleteHealthSummary = autocompleteHealthSummary ??
            DevelopmentDiagnostics.shared.productAutocompleteHealthSummary(appBundleId: bundleId)
        return SupportReportDraft(
            appName: appName,
            bundleId: bundleId,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            spellTypeVersion: appVersion,
            axHealthSummary: axHealthSummary,
            suppressionReasons: suppressionReasons,
            keystrokeCount: keystrokeCount,
            inferenceRequestCount: inferenceRequestCount,
            suggestionsShown: suggestionsShown,
            autocompleteHealthSummary: resolvedAutocompleteHealthSummary
        )
    }

    func prefilledDescription(for draft: SupportReportDraft) -> String {
        let suppressionSummary: String
        if let reasons = draft.suppressionReasons, !reasons.isEmpty {
            suppressionSummary = reasons.sorted { $0.key < $1.key }
                .map { "\($0.key): \($0.value)" }.joined(separator: ", ")
        } else {
            suppressionSummary = "None"
        }
        let autocompleteHealth = autocompleteHealthDescription(draft.autocompleteHealthSummary)

        return """
        App Compatibility Report: \(draft.appName)
        Bundle ID: \(draft.bundleId)
        macOS: \(draft.macOSVersion)
        SpellType: \(draft.spellTypeVersion)
        AX Health: \(draft.axHealthSummary ?? "N/A")
        Keystrokes: \(draft.keystrokeCount ?? 0), Inference Requests: \(draft.inferenceRequestCount ?? 0), Suggestions Shown: \(draft.suggestionsShown ?? 0)
        Suppression Reasons: \(suppressionSummary)
        Autocomplete Health: \(autocompleteHealth)

        [Please add any additional notes here]
        """
    }

    @discardableResult
    func copyReportToClipboard(description: String) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(reportBody(description: description), forType: .string)
    }

    private func reportBody(description: String) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let macOS = ProcessInfo.processInfo.operatingSystemVersionString

        return """
        \(description)

        ---
        SpellType \(version) (\(build))
        macOS \(macOS)
        """
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    private func autocompleteHealthDescription(
        _ summary: ProductAutocompleteHealthSummary?
    ) -> String {
        guard let summary else { return "N/A" }
        let evidenceIntegrity = summary.evidenceIntegrity
        let evidenceDescription = evidenceIntegrity.isComplete
            ? "complete"
            : "incomplete(dropped=\(evidenceIntegrity.recorderDroppedRecordCount),failedWrites=\(evidenceIntegrity.writerFailedWriteCount),failedWriteBytes=\(evidenceIntegrity.writerFailedWriteByteCount),failedEncodings=\(evidenceIntegrity.writerFailedEncodingCount),evidenceEvictions=\(evidenceIntegrity.writerEvidenceEvictionCount),evidenceEvictionBytes=\(evidenceIntegrity.writerEvidenceEvictionByteCount))"
        let projectionIntegrity = summary.projectionIntegrity
        let projectionDescription = projectionIntegrity.isComplete
            ? "complete"
            : "incomplete(failedWrites=\(projectionIntegrity.writerFailedWriteCount),failedWriteBytes=\(projectionIntegrity.writerFailedWriteByteCount),failedEncodings=\(projectionIntegrity.writerFailedEncodingCount),projectionEvictions=\(projectionIntegrity.writerProjectionEvictionCount),projectionEvictionBytes=\(projectionIntegrity.writerProjectionEvictionByteCount))"
        var parts: [String] = [
            "scope=\(summary.scope)",
            "evidence=\(evidenceDescription)",
            "projections=\(projectionDescription)",
            "events=\(summary.totalEvents)",
            "warnings=\(summary.warningCount)",
            "model=\(summary.modelRequestsCompleted)/\(summary.modelRequestsStarted)",
            "display=\(summary.displayRendered)/\(summary.displayApplyRequested)",
            "renderRejected=\(summary.displayRenderRejected)",
            "displayDropped=\(summary.displayDropped)",
        ]
        if summary.modelCancelCommands > 0 {
            parts.append("modelCancels=\(summary.modelCancelCommands)")
        }
        if let topPrimaryBlocker = summary.topPrimaryBlocker {
            parts.append("topBlocker=\(topPrimaryBlocker):\(summary.topPrimaryBlockerCount)")
        }
        if let topRenderRejection = summary.topRenderRejection {
            parts.append("topRenderRejection=\(topRenderRejection):\(summary.topRenderRejectionCount)")
        }
        if let topDisplayDrop = summary.topDisplayDrop {
            parts.append("topDisplayDrop=\(topDisplayDrop):\(summary.topDisplayDropCount)")
        }
        if let cacheReuseRate = summary.cacheReuseRate {
            parts.append("cacheReuse=\(String(format: "%.0f%%", cacheReuseRate * 100))")
        }
        if let modelLatencyP90Ms = summary.modelLatencyP90Ms {
            parts.append("modelP90Ms=\(String(format: "%.0f", modelLatencyP90Ms))")
        }
        if !summary.findings.isEmpty {
            parts.append("findings=\(summary.findings.prefix(5).joined(separator: " | "))")
        }
        return parts.joined(separator: ", ")
    }
}
