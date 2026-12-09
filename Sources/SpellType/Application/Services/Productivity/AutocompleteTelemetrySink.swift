/// Opaque marker supplied by the outcome observer for one acceptance.
public struct AutocompleteTelemetryRecordingLease: Sendable {}

/// Observes content-free autocomplete outcomes without authorizing acceptance.
@MainActor
public protocol AutocompleteTelemetrySink: AnyObject {
    func recordWritingActivity()
    func recordSuggestionShown()
    func makeAcceptanceRecordingLease() -> AutocompleteTelemetryRecordingLease
    func recordSuggestionAccepted(
        using lease: AutocompleteTelemetryRecordingLease
    )
}

public extension AutocompleteTelemetrySink {
    func makeAcceptanceRecordingLease() -> AutocompleteTelemetryRecordingLease {
        AutocompleteTelemetryRecordingLease()
    }
}

@MainActor
final class NoOpAutocompleteTelemetrySink: AutocompleteTelemetrySink {
    static let shared = NoOpAutocompleteTelemetrySink()

    private init() {}

    func recordWritingActivity() {}

    func recordSuggestionShown() {}

    func recordSuggestionAccepted(
        using _: AutocompleteTelemetryRecordingLease
    ) {}
}
