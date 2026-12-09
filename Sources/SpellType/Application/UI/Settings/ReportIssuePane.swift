import SwiftUI

@MainActor
struct ReportIssuePane: View {
    @ObservedObject var appState: AppState
    @State private var issueDescription = ""
    @State private var copySucceeded: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection(
                "What Went Wrong?",
                footer: "Include the steps to reproduce the issue and what you expected to happen."
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Describe the issue")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    TextEditor(text: $issueDescription)
                        .font(.body)
                        .frame(minHeight: 130)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(SettingsColors.elevatedCardBackground)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(SettingsColors.subtleStroke, lineWidth: 1)
                        )
                }
                .padding(14)
            }

            SettingsSection(
                "Copy Report",
                footer: "Review the report and remove private details before sharing it."
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        copySucceeded = SupportReportService.shared.copyReportToClipboard(
                            description: issueDescription
                        )
                    } label: {
                        Label("Copy Report", systemImage: "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(issueDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if let copySucceeded {
                        Text(copySucceeded ? "Report copied." : "The report could not be copied.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
            }
        }
        .onChange(of: issueDescription) {
            copySucceeded = nil
        }
        .onChange(of: appState.pendingReportData, initial: true) { _, newValue in
            if let data = newValue {
                issueDescription = SupportReportService.shared.prefilledDescription(for: data)
                appState.pendingReportData = nil
            }
        }
    }
}
