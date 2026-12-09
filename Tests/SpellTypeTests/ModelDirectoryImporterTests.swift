import CryptoKit
import XCTest

@testable import SpellTypeModel

@MainActor
final class ModelDirectoryImporterTests: XCTestCase {
    func testImportCopiesOnlyBoundFilesAndReplacesAnInstalledModel() async throws {
        let fixture = try makeFixture()
        try Data("extra metadata".utf8).write(
            to: fixture.source.appendingPathComponent("notes.txt")
        )

        try await fixture.importer.install(from: fixture.source, willVerify: {})
        let destination = fixture.importer.destination
        let receipt = try installedDescriptor(for: fixture)
        XCTAssertEqual(receipt.identity, fixture.importer.model.expectedRuntimeIdentity)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("notes.txt").path
        ))

        try Data("old cache metadata".utf8).write(
            to: destination.appendingPathComponent("old.txt")
        )
        try await fixture.importer.install(from: fixture.source, willVerify: {})
        XCTAssertEqual(try installedDescriptor(for: fixture), receipt)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: destination.appendingPathComponent("old.txt").path
        ))
    }

    func testTamperedBytesLeaveExistingModelIntactAndAllowRetry() async throws {
        let fixture = try makeFixture()
        try await fixture.importer.install(from: fixture.source, willVerify: {})
        let prior = try installedDescriptor(for: fixture)

        let weight = fixture.source.appendingPathComponent("model.safetensors")
        let expected = try Data(contentsOf: weight)
        let changed = Data(expected.map { $0 ^ 1 })
        try changed.write(to: weight)

        do {
            try await fixture.importer.install(from: fixture.source, willVerify: {})
            XCTFail("Import accepted weight bytes that do not match the pinned hash")
        } catch let error as ModelReleaseValidationError {
            guard case .invalidInstalledFile(path: "model.safetensors", reason: _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try installedDescriptor(for: fixture), prior)
        let cacheEntries = try FileManager.default.contentsOfDirectory(
            atPath: fixture.importer.destination.deletingLastPathComponent().path
        )
        XCTAssertEqual(cacheEntries, [fixture.importer.destination.lastPathComponent])

        try expected.write(to: weight)
        try await fixture.importer.install(from: fixture.source, willVerify: {})
        XCTAssertEqual(try installedDescriptor(for: fixture), prior)
    }

    func testImportRejectsUnboundWeights() async throws {
        let fixture = try makeFixture()
        let extra = fixture.source.appendingPathComponent("unexpected.safetensors")
        try Data("unknown model bytes".utf8).write(to: extra)

        do {
            try await fixture.importer.install(from: fixture.source, willVerify: {})
            XCTFail("Import accepted weights outside the pinned descriptor")
        } catch let error as ModelReleaseValidationError {
            guard case .invalidInstalledFile(path: "unexpected.safetensors", reason: _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.importer.destination.path))
    }

    private struct Fixture {
        let source: URL
        let importer: ModelDirectoryImporter
    }

    private func makeFixture() throws -> Fixture {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try fileManager.createDirectory(at: source, withIntermediateDirectories: true)
        addTeardownBlock { try fileManager.removeItem(at: root) }

        let files: [(String, ModelReleaseFileRole, Data)] = [
            ("config.json", .configuration, Data("{}".utf8)),
            ("tokenizer.json", .tokenizer, Data("{}".utf8)),
            ("model.safetensors", .weights, Data("synthetic weights".utf8)),
        ]
        var entries: [ModelReleaseFileDigest] = []
        for (name, role, bytes) in files {
            try bytes.write(to: source.appendingPathComponent(name))
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            entries.append(ModelReleaseFileDigest(
                path: name,
                role: role,
                manifestSizeBytes: Int64(bytes.count),
                manifestSHA256: digest,
                installedSizeBytes: Int64(bytes.count),
                installedSHA256: digest
            ))
        }
        let releaseID = "test-artifact"
        let descriptor = ModelReleaseDescriptor(
            cacheNamespaceID: "test-cache",
            runtimeSemantics: .olmo2OneBillionBase,
            artifactProvenance: .signedManifest(
                artifactReleaseID: releaseID, manifestIdentity: String(repeating: "0", count: 64)
            ),
            files: entries
        )
        try ModelArtifactInstallReceipt.write(to: source, releaseDescriptor: descriptor)
        let importer = ModelDirectoryImporter(
            model: ModelInfo(
                cacheNamespaceID: descriptor.cacheNamespaceID,
                name: "Synthetic model",
                sizeGB: 0,
                runtimeSemantics: descriptor.runtimeSemantics,
                expectedRuntimeIdentity: descriptor.identity
            ),
            artifactReleaseID: releaseID,
            destination: root.appendingPathComponent("cache/model", isDirectory: true)
        )
        return Fixture(source: source, importer: importer)
    }

    private func installedDescriptor(for fixture: Fixture) throws -> ModelReleaseDescriptor {
        let importer = fixture.importer
        return try ModelArtifactInstallReceipt.validatedReleaseDescriptor(
            in: importer.destination,
            cacheNamespaceID: importer.model.cacheNamespaceID,
            runtimeSemantics: importer.model.runtimeSemantics,
            expectedRuntimeIdentity: importer.model.expectedRuntimeIdentity,
            requiredArtifactReleaseID: importer.artifactReleaseID,
            installedFileValidation: .fullFileSHA256
        )
    }
}
