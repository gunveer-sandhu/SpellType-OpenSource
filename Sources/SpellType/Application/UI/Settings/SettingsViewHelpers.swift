import SwiftUI

// MARK: - SettingsViewHelpers

/// Extracted pure logic shared by SettingsView and its sub-panes.
enum SettingsViewHelpers {

    // MARK: - Status Color

    /// Maps an AppState status to its display color.
    static func statusColor(for status: AppState.Status, modeLabel _: String? = nil) -> Color {
        switch status {
        case .ready:    return .green
        case .paused:   return .orange
        case .disabled: return .red
        }
    }

}
