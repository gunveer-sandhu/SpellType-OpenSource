import SwiftUI

@MainActor
struct GeneralSettingsPane: View {
    @ObservedObject private var appState: AppState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var productivityStats = ProductivityStatsStore.shared

    init(appState: AppState) {
        self.appState = appState
    }

    var body: some View {
        SettingsPane(title: SettingsTab.general.title, subtitle: SettingsTab.general.subtitle) {
            SettingsSection("Status") {
                SettingsStatusHeader(
                    systemImage: statusSystemImage,
                    tint: statusColor,
                    title: statusTitle,
                    subtitle: statusDescription,
                    trailingText: "\(ProductivityStatsStore.formattedCount(productivityStats.snapshot.acceptedAllTime)) accepted"
                )
            }

            SettingsSection(
                "Startup",
                footer: "Enable this to start SpellType in the menu bar when you log in."
            ) {
                SettingsToggleRow(
                    "Open SpellType at login",
                    isOn: launchAtLoginBinding
                )

                if let error = settings.launchAtLoginError {
                    SettingsCardDivider()
                    SettingsInfoRow(
                        systemImage: "exclamationmark.triangle.fill",
                        tint: .orange,
                        title: error
                    )
                }
            }

            SettingsSection("Compatibility", footer: compatibilityFooter) {
                SettingsToggleRow(
                    "Disable macOS Inline Predictions",
                    isOn: inlinePredictionsDisabledBinding,
                    trailing: AnyView(inlinePredictionsBadge)
                )
            }
        }
        .onAppear {
            productivityStats.refresh()
            settings.refreshSystemInlinePredictionState()
            settings.refreshLaunchAtLoginState()
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settings.launchAtLogin },
            set: { enabled in
                _ = settings.setLaunchAtLogin(enabled)
            }
        )
    }

    private var inlinePredictionsDisabledBinding: Binding<Bool> {
        Binding(
            get: { !settings.systemInlinePredictionsEnabled },
            set: { shouldDisable in
                if shouldDisable {
                    settings.disableSystemInlinePredictions()
                } else {
                    settings.enableSystemInlinePredictions()
                }
            }
        )
    }

    private var inlinePredictionsBadge: some View {
        SettingsBadge(
            text: settings.systemInlinePredictionsEnabled ? "Active" : "Disabled",
            tint: settings.systemInlinePredictionsEnabled ? .orange : .green
        )
    }

    private var compatibilityFooter: String {
        settings.systemInlinePredictionsEnabled
            ? "macOS can show its own inline completions alongside SpellType. Disabling them prevents overlapping suggestions."
            : "macOS inline predictions are disabled, so SpellType can own the suggestion overlay."
    }

    private var statusTitle: String {
        switch appState.status {
        case .ready:
            return "Active"
        case .paused:
            return "Paused"
        case .disabled:
            return appState.modeLabel
        }
    }

    private var statusSystemImage: String {
        switch appState.status {
        case .ready:
            return "checkmark"
        case .paused:
            return "pause.fill"
        case .disabled:
            return "exclamationmark"
        }
    }

    private var statusColor: Color {
        SettingsViewHelpers.statusColor(for: appState.status, modeLabel: appState.modeLabel)
    }

    private var statusDescription: String {
        switch appState.status {
        case .ready:
            return "SpellType is ready to suggest completions in supported apps."
        case .paused:
            return "Suggestions are hidden until you resume from the menu bar."
        case .disabled:
            return appState.statusDescription
        }
    }
}
