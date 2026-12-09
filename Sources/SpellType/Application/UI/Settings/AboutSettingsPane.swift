import AppKit
import SwiftUI

@MainActor
struct AboutSettingsPane: View {
    var body: some View {
        SettingsPane(title: SettingsTab.about.title, subtitle: SettingsTab.about.subtitle) {
            SettingsSection("SpellType") {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 72, height: 72)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Text("SpellType")
                        .font(.system(size: 28, weight: .bold))

                    Text("Local autocomplete for macOS. The model runs on your Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(18)
            }

            SettingsSection("Version") {
                SettingsInfoRow(
                    systemImage: "number",
                    title: "Installed version",
                    trailing: AnyView(
                        Text(versionString)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                    )
                )
            }
        }
    }

    private var versionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }
}
