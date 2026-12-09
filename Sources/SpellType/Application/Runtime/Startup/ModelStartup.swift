import Foundation

import SpellTypeDiagnostics
#if DEBUG
@_spi(ModelEvaluation) import SpellTypeModel
#else
import SpellTypeModel
#endif

/// Selects the one model engine used by the live application runtime.
///
/// Release builds always use the verified installed primary model. A Debug app
/// may instead be launched with an isolated, byte-validated evaluation bundle;
/// this keeps local model trials out of the installed model cache and leaves
/// `InferenceEngine.shared` pinned to the installed primary model.
@MainActor
internal enum ApplicationModelEngine {
    private static let debugBundleArgument =
        "--spelltype-debug-model-bundle"

    private struct Selection {
        let engine: InferenceEngine
        let hasValidatedLocalModelFiles: Bool
    }

    private static let selection = makeSelection()

    static var current: InferenceEngine {
        selection.engine
    }

    /// The installed cache remains authoritative for normal startup. An explicitly
    /// selected Debug evaluation bundle has already passed byte and structure
    /// validation, so startup must not route that isolated run through the
    /// model setup path.
    static var hasAvailableModelFiles: Bool {
        selection.hasValidatedLocalModelFiles ||
            ModelInstallationManager().areModelsInstalled()
    }

    private static func makeSelection() -> Selection {
        #if DEBUG
        let arguments = CommandLine.arguments
        let matches = arguments.indices.filter {
            arguments[$0] == debugBundleArgument
        }
        guard !matches.isEmpty else {
            return Selection(
                engine: .shared,
                hasValidatedLocalModelFiles: false
            )
        }
        guard matches.count == 1,
              let argumentIndex = matches.first,
              arguments.indices.contains(argumentIndex + 1),
              !arguments[argumentIndex + 1].isEmpty else {
            fatalError(
                "\(debugBundleArgument) requires exactly one evaluation-bundle path"
            )
        }

        let directory = URL(
            fileURLWithPath: arguments[argumentIndex + 1],
            isDirectory: true
        )
        do {
            let bundle = try ModelEvaluationBundle.open(
                directory: directory
            )
            let quantization = bundle.configurationFacts.quantization
            let quantizationBits = quantization.map {
                String($0.bits)
            } ?? "none"
            let quantizationGroupSize = quantization.map {
                String($0.groupSize)
            } ?? "none"
            let quantizationMode = quantization?.mode ?? "none"
            DiagnosticLog.log(
                "[App] DEBUG evaluation model selected: " +
                    "bundle=\(bundle.directory.lastPathComponent), " +
                    "bits=\(quantizationBits), " +
                    "groupSize=\(quantizationGroupSize), " +
                    "mode=\(quantizationMode), " +
                    "tensorBytes=\(bundle.weightIndexFacts.totalTensorBytes)"
            )
            return Selection(
                engine: InferenceEngine.localEvaluation(bundle: bundle),
                hasValidatedLocalModelFiles: true
            )
        } catch {
            fatalError(
                "Invalid Debug evaluation model bundle: " +
                    error.localizedDescription
            )
        }
        #else
        return Selection(
            engine: .shared,
            hasValidatedLocalModelFiles: false
        )
        #endif
    }
}

@MainActor
internal protocol ModelStartupEngine: AnyObject {
    var ready: Bool { get async }
    var lastLoadFailureDescription: String? { get async }
    var loadedModelReleaseDescriptor: ModelReleaseDescriptor? { get async }

    func load() async
    func unload() async
    func memorySnapshot() -> InferenceRuntimeMemorySnapshot
}

extension InferenceEngine: ModelStartupEngine {}

@MainActor
internal struct ModelStartupResult: Equatable {
    let ready: Bool
    let durationMs: Double
    let failureDescription: String?
}

@MainActor
internal enum ModelStartup {
    static var primaryModelName: String {
        ModelCacheConfiguration.primaryModel.name
    }

    static func load(
        engine: any ModelStartupEngine = ApplicationModelEngine.current
    ) async -> ModelStartupResult {
        let start = CFAbsoluteTimeGetCurrent()
        DiagnosticLog.log("[App] Loading model...")
        await engine.load()
        let durationMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        let ready = await engine.ready
        if ready,
           let descriptor = await engine.loadedModelReleaseDescriptor {
            DiagnosticLog.log(
                "[App] Model runtime ready: " +
                    "cacheNamespace=\(descriptor.cacheNamespaceID), " +
                    "identity=\(descriptor.identity)"
            )
            #if DEBUG
            logMemory(
                engine.memorySnapshot(),
                lifecycle: "loaded"
            )
            #endif
        }
        return ModelStartupResult(
            ready: ready,
            durationMs: durationMs,
            failureDescription: ready ? nil : await engine.lastLoadFailureDescription
        )
    }

    static func isReady(
        engine: any ModelStartupEngine = ApplicationModelEngine.current
    ) async -> Bool {
        await engine.ready
    }

    static func unload(
        engine: any ModelStartupEngine = ApplicationModelEngine.current
    ) async {
        await engine.unload()
        #if DEBUG
        logMemory(
            engine.memorySnapshot(),
            lifecycle: "unloaded"
        )
        #endif
    }

    #if DEBUG
    private static func logMemory(
        _ snapshot: InferenceRuntimeMemorySnapshot,
        lifecycle: String
    ) {
        DiagnosticLog.log(
            "[App] Model runtime memory \(lifecycle): " +
                "activeBytes=\(snapshot.activeBytes), " +
                "cacheBytes=\(snapshot.cacheBytes), " +
                "peakBytes=\(snapshot.peakBytes), " +
                "cacheLimitBytes=\(snapshot.cacheLimitBytes)"
        )
    }
    #endif
}
