import SwiftUI

@MainActor
struct AppCompatibilityPane: View {
    @ObservedObject var appState: AppState
    @StateObject private var viewModel:
        AppCompatibilityViewModel
    @State private var searchText: String = ""
    @State private var expandedProfileID: String?

    init(
        appState: AppState,
        catalogService:
            (any AppCompatibilityCatalogServing)? =
                nil
    ) {
        self.appState = appState
        _viewModel = StateObject(
            wrappedValue:
                AppCompatibilityViewModel(
                    catalogService:
                        catalogService
                )
        )
    }

    private var supportedProfiles:
        [AppCompatibilityRowPresentation] {
        let profiles = viewModel.rows
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return profiles }
        return profiles.filter {
            $0.displayName.localizedCaseInsensitiveContains(trimmed)
                || $0.hostDisplayName.localizedCaseInsensitiveContains(trimmed)
                || $0.hostBundleId.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        SettingsPane(title: SettingsTab.apps.title, subtitle: SettingsTab.apps.subtitle) {
            SettingsSection("Search") {
                TextField("Search supported apps", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
            }

            SettingsSection(
                "Supported Apps",
                footer: "SpellType enters the autocomplete pipeline only in these apps."
            ) {
                if supportedProfiles.isEmpty {
                    Text(searchText.isEmpty ? "No supported apps configured." : "No supported apps match your search.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(14)
                } else {
                    ForEach(Array(supportedProfiles.enumerated()), id: \.element.id) { index, profile in
                        supportedAppRow(for: profile)
                        if index < supportedProfiles.count - 1 {
                            SettingsCardDivider()
                        }
                    }
                }
            }
        }
    }

    private func supportedAppRow(
        for profile: AppCompatibilityRowPresentation
    ) -> some View {
        let bundleID = profile.hostBundleId
        let profileID = profile.id
        let isExpanded = expandedProfileID == profileID

        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    expandedProfileID = isExpanded ? nil : profileID
                }
            } label: {
                HStack(spacing: 12) {
                    appIcon(for: profile)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.displayName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.primary)
                        Text(bundleID)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 12)

                    SettingsBadge(text: "Supported", tint: .green)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")

            if isExpanded {
                expandedDetail(for: profile, bundleID: bundleID)
            }
        }
    }

    @ViewBuilder
    private func appIcon(
        for profile: AppCompatibilityRowPresentation
    ) -> some View {
        if let icon = profile.hostIcon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 28, height: 28)
        } else {
            Image(systemName: "app")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
    }

    private func expandedDetail(
        for profile: AppCompatibilityRowPresentation,
        bundleID: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(
                "SpellType has a dedicated \(profile.displayName) integration in \(profile.hostDisplayName)."
            )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                appState.pendingReportData = SupportReportService.shared.makeIssueReportDraft(
                    appName: profile.displayName,
                    bundleId: bundleID
                )
            } label: {
                Label("Report Issue", systemImage: "exclamationmark.bubble")
            }
            .controlSize(.small)
        }
        .padding(.leading, 54)
        .padding(.trailing, 14)
        .padding(.bottom, 12)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

}
