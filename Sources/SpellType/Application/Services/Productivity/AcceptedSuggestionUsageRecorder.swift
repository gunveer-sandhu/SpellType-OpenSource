import Foundation

import SpellTypeSuggestionHandoff

public enum AcceptedSuggestionSource: String, Equatable, Sendable {
    case capturedTab
    case bufferedRepeat

    var diagnosticLabel: String {
        rawValue
    }
}

/// Observes a completed autocomplete acceptance after the host write has
/// succeeded. This boundary cannot authorize, reserve, delay, or reject an
/// acceptance.
@MainActor
public protocol AcceptedSuggestionUsageRecording: AnyObject, Sendable {
    func recordAcceptedSuggestion(
        acceptedText: String,
        surface: SuggestionSurfaceState,
        appBundleId: String?,
        source: AcceptedSuggestionSource
    )
}

@MainActor
public final class AcceptedSuggestionUsageRecorder:
    AcceptedSuggestionUsageRecording
{
    public static let shared = AcceptedSuggestionUsageRecorder()

    private weak var appState: AppState?
    private let autocompleteTelemetry: any AutocompleteTelemetrySink
    private let productivityStats: ProductivityStatsStore

    public init(
        appState: AppState? = nil,
        autocompleteTelemetry: (any AutocompleteTelemetrySink)? = nil,
        productivityStats: ProductivityStatsStore = .shared
    ) {
        self.appState = appState
        self.autocompleteTelemetry = autocompleteTelemetry
            ?? NoOpAutocompleteTelemetrySink.shared
        self.productivityStats = productivityStats
    }

    public func attach(appState: AppState?) {
        self.appState = appState
    }

    public func recordAcceptedSuggestion(
        acceptedText: String,
        surface: SuggestionSurfaceState,
        appBundleId: String?,
        source: AcceptedSuggestionSource
    ) {
        let telemetryRecordingLease =
            autocompleteTelemetry.makeAcceptanceRecordingLease()

        appState?.suggestionsAccepted += 1
        autocompleteTelemetry.recordSuggestionAccepted(
            using: telemetryRecordingLease
        )

        let estimatedSavedSeconds =
            ProductivityStatsConfiguration.estimatedTimeSavedSeconds(
                forAcceptedText: acceptedText
            )
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.usage.acceptedSuggestionObserved",
            appBundleId: appBundleId,
            fields: [
                "acceptedTextLength": String(acceptedText.count),
                "estimatedSavedSeconds": String(estimatedSavedSeconds),
                "revisionId": String(surface.revisionId),
                "source": source.diagnosticLabel,
                "surfaceID": surface.surfaceID,
            ]
        )

        // Local productivity persistence runs after the accepted write. It is
        // never consulted by autocomplete or the host-post authorization path.
        Task { @MainActor [productivityStats] in
            productivityStats.recordAcceptedSuggestion(
                acceptedText: acceptedText
            )
        }
    }
}
