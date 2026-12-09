import Foundation
import MLX
import MLXLMCommon
import SpellTypeInferenceContracts
import Tokenizers

/// One valid decoded text span and every raw sampled token required for the
/// streaming decoder to emit it. Byte-level tokenization can buffer multiple
/// samples before producing a single Unicode span.
struct InferenceGeneratedTextSegment: Equatable, Sendable {
    let text: String
    let sampledTokenIndices: [Int]
}

/// A ModelRuntime-owned token stepper that differs from MLX LM's
/// `TokenIterator` in one essential way: returning the current token never
/// computes its successor. The caller explicitly asks for every model step, so
/// a visible-budget or inline-boundary decision cannot leave an unused forward
/// pass running ahead of the autocomplete consumer.
///
/// The prompt, processor, sampler, and cache sequencing mirrors the direct
/// `TokenIterator` initializer used by SpellType. This path deliberately does
/// not enable dynamic KV quantization, matching the previous runtime behavior.
struct InferenceDemandDrivenTokenStepper {
    private let model: any LanguageModel
    private let cache: [KVCache]
    private var processor: (any LogitProcessor)?
    private let sampler: any LogitSampler
    private var state: LMOutput.State?
    private var latestSampledToken: MLXArray?
    private var deliveredLatestSample = false
    #if DEBUG
    private(set) var sampledTokenCount = 0
    private(set) var deliveredTokenCount = 0
    #endif

    #if DEBUG
    private(set) var promptTimeSeconds: TimeInterval?
    private var promptStartedAt: TimeInterval?
    private(set) var modelGenerationTimeSeconds: TimeInterval = 0
    private(set) var demandedSuccessorTokenCount = 0
    #else
    let promptTimeSeconds: TimeInterval? = nil
    let modelGenerationTimeSeconds: TimeInterval? = nil
    #endif

    init(
        input: LMInput,
        model: any LanguageModel,
        cache: [KVCache],
        processor: (any LogitProcessor)?,
        sampler: any LogitSampler,
        prefillStepSize: Int
    ) throws {
        self.model = model
        self.cache = cache
        self.processor = processor
        self.sampler = sampler
        self.state = nil
        self.latestSampledToken = nil
        #if DEBUG
        self.promptTimeSeconds = nil
        self.promptStartedAt = ProcessInfo.processInfo.systemUptime
        self.modelGenerationTimeSeconds = 0
        self.demandedSuccessorTokenCount = 0
        #endif

        try prepare(input: input, prefillStepSize: prefillStepSize)
    }

    /// Returns exactly one sampled token. No later token is evaluated until the
    /// caller invokes this method again.
    mutating func nextToken() -> Int {
        guard let latestSampledToken else {
            preconditionFailure("Demand-driven token stepper was not prepared")
        }

        let token: MLXArray
        #if DEBUG
        let successorStartedAt: TimeInterval?
        #endif
        if deliveredLatestSample {
            #if DEBUG
            successorStartedAt = ProcessInfo.processInfo.systemUptime
            #endif
            token = step(
                previous: LMInput.Text(tokens: latestSampledToken)
            )
            self.latestSampledToken = token
        } else {
            #if DEBUG
            successorStartedAt = nil
            #endif
            deliveredLatestSample = true
            token = latestSampledToken
        }
        let tokenID = token.item(Int.self)
        #if DEBUG
        if let successorStartedAt {
            modelGenerationTimeSeconds +=
                ProcessInfo.processInfo.systemUptime -
                successorStartedAt
            demandedSuccessorTokenCount += 1
        }
        if let promptStartedAt {
            promptTimeSeconds =
                ProcessInfo.processInfo.systemUptime - promptStartedAt
            self.promptStartedAt = nil
        }
        #endif
        #if DEBUG
        deliveredTokenCount += 1
        #endif
        return tokenID
    }

    private mutating func prepare(
        input: LMInput,
        prefillStepSize: Int
    ) throws {
        processor?.prompt(input.text.tokens)
        switch try model.prepare(
            input,
            cache: cache,
            windowSize: prefillStepSize
        ) {
        case .tokens(let tokens):
            latestSampledToken = step(previous: tokens)
        case .logits(let output):
            // Match MLX TokenIterator's direct-input behavior: a prepared-logits
            // result supplies the first token directly and carries no iterator
            // state transition before the next model call.
            latestSampledToken = sample(logits: output.logits)
        }
    }

    private mutating func step(previous: LMInput.Text) -> MLXArray {
        let output = model(
            previous[text: .newAxis],
            cache: cache.isEmpty ? nil : cache,
            state: state
        )
        state = output.state
        return sample(logits: output.logits)
    }

    private mutating func sample(logits outputLogits: MLXArray) -> MLXArray {
        var logits = outputLogits[0..., -1, 0...]
        logits = processor?.process(logits: logits) ?? logits
        let token = sampler.sample(logits: logits)
        processor?.didSample(token: token)
        #if DEBUG
        sampledTokenCount += 1
        #endif
        asyncEval(token)
        return token
    }

    #if DEBUG
    /// A prepared first sample may be waiting for its first demand. Once demand
    /// begins, every sampled token must have been returned to the consumer.
    var hasNoSpeculativeLookahead: Bool {
        sampledTokenCount == deliveredTokenCount ||
            (sampledTokenCount == 1 && deliveredTokenCount == 0)
    }
    #endif
}

internal enum InferenceTextGenerationConsumer {
    struct DecodedPrefixSnapshot: Equatable, Sendable {
        let rawPrefix: String
        let sampledTokenCount: Int
        let sampledTokenIDs: [Int]
        let nonReplaySampledTokenCount: Int
        let tokenTextSegments: [InferenceGeneratedTextSegment]
    }

    struct Result: Equatable, Sendable {
        let text: String
        let tokenCount: Int
        let sampledTokenIDs: [Int]
        let nonReplaySampledTokenCount: Int
        let tokenTextSegments: [InferenceGeneratedTextSegment]
        let termination: InferenceGenerationTermination
        let modelPromptTimeSeconds: TimeInterval?
        let modelGenerationTimeSeconds: TimeInterval?
    }

    static func consume(
        stepper: inout InferenceDemandDrivenTokenStepper,
        modelConfiguration: ModelConfiguration,
        tokenizer: Tokenizer,
        maximumSampleCount: Int,
        includeStopToken: Bool = false,
        visibleTokenBudget: Int? = nil,
        healingReplayTokenLimit: Int = 0,
        healingTrace: TokenHealingConstraintCounter? = nil,
        onDecodedPrefix: (@Sendable (DecodedPrefixSnapshot) -> Void)? = nil
    ) -> Result? {
        var tokenCount = 0
        var sampledTokenIDs: [Int] = []
        var nonReplaySampledTokenCount = 0
        var pureHealingReplayTokenCount = 0
        #if DEBUG
        var nonYieldedStopTokenCount = 0
        #endif
        var termination: InferenceGenerationTermination?
        var cumulativePrefixTracker = CumulativePrefixTracker(
            tokenizer: tokenizer
        )

        if Task.isCancelled {
            #if DEBUG
            assert(stepper.hasNoSpeculativeLookahead)
            #endif
            return nil
        }
        let stopTokenIDs = stopTokenIDs(
            modelConfiguration: modelConfiguration,
            tokenizer: tokenizer
        )
        let clampedMaximumSampleCount = max(0, maximumSampleCount)

        while tokenCount < clampedMaximumSampleCount,
              termination == nil {
            if Task.isCancelled {
                #if DEBUG
                assert(stepper.hasNoSpeculativeLookahead)
                #endif
                return nil
            }
            let token = stepper.nextToken()
            if Task.isCancelled {
                #if DEBUG
                assert(stepper.hasNoSpeculativeLookahead)
                #endif
                return nil
            }

            let isStopToken =
                token == tokenizer.unknownTokenId ||
                stopTokenIDs.contains(token)
            if isStopToken, !includeStopToken {
                #if DEBUG
                nonYieldedStopTokenCount = 1
                #endif
                termination = .stopToken
                break
            }

            let sampledTokenIndex = tokenCount
            tokenCount += 1
            sampledTokenIDs.append(token)

            let sampleKind = healingTrace?.sampleKind(at: sampledTokenIndex)
                ?? .visibleUnconstrained
            if sampleKind == .pureReplay {
                pureHealingReplayTokenCount += 1
            } else {
                nonReplaySampledTokenCount += 1
            }
            if let snapshot = cumulativePrefixTracker.observe(
                sampledTokenIDs: sampledTokenIDs,
                sampledTokenIndex: sampledTokenIndex,
                nonReplaySampledTokenCount:
                    nonReplaySampledTokenCount
            ) {
                onDecodedPrefix?(snapshot)
            }

            if healingReplayTokenLimit > 0,
               pureHealingReplayTokenCount >= healingReplayTokenLimit,
               healingTrace?.prefixWasSatisfied(
                   afterSampleAt: sampledTokenIndex
               ) != true {
                termination = .healingReplayLimit
            } else if cumulativePrefixTracker.reachedInlineBoundary {
                termination = .inlineBoundary
            } else if let visibleTokenBudget,
                      nonReplaySampledTokenCount >= visibleTokenBudget {
                termination = .visibleTokenBudget
            } else if isStopToken {
                termination = .stopToken
            }
        }

        if termination == nil {
            termination = .modelTokenLimit
        }
        if Task.isCancelled {
            #if DEBUG
            assert(stepper.hasNoSpeculativeLookahead)
            #endif
            return nil
        }

        #if DEBUG
        assert(stepper.hasNoSpeculativeLookahead)
        if clampedMaximumSampleCount == 0 {
            assert(stepper.sampledTokenCount == 1)
            assert(stepper.deliveredTokenCount == 0)
        } else {
            assert(
                stepper.sampledTokenCount ==
                    stepper.deliveredTokenCount
            )
            assert(
                stepper.deliveredTokenCount ==
                    tokenCount + nonYieldedStopTokenCount
            )
        }
        assert(sampledTokenIDs.count == tokenCount)
        assert(
            stepper.demandedSuccessorTokenCount ==
                max(0, stepper.deliveredTokenCount - 1)
        )
        if stepper.deliveredTokenCount <= 1 {
            assert(stepper.modelGenerationTimeSeconds == 0)
        }
        #endif

        return Result(
            text: cumulativePrefixTracker.completedText,
            tokenCount: tokenCount,
            sampledTokenIDs: sampledTokenIDs,
            nonReplaySampledTokenCount: nonReplaySampledTokenCount,
            tokenTextSegments: cumulativePrefixTracker.completedSegments,
            termination: termination ?? .modelTokenLimit,
            modelPromptTimeSeconds: stepper.promptTimeSeconds,
            modelGenerationTimeSeconds:
                stepper.modelGenerationTimeSeconds
        )
    }

    private static func stopTokenIDs(
        modelConfiguration: ModelConfiguration,
        tokenizer: Tokenizer
    ) -> Set<Int> {
        var ids = modelConfiguration.eosTokenIds
        if let tokenizerEOS = tokenizer.eosTokenId {
            ids.insert(tokenizerEOS)
        }
        for token in modelConfiguration.extraEOSTokens {
            if let id = tokenizer.convertTokenToId(token) {
                ids.insert(id)
            }
        }
        return ids
    }

    /// Both progressive and completed text are derived from cumulative raw
    /// token IDs. `NaiveStreamingDetokenizer.next()` calculates deltas with
    /// extended-grapheme counts, which cannot prove the bytes that belong to a
    /// sampled token when a later scalar changes the terminal grapheme.
    private struct CumulativePrefixTracker {
        let tokenizer: any Tokenizer
        var exactDecodedPrefix = ""
        var exactSegments: [InferenceGeneratedTextSegment] = []
        var pendingSampledTokenIndices: [Int] = []
        var lastPublishedRawPrefix = ""
        var completedText = ""
        var completedSegments: [InferenceGeneratedTextSegment] = []
        var reachedInlineBoundary = false
        var proofIsAvailable = true

        mutating func observe(
            sampledTokenIDs: [Int],
            sampledTokenIndex: Int,
            nonReplaySampledTokenCount: Int
        ) -> DecodedPrefixSnapshot? {
            guard proofIsAvailable,
                  sampledTokenIDs.count == sampledTokenIndex + 1 else {
                return nil
            }
            pendingSampledTokenIndices.append(sampledTokenIndex)

            // `Tokenizer.decode` silently omits IDs that have no token string.
            // Such output cannot be bound to the raw sampled sequence.
            guard tokenizer.convertIdToToken(sampledTokenIDs[sampledTokenIndex])
                    != nil else {
                proofIsAvailable = false
                completedText = ""
                completedSegments = []
                return nil
            }

            let cumulativeDecodedText = tokenizer.decode(
                tokens: sampledTokenIDs,
                skipSpecialTokens: false
            )
            // Byte-level decoding uses Swift's lossy UTF-8 initializer. U+FFFD
            // is therefore ambiguous between intended text and malformed or
            // incomplete input, so it is never certified as progressive text.
            guard !cumulativeDecodedText.unicodeScalars.contains(where: {
                $0.value == 0xFFFD
            }) else {
                if !cumulativeDecodedText.utf8.starts(
                    with: exactDecodedPrefix.utf8
                ) {
                    proofIsAvailable = false
                    completedText = ""
                    completedSegments = []
                }
                return nil
            }
            guard cumulativeDecodedText.utf8.starts(
                with: exactDecodedPrefix.utf8
            ), let decodedSuffix = Self.strictUTF8Suffix(
                of: cumulativeDecodedText,
                after: exactDecodedPrefix
            ) else {
                // A tokenizer whose cumulative decode rewrites an already
                // decoded byte cannot support monotonic in-progress rendering.
                proofIsAvailable = false
                completedText = ""
                completedSegments = []
                return nil
            }

            if !decodedSuffix.isEmpty {
                exactSegments.append(InferenceGeneratedTextSegment(
                    text: decodedSuffix,
                    sampledTokenIndices: pendingSampledTokenIndices
                ))
            }
            exactDecodedPrefix = cumulativeDecodedText
            pendingSampledTokenIndices.removeAll(keepingCapacity: true)

            let inlineProjection = InferenceTextGenerationConsumer
                .inlineSafePrefix(from: cumulativeDecodedText)
            guard let inlineSegments = Self.segments(
                exactSegments,
                covering: inlineProjection.text
            ) else {
                proofIsAvailable = false
                completedText = ""
                completedSegments = []
                return nil
            }
            completedText = inlineProjection.text
            completedSegments = inlineSegments
            reachedInlineBoundary = inlineProjection.reachedBoundary
            guard completedText.utf8.starts(
                with: lastPublishedRawPrefix.utf8
            ) else {
                proofIsAvailable = false
                completedText = ""
                completedSegments = []
                return nil
            }

            // Any terminal extended grapheme may still absorb a combining mark,
            // emoji modifier, variation selector, ZWJ sequence, or regional
            // indicator from the next token. Publish it only after a following
            // grapheme proves its boundary. The completed result is not trimmed.
            let renderStableRawPrefix = String(
                inlineProjection.text.dropLast()
            )
            guard !renderStableRawPrefix.isEmpty else {
                return nil
            }
            guard renderStableRawPrefix.utf8.starts(
                    with: lastPublishedRawPrefix.utf8
                  ),
                  renderStableRawPrefix.utf8.count >
                    lastPublishedRawPrefix.utf8.count else {
                return nil
            }
            guard let stableSegments = Self.segments(
                exactSegments,
                covering: renderStableRawPrefix
            ) else {
                proofIsAvailable = false
                completedText = ""
                completedSegments = []
                return nil
            }
            lastPublishedRawPrefix = renderStableRawPrefix
            return DecodedPrefixSnapshot(
                rawPrefix: renderStableRawPrefix,
                sampledTokenCount: sampledTokenIDs.count,
                sampledTokenIDs: sampledTokenIDs,
                nonReplaySampledTokenCount: nonReplaySampledTokenCount,
                tokenTextSegments: stableSegments
            )
        }

        private static func strictUTF8Suffix(
            of text: String,
            after prefix: String
        ) -> String? {
            guard text.utf8.starts(with: prefix.utf8) else { return nil }
            let suffixBytes = Array(text.utf8.dropFirst(prefix.utf8.count))
            return String(bytes: suffixBytes, encoding: .utf8)
        }

        private static func segments(
            _ segments: [InferenceGeneratedTextSegment],
            covering prefix: String
        ) -> [InferenceGeneratedTextSegment]? {
            var remainingUTF8Count = prefix.utf8.count
            var covered: [InferenceGeneratedTextSegment] = []
            for segment in segments where remainingUTF8Count > 0 {
                let segmentUTF8Count = segment.text.utf8.count
                if segmentUTF8Count <= remainingUTF8Count {
                    covered.append(segment)
                    remainingUTF8Count -= segmentUTF8Count
                    continue
                }

                let prefixBytes = Array(
                    segment.text.utf8.prefix(remainingUTF8Count)
                )
                guard let segmentPrefix = String(
                    bytes: prefixBytes,
                    encoding: .utf8
                ), !segmentPrefix.isEmpty else {
                    return nil
                }
                covered.append(InferenceGeneratedTextSegment(
                    text: segmentPrefix,
                    sampledTokenIndices: segment.sampledTokenIndices
                ))
                remainingUTF8Count = 0
            }
            guard remainingUTF8Count == 0,
                  covered.map(\.text).joined().utf8.elementsEqual(prefix.utf8)
            else {
                return nil
            }
            return covered
        }
    }

    private struct InlineSafePrefix {
        let text: String
        let reachedBoundary: Bool
    }

    private static func inlineSafePrefix(from text: String) -> InlineSafePrefix {
        var prefix = ""
        for character in text {
            guard isInlineSafe(character) else {
                return InlineSafePrefix(text: prefix, reachedBoundary: true)
            }
            prefix.append(character)
        }
        return InlineSafePrefix(text: prefix, reachedBoundary: false)
    }

    private static func isInlineSafe(_ character: Character) -> Bool {
        var containsBase = false
        var containsMark = false
        var containsEmojiModifier = false
        var containsNonWhitespaceBase = false

        for scalar in character.unicodeScalars {
            if scalar.properties.isEmojiModifier {
                containsEmojiModifier = true
                continue
            }
            switch scalar.properties.generalCategory {
            case .control,
                 .format,
                 .lineSeparator,
                 .paragraphSeparator,
                 .surrogate,
                 .privateUse,
                 .unassigned:
                return false
            case .nonspacingMark,
                 .spacingMark,
                 .enclosingMark:
                containsMark = true
                continue
            default:
                containsBase = true
                if scalar.properties.generalCategory != .spaceSeparator {
                    containsNonWhitespaceBase = true
                }
            }
        }

        if (containsMark || containsEmojiModifier), !containsNonWhitespaceBase {
            return false
        }
        return containsBase
    }
}
