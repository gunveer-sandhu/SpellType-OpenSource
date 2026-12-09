import CoreFoundation
import Foundation

import SpellTypeAutoComplete
import SpellTypeInferenceContracts
import SpellTypeModel

@MainActor
public protocol AutocompleteModelExecuting: AnyObject {
    func execute(
        _ request: AutocompleteModelRequest,
        traceId: String?
    ) async -> AutocompleteModelExecutionOutcome

    /// Cancel the current in-flight execution with the given cache policy.
    /// AC owns the cache decision; the executor owns the mechanism.
    func cancelExecution(requestID: UInt64?, cachePolicy: AutocompleteCancellationCachePolicy)
}

/// Optional progressive capability. Only exact, cumulative proven prefixes
/// cross this boundary; decoded divergence-only snapshots remain in ModelRuntime.
@MainActor
public protocol AutocompleteProgressiveModelExecuting: AutocompleteModelExecuting {
    func execute(
        _ request: AutocompleteModelRequest,
        traceId: String?,
        onProvenPrefix:
            @escaping @Sendable (AutocompleteProvenModelPrefix) -> Void
    ) async -> AutocompleteModelExecutionOutcome
}

@MainActor
protocol AutocompleteIdleModelPreparing: AnyObject {
    func supportedWritingSurfaceDidFocus(
        token: AutocompleteIdleModelPreparationToken
    )
}

public enum AutocompleteModelExecutionOutcome: Equatable, Sendable {
    case chunk(AutocompleteModelChunk)
    case failed(reason: String)
    case cancelled
}

@MainActor
public final class LocalAutocompleteModelExecutor:
    AutocompleteProgressiveModelExecuting,
    AutocompleteIdleModelPreparing
{
    private static let idlePrewarmThresholdSeconds: TimeInterval = 60
    private static let idlePrewarmFocusDebounceNanoseconds: UInt64 = 80_000_000
    private static var idlePrewarmSignalTask: Task<Void, Never>?
    private static var idlePrewarmSignalGeneration: UInt64 = 0
    private static var interactiveInputCancellationGeneration: UInt64 = 1
    private let engine: InferenceEngine
    private let diagnosticAppBundleId: String?
    private var cancellationIDsByRequestID: [UInt64: InferenceExecutionCancellationID] = [:]

    public init(
        engine: InferenceEngine? = nil,
        diagnosticAppBundleId: String? = nil
    ) {
        self.engine = engine ?? ApplicationModelEngine.current
        self.diagnosticAppBundleId = diagnosticAppBundleId
    }

    public func execute(
        _ request: AutocompleteModelRequest,
        traceId: String?
    ) async -> AutocompleteModelExecutionOutcome {
        await execute(request, traceId: traceId, onProvenPrefix: { _ in })
    }

    public func execute(
        _ request: AutocompleteModelRequest,
        traceId: String?,
        onProvenPrefix:
            @escaping @Sendable (AutocompleteProvenModelPrefix) -> Void
    ) async -> AutocompleteModelExecutionOutcome {
        Self.cancelIdlePreparationForInteractiveInput()
        guard !Task.isCancelled else {
            record(
                "runtimePipeline.model.executeCancelledBeforeStart",
                traceId: traceId,
                fields: RuntimePipelineDiagnostics.modelRequestFields(request)
            )
            return .cancelled
        }
        #if DEBUG
        let span = RuntimePipelineDiagnostics.beginSpan(
            "model.execute",
            appBundleId: diagnosticAppBundleId,
            traceId: traceId,
            budgetMs: 250,
            fields: RuntimePipelineDiagnostics.modelRequestFields(request)
        )
        record(
            "runtimePipeline.model.executeStarted",
            traceId: traceId,
            fields: RuntimePipelineDiagnostics.authoritativeModelExecutionFields(request)
        )
        #endif
        let cancellationID = InferenceExecutionCancellationID(UUID().uuidString)
        cancellationIDsByRequestID[request.id] = cancellationID
        defer {
            if cancellationIDsByRequestID[request.id] == cancellationID {
                cancellationIDsByRequestID[request.id] = nil
            }
        }

        let executionStart = CFAbsoluteTimeGetCurrent()
        let result = await engine.executeRaw(
            request: InferenceExecutionRequest(
                text: request.prompt,
                requiredTextSuffix:
                    request.requiredPromptSuffix,
                capacityFallbackText:
                    request.capacityFallbackPrompt,
                sampling: Self.samplingConfiguration(policy: request.generationPolicy),
                cacheScope: InferenceCacheScope(request.surfaceID),
                cancellationID: cancellationID,
                evidenceCollectionMode: .runtime
            ),
            onProvenPrefix: { progress in
                onProvenPrefix(AutocompleteProvenModelPrefix(
                    requestID: request.id,
                    generatedPrefix: progress.visiblePrefix,
                    sampledTokenCount: progress.sampledTokenCount,
                    facts: progress.tokenDistributionFacts
                ))
            }
        )
        let executionDurationMs = (CFAbsoluteTimeGetCurrent() - executionStart) * 1_000
        #if DEBUG
        if RuntimePipelineDiagnostics.isEnabled {
            var resultFields = RuntimePipelineDiagnostics.modelRequestFields(request)
            let safeContinuation = result.continuation ?? ""
            let rawContinuation = result.rawContinuation ?? ""
            resultFields["status"] = result.status.rawValue
            resultFields["reason"] = result.reason ?? "nil"
            resultFields["durationMs"] = String(executionDurationMs)
            // DiagnosticLog consumes this stable aggregate as the safe,
            // user-visible continuation length.
            resultFields["continuationLength"] = String(safeContinuation.count)
            resultFields["safeContinuationLength"] = String(
                safeContinuation.count
            )
            resultFields["safeContinuation"] =
                RuntimePipelineDiagnostics.text(safeContinuation)
            resultFields["rawContinuationLength"] = String(
                rawContinuation.count
            )
            resultFields["rawContinuation"] =
                RuntimePipelineDiagnostics.text(rawContinuation)
            resultFields.merge(
                RuntimePipelineDiagnostics.tokenDistributionFields(result.tokenDistributionFacts)
            ) { existing, _ in existing }
            resultFields.merge(Self.cacheDiagnosticFields(result.cacheFacts)) { existing, _ in existing }
            resultFields["tokenHealing.mode"] = result.tokenHealing?.mode ?? "nil"
            resultFields["tokenHealing.decodedPrefix"] = result.tokenHealing?.decodedPrefix ?? "nil"
            resultFields["tokenHealing.visiblePrefix"] = result.tokenHealing?.visiblePrefix ?? "nil"
            resultFields["tokenHealing.rawPrefix"] = result.tokenHealing?.rawPrefix ?? "nil"
            resultFields["tokenHealing.rolledBackTokens"] = result.tokenHealing.map {
                String($0.rolledBackTokens)
            } ?? "nil"
            resultFields["tokenHealing.syntheticAnchorTokenCount"] = result.tokenHealing.map {
                String($0.syntheticAnchorTokenCount)
            } ?? "nil"
            resultFields["tokenHealing.pureReplayTokenCount"] = result.tokenHealing.map {
                String($0.pureReplayTokenCount)
            } ?? "nil"
            resultFields["tokenHealing.visibleConstrainedTokenCount"] = result.tokenHealing.map {
                String($0.visibleConstrainedTokenCount)
            } ?? "nil"
            resultFields.merge(
                Self.promptCapacityDiagnosticFields(
                    result.promptCapacityFacts
                )
            ) { existing, _ in existing }
            resultFields.merge(Self.timingDiagnosticFields(result.timingFacts)) { existing, _ in existing }
            span.end(
                status: Task.isCancelled ? "cancelledAfterExecution" : result.status.rawValue,
                fields: resultFields
            )
            record(
                "runtimePipeline.model.executeCompleted",
                traceId: traceId,
                fields: resultFields
            )

            guard !Task.isCancelled else {
                record(
                    "runtimePipeline.model.executeCancelledAfterExecution",
                    traceId: traceId,
                    fields: resultFields
                )
                return .cancelled
            }
        } else {
            guard !Task.isCancelled else { return .cancelled }
        }
        #else
        guard !Task.isCancelled else { return .cancelled }
        #endif

        return Self.executionOutcome(
            status: result.status,
            continuation: result.continuation,
            tokenDistributionFacts: result.tokenDistributionFacts,
            reason: result.reason,
            requestID: request.id
        )
    }

    private nonisolated static func promptCapacityDiagnosticFields(
        _ facts: InferencePromptCapacityFacts?
    ) -> [String: String] {
        guard let facts else {
            return [
                "promptCapacity.outcome": "nil",
                "promptCapacity.source": "nil",
                "promptCapacity.submittedTokenCount":
                    "nil",
                "promptCapacity.selectedTokenCount":
                    "nil",
                "promptCapacity.modelPromptTokenCount":
                    "nil",
                "promptCapacity.reservedGenerationTokenCount":
                    "nil",
                "promptCapacity.maximumContextTokenCount":
                    "nil",
                "promptCapacity.rejectedLargerVariantCount":
                    "nil",
                "promptCapacity.authorizedVariantCount":
                    "nil",
                "promptCapacity.tokenizedVariantCount":
                    "nil",
                "promptCapacity.preTokenizationRejectedVariantCount":
                    "nil",
                "promptCapacity.submittedExceededByteCeiling":
                    "nil",
                "promptCapacity.smallestMeasuredModelPromptTokenCount":
                    "nil",
                "promptCapacity.largestReservedGenerationTokenCount":
                    "nil",
            ]
        }
        switch facts {
        case .selected(let selection):
            return [
                "promptCapacity.outcome": "selected",
                "promptCapacity.source":
                    selection.capacitySource.rawValue,
                "promptCapacity.submittedTokenCount":
                    selection.submittedPromptTokenCount
                        .map(String.init) ??
                        "unmeasuredByteOverflow",
                "promptCapacity.selectedTokenCount":
                    String(
                        selection
                            .selectedVariantTokenCount
                    ),
                "promptCapacity.modelPromptTokenCount":
                    String(
                        selection.modelPromptTokenCount
                    ),
                "promptCapacity.reservedGenerationTokenCount":
                    String(
                        selection
                            .reservedGenerationTokenCount
                    ),
                "promptCapacity.maximumContextTokenCount":
                    String(
                        selection
                            .maximumContextTokenCount
                    ),
                "promptCapacity.rejectedLargerVariantCount":
                    String(
                        selection
                            .rejectedLargerVariantCount
                    ),
                "promptCapacity.authorizedVariantCount":
                    "nil",
                "promptCapacity.tokenizedVariantCount":
                    "nil",
                "promptCapacity.preTokenizationRejectedVariantCount":
                    "nil",
                "promptCapacity.submittedExceededByteCeiling":
                    "nil",
                "promptCapacity.smallestMeasuredModelPromptTokenCount":
                    "nil",
                "promptCapacity.largestReservedGenerationTokenCount":
                    "nil",
            ]

        case .rejected(let rejection):
            return [
                "promptCapacity.outcome": "rejected",
                "promptCapacity.source": "nil",
                "promptCapacity.submittedTokenCount":
                    rejection.submittedPromptTokenCount
                        .map(String.init) ??
                        "unmeasured",
                "promptCapacity.selectedTokenCount":
                    "nil",
                "promptCapacity.modelPromptTokenCount":
                    "nil",
                "promptCapacity.reservedGenerationTokenCount":
                    "nil",
                "promptCapacity.maximumContextTokenCount":
                    String(
                        rejection
                            .maximumContextTokenCount
                    ),
                "promptCapacity.rejectedLargerVariantCount":
                    "nil",
                "promptCapacity.authorizedVariantCount":
                    String(
                        rejection.authorizedVariantCount
                    ),
                "promptCapacity.tokenizedVariantCount":
                    String(
                        rejection.tokenizedVariantCount
                    ),
                "promptCapacity.preTokenizationRejectedVariantCount":
                    String(
                        rejection
                            .preTokenizationRejectedVariantCount
                    ),
                "promptCapacity.submittedExceededByteCeiling":
                    String(
                        rejection
                            .submittedPromptExceededPreTokenizationByteCeiling
                    ),
                "promptCapacity.smallestMeasuredModelPromptTokenCount":
                    rejection
                        .smallestMeasuredModelPromptTokenCount
                        .map(String.init) ?? "nil",
                "promptCapacity.largestReservedGenerationTokenCount":
                    rejection
                        .largestReservedGenerationTokenCount
                        .map(String.init) ?? "nil",
            ]
        }
    }

    private nonisolated static func timingDiagnosticFields(
        _ facts: InferenceExecutionTimingFacts?
    ) -> [String: String] {
        guard let facts else {
            return [
                "timing.promptPreparationMs": "nil",
                "timing.cachePreparationMs": "nil",
                "timing.iteratorPreparationMs": "nil",
                "timing.generationMs": "nil",
                "timing.cacheFinalizationMs": "nil",
                "timing.totalMs": "nil",
                "timing.modelPromptMs": "nil",
                "timing.modelGenerationMs": "nil",
            ]
        }
        var fields: [String: String] = [:]
        fields["timing.promptPreparationMs"] = facts.promptPreparationMilliseconds.map { String($0) }
            ?? "nil"
        fields["timing.cachePreparationMs"] = facts.cachePreparationMilliseconds.map { String($0) }
            ?? "nil"
        fields["timing.iteratorPreparationMs"] = facts.iteratorPreparationMilliseconds.map { String($0) }
            ?? "nil"
        fields["timing.generationMs"] = facts.generationMilliseconds.map { String($0) } ?? "nil"
        fields["timing.cacheFinalizationMs"] = facts.cacheFinalizationMilliseconds.map { String($0) }
            ?? "nil"
        fields["timing.totalMs"] = facts.totalMilliseconds.map { String($0) } ?? "nil"
        if let modelPromptMilliseconds = facts.modelPromptMilliseconds {
            fields["timing.modelPromptMs"] = String(modelPromptMilliseconds)
        } else {
            fields["timing.modelPromptMs"] = "nil"
        }
        if let modelGenerationMilliseconds = facts.modelGenerationMilliseconds {
            fields["timing.modelGenerationMs"] = String(modelGenerationMilliseconds)
        } else {
            fields["timing.modelGenerationMs"] = "nil"
        }
        return fields
    }

    nonisolated static func executionOutcome(
        status: InferenceExecutionResult.Status,
        continuation: String?,
        tokenDistributionFacts: InferenceTokenDistributionFacts?,
        reason: String?,
        requestID: UInt64
    ) -> AutocompleteModelExecutionOutcome {
        switch status {
        case .success:
            return .chunk(AutocompleteModelChunk(
                requestID: requestID,
                text: continuation ?? "",
                facts: tokenDistributionFacts
            ))

        case .skipped:
            let reason = reason ?? "skipped"
            if reason == "emptyGeneration" {
                return .chunk(AutocompleteModelChunk(
                    requestID: requestID,
                    text: "",
                    facts: tokenDistributionFacts
                ))
            }
            return .failed(reason: reason)

        case .cancelled:
            return .cancelled

        case .failed:
            return .failed(reason: reason ?? "failed")
        }
    }

    public func cancelExecution(
        requestID: UInt64?,
        cachePolicy: AutocompleteCancellationCachePolicy
    ) {
        let cancellationID = requestID.flatMap { cancellationIDsByRequestID[$0] }
        switch cachePolicy {
        case .preserveCache:
            guard let cancellationID else { return }
            engine.requestCachePreservation(cancellationID: cancellationID)
        case .invalidateCache:
            engine.requestCacheInvalidation(cancellationID: cancellationID)
        }
    }

    /// Signals proven focus in a supported writing surface. This does not
    /// create an autocomplete request or touch app/session
    /// state; ModelRuntime owns the idle proof and isolated execution.
    static func supportedSurfaceDidFocus(
        appBundleId: String?,
        token: AutocompleteIdleModelPreparationToken
    ) {
        guard token.interactiveCancellationGeneration ==
            interactiveInputCancellationGeneration else {
            return
        }
        guard idlePrewarmSignalTask == nil else { return }
        idlePrewarmSignalGeneration &+= 1
        if idlePrewarmSignalGeneration == 0 {
            idlePrewarmSignalGeneration = 1
        }
        let signalGeneration = idlePrewarmSignalGeneration
        #if DEBUG
        RuntimePipelineDiagnostics.record(
            "runtimePipeline.model.idleMicroPrewarmSignalled",
            appBundleId: appBundleId,
            fields: [
                "minimumIdleMs": String(idlePrewarmThresholdSeconds * 1_000),
                "trigger": "supportedSurfaceFocus",
            ]
        )
        #endif
        idlePrewarmSignalTask = Task { @MainActor in
            do {
                try await Task.sleep(
                    nanoseconds: idlePrewarmFocusDebounceNanoseconds
                )
            } catch {
                if idlePrewarmSignalGeneration == signalGeneration {
                    idlePrewarmSignalTask = nil
                }
                return
            }
            guard idlePrewarmSignalGeneration == signalGeneration,
                  token.interactiveCancellationGeneration ==
                      interactiveInputCancellationGeneration,
                  !Task.isCancelled else {
                return
            }
            let result = await ApplicationModelEngine.current
                .microPrewarmIfProlongedIdle(
                minimumIdleDurationSeconds: idlePrewarmThresholdSeconds
            )
            #if DEBUG
            RuntimePipelineDiagnostics.record(
                "runtimePipeline.model.idleMicroPrewarmCompleted",
                appBundleId: appBundleId,
                fields: [
                    "status": result.status.rawValue,
                    "idleMs": String(result.idleMilliseconds),
                    "durationMs": String(result.durationMilliseconds),
                    "generatedTokenCount": String(result.generatedTokenCount),
                    "reason": result.reason ?? "nil",
                    "cacheIsolation": "local",
                    "suggestionRequestCreated": RuntimePipelineDiagnostics.bool(false),
                ]
            )
            #endif
            if idlePrewarmSignalGeneration == signalGeneration {
                idlePrewarmSignalTask = nil
            }
        }
    }

    func supportedWritingSurfaceDidFocus(
        token: AutocompleteIdleModelPreparationToken
    ) {
        Self.supportedSurfaceDidFocus(
            appBundleId: diagnosticAppBundleId,
            token: token
        )
    }

    static var idlePreparationCancellationGeneration: UInt64 {
        interactiveInputCancellationGeneration
    }

    static func cancelIdlePreparationForInteractiveInput() {
        interactiveInputCancellationGeneration &+= 1
        if interactiveInputCancellationGeneration == 0 {
            interactiveInputCancellationGeneration = 1
        }
        idlePrewarmSignalGeneration &+= 1
        if idlePrewarmSignalGeneration == 0 {
            idlePrewarmSignalGeneration = 1
        }
        idlePrewarmSignalTask?.cancel()
        idlePrewarmSignalTask = nil
        ApplicationModelEngine.current
            .cancelMicroPrewarmForInteractiveInput()
    }

    nonisolated static func samplingConfiguration(
        policy: AutocompleteGenerationPolicy
    ) -> InferenceSamplingConfiguration {
        InferenceSamplingConfiguration(
            maxGenerationTokens: policy.maxChunkTokens,
            tokenSelectionStrategy: .deterministicArgmax
        )
    }

    nonisolated private static func cacheDiagnosticFields(
        _ facts: InferenceExecutionCacheFacts?
    ) -> [String: String] {
        guard let facts else {
            return [
                "cache.available": RuntimePipelineDiagnostics.bool(false),
            ]
        }
        return [
            "cache.available": RuntimePipelineDiagnostics.bool(true),
            "cache.promptTokenCount": String(facts.promptTokenCount),
            "cache.cachedPromptTokenCountBefore": String(facts.cachedPromptTokenCountBefore),
            "cache.commonPrefixTokenCount": String(facts.commonPrefixTokenCount),
            "cache.deltaTokenCount": String(facts.deltaTokenCount),
            "cache.trimmedTokenCount": String(facts.trimmedTokenCount),
            "cache.hadCacheBefore": RuntimePipelineDiagnostics.bool(facts.hadCacheBefore),
            "cache.reusedCache": RuntimePipelineDiagnostics.bool(facts.reusedCache),
            "cache.createdFreshCache": RuntimePipelineDiagnostics.bool(facts.createdFreshCache),
            "cache.droppedOutOfSyncCache": RuntimePipelineDiagnostics.bool(facts.droppedOutOfSyncCache),
            "cache.scopeChangedInvalidatedCache": RuntimePipelineDiagnostics.bool(
                facts.scopeChangedInvalidatedCache
            ),
            "cache.pendingInvalidationConsumed": RuntimePipelineDiagnostics.bool(
                facts.pendingInvalidationConsumed
            ),
            "cache.finalizedCache": RuntimePipelineDiagnostics.bool(facts.finalizedCache),
        ]
    }

    private func record(
        _ name: String,
        traceId: String? = nil,
        fields: @autoclosure () -> [String: String] = [:]
    ) {
        #if DEBUG
        guard RuntimePipelineDiagnostics.isEnabled else { return }
        RuntimePipelineDiagnostics.record(
            name,
            appBundleId: diagnosticAppBundleId,
            traceId: traceId,
            fields: fields()
        )
        #else
        _ = name
        _ = traceId
        #endif
    }
}
