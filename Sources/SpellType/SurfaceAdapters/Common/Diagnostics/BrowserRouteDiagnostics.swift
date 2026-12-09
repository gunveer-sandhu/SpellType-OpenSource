import Foundation
import SpellTypeDiagnostics

enum BrowserRouteDiagnostics {
    static func recordSlowRead(
        appBundleId: String,
        processIdentifier: Int32,
        result: String,
        durationMilliseconds: Double
    ) {
        #if DEBUG
        guard DevelopmentDiagnostics.shared.isRecordingEnabled() else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "browser.surface.routeSnapshot.readSlow",
            subsystem: "surface.browser.route",
            appBundleId: appBundleId,
            fields: [
                "processIdentifier": String(processIdentifier),
                "result": result,
                "durationMs": String(format: "%.3f", durationMilliseconds),
                "budgetMs": "12",
            ]
        ))
        #else
        _ = appBundleId
        _ = processIdentifier
        _ = result
        _ = durationMilliseconds
        #endif
    }
}
