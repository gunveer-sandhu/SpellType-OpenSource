import AppKit
import SwiftUI

@MainActor
struct MenuBarView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var settings = AppSettings.shared

    let requestAutocompletePaused: @MainActor (Bool) -> Void
    let dismissMenu: @MainActor () -> Void
    let openOnboarding: @MainActor () -> Void
    let openSettingsWindow: @MainActor (AppState.SettingsDestination) -> Void
    let openPermissionSettings: @MainActor (AppState.PermissionRequirement) -> Void
    let openModelRecovery: @MainActor () -> Void

    var body: some View {
        if settings.hasCompletedOnboarding {
            MenuBarRuntimeView(
                appState: appState,
                requestAutocompletePaused: requestAutocompletePaused,
                dismissMenu: dismissMenu,
                openSettingsWindow: openSettingsWindow,
                openPermissionSettings: openPermissionSettings,
                openModelRecovery: openModelRecovery
            )
        } else {
            MenuBarOnboardingView(
                appState: appState,
                dismissMenu: dismissMenu,
                openOnboarding: openOnboarding
            )
        }
    }
}

@MainActor
private struct MenuBarOnboardingView: View {
    @ObservedObject var appState: AppState

    let dismissMenu: @MainActor () -> Void
    let openOnboarding: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            statusHeader
                .padding(.horizontal, 16)
                .padding(.top, 15)
                .padding(.bottom, 13)

            Divider()
                .opacity(0.5)

            VStack(spacing: 12) {
                Button {
                    dismissMenu()
                    openOnboarding()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 16)

                        Text("Continue Onboarding")
                            .font(.system(size: 13, weight: .semibold))

                        Spacer()
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08))
                            )
                    }
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 5) {
                    Text("Onboarding in progress")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.92))

                    Text("Finish setup to start autocomplete.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(11)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.58))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.06))
                        )
                }
            }
            .padding(12)

            Divider()
                .opacity(0.5)

            VStack(spacing: 2) {
                MenuBarCommandRow(
                    title: "Quit SpellType",
                    subtitle: "Stop autocomplete completely",
                    systemImage: "power"
                ) {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(8)
        }
        .frame(width: 318)
        .background(.regularMaterial)
    }

    private var statusHeader: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text("SpellType")
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 10)

            Text("Setup")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.12), in: Capsule())
        }
    }
}

@MainActor
private struct MenuBarRuntimeView: View {
    @ObservedObject var appState: AppState
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var productivityStats = ProductivityStatsStore.shared

    let requestAutocompletePaused: @MainActor (Bool) -> Void
    let dismissMenu: @MainActor () -> Void
    let openSettingsWindow: @MainActor (AppState.SettingsDestination) -> Void
    let openPermissionSettings: @MainActor (AppState.PermissionRequirement) -> Void
    let openModelRecovery: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            statusHeader
                .padding(.horizontal, 16)
                .padding(.top, 15)
                .padding(.bottom, 13)

            Divider()
                .opacity(0.5)

            VStack(spacing: 12) {
                primaryControl
                productivityPanel
            }
            .padding(12)

            Divider()
                .opacity(0.5)

            VStack(spacing: 2) {
                MenuBarCommandRow(
                    title: "Settings",
                    subtitle: "Shortcuts, privacy, supported apps",
                    systemImage: "gearshape"
                ) {
                    openSettings(destination: .general)
                }
                .keyboardShortcut(",", modifiers: .command)

                MenuBarCommandRow(
                    title: "Quit SpellType",
                    subtitle: "Stop autocomplete completely",
                    systemImage: "power"
                ) {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(8)
        }
        .frame(width: 318)
        .background(.regularMaterial)
        .onAppear {
            productivityStats.refresh()
        }
    }

    private var autocompletePaused: Bool {
        settings.autocompletePaused
    }

    private var statusHeader: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(statusTitle)
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 10)

            Text(statusBadgeTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(statusColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(statusColor.opacity(0.12), in: Capsule())
        }
    }

    private var primaryControl: some View {
        Group {
            if let permissionRequirement = appState.permissionRequirement {
                Button {
                    openPermissionSettingsAction(permissionRequirement)
                } label: {
                    primaryControlContent(
                        systemImage: permissionRequirement.systemImageName,
                        title: permissionRequirement.actionTitle,
                        foregroundStyle: .primary
                    )
                }
                .buttonStyle(.plain)
            } else if let modelRecoveryRequirement = appState.modelRecoveryRequirement {
                Button {
                    openModelRecoveryAction()
                } label: {
                    primaryControlContent(
                        systemImage: modelRecoveryRequirement.systemImageName,
                        title: modelRecoveryRequirement.actionTitle,
                        foregroundStyle: .primary
                    )
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    setAutocompletePaused(!autocompletePaused)
                } label: {
                    primaryControlContent(
                        systemImage: autocompletePaused ? "play.fill" : "pause.fill",
                        title: autocompletePaused ? "Resume Autocomplete" : "Pause Autocomplete",
                        foregroundStyle: .primary
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func primaryControlContent(
        systemImage: String,
        title: String,
        foregroundStyle: Color
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 16)

            Text(title)
                .font(.system(size: 13, weight: .semibold))

            Spacer()
        }
        .foregroundStyle(foregroundStyle)
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.82))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08))
                )
        }
    }

    private var productivityPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.yellow)
                Text("Your productivity")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.92))
                Spacer()
            }

            VStack(spacing: 7) {
                MenuBarStatsRow(
                    title: "Accepted",
                    tint: .blue,
                    today: ProductivityStatsStore.formattedCount(
                        productivityStats.snapshot.acceptedToday
                    ),
                    week: ProductivityStatsStore.formattedCount(
                        productivityStats.snapshot.acceptedThisWeek
                    ),
                    allTime: ProductivityStatsStore.formattedCount(
                        productivityStats.snapshot.acceptedAllTime
                    )
                )

                MenuBarStatsRow(
                    title: "Saved",
                    tint: .green,
                    today: ProductivityStatsStore.formattedDuration(
                        seconds: productivityStats.snapshot.savedSecondsToday
                    ),
                    week: ProductivityStatsStore.formattedDuration(
                        seconds: productivityStats.snapshot.savedSecondsThisWeek
                    ),
                    allTime: ProductivityStatsStore.formattedDuration(
                        seconds: productivityStats.snapshot.savedSecondsAllTime
                    )
                )
            }
        }
        .padding(11)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.58))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.yellow.opacity(0.18))
                )
        }
    }

    private var statusTitle: String {
        if appState.permissionRequirement != nil {
            return appState.modeLabel
        }
        if appState.modelRecoveryRequirement != nil {
            return appState.modeLabel
        }
        return "SpellType"
    }

    private var statusBadgeTitle: String {
        if appState.permissionRequirement != nil {
            return "Setup"
        }
        if appState.modelRecoveryRequirement != nil {
            return "Model"
        }
        if autocompletePaused {
            return "Paused"
        }
        switch appState.status {
        case .ready:
            return "Active"
        case .paused:
            return "Paused"
        case .disabled:
            return "Disabled"
        }
    }

    private var statusColor: Color {
        if appState.permissionRequirement != nil {
            return .orange
        }
        if appState.modelRecoveryRequirement != nil {
            return .orange
        }
        if autocompletePaused {
            return .orange
        }
        switch appState.status {
        case .ready:
            return .green
        case .paused:
            return .orange
        case .disabled:
            return .red
        }
    }

    private func setAutocompletePaused(_ paused: Bool) {
        requestAutocompletePaused(paused)
    }

    private func openPermissionSettingsAction(
        _ permissionRequirement: AppState.PermissionRequirement
    ) {
        dismissMenu()
        openPermissionSettings(permissionRequirement)
    }

    private func openModelRecoveryAction() {
        dismissMenu()
        openModelRecovery()
    }

    private func openSettings(destination: AppState.SettingsDestination) {
        dismissMenu()
        openSettingsWindow(destination)
    }
}

private struct MenuBarStatsRow: View {
    let title: String
    let tint: Color
    let today: String
    let week: String
    let allTime: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .leading)

            MenuBarStatsValue(label: "Today", value: today, tint: tint)
            MenuBarStatsValue(label: "Week", value: week, tint: tint)
            MenuBarStatsValue(label: "All", value: allTime, tint: tint)
        }
    }
}

private struct MenuBarStatsValue: View {
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }
}

private struct MenuBarCommandRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 12.5, weight: .semibold))
                    .frame(width: 16)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)

                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
