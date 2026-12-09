import Foundation

/// Drives an explicit local import and exposes its phases to setup and recovery.
@MainActor
public final class ModelInstallationManager {
    public enum Phase: Equatable, Sendable {
        case copying
        case verifying
    }

    public enum State: Equatable, Sendable {
        case idle
        case installing(Phase)
        case completed
        case cancelled
        case failed
    }

    public typealias StateChangeHandler = @MainActor @Sendable (State) -> Void

    public private(set) var state: State = .idle {
        didSet { onStateChange?(state) }
    }
    public var onStateChange: StateChangeHandler?

    // Setup and recovery use separate observers but share one destination.
    private static var importInProgress = false

    public init() {}

    public func areModelsInstalled() -> Bool {
        ModelCacheConfiguration.isModelCached(
            ModelCacheConfiguration.primaryModel.cacheNamespaceID
        )
    }

    public func importModel(from directory: URL) async throws {
        guard !Self.importInProgress else {
            throw ModelInstallationError.alreadyInProgress
        }
        Self.importInProgress = true
        defer { Self.importInProgress = false }

        let model = ModelCacheConfiguration.primaryModel
        let importer = ModelDirectoryImporter(
            model: model,
            artifactReleaseID: ModelArtifactConfiguration.releaseID,
            destination: ModelCacheConfiguration.modelDirectory(model.cacheNamespaceID)
        )
        let showVerification: @MainActor @Sendable () -> Void = { [weak self] in
            self?.state = .installing(.verifying)
        }
        state = .installing(.copying)

        let operation = Task.detached(priority: .userInitiated) {
            try await importer.install(from: directory, willVerify: showVerification)
        }
        do {
            try await withTaskCancellationHandler {
                try await operation.value
            } onCancel: {
                operation.cancel()
            }
            state = .completed
        } catch is CancellationError {
            state = .cancelled
            throw ModelInstallationError.cancelled
        } catch {
            state = .failed
            throw error
        }
    }
}

public enum ModelInstallationError: LocalizedError {
    case alreadyInProgress
    case invalidSource
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .alreadyInProgress:
            return "Another model import is already in progress."
        case .invalidSource:
            return "Choose the folder containing the supported SpellType model."
        case .cancelled:
            return "Model import was cancelled."
        }
    }
}
