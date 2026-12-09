import SwiftUI

@MainActor
public struct SettingsView: View {
    @ObservedObject private var appState: AppState
    @State private var selectedTab: SettingsTab = .general
    @State private var supportMode: SettingsSupportMode = .overview

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        SettingsShell(
            selectedTab: sidebarSelection
        ) {
            currentPane
        }
        .frame(minWidth: 720, idealWidth: 760, minHeight: 540, idealHeight: 600)
        .background(SettingsColors.windowBackground)
        .onChange(of: appState.pendingSettingsDestination, initial: true) { _, newValue in
            guard let destination = newValue else { return }
            let route = Self.route(for: destination)
            selectedTab = route.tab
            supportMode = route.supportMode
            appState.pendingSettingsDestination = nil
        }
        .onChange(of: appState.pendingReportData, initial: true) { _, newValue in
            guard newValue != nil else { return }
            selectedTab = .support
            supportMode = .reportIssue
        }
    }

    static func route(for destination: AppState.SettingsDestination) -> SettingsRoute {
        switch destination {
        case .general:
            SettingsRoute(tab: .general, supportMode: .overview)
        case .reportIssue:
            SettingsRoute(tab: .support, supportMode: .reportIssue)
        }
    }

    private var sidebarSelection: Binding<SettingsTab> {
        Binding(
            get: { selectedTab },
            set: { newSelection in
                selectedTab = newSelection
                supportMode = .overview
            }
        )
    }

    @ViewBuilder
    private var currentPane: some View {
        switch selectedTab {
        case .general:
            GeneralSettingsPane(appState: appState)
        case .suggestions:
            SuggestionsSettingsPane()
        case .apps:
            AppCompatibilityPane(appState: appState)
        case .privacy:
            PrivacySettingsPane()
        case .support:
            SupportSettingsPane(appState: appState, mode: $supportMode)
        case .about:
            AboutSettingsPane()
        }
    }
}

#Preview {
    SettingsView(appState: AppState())
}
