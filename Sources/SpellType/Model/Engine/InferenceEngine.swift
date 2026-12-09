import Foundation
import SpellTypeInferenceContracts
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

final class InferenceCancellationRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var cachePreservationCancellationIDs: Set<InferenceExecutionCancellationID> = []
    private var pendingCacheInvalidation = false
    private var microPrewarmCancellation: (
        id: String,
        cancel: @Sendable () -> Void
    )?
    private var latestInteractiveInputUptime: TimeInterval?

    func requestCachePreservation(cancellationID: InferenceExecutionCancellationID) {
        lock.lock()
        defer { lock.unlock() }
        cachePreservationCancellationIDs.insert(cancellationID)
    }

    func requestCacheInvalidation(cancellationID: InferenceExecutionCancellationID?) {
        lock.lock()
        defer { lock.unlock() }
        if let cancellationID {
            cachePreservationCancellationIDs.remove(cancellationID)
        }
        pendingCacheInvalidation = true
    }

    func shouldPreserveCacheOnCancel(
        for cancellationID: InferenceExecutionCancellationID?
    ) -> Bool {
        guard let cancellationID else { return false }
        lock.lock()
        defer { lock.unlock() }
        let shouldPreserve = cachePreservationCancellationIDs.contains(cancellationID)
        return shouldPreserve
    }

    func clearCachePreservation(
        for cancellationID: InferenceExecutionCancellationID?
    ) {
        guard let cancellationID else { return }
        lock.lock()
        defer { lock.unlock() }
        cachePreservationCancellationIDs.remove(cancellationID)
    }

    func consumePendingCacheInvalidation() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let shouldInvalidate = pendingCacheInvalidation
        pendingCacheInvalidation = false
        return shouldInvalidate
    }

    func registerMicroPrewarmCancellation(
        id: String,
        cancel: @escaping @Sendable () -> Void
    ) {
        lock.lock()
        microPrewarmCancellation = (id, cancel)
        lock.unlock()
    }

    func clearMicroPrewarmCancellation(id: String) {
        lock.lock()
        if microPrewarmCancellation?.id == id {
            microPrewarmCancellation = nil
        }
        lock.unlock()
    }

    func cancelMicroPrewarmForInteractiveInput() {
        let inputUptime = ProcessInfo.processInfo.systemUptime
        lock.lock()
        latestInteractiveInputUptime = inputUptime
        let cancellation = microPrewarmCancellation?.cancel
        lock.unlock()
        cancellation?()
    }

    func interactiveInputUptime() -> TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return latestInteractiveInputUptime
    }
}

struct InferenceWarmUpProfile {
    static let targetPromptTokenCount = 48
    static let minimumPromptTokenCount = 40
    /// Warm-up proves that generation executed, even when the first sampled token
    /// is EOS or UNK and therefore has no visible continuation text.
    static let includeStopToken = true
    static let prompt = """
    Clear writing grows from concrete details and a steady line of thought. The next phrase should continue the sentence naturally, preserve its tone, and avoid repeating what is already present. A useful completion stays brief, fits the surrounding grammar, and reaches the intended point beca
    """
    static let sampling = InferenceSamplingConfiguration(
        maxGenerationTokens: 5,
        tokenSelectionStrategy: .deterministicArgmax
    )

    enum ProfileError: LocalizedError {
        case insufficientPreparedTokens(actual: Int)
        case tokenHealingUnavailable
        case contextCapacityExceeded
        case emptyGeneration
        case invalidGenerationVocabulary

        var errorDescription: String? {
            switch self {
            case .insufficientPreparedTokens(let actual):
                return "Warm-up prompt prepared only \(actual) tokens; at least \(minimumPromptTokenCount) are required."
            case .tokenHealingUnavailable:
                return "Warm-up prompt did not exercise token healing."
            case .contextCapacityExceeded:
                return "Warm-up prompt and generation exceed the loaded model context capacity."
            case .emptyGeneration:
                return "Warm-up generation returned no tokens."
            case .invalidGenerationVocabulary:
                return "Warm-up could not prove a tokenizer-backed generation vocabulary."
            }
        }
    }

    static func selectedPromptTokens(from preparedTokens: [Int]) throws -> [Int] {
        guard preparedTokens.count >= minimumPromptTokenCount else {
            throw ProfileError.insufficientPreparedTokens(actual: preparedTokens.count)
        }
        return Array(preparedTokens.suffix(targetPromptTokenCount))
    }

    static func generationExecuted(tokenCount: Int, visibleText _: String) -> Bool {
        tokenCount > 0
    }
}

/// DEBUG-only stage clock. Its Release representation has no stored state and
/// never samples a clock or constructs `InferenceExecutionTimingFacts`.
private struct InferenceExecutionTimingRecorder {
    enum Stage: Hashable {
        case promptPreparation
        case cachePreparation
        case iteratorPreparation
        case generation
        case cacheFinalization
    }

    #if DEBUG
    private let executionStartedAt: TimeInterval
    private var activeStage: (stage: Stage, startedAt: TimeInterval)?
    private var durations: [Stage: Double] = [:]

    init() {
        executionStartedAt = ProcessInfo.processInfo.systemUptime
    }

    mutating func start(_ stage: Stage) {
        finishActiveStage()
        activeStage = (stage, ProcessInfo.processInfo.systemUptime)
    }

    mutating func finish(_ stage: Stage) {
        guard activeStage?.stage == stage else { return }
        finishActiveStage()
    }

    mutating func facts(
        modelPromptTimeSeconds: TimeInterval? = nil,
        modelGenerationTimeSeconds: TimeInterval? = nil
    ) -> InferenceExecutionTimingFacts? {
        finishActiveStage()
        return InferenceExecutionTimingFacts(
            promptPreparationMilliseconds: durations[.promptPreparation],
            cachePreparationMilliseconds: durations[.cachePreparation],
            iteratorPreparationMilliseconds: durations[.iteratorPreparation],
            generationMilliseconds: durations[.generation],
            cacheFinalizationMilliseconds: durations[.cacheFinalization],
            totalMilliseconds: Self.milliseconds(
                from: executionStartedAt,
                to: ProcessInfo.processInfo.systemUptime
            ),
            modelPromptMilliseconds: modelPromptTimeSeconds.map { $0 * 1_000 },
            modelGenerationMilliseconds: modelGenerationTimeSeconds.map { $0 * 1_000 }
        )
    }

    private mutating func finishActiveStage() {
        guard let activeStage else { return }
        durations[activeStage.stage] = Self.milliseconds(
            from: activeStage.startedAt,
            to: ProcessInfo.processInfo.systemUptime
        )
        self.activeStage = nil
    }

    private static func milliseconds(from start: TimeInterval, to end: TimeInterval) -> Double {
        (end - start) * 1_000
    }
    #else
    init() {}
    mutating func start(_: Stage) {}
    mutating func finish(_: Stage) {}
    mutating func facts(
        modelPromptTimeSeconds _: TimeInterval? = nil,
        modelGenerationTimeSeconds _: TimeInterval? = nil
    ) -> InferenceExecutionTimingFacts? {
        nil
    }
    #endif
}

/// Inference engine for local text continuation generation.
///
/// Uses `tokenizer.encode(text:)` directly for raw text continuation.
///
/// Generation: callers provide sampling and cache policy; the executor returns
/// text plus status, token-distribution, and token-healing facts without caller-specific UX filtering.
public final class InferenceEngine: @unchecked Sendable {
    /// The application singleton always loads the signed installed primary
    /// model. Development evaluation uses a separate engine instance and can
    /// never redirect this production path.
    public static let shared = InferenceEngine(
        loadSource: .installedPrimary(ModelCacheConfiguration.primaryModel)
    )

    #if DEBUG
    @_spi(ModelEvaluation)
    public static func localEvaluation(
        bundle: ModelEvaluationBundle
    ) -> InferenceEngine {
        InferenceEngine(loadSource: .localEvaluation(bundle))
    }
    #endif

    private let cancellationRegistry: InferenceCancellationRegistry
    private let worker: InferenceEngineWorker

    private init(
        loadSource: ModelLoadSource,
        cancellationRegistry: InferenceCancellationRegistry =
            InferenceCancellationRegistry()
    ) {
        self.cancellationRegistry = cancellationRegistry
        self.worker = InferenceEngineWorker(
            loadSource: loadSource,
            cancellationRegistry: cancellationRegistry
        )
    }

    public var ready: Bool {
        get async { await worker.ready }
    }

    public var lastLoadFailureDescription: String? {
        get async { await worker.lastLoadFailureDescription }
    }

    public var loadedModelReleaseDescriptor: ModelReleaseDescriptor? {
        get async { await worker.loadedModelReleaseDescriptor }
    }

    /// Returns exact MLX allocator usage without sampling process-wide memory.
    /// Debug diagnostics and standalone evaluation use this to distinguish
    /// active model allocations from recyclable Metal buffers.
    public func memorySnapshot() -> InferenceRuntimeMemorySnapshot {
        InferenceRuntimeMemoryPolicy.snapshot()
    }

    public func requestCachePreservation(cancellationID: InferenceExecutionCancellationID) {
        cancellationRegistry.requestCachePreservation(cancellationID: cancellationID)
    }

    public func requestCacheInvalidation(cancellationID: InferenceExecutionCancellationID?) {
        cancellationRegistry.requestCacheInvalidation(cancellationID: cancellationID)
    }

    /// Drops the persistent KV cache when the executor cannot prove reuse is safe.
    func invalidateCache() async {
        await worker.invalidateCache()
    }

    /// Loads the configured model using MLX Swift LM.
    /// This is called once on process startup and the model stays loaded.
    /// Multiple concurrent calls will share the same loading task.
    public func load() async {
        await worker.load()
    }

    /// Executes a resolved request and returns the model continuation plus
    /// model/runtime facts.
    ///
    /// The engine executes the request's concrete knobs; it does not consult caller
    /// settings or apply display/post-processing policy.
    public func executeRaw(request: InferenceExecutionRequest) async -> InferenceExecutionResult {
        cancellationRegistry.cancelMicroPrewarmForInteractiveInput()
        return await worker.executeRaw(
            request: request,
            onProvenPrefix: nil
        )
    }

    /// Executes a resolved request while publishing only visible prefixes with
    /// exact cumulative token-fact coverage. These facts are in-progress and
    /// therefore never claim a generation termination.
    public func executeRaw(
        request: InferenceExecutionRequest,
        onProvenPrefix:
            @escaping @Sendable (InferenceProvenPrefixProgress) -> Void
    ) async -> InferenceExecutionResult {
        cancellationRegistry.cancelMicroPrewarmForInteractiveInput()
        return await worker.executeRaw(
            request: request,
            onProvenPrefix: onProvenPrefix
        )
    }

    /// Runs a one-token, local-cache-only prewarm after a proven idle interval.
    /// The worker deduplicates focus signals and cancels this work when a real
    /// execution arrives.
    public func microPrewarmIfProlongedIdle(
        minimumIdleDurationSeconds: TimeInterval
    ) async -> InferenceMicroPrewarmResult {
        await worker.microPrewarmIfProlongedIdle(
            minimumIdleDurationSeconds: minimumIdleDurationSeconds
        )
    }

    /// Synchronously signals cancellation of any isolated idle prewarm. The
    /// physical-input path never waits for cleanup; a subsequent real request
    /// also enforces cancellation before entering the worker actor.
    public func cancelMicroPrewarmForInteractiveInput() {
        cancellationRegistry.cancelMicroPrewarmForInteractiveInput()
    }

    /// Unloads the model from memory, freeing the model's GPU/Metal allocation.
    /// Call `load()` to reload before executing requests.
    public func unload() async {
        await worker.unload()
    }
}

actor InferenceEngineWorker {
    private let loadSource: ModelLoadSource
    private let cancellationRegistry: InferenceCancellationRegistry
    private var modelContext: ModelContext?
    private var modelRuntimeLimits: ModelRuntimeLimits?
    private var modelLoadGeneration: UInt64 = 0
    private var isLoaded = false
    /// Set to true when load() fails. Execution is skipped until a future load succeeds.
    private(set) var isLoadFailed = false
    private(set) var lastLoadFailureDescription: String?
    private(set) var loadedModelReleaseDescriptor: ModelReleaseDescriptor?
    private var loadTask: Task<Void, Never>?

    /// Guards against concurrent execution calls on the shared model.
    /// MLX operations are not thread-safe; two concurrent generation steppers on
    /// the same model produce undefined behavior.
    private var isInferencing = false
    private var inferenceSlotWaiters: [InferenceSlotWaiter] = []
    private var nextInferenceSlotWaiterID: UInt64 = 1
    private var interactiveExecutionGeneration: UInt64 = 0
    private var lastInteractiveActivityUptime = ProcessInfo.processInfo.systemUptime
    private var lastMicroPrewarmAttemptUptime: TimeInterval?
    private var lastMicroPrewarmCompletionUptime: TimeInterval?
    private var microPrewarmTask: Task<InferenceMicroPrewarmResult, Never>?
    private var microPrewarmTaskGeneration: UInt64?
    private var microPrewarmCancellationID: String?
    private static let microPrewarmAttemptCooldownSeconds: TimeInterval = 5

    private struct InferenceSlotWaiter {
        let id: UInt64
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct RawExecution {
        let continuation: String
        let rawContinuation: String
        let tokenDistributionFacts: InferenceTokenDistributionFacts
        let tokenHealing: InferenceTokenHealingMetadata?
        let promptCapacityFacts:
            InferencePromptCapacityFacts?
        let cacheFacts: InferenceExecutionCacheFacts
        let timingFacts: InferenceExecutionTimingFacts?
    }

    private struct RawExecutionOutcome {
        let status: InferenceExecutionResult.Status
        let reason: String?
        let execution: RawExecution?
        let promptCapacityFacts:
            InferencePromptCapacityFacts?
        let cacheFacts: InferenceExecutionCacheFacts?
        let timingFacts: InferenceExecutionTimingFacts?

        static func success(_ execution: RawExecution) -> RawExecutionOutcome {
            RawExecutionOutcome(
                status: .success,
                reason: nil,
                execution: execution,
                promptCapacityFacts:
                    execution.promptCapacityFacts,
                cacheFacts: execution.cacheFacts,
                timingFacts: execution.timingFacts
            )
        }

        static func skipped(
            _ reason: String,
            promptCapacityFacts:
                InferencePromptCapacityFacts? = nil,
            cacheFacts: InferenceExecutionCacheFacts? = nil,
            timingFacts: InferenceExecutionTimingFacts? = nil
        ) -> RawExecutionOutcome {
            RawExecutionOutcome(
                status: .skipped,
                reason: reason,
                execution: nil,
                promptCapacityFacts:
                    promptCapacityFacts,
                cacheFacts: cacheFacts,
                timingFacts: timingFacts
            )
        }

        static func cancelled(
            _ reason: String,
            promptCapacityFacts:
                InferencePromptCapacityFacts? = nil,
            cacheFacts: InferenceExecutionCacheFacts? = nil,
            timingFacts: InferenceExecutionTimingFacts? = nil
        ) -> RawExecutionOutcome {
            RawExecutionOutcome(
                status: .cancelled,
                reason: reason,
                execution: nil,
                promptCapacityFacts:
                    promptCapacityFacts,
                cacheFacts: cacheFacts,
                timingFacts: timingFacts
            )
        }

        static func failed(
            _ reason: String,
            promptCapacityFacts:
                InferencePromptCapacityFacts? = nil,
            cacheFacts: InferenceExecutionCacheFacts? = nil,
            timingFacts: InferenceExecutionTimingFacts? = nil
        ) -> RawExecutionOutcome {
            RawExecutionOutcome(
                status: .failed,
                reason: reason,
                execution: nil,
                promptCapacityFacts:
                    promptCapacityFacts,
                cacheFacts: cacheFacts,
                timingFacts: timingFacts
            )
        }
    }

    private let promptCache = InferencePromptCache()
    let promptTokenizationCoordinator =
        InferencePromptTokenizationCoordinator()

    private static let microPrewarmPrompt =
        "Clear writing uses concrete details and continues naturally."
    private static let microPrewarmSampling = InferenceSamplingConfiguration(
        maxGenerationTokens: 1,
        tokenSelectionStrategy: .deterministicArgmax
    )

    init(
        loadSource: ModelLoadSource,
        cancellationRegistry: InferenceCancellationRegistry
    ) {
        InferenceRuntimeMemoryPolicy.configureCacheLimit()
        self.loadSource = loadSource
        self.cancellationRegistry = cancellationRegistry
    }

    /// The tokenizer protocol does not expose a pad-token property. Resolve the
    /// OLMo artifact's declared pad spelling only when it round-trips exactly;
    /// this avoids mistaking an unknown-token fallback for padding.
    private static func exactPadTokenId(tokenizer: any Tokenizer) -> Int? {
        let padToken = "<|pad|>"
        guard let tokenId = tokenizer.convertTokenToId(padToken),
              tokenizer.convertIdToToken(tokenId) == padToken else {
            return nil
        }
        return tokenId
    }

    private static func safeTerminationTokenId(
        tokenizer: any Tokenizer,
        modelConfiguration: ModelConfiguration,
        model: any LanguageModel
    ) -> Int? {
        // SpellType's local runtime is OLMo-only. Prove the stop against the
        // model head, not merely the tokenizer, before generation begins;
        // an out-of-range forced token would otherwise reach another model step
        // before generation observes it as EOS.
        guard let outputVocabularySize = (model as? Olmo2Model)?.vocabularySize,
              outputVocabularySize > 0 else {
            return nil
        }
        let excludedPadTokenId = exactPadTokenId(tokenizer: tokenizer)
        var candidates: [Int] = []
        if let tokenizerEOS = tokenizer.eosTokenId {
            candidates.append(tokenizerEOS)
        }
        candidates.append(contentsOf: modelConfiguration.eosTokenIds.sorted())
        for token in modelConfiguration.extraEOSTokens.sorted() {
            if let tokenId = tokenizer.convertTokenToId(token) {
                candidates.append(tokenId)
            }
        }
        return candidates.first { tokenId in
            tokenId >= 0 &&
                tokenId < outputVocabularySize &&
                tokenId != excludedPadTokenId &&
                tokenizer.convertIdToToken(tokenId) != nil
        }
    }

    private func shouldPreserveCacheOnCancel(
        for cancellationID: InferenceExecutionCancellationID?
    ) -> Bool {
        cancellationRegistry.shouldPreserveCacheOnCancel(for: cancellationID)
    }

    private func clearCachePreservation(
        for cancellationID: InferenceExecutionCancellationID?
    ) {
        cancellationRegistry.clearCachePreservation(for: cancellationID)
    }

    private func invalidateCacheIfRequested() -> Bool {
        guard cancellationRegistry.consumePendingCacheInvalidation() else {
            return false
        }
        invalidateCache()
        return true
    }

    /// Drops the persistent KV cache when the executor cannot prove reuse is safe.
    func invalidateCache() {
        promptCache.invalidate()
    }

    /// Loads the configured model using MLX Swift LM.
    /// This is called once on process startup and the model stays loaded.
    /// Multiple concurrent calls will share the same loading task.
    func load() async {
        guard !isLoaded else { return }

        if let existingTask = loadTask {
            await existingTask.value
            return
        }

        let task = Task {
            let result = await ModelLoader.load(source: loadSource)
            await self.applyLoadResult(result)
        }

        loadTask = task
        await task.value
    }

    private func applyLoadResult(_ result: ModelLoader.LoadResult) async {
        modelLoadGeneration &+= 1
        if modelLoadGeneration == 0 {
            modelLoadGeneration = 1
        }
        switch result {
        case .success(
            let context,
            let releaseDescriptor,
            let runtimeLimits
        ):
            do {
                await promptTokenizationCoordinator
                    .reset()
                try await warmUp(
                    context: context,
                    runtimeLimits: runtimeLimits,
                    vocabularyIdentifier: releaseDescriptor.identity
                )

                self.modelContext = context
                self.modelRuntimeLimits =
                    runtimeLimits
                self.loadedModelReleaseDescriptor = releaseDescriptor
                self.isLoaded = true
                self.isLoadFailed = false
                self.lastLoadFailureDescription = nil
                self.lastInteractiveActivityUptime = ProcessInfo.processInfo.systemUptime
            } catch {
                self.modelContext = nil
                self.modelRuntimeLimits = nil
                self.loadedModelReleaseDescriptor = nil
                await promptTokenizationCoordinator
                    .reset()
                InferenceRuntimeMemoryPolicy.clearRecyclableBuffers()
                self.isLoaded = false
                self.isLoadFailed = true
                self.lastLoadFailureDescription =
                    "Model warm-up failed: \(error.localizedDescription)"
            }

        case .failure(let error):
            self.modelContext = nil
            self.modelRuntimeLimits = nil
            self.loadedModelReleaseDescriptor = nil
            await promptTokenizationCoordinator
                .reset()
            InferenceRuntimeMemoryPolicy.clearRecyclableBuffers()
            self.isLoadFailed = true
            self.lastLoadFailureDescription = error.localizedDescription
        }

        self.loadTask = nil
    }

    private func warmUp(
        context: ModelContext,
        runtimeLimits: ModelRuntimeLimits,
        vocabularyIdentifier: String
    ) async throws {
        invalidateCache()
        defer { invalidateCache() }
        eval(context.model)

        let preparedPrompt: InferencePreparedPrompt
        switch await preparePrompt(
            text: InferenceWarmUpProfile.prompt,
            modelContext: context,
            vocabularyIdentifier:
                vocabularyIdentifier
        ) {
        case .success(let prepared):
            preparedPrompt = prepared
        case .failure(let failure):
            throw NSError(
                domain: "SpellType.InferenceWarmUp",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: failure.reason]
            )
        }
        guard let healingRawPrefix = preparedPrompt.healingRawPrefix else {
            throw InferenceWarmUpProfile.ProfileError.tokenHealingUnavailable
        }
        let warmTokens = try InferenceWarmUpProfile.selectedPromptTokens(
            from: preparedPrompt.promptTokens
        )
        let warmPreparedPrompt = InferencePreparedPrompt(
            promptTokens: warmTokens,
            encodedTokenCount:
                preparedPrompt.encodedTokenCount,
            healingDecodedPrefix: preparedPrompt.healingDecodedPrefix,
            healingVisiblePrefix: preparedPrompt.healingVisiblePrefix,
            healingRawPrefix: preparedPrompt.healingRawPrefix,
            tokenHealingMode: preparedPrompt.tokenHealingMode,
            tokenHealingRolledBackTokens: preparedPrompt.tokenHealingRolledBackTokens,
            syntheticAnchorTokenCount: preparedPrompt.syntheticAnchorTokenCount,
            capacityFacts: nil
        )
        let generationBudget = InferenceGenerationBudget(
            requestedVisibleTokenLimit: InferenceWarmUpProfile.sampling.maxGenerationTokens,
            preparedPrompt: warmPreparedPrompt
        )
        guard runtimeLimits.canFit(
            promptTokenCount: warmTokens.count,
            reservedGenerationTokenCount:
                generationBudget.iteratorTokenLimit
        )
        else {
            throw InferenceWarmUpProfile
                .ProfileError
                .contextCapacityExceeded
        }
        let warmInput = LMInput(tokens: MLXArray(warmTokens))
        let warmParameters = InferenceGenerationParameters.make(
            sampling: InferenceWarmUpProfile.sampling
        )
        let evidenceTrace = InferenceLogProbTrace()
        let evidenceSampler = DeterministicModelEvidenceSampler(
            evidenceTrace: evidenceTrace
        )
        let healingConstraintCounter = TokenHealingConstraintCounter()
        let tokenizer = context.tokenizer
        guard let safeTerminationTokenId = Self.safeTerminationTokenId(
            tokenizer: tokenizer,
            modelConfiguration: context.configuration,
            model: context.model
        ) else {
            throw NSError(
                domain: "SpellType.InferenceWarmUp",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Tokenizer has no exact generation termination token",
                ]
            )
        }
        let padTokenId = Self.exactPadTokenId(tokenizer: tokenizer)
        let rawEvidenceProcessor = RawValidVocabularyEvidenceProcessor(
            convertIdToToken: { @Sendable id in tokenizer.convertIdToToken(id) },
            vocabularyIdentifier: vocabularyIdentifier,
            excludedPadTokenId: padTokenId,
            safeTerminationTokenId: safeTerminationTokenId,
            evidenceTrace: evidenceTrace
        )
        let processor = TokenPrefixHealingProcessor(
            targetRawPrefix: healingRawPrefix,
            convertIdToToken: { @Sendable id in tokenizer.convertIdToToken(id) },
            vocabularyIdentifier: vocabularyIdentifier,
            inner: rawEvidenceProcessor,
            constraintCounter: healingConstraintCounter,
            evidenceTrace: evidenceTrace
        )
        let localCache = context.model.newCache(parameters: warmParameters)
        var warmStepper = try InferenceDemandDrivenTokenStepper(
            input: warmInput,
            model: context.model,
            cache: localCache,
            processor: processor,
            sampler: evidenceSampler,
            prefillStepSize: InferenceWarmUpProfile.sampling.prefillStepSize
        )
        let result = InferenceTextGenerationConsumer.consume(
            stepper: &warmStepper,
            modelConfiguration: context.configuration,
            tokenizer: context.tokenizer,
            maximumSampleCount: generationBudget.iteratorTokenLimit,
            includeStopToken: InferenceWarmUpProfile.includeStopToken,
            visibleTokenBudget: generationBudget.visibleTokenLimit,
            healingReplayTokenLimit: generationBudget.replayHeadroomTokenLimit,
            healingTrace: healingConstraintCounter
        )
        #if DEBUG
        assert(
            warmStepper.sampledTokenCount == evidenceSampler.tokenCount
        )
        #endif
        guard let result,
              InferenceWarmUpProfile.generationExecuted(
                  tokenCount: result.tokenCount,
                  visibleText: result.text
              ) else {
            throw InferenceWarmUpProfile.ProfileError.emptyGeneration
        }
        _ = evidenceTrace.bindSampledTokenIDs(result.sampledTokenIDs)
        let warmSampleRange = 0..<evidenceTrace.tokenCount
        guard evidenceTrace.generationVocabularyMaskWasAppliedToAllSamples(
            range: warmSampleRange
        ),
        evidenceTrace.generationVocabularyFailureCount(range: warmSampleRange) == 0 else {
            throw InferenceWarmUpProfile.ProfileError.invalidGenerationVocabulary
        }
        let constraintCounts = healingConstraintCounter.counts(upTo: result.tokenCount)
        _ = InferenceExecutionFacts.build(
            evidenceSampler: evidenceSampler,
            generatedTokenCount: result.tokenCount,
            preparedPrompt: warmPreparedPrompt,
            pureHealingReplayTokenCount: constraintCounts.pureReplay,
            visibleHealingConstrainedTokenCount: constraintCounts.visibleConstrained,
            rawContinuation: result.text,
            tokenTextSegments: result.tokenTextSegments,
            sampledTokenIDs: result.sampledTokenIDs,
            generationBudget: generationBudget,
            generationTermination: result.termination,
            nonReplaySampledTokenCount: result.nonReplaySampledTokenCount,
            healingTrace: healingConstraintCounter
        )
    }

    /// Executes a resolved request and returns the model continuation plus
    /// model/runtime facts.
    ///
    /// The engine executes the request's concrete knobs; it does not consult caller
    /// settings or apply display/post-processing policy.
    func executeRaw(
        request: InferenceExecutionRequest,
        onProvenPrefix:
            (@Sendable (InferenceProvenPrefixProgress) -> Void)?
    ) async -> InferenceExecutionResult {
        let outcome = await executeRawInternal(
            request: request,
            onProvenPrefix: onProvenPrefix
        )
        if let result = outcome.execution {
            return InferenceExecutionResult(
                status: outcome.status,
                continuation: result.continuation,
                rawContinuation: result.rawContinuation,
                tokenDistributionFacts: result.tokenDistributionFacts,
                reason: outcome.reason,
                tokenHealing: result.tokenHealing,
                promptCapacityFacts:
                    result.promptCapacityFacts,
                cacheFacts: outcome.cacheFacts ?? result.cacheFacts,
                timingFacts: result.timingFacts,
                modelReleaseDescriptor: loadedModelReleaseDescriptor
            )
        }
        return InferenceExecutionResult(
            status: outcome.status,
            reason: outcome.reason,
            promptCapacityFacts:
                outcome.promptCapacityFacts,
            cacheFacts: outcome.cacheFacts,
            timingFacts: outcome.timingFacts,
            modelReleaseDescriptor: loadedModelReleaseDescriptor
        )
    }

    private func executeRawInternal(
        request: InferenceExecutionRequest,
        onProvenPrefix:
            (@Sendable (InferenceProvenPrefixProgress) -> Void)?
    ) async -> RawExecutionOutcome {
        interactiveExecutionGeneration &+= 1
        if interactiveExecutionGeneration == 0 {
            interactiveExecutionGeneration = 1
        }
        lastInteractiveActivityUptime = ProcessInfo.processInfo.systemUptime
        lastMicroPrewarmAttemptUptime = nil
        lastMicroPrewarmCompletionUptime = nil
        microPrewarmTask?.cancel()
        defer {
            lastInteractiveActivityUptime = ProcessInfo.processInfo.systemUptime
        }
        defer { clearCachePreservation(for: request.cancellationID) }
        let text = request.text
        let sampling = request.sampling

        if Task.isCancelled {
            return .cancelled("taskCancelledBeforeModelWork")
        }

        if isLoadFailed {
            return .skipped("modelLoadFailed")
        }

        guard let modelContext = modelContext,
              let modelRuntimeLimits =
                modelRuntimeLimits,
              let releaseDescriptor = loadedModelReleaseDescriptor,
              isLoaded else {
            return .skipped("modelNotLoaded")
        }
        let preparationModelLoadGeneration =
            modelLoadGeneration
        var timingRecorder = InferenceExecutionTimingRecorder()
        timingRecorder.start(.promptPreparation)
        let prepared: InferencePreparedPrompt
        switch await preparePromptForExecution(
            text: text,
            requiredTextSuffix:
                request.requiredTextSuffix,
            capacityFallbackText:
                request.capacityFallbackText,
            sampling: sampling,
            modelContext: modelContext,
            runtimeLimits: modelRuntimeLimits,
            vocabularyIdentifier:
                releaseDescriptor.identity
        ) {
        case .success(let value):
            prepared = value
        case .failure(let failure):
            timingRecorder.finish(.promptPreparation)
            return RawExecutionOutcome(
                status: failure.status,
                reason: failure.reason,
                execution: nil,
                promptCapacityFacts:
                    failure.capacityFacts,
                cacheFacts: nil,
                timingFacts: timingRecorder.facts()
            )
        }
        timingRecorder.finish(.promptPreparation)

        if Task.isCancelled {
            return .cancelled(
                "taskCancelledAfterTokenization",
                promptCapacityFacts:
                    prepared.capacityFacts,
                timingFacts: timingRecorder.facts()
            )
        }
        guard await acquireInferenceSlot() else {
            return .cancelled(
                "taskCancelledWaitingForInferenceSlot",
                promptCapacityFacts:
                    prepared.capacityFacts,
                timingFacts: timingRecorder.facts()
            )
        }
        defer { releaseInferenceSlot() }
        guard preparationModelLoadGeneration ==
                modelLoadGeneration,
              isLoaded else {
            return .skipped(
                "modelChangedDuringPromptPreparation",
                promptCapacityFacts:
                    prepared.capacityFacts,
                timingFacts: timingRecorder.facts()
            )
        }
        if Task.isCancelled {
            return .cancelled(
                "taskCancelledAfterInferenceSlotAcquisition",
                promptCapacityFacts:
                    prepared.capacityFacts,
                timingFacts: timingRecorder.facts()
            )
        }

        var currentCacheFacts:
            InferenceExecutionCacheFacts?
        do {
            let pendingInvalidationConsumed =
                invalidateCacheIfRequested()
            let promptTokens = prepared.promptTokens
            let healingRawPrefix = prepared.healingRawPrefix

            // Use caller-resolved sampling parameters for generation.
            let parameters = InferenceGenerationParameters.make(sampling: sampling)
            let generationBudget = InferenceGenerationBudget(
                requestedVisibleTokenLimit: sampling.maxGenerationTokens,
                preparedPrompt: prepared
            )
            if Task.isCancelled {
                return .cancelled(
                    "taskCancelledBeforeCachePreparation",
                    promptCapacityFacts:
                        prepared.capacityFacts,
                    timingFacts: timingRecorder.facts()
                )
            }

            // Prompt cache reuse: compare the new prompt tokens against the
            // tokens already sitting in the persistent KV cache from the
            // previous inference. The longest common prefix determines how much
            // cache we keep; the remainder is fed fresh through the model.
            //
            // Safety belt: the deferred cleanup below ensures a cancelled or
            // early-returned execution cannot leave the prompt cache populated
            // with prompt tokens plus generated tokens. Flipped to true only
            // after cache finalization runs; otherwise the defer invalidates.
            var cacheFinalized = false
            defer {
                if !cacheFinalized { invalidateCache() }
            }
            timingRecorder.start(.cachePreparation)
            let scopeChangedInvalidatedCache = promptCache.updateScope(request.cacheScope)
            let cachePreparation = promptCache.prepareForPrompt(
                promptTokens: promptTokens,
                model: modelContext.model,
                parameters: parameters,
                scopeChangedInvalidatedCache: scopeChangedInvalidatedCache,
                pendingInvalidationConsumed: pendingInvalidationConsumed
            )
            let reusedCache = cachePreparation.cache
            let deltaTokens = cachePreparation.deltaTokens
            timingRecorder.finish(.cachePreparation)
            var cacheFacts = cachePreparation.facts
            currentCacheFacts = cacheFacts
            if Task.isCancelled {
                if shouldPreserveCacheOnCancel(for: request.cancellationID) {
                    timingRecorder.start(.cacheFinalization)
                    let finalizedCache = promptCache.finalizePreparedPrefix(
                        promptTokens: promptTokens,
                        prefixTokenCount: cacheFacts.commonPrefixTokenCount
                    )
                    timingRecorder.finish(.cacheFinalization)
                    cacheFinalized = finalizedCache
                    cacheFacts = cacheFacts.withFinalizedCache(finalizedCache)
                    currentCacheFacts = cacheFacts
                }
                return .cancelled(
                    "taskCancelledAfterCachePreparation",
                    promptCapacityFacts:
                        prepared.capacityFacts,
                    cacheFacts: cacheFacts,
                    timingFacts: timingRecorder.facts()
                )
            }
            timingRecorder.start(.iteratorPreparation)
            let input = LMInput(tokens: MLXArray(deltaTokens))

            let evidenceTrace = InferenceLogProbTrace(
                evidenceCollectionMode: request.evidenceCollectionMode
            )
            let evidenceSampler = DeterministicModelEvidenceSampler(
                evidenceTrace: evidenceTrace
            )

            // Capture unmodified base-model evidence, then exclude padded output
            // rows before optional healing. No repetition processor participates.
            let processor: (any LogitProcessor)?
            let healingConstraintCounter: TokenHealingConstraintCounter?
            let tokenizer = modelContext.tokenizer
            guard let safeTerminationTokenId = Self.safeTerminationTokenId(
                tokenizer: tokenizer,
                modelConfiguration: modelContext.configuration,
                model: modelContext.model
            ) else {
                return .failed(
                    "generationVocabularySafeTerminationUnavailable",
                    promptCapacityFacts:
                        prepared.capacityFacts,
                    cacheFacts: currentCacheFacts,
                    timingFacts: timingRecorder.facts()
                )
            }
            let rawEvidenceProcessor = RawValidVocabularyEvidenceProcessor(
                convertIdToToken: { @Sendable id in tokenizer.convertIdToToken(id) },
                vocabularyIdentifier: releaseDescriptor.identity,
                excludedPadTokenId: Self.exactPadTokenId(tokenizer: tokenizer),
                safeTerminationTokenId: safeTerminationTokenId,
                evidenceTrace: evidenceTrace
            )
            if let rawPrefix = healingRawPrefix {
                let counter = TokenHealingConstraintCounter()
                healingConstraintCounter = counter
                // The tokenizer is accessed sequentially within the synchronous
                // demand-driven generation loop — no concurrent access.
                // The @Sendable annotation on the closure is required by
                // TokenHealingProcessor's API, but the closure only executes on the
                // same actor during token generation.
                processor = TokenPrefixHealingProcessor(
                    targetRawPrefix: rawPrefix,
                    convertIdToToken: { @Sendable id in tokenizer.convertIdToToken(id) },
                    vocabularyIdentifier: releaseDescriptor.identity,
                    inner: rawEvidenceProcessor,
                    constraintCounter: counter,
                    evidenceTrace: evidenceTrace
                )
            } else {
                healingConstraintCounter = nil
                processor = rawEvidenceProcessor
            }

            // The demand-driven stepper returns the already sampled token before
            // evaluating its successor. Passing the persistent cache lets prompt
            // prefill extend exact reusable state without allowing generation to
            // run ahead of the visible consumer.
            var tokenStepper = try InferenceDemandDrivenTokenStepper(
                input: input,
                model: modelContext.model,
                cache: reusedCache,
                processor: processor,
                sampler: evidenceSampler,
                prefillStepSize: sampling.prefillStepSize
            )
            timingRecorder.finish(.iteratorPreparation)
            if Task.isCancelled {
                #if DEBUG
                assert(tokenStepper.hasNoSpeculativeLookahead)
                assert(
                    tokenStepper.sampledTokenCount ==
                        evidenceSampler.tokenCount
                )
                #endif
                if shouldPreserveCacheOnCancel(for: request.cancellationID) {
                    timingRecorder.start(.cacheFinalization)
                    let finalizedCache = promptCache.finalizeAfterGeneration(
                        promptTokens: promptTokens
                    )
                    timingRecorder.finish(.cacheFinalization)
                    cacheFinalized = finalizedCache
                    cacheFacts = cacheFacts.withFinalizedCache(finalizedCache)
                    currentCacheFacts = cacheFacts
                }
                return .cancelled(
                    "taskCancelledAfterGenerationPreparation",
                    promptCapacityFacts:
                        prepared.capacityFacts,
                    cacheFacts: cacheFacts,
                    timingFacts: timingRecorder.facts()
                )
            }

            timingRecorder.start(.generation)
            if Task.isCancelled {
                timingRecorder.finish(.generation)
                if shouldPreserveCacheOnCancel(for: request.cancellationID) {
                    timingRecorder.start(.cacheFinalization)
                    let finalizedCache = promptCache.finalizeAfterGeneration(
                        promptTokens: promptTokens
                    )
                    timingRecorder.finish(.cacheFinalization)
                    cacheFinalized = finalizedCache
                    cacheFacts = cacheFacts.withFinalizedCache(finalizedCache)
                    currentCacheFacts = cacheFacts
                }
                return .cancelled(
                    "taskCancelledBeforeGeneration",
                    promptCapacityFacts:
                        prepared.capacityFacts,
                    cacheFacts: cacheFacts,
                    timingFacts: timingRecorder.facts()
                )
            }

            let decodedPrefixObserver: (
                @Sendable (
                    InferenceTextGenerationConsumer
                        .DecodedPrefixSnapshot
                ) -> Void
            )?
            if onProvenPrefix != nil {
                decodedPrefixObserver = { snapshot in
                    guard evidenceTrace.bindSampledTokenIDs(
                        snapshot.sampledTokenIDs
                    ) else {
                        return
                    }
                    if let onProvenPrefix {
                        let frozenEvidence = evidenceTrace.frozenPrefix(
                            upTo: snapshot.sampledTokenCount
                        )
                        guard let provenProgress =
                                InferenceExecutionFacts
                                    .provenPrefixProgress(
                                        logProbTrace: frozenEvidence,
                                        rawPrefix: snapshot.rawPrefix,
                                        sampledTokenCount:
                                            snapshot.sampledTokenCount,
                                        sampledTokenIDs:
                                            snapshot.sampledTokenIDs,
                                        nonReplaySampledTokenCount:
                                            snapshot
                                                .nonReplaySampledTokenCount,
                                        tokenTextSegments:
                                            snapshot.tokenTextSegments,
                                        preparedPrompt: prepared,
                                        generationBudget:
                                            generationBudget,
                                        healingTrace:
                                            healingConstraintCounter
                                    ) else {
                            return
                        }
                        onProvenPrefix(provenProgress)
                    }
                }
            } else {
                decodedPrefixObserver = nil
            }
            let generationResult = InferenceTextGenerationConsumer.consume(
                stepper: &tokenStepper,
                modelConfiguration: modelContext.configuration,
                tokenizer: modelContext.tokenizer,
                maximumSampleCount: generationBudget.iteratorTokenLimit,
                visibleTokenBudget: generationBudget.visibleTokenLimit,
                healingReplayTokenLimit: generationBudget.replayHeadroomTokenLimit,
                healingTrace: healingConstraintCounter,
                onDecodedPrefix: decodedPrefixObserver
            )
            #if DEBUG
            assert(
                tokenStepper.sampledTokenCount ==
                    evidenceSampler.tokenCount
            )
            #endif
            timingRecorder.finish(.generation)

            let rawContinuation: String
            let tokenCount: Int
            if let result = generationResult {
                rawContinuation = result.text
                tokenCount = result.tokenCount
            } else {
                rawContinuation = ""
                tokenCount = 0
            }

            if Task.isCancelled {
                if shouldPreserveCacheOnCancel(for: request.cancellationID) {
                    timingRecorder.start(.cacheFinalization)
                    let finalizedCache = promptCache.finalizeAfterGeneration(promptTokens: promptTokens)
                    timingRecorder.finish(.cacheFinalization)
                    cacheFinalized = finalizedCache
                    cacheFacts = cacheFacts.withFinalizedCache(finalizedCache)
                    currentCacheFacts = cacheFacts
                }
                return .cancelled(
                    "taskCancelledDuringGeneration",
                    promptCapacityFacts:
                        prepared.capacityFacts,
                    cacheFacts: cacheFacts,
                    timingFacts: timingRecorder.facts()
                )
            }

            // Cache bookkeeping: trim the generated-token tail off the cache so
            // only the prompt portion remains for the next inference. Done
            // unconditionally so cache state depends only on model execution.
            // Must happen before any early-return path below. The demand-driven
            // stepper is synchronous, so generation cannot mutate the cache
            // after this point.
            timingRecorder.start(.cacheFinalization)
            let finalizedCache = promptCache.finalizeAfterGeneration(promptTokens: promptTokens)
            timingRecorder.finish(.cacheFinalization)
            cacheFinalized = finalizedCache
            cacheFacts = cacheFacts.withFinalizedCache(finalizedCache)
            currentCacheFacts = cacheFacts

            // A first-sample EOS/UNK is a real empty model continuation. The
            // consumer returns completion facts even though it exposes no token.
            guard let generationResult else {
                return .skipped(
                    "emptyGeneration",
                    promptCapacityFacts:
                        prepared.capacityFacts,
                    cacheFacts: cacheFacts,
                    timingFacts: timingRecorder.facts()
                )
            }

            let healingConstraintCounts = healingConstraintCounter?.counts(upTo: tokenCount)
            let pureHealingReplayTokenCount = healingConstraintCounts?.pureReplay ?? 0
            let visibleHealingConstrainedTokenCount = healingConstraintCounts?.visibleConstrained ?? 0
            _ = evidenceTrace.bindSampledTokenIDs(
                generationResult.sampledTokenIDs
            )
            let executionFacts = InferenceExecutionFacts.build(
                evidenceSampler: evidenceSampler,
                generatedTokenCount: tokenCount,
                preparedPrompt: prepared,
                pureHealingReplayTokenCount: pureHealingReplayTokenCount,
                visibleHealingConstrainedTokenCount: visibleHealingConstrainedTokenCount,
                rawContinuation: rawContinuation,
                tokenTextSegments: generationResult.tokenTextSegments,
                sampledTokenIDs: generationResult.sampledTokenIDs,
                generationBudget: generationBudget,
                generationTermination: generationResult.termination,
                nonReplaySampledTokenCount: generationResult.nonReplaySampledTokenCount,
                healingTrace: healingConstraintCounter
            )
            let tokenDistributionFacts = executionFacts.tokenDistributionFacts
            let safeContinuation = executionFacts.continuation
            let timingFacts = timingRecorder.facts(
                modelPromptTimeSeconds: generationResult.modelPromptTimeSeconds,
                modelGenerationTimeSeconds: generationResult.modelGenerationTimeSeconds
            )

            return .success(RawExecution(
                continuation: safeContinuation,
                rawContinuation: rawContinuation,
                tokenDistributionFacts: tokenDistributionFacts,
                tokenHealing: executionFacts.tokenHealing,
                promptCapacityFacts:
                    prepared.capacityFacts,
                cacheFacts: cacheFacts,
                timingFacts: timingFacts
            ))

        } catch {
            // Cache invalidation is handled by the `cacheFinalized`-guarded
            // defer in the `do` block above, which fires on throw before the
            // catch body runs.
            return .failed(
                "generationError",
                promptCapacityFacts:
                    prepared.capacityFacts,
                cacheFacts: currentCacheFacts,
                timingFacts: timingRecorder.facts()
            )
        }
    }

    private func acquireInferenceSlot() async -> Bool {
        guard !Task.isCancelled else { return false }

        guard isInferencing else {
            isInferencing = true
            return true
        }

        let waiterID = nextInferenceSlotWaiterID
        nextInferenceSlotWaiterID += 1
        let acquired = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if !isInferencing {
                    isInferencing = true
                    continuation.resume(returning: true)
                } else {
                    inferenceSlotWaiters.append(InferenceSlotWaiter(
                        id: waiterID,
                        continuation: continuation
                    ))
                }
            }
        } onCancel: {
            Task { [weak self] in
                await self?.cancelInferenceSlotWaiter(waiterID)
            }
        }

        guard acquired else { return false }
        guard !Task.isCancelled else {
            releaseInferenceSlot()
            return false
        }
        return true
    }

    func microPrewarmIfProlongedIdle(
        minimumIdleDurationSeconds: TimeInterval
    ) async -> InferenceMicroPrewarmResult {
        let now = ProcessInfo.processInfo.systemUptime
        let idleReferenceUptime = max(
            lastInteractiveActivityUptime,
            lastMicroPrewarmCompletionUptime ?? 0,
            cancellationRegistry.interactiveInputUptime() ?? 0
        )
        let idleSeconds = max(0, now - idleReferenceUptime)
        let idleMilliseconds = idleSeconds * 1_000
        guard isLoaded, !isLoadFailed, modelContext != nil else {
            return InferenceMicroPrewarmResult(
                status: .skippedModelUnavailable,
                idleMilliseconds: idleMilliseconds,
                durationMilliseconds: 0,
                generatedTokenCount: 0,
                reason: "modelUnavailable"
            )
        }
        guard idleSeconds >= max(0, minimumIdleDurationSeconds) else {
            return InferenceMicroPrewarmResult(
                status: .skippedNotIdle,
                idleMilliseconds: idleMilliseconds,
                durationMilliseconds: 0,
                generatedTokenCount: 0,
                reason: "idleThresholdNotReached"
            )
        }

        let generation = interactiveExecutionGeneration
        if let microPrewarmTask,
           microPrewarmTaskGeneration == generation {
            return await microPrewarmTask.value
        }
        if let lastMicroPrewarmAttemptUptime,
           now - lastMicroPrewarmAttemptUptime <
               Self.microPrewarmAttemptCooldownSeconds {
            return InferenceMicroPrewarmResult(
                status: .skippedAlreadyAttempted,
                idleMilliseconds: idleMilliseconds,
                durationMilliseconds: 0,
                generatedTokenCount: 0,
                reason: "idleAttemptCooldownActive"
            )
        }

        lastMicroPrewarmAttemptUptime = now
        let task = Task { [weak self] in
            guard let self else {
                return InferenceMicroPrewarmResult(
                    status: .failed,
                    idleMilliseconds: idleMilliseconds,
                    durationMilliseconds: 0,
                    generatedTokenCount: 0,
                    reason: "workerReleased"
                )
            }
            return await self.runMicroPrewarm(idleMilliseconds: idleMilliseconds)
        }
        microPrewarmTask = task
        microPrewarmTaskGeneration = generation
        let cancellationID = UUID().uuidString
        microPrewarmCancellationID = cancellationID
        cancellationRegistry.registerMicroPrewarmCancellation(
            id: cancellationID,
            cancel: { task.cancel() }
        )
        let result = await task.value
        if microPrewarmTaskGeneration == generation {
            microPrewarmTask = nil
            microPrewarmTaskGeneration = nil
        }
        if microPrewarmCancellationID == cancellationID {
            cancellationRegistry.clearMicroPrewarmCancellation(id: cancellationID)
            microPrewarmCancellationID = nil
        }
        if result.status == .completed {
            lastMicroPrewarmCompletionUptime =
                ProcessInfo.processInfo.systemUptime
        }
        return result
    }

    private func runMicroPrewarm(
        idleMilliseconds: Double
    ) async -> InferenceMicroPrewarmResult {
        let startedAt = ProcessInfo.processInfo.systemUptime
        guard await acquireInferenceSlot() else {
            return InferenceMicroPrewarmResult(
                status: .cancelledForInteractiveExecution,
                idleMilliseconds: idleMilliseconds,
                durationMilliseconds: (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000,
                generatedTokenCount: 0,
                reason: "cancelledWaitingForInferenceSlot"
            )
        }
        defer { releaseInferenceSlot() }
        guard !Task.isCancelled,
              let modelContext,
              let modelRuntimeLimits,
              let releaseDescriptor = loadedModelReleaseDescriptor,
              isLoaded else {
            return InferenceMicroPrewarmResult(
                status: Task.isCancelled ? .cancelledForInteractiveExecution : .skippedModelUnavailable,
                idleMilliseconds: idleMilliseconds,
                durationMilliseconds: (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000,
                generatedTokenCount: 0,
                reason: Task.isCancelled ? "cancelledBeforeModelWork" : "modelUnavailable"
            )
        }

        do {
            let prepared: InferencePreparedPrompt
            switch await preparePrompt(
                text: Self.microPrewarmPrompt,
                modelContext: modelContext,
                vocabularyIdentifier:
                    releaseDescriptor.identity
            ) {
            case .success(let value):
                prepared = value
            case .failure(let failure):
                return InferenceMicroPrewarmResult(
                    status: .failed,
                    idleMilliseconds: idleMilliseconds,
                    durationMilliseconds: (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000,
                    generatedTokenCount: 0,
                    reason: failure.reason
                )
            }

            let sampling = Self.microPrewarmSampling
            let parameters = InferenceGenerationParameters.make(sampling: sampling)
            let generationBudget = InferenceGenerationBudget(
                requestedVisibleTokenLimit: 1,
                preparedPrompt: prepared
            )
            guard modelRuntimeLimits.canFit(
                promptTokenCount:
                    prepared.promptTokens.count,
                reservedGenerationTokenCount:
                    generationBudget
                        .iteratorTokenLimit
            )
            else {
                return InferenceMicroPrewarmResult(
                    status: .failed,
                    idleMilliseconds:
                        idleMilliseconds,
                    durationMilliseconds:
                        (ProcessInfo.processInfo
                            .systemUptime -
                            startedAt) * 1_000,
                    generatedTokenCount: 0,
                    reason:
                        "promptContextCapacityExceeded"
                )
            }
            let input = LMInput(tokens: MLXArray(prepared.promptTokens))
            let evidenceTrace = InferenceLogProbTrace()
            let evidenceSampler = DeterministicModelEvidenceSampler(
                evidenceTrace: evidenceTrace
            )
            let tokenizer = modelContext.tokenizer
            guard let safeTerminationTokenId = Self.safeTerminationTokenId(
                tokenizer: tokenizer,
                modelConfiguration: modelContext.configuration,
                model: modelContext.model
            ) else {
                return InferenceMicroPrewarmResult(
                    status: .failed,
                    idleMilliseconds: idleMilliseconds,
                    durationMilliseconds:
                        (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000,
                    generatedTokenCount: 0,
                    reason: "generationVocabularySafeTerminationUnavailable"
                )
            }
            let processor = RawValidVocabularyEvidenceProcessor(
                convertIdToToken: { @Sendable id in tokenizer.convertIdToToken(id) },
                vocabularyIdentifier: releaseDescriptor.identity,
                excludedPadTokenId: Self.exactPadTokenId(tokenizer: tokenizer),
                safeTerminationTokenId: safeTerminationTokenId,
                evidenceTrace: evidenceTrace
            )
            // Deliberately local: idle prewarming must never mutate, invalidate,
            // or become reusable through the persistent prompt cache.
            let localCache = modelContext.model.newCache(parameters: parameters)
            var tokenStepper = try InferenceDemandDrivenTokenStepper(
                input: input,
                model: modelContext.model,
                cache: localCache,
                processor: processor,
                sampler: evidenceSampler,
                prefillStepSize: sampling.prefillStepSize
            )
            let generationResult = InferenceTextGenerationConsumer.consume(
                stepper: &tokenStepper,
                modelConfiguration: modelContext.configuration,
                tokenizer: modelContext.tokenizer,
                maximumSampleCount: generationBudget.iteratorTokenLimit,
                includeStopToken: true,
                visibleTokenBudget: 1
            )
            #if DEBUG
            assert(
                tokenStepper.sampledTokenCount ==
                    evidenceSampler.tokenCount
            )
            #endif
            let durationMilliseconds =
                (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
            if Task.isCancelled {
                return InferenceMicroPrewarmResult(
                    status: .cancelledForInteractiveExecution,
                    idleMilliseconds: idleMilliseconds,
                    durationMilliseconds: durationMilliseconds,
                    generatedTokenCount: generationResult?.tokenCount ?? 0,
                    reason: "cancelledDuringGeneration"
                )
            }
            return InferenceMicroPrewarmResult(
                status: .completed,
                idleMilliseconds: idleMilliseconds,
                durationMilliseconds: durationMilliseconds,
                generatedTokenCount: generationResult?.tokenCount ?? 0
            )
        } catch {
            return InferenceMicroPrewarmResult(
                status: Task.isCancelled ? .cancelledForInteractiveExecution : .failed,
                idleMilliseconds: idleMilliseconds,
                durationMilliseconds: (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000,
                generatedTokenCount: 0,
                reason: Task.isCancelled ? "cancelledDuringPreparation" : "generationError"
            )
        }
    }

    private func releaseInferenceSlot() {
        if !resumeNextInferenceSlotWaiter() {
            isInferencing = false
        }
    }

    private func cancelInferenceSlotWaiter(_ waiterID: UInt64) {
        guard let index = inferenceSlotWaiters.firstIndex(where: { $0.id == waiterID }) else {
            return
        }
        let waiter = inferenceSlotWaiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    @discardableResult
    private func resumeNextInferenceSlotWaiter() -> Bool {
        guard !inferenceSlotWaiters.isEmpty else { return false }
        let waiter = inferenceSlotWaiters.removeFirst()
        isInferencing = true
        waiter.continuation.resume(returning: true)
        return true
    }

    /// Unloads the model from memory, freeing the model's GPU/Metal allocation.
    /// Call `load()` to reload before executing requests.
    func unload() async {
        guard isLoaded else { return }
        guard await acquireInferenceSlot() else { return }
        defer { releaseInferenceSlot() }
        guard isLoaded else { return }
        modelLoadGeneration &+= 1
        if modelLoadGeneration == 0 {
            modelLoadGeneration = 1
        }
        invalidateCache()
        modelContext = nil
        modelRuntimeLimits = nil
        loadedModelReleaseDescriptor = nil
        await promptTokenizationCoordinator
            .reset()
        InferenceRuntimeMemoryPolicy.clearRecyclableBuffers()
        isLoaded = false
        isLoadFailed = false
        lastLoadFailureDescription = nil
    }

    /// Returns whether the model is currently loaded and ready.
    var ready: Bool {
        isLoaded
    }

}
