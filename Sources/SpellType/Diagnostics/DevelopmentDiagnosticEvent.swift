import Foundation

public enum DevelopmentDiagnosticTrace {
    @TaskLocal public static var currentTraceId: String?
}

public struct DevelopmentDiagnosticEvent: Sendable {
    public let name: String
    public let subsystem: String
    public let traceId: String?
    public let appBundleId: String?
    public let fields: [String: String]
    public let includeResource: Bool

    public init(
        name: String,
        subsystem: String,
        traceId: String? = nil,
        appBundleId: String? = nil,
        fields: @autoclosure () -> [String: String] = [:],
        includeResource: Bool = false
    ) {
        self.name = name
        self.subsystem = subsystem
        self.traceId = traceId
        self.appBundleId = appBundleId
        self.fields = DevelopmentDiagnostics.shared.isRecordingEnabled() ? fields() : [:]
        self.includeResource = includeResource
    }
}

public extension DevelopmentDiagnostics {
    func record(_ event: DevelopmentDiagnosticEvent) {
        guard isRecordingEnabled() else { return }
        recordEvent(
            event.name,
            subsystem: event.subsystem,
            traceId: event.traceId ?? DevelopmentDiagnosticTrace.currentTraceId,
            appBundleId: event.appBundleId,
            fields: event.fields,
            includeResource: event.includeResource
        )
    }
}
