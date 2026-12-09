import Foundation
import SpellTypeInferenceContracts
import SpellTypeModel
@_spi(QualityEvaluation) import SpellTypeProductAdapters
import SpellTypeProductWritingContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

struct CodexQualityEvalIncrementalPlan: Equatable {
    let caseID: String
    let stableSurfaceID: String
    let coldCacheScope: String
    let cachedCacheScope: String
    let coldFinalPrompt: CodexQualityEvalProductionPrompt
    let cachedPrefixPrompts: [CodexQualityEvalProductionPrompt]
}

enum CodexQualityEvalIncrementalBenchmark {
    private static let longDraftCaseID =
        "codex-long-draft-tail-window"
    private static let longDraftFirstCheckpointWordCount = 184
    private static let longDraftFinalWordCount = 216
    private static let expectedCodexMaximumPromptWordCount = 190
    private static let expectedCodexHeadroomWordCount = 24
    private static let longDraftModelComparisonWordCounts = [
        190,
        191,
        215,
        216,
    ]
    private static let headroomAblationWordCounts = [
        0,
        8,
        16,
        24,
        32,
    ]
    private static let headroomAblationAppendCount = 100
    private static let headroomQualityGenerationTokenCount = 5
    private static let headroomQualityFixtureSpecifications: [
        CodexQualityEvalLongDraftQualityFixtureSpecification
    ] = [
        .init(
            caseID: "follow-up-validation-fix",
            targetDraftWordCount: 191
        ),
        .init(
            caseID: "continue-multiline-list",
            targetDraftWordCount: 216
        ),
        .init(
            caseID: "retain-older-pair-when-newest-does-not-fit",
            targetDraftWordCount: 241
        ),
    ]

    static func validateLongDraftProjection() throws
        -> CodexQualityEvalLongDraftProjectionSummary
    {
        try makeLongDraftPlan().summary
    }

    static func runLongDraftAndPrint(
        maxGenerationTokens: Int
    ) async throws {
        let plan = try makeLongDraftPlan()
        let engine = InferenceEngine.shared
        let loadStartedAt = ProcessInfo.processInfo.systemUptime
        await engine.load()
        let loadLatencyMilliseconds =
            (ProcessInfo.processInfo.systemUptime - loadStartedAt) * 1_000
        guard await engine.ready else {
            throw CodexQualityEvalIncrementalError.modelUnavailable(
                await engine.lastLoadFailureDescription ??
                    "installed primary model did not become ready"
            )
        }
        guard let modelReleaseDescriptor =
                await engine.loadedModelReleaseDescriptor else {
            throw CodexQualityEvalIncrementalError.modelUnavailable(
                "loaded model did not expose immutable release provenance"
            )
        }

        let cachedScope =
            "codex-quality-eval.long-draft.cached"
        var coldExecutions: [
            CodexQualityEvalLongDraftModelExecution
        ] = []
        coldExecutions.reserveCapacity(
            plan.selectedModelPrompts.count
        )
        for selected in plan.selectedModelPrompts {
            coldExecutions.append(await executeLongDraftPrompt(
                selected.prompt,
                draftWordCount: selected.draftWordCount,
                cacheScope:
                    "codex-quality-eval.long-draft.cold." +
                        String(selected.draftWordCount),
                maxGenerationTokens: maxGenerationTokens,
                engine: engine
            ))
        }

        // InferenceEngine owns one prompt cache. Keep the selected cached
        // checkpoints contiguous so this sequence measures the preceding
        // checkpoint, not the most recently interleaved cold execution.
        var cachedExecutions: [
            CodexQualityEvalLongDraftModelExecution
        ] = []
        cachedExecutions.reserveCapacity(
            plan.selectedModelPrompts.count
        )
        for selected in plan.selectedModelPrompts {
            cachedExecutions.append(await executeLongDraftPrompt(
                selected.prompt,
                draftWordCount: selected.draftWordCount,
                cacheScope: cachedScope,
                maxGenerationTokens: maxGenerationTokens,
                engine: engine
            ))
        }

        var comparisons: [
            CodexQualityEvalLongDraftModelComparison
        ] = []
        comparisons.reserveCapacity(plan.selectedModelPrompts.count)
        for index in plan.selectedModelPrompts.indices {
            let selected = plan.selectedModelPrompts[index]
            let cold = coldExecutions[index]
            let cached = cachedExecutions[index]
            guard cold.status == "success",
                  cached.status == "success" else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "model comparison at " +
                            String(selected.draftWordCount) +
                            " words did not complete successfully"
                    )
            }
            guard cold.continuation.utf8.elementsEqual(
                    cached.continuation.utf8
                  ) else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "cold and cached continuations diverged at " +
                            String(selected.draftWordCount) +
                            " words"
                    )
            }
            guard cold.sampleBudget?.noSampledLookaheadProven == true,
                  cached.sampleBudget?.noSampledLookaheadProven == true
            else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "sampled-token lookahead was not exactly excluded at " +
                            String(selected.draftWordCount) +
                            " words"
                    )
            }
            let expectedCacheBehavior = expectedCacheBehavior(
                at: selected.draftWordCount,
                facts: cached.cacheFacts
            )
            guard expectedCacheBehavior.matched else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "cached execution did not show " +
                            expectedCacheBehavior.label + " at " +
                            String(selected.draftWordCount) +
                            " words"
                    )
            }
            let identities = [
                cold.modelReleaseIdentity,
                cached.modelReleaseIdentity,
            ]
            guard identities.allSatisfy({
                $0 == modelReleaseDescriptor.identity
            }) else {
                throw CodexQualityEvalIncrementalError
                    .modelProvenanceChanged(
                        expected: modelReleaseDescriptor.identity,
                        actual: identities.compactMap { $0 }.first(where: {
                            $0 != modelReleaseDescriptor.identity
                        }) ?? "missing"
                    )
            }
            comparisons.append(
                CodexQualityEvalLongDraftModelComparison(
                    draftWordCount: selected.draftWordCount,
                    continuationsEqual: true,
                    expectedCachedBehavior:
                        expectedCacheBehavior.label,
                    cachedBehaviorMatched: true,
                    cold: cold,
                    cached: cached
                )
            )
        }

        let headroomQualityPlans = try makeHeadroomQualityPlans()
        let headroomQualityComparisons = try await
            runHeadroomQualityComparisons(
                plans: headroomQualityPlans,
                modelReleaseIdentity:
                    modelReleaseDescriptor.identity,
                engine: engine
            )
        let headroomQualitySummary =
            CodexQualityEvalLongDraftHeadroomQualitySummary(
                comparisons: headroomQualityComparisons
            )
        guard headroomQualitySummary.passed else {
            throw CodexQualityEvalIncrementalError
                .longDraftInvariantFailed(
                    "actual-OLMo H24 long-draft quality regressed " +
                        "against the H0 baseline " +
                        "(compatible " +
                        String(headroomQualitySummary.h0CompatibleCaseCount) +
                        " -> " +
                        String(headroomQualitySummary.h24CompatibleCaseCount) +
                        ", matched characters " +
                        String(
                            headroomQualitySummary
                                .h0MatchedPrefixCharacterCount
                        ) + " -> " +
                        String(
                            headroomQualitySummary
                                .h24MatchedPrefixCharacterCount
                        ) + "; cases " +
                        headroomQualityComparisons.map {
                            $0.caseID + " " +
                                String($0.h0.matchedPrefixCharacters) +
                                "->" +
                                String($0.h24.matchedPrefixCharacters) +
                                " compatible " +
                                String(
                                    $0.h0
                                        .compatibleWithAcceptableContinuation
                                ) + "->" +
                                String(
                                    $0.h24
                                        .compatibleWithAcceptableContinuation
                                )
                        }.joined(separator: ", ") + ")"
                )
        }

        guard let cancellationPrompt =
                headroomQualityPlans.first?.h24Prompt else {
            throw CodexQualityEvalIncrementalError
                .longDraftInvariantFailed(
                    "long-draft cancellation probe has no prompt"
                )
        }
        let cancellationCoverage = await runCancellationCoverage(
            prompt: cancellationPrompt,
            modelReleaseIdentity: modelReleaseDescriptor.identity,
            engine: engine
        )
        guard cancellationCoverage.publicCancellationPathValidated else {
            throw CodexQualityEvalIncrementalError
                .longDraftInvariantFailed(
                    "public ModelRuntime cancellation path did not " +
                        "cancel after proven-prefix delivery and recover " +
                        "with a fresh cache"
                )
        }
        await engine.unload()

        let report = CodexQualityEvalLongDraftReport(
            schemaVersion: 3,
            caseID: longDraftCaseID,
            modelCacheNamespaceID:
                modelReleaseDescriptor.cacheNamespaceID,
            modelReleaseDescriptor: modelReleaseDescriptor,
            modelRuntimeIdentity: modelReleaseDescriptor.identity,
            decodingStrategy:
                InferenceTokenSelectionStrategy
                    .deterministicArgmax.rawValue,
            maxGenerationTokens: maxGenerationTokens,
            modelLoadLatencyMilliseconds:
                CodexQualityEvalScoring.rounded(
                    loadLatencyMilliseconds,
                    places: 3
                ),
            projection: plan.summary,
            convergenceMatrix: plan.convergenceMatrix,
            checkpoints: plan.checkpoints,
            modelComparisons: comparisons,
            headroomQualityComparisons:
                headroomQualityComparisons,
            headroomQualitySummary:
                headroomQualitySummary,
            cancellationCoverage: cancellationCoverage,
            summary: CodexQualityEvalLongDraftModelSummary(
                comparisons: comparisons
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys,
            .withoutEscapingSlashes,
        ]
        let data = try encoder.encode(report)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
    }

    private static func makeLongDraftPlan() throws
        -> CodexQualityEvalLongDraftPlan
    {
        let convergenceMatrix =
            try validateTailWindowConvergenceMatrix()
        let headroomAblations = try makeHeadroomAblationRows()
        let words = makeLongDraftWords(
            through: longDraftFinalWordCount
        )
        let fixture = CodexQualityEvalCase(
            id: longDraftCaseID,
            coverage: "long-draft-tail-window-headroom",
            previousUserMessage: nil,
            previousAssistantMessage: nil,
            draft: "",
            intendedFullUserPrompt: "continue"
        )
        let writingAdapter = ChatWritingAdapter()
        let productAdapter = CodexChatProductAdapter(
            promptSerializationMeasurer: writingAdapter
        )
        let surfaceID =
            "codex-quality-eval.long-draft"

        var checkpoints: [
            CodexQualityEvalLongDraftCheckpoint
        ] = []
        var selectedModelPrompts: [
            CodexQualityEvalLongDraftSelectedPrompt
        ] = []
        var stablePromptPrefix: String?
        var stableProjectionConstraints:
            WritingPromptProjectionConstraints?
        var projectedPromptUserDraft: String?
        var previousExpectedDroppedWordCount = 0
        var actualAdvanceCount = 0

        for draftWordCount in
                longDraftFirstCheckpointWordCount...longDraftFinalWordCount {
            let draft = words.prefix(draftWordCount)
                .joined(separator: " ")
            let production = fixture.productionPrompt(
                draft: draft,
                surfaceID: surfaceID,
                revisionId: UInt64(draftWordCount),
                productAdapter: productAdapter,
                writingAdapter: writingAdapter
            )
            guard production.userDraft.utf8.elementsEqual(
                    draft.utf8
                  ),
                  isExactSuffix(
                    production.promptUserDraft,
                    of: draft
                  ),
                  production.hasExactPromptSerialization else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "production prompt lost exact draft truth at " +
                            String(draftWordCount) + " words"
                    )
            }

            let promptPrefix: String
            let projectionConstraints:
                WritingPromptProjectionConstraints
            let projection: WritingPromptProjection
            if let priorPromptPrefix = stablePromptPrefix,
               let priorConstraints = stableProjectionConstraints,
               let priorPromptUserDraft = projectedPromptUserDraft {
                guard production.promptPrefix.utf8.elementsEqual(
                        priorPromptPrefix.utf8
                      ),
                      production.promptProjectionConstraints ==
                        priorConstraints else {
                    throw CodexQualityEvalIncrementalError
                        .longDraftInvariantFailed(
                            "production prompt framing changed at " +
                                String(draftWordCount) + " words"
                        )
                }
                let previousDraft = words
                    .prefix(draftWordCount - 1)
                    .joined(separator: " ")
                let insertedText = String(
                    draft.dropFirst(previousDraft.count)
                )
                guard let nextProjection =
                        priorConstraints.projectPrompt(
                            promptPrefix: priorPromptPrefix,
                            promptUserDraft:
                                priorPromptUserDraft + insertedText,
                            insertedText: insertedText
                        ) else {
                    throw CodexQualityEvalIncrementalError
                        .longDraftInvariantFailed(
                            "writing projection failed at " +
                                String(draftWordCount) + " words"
                        )
                }
                promptPrefix = priorPromptPrefix
                projectionConstraints = priorConstraints
                projection = nextProjection
            } else {
                guard let policy = production
                        .promptProjectionConstraints
                        .tailWindowPolicy,
                      policy.maximumPromptWordCount ==
                        expectedCodexMaximumPromptWordCount,
                      policy.headroomWordCount ==
                        expectedCodexHeadroomWordCount,
                      wordCount(in: production.promptPrefix) == 0 else {
                    throw CodexQualityEvalIncrementalError
                        .longDraftInvariantFailed(
                            "Codex long-draft policy is not " +
                                "190 words with 24 words of headroom"
                        )
                }
                promptPrefix = production.promptPrefix
                projectionConstraints =
                    production.promptProjectionConstraints
                projection = WritingPromptProjection(
                    prompt: production.text,
                    promptUserDraft: production.promptUserDraft,
                    didAdvanceTailWindow: false
                )
                stablePromptPrefix = promptPrefix
                stableProjectionConstraints =
                    projectionConstraints
            }

            guard let policy = projectionConstraints.tailWindowPolicy else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "tail-window policy disappeared at " +
                            String(draftWordCount) + " words"
                    )
            }
            let availableDraftWordCount =
                policy.maximumPromptWordCount -
                    wordCount(in: promptPrefix)
            let overflowWordCount = max(
                0,
                draftWordCount - availableDraftWordCount
            )
            let advancementWordCount =
                min(
                    policy.headroomWordCount,
                    max(0, availableDraftWordCount - 1)
                ) + 1
            let expectedDroppedWordCount =
                overflowWordCount == 0
                ? 0
                : ((overflowWordCount - 1) /
                    advancementWordCount + 1) *
                    advancementWordCount
            let expectedPromptUserDraft = words
                .prefix(draftWordCount)
                .dropFirst(expectedDroppedWordCount)
                .joined(separator: " ")
            let expectedAdvance =
                expectedDroppedWordCount >
                    previousExpectedDroppedWordCount
            guard projection.promptUserDraft.utf8.elementsEqual(
                    expectedPromptUserDraft.utf8
                  ),
                  production.promptUserDraft.utf8.elementsEqual(
                    expectedPromptUserDraft.utf8
                  ),
                  production.text.utf8.elementsEqual(
                    projection.prompt.utf8
                  ),
                  isExactSuffix(
                    projection.promptUserDraft,
                    of: draft
                  ),
                  projection.prompt.utf8.elementsEqual(
                    (promptPrefix + projection.promptUserDraft).utf8
                  ),
                  wordCount(in: projection.prompt) <=
                    policy.maximumPromptWordCount,
                  projection.didAdvanceTailWindow == expectedAdvance,
                  wordCount(in: production.text) <=
                    policy.maximumPromptWordCount else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "tail-window projection mismatch at " +
                            String(draftWordCount) + " words"
                    )
            }
            if projection.didAdvanceTailWindow {
                actualAdvanceCount += 1
            }
            checkpoints.append(
                CodexQualityEvalLongDraftCheckpoint(
                    draftWordCount: draftWordCount,
                    productionPromptUserDraftWordCount:
                        wordCount(in: production.promptUserDraft),
                    projectedPromptUserDraftWordCount:
                        wordCount(in: projection.promptUserDraft),
                    projectedPromptWordCount:
                        wordCount(in: projection.prompt),
                    expectedDroppedDraftWordCount:
                        expectedDroppedWordCount,
                    didAdvanceTailWindow:
                        projection.didAdvanceTailWindow,
                    exactProductionDraftPreserved: true,
                    exactProjectedLiveDraftSuffix: true,
                    exactProductWritingProjectionConvergence: true,
                    withinPromptWordCap: true
                )
            )
            if longDraftModelComparisonWordCounts.contains(
                draftWordCount
            ) {
                selectedModelPrompts.append(
                    CodexQualityEvalLongDraftSelectedPrompt(
                        draftWordCount: draftWordCount,
                        prompt: CodexQualityEvalProductionPrompt(
                            surfaceID: production.surfaceID,
                            revisionId: production.revisionId,
                            text: projection.prompt,
                            promptPrefix: promptPrefix,
                            promptContextFrameID:
                                production.promptContextFrameID,
                            promptCapacityFallback:
                                production.promptCapacityFallback,
                            promptProjectionConstraints:
                                projectionConstraints,
                            promptUserDraft:
                                projection.promptUserDraft,
                            userDraft: production.userDraft,
                            contextTurns: production.contextTurns
                        )
                    )
                )
            }
            projectedPromptUserDraft =
                projection.promptUserDraft
            previousExpectedDroppedWordCount =
                expectedDroppedWordCount
        }

        let oneWordSlidingAdvanceCount = max(
            0,
            longDraftFinalWordCount -
                expectedCodexMaximumPromptWordCount
        )
        let advancementWordCount =
            expectedCodexHeadroomWordCount + 1
        let expectedHeadroomAdvanceCount =
            oneWordSlidingAdvanceCount == 0
            ? 0
            : (oneWordSlidingAdvanceCount +
                advancementWordCount - 1) /
                advancementWordCount
        let substantiallyFewerAdvances =
            actualAdvanceCount * 4 <= oneWordSlidingAdvanceCount
        guard actualAdvanceCount == expectedHeadroomAdvanceCount,
              substantiallyFewerAdvances,
              selectedModelPrompts.map(\.draftWordCount) ==
                longDraftModelComparisonWordCounts else {
            throw CodexQualityEvalIncrementalError
                .longDraftInvariantFailed(
                    "long-draft trace did not retain the bounded " +
                        "advance/model-comparison contract"
                )
        }

        return CodexQualityEvalLongDraftPlan(
            summary: CodexQualityEvalLongDraftProjectionSummary(
                caseID: longDraftCaseID,
                checkpointCount: checkpoints.count,
                firstCheckpointDraftWordCount:
                    longDraftFirstCheckpointWordCount,
                finalDraftWordCount: longDraftFinalWordCount,
                maximumPromptWordCount:
                    expectedCodexMaximumPromptWordCount,
                headroomWordCount:
                    expectedCodexHeadroomWordCount,
                oneWordSlidingAdvanceCount:
                    oneWordSlidingAdvanceCount,
                expectedTailWindowAdvanceCount:
                    expectedHeadroomAdvanceCount,
                actualTailWindowAdvanceCount:
                    actualAdvanceCount,
                substantiallyFewerAdvances:
                    substantiallyFewerAdvances,
                exactLiveDraftSuffixCheckpointCount:
                    checkpoints.count,
                productWritingConvergenceCheckpointCount:
                    checkpoints.count,
                wordCapValidatedCheckpointCount:
                    checkpoints.count,
                convergenceMatrixCaseCount:
                    convergenceMatrix.count,
                convergenceMatrixPassedCaseCount:
                    convergenceMatrix.count,
                selectedModelComparisonWordCounts:
                    longDraftModelComparisonWordCounts,
                headroomAblations: headroomAblations
            ),
            convergenceMatrix: convergenceMatrix,
            checkpoints: checkpoints,
            selectedModelPrompts: selectedModelPrompts
        )
    }

    private static func makeHeadroomAblationRows() throws
        -> [CodexQualityEvalHeadroomAblationRow]
    {
        let seedWordCount =
            expectedCodexMaximumPromptWordCount
        let finalWordCount =
            seedWordCount + headroomAblationAppendCount
        let words = makeLongDraftWords(through: finalWordCount)
        let fixture = CodexQualityEvalCase(
            id: longDraftCaseID + "-headroom-ablation",
            coverage: "long-draft-tail-window-headroom-ablation",
            previousUserMessage: nil,
            previousAssistantMessage: nil,
            draft: "",
            intendedFullUserPrompt: "continue"
        )
        let writingAdapter = ChatWritingAdapter()
        var rows: [CodexQualityEvalHeadroomAblationRow] = []
        rows.reserveCapacity(headroomAblationWordCounts.count)

        for headroomWordCount in headroomAblationWordCounts {
            let surfaceID =
                "codex-quality-eval.long-draft.ablation." +
                    String(headroomWordCount)
            let productAdapter = CodexChatProductAdapter(
                promptSerializationMeasurer: writingAdapter,
                evaluationContextWordBudget: 56,
                evaluationMaximumContextCharacters: 336,
                evaluationMaximumContextLines: 5,
                evaluationPromptTailWindowHeadroomWordCount:
                    headroomWordCount
            )
            let seedDraft = words.prefix(seedWordCount)
                .joined(separator: " ")
            let seed = fixture.productionPrompt(
                draft: seedDraft,
                surfaceID: surfaceID,
                revisionId: UInt64(seedWordCount),
                productAdapter: productAdapter,
                writingAdapter: writingAdapter
            )
            guard let policy = seed.promptProjectionConstraints
                    .tailWindowPolicy,
                  policy.maximumPromptWordCount == seedWordCount,
                  policy.headroomWordCount == headroomWordCount,
                  seed.promptPrefix.isEmpty,
                  seed.promptUserDraft.utf8.elementsEqual(
                    seedDraft.utf8
                  ) else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "headroom ablation seed diverged for H=" +
                            String(headroomWordCount)
                    )
            }

            var projectedPromptUserDraft =
                seed.promptUserDraft
            var previousDroppedWordCount = 0
            var advanceCount = 0
            var retainedWordCounts: [Int] = []
            retainedWordCounts.reserveCapacity(
                headroomAblationAppendCount
            )
            let effectiveHeadroomWordCount = min(
                headroomWordCount,
                max(0, seedWordCount - 1)
            )
            let advancementWordCount =
                effectiveHeadroomWordCount + 1

            for draftWordCount in
                    (seedWordCount + 1)...finalWordCount {
                let fullDraft = words.prefix(draftWordCount)
                    .joined(separator: " ")
                let previousFullDraft = words
                    .prefix(draftWordCount - 1)
                    .joined(separator: " ")
                let insertedText = String(
                    fullDraft.dropFirst(previousFullDraft.count)
                )
                let production = fixture.productionPrompt(
                    draft: fullDraft,
                    surfaceID: surfaceID,
                    revisionId: UInt64(draftWordCount),
                    productAdapter: productAdapter,
                    writingAdapter: writingAdapter
                )
                guard production.promptPrefix.utf8.elementsEqual(
                        seed.promptPrefix.utf8
                      ),
                      production.promptProjectionConstraints ==
                        seed.promptProjectionConstraints,
                      production.userDraft.utf8.elementsEqual(
                        fullDraft.utf8
                      ),
                      production.hasExactPromptSerialization,
                      isExactSuffix(
                        production.promptUserDraft,
                        of: fullDraft
                      ),
                      wordCount(in: production.text) <=
                        seedWordCount,
                      let projected = seed
                        .promptProjectionConstraints
                        .projectPrompt(
                            promptPrefix: seed.promptPrefix,
                            promptUserDraft:
                                projectedPromptUserDraft +
                                    insertedText,
                            insertedText: insertedText
                        ) else {
                    throw CodexQualityEvalIncrementalError
                        .longDraftInvariantFailed(
                            "headroom ablation projection failed for H=" +
                                String(headroomWordCount) + " at " +
                                String(draftWordCount) + " words"
                        )
                }

                let overflowWordCount =
                    draftWordCount - seedWordCount
                let expectedDroppedWordCount =
                    ((overflowWordCount - 1) /
                        advancementWordCount + 1) *
                        advancementWordCount
                let expectedPromptUserDraft = words
                    .prefix(draftWordCount)
                    .dropFirst(expectedDroppedWordCount)
                    .joined(separator: " ")
                let expectedAdvance =
                    expectedDroppedWordCount >
                        previousDroppedWordCount
                guard projected.promptUserDraft.utf8.elementsEqual(
                        expectedPromptUserDraft.utf8
                      ),
                      production.promptUserDraft.utf8.elementsEqual(
                        expectedPromptUserDraft.utf8
                      ),
                      projected.prompt.utf8.elementsEqual(
                        production.text.utf8
                      ),
                      projected.didAdvanceTailWindow ==
                        expectedAdvance,
                      isExactSuffix(
                        projected.promptUserDraft,
                        of: fullDraft
                      ),
                      wordCount(in: projected.prompt) <=
                        seedWordCount else {
                    throw CodexQualityEvalIncrementalError
                        .longDraftInvariantFailed(
                            "headroom ablation product/writing " +
                                "convergence failed for H=" +
                                String(headroomWordCount) + " at " +
                                String(draftWordCount) + " words"
                        )
                }
                if projected.didAdvanceTailWindow {
                    advanceCount += 1
                }
                retainedWordCounts.append(
                    wordCount(in: projected.promptUserDraft)
                )
                projectedPromptUserDraft =
                    projected.promptUserDraft
                previousDroppedWordCount =
                    expectedDroppedWordCount
            }

            let expectedAdvanceCount =
                (headroomAblationAppendCount +
                    advancementWordCount - 1) /
                    advancementWordCount
            guard advanceCount == expectedAdvanceCount,
                  retainedWordCounts.count ==
                    headroomAblationAppendCount,
                  let minimumRetainedWordCount =
                    retainedWordCounts.min() else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "headroom ablation counts diverged for H=" +
                            String(headroomWordCount)
                    )
            }
            let meanRetainedWordCount =
                Double(retainedWordCounts.reduce(0, +)) /
                    Double(retainedWordCounts.count)
            rows.append(CodexQualityEvalHeadroomAblationRow(
                headroomWordCount: headroomWordCount,
                appendedWordCount: headroomAblationAppendCount,
                tailWindowAdvanceCount: advanceCount,
                minimumRetainedPromptUserDraftWordCount:
                    minimumRetainedWordCount,
                meanRetainedPromptUserDraftWordCount:
                    CodexQualityEvalScoring.rounded(
                        meanRetainedWordCount,
                        places: 3
                    )
            ))
        }

        guard rows.map(\.headroomWordCount) ==
                headroomAblationWordCounts,
              rows.contains(where: {
                $0.headroomWordCount ==
                    expectedCodexHeadroomWordCount
              }),
              zip(rows, rows.dropFirst()).allSatisfy({ pair in
                pair.0.tailWindowAdvanceCount >=
                    pair.1.tailWindowAdvanceCount
              }) else {
            throw CodexQualityEvalIncrementalError
                .longDraftInvariantFailed(
                    "headroom ablation ordering is not monotonic"
                )
        }
        return rows
    }

    private static func makeLongDraftWords(
        through count: Int
    ) -> [String] {
        guard count > 0 else { return [] }
        var words = (1...count).map {
            String(format: "draft%03d", $0)
        }
        // Tail-window reanchors at 191 and 216 words begin at words 26 and
        // 51. Distinct first bytes make a zero-token common prefix explicit,
        // so the model run can distinguish a real bucket reanchor from reuse.
        words[0] = "Alpha001"
        if count >= 26 {
            words[25] = "Zulu026"
        }
        if count >= 51 {
            words[50] = "Quantum051"
        }
        return words
    }

    private static func validateTailWindowConvergenceMatrix() throws
        -> [CodexQualityEvalTailWindowConvergenceCaseResult]
    {
        let priorContext = [
            ChatProductContextTurn(
                speakerLabel: "User",
                text: "prior"
            ),
        ]
        let fixtures = [
            CodexQualityEvalTailWindowConvergenceFixture(
                id: "zero-capacity-unicode",
                maximumPromptWordCount: 0,
                headroomWordCount: 0,
                contextTurns: [],
                initialPromptUserDraft: "",
                insertedText: "éclair",
                expectedPromptUserDraft: nil,
                expectedDidAdvanceTailWindow: nil
            ),
            CodexQualityEvalTailWindowConvergenceFixture(
                id: "one-word-capacity-unicode",
                maximumPromptWordCount: 1,
                headroomWordCount: 0,
                contextTurns: [],
                initialPromptUserDraft: "naïve",
                insertedText: " café",
                expectedPromptUserDraft: "café",
                expectedDidAdvanceTailWindow: true
            ),
            CodexQualityEvalTailWindowConvergenceFixture(
                id: "small-capacity-repeated-spaces",
                maximumPromptWordCount: 4,
                headroomWordCount: 0,
                contextTurns: [],
                initialPromptUserDraft:
                    "alpha  βeta   gamma delta",
                insertedText: "  εpsilon",
                expectedPromptUserDraft:
                    "βeta   gamma delta  εpsilon",
                expectedDidAdvanceTailWindow: true
            ),
            CodexQualityEvalTailWindowConvergenceFixture(
                id: "headroom-exceeds-prefix-available-capacity",
                maximumPromptWordCount: 5,
                headroomWordCount: 99,
                contextTurns: priorContext,
                initialPromptUserDraft: "old one",
                insertedText: " νέο",
                expectedPromptUserDraft: "νέο",
                expectedDidAdvanceTailWindow: true
            ),
            CodexQualityEvalTailWindowConvergenceFixture(
                id: "small-capacity-headroom-batch",
                maximumPromptWordCount: 5,
                headroomWordCount: 2,
                contextTurns: [],
                initialPromptUserDraft:
                    "uno dos tres cuatro cinco",
                insertedText: " 六",
                expectedPromptUserDraft: "cuatro cinco 六",
                expectedDidAdvanceTailWindow: true
            ),
            CodexQualityEvalTailWindowConvergenceFixture(
                id: "prefix-consumes-full-capacity",
                maximumPromptWordCount: 3,
                headroomWordCount: 2,
                contextTurns: priorContext,
                initialPromptUserDraft: "",
                insertedText: " tail",
                expectedPromptUserDraft: nil,
                expectedDidAdvanceTailWindow: nil
            ),
            CodexQualityEvalTailWindowConvergenceFixture(
                id: "prefix-exceeds-capacity",
                maximumPromptWordCount: 2,
                headroomWordCount: 2,
                contextTurns: priorContext,
                initialPromptUserDraft: "",
                insertedText: "",
                expectedPromptUserDraft: nil,
                expectedDidAdvanceTailWindow: nil
            ),
        ]

        let writingAdapter = ChatWritingAdapter()
        return try fixtures.map { fixture in
            let productPolicy = ProductPromptTailWindowPolicy(
                maximumPromptWordCount:
                    fixture.maximumPromptWordCount,
                headroomWordCount:
                    fixture.headroomWordCount
            )
            let product = ChatProductWritingContract(
                surfaceID:
                    "codex-quality-eval.matrix." + fixture.id,
                revisionId: 1,
                contextTurns: fixture.contextTurns,
                promptTailWindowPolicy: productPolicy,
                ongoingUserSpeakerLabel: "User",
                userContext: fixture.initialPromptUserDraft,
                userDraft:
                    fixture.initialPromptUserDraft +
                        fixture.insertedText
            )
            let writing = writingAdapter.autocompleteContract(
                from: product
            )
            guard let writingPolicy = writing
                    .promptProjectionConstraints
                    .tailWindowPolicy,
                  writingPolicy.maximumPromptWordCount ==
                    productPolicy.maximumPromptWordCount,
                  writingPolicy.headroomWordCount ==
                    productPolicy.headroomWordCount else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "product/writing tail-window policy diverged for " +
                            fixture.id
                    )
            }
            let projected = writing.promptProjectionConstraints
                .projectPrompt(
                    promptPrefix: writing.promptPrefix,
                    promptUserDraft:
                        writing.promptUserDraft +
                            fixture.insertedText,
                    insertedText: fixture.insertedText
                )
            if let expectedPromptUserDraft =
                    fixture.expectedPromptUserDraft {
                guard let projected,
                      projected.promptUserDraft.utf8.elementsEqual(
                        expectedPromptUserDraft.utf8
                      ),
                      projected.prompt.utf8.elementsEqual(
                        (writing.promptPrefix +
                            expectedPromptUserDraft).utf8
                      ),
                      projected.didAdvanceTailWindow ==
                        fixture.expectedDidAdvanceTailWindow,
                      wordCount(in: projected.prompt) <=
                        writingPolicy.maximumPromptWordCount else {
                    throw CodexQualityEvalIncrementalError
                        .longDraftInvariantFailed(
                            "tail-window convergence mismatch for " +
                                fixture.id
                        )
                }
            } else if projected != nil {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "tail-window projection should fail closed for " +
                            fixture.id
                    )
            }
            return CodexQualityEvalTailWindowConvergenceCaseResult(
                id: fixture.id,
                maximumPromptWordCount:
                    writingPolicy.maximumPromptWordCount,
                headroomWordCount:
                    writingPolicy.headroomWordCount,
                promptPrefixWordCount:
                    wordCount(in: writing.promptPrefix),
                insertedText: fixture.insertedText,
                expectedPromptUserDraft:
                    fixture.expectedPromptUserDraft,
                actualPromptUserDraft:
                    projected?.promptUserDraft,
                projectionAvailable: projected != nil,
                exactPolicyMapping: true,
                exactProjectionMatched: true,
                promptWordCapRespected: projected.map {
                    wordCount(in: $0.prompt) <=
                        writingPolicy.maximumPromptWordCount
                } ?? true
            )
        }
    }

    private static func makeHeadroomQualityPlans() throws -> [
        CodexQualityEvalLongDraftHeadroomQualityPlan
    ] {
        try headroomQualityFixtureSpecifications.map { specification in
            guard let evalCase = CodexQualityEvalCorpus.caseWithID(
                specification.caseID
            ) else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "missing H0/H24 quality fixture " +
                            specification.caseID
                    )
            }
            let baseDraftWordCount = wordCount(in: evalCase.draft)
            guard baseDraftWordCount > 0,
                  specification.targetDraftWordCount >
                    baseDraftWordCount else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "invalid H0/H24 draft length for " +
                            specification.caseID
                    )
            }
            let olderPrefix = makeBoundedOlderDraftPrefix(
                wordCount:
                    specification.targetDraftWordCount -
                        baseDraftWordCount
            )
            let longDraft = olderPrefix + "\n\n" + evalCase.draft
            guard wordCount(in: longDraft) ==
                    specification.targetDraftWordCount else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "H0/H24 draft word count diverged for " +
                            specification.caseID
                    )
            }

            let h0WritingAdapter = ChatWritingAdapter()
            let h0Prompt = evalCase.productionPrompt(
                draft: longDraft,
                surfaceID:
                    "codex-quality-eval.long-draft.quality.h0." +
                        specification.caseID,
                revisionId: 1,
                productAdapter: CodexChatProductAdapter(
                    promptSerializationMeasurer: h0WritingAdapter,
                    evaluationContextWordBudget: 56,
                    evaluationMaximumContextCharacters: 336,
                    evaluationMaximumContextLines: 5,
                    evaluationPromptTailWindowHeadroomWordCount: 0
                ),
                writingAdapter: h0WritingAdapter
            )
            let h24WritingAdapter = ChatWritingAdapter()
            let h24Prompt = evalCase.productionPrompt(
                draft: longDraft,
                surfaceID:
                    "codex-quality-eval.long-draft.quality.h24." +
                        specification.caseID,
                revisionId: 1,
                productAdapter: CodexChatProductAdapter(
                    promptSerializationMeasurer: h24WritingAdapter,
                    evaluationContextWordBudget: 56,
                    evaluationMaximumContextCharacters: 336,
                    evaluationMaximumContextLines: 5,
                    evaluationPromptTailWindowHeadroomWordCount: 24
                ),
                writingAdapter: h24WritingAdapter
            )
            let h0Policy = h0Prompt.promptProjectionConstraints
                .tailWindowPolicy
            let h24Policy = h24Prompt.promptProjectionConstraints
                .tailWindowPolicy
            guard h0Prompt.hasExactPromptSerialization,
                  h24Prompt.hasExactPromptSerialization,
                  h0Policy?.maximumPromptWordCount ==
                    expectedCodexMaximumPromptWordCount,
                  h24Policy?.maximumPromptWordCount ==
                    expectedCodexMaximumPromptWordCount,
                  h0Policy?.headroomWordCount == 0,
                  h24Policy?.headroomWordCount ==
                    expectedCodexHeadroomWordCount,
                  h0Prompt.userDraft.utf8.elementsEqual(
                    longDraft.utf8
                  ),
                  h24Prompt.userDraft.utf8.elementsEqual(
                    longDraft.utf8
                  ),
                  isExactSuffix(h0Prompt.promptUserDraft, of: longDraft),
                  isExactSuffix(h24Prompt.promptUserDraft, of: longDraft),
                  h0Prompt.promptUserDraft.hasSuffix(evalCase.draft),
                  h24Prompt.promptUserDraft.hasSuffix(evalCase.draft),
                  h0Prompt.promptPrefix.utf8.elementsEqual(
                    h24Prompt.promptPrefix.utf8
                  ),
                  h0Prompt.contextTurns == h24Prompt.contextTurns,
                  !h0Prompt.text.utf8.elementsEqual(h24Prompt.text.utf8),
                  wordCount(in: h0Prompt.text) <=
                    expectedCodexMaximumPromptWordCount,
                  wordCount(in: h24Prompt.text) <=
                    expectedCodexMaximumPromptWordCount else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "H0/H24 production prompts did not isolate " +
                            "headroom for " + specification.caseID
                    )
            }
            return CodexQualityEvalLongDraftHeadroomQualityPlan(
                specification: specification,
                evalCase: evalCase,
                longDraft: longDraft,
                h0Prompt: h0Prompt,
                h24Prompt: h24Prompt
            )
        }
    }

    private static func makeBoundedOlderDraftPrefix(
        wordCount: Int
    ) -> String {
        let words = [
            "Earlier", "implementation", "notes", "recorded", "the",
            "verified", "editor", "behavior", "and", "the", "stable",
            "draft", "contract.", "The", "team", "reviewed", "cache",
            "reuse", "latency", "diagnostics", "and", "resource",
            "measurements", "before", "continuing.",
        ]
        return (0..<wordCount).map { words[$0 % words.count] }
            .joined(separator: " ")
    }

    private static func runHeadroomQualityComparisons(
        plans: [CodexQualityEvalLongDraftHeadroomQualityPlan],
        modelReleaseIdentity: String,
        engine: InferenceEngine
    ) async throws -> [
        CodexQualityEvalLongDraftHeadroomQualityComparison
    ] {
        var comparisons: [
            CodexQualityEvalLongDraftHeadroomQualityComparison
        ] = []
        comparisons.reserveCapacity(plans.count)
        for plan in plans {
            let h0Execution = await executeLongDraftPrompt(
                plan.h0Prompt,
                draftWordCount:
                    plan.specification.targetDraftWordCount,
                cacheScope:
                    "codex-quality-eval.long-draft.quality.h0." +
                        plan.specification.caseID,
                maxGenerationTokens:
                    headroomQualityGenerationTokenCount,
                engine: engine
            )
            let h24Execution = await executeLongDraftPrompt(
                plan.h24Prompt,
                draftWordCount:
                    plan.specification.targetDraftWordCount,
                cacheScope:
                    "codex-quality-eval.long-draft.quality.h24." +
                        plan.specification.caseID,
                maxGenerationTokens:
                    headroomQualityGenerationTokenCount,
                engine: engine
            )
            guard h0Execution.status == "success",
                  h24Execution.status == "success",
                  h0Execution.modelReleaseIdentity ==
                    modelReleaseIdentity,
                  h24Execution.modelReleaseIdentity ==
                    modelReleaseIdentity,
                  h0Execution.sampleBudget?
                    .noSampledLookaheadProven == true,
                  h24Execution.sampleBudget?
                    .noSampledLookaheadProven == true else {
                throw CodexQualityEvalIncrementalError
                    .longDraftInvariantFailed(
                        "H0/H24 actual-model execution failed for " +
                            plan.specification.caseID
                    )
            }
            comparisons.append(
                CodexQualityEvalLongDraftHeadroomQualityComparison(
                    caseID: plan.specification.caseID,
                    targetDraftWordCount:
                        plan.specification.targetDraftWordCount,
                    expectedContinuation:
                        plan.evalCase.expectedContinuation,
                    acceptableContinuations:
                        plan.evalCase.acceptableContinuations,
                    h0PromptUserDraftWordCount:
                        wordCount(in: plan.h0Prompt.promptUserDraft),
                    h24PromptUserDraftWordCount:
                        wordCount(in: plan.h24Prompt.promptUserDraft),
                    h0PromptTail: String(
                        plan.h0Prompt.promptUserDraft.suffix(320)
                    ),
                    h24PromptTail: String(
                        plan.h24Prompt.promptUserDraft.suffix(320)
                    ),
                    h0: makeHeadroomQualityExecution(
                        execution: h0Execution,
                        prompt: plan.h0Prompt,
                        evalCase: plan.evalCase
                    ),
                    h24: makeHeadroomQualityExecution(
                        execution: h24Execution,
                        prompt: plan.h24Prompt,
                        evalCase: plan.evalCase
                    )
                )
            )
        }
        return comparisons
    }

    private static func makeHeadroomQualityExecution(
        execution: CodexQualityEvalLongDraftModelExecution,
        prompt: CodexQualityEvalProductionPrompt,
        evalCase: CodexQualityEvalCase
    ) -> CodexQualityEvalLongDraftHeadroomQualityExecution {
        let score = CodexQualityEvalScoring.score(
            continuation: execution.continuation,
            expectedContinuation: evalCase.expectedContinuation,
            contextTurns: prompt.contextTurns,
            precedingText: prompt.promptUserDraft
        )
        let compatibility = CodexQualityEvalScoring.compatibilityScore(
            continuation: execution.continuation,
            acceptableContinuations: evalCase.acceptableContinuations
        )
        return CodexQualityEvalLongDraftHeadroomQualityExecution(
            promptWordCount: execution.promptWordCount,
            promptCharacterCount: execution.promptCharacterCount,
            continuation: execution.continuation,
            compatibleWithAcceptableContinuation:
                compatibility.compatible,
            compatibilityReason: compatibility.compatible
                ? "continuationAndHumanAuthoredTargetArePrefixCompatible"
                : (execution.continuation.isEmpty
                    ? "emptyContinuation"
                    : "notPrefixCompatibleWithAnyHumanAuthoredTarget"),
            bestMatchedAcceptableContinuation:
                compatibility.bestTarget,
            matchedPrefixCharacters: score.matchedPrefixCharacters,
            matchedPrefixRatio: score.matchedPrefixRatio,
            emptyOutput: score.emptyOutput,
            roleLabelLeakage: score.roleLabelLeakage,
            contextEcho: score.contextEcho,
            maximumUnexpectedContextEchoWordCount:
                score.maximumUnexpectedContextEchoWordCount,
            sampleBudget: execution.sampleBudget
        )
    }

    private static func runCancellationCoverage(
        prompt: CodexQualityEvalProductionPrompt,
        modelReleaseIdentity: String,
        engine: InferenceEngine
    ) async -> CodexQualityEvalCancellationCoverage {
        let recorder = CodexQualityEvalCancellationProgressRecorder()
        let cancellationScope =
            "codex-quality-eval.long-draft.cancellation"
        let executionTask = Task {
            await engine.executeRaw(
                request: InferenceExecutionRequest(
                    text: prompt.text,
                    sampling: InferenceSamplingConfiguration(
                        maxGenerationTokens: 32,
                        tokenSelectionStrategy: .deterministicArgmax
                    ),
                    cacheScope: InferenceCacheScope(cancellationScope),
                    evidenceCollectionMode: .runtime
                ),
                onProvenPrefix: { progress in
                    if recorder.record(progress) {
                        withUnsafeCurrentTask { task in
                            task?.cancel()
                        }
                    }
                }
            )
        }
        let cancelledResult = await executionTask.value
        let progress = recorder.snapshot()
        let recovery = await executeLongDraftPrompt(
            prompt,
            draftWordCount: wordCount(in: prompt.userDraft),
            cacheScope: cancellationScope,
            maxGenerationTokens: 1,
            engine: engine
        )
        let recoveryCreatedFreshFinalizedCache =
            recovery.status == "success" &&
                recovery.modelReleaseIdentity == modelReleaseIdentity &&
                recovery.cacheFacts?.hadCacheBefore == false &&
                recovery.cacheFacts?.reusedCache == false &&
                recovery.cacheFacts?.createdFreshCache == true &&
                recovery.cacheFacts?.finalizedCache == true
        let publicCancellationPathValidated =
            cancelledResult.status == .cancelled &&
                cancelledResult.reason ==
                    "taskCancelledDuringGeneration" &&
                cancelledResult.modelReleaseDescriptor?.identity ==
                    modelReleaseIdentity &&
                progress.callbackCount > 0 &&
                progress.maximumSampledTokenCount > 0 &&
                progress.allProgressTerminationsWereNil &&
                recoveryCreatedFreshFinalizedCache
        return CodexQualityEvalCancellationCoverage(
            cancelledStatus: cancelledResult.status.rawValue,
            cancelledReason: cancelledResult.reason,
            provenPrefixCallbackCount: progress.callbackCount,
            maximumProvenPrefixSampledTokenCount:
                progress.maximumSampledTokenCount,
            allProvenPrefixTerminationsWereNil:
                progress.allProgressTerminationsWereNil,
            finalTokenDistributionFactsAvailable:
                cancelledResult.tokenDistributionFacts != nil,
            finalGenerationTermination:
                cancelledResult.tokenDistributionFacts?
                    .generationTermination?.rawValue,
            cancellationSampleRuleProven: false,
            recoveryStatus: recovery.status,
            recoveryCreatedFreshFinalizedCache:
                recoveryCreatedFreshFinalizedCache,
            publicCancellationPathValidated:
                publicCancellationPathValidated,
            unprovenInternalBranches: [
                "producerCancelled sampled-token completion rule",
                "healingReplayLimit",
                "modelTokenLimit",
                "streamEnded",
            ],
            requiredSeam:
                "A focused Model target must expose a deterministic token " +
                "stepper/consumer seam; executeRaw intentionally removes " +
                "completed token facts from cancelled results and does not " +
                "let evaluators set internal termination limits."
        )
    }

    private static func expectedCacheBehavior(
        at draftWordCount: Int,
        facts: CodexQualityEvalIncrementalCacheFacts?
    ) -> (label: String, matched: Bool) {
        guard let facts else {
            return ("missingCacheFacts", false)
        }
        let promptAccountingIsConsistent =
            facts.promptTokenCount ==
                facts.commonPrefixTokenCount + facts.deltaTokenCount
        let completedWithoutCacheFault =
            facts.finalizedCache &&
                !facts.droppedOutOfSyncCache &&
                !facts.pendingInvalidationConsumed
        switch draftWordCount {
        case 190:
            return (
                "initialFreshCacheAfterColdScopeSwitch",
                !facts.hadCacheBefore &&
                    !facts.reusedCache &&
                    facts.createdFreshCache &&
                    facts.scopeChangedInvalidatedCache &&
                    facts.cachedPromptTokenCountBefore == 0 &&
                    facts.commonPrefixTokenCount == 0 &&
                    facts.trimmedTokenCount == 0 &&
                    promptAccountingIsConsistent &&
                    completedWithoutCacheFault
            )
        case 191, 216:
            return (
                "tailWindowBucketReanchor",
                facts.hadCacheBefore &&
                    !facts.reusedCache &&
                    facts.createdFreshCache &&
                    facts.cachedPromptTokenCountBefore > 0 &&
                    facts.commonPrefixTokenCount == 0 &&
                    facts.trimmedTokenCount == 0 &&
                    !facts.scopeChangedInvalidatedCache &&
                    promptAccountingIsConsistent &&
                    completedWithoutCacheFault
            )
        case 215:
            // The 191- and 215-word prompts share the exact retained tail
            // anchor; only 24 later draft words are appended. Reusing the whole
            // preceding prompt is therefore the expected cache behavior. The
            // 75% ratio is an explicit performance floor as well as a guard
            // against a vacuous one-token reuse result.
            let reusedAtLeastThreeQuartersOfCurrentPrompt =
                facts.commonPrefixTokenCount * 4 >=
                    facts.promptTokenCount * 3
            return (
                "completePriorPrefixReuseAtLeast75Percent",
                facts.hadCacheBefore &&
                    facts.reusedCache &&
                    !facts.createdFreshCache &&
                    facts.cachedPromptTokenCountBefore > 0 &&
                    facts.commonPrefixTokenCount ==
                        facts.cachedPromptTokenCountBefore &&
                    facts.trimmedTokenCount == 0 &&
                    !facts.scopeChangedInvalidatedCache &&
                    reusedAtLeastThreeQuartersOfCurrentPrompt &&
                    promptAccountingIsConsistent &&
                    completedWithoutCacheFault
            )
        default:
            return ("unselectedCheckpoint", false)
        }
    }

    private static func executeLongDraftPrompt(
        _ prompt: CodexQualityEvalProductionPrompt,
        draftWordCount: Int,
        cacheScope: String,
        maxGenerationTokens: Int,
        engine: InferenceEngine
    ) async -> CodexQualityEvalLongDraftModelExecution {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let result = await engine.executeRaw(
            request: InferenceExecutionRequest(
                text: prompt.text,
                sampling: InferenceSamplingConfiguration(
                    maxGenerationTokens: maxGenerationTokens,
                    tokenSelectionStrategy: .deterministicArgmax
                ),
                cacheScope: InferenceCacheScope(cacheScope),
                evidenceCollectionMode: .runtime
            )
        )
        let wallLatencyMilliseconds =
            (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
        return CodexQualityEvalLongDraftModelExecution(
            draftWordCount: draftWordCount,
            promptWordCount: wordCount(in: prompt.text),
            promptCharacterCount: prompt.text.count,
            status: result.status.rawValue,
            reason: result.reason,
            continuation: result.continuation ?? "",
            wallLatencyMilliseconds:
                CodexQualityEvalScoring.rounded(
                    wallLatencyMilliseconds,
                    places: 3
                ),
            modelReleaseIdentity:
                result.modelReleaseDescriptor?.identity,
            cacheFacts: result.cacheFacts.map(
                CodexQualityEvalIncrementalCacheFacts.init
            ),
            sampleBudget: result.tokenDistributionFacts.map(
                CodexQualityEvalSampleBudgetFacts.init
            )
        )
    }

    private static func wordCount(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    private static func isExactSuffix(
        _ suffix: String,
        of text: String
    ) -> Bool {
        text.utf8.count >= suffix.utf8.count &&
            text.utf8.suffix(suffix.utf8.count)
                .elementsEqual(suffix.utf8)
    }

    static func makePlan(
        for evalCase: CodexQualityEvalCase
    ) throws -> CodexQualityEvalIncrementalPlan {
        guard !evalCase.draft.isEmpty else {
            throw CodexQualityEvalIncrementalError.emptyDraft(evalCase.id)
        }

        let stableSurfaceID =
            "codex-quality-eval.incremental.\(evalCase.id)"
        let coldWritingAdapter = ChatWritingAdapter()
        let coldPrompt = evalCase.productionPrompt(
            draft: evalCase.draft,
            surfaceID: stableSurfaceID,
            revisionId: 0,
            productAdapter: CodexChatProductAdapter(
                promptSerializationMeasurer: coldWritingAdapter
            ),
            writingAdapter: coldWritingAdapter
        )

        let cachedWritingAdapter = ChatWritingAdapter()
        let cachedProductAdapter = CodexChatProductAdapter(
            promptSerializationMeasurer: cachedWritingAdapter
        )
        var prefixes: [String] = []
        var prefix = ""
        for character in evalCase.draft {
            prefix.append(character)
            prefixes.append(prefix)
        }
        let cachedPrompts = prefixes.enumerated().map { index, prefix in
            evalCase.productionPrompt(
                draft: prefix,
                surfaceID: stableSurfaceID,
                revisionId: UInt64(index + 1),
                productAdapter: cachedProductAdapter,
                writingAdapter: cachedWritingAdapter
            )
        }
        guard coldPrompt.hasExactPromptSerialization,
              cachedPrompts.allSatisfy(
                  \.hasExactPromptSerialization
              ) else {
            throw CodexQualityEvalIncrementalError
                .promptSerializationMismatch(evalCase.id)
        }

        return CodexQualityEvalIncrementalPlan(
            caseID: evalCase.id,
            stableSurfaceID: stableSurfaceID,
            coldCacheScope:
                "codex-quality-eval.incremental.cold.\(evalCase.id)",
            cachedCacheScope:
                "codex-quality-eval.incremental.cached.\(evalCase.id)",
            coldFinalPrompt: coldPrompt,
            cachedPrefixPrompts: cachedPrompts
        )
    }

    static func runAndPrint(
        evalCase: CodexQualityEvalCase,
        maxGenerationTokens: Int
    ) async throws {
        let plan = try makePlan(for: evalCase)
        guard plan.cachedPrefixPrompts.last?.text.utf8.elementsEqual(
            plan.coldFinalPrompt.text.utf8
        ) == true else {
            throw CodexQualityEvalIncrementalError.finalPromptMismatch(
                evalCase.id
            )
        }
        let stablePromptPrefix = plan.coldFinalPrompt.promptPrefix
        guard plan.cachedPrefixPrompts.allSatisfy({
                  $0.promptPrefixMatchesExactly(
                      stablePromptPrefix
                  )
              }) else {
            throw CodexQualityEvalIncrementalError.promptPrefixChurn(
                evalCase.id
            )
        }

        let engine = InferenceEngine.shared
        let loadStartedAt = ProcessInfo.processInfo.systemUptime
        await engine.load()
        let loadLatencyMilliseconds =
            (ProcessInfo.processInfo.systemUptime - loadStartedAt) * 1_000
        guard await engine.ready else {
            throw CodexQualityEvalIncrementalError.modelUnavailable(
                await engine.lastLoadFailureDescription ??
                    "installed primary model did not become ready"
            )
        }
        guard let modelReleaseDescriptor =
                await engine.loadedModelReleaseDescriptor else {
            throw CodexQualityEvalIncrementalError.modelUnavailable(
                "loaded model did not expose immutable release provenance"
            )
        }

        let coldExecution = try await execute(
            prompt: plan.coldFinalPrompt,
            caseID: plan.caseID,
            appendedCharacter: nil,
            cacheScope: plan.coldCacheScope,
            maxGenerationTokens: maxGenerationTokens,
            engine: engine
        )

        var cachedExecutions: [CodexQualityEvalIncrementalExecution] = []
        cachedExecutions.reserveCapacity(plan.cachedPrefixPrompts.count)
        var previousCharacterCount = 0
        for prompt in plan.cachedPrefixPrompts {
            let appendedCharacter = String(
                prompt.promptUserDraft.dropFirst(previousCharacterCount)
            )
            previousCharacterCount = prompt.promptUserDraft.count
            cachedExecutions.append(
                try await execute(
                    prompt: prompt,
                    caseID: plan.caseID,
                    appendedCharacter: appendedCharacter,
                    cacheScope: plan.cachedCacheScope,
                    maxGenerationTokens: maxGenerationTokens,
                    engine: engine
                )
            )
        }
        guard let cachedFinalExecution = cachedExecutions.last else {
            throw CodexQualityEvalIncrementalError.emptyDraft(evalCase.id)
        }
        let executionReleaseIdentities =
            [coldExecution.modelReleaseIdentity] +
                cachedExecutions.map(\.modelReleaseIdentity)
        guard executionReleaseIdentities.allSatisfy({
            $0 == modelReleaseDescriptor.identity
        }) else {
            throw CodexQualityEvalIncrementalError.modelProvenanceChanged(
                expected: modelReleaseDescriptor.identity,
                actual: executionReleaseIdentities
                    .compactMap { $0 }
                    .first(where: {
                        $0 != modelReleaseDescriptor.identity
                    }) ?? "missing"
            )
        }

        let report = CodexQualityEvalIncrementalReport(
            schemaVersion: 4,
            caseID: evalCase.id,
            modelCacheNamespaceID: modelReleaseDescriptor.cacheNamespaceID,
            modelReleaseDescriptor: modelReleaseDescriptor,
            modelRuntimeIdentity: modelReleaseDescriptor.identity,
            decodingStrategy:
                InferenceTokenSelectionStrategy.deterministicArgmax.rawValue,
            maxGenerationTokens: maxGenerationTokens,
            stableSurfaceID: plan.stableSurfaceID,
            coldCacheScope: plan.coldCacheScope,
            cachedCacheScope: plan.cachedCacheScope,
            modelLoadLatencyMilliseconds:
                CodexQualityEvalScoring.rounded(
                    loadLatencyMilliseconds,
                    places: 3
                ),
            finalPromptsEqual:
                plan.cachedPrefixPrompts.last.map {
                    plan.coldFinalPrompt.text.utf8.elementsEqual(
                        $0.text.utf8
                    )
                } ?? false,
            promptPrefixesByteStable: true,
            finalContinuationsEqual:
                coldExecution.continuation ==
                    cachedFinalExecution.continuation,
            coldFinal: coldExecution,
            cachedFinal: cachedFinalExecution,
            cachedPrefixExecutions: cachedExecutions,
            summary: CodexQualityEvalIncrementalSummary(
                coldFinal: coldExecution,
                cachedExecutions: cachedExecutions
            )
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [
            .prettyPrinted,
            .sortedKeys,
            .withoutEscapingSlashes,
        ]
        let data = try encoder.encode(report)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0A]))
    }

    private static func execute(
        prompt: CodexQualityEvalProductionPrompt,
        caseID: String,
        appendedCharacter: String?,
        cacheScope: String,
        maxGenerationTokens: Int,
        engine: InferenceEngine
    ) async throws -> CodexQualityEvalIncrementalExecution {
        guard prompt.hasExactPromptSerialization else {
            throw CodexQualityEvalIncrementalError
                .promptSerializationMismatch(caseID)
        }
        let startedAt = ProcessInfo.processInfo.systemUptime
        let result = await engine.executeRaw(
            request: InferenceExecutionRequest(
                text: prompt.text,
                sampling: InferenceSamplingConfiguration(
                    maxGenerationTokens: maxGenerationTokens,
                    tokenSelectionStrategy: .deterministicArgmax
                ),
                cacheScope: InferenceCacheScope(cacheScope),
                evidenceCollectionMode: .runtime
            )
        )
        let wallLatencyMilliseconds =
            (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
        return CodexQualityEvalIncrementalExecution(
            revisionId: prompt.revisionId,
            appendedCharacter: appendedCharacter,
            draftCharacterCount: prompt.userDraft.count,
            promptCharacterCount: prompt.text.count,
            status: result.status.rawValue,
            reason: result.reason,
            continuation: result.continuation ?? "",
            wallLatencyMilliseconds:
                CodexQualityEvalScoring.rounded(
                    wallLatencyMilliseconds,
                    places: 3
                ),
            generatedTokenCount:
                result.tokenDistributionFacts?.generatedTokenCount,
            generationTermination:
                result.tokenDistributionFacts?
                    .generationTermination?.rawValue,
            modelReleaseIdentity:
                result.modelReleaseDescriptor?.identity,
            cacheFacts: result.cacheFacts.map(
                CodexQualityEvalIncrementalCacheFacts.init
            ),
            timingFacts: result.timingFacts.map(
                CodexQualityEvalIncrementalTimingFacts.init
            )
        )
    }
}

enum CodexQualityEvalIncrementalError: LocalizedError {
    case emptyDraft(String)
    case finalPromptMismatch(String)
    case promptPrefixChurn(String)
    case promptSerializationMismatch(String)
    case longDraftInvariantFailed(String)
    case modelUnavailable(String)
    case modelProvenanceChanged(expected: String, actual: String)

    var errorDescription: String? {
        switch self {
        case .emptyDraft(let caseID):
            return "incremental case '\(caseID)' has an empty draft"
        case .finalPromptMismatch(let caseID):
            return "incremental case '\(caseID)' changed its final prompt"
        case .promptPrefixChurn(let caseID):
            return "incremental case '\(caseID)' changed its stable prefix"
        case .promptSerializationMismatch(let caseID):
            return "incremental case '\(caseID)' has non-exact prompt serialization"
        case .longDraftInvariantFailed(let reason):
            return "long-draft incremental evaluation failed: \(reason)"
        case .modelUnavailable(let reason):
            return "model unavailable: \(reason)"
        case .modelProvenanceChanged(let expected, let actual):
            return "model provenance changed during incremental evaluation " +
                "(expected \(expected), found \(actual))"
        }
    }
}

private struct CodexQualityEvalTailWindowConvergenceFixture {
    let id: String
    let maximumPromptWordCount: Int
    let headroomWordCount: Int
    let contextTurns: [ChatProductContextTurn]
    let initialPromptUserDraft: String
    let insertedText: String
    let expectedPromptUserDraft: String?
    let expectedDidAdvanceTailWindow: Bool?
}

struct CodexQualityEvalTailWindowConvergenceCaseResult:
    Codable,
    Equatable
{
    let id: String
    let maximumPromptWordCount: Int
    let headroomWordCount: Int
    let promptPrefixWordCount: Int
    let insertedText: String
    let expectedPromptUserDraft: String?
    let actualPromptUserDraft: String?
    let projectionAvailable: Bool
    let exactPolicyMapping: Bool
    let exactProjectionMatched: Bool
    let promptWordCapRespected: Bool
}

struct CodexQualityEvalLongDraftCheckpoint: Codable, Equatable {
    let draftWordCount: Int
    let productionPromptUserDraftWordCount: Int
    let projectedPromptUserDraftWordCount: Int
    let projectedPromptWordCount: Int
    let expectedDroppedDraftWordCount: Int
    let didAdvanceTailWindow: Bool
    let exactProductionDraftPreserved: Bool
    let exactProjectedLiveDraftSuffix: Bool
    let exactProductWritingProjectionConvergence: Bool
    let withinPromptWordCap: Bool
}

struct CodexQualityEvalHeadroomAblationRow: Codable, Equatable {
    let headroomWordCount: Int
    let appendedWordCount: Int
    let tailWindowAdvanceCount: Int
    let minimumRetainedPromptUserDraftWordCount: Int
    let meanRetainedPromptUserDraftWordCount: Double
}

struct CodexQualityEvalLongDraftProjectionSummary:
    Codable,
    Equatable
{
    let caseID: String
    let checkpointCount: Int
    let firstCheckpointDraftWordCount: Int
    let finalDraftWordCount: Int
    let maximumPromptWordCount: Int
    let headroomWordCount: Int
    let oneWordSlidingAdvanceCount: Int
    let expectedTailWindowAdvanceCount: Int
    let actualTailWindowAdvanceCount: Int
    let substantiallyFewerAdvances: Bool
    let exactLiveDraftSuffixCheckpointCount: Int
    let productWritingConvergenceCheckpointCount: Int
    let wordCapValidatedCheckpointCount: Int
    let convergenceMatrixCaseCount: Int
    let convergenceMatrixPassedCaseCount: Int
    let selectedModelComparisonWordCounts: [Int]
    let headroomAblations: [CodexQualityEvalHeadroomAblationRow]
}

private struct CodexQualityEvalLongDraftSelectedPrompt: Equatable {
    let draftWordCount: Int
    let prompt: CodexQualityEvalProductionPrompt
}

private struct CodexQualityEvalLongDraftPlan {
    let summary: CodexQualityEvalLongDraftProjectionSummary
    let convergenceMatrix:
        [CodexQualityEvalTailWindowConvergenceCaseResult]
    let checkpoints: [CodexQualityEvalLongDraftCheckpoint]
    let selectedModelPrompts:
        [CodexQualityEvalLongDraftSelectedPrompt]
}

private struct CodexQualityEvalLongDraftQualityFixtureSpecification {
    let caseID: String
    let targetDraftWordCount: Int
}

private struct CodexQualityEvalLongDraftHeadroomQualityPlan {
    let specification:
        CodexQualityEvalLongDraftQualityFixtureSpecification
    let evalCase: CodexQualityEvalCase
    let longDraft: String
    let h0Prompt: CodexQualityEvalProductionPrompt
    let h24Prompt: CodexQualityEvalProductionPrompt
}

struct CodexQualityEvalLongDraftHeadroomQualityExecution:
    Codable,
    Equatable
{
    let promptWordCount: Int
    let promptCharacterCount: Int
    let continuation: String
    let compatibleWithAcceptableContinuation: Bool
    let compatibilityReason: String
    let bestMatchedAcceptableContinuation: String
    let matchedPrefixCharacters: Int
    let matchedPrefixRatio: Double
    let emptyOutput: Bool
    let roleLabelLeakage: Bool
    let contextEcho: Bool
    let maximumUnexpectedContextEchoWordCount: Int
    let sampleBudget: CodexQualityEvalSampleBudgetFacts?
}

struct CodexQualityEvalLongDraftHeadroomQualityComparison:
    Codable,
    Equatable
{
    let caseID: String
    let targetDraftWordCount: Int
    let expectedContinuation: String
    let acceptableContinuations: [String]
    let h0PromptUserDraftWordCount: Int
    let h24PromptUserDraftWordCount: Int
    let h0PromptTail: String
    let h24PromptTail: String
    let h0: CodexQualityEvalLongDraftHeadroomQualityExecution
    let h24: CodexQualityEvalLongDraftHeadroomQualityExecution
}

struct CodexQualityEvalLongDraftHeadroomQualitySummary:
    Codable,
    Equatable
{
    let comparisonCount: Int
    let generationTokenCount: Int
    let qualityGatePolicy: String
    let h0CompatibleCaseCount: Int
    let h24CompatibleCaseCount: Int
    let h0MatchedPrefixCharacterCount: Int
    let h24MatchedPrefixCharacterCount: Int
    let h0AcceptedPathMatchedPrefixCharacterCount: Int
    let h24AcceptedPathMatchedPrefixCharacterCount: Int
    let noPerCaseCompatibilityRegression: Bool
    let noNewPerCaseEmptyOutput: Bool
    let noNewPerCaseRoleLabelLeakage: Bool
    let noNewPerCaseContextEcho: Bool
    let acceptableCompatibilityDidNotRegress: Bool
    let acceptedPathMatchedPrefixCharactersDidNotRegress: Bool
    let aggregateMatchedPrefixCharactersDidNotRegress: Bool
    let passed: Bool

    init(
        comparisons: [
            CodexQualityEvalLongDraftHeadroomQualityComparison
        ]
    ) {
        comparisonCount = comparisons.count
        generationTokenCount = 5
        qualityGatePolicy =
            "human-acceptable-path-non-regression-v1; exact-prefix " +
            "non-regression applies to H0-compatible cases; aggregate " +
            "fixed-target prefix counts remain diagnostic"
        h0CompatibleCaseCount = comparisons.count {
            $0.h0.compatibleWithAcceptableContinuation
        }
        h24CompatibleCaseCount = comparisons.count {
            $0.h24.compatibleWithAcceptableContinuation
        }
        h0MatchedPrefixCharacterCount = comparisons.reduce(0) {
            $0 + $1.h0.matchedPrefixCharacters
        }
        h24MatchedPrefixCharacterCount = comparisons.reduce(0) {
            $0 + $1.h24.matchedPrefixCharacters
        }
        let h0AcceptedPathComparisons = comparisons.filter {
            $0.h0.compatibleWithAcceptableContinuation
        }
        h0AcceptedPathMatchedPrefixCharacterCount =
            h0AcceptedPathComparisons.reduce(0) {
                $0 + $1.h0.matchedPrefixCharacters
            }
        h24AcceptedPathMatchedPrefixCharacterCount =
            h0AcceptedPathComparisons.reduce(0) {
                $0 + $1.h24.matchedPrefixCharacters
            }
        noPerCaseCompatibilityRegression = comparisons.allSatisfy {
            !$0.h0.compatibleWithAcceptableContinuation ||
                $0.h24.compatibleWithAcceptableContinuation
        }
        noNewPerCaseEmptyOutput = comparisons.allSatisfy {
            !$0.h24.emptyOutput || $0.h0.emptyOutput
        }
        noNewPerCaseRoleLabelLeakage = comparisons.allSatisfy {
            !$0.h24.roleLabelLeakage || $0.h0.roleLabelLeakage
        }
        noNewPerCaseContextEcho = comparisons.allSatisfy {
            !$0.h24.contextEcho || $0.h0.contextEcho
        }
        acceptableCompatibilityDidNotRegress =
            h24CompatibleCaseCount >= h0CompatibleCaseCount
        acceptedPathMatchedPrefixCharactersDidNotRegress =
            !h0AcceptedPathComparisons.isEmpty &&
                h24AcceptedPathMatchedPrefixCharacterCount >=
                    h0AcceptedPathMatchedPrefixCharacterCount
        aggregateMatchedPrefixCharactersDidNotRegress =
            h24MatchedPrefixCharacterCount >=
                h0MatchedPrefixCharacterCount
        passed = comparisonCount > 0 &&
            noPerCaseCompatibilityRegression &&
            noNewPerCaseEmptyOutput &&
            noNewPerCaseRoleLabelLeakage &&
            noNewPerCaseContextEcho &&
            acceptableCompatibilityDidNotRegress &&
            acceptedPathMatchedPrefixCharactersDidNotRegress
    }
}

struct CodexQualityEvalCancellationCoverage: Codable, Equatable {
    let cancelledStatus: String
    let cancelledReason: String?
    let provenPrefixCallbackCount: Int
    let maximumProvenPrefixSampledTokenCount: Int
    let allProvenPrefixTerminationsWereNil: Bool
    let finalTokenDistributionFactsAvailable: Bool
    let finalGenerationTermination: String?
    let cancellationSampleRuleProven: Bool
    let recoveryStatus: String
    let recoveryCreatedFreshFinalizedCache: Bool
    let publicCancellationPathValidated: Bool
    let unprovenInternalBranches: [String]
    let requiredSeam: String
}

private final class CodexQualityEvalCancellationProgressRecorder:
    @unchecked Sendable
{
    struct Snapshot {
        let callbackCount: Int
        let maximumSampledTokenCount: Int
        let allProgressTerminationsWereNil: Bool
    }

    private let lock = NSLock()
    private var callbackCount = 0
    private var maximumSampledTokenCount = 0
    private var allProgressTerminationsWereNil = true

    func record(_ progress: InferenceProvenPrefixProgress) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        callbackCount += 1
        maximumSampledTokenCount = max(
            maximumSampledTokenCount,
            progress.sampledTokenCount
        )
        if progress.tokenDistributionFacts.generationTermination != nil {
            allProgressTerminationsWereNil = false
        }
        return callbackCount == 1
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            callbackCount: callbackCount,
            maximumSampledTokenCount: maximumSampledTokenCount,
            allProgressTerminationsWereNil:
                allProgressTerminationsWereNil
        )
    }
}

struct CodexQualityEvalSampleBudgetFacts: Codable, Equatable {
    let generatedTokenCount: Int
    let sampledTokenCount: Int
    let requestedVisibleTokenBudget: Int?
    let replayHeadroomTokenLimit: Int
    let nonReplaySampledTokenCount: Int
    let returnedVisibleTokenCount: Int
    let generationTermination: String?
    let sampledMinusGeneratedTokenCount: Int
    let visibleSampleBudgetRespected: Bool
    let totalSampleBudgetRespected: Bool
    let returnedVisibleTokensBoundToSamples: Bool
    let sampledTokenBudgetsRespected: Bool
    let exactSampleCompletionRule: String
    let noSampledLookaheadProven: Bool

    init(_ facts: InferenceTokenDistributionFacts) {
        generatedTokenCount = facts.generatedTokenCount
        sampledTokenCount = facts.sampledTokenCount
        requestedVisibleTokenBudget =
            facts.requestedVisibleTokenBudget
        replayHeadroomTokenLimit =
            facts.replayHeadroomTokenLimit
        nonReplaySampledTokenCount =
            facts.nonReplaySampledTokenCount
        returnedVisibleTokenCount =
            facts.returnedVisibleTokenCount
        generationTermination =
            facts.generationTermination?.rawValue
        sampledMinusGeneratedTokenCount =
            facts.sampledTokenCount - facts.generatedTokenCount
        visibleSampleBudgetRespected =
            facts.requestedVisibleTokenBudget.map {
                facts.nonReplaySampledTokenCount <= $0
            } ?? false
        totalSampleBudgetRespected =
            facts.requestedVisibleTokenBudget.map {
                facts.sampledTokenCount <=
                    $0 + facts.replayHeadroomTokenLimit
            } ?? false
        returnedVisibleTokensBoundToSamples =
            facts.returnedVisibleTokenCount <=
                facts.nonReplaySampledTokenCount
        sampledTokenBudgetsRespected =
            visibleSampleBudgetRespected &&
                totalSampleBudgetRespected &&
                returnedVisibleTokensBoundToSamples
        switch facts.generationTermination {
        case .some(.stopToken):
            exactSampleCompletionRule =
                "excludedStopTokenAddsExactlyOneSample"
            noSampledLookaheadProven =
                facts.sampledTokenCount ==
                    facts.generatedTokenCount + 1
        case .some(.visibleTokenBudget),
             .some(.healingReplayLimit),
             .some(.modelTokenLimit),
             .some(.inlineBoundary):
            exactSampleCompletionRule =
                "ordinaryCompletionHasNoExtraSample"
            noSampledLookaheadProven =
                facts.sampledTokenCount ==
                    facts.generatedTokenCount
        case .some(.producerCancelled),
             .some(.streamEnded),
             .none:
            exactSampleCompletionRule =
                "unsupportedTermination"
            noSampledLookaheadProven = false
        }
    }
}

struct CodexQualityEvalLongDraftModelExecution:
    Codable,
    Equatable
{
    let draftWordCount: Int
    let promptWordCount: Int
    let promptCharacterCount: Int
    let status: String
    let reason: String?
    let continuation: String
    let wallLatencyMilliseconds: Double
    let modelReleaseIdentity: String?
    let cacheFacts: CodexQualityEvalIncrementalCacheFacts?
    let sampleBudget: CodexQualityEvalSampleBudgetFacts?
}

struct CodexQualityEvalLongDraftModelComparison:
    Codable,
    Equatable
{
    let draftWordCount: Int
    let continuationsEqual: Bool
    let expectedCachedBehavior: String
    let cachedBehaviorMatched: Bool
    let cold: CodexQualityEvalLongDraftModelExecution
    let cached: CodexQualityEvalLongDraftModelExecution
}

struct CodexQualityEvalLongDraftModelSummary: Codable, Equatable {
    let comparisonCount: Int
    let executionCount: Int
    let successfulExecutionCount: Int
    let equalContinuationComparisonCount: Int
    let sampledTokenBudgetValidatedExecutionCount: Int
    let noSampledLookaheadValidatedExecutionCount: Int
    let cacheReusedExecutionCount: Int
    let expectedCacheBehaviorMatchedComparisonCount: Int

    init(
        comparisons: [CodexQualityEvalLongDraftModelComparison]
    ) {
        comparisonCount = comparisons.count
        let executions = comparisons.flatMap {
            [$0.cold, $0.cached]
        }
        executionCount = executions.count
        successfulExecutionCount = executions.count {
            $0.status == "success"
        }
        equalContinuationComparisonCount = comparisons.count(
            where: \.continuationsEqual
        )
        sampledTokenBudgetValidatedExecutionCount = executions.count {
            $0.sampleBudget?.sampledTokenBudgetsRespected == true
        }
        noSampledLookaheadValidatedExecutionCount = executions.count {
            $0.sampleBudget?.noSampledLookaheadProven == true
        }
        cacheReusedExecutionCount = executions.count {
            $0.cacheFacts?.reusedCache == true
        }
        expectedCacheBehaviorMatchedComparisonCount =
            comparisons.count(where: \.cachedBehaviorMatched)
    }
}

struct CodexQualityEvalLongDraftReport: Codable, Equatable {
    let schemaVersion: Int
    let caseID: String
    let modelCacheNamespaceID: String
    let modelReleaseDescriptor: ModelReleaseDescriptor
    let modelRuntimeIdentity: String
    let decodingStrategy: String
    let maxGenerationTokens: Int
    let modelLoadLatencyMilliseconds: Double
    let projection: CodexQualityEvalLongDraftProjectionSummary
    let convergenceMatrix:
        [CodexQualityEvalTailWindowConvergenceCaseResult]
    let checkpoints: [CodexQualityEvalLongDraftCheckpoint]
    let modelComparisons:
        [CodexQualityEvalLongDraftModelComparison]
    let headroomQualityComparisons:
        [CodexQualityEvalLongDraftHeadroomQualityComparison]
    let headroomQualitySummary:
        CodexQualityEvalLongDraftHeadroomQualitySummary
    let cancellationCoverage: CodexQualityEvalCancellationCoverage
    let summary: CodexQualityEvalLongDraftModelSummary
}

struct CodexQualityEvalIncrementalCacheFacts: Codable, Equatable {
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
        cachedPromptTokenCountBefore =
            facts.cachedPromptTokenCountBefore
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

struct CodexQualityEvalIncrementalTimingFacts: Codable, Equatable {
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
            Self.rounded(facts.promptPreparationMilliseconds)
        cachePreparationMilliseconds =
            Self.rounded(facts.cachePreparationMilliseconds)
        iteratorPreparationMilliseconds =
            Self.rounded(facts.iteratorPreparationMilliseconds)
        generationMilliseconds =
            Self.rounded(facts.generationMilliseconds)
        cacheFinalizationMilliseconds =
            Self.rounded(facts.cacheFinalizationMilliseconds)
        totalMilliseconds = Self.rounded(facts.totalMilliseconds)
        modelPromptMilliseconds =
            Self.rounded(facts.modelPromptMilliseconds)
        modelGenerationMilliseconds =
            Self.rounded(facts.modelGenerationMilliseconds)
    }

    private static func rounded(_ value: Double?) -> Double? {
        value.map {
            CodexQualityEvalScoring.rounded($0, places: 3)
        }
    }
}

struct CodexQualityEvalIncrementalExecution: Codable, Equatable {
    let revisionId: UInt64
    let appendedCharacter: String?
    let draftCharacterCount: Int
    let promptCharacterCount: Int
    let status: String
    let reason: String?
    let continuation: String
    let wallLatencyMilliseconds: Double
    let generatedTokenCount: Int?
    let generationTermination: String?
    let modelReleaseIdentity: String?
    let cacheFacts: CodexQualityEvalIncrementalCacheFacts?
    let timingFacts: CodexQualityEvalIncrementalTimingFacts?
}

struct CodexQualityEvalIncrementalSummary: Codable, Equatable {
    let characterPrefixCount: Int
    let successfulPrefixCount: Int
    let cacheReusedPrefixCount: Int
    let cacheFreshPrefixCount: Int
    let cacheReuseEligiblePrefixCount: Int
    let cacheReuseMissPrefixCount: Int
    let allEligiblePrefixesReused: Bool
    let cacheReusedLatencyP50Milliseconds: Double?
    let cacheReusedLatencyP90Milliseconds: Double?
    let sequenceLatencyP50Milliseconds: Double?
    let sequenceLatencyP90Milliseconds: Double?
    let coldFinalLatencyMilliseconds: Double
    let cachedFinalLatencyMilliseconds: Double?
    let finalLatencySavingsMilliseconds: Double?
    let cachedFinalLatencyAsFractionOfCold: Double?
    let coldFinalModelPromptMilliseconds: Double?
    let cachedFinalModelPromptMilliseconds: Double?
    let finalModelPromptSavingsMilliseconds: Double?

    init(
        coldFinal: CodexQualityEvalIncrementalExecution,
        cachedExecutions: [CodexQualityEvalIncrementalExecution]
    ) {
        characterPrefixCount = cachedExecutions.count
        successfulPrefixCount = cachedExecutions.count {
            $0.status == "success"
        }
        let reusedExecutions = cachedExecutions.filter {
            $0.cacheFacts?.reusedCache == true
        }
        cacheReusedPrefixCount = reusedExecutions.count
        cacheFreshPrefixCount = cachedExecutions.count {
            $0.cacheFacts?.createdFreshCache == true
        }
        let reuseEligibleExecutions =
            Array(cachedExecutions.dropFirst())
        cacheReuseEligiblePrefixCount =
            reuseEligibleExecutions.count
        cacheReuseMissPrefixCount =
            reuseEligibleExecutions.count {
                $0.cacheFacts?.reusedCache != true
            }
        allEligiblePrefixesReused =
            cacheReuseMissPrefixCount == 0
        let reusedLatencies = reusedExecutions
            .map(\.wallLatencyMilliseconds)
            .sorted()
        cacheReusedLatencyP50Milliseconds = Self.percentile(
            0.50,
            sortedValues: reusedLatencies
        )
        cacheReusedLatencyP90Milliseconds = Self.percentile(
            0.90,
            sortedValues: reusedLatencies
        )
        let sequenceLatencies = cachedExecutions
            .map(\.wallLatencyMilliseconds)
            .sorted()
        sequenceLatencyP50Milliseconds = Self.percentile(
            0.50,
            sortedValues: sequenceLatencies
        )
        sequenceLatencyP90Milliseconds = Self.percentile(
            0.90,
            sortedValues: sequenceLatencies
        )
        coldFinalLatencyMilliseconds =
            coldFinal.wallLatencyMilliseconds
        let cachedFinal = cachedExecutions.last
        cachedFinalLatencyMilliseconds =
            cachedFinal?.wallLatencyMilliseconds
        finalLatencySavingsMilliseconds = cachedFinal.map {
            CodexQualityEvalScoring.rounded(
                coldFinal.wallLatencyMilliseconds -
                    $0.wallLatencyMilliseconds,
                places: 3
            )
        }
        cachedFinalLatencyAsFractionOfCold = cachedFinal.map {
            guard coldFinal.wallLatencyMilliseconds > 0 else {
                return 0
            }
            return CodexQualityEvalScoring.rounded(
                $0.wallLatencyMilliseconds /
                    coldFinal.wallLatencyMilliseconds,
                places: 4
            )
        }
        coldFinalModelPromptMilliseconds =
            coldFinal.timingFacts?.modelPromptMilliseconds
        cachedFinalModelPromptMilliseconds =
            cachedFinal?.timingFacts?.modelPromptMilliseconds
        if let coldPromptMilliseconds =
            coldFinal.timingFacts?.modelPromptMilliseconds,
           let cachedPromptMilliseconds =
            cachedFinal?.timingFacts?.modelPromptMilliseconds {
            finalModelPromptSavingsMilliseconds =
                CodexQualityEvalScoring.rounded(
                    coldPromptMilliseconds - cachedPromptMilliseconds,
                    places: 3
                )
        } else {
            finalModelPromptSavingsMilliseconds = nil
        }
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

struct CodexQualityEvalIncrementalReport: Codable, Equatable {
    let schemaVersion: Int
    let caseID: String
    let modelCacheNamespaceID: String
    let modelReleaseDescriptor: ModelReleaseDescriptor
    let modelRuntimeIdentity: String
    let decodingStrategy: String
    let maxGenerationTokens: Int
    let stableSurfaceID: String
    let coldCacheScope: String
    let cachedCacheScope: String
    let modelLoadLatencyMilliseconds: Double
    let finalPromptsEqual: Bool
    let promptPrefixesByteStable: Bool
    let finalContinuationsEqual: Bool
    let coldFinal: CodexQualityEvalIncrementalExecution
    let cachedFinal: CodexQualityEvalIncrementalExecution
    let cachedPrefixExecutions: [CodexQualityEvalIncrementalExecution]
    let summary: CodexQualityEvalIncrementalSummary
}
