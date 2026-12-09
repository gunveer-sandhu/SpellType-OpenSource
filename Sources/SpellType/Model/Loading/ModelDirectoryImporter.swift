import Foundation

/// Stages only receipt-bound files and replaces the cache after checking the exact bytes.
struct ModelDirectoryImporter: Sendable {
    let model: ModelInfo
    let artifactReleaseID: String
    let destination: URL

    func install(
        from selectedDirectory: URL,
        willVerify: @MainActor @Sendable () -> Void
    ) async throws {
        let accessed = selectedDirectory.startAccessingSecurityScopedResource()
        defer {
            if accessed { selectedDirectory.stopAccessingSecurityScopedResource() }
        }
        try Task.checkCancellation()

        let values = try selectedDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard selectedDirectory.isFileURL,
              values.isDirectory == true,
              values.isSymbolicLink == false else {
            throw ModelInstallationError.invalidSource
        }
        let source = selectedDirectory.resolvingSymlinksInPath()
        // The receipt describes installed bytes. The expected identity comes
        // from the app and binds every path, size and hash listed in it.
        let descriptor = try ModelArtifactInstallReceipt.validatedReleaseDescriptor(
            in: source,
            cacheNamespaceID: model.cacheNamespaceID,
            runtimeSemantics: model.runtimeSemantics,
            expectedRuntimeIdentity: model.expectedRuntimeIdentity,
            requiredArtifactReleaseID: artifactReleaseID,
            installedFileValidation: .descriptorOnly
        )

        let fileManager = FileManager.default
        let cacheRoot = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let staging = cacheRoot.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(
            at: staging,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? fileManager.removeItem(at: staging) }

        for entry in descriptor.files {
            try Task.checkCancellation()
            let origin = source.appendingPathComponent(entry.path)
            // Do not follow a bound path through a symlink to another folder.
            guard origin.resolvingSymlinksInPath().path == origin.path else {
                throw ModelReleaseValidationError.invalidInstalledFile(
                    path: entry.path,
                    reason: "model file path traversed a symbolic link"
                )
            }

            let stagedFile = staging.appendingPathComponent(entry.path)
            try fileManager.createDirectory(
                at: stagedFile.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try fileManager.copyItem(at: origin, to: stagedFile)
        }

        await willVerify()
        try descriptor.validate(
            cacheNamespaceID: model.cacheNamespaceID,
            runtimeSemantics: model.runtimeSemantics,
            requiredArtifactReleaseID: artifactReleaseID,
            expectedRuntimeIdentity: model.expectedRuntimeIdentity,
            modelDirectory: staging,
            installedFileValidation: .fullFileSHA256
        )
        guard ModelCacheConfiguration.hasRequiredModelFiles(in: staging) else {
            throw ModelInstallationError.invalidSource
        }
        try ModelArtifactInstallReceipt.write(to: staging, releaseDescriptor: descriptor)
        try Task.checkCancellation()

        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: destination)
        }
    }
}
