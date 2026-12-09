import Darwin
import Foundation
import SpellTypeAutoComplete
import SpellTypeInferenceContracts
#if DEBUG
@_spi(ModelEvaluation) import SpellTypeModel
#else
import SpellTypeModel
#endif

@main
struct SpellTypeCodexQualityEvalTool {
    private static let maximumAllowedGenerationTokens = 32

    static func main() async {
        do {
            let command = try CodexQualityEvalCommand.parse(
                Array(CommandLine.arguments.dropFirst()),
                defaultGenerationTokens:
                    AutocompleteSessionConfiguration().maxChunkTokens,
                maximumGenerationTokens:
                    maximumAllowedGenerationTokens
            )
            switch command {
            case .validate:
                let validations = try validateEmbeddedCorpora()
                let interactionReplayValidation =
                    try CodexQualityEvalInteractionReplay.validate()
                let longDraftProjectionValidation =
                    try CodexQualityEvalIncrementalBenchmark
                        .validateLongDraftProjection()
                try writeJSON(CodexQualityEvalValidationReport(
                    schemaVersion: 2,
                    productionPromptCorpus:
                        validations.productionPromptCorpus,
                    productionPolicyReplayCorpus:
                        validations.productionPolicyReplayCorpus,
                    productionInteractionReplayCorpus:
                        interactionReplayValidation,
                    longDraftProjection:
                        longDraftProjectionValidation
                ))
            case .list:
                _ = try validateEmbeddedCorpora()
                print(CodexQualityEvalCorpus.cases.map(\.id).joined(separator: "\n"))
            case .replay(let caseID):
                _ = try validateEmbeddedCorpora()
                let report = try CodexQualityEvalProductionPolicyReplay.run(
                    caseID: caseID
                )
                try writeJSON(report)
                guard report.summary.expectationFailedCaseCount == 0 else {
                    throw CodexQualityEvalError.replayExpectationFailed(
                        report.summary.failedCaseIDs
                    )
                }
            case .interactionReplay:
                _ = try validateEmbeddedCorpora()
                let report = try CodexQualityEvalInteractionReplay.run()
                try writeJSON(report)
                guard report.summary.expectationFailedCaseCount == 0 else {
                    throw CodexQualityEvalError
                        .interactionReplayExpectationFailed(
                            report.summary.failedCaseIDs
                        )
                }
            case .exportPrompts(let inputPath):
                _ = try validateEmbeddedCorpora()
                try AutocompletePromptExport.writeJSONLines(
                    from: URL(fileURLWithPath: inputPath)
                )
            case .exportEvaluationPrompts:
                _ = try validateEmbeddedCorpora()
                try AutocompletePromptExport
                    .writeEvaluationJSONLines()
            case .run(
                let caseID,
                let maxGenerationTokens,
                let promptVariant
            ):
                _ = try validateEmbeddedCorpora()
                try await runModelEvaluation(
                    caseID: caseID,
                    maxGenerationTokens: maxGenerationTokens,
                    promptVariant: promptVariant
                )
            case .incremental(
                let caseID,
                let maxGenerationTokens
            ):
                _ = try validateEmbeddedCorpora()
                guard let evalCase =
                    CodexQualityEvalCorpus.caseWithID(caseID) else {
                    throw CodexQualityEvalError.unknownCase(caseID)
                }
                try await CodexQualityEvalIncrementalBenchmark.runAndPrint(
                    evalCase: evalCase,
                    maxGenerationTokens: maxGenerationTokens
                )
            case .longDraftIncremental(let maxGenerationTokens):
                _ = try validateEmbeddedCorpora()
                try await CodexQualityEvalIncrementalBenchmark
                    .runLongDraftAndPrint(
                        maxGenerationTokens: maxGenerationTokens
                    )
            case .prepareEvaluationModel(
                let sourcePath,
                let outputPath
            ):
                try prepareEvaluationModel(
                    sourcePath: sourcePath,
                    outputPath: outputPath
                )
            case .runJSONL(
                let inputPath,
                let maxGenerationTokens,
                let evaluationModelDirectory
            ):
                try await runJSONLEvaluation(
                    inputPath: inputPath,
                    maxGenerationTokens: maxGenerationTokens,
                    evaluationModelDirectory:
                        evaluationModelDirectory
                )
            }
        } catch {
            writeStandardError("codex-quality-eval: \(error.localizedDescription)\n")
            exit(1)
        }
    }

    private static func validateEmbeddedCorpora() throws -> (
        productionPromptCorpus:
            CodexQualityEvalCorpusValidationSummary,
        productionPolicyReplayCorpus:
            CodexQualityEvalReplayCorpusValidationSummary
    ) {
        (
            try CodexQualityEvalCorpus.validate(),
            try CodexQualityEvalReplayCorpus.validate()
        )
    }

    private static func prepareEvaluationModel(
        sourcePath: String,
        outputPath: String
    ) throws {
        #if DEBUG
        let report = try ModelEvaluationBundle.prepare(
            sourceDirectory: URL(fileURLWithPath: sourcePath),
            destinationDirectory: URL(fileURLWithPath: outputPath)
        )
        try writeJSON(CodexQualityEvalModelPreparationCommandReport(
            qualityEvalExecutableSHA256:
                try CodexQualityEvalExecutableIdentity.sha256(),
            preparation: report
        ))
        #else
        throw CodexQualityEvalError.developmentOnly(
            "prepare-evaluation-model"
        )
        #endif
    }

    private static func runJSONLEvaluation(
        inputPath: String,
        maxGenerationTokens: Int,
        evaluationModelDirectory: String?
    ) async throws {
        let engine: InferenceEngine
        let modelSource: CodexQualityEvalJSONLModelSource
        if let evaluationModelDirectory {
            #if DEBUG
            let directory = URL(
                fileURLWithPath: evaluationModelDirectory
            ).standardizedFileURL
            let bundle = try ModelEvaluationBundle.open(
                directory: directory
            )
            engine = InferenceEngine.localEvaluation(bundle: bundle)
            modelSource = CodexQualityEvalJSONLModelSource(
                kind: "localEvaluation",
                directory: bundle.directory.path,
                configurationFacts:
                    CodexQualityEvalJSONLModelConfigurationFacts(
                        modelType:
                            bundle.configurationFacts.modelType,
                        architectures:
                            bundle.configurationFacts.architectures,
                        quantizationBits:
                            bundle.configurationFacts
                                .quantization?.bits,
                        quantizationGroupSize:
                            bundle.configurationFacts
                                .quantization?.groupSize,
                        quantizationMode:
                            bundle.configurationFacts
                                .quantization?.mode
                    )
            )
            #else
            throw CodexQualityEvalError.developmentOnly(
                "run-jsonl --evaluation-model-directory"
            )
            #endif
        } else {
            engine = InferenceEngine.shared
            modelSource = CodexQualityEvalJSONLModelSource(
                kind: "installedPrimary",
                directory: nil,
                configurationFacts: nil
            )
        }

        let report = try await CodexQualityEvalJSONLRunner.run(
            inputURL: URL(fileURLWithPath: inputPath),
            maxGenerationTokens: maxGenerationTokens,
            modelSource: modelSource,
            qualityEvalExecutableSHA256:
                try CodexQualityEvalExecutableIdentity.sha256(),
            engine: engine
        )
        try writeJSON(report)
    }

    private static func runModelEvaluation(
        caseID: String?,
        maxGenerationTokens: Int,
        promptVariant: CodexQualityEvalPromptVariant
    ) async throws {
        let selectedCases: [CodexQualityEvalCase]
        if let caseID {
            guard let selected = CodexQualityEvalCorpus.caseWithID(caseID) else {
                throw CodexQualityEvalError.unknownCase(caseID)
            }
            selectedCases = [selected]
        } else {
            selectedCases = CodexQualityEvalCorpus.cases
        }

        let engine = InferenceEngine.shared
        let memoryBeforeLoad = engine.memorySnapshot()
        let loadStart = ProcessInfo.processInfo.systemUptime
        await engine.load()
        let loadLatencyMilliseconds =
            (ProcessInfo.processInfo.systemUptime - loadStart) * 1_000
        guard await engine.ready else {
            throw CodexQualityEvalError.modelUnavailable(
                await engine.lastLoadFailureDescription ??
                    "installed primary model did not become ready"
            )
        }
        guard let modelReleaseDescriptor =
                await engine.loadedModelReleaseDescriptor else {
            throw CodexQualityEvalError.modelUnavailable(
                "loaded model did not expose immutable release provenance"
            )
        }
        let memoryAfterLoad = engine.memorySnapshot()

        var results: [CodexQualityEvalCaseResult] = []
        for evalCase in selectedCases {
            let production = promptVariant.productionPrompt(
                for: evalCase
            )
            let evaluatedPrompt = promptVariant.applying(
                to: production,
                for: evalCase
            )
            guard evaluatedPrompt.hasExactPromptSerialization else {
                throw CodexQualityEvalError
                    .promptSerializationMismatch(evalCase.id)
            }
            let executionStart = ProcessInfo.processInfo.systemUptime
            let result = await engine.executeRaw(
                request: InferenceExecutionRequest(
                    text: evaluatedPrompt.text,
                    sampling: InferenceSamplingConfiguration(
                        maxGenerationTokens: maxGenerationTokens,
                        tokenSelectionStrategy: .deterministicArgmax
                    ),
                    cacheScope: InferenceCacheScope(
                        "codex-quality-eval.\(evalCase.id)"
                    ),
                    // The embedded corpus scores decoded text and structural
                    // runtime facts only. Using the production evidence mode
                    // keeps its latency and allocator measurements comparable
                    // to interactive autocomplete instead of synchronously
                    // reducing the full vocabulary after every token.
                    evidenceCollectionMode: .runtime
                )
            )
            let latencyMilliseconds =
                (ProcessInfo.processInfo.systemUptime - executionStart) * 1_000
            guard result.modelReleaseDescriptor?.identity ==
                    modelReleaseDescriptor.identity else {
                throw CodexQualityEvalError.modelProvenanceChanged(
                    expected: modelReleaseDescriptor.identity,
                    actual:
                        result.modelReleaseDescriptor?.identity ?? "missing"
                )
            }
            let continuation = result.continuation ?? ""
            let score = CodexQualityEvalScoring.score(
                continuation: continuation,
                expectedContinuation: evalCase.expectedContinuation,
                contextTurns: evaluatedPrompt.contextTurns,
                precedingText: evaluatedPrompt.promptUserDraft
            )
            let compatibility =
                CodexQualityEvalScoring.compatibilityScore(
                    continuation: continuation,
                    acceptableContinuations:
                        evalCase.acceptableContinuations
                )
            results.append(
                CodexQualityEvalCaseResult(
                    id: evalCase.id,
                    coverage: evalCase.coverage,
                    status: result.status.rawValue,
                    reason: result.reason,
                    continuation: continuation,
                    expectedContinuation: evalCase.expectedContinuation,
                    acceptableContinuations:
                        evalCase.acceptableContinuations,
                    compatibleWithAcceptableContinuation:
                        compatibility.compatible,
                    bestMatchedAcceptableContinuation:
                        compatibility.bestTarget,
                    bestAcceptableMatchedCharacters:
                        compatibility.matchedCharacters,
                    bestAcceptableMatchedRatio:
                        compatibility.matchedRatio,
                    scoresExactPrefix: evalCase.scoresExactPrefix,
                    longestPrefixMatchedCharacters:
                        score.matchedPrefixCharacters,
                    expectedContinuationCharacters:
                        score.expectedContinuationCharacters,
                    longestPrefixMatchedRatio:
                        score.matchedPrefixRatio,
                    emptyOutput: score.emptyOutput,
                    roleLabelLeakage: score.roleLabelLeakage,
                    contextEcho: score.contextEcho,
                    maximumContextOverlapWordCount:
                        score.maximumContextOverlapWordCount,
                    maximumUnexpectedContextEchoWordCount:
                        score.maximumUnexpectedContextEchoWordCount,
                    latencyMilliseconds: CodexQualityEvalScoring.rounded(
                        latencyMilliseconds,
                        places: 3
                    ),
                    generatedTokenCount:
                        result.tokenDistributionFacts?.generatedTokenCount,
                    generationTermination:
                        result.tokenDistributionFacts?
                            .generationTermination?.rawValue,
                    sampleBudget:
                        result.tokenDistributionFacts.map(
                            CodexQualityEvalSampleBudgetFacts.init
                        ),
                    modelReleaseIdentity:
                        result.modelReleaseDescriptor?.identity,
                    promptCharacterCount: evaluatedPrompt.text.count,
                    promptContextTurnCount:
                        evaluatedPrompt.contextTurns.count
                )
            )
        }

        let memoryAfterEvaluation = engine.memorySnapshot()
        await engine.unload()
        let memoryAfterUnload = engine.memorySnapshot()
        let memoryValidation = CodexQualityEvalMemoryValidation(
            afterLoad: memoryAfterLoad,
            afterEvaluation: memoryAfterEvaluation,
            afterUnload: memoryAfterUnload
        )
        let terminationCoverage =
            CodexQualityEvalModelTerminationCoverage(
                results: results,
                fullProductionCorpus:
                    caseID == nil &&
                        promptVariant == .production,
                maxGenerationTokens: maxGenerationTokens
            )

        let report = CodexQualityEvalReport(
            schemaVersion: 7,
            modelCacheNamespaceID: modelReleaseDescriptor.cacheNamespaceID,
            modelReleaseDescriptor: modelReleaseDescriptor,
            modelRuntimeIdentity: modelReleaseDescriptor.identity,
            decodingStrategy:
                InferenceTokenSelectionStrategy.deterministicArgmax.rawValue,
            maxGenerationTokens: maxGenerationTokens,
            promptVariant: promptVariant.rawValue,
            scoringPolicy:
                "exact-prefix-v1+human-acceptable-path-v1",
            contextEchoMinimumWordCount:
                CodexQualityEvalScoring.contextEchoMinimumWordCount,
            modelLoadLatencyMilliseconds:
                CodexQualityEvalScoring.rounded(
                    loadLatencyMilliseconds,
                    places: 3
                ),
            memory: CodexQualityEvalMemoryReport(
                beforeLoad: memoryBeforeLoad,
                afterLoad: memoryAfterLoad,
                afterEvaluation: memoryAfterEvaluation,
                afterUnload: memoryAfterUnload,
                validation: memoryValidation
            ),
            cases: results,
            terminationCoverage: terminationCoverage,
            summary: CodexQualityEvalSummary(results: results)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(report)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
        guard memoryValidation.passed else {
            throw CodexQualityEvalError.memoryBudgetExceeded(
                memoryValidation.failureSummary
            )
        }
        guard terminationCoverage.passed else {
            throw CodexQualityEvalError.terminationCoverageFailed(
                terminationCoverage.failureSummary
            )
        }
    }

    private static func writeStandardError(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    private static func writeJSON<T: Encodable>(
        _ value: T
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys,
            .withoutEscapingSlashes,
        ]
        let data = try encoder.encode(value)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
    }
}

#if DEBUG
private struct CodexQualityEvalModelPreparationCommandReport: Encodable {
    let schemaVersion: Int
    let qualityEvalExecutableSHA256: String
    let sourceDirectory: String
    let destinationDirectory: String
    let sourceBundleIdentity: String
    let installedBundleIdentity: String
    let configurationFacts: ModelEvaluationConfigurationFacts
    let weightIndexFacts: ModelEvaluationWeightIndexFacts
    let files: [ModelEvaluationFileReport]
    let modelReleaseDescriptor: ModelReleaseDescriptor

    init(
        qualityEvalExecutableSHA256: String,
        preparation: ModelEvaluationBundlePreparationReport
    ) {
        schemaVersion = preparation.schemaVersion
        self.qualityEvalExecutableSHA256 =
            qualityEvalExecutableSHA256
        sourceDirectory = preparation.sourceDirectory
        destinationDirectory = preparation.destinationDirectory
        sourceBundleIdentity = preparation.sourceBundleIdentity
        installedBundleIdentity = preparation.installedBundleIdentity
        configurationFacts = preparation.configurationFacts
        weightIndexFacts = preparation.weightIndexFacts
        files = preparation.files
        modelReleaseDescriptor = preparation.modelReleaseDescriptor
    }
}
#endif

private enum CodexQualityEvalCommand: Equatable {
    case validate
    case list
    case replay(caseID: String?)
    case interactionReplay
    case exportPrompts(inputPath: String)
    case exportEvaluationPrompts
    case run(
        caseID: String?,
        maxGenerationTokens: Int,
        promptVariant: CodexQualityEvalPromptVariant
    )
    case incremental(
        caseID: String,
        maxGenerationTokens: Int
    )
    case longDraftIncremental(maxGenerationTokens: Int)
    case prepareEvaluationModel(
        sourcePath: String,
        outputPath: String
    )
    case runJSONL(
        inputPath: String,
        maxGenerationTokens: Int,
        evaluationModelDirectory: String?
    )

    static func parse(
        _ arguments: [String],
        defaultGenerationTokens: Int,
        maximumGenerationTokens: Int
    ) throws -> Self {
        guard let command = arguments.first else {
            throw CodexQualityEvalError.invalidArguments(usage)
        }
        switch command {
        case "validate":
            guard arguments.count == 1 else {
                throw CodexQualityEvalError.invalidArguments(usage)
            }
            return .validate
        case "list":
            guard arguments.count == 1 else {
                throw CodexQualityEvalError.invalidArguments(usage)
            }
            return .list
        case "replay":
            var caseID: String?
            var index = 1
            while index < arguments.count {
                guard arguments[index] == "--case" else {
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                index += 1
                guard index < arguments.count, caseID == nil else {
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                caseID = arguments[index]
                index += 1
            }
            return .replay(caseID: caseID)
        case "interaction-replay":
            guard arguments.count == 1 else {
                throw CodexQualityEvalError.invalidArguments(usage)
            }
            return .interactionReplay
        case "export-prompts":
            guard arguments.count == 3,
                  arguments[1] == "--input",
                  !arguments[2].isEmpty else {
                throw CodexQualityEvalError.invalidArguments(usage)
            }
            return .exportPrompts(inputPath: arguments[2])
        case "export-evaluation-prompts":
            guard arguments.count == 1 else {
                throw CodexQualityEvalError.invalidArguments(usage)
            }
            return .exportEvaluationPrompts
        case "prepare-evaluation-model":
            var sourcePath: String?
            var outputPath: String?
            var index = 1
            while index < arguments.count {
                let option = arguments[index]
                index += 1
                guard index < arguments.count else {
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                switch option {
                case "--source":
                    guard sourcePath == nil,
                          !arguments[index].isEmpty else {
                        throw CodexQualityEvalError.invalidArguments(usage)
                    }
                    sourcePath = arguments[index]
                case "--output":
                    guard outputPath == nil,
                          !arguments[index].isEmpty else {
                        throw CodexQualityEvalError.invalidArguments(usage)
                    }
                    outputPath = arguments[index]
                default:
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                index += 1
            }
            guard let sourcePath, let outputPath else {
                throw CodexQualityEvalError.invalidArguments(usage)
            }
            return .prepareEvaluationModel(
                sourcePath: sourcePath,
                outputPath: outputPath
            )
        case "run-jsonl":
            var inputPath: String?
            var evaluationModelDirectory: String?
            var maxGenerationTokens = defaultGenerationTokens
            var index = 1
            while index < arguments.count {
                let option = arguments[index]
                index += 1
                guard index < arguments.count else {
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                switch option {
                case "--input":
                    guard inputPath == nil,
                          !arguments[index].isEmpty else {
                        throw CodexQualityEvalError.invalidArguments(usage)
                    }
                    inputPath = arguments[index]
                case "--evaluation-model-directory":
                    guard evaluationModelDirectory == nil,
                          !arguments[index].isEmpty else {
                        throw CodexQualityEvalError.invalidArguments(usage)
                    }
                    evaluationModelDirectory = arguments[index]
                case "--tokens":
                    guard let parsed = Int(arguments[index]),
                          (1...maximumGenerationTokens).contains(parsed) else {
                        throw CodexQualityEvalError.invalidArguments(
                            "--tokens must be between 1 and " +
                                "\(maximumGenerationTokens)\n\(usage)"
                        )
                    }
                    maxGenerationTokens = parsed
                default:
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                index += 1
            }
            guard let inputPath else {
                throw CodexQualityEvalError.invalidArguments(usage)
            }
            return .runJSONL(
                inputPath: inputPath,
                maxGenerationTokens: maxGenerationTokens,
                evaluationModelDirectory: evaluationModelDirectory
            )
        case "run":
            var caseID: String?
            var maxGenerationTokens = defaultGenerationTokens
            var promptVariant = CodexQualityEvalPromptVariant.production
            var index = 1
            while index < arguments.count {
                let option = arguments[index]
                switch option {
                case "--case":
                    index += 1
                    guard index < arguments.count, caseID == nil else {
                        throw CodexQualityEvalError.invalidArguments(usage)
                    }
                    caseID = arguments[index]
                case "--tokens":
                    index += 1
                    guard index < arguments.count,
                          let parsed = Int(arguments[index]),
                          (1...maximumGenerationTokens).contains(parsed) else {
                        throw CodexQualityEvalError.invalidArguments(
                            "--tokens must be between 1 and " +
                                "\(maximumGenerationTokens)\n\(usage)"
                        )
                    }
                    maxGenerationTokens = parsed
                case "--variant":
                    index += 1
                    guard index < arguments.count,
                          let parsed = CodexQualityEvalPromptVariant(
                            rawValue: arguments[index]
                          ) else {
                        throw CodexQualityEvalError.invalidArguments(
                            "--variant must be " +
                                CodexQualityEvalPromptVariant.allCases
                                .map(\.rawValue)
                                .joined(separator: ", ") +
                                "\n\(usage)"
                        )
                    }
                    promptVariant = parsed
                default:
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                index += 1
            }
            return .run(
                caseID: caseID,
                maxGenerationTokens: maxGenerationTokens,
                promptVariant: promptVariant
            )
        case "incremental":
            var caseID: String?
            var maxGenerationTokens = defaultGenerationTokens
            var index = 1
            while index < arguments.count {
                let option = arguments[index]
                switch option {
                case "--case":
                    index += 1
                    guard index < arguments.count, caseID == nil else {
                        throw CodexQualityEvalError.invalidArguments(usage)
                    }
                    caseID = arguments[index]
                case "--tokens":
                    index += 1
                    guard index < arguments.count,
                          let parsed = Int(arguments[index]),
                          (1...maximumGenerationTokens).contains(parsed) else {
                        throw CodexQualityEvalError.invalidArguments(
                            "--tokens must be between 1 and " +
                                "\(maximumGenerationTokens)\n\(usage)"
                        )
                    }
                    maxGenerationTokens = parsed
                default:
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                index += 1
            }
            guard let caseID else {
                throw CodexQualityEvalError.invalidArguments(
                    "incremental requires --case CASE_ID\n\(usage)"
                )
            }
            return .incremental(
                caseID: caseID,
                maxGenerationTokens: maxGenerationTokens
            )
        case "long-draft-incremental":
            var maxGenerationTokens = defaultGenerationTokens
            var index = 1
            while index < arguments.count {
                guard arguments[index] == "--tokens" else {
                    throw CodexQualityEvalError.invalidArguments(usage)
                }
                index += 1
                guard index < arguments.count,
                      let parsed = Int(arguments[index]),
                      (1...maximumGenerationTokens).contains(parsed) else {
                    throw CodexQualityEvalError.invalidArguments(
                        "--tokens must be between 1 and " +
                            "\(maximumGenerationTokens)\n\(usage)"
                    )
                }
                maxGenerationTokens = parsed
                index += 1
            }
            return .longDraftIncremental(
                maxGenerationTokens: maxGenerationTokens
            )
        default:
            throw CodexQualityEvalError.invalidArguments(usage)
        }
    }

    private static let usage = """
    usage:
      spelltype-codex-quality-eval validate
      spelltype-codex-quality-eval list
      spelltype-codex-quality-eval replay [--case REPLAY_CASE_ID]
      spelltype-codex-quality-eval interaction-replay
      spelltype-codex-quality-eval export-prompts --input PATH
      spelltype-codex-quality-eval export-evaluation-prompts
      spelltype-codex-quality-eval prepare-evaluation-model
        --source RAW_MODEL_DIRECTORY --output EVALUATION_MODEL_DIRECTORY
      spelltype-codex-quality-eval run-jsonl --input COMPILED_TEST_JSONL
        [--evaluation-model-directory EVALUATION_MODEL_DIRECTORY]
        [--tokens 1...32]
      spelltype-codex-quality-eval run [--case CASE_ID] [--tokens 1...32]
        [--variant production|unlabeled-live-user|no-context|
          context-free-user-envelope|no-selected-text|wrong-source-turn|
          assistant-only|annotation-deduplicated|full-task-context|
          legacy-task-context-v8|
          task-context-40|task-context-52|task-context-56|task-context-64]
      spelltype-codex-quality-eval incremental --case CASE_ID
        [--tokens 1...32]
      spelltype-codex-quality-eval long-draft-incremental
        [--tokens 1...32]
    """
}

private enum CodexQualityEvalError: LocalizedError {
    case invalidArguments(String)
    case modelUnavailable(String)
    case modelProvenanceChanged(expected: String, actual: String)
    case replayExpectationFailed([String])
    case interactionReplayExpectationFailed([String])
    case promptSerializationMismatch(String)
    case memoryBudgetExceeded(String)
    case terminationCoverageFailed(String)
    case unknownCase(String)
    case developmentOnly(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments(let message):
            return message
        case .modelUnavailable(let reason):
            return "model unavailable: \(reason)"
        case .modelProvenanceChanged(let expected, let actual):
            return "model provenance changed during evaluation " +
                "(expected \(expected), found \(actual))"
        case .replayExpectationFailed(let caseIDs):
            return "production-policy replay expectation failed: \(caseIDs.joined(separator: ", "))"
        case .interactionReplayExpectationFailed(let caseIDs):
            return "production interaction replay expectation failed: " +
                caseIDs.joined(separator: ", ")
        case .promptSerializationMismatch(let caseID):
            return "quality-eval case '\(caseID)' has non-exact prompt serialization"
        case .memoryBudgetExceeded(let reason):
            return "model-runtime memory budget exceeded: \(reason)"
        case .terminationCoverageFailed(let reason):
            return "model-runtime termination coverage failed: \(reason)"
        case .unknownCase(let id):
            return "unknown case '\(id)'; run 'list' for valid IDs"
        case .developmentOnly(let command):
            return "'\(command)' is available only in a Debug quality-evaluation build"
        }
    }
}

private struct CodexQualityEvalValidationReport: Codable {
    let schemaVersion: Int
    let productionPromptCorpus:
        CodexQualityEvalCorpusValidationSummary
    let productionPolicyReplayCorpus:
        CodexQualityEvalReplayCorpusValidationSummary
    let productionInteractionReplayCorpus:
        CodexQualityEvalInteractionReplaySummary
    let longDraftProjection:
        CodexQualityEvalLongDraftProjectionSummary
}

private struct CodexQualityEvalCaseResult: Codable {
    let id: String
    let coverage: String
    let status: String
    let reason: String?
    let continuation: String
    let expectedContinuation: String
    let acceptableContinuations: [String]
    let compatibleWithAcceptableContinuation: Bool
    let bestMatchedAcceptableContinuation: String
    let bestAcceptableMatchedCharacters: Int
    let bestAcceptableMatchedRatio: Double
    let scoresExactPrefix: Bool
    let longestPrefixMatchedCharacters: Int
    let expectedContinuationCharacters: Int
    let longestPrefixMatchedRatio: Double
    let emptyOutput: Bool
    let roleLabelLeakage: Bool
    let contextEcho: Bool
    let maximumContextOverlapWordCount: Int
    let maximumUnexpectedContextEchoWordCount: Int
    let latencyMilliseconds: Double
    let generatedTokenCount: Int?
    let generationTermination: String?
    let sampleBudget: CodexQualityEvalSampleBudgetFacts?
    let modelReleaseIdentity: String?
    let promptCharacterCount: Int
    let promptContextTurnCount: Int
}

private struct CodexQualityEvalModelTerminationCoverage: Codable {
    let successfulExecutionCount: Int
    let exactSampleRuleValidatedExecutionCount: Int
    let allSuccessfulExecutionsHaveExactSampleRule: Bool
    let terminationCounts: [String: Int]
    let stopTokenObserved: Bool
    let inlineBoundaryObserved: Bool
    let visibleTokenBudgetObserved: Bool
    let fullProductionCorpusBranchGateRequired: Bool
    let publicModelBackedBranchGatePassed: Bool
    let unprovenInternalBranches: [String]
    let requiredSeam: String
    let passed: Bool

    init(
        results: [CodexQualityEvalCaseResult],
        fullProductionCorpus: Bool,
        maxGenerationTokens: Int
    ) {
        let successful = results.filter { $0.status == "success" }
        successfulExecutionCount = successful.count
        exactSampleRuleValidatedExecutionCount = successful.count {
            $0.sampleBudget?.noSampledLookaheadProven == true
        }
        allSuccessfulExecutionsHaveExactSampleRule =
            !successful.isEmpty &&
                exactSampleRuleValidatedExecutionCount ==
                    successfulExecutionCount
        terminationCounts = Dictionary(
            grouping: successful.compactMap(
                \.sampleBudget?.generationTermination
            ),
            by: { $0 }
        ).mapValues(\.count)
        stopTokenObserved =
            terminationCounts[
                InferenceGenerationTermination.stopToken.rawValue
            ] != nil
        inlineBoundaryObserved =
            terminationCounts[
                InferenceGenerationTermination.inlineBoundary.rawValue
            ] != nil
        visibleTokenBudgetObserved =
            terminationCounts[
                InferenceGenerationTermination.visibleTokenBudget.rawValue
            ] != nil
        fullProductionCorpusBranchGateRequired =
            fullProductionCorpus && maxGenerationTokens == 32
        publicModelBackedBranchGatePassed =
            !fullProductionCorpusBranchGateRequired ||
                (stopTokenObserved &&
                    inlineBoundaryObserved &&
                    visibleTokenBudgetObserved)
        unprovenInternalBranches = [
            "producerCancelled sampled-token completion rule",
            "healingReplayLimit",
            "modelTokenLimit",
            "streamEnded",
        ]
        requiredSeam =
            "A focused Model target must expose a deterministic token " +
            "stepper/consumer seam; executeRaw does not expose internal " +
            "termination-limit controls or completed token facts after " +
            "cancellation."
        passed = allSuccessfulExecutionsHaveExactSampleRule &&
            publicModelBackedBranchGatePassed
    }

    var failureSummary: String {
        if !allSuccessfulExecutionsHaveExactSampleRule {
            return "one or more successful executions lacked an exact " +
                "sampled/generated completion rule"
        }
        return "full 32-token production corpus did not observe stopToken, " +
            "inlineBoundary, and visibleTokenBudget"
    }
}

private struct CodexQualityEvalSummary: Codable {
    let caseCount: Int
    let successfulCaseCount: Int
    let exactPrefixScoredCaseCount: Int
    let exactPrefixExcludedCaseCount: Int
    let totalKeystrokesSavedCharacters: Int
    let meanLongestPrefixMatchedRatio: Double
    let acceptableCompatibleCaseCount: Int
    let acceptableIncompatibleCaseCount: Int
    let acceptableCompatibilityRate: Double
    let emptyOutputCount: Int
    let roleLabelLeakageCount: Int
    let contextEchoCount: Int
    let maximumContextOverlapWordCount: Int
    let maximumUnexpectedContextEchoWordCount: Int
    let latencyP50Milliseconds: Double?
    let latencyP90Milliseconds: Double?

    init(results: [CodexQualityEvalCaseResult]) {
        caseCount = results.count
        successfulCaseCount = results.count { $0.status == "success" }
        let exactPrefixResults = results.filter(\.scoresExactPrefix)
        exactPrefixScoredCaseCount = exactPrefixResults.count
        exactPrefixExcludedCaseCount =
            results.count - exactPrefixResults.count
        totalKeystrokesSavedCharacters = exactPrefixResults.reduce(0) {
            $0 + $1.longestPrefixMatchedCharacters
        }
        meanLongestPrefixMatchedRatio = CodexQualityEvalScoring.rounded(
            exactPrefixResults.isEmpty
                ? 0
                : exactPrefixResults.reduce(0) {
                    $0 + $1.longestPrefixMatchedRatio
                } / Double(exactPrefixResults.count),
            places: 4
        )
        let suggestionExpectedResults = results.filter(
            \.scoresExactPrefix
        )
        acceptableCompatibleCaseCount = suggestionExpectedResults.count(
            where: \.compatibleWithAcceptableContinuation
        )
        acceptableIncompatibleCaseCount =
            suggestionExpectedResults.count -
                acceptableCompatibleCaseCount
        acceptableCompatibilityRate = CodexQualityEvalScoring.rounded(
            suggestionExpectedResults.isEmpty
                ? 0
                : Double(acceptableCompatibleCaseCount) /
                    Double(suggestionExpectedResults.count),
            places: 4
        )
        emptyOutputCount = results.count(where: \.emptyOutput)
        roleLabelLeakageCount = results.count(where: \.roleLabelLeakage)
        contextEchoCount = results.count(where: \.contextEcho)
        maximumContextOverlapWordCount = results
            .map(\.maximumContextOverlapWordCount)
            .max() ?? 0
        maximumUnexpectedContextEchoWordCount = results
            .map(\.maximumUnexpectedContextEchoWordCount)
            .max() ?? 0
        let latencies = results.map(\.latencyMilliseconds).sorted()
        latencyP50Milliseconds = Self.percentile(
            0.50,
            sortedValues: latencies
        )
        latencyP90Milliseconds = Self.percentile(
            0.90,
            sortedValues: latencies
        )
    }

    private static func percentile(
        _ percentile: Double,
        sortedValues: [Double]
    ) -> Double? {
        guard !sortedValues.isEmpty else { return nil }
        let rank = max(
            0,
            Int(ceil(percentile * Double(sortedValues.count))) - 1
        )
        return sortedValues[min(rank, sortedValues.count - 1)]
    }
}

private struct CodexQualityEvalReport: Codable {
    let schemaVersion: Int
    let modelCacheNamespaceID: String
    let modelReleaseDescriptor: ModelReleaseDescriptor
    let modelRuntimeIdentity: String
    let decodingStrategy: String
    let maxGenerationTokens: Int
    let promptVariant: String
    let scoringPolicy: String
    let contextEchoMinimumWordCount: Int
    let modelLoadLatencyMilliseconds: Double
    let memory: CodexQualityEvalMemoryReport
    let cases: [CodexQualityEvalCaseResult]
    let terminationCoverage: CodexQualityEvalModelTerminationCoverage
    let summary: CodexQualityEvalSummary
}

private struct CodexQualityEvalMemoryReport: Codable {
    let beforeLoad: InferenceRuntimeMemorySnapshot
    let afterLoad: InferenceRuntimeMemorySnapshot
    let afterEvaluation: InferenceRuntimeMemorySnapshot
    let afterUnload: InferenceRuntimeMemorySnapshot
    let validation: CodexQualityEvalMemoryValidation
}

private struct CodexQualityEvalMemoryValidation: Codable {
    private static let maximumLoadedTotalBytes = 2 * 1_024 * 1_024 * 1_024
    private static let maximumPeakBytes = 2 * 1_024 * 1_024 * 1_024
    private static let maximumPostUnloadTotalBytes = 32 * 1_024 * 1_024
    private static let allocatorCacheToleranceBytes = 4 * 1_024 * 1_024

    let loadedTotalBytes: Int
    let peakBytes: Int
    let postUnloadTotalBytes: Int
    let observedMaximumCacheBytes: Int
    let configuredCacheLimitBytes: Int
    let maximumAllowedLoadedTotalBytes: Int
    let maximumAllowedPeakBytes: Int
    let maximumAllowedPostUnloadTotalBytes: Int
    let allocatorCacheToleranceBytes: Int
    let loadedTotalWithinBudget: Bool
    let peakWithinBudget: Bool
    let postUnloadWithinBudget: Bool
    let allocatorCacheWithinLimit: Bool
    let passed: Bool

    init(
        afterLoad: InferenceRuntimeMemorySnapshot,
        afterEvaluation: InferenceRuntimeMemorySnapshot,
        afterUnload: InferenceRuntimeMemorySnapshot
    ) {
        loadedTotalBytes = max(
            afterLoad.totalAllocatedBytes,
            afterEvaluation.totalAllocatedBytes
        )
        peakBytes = max(afterLoad.peakBytes, afterEvaluation.peakBytes)
        postUnloadTotalBytes = afterUnload.totalAllocatedBytes
        observedMaximumCacheBytes = max(
            afterLoad.cacheBytes,
            afterEvaluation.cacheBytes
        )
        configuredCacheLimitBytes = afterEvaluation.cacheLimitBytes
        maximumAllowedLoadedTotalBytes = Self.maximumLoadedTotalBytes
        maximumAllowedPeakBytes = Self.maximumPeakBytes
        maximumAllowedPostUnloadTotalBytes =
            Self.maximumPostUnloadTotalBytes
        allocatorCacheToleranceBytes = Self.allocatorCacheToleranceBytes
        loadedTotalWithinBudget =
            loadedTotalBytes <= maximumAllowedLoadedTotalBytes
        peakWithinBudget = peakBytes <= maximumAllowedPeakBytes
        postUnloadWithinBudget =
            postUnloadTotalBytes <= maximumAllowedPostUnloadTotalBytes
        allocatorCacheWithinLimit = observedMaximumCacheBytes <=
            configuredCacheLimitBytes + allocatorCacheToleranceBytes
        passed = loadedTotalWithinBudget &&
            peakWithinBudget &&
            postUnloadWithinBudget &&
            allocatorCacheWithinLimit
    }

    var failureSummary: String {
        var failures: [String] = []
        if !loadedTotalWithinBudget {
            failures.append(
                "loaded total \(loadedTotalBytes) > " +
                    "\(maximumAllowedLoadedTotalBytes) bytes"
            )
        }
        if !peakWithinBudget {
            failures.append(
                "peak \(peakBytes) > \(maximumAllowedPeakBytes) bytes"
            )
        }
        if !postUnloadWithinBudget {
            failures.append(
                "post-unload total \(postUnloadTotalBytes) > " +
                    "\(maximumAllowedPostUnloadTotalBytes) bytes"
            )
        }
        if !allocatorCacheWithinLimit {
            failures.append(
                "allocator cache \(observedMaximumCacheBytes) > " +
                    "configured limit \(configuredCacheLimitBytes) + " +
                    "tolerance \(allocatorCacheToleranceBytes) bytes"
            )
        }
        return failures.joined(separator: "; ")
    }
}
