import SpellTypeDiagnostics

enum GmailSurfaceDiagnostics {
    private static let chromeAppBundleId = "com.google.Chrome"
    private static let safariAppBundleId = "com.apple.Safari"
    static var isEnabled: Bool {
        #if DEBUG
        DevelopmentDiagnostics.shared.isRecordingEnabled()
        #else
        false
        #endif
    }

    static func recordExtractionCompleted(
        browser: String,
        outcome: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(
            DevelopmentDiagnosticEvent(
                name: "gmail.surface.extraction.completed",
                subsystem: subsystem(browser: browser),
                appBundleId: appBundleId(browser: browser),
                fields: fields().merging([
                    "browser": browser,
                    "outcome": outcome,
                ]) { existing, _ in existing }
            )
        )
        #else
        _ = browser
        _ = outcome
        _ = fields
        #endif
    }

    static func recordPlacementResolution(
        browser: String,
        outcome: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(
            DevelopmentDiagnosticEvent(
                name: "gmail.surface.placement.resolved",
                subsystem: subsystem(browser: browser),
                appBundleId: appBundleId(browser: browser),
                fields: fields().merging([
                    "browser": browser,
                    "outcome": outcome,
                ]) { existing, _ in existing }
            )
        )
        #else
        _ = browser
        _ = outcome
        _ = fields
        #endif
    }

    static func recordFinderResolution(
        browser: String,
        outcome: String,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(
            DevelopmentDiagnosticEvent(
                name: "gmail.surface.finder.resolved",
                subsystem: subsystem(browser: browser),
                appBundleId: appBundleId(browser: browser),
                fields: fields().merging([
                    "browser": browser,
                    "outcome": outcome,
                ]) { existing, _ in existing }
            )
        )
        #else
        _ = browser
        _ = outcome
        _ = fields
        #endif
    }

    static func recordRenderProofRejected(
        browser: String,
        reason: String
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(
            DevelopmentDiagnosticEvent(
                name: "gmail.surface.renderProof.rejected",
                subsystem: subsystem(browser: browser),
                appBundleId: appBundleId(browser: browser),
                fields: [
                    "browser": browser,
                    "reason": reason,
                ]
            )
        )
        #else
        _ = browser
        _ = reason
        #endif
    }

    private static func subsystem(browser: String) -> String {
        "surface.gmail.\(browser)"
    }

    private static func appBundleId(browser: String) -> String {
        switch browser {
        case "safari":
            return safariAppBundleId
        default:
            return chromeAppBundleId
        }
    }
}
