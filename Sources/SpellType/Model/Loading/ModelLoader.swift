import Foundation
import MLXLLM
import MLXLMCommon

enum ModelLoadSource: Sendable {
    case installedPrimary(ModelInfo)

    #if DEBUG
    case localEvaluation(ModelEvaluationBundle)
    #endif
}

enum ModelLoader {

    enum LoadResult {
        case success(
            ModelContext,
            ModelReleaseDescriptor,
            ModelRuntimeLimits
        )
        case failure(LoadError)
    }

    enum LoadError: Error, LocalizedError {
        case notCached
        case invalidCachedRelease(underlying: Error)
        case loadFailed(underlying: Error)
        case cacheDirectoryCreationFailed(underlying: Error)

        var errorDescription: String? {
            switch self {
            case .notCached:
                return "The local model is missing. Choose its folder in model setup."
            case .invalidCachedRelease(let underlying):
                return "Local model release validation failed: \(underlying.localizedDescription)"
            case .loadFailed(let underlying):
                return "Failed to load local model files: \(underlying.localizedDescription)"
            case .cacheDirectoryCreationFailed(let underlying):
                return "Failed to create cache directory: \(underlying.localizedDescription)"
            }
        }
    }

    static func load(source: ModelLoadSource) async -> LoadResult {
        let resolved: ResolvedLoadSource
        do {
            resolved = try resolve(source)
        } catch let error as LoadError {
            return .failure(error)
        } catch {
            return .failure(.invalidCachedRelease(underlying: error))
        }

        do {
            configureLocalTokenizerAliases()
            let modelContext = try await localModelFactory.load(
                configuration: ModelConfiguration(directory: resolved.directory)
            )
            do {
                let validatedReleaseDescriptor =
                    try await resolved.byteValidation.value
                let postLoadValidatedReleaseDescriptor =
                    try await resolved.postLoadValidation(
                        validatedReleaseDescriptor
                    )
                let runtimeLimits = try ModelRuntimeLimits.load(
                    from: resolved.directory,
                    modelContext: modelContext,
                    vocabularyIdentifier:
                        postLoadValidatedReleaseDescriptor.identity
                )
                return .success(
                    modelContext,
                    postLoadValidatedReleaseDescriptor,
                    runtimeLimits
                )
            } catch {
                return .failure(.invalidCachedRelease(underlying: error))
            }
        } catch {
            resolved.byteValidation.cancel()
            do {
                _ = try await resolved.byteValidation.value
            } catch is CancellationError {
                // The load error remains authoritative when validation
                // stopped only because this path cancelled it.
            } catch {
                return .failure(.invalidCachedRelease(underlying: error))
            }
            return .failure(.loadFailed(underlying: error))
        }
    }

    private struct ResolvedLoadSource {
        let directory: URL
        let byteValidation: Task<ModelReleaseDescriptor, Error>
        let postLoadValidation: @Sendable (
            ModelReleaseDescriptor
        ) async throws -> ModelReleaseDescriptor
    }

    private static func resolve(
        _ source: ModelLoadSource
    ) throws -> ResolvedLoadSource {
        switch source {
        case .installedPrimary(let modelInfo):
            do {
                try ModelCacheConfiguration.ensureCacheDirectoryExists()
            } catch {
                throw LoadError.cacheDirectoryCreationFailed(underlying: error)
            }

            guard let directory = ModelCacheConfiguration.cachedModelPath(
                modelInfo.cacheNamespaceID
            ) else {
                throw LoadError.notCached
            }

            do {
                _ = try ModelArtifactInstallReceipt
                    .validatedReleaseDescriptor(
                        in: directory,
                        cacheNamespaceID: modelInfo.cacheNamespaceID,
                        runtimeSemantics: modelInfo.runtimeSemantics,
                        expectedRuntimeIdentity:
                            modelInfo.expectedRuntimeIdentity,
                        requiredArtifactReleaseID:
                            ModelArtifactConfiguration.releaseID,
                        installedFileValidation: .descriptorOnly
                    )
            } catch {
                throw LoadError.invalidCachedRelease(underlying: error)
            }

            // Validate the installed bytes independently while MLX constructs
            // the runtime. Both this pass and the cheap preflight above require
            // the current artifact release and the pinned runtime identity.
            let byteValidation = Task.detached(priority: .utility) {
                try ModelArtifactInstallReceipt.validatedReleaseDescriptor(
                    in: directory,
                    cacheNamespaceID: modelInfo.cacheNamespaceID,
                    runtimeSemantics: modelInfo.runtimeSemantics,
                    expectedRuntimeIdentity:
                        modelInfo.expectedRuntimeIdentity,
                    requiredArtifactReleaseID:
                        ModelArtifactConfiguration.releaseID,
                    installedFileValidation: .fullFileSHA256
                )
            }
            return ResolvedLoadSource(
                directory: directory,
                byteValidation: byteValidation,
                postLoadValidation: { descriptor in descriptor }
            )

        #if DEBUG
        case .localEvaluation(let bundle):
            let descriptor = bundle.releaseDescriptor
            do {
                try descriptor.validate(
                    cacheNamespaceID: descriptor.cacheNamespaceID,
                    runtimeSemantics: descriptor.runtimeSemantics,
                    requiredArtifactReleaseID: nil,
                    expectedRuntimeIdentity: descriptor.identity,
                    modelDirectory: bundle.directory,
                    installedFileValidation: .descriptorOnly
                )
            } catch {
                throw LoadError.invalidCachedRelease(underlying: error)
            }

            // Evaluation has no delivery receipt to validate. Its descriptor
            // instead binds every exact post-redaction byte prepared in an
            // isolated directory, and this second pass detects mutation while
            // MLX constructs the otherwise-identical runtime.
            let byteValidation = Task.detached(priority: .utility) {
                try descriptor.validate(
                    cacheNamespaceID: descriptor.cacheNamespaceID,
                    runtimeSemantics: descriptor.runtimeSemantics,
                    requiredArtifactReleaseID: nil,
                    expectedRuntimeIdentity: descriptor.identity,
                    modelDirectory: bundle.directory,
                    installedFileValidation: .fullFileSHA256
                )
                return descriptor
            }
            return ResolvedLoadSource(
                directory: bundle.directory,
                byteValidation: byteValidation,
                postLoadValidation: { validatedDescriptor in
                    try await Task.detached(priority: .utility) {
                        try validatedDescriptor.validate(
                            cacheNamespaceID:
                                validatedDescriptor.cacheNamespaceID,
                            runtimeSemantics:
                                validatedDescriptor.runtimeSemantics,
                            requiredArtifactReleaseID: nil,
                            expectedRuntimeIdentity:
                                validatedDescriptor.identity,
                            modelDirectory: bundle.directory,
                            installedFileValidation: .fullFileSHA256
                        )
                        return validatedDescriptor
                    }.value
                }
            )
        #endif
        }
    }

    private static func configureLocalTokenizerAliases() {
        replacementTokenizers[ModelCacheMetadataRedactor.localTokenizerClass] = "PreTrainedTokenizer"
    }

    private static let localModelFactory = LLMModelFactory(
        typeRegistry: ModelTypeRegistry(creators: [
            ModelCacheMetadataRedactor.localModelType: { data in
                let configuration = try JSONDecoder.json5().decode(Olmo2Configuration.self, from: data)
                return Olmo2Model(configuration)
            }
        ]),
        modelRegistry: AbstractModelRegistry()
    )
}
