import Combine
import Foundation

import SpellTypeDiagnostics

enum AppStateModeLabels {
    static let suggestionsReady = "Suggestions Ready"
    static let autocompletePaused = "Autocomplete Paused"
}

/// Observable state for the entire app, used to drive the menu bar status indicator.
///
/// Runtime-owned components update this state as input availability changes.
/// Menu bar and settings views observe it; they do not decide live runtime state.
@MainActor
public final class AppState: ObservableObject {

    public enum SettingsDestination: Equatable {
        case general
        case reportIssue
    }

    // MARK: - Status

    public enum Status: String, Equatable {
        case ready = "Ready"
        case paused = "Paused"
        case disabled = "Disabled"
    }

    public enum PermissionRequirement: Equatable {
        case accessibility
        case textFieldAccessRefresh

        var actionTitle: String {
            switch self {
            case .accessibility:
                "Turn On Text Field & Keyboard Access"
            case .textFieldAccessRefresh:
                "Refresh Text Field & Keyboard Access"
            }
        }

        var systemImageName: String {
            switch self {
            case .accessibility:
                "hand.raised"
            case .textFieldAccessRefresh:
                "arrow.clockwise"
            }
        }
    }

    public enum ModelRecoveryRequirement: Equatable {
        case modelInstallation

        var actionTitle: String {
            "Open Model Setup"
        }

        var systemImageName: String {
            "arrow.down.circle"
        }
    }

    @Published public private(set) var status: Status = .disabled
    @Published public private(set) var permissionRequirement: PermissionRequirement?
    @Published public private(set) var modelRecoveryRequirement: ModelRecoveryRequirement?

    /// The SF Symbol name for the current status.
    public var statusIcon: String {
        switch status {
        case .ready: return "circle.fill"
        case .paused: return "pause.circle"
        case .disabled: return "circle.slash"
        }
    }

    /// A detailed description of the current status for display in settings or tooltips.
    public var statusDescription: String {
        switch status {
        case .ready: return "Ready for suggestions"
        case .paused: return "Paused — Toggle from menu bar to resume"
        case .disabled:
            return modeLabel
        }
    }

    /// A human-readable label for the current mode.
    @Published public private(set) var modeLabel: String = "Starting..."

    // MARK: - Session Statistics

    /// Number of suggestions accepted this session.
    @Published public var suggestionsAccepted: Int = 0 {
        didSet {
            DiagnosticLog.log("[AppState] suggestionsAccepted incremented: \(oldValue) → \(suggestionsAccepted)")
        }
    }

    /// Total number of suggestions displayed this session.
    @Published public var suggestionsShown: Int = 0

    /// Number of suggestions dismissed (not accepted) this session.
    @Published public var suggestionsDismissed: Int = 0

    /// Acceptance rate for this session, or nil if no suggestions have been shown.
    public var acceptanceRate: Double? {
        guard suggestionsShown > 0 else { return nil }
        return Double(suggestionsAccepted) / Double(suggestionsShown)
    }

    /// Pre-filled diagnostic data for the support report form.
    @Published public var pendingReportData: SupportReportDraft?

    /// One-shot navigation request for the settings window.
    @Published public var pendingSettingsDestination: SettingsDestination?

    // MARK: - Initialization

    public init() {}

    // MARK: - Status Transitions

    /// Transition to ready state.
    func setReady() {
        let previous = status
        status = .ready
        permissionRequirement = nil
        modelRecoveryRequirement = nil
        modeLabel = AppStateModeLabels.suggestionsReady
        DiagnosticLog.log("[AppState] Transition: \(previous.rawValue) → ready")
    }

    /// Transition to paused state.
    func setPaused() {
        let previous = status
        status = .paused
        permissionRequirement = nil
        modelRecoveryRequirement = nil
        modeLabel = AppStateModeLabels.autocompletePaused
        DiagnosticLog.log("[AppState] Transition: \(previous.rawValue) → paused")
    }

    /// Mark as disabled for a runtime gate that prevents suggestions.
    func setDisabled(
        reason: String = "Permissions Required",
        permissionRequirement: PermissionRequirement? = nil
    ) {
        let previous = status
        status = .disabled
        self.permissionRequirement = permissionRequirement
        modelRecoveryRequirement = nil
        modeLabel = reason
        DiagnosticLog.log(
            "[AppState] Transition: \(previous.rawValue) → disabled (reason=\(reason), permissionRequirement=\(String(describing: permissionRequirement)))"
        )
    }

    func setModelRecoveryRequired(reason: String = "Model Setup Required") {
        let previous = status
        status = .disabled
        permissionRequirement = nil
        modelRecoveryRequirement = .modelInstallation
        modeLabel = reason
        DiagnosticLog.log(
            "[AppState] Transition: \(previous.rawValue) → disabled (reason=\(reason), modelRecoveryRequirement=modelInstallation)"
        )
    }

    func setModelRecoveryInProgress(reason: String) {
        let previous = status
        status = .disabled
        permissionRequirement = nil
        modelRecoveryRequirement = .modelInstallation
        modeLabel = reason
        DiagnosticLog.log(
            "[AppState] Transition: \(previous.rawValue) → disabled (reason=\(reason), modelRecoveryRequirement=modelInstallation)"
        )
    }

    /// Resets all session statistics to zero.
    public func resetSessionStats() {
        DiagnosticLog.log("[AppState] Session stats reset: accepted=\(suggestionsAccepted), shown=\(suggestionsShown), dismissed=\(suggestionsDismissed)")
        suggestionsAccepted = 0
        suggestionsShown = 0
        suggestionsDismissed = 0
    }
}
