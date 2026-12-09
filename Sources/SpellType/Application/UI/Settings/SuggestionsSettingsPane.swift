import SwiftUI

@MainActor
struct SuggestionsSettingsPane: View {
    private struct KeyCap {
        let label: String
        let minWidth: CGFloat
        static let tab = KeyCap(label: "Tab", minWidth: 44)
        static let esc = KeyCap(label: "Esc", minWidth: 36)
    }

    var body: some View {
        SettingsPane(title: SettingsTab.suggestions.title, subtitle: SettingsTab.suggestions.subtitle) {
            SettingsSection("While a Suggestion Is Visible") {
                shortcutRow(keyCap: .tab, description: "Accept next word")
                SettingsCardDivider()
                shortcutRow(keyCap: .esc, description: "Dismiss suggestion")
            }

            SettingsSection("How Suggestions Work") {
                SettingsInfoRow(
                    systemImage: "text.cursor",
                    tint: .blue,
                    title: "Appears automatically",
                    subtitle: "Calibrated to your typing speed and habits."
                )
                SettingsCardDivider()
                SettingsInfoRow(
                    systemImage: "arrow.left",
                    tint: .secondary,
                    title: "Dismissed on navigation",
                    subtitle: "Arrow keys, Home, End, or clicking elsewhere."
                )
                SettingsCardDivider()
                SettingsInfoRow(
                    systemImage: "app.badge.checkmark",
                    tint: .green,
                    title: "Limited to supported apps",
                    subtitle: "Configure supported integrations in Apps."
                )
                SettingsCardDivider()
                SettingsInfoRow(
                    systemImage: "speedometer",
                    tint: .purple,
                    title: "Adaptive timing",
                    subtitle: "Uses typing cadence to pick better suggestion openings."
                )
            }
        }
    }

    private func shortcutRow(keyCap: KeyCap, description: String) -> some View {
        HStack(spacing: 12) {
            keyCapBadge(keyCap)
            Text(description)
                .font(.system(size: 13.5, weight: .medium))
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func keyCapBadge(_ keyCap: KeyCap) -> some View {
        Text(keyCap.label)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minWidth: keyCap.minWidth)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(SettingsColors.elevatedCardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(SettingsColors.subtleStroke, lineWidth: 1)
            )
    }
}
