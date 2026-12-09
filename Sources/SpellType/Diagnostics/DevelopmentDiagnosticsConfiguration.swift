import Foundation

enum DevelopmentDiagnosticsConfiguration {
    #if DEBUG
    static let isEnabled =
        ProcessInfo.processInfo.environment["SPELLTYPE_ENABLE_LOCAL_DIAGNOSTICS"] == "1"
    #else
    static let isEnabled = false
    #endif
}
