#if DEBUG
import CryptoKit
import Foundation

@_spi(ModelEvaluation)
public struct ModelEvaluationFileReport: Codable, Sendable {
    public let path: String
    public let sourceSizeBytes: Int64
    public let sourceSHA256: String
    public let installedSizeBytes: Int64
    public let installedSHA256: String
    public let metadataWasRewritten: Bool
}

@_spi(ModelEvaluation)
public struct ModelEvaluationBundlePreparationReport: Codable, Sendable {
    public let schemaVersion: Int
    public let sourceDirectory: String
    public let destinationDirectory: String
    public let sourceBundleIdentity: String
    public let installedBundleIdentity: String
    public let configurationFacts: ModelEvaluationConfigurationFacts
    public let weightIndexFacts: ModelEvaluationWeightIndexFacts
    public let files: [ModelEvaluationFileReport]
    public let modelReleaseDescriptor: ModelReleaseDescriptor
}

@_spi(ModelEvaluation)
public struct ModelEvaluationQuantizationFacts: Codable, Sendable {
    public let bits: Int
    public let groupSize: Int
    public let mode: String
}

@_spi(ModelEvaluation)
public struct ModelEvaluationConfigurationFacts: Codable, Sendable {
    public let modelType: String
    public let architectures: [String]
    public let hiddenSize: Int
    public let intermediateSize: Int
    public let hiddenLayerCount: Int
    public let attentionHeadCount: Int
    public let keyValueHeadCount: Int
    public let vocabularySize: Int
    public let endOfSequenceTokenID: Int
    public let paddingTokenID: Int
    public let maximumPositionEmbeddingCount: Int
    public let quantization: ModelEvaluationQuantizationFacts?
}

@_spi(ModelEvaluation)
public struct ModelEvaluationWeightIndexFacts: Codable, Sendable {
    public let totalParameters: Int64
    public let totalTensorBytes: Int64
    public let weightFileNames: [String]
}

/// An isolated, post-redaction local model bundle authorized only for the
/// development quality-evaluation path. It never participates in the installed
/// model cache or signed artifact receipt path.
@_spi(ModelEvaluation)
public struct ModelEvaluationBundle: Sendable {
    static let cacheNamespaceID = "local-evaluation"

    static let requiredFileNames = [
        "config.json",
        "generation_config.json",
        "merges.txt",
        "model.safetensors",
        "model.safetensors.index.json",
        "special_tokens_map.json",
        "tokenizer.json",
        "tokenizer_config.json",
        "vocab.json",
    ]
    private static let rewrittenMetadataFileNames: Set<String> = [
        "config.json",
        "tokenizer_config.json",
    ]

    public let directory: URL
    let releaseDescriptor: ModelReleaseDescriptor
    public let configurationFacts: ModelEvaluationConfigurationFacts
    public let weightIndexFacts: ModelEvaluationWeightIndexFacts

    @_spi(ModelEvaluation)
    public static func prepare(
        sourceDirectory: URL,
        destinationDirectory: URL
    ) throws -> ModelEvaluationBundlePreparationReport {
        let source = sourceDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        let destination = destinationDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        try validateDirectory(source, label: "source")

        let sourcePath = source.path
        let destinationPath = destination.path
        guard sourcePath != destinationPath,
              !destinationPath.hasPrefix(sourcePath + "/") else {
            throw ModelEvaluationBundleError.invalidDestination(
                "destination must be outside the source model directory"
            )
        }
        guard !FileManager.default.fileExists(atPath: destinationPath) else {
            throw ModelEvaluationBundleError.invalidDestination(
                "destination already exists"
            )
        }

        let sourceFacts = try requiredFileNames.map { name in
            try fileFacts(
                at: source.appendingPathComponent(name, isDirectory: false),
                path: name
            )
        }
        let sourceBundleIdentity = bundleIdentity(for: sourceFacts)

        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: destination,
            withIntermediateDirectories: false
        )
        var completed = false
        defer {
            if !completed {
                try? FileManager.default.removeItem(at: destination)
            }
        }

        for name in requiredFileNames {
            try FileManager.default.copyItem(
                at: source.appendingPathComponent(name, isDirectory: false),
                to: destination.appendingPathComponent(name, isDirectory: false)
            )
        }
        let sourceFactsByPath = Dictionary(
            uniqueKeysWithValues: sourceFacts.map { ($0.path, $0) }
        )
        for name in rewrittenMetadataFileNames {
            guard let sourceFile = sourceFactsByPath[name] else {
                throw ModelEvaluationBundleError.invalidBundle(
                    "source report was missing \(name)"
                )
            }
            let copiedFile = try fileFacts(
                at: destination.appendingPathComponent(
                    name,
                    isDirectory: false
                ),
                path: name
            )
            guard copiedFile.sizeBytes == sourceFile.sizeBytes,
                  copiedFile.sha256 == sourceFile.sha256 else {
                throw ModelEvaluationBundleError.invalidBundle(
                    "\(name) changed while the evaluation bundle was being copied"
                )
            }
        }
        try ModelCacheMetadataRedactor.redactMetadata(in: destination)

        let bundle = try open(directory: destination)
        let installedFilesByPath = Dictionary(
            uniqueKeysWithValues: bundle.releaseDescriptor.files.map {
                ($0.path, $0)
            }
        )
        let files = try requiredFileNames.map { path in
            guard let sourceFile = sourceFactsByPath[path],
                  let installedFile = installedFilesByPath[path] else {
                throw ModelEvaluationBundleError.invalidBundle(
                    "prepared bundle report was missing \(path)"
                )
            }
            let bytesChanged =
                sourceFile.sizeBytes != installedFile.installedSizeBytes ||
                sourceFile.sha256 != installedFile.installedSHA256
            let isRewrittenMetadata =
                rewrittenMetadataFileNames.contains(path)
            guard !bytesChanged || isRewrittenMetadata else {
                throw ModelEvaluationBundleError.invalidBundle(
                    "\(path) changed while the evaluation bundle was being prepared"
                )
            }
            return ModelEvaluationFileReport(
                path: path,
                sourceSizeBytes: sourceFile.sizeBytes,
                sourceSHA256: sourceFile.sha256,
                installedSizeBytes: installedFile.installedSizeBytes,
                installedSHA256: installedFile.installedSHA256,
                metadataWasRewritten: bytesChanged
            )
        }
        completed = true
        return ModelEvaluationBundlePreparationReport(
            schemaVersion: 1,
            sourceDirectory: source.path,
            destinationDirectory: destination.path,
            sourceBundleIdentity: sourceBundleIdentity,
            installedBundleIdentity:
                bundle.releaseDescriptor.localEvaluationBundleIdentity,
            configurationFacts: bundle.configurationFacts,
            weightIndexFacts: bundle.weightIndexFacts,
            files: files,
            modelReleaseDescriptor: bundle.releaseDescriptor
        )
    }

    @_spi(ModelEvaluation)
    public static func open(directory: URL) throws -> ModelEvaluationBundle {
        let directory = directory.standardizedFileURL
            .resolvingSymlinksInPath()
        try validateDirectory(directory, label: "evaluation bundle")
        try validateExactFileSet(in: directory)
        let configurationFacts = try validateRedactedMetadata(
            in: directory
        )
        let weightIndexFacts = try validateWeightIndex(in: directory)
        guard ModelCacheConfiguration.hasRequiredModelFiles(in: directory) else {
            throw ModelEvaluationBundleError.invalidBundle(
                "required model configuration, tokenizer, or weights were missing"
            )
        }

        let facts = try requiredFileNames.map { name in
            try fileFacts(
                at: directory.appendingPathComponent(name, isDirectory: false),
                path: name
            )
        }
        let installedBundleIdentity = bundleIdentity(for: facts)
        let files = facts.map { facts in
            ModelReleaseFileDigest(
                path: facts.path,
                role: ModelReleaseDescriptor.role(for: facts.path),
                manifestSizeBytes: nil,
                manifestSHA256: nil,
                installedSizeBytes: facts.sizeBytes,
                installedSHA256: facts.sha256
            )
        }
        let descriptor = ModelReleaseDescriptor(
            cacheNamespaceID: cacheNamespaceID,
            runtimeSemantics: .olmo2OneBillionBase,
            artifactProvenance: .localEvaluation(
                bundleIdentity: installedBundleIdentity
            ),
            files: files
        )
        try descriptor.validate(
            cacheNamespaceID: cacheNamespaceID,
            runtimeSemantics: .olmo2OneBillionBase,
            requiredArtifactReleaseID: nil,
            expectedRuntimeIdentity: descriptor.identity,
            modelDirectory: directory,
            installedFileValidation: .descriptorOnly
        )
        return ModelEvaluationBundle(
            directory: directory,
            releaseDescriptor: descriptor,
            configurationFacts: configurationFacts,
            weightIndexFacts: weightIndexFacts
        )
    }

    private struct FileFacts {
        let path: String
        let sizeBytes: Int64
        let sha256: String
    }

    private static func validateDirectory(
        _ directory: URL,
        label: String
    ) throws {
        let values = try directory.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard values.isDirectory == true,
              values.isSymbolicLink != true else {
            throw ModelEvaluationBundleError.invalidBundle(
                "\(label) was not a normal local directory"
            )
        }
    }

    private static func validateExactFileSet(in directory: URL) throws {
        let children = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        )
        let actual = children.map(\.lastPathComponent).sorted()
        let expected = requiredFileNames.sorted()
        guard actual == expected else {
            throw ModelEvaluationBundleError.invalidBundle(
                "file set was \(actual), expected exactly \(expected)"
            )
        }
    }

    private static func validateRedactedMetadata(
        in directory: URL
    ) throws -> ModelEvaluationConfigurationFacts {
        let configuration = try jsonObject(
            at: directory.appendingPathComponent("config.json")
        )
        guard let modelType = configuration["model_type"] as? String,
              let architectures = configuration["architectures"]
                as? [String],
              modelType == ModelCacheMetadataRedactor.localModelType,
              architectures == [
                  ModelCacheMetadataRedactor.localArchitecture,
              ] else {
            throw ModelEvaluationBundleError.invalidBundle(
                "config.json did not contain SpellType's post-redaction local model aliases"
            )
        }
        let hiddenSize = try requiredInteger(
            in: configuration,
            key: "hidden_size",
            expected: 2_048
        )
        let intermediateSize = try requiredInteger(
            in: configuration,
            key: "intermediate_size",
            expected: 8_192
        )
        let hiddenLayerCount = try requiredInteger(
            in: configuration,
            key: "num_hidden_layers",
            expected: 16
        )
        let attentionHeadCount = try requiredInteger(
            in: configuration,
            key: "num_attention_heads",
            expected: 16
        )
        let keyValueHeadCount = try requiredInteger(
            in: configuration,
            key: "num_key_value_heads",
            expected: 16
        )
        let vocabularySize = try requiredInteger(
            in: configuration,
            key: "vocab_size",
            expected: 100_352
        )
        let endOfSequenceTokenID = try requiredInteger(
            in: configuration,
            key: "eos_token_id",
            expected: 100_257
        )
        let paddingTokenID = try requiredInteger(
            in: configuration,
            key: "pad_token_id",
            expected: 100_277
        )
        let maximumPositionEmbeddingCount = try requiredInteger(
            in: configuration,
            key: "max_position_embeddings",
            expected: 4_096
        )

        let tokenizerConfiguration = try jsonObject(
            at: directory.appendingPathComponent("tokenizer_config.json")
        )
        guard tokenizerConfiguration["tokenizer_class"] as? String ==
                ModelCacheMetadataRedactor.localTokenizerClass,
              tokenizerConfiguration["auto_map"] == nil else {
            throw ModelEvaluationBundleError.invalidBundle(
                "tokenizer_config.json did not contain SpellType's post-redaction tokenizer metadata"
            )
        }

        let quantizationFacts: ModelEvaluationQuantizationFacts?
        if let rawQuantization = configuration["quantization"] {
            guard let quantization = rawQuantization as? [String: Any],
                  let bits = quantization["bits"] as? Int,
                  bits > 0,
                  let groupSize = quantization["group_size"] as? Int,
                  groupSize > 0,
                  let mode = quantization["mode"] as? String,
                  !mode.isEmpty else {
                throw ModelEvaluationBundleError.invalidBundle(
                    "config.json contained incomplete quantization facts"
                )
            }
            quantizationFacts = ModelEvaluationQuantizationFacts(
                bits: bits,
                groupSize: groupSize,
                mode: mode
            )
        } else {
            quantizationFacts = nil
        }
        return ModelEvaluationConfigurationFacts(
            modelType: modelType,
            architectures: architectures,
            hiddenSize: hiddenSize,
            intermediateSize: intermediateSize,
            hiddenLayerCount: hiddenLayerCount,
            attentionHeadCount: attentionHeadCount,
            keyValueHeadCount: keyValueHeadCount,
            vocabularySize: vocabularySize,
            endOfSequenceTokenID: endOfSequenceTokenID,
            paddingTokenID: paddingTokenID,
            maximumPositionEmbeddingCount:
                maximumPositionEmbeddingCount,
            quantization: quantizationFacts
        )
    }

    private static func requiredInteger(
        in object: [String: Any],
        key: String,
        expected: Int
    ) throws -> Int {
        guard let actual = object[key] as? Int,
              actual == expected else {
            throw ModelEvaluationBundleError.invalidBundle(
                "config.json \(key) was \(String(describing: object[key])), expected \(expected)"
            )
        }
        return actual
    }

    private static func validateWeightIndex(
        in directory: URL
    ) throws -> ModelEvaluationWeightIndexFacts {
        let index = try jsonObject(
            at: directory.appendingPathComponent(
                "model.safetensors.index.json"
            )
        )
        guard let metadata = index["metadata"] as? [String: Any],
              let totalParameters = metadata["total_parameters"] as? Int64,
              totalParameters == 1_484_916_736,
              let totalTensorBytes = metadata["total_size"] as? Int64,
              totalTensorBytes > 0 else {
            throw ModelEvaluationBundleError.invalidBundle(
                "model.safetensors.index.json did not prove the OLMo 2 1B parameter count"
            )
        }
        guard let weightMap = index["weight_map"] as? [String: String],
              !weightMap.isEmpty else {
            throw ModelEvaluationBundleError.invalidBundle(
                "model.safetensors.index.json had no weight map"
            )
        }
        let weightFileNames = Set(weightMap.values).sorted()
        guard weightFileNames == ["model.safetensors"] else {
            throw ModelEvaluationBundleError.invalidBundle(
                "model.safetensors.index.json referenced unexpected weight files"
            )
        }
        return ModelEvaluationWeightIndexFacts(
            totalParameters: totalParameters,
            totalTensorBytes: totalTensorBytes,
            weightFileNames: weightFileNames
        )
    }

    private static func jsonObject(at url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        guard let object = try JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            throw ModelEvaluationBundleError.invalidBundle(
                "\(url.lastPathComponent) was not a JSON object"
            )
        }
        return object
    }

    private static func fileFacts(at url: URL, path: String) throws -> FileFacts {
        let values = try url.resourceValues(forKeys: [
            .fileSizeKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ])
        guard values.isRegularFile == true,
              values.isSymbolicLink != true,
              let size = values.fileSize,
              size > 0 else {
            throw ModelEvaluationBundleError.invalidBundle(
                "\(path) was not a non-empty regular file"
            )
        }
        return FileFacts(
            path: path,
            sizeBytes: Int64(size),
            sha256: try sha256Hex(of: url)
        )
    }

    private static func bundleIdentity(for files: [FileFacts]) -> String {
        var hasher = SHA256()
        let ordered = files.sorted { $0.path < $1.path }
        update(&hasher, integer: Int64(ordered.count))
        for file in ordered {
            update(&hasher, string: file.path)
            update(&hasher, integer: file.sizeBytes)
            update(&hasher, string: file.sha256)
        }
        return hasher.finalize().map {
            String(format: "%02x", $0)
        }.joined()
    }

    private static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: 4 * 1_024 * 1_024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map {
            String(format: "%02x", $0)
        }.joined()
    }

    private static func update(_ hasher: inout SHA256, string: String) {
        let data = Data(string.utf8)
        update(&hasher, integer: Int64(data.count))
        hasher.update(data: data)
    }

    private static func update(_ hasher: inout SHA256, integer: Int64) {
        var value = UInt64(bitPattern: integer).bigEndian
        withUnsafeBytes(of: &value) { bytes in
            hasher.update(data: Data(bytes))
        }
    }
}

private extension ModelReleaseDescriptor {
    var localEvaluationBundleIdentity: String {
        guard case .localEvaluation(let bundleIdentity) = artifactProvenance else {
            preconditionFailure("evaluation bundle had non-evaluation provenance")
        }
        return bundleIdentity
    }
}

private enum ModelEvaluationBundleError: LocalizedError {
    case invalidDestination(String)
    case invalidBundle(String)

    var errorDescription: String? {
        switch self {
        case .invalidDestination(let reason):
            return "Invalid model-evaluation destination: \(reason)."
        case .invalidBundle(let reason):
            return "Invalid model-evaluation bundle: \(reason)."
        }
    }
}
#endif
