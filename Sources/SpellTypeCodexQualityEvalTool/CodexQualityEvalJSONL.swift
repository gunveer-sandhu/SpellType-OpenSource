import CryptoKit
import Foundation
import SpellTypeInferenceContracts
import SpellTypeModel

struct CodexQualityEvalJSONLModelSource: Codable, Equatable {
    let kind: String
    let directory: String?
    let configurationFacts:
        CodexQualityEvalJSONLModelConfigurationFacts?
}

struct CodexQualityEvalJSONLModelConfigurationFacts: Codable, Equatable {
    let modelType: String
    let architectures: [String]
    let quantizationBits: Int?
    let quantizationGroupSize: Int?
    let quantizationMode: String?
}

enum CodexQualityEvalExecutableIdentity {
    static func sha256() throws -> String {
        guard let executableURL = Bundle.main.executableURL else {
            throw CodexQualityEvalExecutableIdentityError.missingExecutable
        }
        let handle = try FileHandle(forReadingFrom: executableURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 4 * 1_024 * 1_024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map {
            String(format: "%02x", $0)
        }.joined()
    }
}

enum CodexQualityEvalJSONLRunner {
    static func run(
        inputURL: URL,
        maxGenerationTokens: Int,
        modelSource: CodexQualityEvalJSONLModelSource,
        qualityEvalExecutableSHA256: String,
        engine: InferenceEngine
    ) async throws -> CodexQualityEvalJSONLReport {
        let input = try loadInput(from: inputURL)

        let loadStartedAt = ProcessInfo.processInfo.systemUptime
        await engine.load()
        let loadLatencyMilliseconds = milliseconds(since: loadStartedAt)
        guard await engine.ready else {
            throw CodexQualityEvalJSONLError.modelUnavailable(
                await engine.lastLoadFailureDescription ??
                    "model did not become ready"
            )
        }
        guard let modelReleaseDescriptor =
                await engine.loadedModelReleaseDescriptor else {
            throw CodexQualityEvalJSONLError.modelUnavailable(
                "loaded model did not expose immutable release provenance"
            )
        }

        var results: [CodexQualityEvalJSONLCaseResult] = []
        results.reserveCapacity(input.cases.count)
        for (index, evalCase) in input.cases.enumerated() {
            let executionStartedAt = ProcessInfo.processInfo.systemUptime
            let result = await engine.executeRaw(
                request: InferenceExecutionRequest(
                    text: evalCase.prompt,
                    requiredTextSuffix: evalCase.promptUserDraft,
                    sampling: InferenceSamplingConfiguration(
                        maxGenerationTokens: maxGenerationTokens,
                        tokenSelectionStrategy: .deterministicArgmax
                    ),
                    cacheScope: InferenceCacheScope(
                        "codex-quality-eval.jsonl.\(index).\(evalCase.id)"
                    ),
                    evidenceCollectionMode: .qualityEvaluation
                )
            )
            let wallLatencyMilliseconds = milliseconds(
                since: executionStartedAt
            )
            guard result.modelReleaseDescriptor?.identity ==
                    modelReleaseDescriptor.identity else {
                throw CodexQualityEvalJSONLError.modelProvenanceChanged(
                    caseID: evalCase.id,
                    expected: modelReleaseDescriptor.identity,
                    actual: result.modelReleaseDescriptor?.identity ?? "missing"
                )
            }

            let continuation = result.continuation ?? ""
            let score = score(
                continuation: continuation,
                acceptableCompletions: evalCase.acceptableTargets
            )
            results.append(CodexQualityEvalJSONLCaseResult(
                orderIndex: index,
                inputLineNumber: evalCase.inputLineNumber,
                id: evalCase.id,
                sourceId: evalCase.sourceId,
                familyId: evalCase.familyId,
                mode: evalCase.mode,
                writingKind: evalCase.writingKind,
                expectation: evalCase.expectation,
                completion: evalCase.completion,
                acceptableCompletions: evalCase.acceptableTargets,
                status: result.status.rawValue,
                reason: result.reason,
                continuation: continuation,
                rawContinuation: result.rawContinuation,
                compatibleWithAcceptableCompletion: score.passes,
                bestMatchedTarget: score.target,
                bestMatchedCharacters: score.matchedCharacters,
                bestMatchedRatio: score.matchedRatio,
                wallLatencyMilliseconds: rounded(wallLatencyMilliseconds),
                promptCharacterCount: evalCase.prompt.count,
                promptUTF8ByteCount: evalCase.prompt.utf8.count,
                promptUserDraftCharacterCount:
                    evalCase.promptUserDraft.count,
                tokenDistributionFacts: result.tokenDistributionFacts.map(
                    CodexQualityEvalJSONLTokenDistributionFacts.init
                ),
                tokenHealing: result.tokenHealing.map(
                    CodexQualityEvalJSONLTokenHealingFacts.init
                ),
                promptCapacityFacts: result.promptCapacityFacts.map(
                    CodexQualityEvalJSONLPromptCapacityFacts.init
                ),
                cacheFacts: result.cacheFacts.map(
                    CodexQualityEvalJSONLCacheFacts.init
                ),
                timingFacts: result.timingFacts.map(
                    CodexQualityEvalJSONLTimingFacts.init
                ),
                modelReleaseIdentity:
                    result.modelReleaseDescriptor?.identity
            ))
        }

        return CodexQualityEvalJSONLReport(
            schemaVersion: 1,
            qualityEvalExecutableSHA256:
                qualityEvalExecutableSHA256,
            inputPath: inputURL.standardizedFileURL.path,
            inputSHA256: input.sha256,
            modelSource: modelSource,
            modelCacheNamespaceID:
                modelReleaseDescriptor.cacheNamespaceID,
            modelRuntimeIdentity: modelReleaseDescriptor.identity,
            modelReleaseDescriptor: modelReleaseDescriptor,
            decodingStrategy:
                InferenceTokenSelectionStrategy
                    .deterministicArgmax.rawValue,
            maxGenerationTokens: maxGenerationTokens,
            modelLoadLatencyMilliseconds:
                rounded(loadLatencyMilliseconds),
            cases: results,
            summary: CodexQualityEvalJSONLSummary(results: results)
        )
    }

    private struct LoadedInput {
        let sha256: String
        let cases: [CompiledCase]
    }

    private struct CompiledCase: Decodable {
        let schemaVersion: Int
        let id: String
        let sourceId: String
        let familyId: String?
        let mode: String
        let expectation: String
        let prompt: String
        let completion: String
        let acceptableCompletions: [String]?
        let writingKind: String
        let promptPrefix: String
        let promptUserDraft: String
        let userDraft: String
        var inputLineNumber = 0

        var acceptableTargets: [String] {
            var seen = Set<String>()
            return ([completion] + (acceptableCompletions ?? [])).filter {
                seen.insert($0).inserted
            }
        }

        private enum CodingKeys: String, CodingKey {
            case schemaVersion
            case id
            case sourceId
            case familyId
            case mode
            case expectation
            case prompt
            case completion
            case acceptableCompletions
            case writingKind
            case promptPrefix
            case promptUserDraft
            case userDraft
        }
    }

    private static func loadInput(from inputURL: URL) throws -> LoadedInput {
        let standardizedURL = inputURL.standardizedFileURL
        let data = try Data(contentsOf: standardizedURL, options: [.mappedIfSafe])
        guard let sourceText = String(data: data, encoding: .utf8) else {
            throw CodexQualityEvalJSONLError.invalidInput(
                path: standardizedURL.path,
                lineNumber: nil,
                reason: "file was not valid UTF-8"
            )
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var cases: [CompiledCase] = []
        var seenIDs = Set<String>()
        let sourceLines = sourceText.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )
        for (offset, rawLine) in sourceLines.enumerated() {
            let lineNumber = offset + 1
            let line = rawLine.last == "\r"
                ? rawLine.dropLast()
                : rawLine[...]
            guard line.contains(where: { !$0.isWhitespace }) else {
                continue
            }
            do {
                var evalCase = try decoder.decode(
                    CompiledCase.self,
                    from: Data(line.utf8)
                )
                try validate(
                    evalCase,
                    seenIDs: &seenIDs
                )
                evalCase.inputLineNumber = lineNumber
                cases.append(evalCase)
            } catch {
                throw CodexQualityEvalJSONLError.invalidInput(
                    path: standardizedURL.path,
                    lineNumber: lineNumber,
                    reason: errorReason(error)
                )
            }
        }
        guard !cases.isEmpty else {
            throw CodexQualityEvalJSONLError.invalidInput(
                path: standardizedURL.path,
                lineNumber: nil,
                reason: "file contained no cases"
            )
        }
        return LoadedInput(
            sha256: SHA256.hash(data: data).map {
                String(format: "%02x", $0)
            }.joined(),
            cases: cases
        )
    }

    private static func errorReason(_ error: Error) -> String {
        if let error = error as? CodexQualityEvalJSONLError,
           let description = error.errorDescription {
            return description
        }
        switch error {
        case DecodingError.keyNotFound(let key, let context):
            return "missing required field '\(key.stringValue)': " +
                context.debugDescription
        case DecodingError.typeMismatch(let type, let context):
            return "invalid \(type) value: \(context.debugDescription)"
        case DecodingError.valueNotFound(let type, let context):
            return "missing \(type) value: \(context.debugDescription)"
        case DecodingError.dataCorrupted(let context):
            return "invalid JSON value: \(context.debugDescription)"
        default:
            return String(describing: error)
        }
    }

    private static func validate(
        _ evalCase: CompiledCase,
        seenIDs: inout Set<String>
    ) throws {
        guard evalCase.schemaVersion == 1 else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "schema_version must be 1"
            )
        }
        guard !evalCase.id.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "id must be nonempty"
            )
        }
        guard seenIDs.insert(evalCase.id).inserted else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "duplicate id '\(evalCase.id)'"
            )
        }
        guard !evalCase.sourceId.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "source_id must be nonempty"
            )
        }
        if let familyID = evalCase.familyId {
            guard !familyID.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty else {
                throw CodexQualityEvalJSONLError.invalidCase(
                    "family_id must be nonempty when present"
                )
            }
        }
        guard evalCase.expectation == "suggest" else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "expectation must be 'suggest'"
            )
        }
        let validModeAndWritingKind =
            (evalCase.mode == "plain" &&
                evalCase.writingKind == "plain_text") ||
            (evalCase.mode == "chat" &&
                evalCase.writingKind == "chat") ||
            (evalCase.mode == "email" &&
                evalCase.writingKind == "email")
        guard validModeAndWritingKind else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "mode and writing_kind did not describe a compiled production writing contract"
            )
        }
        guard !evalCase.prompt.isEmpty else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "prompt must be nonempty"
            )
        }
        guard !evalCase.completion.isEmpty else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "completion must be nonempty"
            )
        }
        guard evalCase.prompt.utf8.elementsEqual(
            (evalCase.promptPrefix + evalCase.promptUserDraft).utf8
        ) else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "prompt did not exactly equal prompt_prefix + prompt_user_draft"
            )
        }
        let allCompletionTargets =
            [evalCase.completion] + (evalCase.acceptableCompletions ?? [])
        guard !evalCase.prompt.contains("<|endoftext|>"),
              allCompletionTargets.allSatisfy({
                  !$0.isEmpty && !$0.contains("<|endoftext|>")
              }) else {
            throw CodexQualityEvalJSONLError.invalidCase(
                "prompt and completion targets must be nonempty and must not contain EOS text"
            )
        }
        if let acceptableCompletions = evalCase.acceptableCompletions {
            guard acceptableCompletions.contains(where: {
                $0.utf8.elementsEqual(evalCase.completion.utf8)
            }) else {
                throw CodexQualityEvalJSONLError.invalidCase(
                    "acceptable_completions must include completion exactly"
                )
            }
        }
        _ = evalCase.userDraft
    }

    private struct Score {
        let target: String
        let passes: Bool
        let matchedCharacters: Int
        let matchedRatio: Double
    }

    private static func score(
        continuation: String,
        acceptableCompletions: [String]
    ) -> Score {
        precondition(!acceptableCompletions.isEmpty)
        return acceptableCompletions.map { target in
            let matchedCharacters = commonPrefixCharacterCount(
                continuation,
                target
            )
            return Score(
                target: target,
                passes: !continuation.isEmpty &&
                    (target.hasPrefix(continuation) ||
                        continuation.hasPrefix(target)),
                matchedCharacters: matchedCharacters,
                matchedRatio: min(
                    1,
                    Double(matchedCharacters) / Double(target.count)
                )
            )
        }.max { lhs, rhs in
            if lhs.passes != rhs.passes {
                return !lhs.passes && rhs.passes
            }
            if lhs.matchedRatio != rhs.matchedRatio {
                return lhs.matchedRatio < rhs.matchedRatio
            }
            return lhs.matchedCharacters < rhs.matchedCharacters
        }!
    }

    private static func commonPrefixCharacterCount(
        _ lhs: String,
        _ rhs: String
    ) -> Int {
        var count = 0
        var left = lhs.makeIterator()
        var right = rhs.makeIterator()
        while let leftCharacter = left.next(),
              let rightCharacter = right.next(),
              leftCharacter == rightCharacter {
            count += 1
        }
        return count
    }

    private static func milliseconds(since start: TimeInterval) -> Double {
        (ProcessInfo.processInfo.systemUptime - start) * 1_000
    }

    fileprivate static func rounded(_ value: Double) -> Double {
        CodexQualityEvalScoring.rounded(value, places: 3)
    }

    fileprivate static func rounded(_ value: Double?) -> Double? {
        value.map(rounded)
    }
}

struct CodexQualityEvalJSONLVisibleTokenFact: Codable, Equatable {
    let sampledTokenIndex: Int
    let selectedTokenId: Int?
    let text: String
    let utf8Offset: Int
    let utf8Length: Int
    let rawValidVocabularyTokenProbability: Float?
    let rawValidVocabularyTokenLogProbability: Float?
    let rawValidVocabularyEntropyNats: Float?
    let rawValidVocabularySelectedTokenRank: Int?
    let rawValidVocabularySelectedToTopLogitDelta: Float?
    let rawValidVocabularyTop1ToTop2LogitMargin: Float?
    let healingCompatibleRawProbabilityMass: Float?
    let selectionDomainTokenProbability: Float?
    let selectionDomainTokenLogProbability: Float?
    let selectionDomainEntropyNats: Float?
    let selectionWasConstrainedByTokenHealing: Bool
    let rawModelValidGenerationVocabularyProbabilityMass: Float?
    let rawModelNonTokenOutputProbabilityMass: Float?
    let rawModelPadTokenProbability: Float?
    let modelOutputVocabularySize: Int?
    let validGenerationVocabularySize: Int?
    let excludedPadTokenId: Int?
    let generationVocabularyMaskWasApplied: Bool

    init(_ fact: InferenceVisibleTokenFact) {
        sampledTokenIndex = fact.sampledTokenIndex
        selectedTokenId = fact.selectedTokenId
        text = fact.text
        utf8Offset = fact.utf8Offset
        utf8Length = fact.utf8Length
        rawValidVocabularyTokenProbability =
            fact.rawValidVocabularyTokenProbability
        rawValidVocabularyTokenLogProbability =
            fact.rawValidVocabularyTokenLogProbability
        rawValidVocabularyEntropyNats =
            fact.rawValidVocabularyEntropyNats
        rawValidVocabularySelectedTokenRank =
            fact.rawValidVocabularySelectedTokenRank
        rawValidVocabularySelectedToTopLogitDelta =
            fact.rawValidVocabularySelectedToTopLogitDelta
        rawValidVocabularyTop1ToTop2LogitMargin =
            fact.rawValidVocabularyTop1ToTop2LogitMargin
        healingCompatibleRawProbabilityMass =
            fact.healingCompatibleRawProbabilityMass
        selectionDomainTokenProbability =
            fact.selectionDomainTokenProbability
        selectionDomainTokenLogProbability =
            fact.selectionDomainTokenLogProbability
        selectionDomainEntropyNats =
            fact.selectionDomainEntropyNats
        selectionWasConstrainedByTokenHealing =
            fact.selectionWasConstrainedByTokenHealing
        rawModelValidGenerationVocabularyProbabilityMass =
            fact.rawModelValidGenerationVocabularyProbabilityMass
        rawModelNonTokenOutputProbabilityMass =
            fact.rawModelNonTokenOutputProbabilityMass
        rawModelPadTokenProbability = fact.rawModelPadTokenProbability
        modelOutputVocabularySize = fact.modelOutputVocabularySize
        validGenerationVocabularySize = fact.validGenerationVocabularySize
        excludedPadTokenId = fact.excludedPadTokenId
        generationVocabularyMaskWasApplied =
            fact.generationVocabularyMaskWasApplied
    }
}

struct CodexQualityEvalJSONLTokenDistributionFacts: Codable, Equatable {
    let selectionMethod: String
    let rawValidVocabularyMeanTokenProbability: Float?
    let rawValidVocabularyMeanTokenLogProbability: Float?
    let rawValidVocabularyPivotTokenProbability: Float?
    let rawValidVocabularyMinimumTokenProbability: Float?
    let rawValidVocabularyMeanEntropyNats: Float?
    let rawValidVocabularyPivotEntropyNats: Float?
    let rawValidVocabularyMaximumEntropyNats: Float?
    let rawValidVocabularyMaximumSelectedTokenRank: Int?
    let rawValidVocabularyMeanTop1ToTop2LogitMargin: Float?
    let rawValidVocabularyPivotTop1ToTop2LogitMargin: Float?
    let healingCompatibleMeanRawProbabilityMass: Float?
    let healingCompatiblePivotRawProbabilityMass: Float?
    let selectionDomainMeanTokenProbability: Float?
    let rawModelMeanNonTokenOutputProbabilityMass: Float?
    let rawModelMeanPadTokenProbability: Float?
    let generationVocabularyMaskWasAppliedToAllSamples: Bool
    let generationVocabularyFailureCount: Int
    let modelOutputVocabularySize: Int?
    let validGenerationVocabularySize: Int?
    let excludedPadTokenId: Int?
    let generatedTokenCount: Int
    let healingSkippedTokenCount: Int
    let healingVisibleConstrainedTokenCount: Int
    let sampledTokenCount: Int
    let requestedVisibleTokenBudget: Int?
    let replayHeadroomTokenLimit: Int
    let nonReplaySampledTokenCount: Int
    let returnedVisibleTokenCount: Int
    let generationTermination: String?
    let visibleTokenFacts: [CodexQualityEvalJSONLVisibleTokenFact]

    init(_ facts: InferenceTokenDistributionFacts) {
        selectionMethod = facts.selectionMethod.rawValue
        rawValidVocabularyMeanTokenProbability =
            facts.rawValidVocabularyMeanTokenProbability
        rawValidVocabularyMeanTokenLogProbability =
            facts.rawValidVocabularyMeanTokenLogProbability
        rawValidVocabularyPivotTokenProbability =
            facts.rawValidVocabularyPivotTokenProbability
        rawValidVocabularyMinimumTokenProbability =
            facts.rawValidVocabularyMinimumTokenProbability
        rawValidVocabularyMeanEntropyNats =
            facts.rawValidVocabularyMeanEntropyNats
        rawValidVocabularyPivotEntropyNats =
            facts.rawValidVocabularyPivotEntropyNats
        rawValidVocabularyMaximumEntropyNats =
            facts.rawValidVocabularyMaximumEntropyNats
        rawValidVocabularyMaximumSelectedTokenRank =
            facts.rawValidVocabularyMaximumSelectedTokenRank
        rawValidVocabularyMeanTop1ToTop2LogitMargin =
            facts.rawValidVocabularyMeanTop1ToTop2LogitMargin
        rawValidVocabularyPivotTop1ToTop2LogitMargin =
            facts.rawValidVocabularyPivotTop1ToTop2LogitMargin
        healingCompatibleMeanRawProbabilityMass =
            facts.healingCompatibleMeanRawProbabilityMass
        healingCompatiblePivotRawProbabilityMass =
            facts.healingCompatiblePivotRawProbabilityMass
        selectionDomainMeanTokenProbability =
            facts.selectionDomainMeanTokenProbability
        rawModelMeanNonTokenOutputProbabilityMass =
            facts.rawModelMeanNonTokenOutputProbabilityMass
        rawModelMeanPadTokenProbability =
            facts.rawModelMeanPadTokenProbability
        generationVocabularyMaskWasAppliedToAllSamples =
            facts.generationVocabularyMaskWasAppliedToAllSamples
        generationVocabularyFailureCount =
            facts.generationVocabularyFailureCount
        modelOutputVocabularySize = facts.modelOutputVocabularySize
        validGenerationVocabularySize =
            facts.validGenerationVocabularySize
        excludedPadTokenId = facts.excludedPadTokenId
        generatedTokenCount = facts.generatedTokenCount
        healingSkippedTokenCount = facts.healingSkippedTokenCount
        healingVisibleConstrainedTokenCount =
            facts.healingVisibleConstrainedTokenCount
        sampledTokenCount = facts.sampledTokenCount
        requestedVisibleTokenBudget = facts.requestedVisibleTokenBudget
        replayHeadroomTokenLimit = facts.replayHeadroomTokenLimit
        nonReplaySampledTokenCount = facts.nonReplaySampledTokenCount
        returnedVisibleTokenCount = facts.returnedVisibleTokenCount
        generationTermination = facts.generationTermination?.rawValue
        visibleTokenFacts = facts.visibleTokenFacts.map(
            CodexQualityEvalJSONLVisibleTokenFact.init
        )
    }
}

struct CodexQualityEvalJSONLTokenHealingFacts: Codable, Equatable {
    let mode: String
    let decodedPrefix: String?
    let visiblePrefix: String?
    let rawPrefix: String?
    let rolledBackTokens: Int
    let retainedPromptTokens: Int
    let syntheticAnchorTokenCount: Int
    let pureReplayTokenCount: Int
    let visibleConstrainedTokenCount: Int

    init(_ facts: InferenceTokenHealingMetadata) {
        mode = facts.mode
        decodedPrefix = facts.decodedPrefix
        visiblePrefix = facts.visiblePrefix
        rawPrefix = facts.rawPrefix
        rolledBackTokens = facts.rolledBackTokens
        retainedPromptTokens = facts.retainedPromptTokens
        syntheticAnchorTokenCount = facts.syntheticAnchorTokenCount
        pureReplayTokenCount = facts.pureReplayTokenCount
        visibleConstrainedTokenCount = facts.visibleConstrainedTokenCount
    }
}

enum CodexQualityEvalJSONLPromptCapacityFacts: Codable, Equatable {
    case selected(
        submittedPromptTokenCount: Int?,
        capacitySource: String,
        selectedVariantTokenCount: Int,
        modelPromptTokenCount: Int,
        reservedGenerationTokenCount: Int,
        maximumContextTokenCount: Int,
        rejectedLargerVariantCount: Int
    )
    case rejected(
        submittedPromptTokenCount: Int?,
        submittedPromptExceededPreTokenizationByteCeiling: Bool,
        authorizedVariantCount: Int,
        tokenizedVariantCount: Int,
        preTokenizationRejectedVariantCount: Int,
        smallestMeasuredModelPromptTokenCount: Int?,
        largestReservedGenerationTokenCount: Int?,
        maximumContextTokenCount: Int
    )

    init(_ facts: InferencePromptCapacityFacts) {
        switch facts {
        case .selected(let selection):
            self = .selected(
                submittedPromptTokenCount:
                    selection.submittedPromptTokenCount,
                capacitySource: selection.capacitySource.rawValue,
                selectedVariantTokenCount:
                    selection.selectedVariantTokenCount,
                modelPromptTokenCount: selection.modelPromptTokenCount,
                reservedGenerationTokenCount:
                    selection.reservedGenerationTokenCount,
                maximumContextTokenCount:
                    selection.maximumContextTokenCount,
                rejectedLargerVariantCount:
                    selection.rejectedLargerVariantCount
            )
        case .rejected(let rejection):
            self = .rejected(
                submittedPromptTokenCount:
                    rejection.submittedPromptTokenCount,
                submittedPromptExceededPreTokenizationByteCeiling:
                    rejection
                        .submittedPromptExceededPreTokenizationByteCeiling,
                authorizedVariantCount: rejection.authorizedVariantCount,
                tokenizedVariantCount: rejection.tokenizedVariantCount,
                preTokenizationRejectedVariantCount:
                    rejection.preTokenizationRejectedVariantCount,
                smallestMeasuredModelPromptTokenCount:
                    rejection.smallestMeasuredModelPromptTokenCount,
                largestReservedGenerationTokenCount:
                    rejection.largestReservedGenerationTokenCount,
                maximumContextTokenCount:
                    rejection.maximumContextTokenCount
            )
        }
    }
}

struct CodexQualityEvalJSONLCacheFacts: Codable, Equatable {
    let promptTokenCount: Int
    let cachedPromptTokenCountBefore: Int
    let commonPrefixTokenCount: Int
    let deltaTokenCount: Int
    let trimmedTokenCount: Int
    let hadCacheBefore: Bool
    let reusedCache: Bool
    let createdFreshCache: Bool
    let droppedOutOfSyncCache: Bool
    let scopeChangedInvalidatedCache: Bool
    let pendingInvalidationConsumed: Bool
    let finalizedCache: Bool

    init(_ facts: InferenceExecutionCacheFacts) {
        promptTokenCount = facts.promptTokenCount
        cachedPromptTokenCountBefore = facts.cachedPromptTokenCountBefore
        commonPrefixTokenCount = facts.commonPrefixTokenCount
        deltaTokenCount = facts.deltaTokenCount
        trimmedTokenCount = facts.trimmedTokenCount
        hadCacheBefore = facts.hadCacheBefore
        reusedCache = facts.reusedCache
        createdFreshCache = facts.createdFreshCache
        droppedOutOfSyncCache = facts.droppedOutOfSyncCache
        scopeChangedInvalidatedCache =
            facts.scopeChangedInvalidatedCache
        pendingInvalidationConsumed =
            facts.pendingInvalidationConsumed
        finalizedCache = facts.finalizedCache
    }
}

struct CodexQualityEvalJSONLTimingFacts: Codable, Equatable {
    let promptPreparationMilliseconds: Double?
    let cachePreparationMilliseconds: Double?
    let iteratorPreparationMilliseconds: Double?
    let generationMilliseconds: Double?
    let cacheFinalizationMilliseconds: Double?
    let totalMilliseconds: Double?
    let modelPromptMilliseconds: Double?
    let modelGenerationMilliseconds: Double?

    init(_ facts: InferenceExecutionTimingFacts) {
        promptPreparationMilliseconds =
            CodexQualityEvalJSONLRunner.rounded(
                facts.promptPreparationMilliseconds
            )
        cachePreparationMilliseconds =
            CodexQualityEvalJSONLRunner.rounded(
                facts.cachePreparationMilliseconds
            )
        iteratorPreparationMilliseconds =
            CodexQualityEvalJSONLRunner.rounded(
                facts.iteratorPreparationMilliseconds
            )
        generationMilliseconds =
            CodexQualityEvalJSONLRunner.rounded(
                facts.generationMilliseconds
            )
        cacheFinalizationMilliseconds =
            CodexQualityEvalJSONLRunner.rounded(
                facts.cacheFinalizationMilliseconds
            )
        totalMilliseconds = CodexQualityEvalJSONLRunner.rounded(
            facts.totalMilliseconds
        )
        modelPromptMilliseconds = CodexQualityEvalJSONLRunner.rounded(
            facts.modelPromptMilliseconds
        )
        modelGenerationMilliseconds = CodexQualityEvalJSONLRunner.rounded(
            facts.modelGenerationMilliseconds
        )
    }
}

struct CodexQualityEvalJSONLCaseResult: Codable, Equatable {
    let orderIndex: Int
    let inputLineNumber: Int
    let id: String
    let sourceId: String
    let familyId: String?
    let mode: String
    let writingKind: String
    let expectation: String
    let completion: String
    let acceptableCompletions: [String]
    let status: String
    let reason: String?
    let continuation: String
    let rawContinuation: String?
    let compatibleWithAcceptableCompletion: Bool
    let bestMatchedTarget: String
    let bestMatchedCharacters: Int
    let bestMatchedRatio: Double
    let wallLatencyMilliseconds: Double
    let promptCharacterCount: Int
    let promptUTF8ByteCount: Int
    let promptUserDraftCharacterCount: Int
    let tokenDistributionFacts:
        CodexQualityEvalJSONLTokenDistributionFacts?
    let tokenHealing: CodexQualityEvalJSONLTokenHealingFacts?
    let promptCapacityFacts: CodexQualityEvalJSONLPromptCapacityFacts?
    let cacheFacts: CodexQualityEvalJSONLCacheFacts?
    let timingFacts: CodexQualityEvalJSONLTimingFacts?
    let modelReleaseIdentity: String?
}

struct CodexQualityEvalJSONLSummary: Codable, Equatable {
    let caseCount: Int
    let successfulCaseCount: Int
    let compatibleCompletionCount: Int
    let emptyContinuationCount: Int
    let generatedTokenCount: Int
    let wallLatencyP50Milliseconds: Double?
    let wallLatencyP90Milliseconds: Double?
    let wallLatencyP95Milliseconds: Double?

    init(results: [CodexQualityEvalJSONLCaseResult]) {
        caseCount = results.count
        successfulCaseCount = results.count { $0.status == "success" }
        compatibleCompletionCount = results.count(
            where: \.compatibleWithAcceptableCompletion
        )
        emptyContinuationCount = results.count {
            $0.continuation.isEmpty
        }
        generatedTokenCount = results.reduce(0) {
            $0 + ($1.tokenDistributionFacts?.generatedTokenCount ?? 0)
        }
        let latencies = results.map(\.wallLatencyMilliseconds).sorted()
        wallLatencyP50Milliseconds = Self.percentile(
            0.50,
            sortedValues: latencies
        )
        wallLatencyP90Milliseconds = Self.percentile(
            0.90,
            sortedValues: latencies
        )
        wallLatencyP95Milliseconds = Self.percentile(
            0.95,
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

struct CodexQualityEvalJSONLReport: Codable, Equatable {
    let schemaVersion: Int
    let qualityEvalExecutableSHA256: String
    let inputPath: String
    let inputSHA256: String
    let modelSource: CodexQualityEvalJSONLModelSource
    let modelCacheNamespaceID: String
    let modelRuntimeIdentity: String
    let modelReleaseDescriptor: ModelReleaseDescriptor
    let decodingStrategy: String
    let maxGenerationTokens: Int
    let modelLoadLatencyMilliseconds: Double
    let cases: [CodexQualityEvalJSONLCaseResult]
    let summary: CodexQualityEvalJSONLSummary
}

private enum CodexQualityEvalExecutableIdentityError: LocalizedError {
    case missingExecutable

    var errorDescription: String? {
        "Quality evaluator executable URL was unavailable."
    }
}

private enum CodexQualityEvalJSONLError: LocalizedError {
    case invalidInput(
        path: String,
        lineNumber: Int?,
        reason: String
    )
    case invalidCase(String)
    case modelUnavailable(String)
    case modelProvenanceChanged(
        caseID: String,
        expected: String,
        actual: String
    )

    var errorDescription: String? {
        switch self {
        case .invalidInput(let path, let lineNumber, let reason):
            let location = lineNumber.map { "\(path):\($0)" } ?? path
            return "invalid compiled evaluation input at \(location): \(reason)"
        case .invalidCase(let reason):
            return reason
        case .modelUnavailable(let reason):
            return "model unavailable: \(reason)"
        case .modelProvenanceChanged(
            let caseID,
            let expected,
            let actual
        ):
            return "model provenance changed during case '\(caseID)' " +
                "(expected \(expected), found \(actual))"
        }
    }
}
