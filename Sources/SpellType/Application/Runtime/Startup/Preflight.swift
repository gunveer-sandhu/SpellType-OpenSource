import AppKit
import SpellTypeAccessibility
import SpellTypeDiagnostics
import SpellTypeInputEvents
import SpellTypeModel
import Foundation

@MainActor
internal struct StartupPreflightReport: Equatable {
    let modelsInstalled: Bool
    let accessibilityTrusted: Bool
    let inputEventAccess: InputEventAccessPreflightReport
    let inputStart: InputStartPreflightReport
}

@MainActor
internal struct InputEventAccessPreflightReport: Equatable {
    let checked: Bool
    let canCreateDefaultEventTap: Bool
    let canPostEvents: Bool
    let failure: InputEventAccessProbeFailure?

    var ready: Bool {
        checked && canCreateDefaultEventTap && canPostEvents &&
            failure == nil
    }

    static let notChecked = InputEventAccessPreflightReport(
        checked: false,
        canCreateDefaultEventTap: false,
        canPostEvents: false,
        failure: nil
    )

    static func checked(_ report: InputEventAccessProbeReport) -> InputEventAccessPreflightReport {
        InputEventAccessPreflightReport(
            checked: true,
            canCreateDefaultEventTap: report.canCreateDefaultEventTap,
            canPostEvents: report.canPostEvents,
            failure: report.failure
        )
    }
}

@MainActor
internal struct InputStartPreflightReport: Equatable {
    let frontmostBundleId: String?
}

@MainActor
internal enum StartupPreflight {
    static func evaluate(
        modelFilesAvailable: @MainActor () -> Bool = {
            ApplicationModelEngine.hasAvailableModelFiles
        },
        accessibilityTrusted: @MainActor () -> Bool = {
            LiveAccessibilityTrustRequester().isTrusted()
        },
        inputEventAccessProbe: @MainActor () -> InputEventAccessProbeReport = {
            InputEventAccessProbe.evaluate()
        },
        frontmostBundleIdProvider: @MainActor () -> String? = {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }
    ) -> StartupPreflightReport {
        let start = CFAbsoluteTimeGetCurrent()
        let modelsInstalled = modelFilesAvailable()
        let accessibilityReady = accessibilityTrusted()
        let inputEventAccess = accessibilityReady
            ? InputEventAccessPreflightReport.checked(inputEventAccessProbe())
            : .notChecked
        let frontmostBundleId = frontmostBundleIdProvider()
        let inputStart = InputStartPreflightReport(
            frontmostBundleId: frontmostBundleId
        )
        let durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000

        DiagnosticLog.log(
            "[App] Startup preflight completed in \(String(format: "%.1f", durationMs))ms: modelsInstalled=\(modelsInstalled), accessibility=\(accessibilityReady), inputEventTapReady=\(inputEventAccess.ready), inputEventFailure=\(String(describing: inputEventAccess.failure))"
        )

        return StartupPreflightReport(
            modelsInstalled: modelsInstalled,
            accessibilityTrusted: accessibilityReady,
            inputEventAccess: inputEventAccess,
            inputStart: inputStart
        )
    }
}
