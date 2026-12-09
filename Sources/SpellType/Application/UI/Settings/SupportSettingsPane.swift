import SwiftUI

@MainActor
struct SupportSettingsPane: View {
    @ObservedObject var appState: AppState
    @Binding var mode: SettingsSupportMode

    var body: some View {
        switch mode {
        case .overview:
            overview
        case .reportIssue:
            reportIssue
        }
    }

    private var overview: some View {
        SettingsPane(title: SettingsTab.support.title, subtitle: SettingsTab.support.subtitle) {
            SettingsSection(
                "Get Help",
                footer: "Prepare a local report to review before sharing."
            ) {
                SettingsActionRow(
                    systemImage: "exclamationmark.bubble",
                    tint: .orange,
                    title: "Report an issue",
                    subtitle: "Describe what happened and copy the report as text."
                ) {
                    mode = .reportIssue
                }
            }
        }
    }

    private var reportIssue: some View {
        SettingsPane(title: "Report Issue", subtitle: "Describe what happened and review the report before sharing.") {
            Button {
                mode = .overview
            } label: {
                Label("Back to Support", systemImage: "chevron.left")
                    .font(.callout.weight(.medium))
            }
            .buttonStyle(.plain)

            ReportIssuePane(appState: appState)
        }
    }
}
