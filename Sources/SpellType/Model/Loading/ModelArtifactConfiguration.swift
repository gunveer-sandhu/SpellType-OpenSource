import CryptoKit
import Foundation

enum ModelArtifactConfiguration {
    static let releaseID = "mac-arm64-stable-004"
}

public enum ModelReleaseFileRole: String, Codable, Equatable, Sendable {
    case configuration
    case tokenizer
    case weights
    case supporting
}

/// Delivery history kept separately from the exact bytes ModelRuntime loads.
///
/// The import receipt records the original manifest identity. Offline
/// verification uses the app's pinned runtime identity and exact file hashes.
public enum ModelArtifactProvenance: Codable, Equatable, Sendable {
    case signedManifest(
        artifactReleaseID: String,
        manifestIdentity: String
    )
    #if DEBUG
    /// Development-only provenance for an isolated local evaluation bundle.
    /// It proves the exact post-redaction bytes evaluated on this machine but
    /// makes no claim that those bytes came from a signed delivery manifest.
    case localEvaluation(bundleIdentity: String)
    #endif
}

/// Factual architecture and training-mode semantics for the model loaded by
/// ModelRuntime. Exact checkpoint bytes are identified by installed-file
/// digests and the combined runtime identity in `ModelReleaseDescriptor`.
public struct ModelRuntimeSemantics: Codable, Equatable, Sendable {
    public enum Family: String, Codable, Equatable, Sendable {
        case olmo2 = "OLMo2"
    }

    public enum ParameterClass: String, Codable, Equatable, Sendable {
        case oneBillion = "1B"
    }

    public enum Objective: String, Codable, Equatable, Sendable {
        case causalLanguageModel
    }

    public static let olmo2OneBillionBase = Self(
        family: .olmo2,
        parameterClass: .oneBillion,
        objective: .causalLanguageModel,
        instructionTuned: false
    )

    public let family: Family
    public let parameterClass: ParameterClass
    public let objective: Objective
    public let instructionTuned: Bool

    init(
        family: Family,
        parameterClass: ParameterClass,
        objective: Objective,
        instructionTuned: Bool
    ) {
        self.family = family
        self.parameterClass = parameterClass
        self.objective = objective
        self.instructionTuned = instructionTuned
    }
}

/// Controls whether receipt validation also verifies the installed bytes.
enum ModelInstalledFileValidationMode: Sendable {
    case descriptorOnly
    case fullFileSHA256

    var validatesInstalledFiles: Bool {
        self != .descriptorOnly
    }

    var requiresSHA256: Bool {
        switch self {
        case .descriptorOnly:
            return false
        case .fullFileSHA256:
            return true
        }
    }
}

/// Immutable identity for one installed local-model file.
///
/// `manifestSHA256` is authorized by the signed artifact manifest when
/// `ModelArtifactProvenance` is `.signedManifest`. Both manifest fields are nil
/// only for isolated development evaluation bundles.
/// `installedSHA256` identifies the bytes ModelRuntime actually loads. The two
/// differ only for metadata that SpellType deterministically rewrites to local
/// model/tokenizer aliases after verifying the signed source bytes.
public struct ModelReleaseFileDigest: Codable, Equatable, Sendable {
    public let path: String
    public let role: ModelReleaseFileRole
    public let manifestSizeBytes: Int64?
    public let manifestSHA256: String?
    public let installedSizeBytes: Int64
    public let installedSHA256: String

    init(
        path: String,
        role: ModelReleaseFileRole,
        manifestSizeBytes: Int64?,
        manifestSHA256: String?,
        installedSizeBytes: Int64,
        installedSHA256: String
    ) {
        self.path = path
        self.role = role
        self.manifestSizeBytes = manifestSizeBytes
        self.manifestSHA256 = manifestSHA256
        self.installedSizeBytes = installedSizeBytes
        self.installedSHA256 = installedSHA256
    }
}

/// Complete provenance for the raw causal model loaded by ModelRuntime.
///
/// `identity` is the immutable runtime-bundle identity. It binds only the cache
/// namespace, factual runtime semantics, and exact installed bytes, so an
/// artifact transport or manifest revision cannot silently change the model
/// seen by inference or invalidate an unchanged installation. Delivery history
/// remains a separate, explicitly typed provenance value.
public struct ModelReleaseDescriptor: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 3

    public let schemaVersion: Int
    public let cacheNamespaceID: String
    public let runtimeSemantics: ModelRuntimeSemantics
    public let artifactProvenance: ModelArtifactProvenance
    public let files: [ModelReleaseFileDigest]
    public let identity: String

    public var configurationFiles: [ModelReleaseFileDigest] {
        files.filter { $0.role == .configuration }
    }

    public var tokenizerFiles: [ModelReleaseFileDigest] {
        files.filter { $0.role == .tokenizer }
    }

    public var weightFiles: [ModelReleaseFileDigest] {
        files.filter { $0.role == .weights }
    }

    init(
        cacheNamespaceID: String,
        runtimeSemantics: ModelRuntimeSemantics,
        artifactProvenance: ModelArtifactProvenance,
        files: [ModelReleaseFileDigest]
    ) {
        let orderedFiles = files.sorted { $0.path < $1.path }
        self.schemaVersion = Self.currentSchemaVersion
        self.cacheNamespaceID = cacheNamespaceID
        self.runtimeSemantics = runtimeSemantics
        self.artifactProvenance = artifactProvenance
        self.files = orderedFiles
        self.identity = Self.makeIdentity(
            cacheNamespaceID: cacheNamespaceID,
            runtimeSemantics: runtimeSemantics,
            files: orderedFiles
        )
    }

    func validate(
        cacheNamespaceID requiredCacheNamespaceID: String,
        runtimeSemantics requiredRuntimeSemantics: ModelRuntimeSemantics,
        requiredArtifactReleaseID: String?,
        expectedRuntimeIdentity: String?,
        modelDirectory: URL?,
        installedFileValidation: ModelInstalledFileValidationMode
    ) throws {
        guard schemaVersion == Self.currentSchemaVersion else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "unsupported descriptor schema \(schemaVersion)"
            )
        }
        guard Self.isSafeIdentifier(cacheNamespaceID) else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "cache namespace identifier was unsafe"
            )
        }
        guard cacheNamespaceID == requiredCacheNamespaceID else {
            throw ModelReleaseValidationError.cacheNamespaceMismatch(
                expected: requiredCacheNamespaceID,
                actual: cacheNamespaceID
            )
        }
        if let requiredArtifactReleaseID {
            guard Self.isSafeIdentifier(requiredArtifactReleaseID) else {
                throw ModelReleaseValidationError.invalidDescriptor(
                    "required artifact release identifier was unsafe"
                )
            }
            guard case .signedManifest(let artifactReleaseID, _) =
                    artifactProvenance,
                  artifactReleaseID == requiredArtifactReleaseID else {
                throw ModelReleaseValidationError.artifactReleaseMismatch(
                    expected: requiredArtifactReleaseID,
                    actual: artifactReleaseIDDescription
                )
            }
        }
        guard runtimeSemantics == requiredRuntimeSemantics else {
            throw ModelReleaseValidationError.runtimeSemanticsMismatch(
                expected: requiredRuntimeSemantics,
                actual: runtimeSemantics
            )
        }
        try validateArtifactProvenance()
        guard !files.isEmpty else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "release descriptor contained no model files"
            )
        }

        var seenPaths = Set<String>()
        for file in files {
            let manifestMetadataIsValid: Bool
            switch (file.manifestSizeBytes, file.manifestSHA256) {
            case (.none, .none):
                switch artifactProvenance {
                #if DEBUG
                case .localEvaluation:
                    manifestMetadataIsValid = true
                #endif
                case .signedManifest:
                    manifestMetadataIsValid = false
                }
            case (.some(let size), .some(let sha256)):
                if case .signedManifest = artifactProvenance {
                    manifestMetadataIsValid =
                        size > 0 && Self.isSHA256(sha256)
                } else {
                    manifestMetadataIsValid = false
                }
            default:
                manifestMetadataIsValid = false
            }
            guard seenPaths.insert(file.path).inserted,
                  file.installedSizeBytes > 0,
                  manifestMetadataIsValid,
                  Self.isSHA256(file.installedSHA256) else {
                throw ModelReleaseValidationError.invalidDescriptor(
                    "release descriptor contained invalid metadata for \(file.path)"
                )
            }
            _ = try Self.fileURL(
                forRelativePath: file.path,
                under: URL(fileURLWithPath: "/")
            )
        }
        guard files.contains(where: {
                  $0.path == "config.json" &&
                      $0.role == .configuration
              }),
              files.contains(where: { $0.role == .tokenizer }),
              files.contains(where: { $0.role == .weights }) else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "release descriptor did not bind configuration, tokenizer, and weights"
            )
        }

        let expectedIdentity = Self.makeIdentity(
            cacheNamespaceID: cacheNamespaceID,
            runtimeSemantics: runtimeSemantics,
            files: files.sorted { $0.path < $1.path }
        )
        guard identity == expectedIdentity else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "release identity did not match its immutable descriptor"
            )
        }
        if let expectedRuntimeIdentity {
            guard Self.isSHA256(expectedRuntimeIdentity),
                  identity == expectedRuntimeIdentity else {
                throw ModelReleaseValidationError.runtimeIdentityMismatch(
                    expected: expectedRuntimeIdentity,
                    actual: identity
                )
            }
        }

        if let modelDirectory {
            try Self.validateBoundRuntimeEntries(
                in: modelDirectory,
                files: files
            )
            try Self.validateNoUnboundWeightPayloads(
                in: modelDirectory,
                files: files
            )
        }
        guard installedFileValidation.validatesInstalledFiles else { return }
        guard let modelDirectory else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "installed-file verification required a model directory"
            )
        }
        for file in files {
            try Task.checkCancellation()
            let url = try Self.fileURL(
                forRelativePath: file.path,
                under: modelDirectory
            )
            let attributes = try? FileManager.default.attributesOfItem(
                atPath: url.path
            )
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
            guard size == file.installedSizeBytes else {
                throw ModelReleaseValidationError.invalidInstalledFile(
                    path: file.path,
                    reason: "installed byte count did not match the release descriptor"
                )
            }
            guard installedFileValidation.requiresSHA256 else {
                continue
            }
            guard try Self.sha256Hex(of: url) == file.installedSHA256 else {
                throw ModelReleaseValidationError.invalidInstalledFile(
                    path: file.path,
                    reason: "installed SHA-256 did not match the release descriptor"
                )
            }
        }
    }

    private var artifactReleaseIDDescription: String {
        switch artifactProvenance {
        case .signedManifest(let artifactReleaseID, _):
            return artifactReleaseID
        #if DEBUG
        case .localEvaluation:
            return "local-evaluation"
        #endif
        }
    }

    private func validateArtifactProvenance() throws {
        switch artifactProvenance {
        case .signedManifest(
            let artifactReleaseID,
            let manifestIdentity
        ):
            guard Self.isSafeIdentifier(artifactReleaseID),
                  Self.isSHA256(manifestIdentity) else {
                throw ModelReleaseValidationError.invalidDescriptor(
                    "signed-manifest provenance was invalid"
                )
            }
        #if DEBUG
        case .localEvaluation(let bundleIdentity):
            guard Self.isSHA256(bundleIdentity) else {
                throw ModelReleaseValidationError.invalidDescriptor(
                    "local-evaluation provenance did not identify exact bundle bytes"
                )
            }
        #endif
        }
    }

    /// Every path bound by the runtime identity must remain a normal local
    /// file. This cheap check runs even when the full SHA pass is concurrent
    /// with MLX loading, preventing configuration or tokenizer symlinks from
    /// entering model construction.
    private static func validateBoundRuntimeEntries(
        in modelDirectory: URL,
        files: [ModelReleaseFileDigest]
    ) throws {
        for file in files {
            let url = try fileURL(
                forRelativePath: file.path,
                under: modelDirectory
            )
            let values = try url.resourceValues(forKeys: [
                .fileSizeKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let size = values.fileSize,
                  Int64(size) == file.installedSizeBytes else {
                throw ModelReleaseValidationError.invalidInstalledFile(
                    path: file.path,
                    reason: "runtime entry was not the bound regular local file"
                )
            }
        }
    }

    /// MLX recursively loads every `.safetensors` payload under the model
    /// directory. Reject any payload outside the pinned descriptor before
    /// model construction can treat it as part of the runtime bundle.
    private static func validateNoUnboundWeightPayloads(
        in modelDirectory: URL,
        files: [ModelReleaseFileDigest]
    ) throws {
        let boundWeightPaths = Set(
            files.lazy
                .filter { $0.role == .weights }
                .map(\.path)
        )
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: modelDirectory,
            includingPropertiesForKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ],
            options: [],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "installed model directory could not be enumerated"
            )
        }

        let rootPath = modelDirectory.standardizedFileURL.path
        let relativePathStart = rootPath.count + 1
        var seenBoundWeightPaths = Set<String>()
        for case let url as URL in enumerator
        where ["safetensors", "bin"].contains(url.pathExtension) {
            let standardizedPath = url.standardizedFileURL.path
            guard standardizedPath.count > relativePathStart,
                  standardizedPath.hasPrefix(rootPath + "/") else {
                throw ModelReleaseValidationError.invalidInstalledFile(
                    path: url.lastPathComponent,
                    reason: "weight payload escaped the model directory"
                )
            }
            let relativePath = String(
                standardizedPath.dropFirst(relativePathStart)
            )
            guard boundWeightPaths.contains(relativePath) else {
                throw ModelReleaseValidationError.invalidInstalledFile(
                    path: relativePath,
                    reason: "weight payload was not bound by the runtime identity"
                )
            }
            let values = try url.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                throw ModelReleaseValidationError.invalidInstalledFile(
                    path: relativePath,
                    reason: "weight payload was not a regular local file"
                )
            }
            seenBoundWeightPaths.insert(relativePath)
        }
        if let enumerationError {
            throw ModelReleaseValidationError.invalidDescriptor(
                "installed model directory enumeration failed: " +
                    enumerationError.localizedDescription
            )
        }
        guard seenBoundWeightPaths == boundWeightPaths else {
            let missingPath =
                boundWeightPaths.subtracting(seenBoundWeightPaths).sorted()
                    .first ?? "unknown"
            throw ModelReleaseValidationError.invalidInstalledFile(
                path: missingPath,
                reason: "runtime-bound weight payload was missing"
            )
        }
    }

    static func role(for path: String) -> ModelReleaseFileRole {
        let name = URL(fileURLWithPath: path)
            .lastPathComponent
            .lowercased()
        if name == "config.json" {
            return .configuration
        }
        if name.hasSuffix(".safetensors") ||
            name.hasSuffix(".bin") {
            return .weights
        }
        if name.hasPrefix("tokenizer") ||
            name == "vocab.json" ||
            name == "merges.txt" ||
            name == "special_tokens_map.json" ||
            name == "added_tokens.json" {
            return .tokenizer
        }
        return .supporting
    }

    private static func makeIdentity(
        cacheNamespaceID: String,
        runtimeSemantics: ModelRuntimeSemantics,
        files: [ModelReleaseFileDigest]
    ) -> String {
        var hasher = SHA256()
        update(&hasher, string: cacheNamespaceID)
        update(&hasher, string: runtimeSemantics.family.rawValue)
        update(&hasher, string: runtimeSemantics.parameterClass.rawValue)
        update(&hasher, string: runtimeSemantics.objective.rawValue)
        update(
            &hasher,
            integer: runtimeSemantics.instructionTuned ? 1 : 0
        )
        update(&hasher, integer: Int64(files.count))
        for file in files {
            update(&hasher, string: file.path)
            update(&hasher, string: file.role.rawValue)
            update(&hasher, integer: file.installedSizeBytes)
            update(&hasher, string: file.installedSHA256)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func update(
        _ hasher: inout SHA256,
        string: String
    ) {
        let data = Data(string.utf8)
        update(&hasher, integer: Int64(data.count))
        hasher.update(data: data)
    }

    private static func update(
        _ hasher: inout SHA256,
        integer: Int64
    ) {
        var value = UInt64(bitPattern: integer).bigEndian
        withUnsafeBytes(of: &value) { bytes in
            hasher.update(data: Data(bytes))
        }
    }

    private static func isSafeIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128 else { return false }
        let allowed = CharacterSet(
            charactersIn:
                "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"
        )
        return value.unicodeScalars.allSatisfy(allowed.contains)
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 &&
            value.utf8.allSatisfy {
                ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
            }
    }

    private static func fileURL(
        forRelativePath path: String,
        under root: URL
    ) throws -> URL {
        guard !path.isEmpty,
              !path.hasPrefix("/"),
              !path.hasPrefix("~"),
              !path.contains("\\") else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "unsafe model file path \(path)"
            )
        }
        let components = path.split(
            separator: "/",
            omittingEmptySubsequences: false
        )
        guard !components.isEmpty,
              components.allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".."
              }) else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "unsafe model file path \(path)"
            )
        }
        return components.reduce(root) { partial, component in
            partial.appendingPathComponent(String(component))
        }
    }

    private static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

enum ModelReleaseValidationError: LocalizedError {
    case invalidDescriptor(String)
    case cacheNamespaceMismatch(expected: String, actual: String)
    case artifactReleaseMismatch(expected: String, actual: String)
    case runtimeSemanticsMismatch(
        expected: ModelRuntimeSemantics,
        actual: ModelRuntimeSemantics
    )
    case runtimeIdentityMismatch(expected: String, actual: String)
    case invalidInstalledFile(path: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .invalidDescriptor(let reason):
            return "Invalid model release descriptor: \(reason)"
        case .cacheNamespaceMismatch(let expected, let actual):
            return "Installed model cache namespace did not match the configured model " +
                "(expected \(expected), found \(actual))."
        case .artifactReleaseMismatch(let expected, let actual):
            return "Model artifact release did not match the requested delivery " +
                "(expected \(expected), found \(actual))."
        case .runtimeSemanticsMismatch(let expected, let actual):
            return "Installed model runtime semantics did not match the configured model " +
                "(expected \(Self.describe(expected)), found \(Self.describe(actual)))."
        case .runtimeIdentityMismatch(let expected, let actual):
            return "Installed model bytes did not match the configured runtime bundle " +
                "(expected \(expected), found \(actual))."
        case .invalidInstalledFile(let path, let reason):
            return "Invalid installed model file \(path): \(reason)"
        }
    }

    private static func describe(_ semantics: ModelRuntimeSemantics) -> String {
        "\(semantics.family.rawValue) \(semantics.parameterClass.rawValue) " +
            "\(semantics.objective.rawValue) instructionTuned=\(semantics.instructionTuned)"
    }
}

extension Data {
    init?(base64URLEncoded value: String) {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        self.init(base64Encoded: base64)
    }
}
