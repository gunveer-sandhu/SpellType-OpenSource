import Darwin
import SpellTypeAccessibility
import SpellTypeDiagnostics

enum ChatGPTSurfaceDiagnostics {
    static var isEnabled: Bool {
        #if DEBUG
        DevelopmentDiagnostics.shared.isRecordingEnabled()
        #else
        false
        #endif
    }

    static func recordExtractionFailure(
        browser: String? = nil,
        appBundleIdOverride: String? = nil,
        source: String,
        phase: String,
        revisionId: UInt64? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "chatgpt.surface.extraction.failure",
            subsystem: subsystem(browser: browser, source: source),
            appBundleId: appBundleIdOverride ?? appBundleId(browser: browser),
            fields: fields().merging([
                "browser": browser ?? "nativeMac",
                "source": source,
                "phase": phase,
                "revisionId": revisionId.map(String.init) ?? "nil",
            ]) { existing, _ in existing }
        ))
        #else
        _ = browser
        _ = appBundleIdOverride
        _ = source
        _ = phase
        _ = revisionId
        _ = fields
        #endif
    }

    static func recordAccessibilityBridgeActivation(
        report: AXHostAccessibilityBridgeActivationReport,
        processIdentifier: pid_t,
        attempt: Int
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(
            DevelopmentDiagnosticEvent(
                name:
                    "chatgpt.surface.accessibilityBridge.activation",
                subsystem:
                    "surface.chatgpt.unifiedDesktop",
                appBundleId: "com.openai.codex",
                fields: [
                    "processIdentifier":
                        String(processIdentifier),
                    "attempt": String(attempt),
                    "enabled": String(report.isEnabled),
                    "didEnableEnhancedUserInterface":
                        String(
                            report
                                .didEnableEnhancedUserInterface
                        ),
                    "attributeCount":
                        String(
                            report.attributeReports.count
                        ),
                ]
            )
        )
        #else
        _ = report
        _ = processIdentifier
        _ = attempt
        #endif
    }

    private static func subsystem(browser: String?, source: String) -> String {
        if let browser {
            return "surface.chatgpt.\(browser)"
        }
        return "surface.chatgpt.\(source)"
    }

    private static func appBundleId(browser: String?) -> String {
        switch browser {
        case "chrome":
            return "com.google.Chrome"
        case "safari":
            return "com.apple.Safari"
        default:
            return "com.openai.codex"
        }
    }
}
