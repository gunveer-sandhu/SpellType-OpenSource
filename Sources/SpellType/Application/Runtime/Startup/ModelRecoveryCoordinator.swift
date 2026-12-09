import Foundation
import SpellTypeDiagnostics
import SpellTypeModel

@MainActor
protocol ModelRecoveryInstalling: AnyObject {
    var onStateChange: ModelInstallationManager.StateChangeHandler? { get set }

    func importModel(from directory: URL) async throws
    func areModelsInstalled() -> Bool
}

extension ModelInstallationManager: ModelRecoveryInstalling {}

@MainActor
public final class ModelRecoveryCoordinator: ObservableObject {
    enum Reason: Equatable {
        case missingModel
        case modelLoadFailed(modelName: String, failureDescription: String?)
    }

    enum Phase: Equatable {
        case awaitingFolder
        case installing(ModelInstallationManager.Phase)
        case completed
        case failed(String)
    }

    @Published private(set) var reason: Reason = .missingModel
    @Published private(set) var phase: Phase = .awaitingFolder

    private let installer: any ModelRecoveryInstalling
    private let appState: AppState
    private var activeTask: Task<Void, Never>?
    private var onRecovered: (@MainActor () -> Void)?

    init(
        appState: AppState,
        installer: any ModelRecoveryInstalling = ModelInstallationManager()
    ) {
        self.appState = appState
        self.installer = installer
        installer.onStateChange = { [weak self] state in
            if case .installing(let phase) = state {
                self?.phase = .installing(phase)
            }
        }
    }

    var primaryModelSizeMB: String {
        String(format: "%.0f", ModelCacheConfiguration.primaryModel.sizeGB * 1000)
    }

    func prepareForMissingModel(onRecovered: @escaping @MainActor () -> Void) {
        reason = .missingModel
        self.onRecovered = onRecovered
        guard activeTask == nil else { return }
        if installer.areModelsInstalled() {
            completeRecovery()
        } else {
            phase = .awaitingFolder
        }
    }

    func prepareForModelLoadFailure(
        modelName: String,
        failureDescription: String?,
        onRecovered: @escaping @MainActor () -> Void
    ) {
        reason = .modelLoadFailed(
            modelName: modelName,
            failureDescription: failureDescription
        )
        self.onRecovered = onRecovered
        guard activeTask == nil else { return }
        phase = .awaitingFolder
    }

    func importModel(from directory: URL) {
        guard activeTask == nil else { return }

        phase = .installing(.copying)
        appState.setModelRecoveryInProgress(reason: "Importing Model")
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.activeTask = nil }

            do {
                try await self.installer.importModel(from: directory)
                guard self.installer.areModelsInstalled() else {
                    throw ModelInstallationError.invalidSource
                }
                self.completeRecovery()
            } catch ModelInstallationError.cancelled {
                self.phase = .awaitingFolder
                self.appState.setModelRecoveryRequired(reason: "Model Setup Required")
            } catch {
                self.phase = .failed(error.localizedDescription)
                self.appState.setModelRecoveryRequired(reason: "Model Import Failed")
                DiagnosticLog.log("[ModelRecovery] Local model import failed")
            }
        }
    }

    private func completeRecovery() {
        phase = .completed
        DiagnosticLog.log("[ModelRecovery] Model files verified after recovery")
        let completion = onRecovered
        onRecovered = nil
        completion?()
    }
}
