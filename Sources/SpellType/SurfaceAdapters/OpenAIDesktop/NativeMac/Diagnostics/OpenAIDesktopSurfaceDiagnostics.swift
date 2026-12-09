import Darwin
import SpellTypeDiagnostics

/// Development-only records for OpenAI Desktop host mechanics.
enum OpenAIDesktopSurfaceDiagnostics {
    private static let subsystem =
        "surface.openAIDesktop.nativeMac"
    private static let appBundleId = "com.openai.codex"

    static func recordRouteBridgeActivation(
        processIdentifier: pid_t,
        beforeValue: Bool?,
        beforeReadErrorCode: Int,
        setErrorCode: Int?,
        afterValue: Bool?,
        afterReadErrorCode: Int?,
        isEnabled: Bool,
        didEnable: Bool,
        routeWasRetried: Bool,
        route: OpenAIDesktopSurfaceRoute,
        routeAcquisitionDisposition:
            OpenAIDesktopRouteAcquisitionDisposition,
        routeProofVariant: OpenAIDesktopRouteProofVariant?,
        readIntent: OpenAIDesktopRouteReadIntent,
        bridgeActivationTimeoutMilliseconds: Int
    ) {
        #if DEBUG
        guard DevelopmentDiagnostics.shared
            .isRecordingEnabled() else {
            return
        }
        DevelopmentDiagnostics.shared.record(
            DevelopmentDiagnosticEvent(
                name:
                    "openAIDesktop.route.bridgeActivation",
                subsystem: subsystem,
                appBundleId: appBundleId,
                fields: [
                    "processIdentifier":
                        String(processIdentifier),
                    "beforeValue":
                        beforeValue.map(String.init) ??
                        "unavailable",
                    "beforeReadErrorCode":
                        String(beforeReadErrorCode),
                    "setWasAttempted":
                        String(setErrorCode != nil),
                    "setErrorCode":
                        setErrorCode.map(String.init) ??
                        "notAttempted",
                    "verificationReadWasAttempted":
                        String(afterReadErrorCode != nil),
                    "afterValue":
                        afterValue.map(String.init) ??
                        "unavailable",
                    "afterReadErrorCode":
                        afterReadErrorCode.map(String.init) ??
                        "notAttempted",
                    "isEnabled": String(isEnabled),
                    "didEnable": String(didEnable),
                    "routeWasRetried":
                        String(routeWasRetried),
                    "route":
                        String(describing: route),
                    "routeAcquisitionDisposition":
                        String(
                            describing:
                                routeAcquisitionDisposition
                        ),
                    "routeProofVariant":
                        routeProofVariant?.rawValue ?? "none",
                    "readIntent": readIntent.rawValue,
                    "bridgeActivationTimeoutMs":
                        String(
                            bridgeActivationTimeoutMilliseconds
                        ),
                ]
            )
        )
        #else
        _ = processIdentifier
        _ = beforeValue
        _ = beforeReadErrorCode
        _ = setErrorCode
        _ = afterValue
        _ = afterReadErrorCode
        _ = isEnabled
        _ = didEnable
        _ = routeWasRetried
        _ = route
        _ = routeAcquisitionDisposition
        _ = routeProofVariant
        _ = readIntent
        _ = bridgeActivationTimeoutMilliseconds
        #endif
    }
}
