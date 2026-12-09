import Foundation

/// Community model locations shared by the importer and inference runtime.
public enum ModelCacheConfiguration {

    static var cacheDirectory: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("SpellType Community", isDirectory: true)
            .appendingPathComponent("ModelStore", isDirectory: true)
    }

    /// Primary local model. `cacheNamespaceID` is the persistent on-disk cache
    /// schema namespace, distinct from the artifact release ID; it remains
    /// `mac-arm64-stable-001` across delivery release 004. The runtime identity
    /// pins the exact post-redaction bytes loaded by MLX, including the raw
    /// causal/non-instruction semantics.
    public static let primaryModel = ModelInfo(
        cacheNamespaceID: "mac-arm64-stable-001",
        name: "SpellType Local Model",
        sizeGB: 1.68,
        runtimeSemantics: .olmo2OneBillionBase,
        expectedRuntimeIdentity:
            "0e93fb1b7fd8b0c0fe443e50828ec3a54328eb4a554ee2f2feea9c036b240e4d"
    )

    /// Ensures the cache directory exists.
    static func ensureCacheDirectoryExists() throws {
        try FileManager.default.createDirectory(
            at: cacheDirectory,
            withIntermediateDirectories: true,
            attributes: nil
        )
    }

    static func modelDirectory(_ cacheNamespaceID: String) -> URL {
        cacheDirectory.appendingPathComponent(
            safeDirectoryName(for: cacheNamespaceID),
            isDirectory: true
        )
    }

    static func isModelCached(_ cacheNamespaceID: String) -> Bool {
        let directory = modelDirectory(cacheNamespaceID)
        return FileManager.default.fileExists(atPath: directory.path)
            && hasRequiredModelFiles(in: directory)
            && hasCurrentInstallReceipt(
                in: directory,
                cacheNamespaceID: cacheNamespaceID
            )
    }

    /// Checks whether a directory contains the files needed for local inference.
    static func hasRequiredModelFiles(in directory: URL) -> Bool {
        guard FileManager.default.fileExists(
            atPath: directory.appendingPathComponent("config.json").path
        ) else {
            return false
        }
        guard hasTokenizerFiles(in: directory) else {
            return false
        }
        return hasWeightsFile(in: directory)
    }

    private static func hasTokenizerFiles(in directory: URL) -> Bool {
        let candidates = [
            "tokenizer.json",
            "tokenizer.model",
            "vocab.json",
        ]
        return candidates.contains {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    /// Checks whether a directory contains complete model weights.
    /// Ignores incomplete weight files.
    private static func hasWeightsFile(in directory: URL) -> Bool {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return false
        }

        let indexFiles = files.filter(isWeightIndexFile)
        if !indexFiles.isEmpty {
            return indexFiles.contains { indexFile in
                hasCompleteShardedWeights(indexFile: indexFile, in: directory)
            }
        }

        if files.contains(where: isShardedWeightFile) {
            return false
        }

        return files.contains { filename in
            isSingleWeightFile(filename) && fileIsNonEmpty(directory.appendingPathComponent(filename))
        }
    }

    private static func hasCompleteShardedWeights(indexFile: String, in directory: URL) -> Bool {
        let indexURL = directory.appendingPathComponent(indexFile)
        guard let data = try? Data(contentsOf: indexURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let weightMap = json["weight_map"] as? [String: String],
              !weightMap.isEmpty else {
            return false
        }
        let shards = Set(weightMap.values)
        let missing = shards.first { shard in
            shard.contains(".incomplete") ||
                !isSafeRelativeModelPath(shard) ||
                !fileIsNonEmpty(directory.appendingPathComponent(shard))
        }
        return missing == nil
    }

    private static func isWeightIndexFile(_ filename: String) -> Bool {
        filename.hasSuffix(".safetensors.index.json") || filename.hasSuffix(".bin.index.json")
    }

    private static func isSingleWeightFile(_ filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension
        return ["safetensors", "bin"].contains(ext)
            && !filename.contains(".incomplete")
            && !isShardedWeightFile(filename)
    }

    private static func isShardedWeightFile(_ filename: String) -> Bool {
        let pattern = #".*-\d+-of-\d+\.(safetensors|bin)$"#
        return filename.range(of: pattern, options: .regularExpression) != nil
    }

    private static func isSafeRelativeModelPath(_ path: String) -> Bool {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasPrefix("~"),
              !path.contains("\\") else {
            return false
        }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy { component in
            !component.isEmpty && component != "." && component != ".."
        }
    }

    private static func fileIsNonEmpty(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    static func cachedModelPath(_ cacheNamespaceID: String) -> URL? {
        let directory = modelDirectory(cacheNamespaceID)
        guard FileManager.default.fileExists(atPath: directory.path),
              hasRequiredModelFiles(in: directory),
              hasCurrentInstallReceipt(
                  in: directory,
                  cacheNamespaceID: cacheNamespaceID
              ) else {
            return nil
        }
        return directory
    }

    private static func hasCurrentInstallReceipt(
        in directory: URL,
        cacheNamespaceID: String
    ) -> Bool {
        ModelArtifactInstallReceipt.isValid(
            in: directory,
            cacheNamespaceID: cacheNamespaceID,
            runtimeSemantics: primaryModel.runtimeSemantics,
            expectedRuntimeIdentity:
                primaryModel.expectedRuntimeIdentity,
            requiredArtifactReleaseID:
                ModelArtifactConfiguration.releaseID
        )
    }

    private static func safeDirectoryName(for cacheNamespaceID: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let sanitized = String(cacheNamespaceID.map {
            allowed.contains($0) ? $0 : "_"
        })
        return sanitized.isEmpty ? "primary" : sanitized
    }
}

/// Model metadata
public struct ModelInfo: Sendable {
    public let cacheNamespaceID: String
    public let name: String
    public let sizeGB: Double
    public let runtimeSemantics: ModelRuntimeSemantics
    public let expectedRuntimeIdentity: String

    init(
        cacheNamespaceID: String,
        name: String,
        sizeGB: Double,
        runtimeSemantics: ModelRuntimeSemantics,
        expectedRuntimeIdentity: String
    ) {
        self.cacheNamespaceID = cacheNamespaceID
        self.name = name
        self.sizeGB = sizeGB
        self.runtimeSemantics = runtimeSemantics
        self.expectedRuntimeIdentity = expectedRuntimeIdentity
    }
}
