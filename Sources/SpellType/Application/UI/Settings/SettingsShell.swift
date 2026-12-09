import SwiftUI

struct SettingsShell<Content: View>: View {
    @Binding var selectedTab: SettingsTab
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(
                selectedTab: $selectedTab
            )

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(width: 1)

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(SettingsColors.windowBackground)
    }
}

struct SettingsSidebar: View {
    @Binding var selectedTab: SettingsTab

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    SettingsSidebarRow(
                        tab: tab,
                        isSelected: selectedTab == tab
                    ) {
                        selectedTab = tab
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)

            Spacer(minLength: 0)
        }
        .frame(width: 204)
        .background(SettingsColors.sidebarBackground)
    }
}

private struct SettingsSidebarRow: View {
    let tab: SettingsTab
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(iconColor)
                    .frame(width: 18)

                Text(tab.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(textColor)
                    .lineLimit(1)

                Spacer(minLength: 8)

            }
            .frame(height: 32)
            .padding(.horizontal, 8)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .background(rowBackground)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityValue(isSelected ? "Selected" : "")
        .accessibilityHint("Shows \(tab.title) settings")
    }

    private var iconColor: Color {
        return isSelected ? .primary : .secondary
    }

    private var textColor: Color {
        return .primary
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(SettingsColors.sidebarSelection)
        }
    }
}
