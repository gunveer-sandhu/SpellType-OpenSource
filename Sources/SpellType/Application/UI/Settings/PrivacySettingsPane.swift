import SwiftUI

@MainActor
struct PrivacySettingsPane: View {
    var body: some View {
        SettingsPane(title: SettingsTab.privacy.title, subtitle: SettingsTab.privacy.subtitle) {
            SettingsSection("On-device Processing") {
                SettingsInfoRow(
                    systemImage: "lock.shield.fill",
                    tint: .green,
                    title: "Your writing stays on this Mac",
                    subtitle: "SpellType generates suggestions on this Mac and keeps productivity statistics on this device."
                )
            }

            SettingsSection("macOS Permissions") {
                SettingsInfoRow(
                    systemImage: "hand.raised",
                    tint: .blue,
                    title: "Accessibility",
                    subtitle: "Reads the focused text field and inserts suggestions when you accept them."
                )
                SettingsCardDivider()
                SettingsInfoRow(
                    systemImage: "keyboard",
                    tint: .blue,
                    title: "Input Monitoring",
                    subtitle: "Follows typing and detects when you press Tab to accept a suggestion."
                )
            }
        }
    }
}
