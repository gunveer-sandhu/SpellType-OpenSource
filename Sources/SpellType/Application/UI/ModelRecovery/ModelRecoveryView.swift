import AppKit
import SwiftUI

@MainActor
struct ModelRecoveryView: View {
    @ObservedObject var coordinator: ModelRecoveryCoordinator

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: statusIcon)
                .font(.system(size: 52))
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)

            Text(title)
                .font(.title2.bold())

            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            switch coordinator.phase {
            case .awaitingFolder, .failed:
                Button(action: chooseFolder) {
                    Label("Choose Model Folder…", systemImage: "folder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            case .installing(let stage):
                ProgressView(stage == .copying ? "Copying model…" : "Verifying model…")
            case .completed:
                Text("Starting SpellType…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 420)
        .padding(34)
        .frame(minWidth: 500, minHeight: 360)
        .background(.regularMaterial)
    }

    private var title: String {
        switch coordinator.phase {
        case .awaitingFolder:
            switch coordinator.reason {
            case .missingModel: "Set Up Local Model"
            case .modelLoadFailed: "Replace Local Model"
            }
        case .installing: "Importing Local Model"
        case .completed: "Model Ready"
        case .failed: "Model Import Failed"
        }
    }

    private var detail: String {
        switch coordinator.phase {
        case .awaitingFolder:
            switch coordinator.reason {
            case .missingModel:
                "Choose a supported SpellType model folder (~\(coordinator.primaryModelSizeMB) MB)."
            case .modelLoadFailed(let modelName, let description):
                description ?? "\(modelName) could not load. Choose a verified model folder to replace it."
            }
        case .installing:
            "SpellType checks the model files before making them available for suggestions."
        case .completed:
            "The local model has been verified."
        case .failed(let message):
            message
        }
    }

    private var statusIcon: String {
        switch coordinator.phase {
        case .awaitingFolder, .installing: "folder.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var iconColor: Color {
        switch coordinator.phase {
        case .awaitingFolder, .installing: .accentColor
        case .completed: .green
        case .failed: .orange
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Import Model"
        if panel.runModal() == .OK, let directory = panel.url {
            coordinator.importModel(from: directory)
        }
    }
}
