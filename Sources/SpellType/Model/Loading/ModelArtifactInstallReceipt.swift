import Foundation

struct ModelArtifactInstallReceipt: Codable, Sendable {
    private static let schemaVersion = 3
    private static let fileName = ".spelltype-artifact-install"

    let schemaVersion: Int
    let releaseDescriptor: ModelReleaseDescriptor

    static func write(
        to modelDirectory: URL,
        releaseDescriptor: ModelReleaseDescriptor
    ) throws {
        let receipt = ModelArtifactInstallReceipt(
            schemaVersion: schemaVersion,
            releaseDescriptor: releaseDescriptor
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(receipt)
        try data.write(
            to: modelDirectory.appendingPathComponent(fileName),
            options: [.atomic]
        )
    }

    static func validatedReleaseDescriptor(
        in modelDirectory: URL,
        cacheNamespaceID: String,
        runtimeSemantics: ModelRuntimeSemantics,
        expectedRuntimeIdentity: String,
        requiredArtifactReleaseID: String?,
        installedFileValidation: ModelInstalledFileValidationMode
    ) throws -> ModelReleaseDescriptor {
        let url = modelDirectory.appendingPathComponent(fileName)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true,
              values?.isSymbolicLink == false,
              let size = values?.fileSize,
              size > 0,
              size <= 1_048_576,
              let data = try? Data(contentsOf: url),
              let receipt = try? JSONDecoder().decode(
                  ModelArtifactInstallReceipt.self,
                  from: data
              ) else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "installation receipt was missing, unreadable, or obsolete"
            )
        }
        guard receipt.schemaVersion == schemaVersion else {
            throw ModelReleaseValidationError.invalidDescriptor(
                "unsupported installation receipt schema \(receipt.schemaVersion)"
            )
        }
        try receipt.releaseDescriptor.validate(
            cacheNamespaceID: cacheNamespaceID,
            runtimeSemantics: runtimeSemantics,
            requiredArtifactReleaseID: requiredArtifactReleaseID,
            expectedRuntimeIdentity: expectedRuntimeIdentity,
            modelDirectory: modelDirectory,
            installedFileValidation: installedFileValidation
        )
        return receipt.releaseDescriptor
    }

    static func isValid(
        in modelDirectory: URL,
        cacheNamespaceID: String,
        runtimeSemantics: ModelRuntimeSemantics,
        expectedRuntimeIdentity: String,
        requiredArtifactReleaseID: String?
    ) -> Bool {
        do {
            _ = try validatedReleaseDescriptor(
                in: modelDirectory,
                cacheNamespaceID: cacheNamespaceID,
                runtimeSemantics: runtimeSemantics,
                expectedRuntimeIdentity: expectedRuntimeIdentity,
                requiredArtifactReleaseID: requiredArtifactReleaseID,
                installedFileValidation: .descriptorOnly
            )
            return true
        } catch {
            return false
        }
    }
}
