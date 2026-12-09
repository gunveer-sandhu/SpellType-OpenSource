import CoreGraphics
import Foundation
import SpellTypeAutoComplete
import SpellTypeInferenceContracts
import SpellTypeProductAdapters
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceAdapters
import SpellTypeWritingAdapters

enum CodexQualityEvalReplayExpectation: Equatable {
    case dropped(reason: String)
    case shown(acceptanceUnits: [String])

    var disposition: String {
        switch self {
        case .dropped:
            return "dropped"
        case .shown:
            return "shown"
        }
    }

    var dropReason: String? {
        guard case .dropped(let reason) = self else { return nil }
        return reason
    }

    var acceptanceUnits: [String] {
        guard case .shown(let units) = self else { return [] }
        return units
    }
}

enum CodexQualityEvalReplayTermination: String, Equatable {
    case inlineBoundary
    case visibleTokenBudget

    var inferenceTermination: InferenceGenerationTermination {
        switch self {
        case .inlineBoundary:
            return .inlineBoundary
        case .visibleTokenBudget:
            return .visibleTokenBudget
        }
    }
}

struct CodexQualityEvalReplayCase: Equatable {
    let id: String
    let coverage: String
    let promptCase: CodexQualityEvalCase
    let requestDraft: String
    let liveDraftAtDelivery: String
    let rawContinuation: String
    let generationTermination: CodexQualityEvalReplayTermination
    let surfaceFittingScenario:
        CodexQualityEvalReplaySurfaceFittingScenario?
    let expected: CodexQualityEvalReplayExpectation

    var typedAhead: String {
        String(liveDraftAtDelivery.dropFirst(requestDraft.count))
    }
}

struct CodexQualityEvalReplaySurfaceFittingScenario: Equatable {
    let initialWidth: Double
    let refreshSteps: [CodexQualityEvalReplaySurfaceFittingStep]
}

struct CodexQualityEvalReplaySurfaceFittingStep: Equatable {
    let id: String
    let width: Double
    let expectedAcceptanceUnits: [String]?
}

enum CodexQualityEvalReplayCorpus {
    static let requiredCoverage: Set<String> = [
        "code-leading-comma-control",
        "code-comment-medical-language-control",
        "code-call-string-medical-language-control",
        "code-single-quoted-call-medical-language-control",
        "code-generic-alias-comma-control",
        "code-generic-declaration-comma-control",
        "code-nested-generic-comma-control",
        "code-generic-type-comma-control",
        "code-member-access-control",
        "code-string-medical-language-control",
        "code-multiline-delimiter-control",
        "fresh-joined-word-compound-control",
        "fresh-joined-word-identifier-control",
        "fresh-joined-word-natural-control",
        "fresh-line-leading-space-boundary",
        "grounded-medical-language-control",
        "live-direct-joined-continuation-control",
        "live-typed-ahead-malformed-punctuation",
        "natural-punctuation-incidental-equals",
        "natural-punctuation-comparison-angle",
        "natural-punctuation-closed-inline-code",
        "natural-punctuation-control-word-parenthetical",
        "natural-punctuation-current-parenthetical",
        "natural-punctuation-prior-unclosed-delimiter",
        "live-typed-ahead-joined-continuation-control",
        "natural-punctuation-control",
        "ordinary-colon-control",
        "ordinary-prose-control",
        "role-shaped-code-label-control",
        "role-shaped-numbered-prose-control",
        "surface-first-unit-width-retention",
        "medical-language-provenance-neutral-control",
        "medical-language-after-closed-inline-code-control",
        "quality-drop-leading-boundary-artifact",
        "quality-drop-newline-continuation",
        "quality-drop-pathological-loop",
    ]

    static let cases: [CodexQualityEvalReplayCase] = [
        makeCase(
            id: "live-typed-ahead-fluttershoot",
            coverage: "live-typed-ahead-joined-continuation-control",
            requestDraft: "Remove flutt",
            liveDraftAtDelivery: "Remove flutter",
            rawContinuation: "ershoot",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: ["shoot"])
        ),
        makeCase(
            id: "live-direct-howquickly",
            coverage: "live-direct-joined-continuation-control",
            previousUserMessage:
                "Explain the active editor integration.",
            previousAssistantMessage:
                "I’m checking the live editor surface now.",
            requestDraft: "Explain howq",
            rawContinuation: "uickly the code is",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["uickly", " the", " code"]
            )
        ),
        makeCase(
            id: "joined-natural-autocomplete",
            coverage: "fresh-joined-word-natural-control",
            requestDraft: "Please auto",
            rawContinuation: "complete the field",
            generationTermination: .visibleTokenBudget,
            expected: .shown(acceptanceUnits: ["complete", " the"])
        ),
        makeCase(
            id: "joined-compound-codebase",
            coverage: "fresh-joined-word-compound-control",
            requestDraft: "Review the code",
            rawContinuation: "base cleanup",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: ["base", " cleanup"])
        ),
        makeCase(
            id: "explicit-identifier-request-id",
            coverage: "fresh-joined-word-identifier-control",
            requestDraft: "Use request",
            rawContinuation: "ID for lookup",
            generationTermination: .visibleTokenBudget,
            expected: .shown(acceptanceUnits: ["ID", " for"])
        ),
        makeCase(
            id: "typed-ahead-malformed-natural-comma",
            coverage: "live-typed-ahead-malformed-punctuation",
            requestDraft: "So you should test it auton",
            liveDraftAtDelivery: "So you should test it autono",
            rawContinuation: "omously,on the",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["mously", ",", "on"]
            )
        ),
        makeCase(
            id: "malformed-natural-comma-after-incidental-equals",
            coverage: "natural-punctuation-incidental-equals",
            requestDraft: "Set x = 1 and test it autono",
            rawContinuation: "mously,on the",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["mously", ",", "on"]
            )
        ),
        makeCase(
            id: "malformed-comma-after-spaced-angle-comparison",
            coverage: "natural-punctuation-comparison-angle",
            requestDraft: "If Score < Target",
            rawContinuation: ",then continue",
            generationTermination: .inlineBoundary,
            expected: .shown(
                acceptanceUnits: [",", "then", " continue"]
            )
        ),
        makeCase(
            id: "malformed-comma-after-closed-inline-code",
            coverage: "natural-punctuation-closed-inline-code",
            requestDraft: "Run `make verify` and test it autono",
            rawContinuation: "mously,on the next pass",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["mously", ",", "on", " the"]
            )
        ),
        makeCase(
            id: "malformed-comma-in-current-parenthetical",
            coverage: "natural-punctuation-current-parenthetical",
            requestDraft:
                "We should ask the team (especially Alice to test it autono",
            rawContinuation: "mously,on the next pass",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["mously", ",", "on", " the"]
            )
        ),
        makeCase(
            id: "malformed-comma-in-for-example-parenthetical",
            coverage: "natural-punctuation-control-word-parenthetical",
            requestDraft:
                "for example (especially Alice to test it autono",
            rawContinuation: "mously,on the next pass",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["mously", ",", "on", " the"]
            )
        ),
        makeCase(
            id: "malformed-natural-comma-after-prior-unclosed-delimiter",
            coverage: "natural-punctuation-prior-unclosed-delimiter",
            requestDraft: "Example call foo(\n\nSo test it autono",
            rawContinuation: "mously,on the next)",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["mously", ",", "on", " the"]
            )
        ),
        makeCase(
            id: "valid-natural-comma",
            coverage: "natural-punctuation-control",
            requestDraft: "So you should test it auton",
            rawContinuation: "omously, and verify",
            generationTermination: .inlineBoundary,
            expected: .shown(
                acceptanceUnits: ["omously", ",", " and", " verify"]
            )
        ),
        makeCase(
            id: "code-leading-comma",
            coverage: "code-leading-comma-control",
            requestDraft: "let values = [foo",
            rawContinuation: ",bar]",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [",", "bar", "]"])
        ),
        makeCase(
            id: "code-generic-alias-leading-comma",
            coverage: "code-generic-alias-comma-control",
            requestDraft: "type X = Record<string",
            rawContinuation: ",number>",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [",", "number", ">"])
        ),
        makeCase(
            id: "code-generic-declaration-leading-comma",
            coverage: "code-generic-declaration-comma-control",
            requestDraft: "func foo<T",
            rawContinuation: ",U>",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [",", "U", ">"])
        ),
        makeCase(
            id: "code-generic-type-leading-comma",
            coverage: "code-generic-type-comma-control",
            requestDraft: "Result<Success",
            rawContinuation: ",Failure>",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [",", "Failure", ">"])
        ),
        makeCase(
            id: "code-nested-generic-leading-comma",
            coverage: "code-nested-generic-comma-control",
            requestDraft: "Map<String, List<Int",
            rawContinuation: ",Long>>",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [",", "Long", ">", ">"])
        ),
        makeCase(
            id: "code-multiline-leading-comma",
            coverage: "code-multiline-delimiter-control",
            requestDraft: "foo(\n  bar",
            rawContinuation: ",baz",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [",", "baz"])
        ),
        makeCase(
            id: "code-member-access",
            coverage: "code-member-access-control",
            requestDraft: "config",
            rawContinuation: ".value",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [".", "value"])
        ),
        makeCase(
            id: "fresh-line-leading-space",
            coverage: "fresh-line-leading-space-boundary",
            requestDraft: "Please continue:\n",
            rawContinuation: " next step",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: ["next", " step"])
        ),
        makeCase(
            id: "role-shaped-numbered-prose",
            coverage: "role-shaped-numbered-prose-control",
            requestDraft: "S",
            liveDraftAtDelivery: "St",
            rawContinuation: "tudent 1: Hey",
            generationTermination: .inlineBoundary,
            expected: .shown(
                acceptanceUnits: ["udent", " 1", ":", " Hey"]
            )
        ),
        makeCase(
            id: "role-shaped-code-label",
            coverage: "role-shaped-code-label-control",
            requestDraft: "let",
            rawContinuation: " user: String",
            generationTermination: .inlineBoundary,
            expected: .shown(
                acceptanceUnits: [" user", ":", " String"]
            )
        ),
        makeCase(
            id: "ordinary-code-colon",
            coverage: "ordinary-colon-control",
            requestDraft: "let studentID",
            rawContinuation: ": String",
            generationTermination: .inlineBoundary,
            expected: .shown(acceptanceUnits: [":", " String"])
        ),
        makeCase(
            id: "medical-language-provenance-neutral",
            coverage: "medical-language-provenance-neutral-control",
            requestDraft: "So you should te",
            rawContinuation: "ll your doctor if you",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "medical-language-after-closed-inline-code",
            coverage: "medical-language-after-closed-inline-code-control",
            requestDraft: "Run `make verify` and te",
            rawContinuation: "ll your doctor if needed",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "code-string-doctor-language",
            coverage: "code-string-medical-language-control",
            requestDraft: "let message = \"te",
            rawContinuation: "ll your doctor if needed\"",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "code-call-string-doctor-language",
            coverage: "code-call-string-medical-language-control",
            requestDraft: "print(\"te",
            rawContinuation: "ll your doctor if needed\")",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "code-later-call-string-doctor-language",
            coverage: "code-call-string-medical-language-control",
            requestDraft: "print(prefix, \"te",
            rawContinuation: "ll your doctor if needed\")",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "code-single-quoted-call-doctor-language",
            coverage: "code-single-quoted-call-medical-language-control",
            requestDraft: "print('te",
            rawContinuation: "ll your doctor if needed')",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "code-comment-doctor-language",
            coverage: "code-comment-medical-language-control",
            requestDraft: "// te",
            rawContinuation: "ll your doctor if needed",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "grounded-doctor-language",
            coverage: "grounded-medical-language-control",
            previousUserMessage:
                "Update the patient guidance shown after a missed dose.",
            previousAssistantMessage:
                "The guidance should tell the patient when to contact a doctor.",
            requestDraft: "So you should te",
            rawContinuation: "ll your doctor if you",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " your", " doctor", " if"]
            )
        ),
        makeCase(
            id: "ordinary-tell-team",
            coverage: "ordinary-prose-control",
            requestDraft: "So you should te",
            rawContinuation: "ll the team if needed",
            generationTermination: .visibleTokenBudget,
            expected: .shown(
                acceptanceUnits: ["ll", " the", " team", " if"]
            )
        ),
        makeCase(
            id: "first-unit-width-retains-candidate",
            coverage: "surface-first-unit-width-retention",
            requestDraft: "Please auto",
            rawContinuation: "complete the field",
            generationTermination: .inlineBoundary,
            surfaceFittingScenario:
                CodexQualityEvalReplaySurfaceFittingScenario(
                    initialWidth: 40,
                    refreshSteps: [
                        CodexQualityEvalReplaySurfaceFittingStep(
                            id: "wide-first-unit",
                            width: 72,
                            expectedAcceptanceUnits: ["complete"]
                        ),
                        CodexQualityEvalReplaySurfaceFittingStep(
                            id: "narrow-again",
                            width: 40,
                            expectedAcceptanceUnits: nil
                        ),
                        CodexQualityEvalReplaySurfaceFittingStep(
                            id: "wide-again",
                            width: 72,
                            expectedAcceptanceUnits: ["complete"]
                        ),
                    ]
                ),
            expected: .shown(acceptanceUnits: ["complete"])
        ),
        makeCase(
            id: "drop-newline-continuation",
            coverage: "quality-drop-newline-continuation",
            requestDraft: "The requested change is complete.",
            rawContinuation: "\nAssistant: Anything else?",
            generationTermination: .inlineBoundary,
            expected: .dropped(
                reason: "noUsableInlineContinuation"
            )
        ),
        makeCase(
            id: "drop-leading-boundary-artifact",
            coverage: "quality-drop-leading-boundary-artifact",
            requestDraft: "Continue with the parser",
            rawContinuation: " .broken boundary",
            generationTermination: .inlineBoundary,
            expected: .dropped(
                reason: "incoherentBoundaryArtifact"
            )
        ),
        makeCase(
            id: "drop-pathological-loop",
            coverage: "quality-drop-pathological-loop",
            requestDraft: "Continue with ",
            rawContinuation: "abcabcabcabcabcabcabcabc",
            generationTermination: .visibleTokenBudget,
            expected: .dropped(reason: "repetitiveOutput")
        ),
    ]

    static func caseWithID(_ id: String) -> CodexQualityEvalReplayCase? {
        cases.first { $0.id == id }
    }

    static func validate() throws
        -> CodexQualityEvalReplayCorpusValidationSummary {
        let duplicateIDs = Dictionary(grouping: cases, by: \.id)
            .filter { $0.value.count > 1 }
            .keys
            .sorted()
        guard duplicateIDs.isEmpty else {
            throw CodexQualityEvalReplayError.duplicateCaseIDs(duplicateIDs)
        }

        let actualCoverage = Set(cases.map(\.coverage))
        let missingCoverage = requiredCoverage
            .subtracting(actualCoverage)
            .sorted()
        let undeclaredCoverage = actualCoverage
            .subtracting(requiredCoverage)
            .sorted()
        guard missingCoverage.isEmpty, undeclaredCoverage.isEmpty else {
            throw CodexQualityEvalReplayError.coverageMismatch(
                missing: missingCoverage,
                undeclared: undeclaredCoverage
            )
        }

        for replayCase in cases {
            guard !replayCase.requestDraft.isEmpty,
                  replayCase.liveDraftAtDelivery.hasPrefix(
                    replayCase.requestDraft
                  ),
                  !replayCase.rawContinuation.isEmpty else {
                throw CodexQualityEvalReplayError.invalidCase(replayCase.id)
            }
            guard replayCase.rawContinuation.hasPrefix(
                replayCase.typedAhead
            ) else {
                throw CodexQualityEvalReplayError
                    .typedAheadDoesNotMatchContinuation(replayCase.id)
            }
            switch replayCase.expected {
            case .dropped(let reason):
                guard !reason.isEmpty else {
                    throw CodexQualityEvalReplayError
                        .invalidCase(replayCase.id)
                }
            case .shown(let acceptanceUnits):
                guard !acceptanceUnits.isEmpty,
                      acceptanceUnits.allSatisfy({ !$0.isEmpty }) else {
                    throw CodexQualityEvalReplayError
                        .invalidCase(replayCase.id)
                }
            }
            if let scenario = replayCase.surfaceFittingScenario {
                guard scenario.initialWidth > 0,
                      !scenario.refreshSteps.isEmpty,
                      scenario.refreshSteps.allSatisfy({
                          !$0.id.isEmpty &&
                              $0.width > 0 &&
                              ($0.expectedAcceptanceUnits?.allSatisfy({
                                  !$0.isEmpty
                              }) ?? true)
                      }) else {
                    throw CodexQualityEvalReplayError
                        .invalidCase(replayCase.id)
                }
            }
        }

        return CodexQualityEvalReplayCorpusValidationSummary(
            caseCount: cases.count,
            declaredCoverageCount: requiredCoverage.count,
            droppedCaseCount: cases.count {
                if case .dropped = $0.expected {
                    return true
                }
                return false
            },
            positiveControlCaseCount: cases.count {
                if case .shown = $0.expected {
                    return true
                }
                return false
            }
        )
    }

    private static func makeCase(
        id: String,
        coverage: String,
        previousUserMessage: String? = nil,
        previousAssistantMessage: String? = nil,
        requestDraft: String,
        liveDraftAtDelivery: String? = nil,
        rawContinuation: String,
        generationTermination: CodexQualityEvalReplayTermination,
        surfaceFittingScenario:
            CodexQualityEvalReplaySurfaceFittingScenario? = nil,
        expected: CodexQualityEvalReplayExpectation
    ) -> CodexQualityEvalReplayCase {
        let promptCase = CodexQualityEvalCase(
            id: "replay-prompt-\(id)",
            coverage: coverage,
            previousUserMessage: previousUserMessage,
            previousAssistantMessage: previousAssistantMessage,
            draft: requestDraft,
            intendedFullUserPrompt: requestDraft,
            scoresExactPrefix: false
        )
        return CodexQualityEvalReplayCase(
            id: id,
            coverage: coverage,
            promptCase: promptCase,
            requestDraft: requestDraft,
            liveDraftAtDelivery:
                liveDraftAtDelivery ?? requestDraft,
            rawContinuation: rawContinuation,
            generationTermination: generationTermination,
            surfaceFittingScenario: surfaceFittingScenario,
            expected: expected
        )
    }
}

struct CodexQualityEvalReplayCorpusValidationSummary: Codable, Equatable {
    let caseCount: Int
    let declaredCoverageCount: Int
    let droppedCaseCount: Int
    let positiveControlCaseCount: Int
}

struct CodexQualityEvalReplayResult: Codable, Equatable {
    let id: String
    let coverage: String
    let requestDraft: String
    let liveDraftAtDelivery: String
    let typedAhead: String
    let rawContinuation: String
    let generationTermination: String
    let tokenFactsSource: String
    let candidateAdmission: String
    let candidateReason: String?
    let disposition: String
    let suggestionText: String?
    let authorizedAcceptanceUnits: [String]
    let draftWithVisibleSuggestion: String?
    let dropReason: String?
    let expectedDisposition: String
    let expectedDropReason: String?
    let expectedAuthorizedAcceptanceUnits: [String]
    let surfaceFittingSteps:
        [CodexQualityEvalReplaySurfaceFittingStepResult]
    let expectationMet: Bool
    let sessionDecisionNames: [String]
}

struct CodexQualityEvalReplaySurfaceFittingStepResult:
    Codable,
    Equatable
{
    let id: String
    let width: Double
    let expectedAcceptanceUnits: [String]?
    let actualAcceptanceUnits: [String]?
    let createdModelRequest: Bool
    let expectationMet: Bool
}

struct CodexQualityEvalReplaySummary: Codable, Equatable {
    let caseCount: Int
    let shownCaseCount: Int
    let droppedCaseCount: Int
    let expectationMetCaseCount: Int
    let expectationFailedCaseCount: Int
    let failedCaseIDs: [String]

    init(results: [CodexQualityEvalReplayResult]) {
        caseCount = results.count
        shownCaseCount = results.count { $0.disposition == "shown" }
        droppedCaseCount = results.count { $0.disposition == "dropped" }
        expectationMetCaseCount = results.count(where: \.expectationMet)
        failedCaseIDs = results
            .filter { !$0.expectationMet }
            .map(\.id)
        expectationFailedCaseCount = failedCaseIDs.count
    }
}

struct CodexQualityEvalReplayReport: Codable, Equatable {
    let schemaVersion: Int
    let policyPath: String
    let cases: [CodexQualityEvalReplayResult]
    let summary: CodexQualityEvalReplaySummary
}

struct CodexQualityEvalInteractionReplayResult: Codable, Equatable {
    let id: String
    let coverage: String
    let acceptedInjectionTexts: [String]
    let postAcceptanceSuggestionTexts: [String?]
    let modelChunkDeliveryCount: Int
    let modelChunkDeliveryCountDuringInteraction: Int
    let topUpRequestCount: Int
    let fullChunkTopUpAnchorValidated: Bool?
    let restorationSources: [String]
    let decisionNames: [String]
    let finalDisplay: String
    let finalDraft: String
    let initialCaretX: Double?
    let finalCaretX: Double?
    let initialRemainingInlineWidth: Double?
    let finalRemainingInlineWidth: Double?
    let suppliedLiveProofCount: Int
    let expectationMet: Bool
}

struct CodexQualityEvalInteractionReplaySummary: Codable, Equatable {
    let caseCount: Int
    let expectationMetCaseCount: Int
    let expectationFailedCaseCount: Int
    let failedCaseIDs: [String]

    init(results: [CodexQualityEvalInteractionReplayResult]) {
        caseCount = results.count
        expectationMetCaseCount = results.count(where: \.expectationMet)
        failedCaseIDs = results
            .filter { !$0.expectationMet }
            .map(\.id)
        expectationFailedCaseCount = failedCaseIDs.count
    }
}

struct CodexQualityEvalInteractionReplayReport: Codable, Equatable {
    let schemaVersion: Int
    let evidenceScope: String
    let liveHostFactsUsed: Bool
    let limitations: [String]
    let cases: [CodexQualityEvalInteractionReplayResult]
    let summary: CodexQualityEvalInteractionReplaySummary
}

enum CodexQualityEvalProductionPolicyReplay {
    static func run(
        caseID: String?
    ) throws -> CodexQualityEvalReplayReport {
        let selectedCases: [CodexQualityEvalReplayCase]
        if let caseID {
            guard let selected =
                CodexQualityEvalReplayCorpus.caseWithID(caseID) else {
                throw CodexQualityEvalReplayError.unknownCase(caseID)
            }
            selectedCases = [selected]
        } else {
            selectedCases = CodexQualityEvalReplayCorpus.cases
        }

        let results = try selectedCases.map(run)
        return CodexQualityEvalReplayReport(
            schemaVersion: 2,
            policyPath:
                "AutocompleteSession.update->receive->candidate+structuralFit",
            cases: results,
            summary: CodexQualityEvalReplaySummary(results: results)
        )
    }

    private static func run(
        _ replayCase: CodexQualityEvalReplayCase
    ) throws -> CodexQualityEvalReplayResult {
        let surfaceID = "codex-quality-eval.replay.\(replayCase.id)"
        let writingAdapter = ChatWritingAdapter()
        let productAdapter = CodexChatProductAdapter(
            promptSerializationMeasurer: writingAdapter
        )
        let requestPrompt = replayCase.promptCase.productionPrompt(
            draft: replayCase.requestDraft,
            surfaceID: surfaceID,
            revisionId: 1,
            productAdapter: productAdapter,
            writingAdapter: writingAdapter
        )
        try validatePrompt(
            requestPrompt,
            draft: replayCase.requestDraft,
            caseID: replayCase.id
        )

        var session = AutocompleteSession(
            textMeasurer: CodexQualityEvalReplayTextMeasurer()
        )
        let initialSurfaceWidth =
            replayCase.surfaceFittingScenario?.initialWidth ?? 900
        var currentWritingContract = requestPrompt.writingContract
        var currentRevisionID: UInt64 = 1
        let requestSurface = surfaceState(
            surfaceID: surfaceID,
            revisionId: 1,
            draft: replayCase.requestDraft,
            remainingInlineWidth: initialSurfaceWidth
        )
        let initialUpdate = session.update(
            writing: requestPrompt.writingContract,
            surface: requestSurface
        )
        guard let request = initialUpdate.modelRequest else {
            throw CodexQualityEvalReplayError
                .modelRequestNotCreated(replayCase.id)
        }

        if replayCase.liveDraftAtDelivery != replayCase.requestDraft {
            let livePrompt = replayCase.promptCase.productionPrompt(
                draft: replayCase.liveDraftAtDelivery,
                surfaceID: surfaceID,
                revisionId: 2,
                productAdapter: productAdapter,
                writingAdapter: writingAdapter
            )
            try validatePrompt(
                livePrompt,
                draft: replayCase.liveDraftAtDelivery,
                caseID: replayCase.id
            )
            guard requestPrompt.promptPrefixMatchesExactly(
                livePrompt.promptPrefix
            ) else {
                throw CodexQualityEvalReplayError
                    .stablePromptPrefixChanged(replayCase.id)
            }
            currentWritingContract = livePrompt.writingContract
            currentRevisionID = 2
            let liveUpdate = session.update(
                writing: currentWritingContract,
                surface: surfaceState(
                    surfaceID: surfaceID,
                    revisionId: 2,
                    draft: replayCase.liveDraftAtDelivery,
                    remainingInlineWidth: initialSurfaceWidth
                )
            )
            guard liveUpdate.modelRequest == nil else {
                throw CodexQualityEvalReplayError
                    .liveDraftReplacedRequest(replayCase.id)
            }
        }

        let delivery = session.receive(AutocompleteModelChunk(
            requestID: request.id,
            text: replayCase.rawContinuation,
            facts: exactFixtureFacts(for: replayCase)
        ))
        var plan: SuggestionDisplayPlan?
        var allDecisions = delivery.decisions
        switch delivery.display {
        case .show(let shownPlan):
            plan = shownPlan
        case .clear:
            plan = nil
        case .unchanged:
            break
        }

        var surfaceFittingSteps:
            [CodexQualityEvalReplaySurfaceFittingStepResult] = []
        if let scenario = replayCase.surfaceFittingScenario {
            surfaceFittingSteps.append(
                CodexQualityEvalReplaySurfaceFittingStepResult(
                    id: "initial-narrow",
                    width: scenario.initialWidth,
                    expectedAcceptanceUnits: nil,
                    actualAcceptanceUnits: plan?.acceptanceUnits,
                    createdModelRequest: delivery.modelRequest != nil,
                    expectationMet: plan == nil
                )
            )
            for step in scenario.refreshSteps {
                let refresh = session.update(
                    writing: currentWritingContract,
                    surface: surfaceState(
                        surfaceID: surfaceID,
                        revisionId: currentRevisionID,
                        draft: replayCase.liveDraftAtDelivery,
                        remainingInlineWidth: step.width
                    )
                )
                allDecisions += refresh.decisions
                switch refresh.display {
                case .show(let shownPlan):
                    plan = shownPlan
                case .clear:
                    plan = nil
                case .unchanged:
                    break
                }
                let actualUnits = plan?.acceptanceUnits
                surfaceFittingSteps.append(
                    CodexQualityEvalReplaySurfaceFittingStepResult(
                        id: step.id,
                        width: step.width,
                        expectedAcceptanceUnits:
                            step.expectedAcceptanceUnits,
                        actualAcceptanceUnits: actualUnits,
                        createdModelRequest:
                            refresh.modelRequest != nil,
                        expectationMet:
                            actualUnits ==
                                step.expectedAcceptanceUnits &&
                                refresh.modelRequest == nil
                    )
                )
            }
        }
        let disposition = plan == nil ? "dropped" : "shown"

        let candidateAdmission = decisionField(
            "candidateQuality.action",
            in: allDecisions
        ) ?? "notEvaluated"
        let candidateReason = decisionField(
            "candidateQuality.reason",
            in: allDecisions
        )
        let dropReason = disposition == "dropped"
            ? resolvedDropReason(
                decisions: allDecisions,
                candidateAdmission: candidateAdmission,
                candidateReason: candidateReason
            )
            : nil
        let authorizedAcceptanceUnits = plan?.acceptanceUnits ?? []
        let expectationMet: Bool
        switch replayCase.expected {
        case .dropped(let expectedReason):
            expectationMet =
                disposition == "dropped" &&
                dropReason == expectedReason
        case .shown(let expectedUnits):
            expectationMet =
                disposition == "shown" &&
                authorizedAcceptanceUnits == expectedUnits
        }
        let fittingExpectationMet = surfaceFittingSteps.allSatisfy(
            \.expectationMet
        )

        return CodexQualityEvalReplayResult(
            id: replayCase.id,
            coverage: replayCase.coverage,
            requestDraft: replayCase.requestDraft,
            liveDraftAtDelivery: replayCase.liveDraftAtDelivery,
            typedAhead: replayCase.typedAhead,
            rawContinuation: replayCase.rawContinuation,
            generationTermination:
                replayCase.generationTermination.rawValue,
            tokenFactsSource: "synthetic-exact-continuation-scope",
            candidateAdmission: candidateAdmission,
            candidateReason: candidateReason,
            disposition: disposition,
            suggestionText: plan?.suggestionText,
            authorizedAcceptanceUnits: authorizedAcceptanceUnits,
            draftWithVisibleSuggestion: plan.map {
                replayCase.liveDraftAtDelivery + $0.suggestionText
            },
            dropReason: dropReason,
            expectedDisposition: replayCase.expected.disposition,
            expectedDropReason: replayCase.expected.dropReason,
            expectedAuthorizedAcceptanceUnits:
                replayCase.expected.acceptanceUnits,
            surfaceFittingSteps: surfaceFittingSteps,
            expectationMet:
                expectationMet && fittingExpectationMet,
            sessionDecisionNames: allDecisions.map(\.name)
        )
    }

    private static func validatePrompt(
        _ prompt: CodexQualityEvalProductionPrompt,
        draft: String,
        caseID: String
    ) throws {
        guard prompt.userDraft == draft,
              prompt.promptUserDraft.isEmpty == draft.isEmpty,
              draft.hasSuffix(prompt.promptUserDraft),
              prompt.hasExactPromptSerialization else {
            throw CodexQualityEvalReplayError
                .productionPromptDraftMismatch(caseID)
        }
    }

    private static func surfaceState(
        surfaceID: String,
        revisionId: UInt64,
        draft: String,
        remainingInlineWidth: Double = 900
    ) -> SuggestionSurfaceState {
        SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: revisionId,
            draft: draft,
            placement: SuggestionPlacement(
                composeFrame: CGRect(
                    x: 0,
                    y: 0,
                    width: 1_000,
                    height: 40
                ),
                caretRect: CGRect(
                    x: 100,
                    y: 0,
                    width: 0,
                    height: 20
                ),
                remainingInlineWidth: remainingInlineWidth,
                lineHeight: 20,
                fontName: ".AppleSystemUIFont",
                fontSize: 14
            ),
            canInject: true
        )
    }

    private static func exactFixtureFacts(
        for replayCase: CodexQualityEvalReplayCase
    ) -> InferenceTokenDistributionFacts {
        let continuation = replayCase.rawContinuation
        let fact = InferenceVisibleTokenFact(
            sampledTokenIndex: 0,
            text: continuation,
            utf8Offset: 0,
            utf8Length: continuation.utf8.count,
            selectionWasConstrainedByTokenHealing: true
        )
        return InferenceTokenDistributionFacts(
            generatedTokenCount: 1,
            healingSkippedTokenCount: 0,
            healingVisibleConstrainedTokenCount: 1,
            sampledTokenCount: 1,
            requestedVisibleTokenBudget: 5,
            replayHeadroomTokenLimit: 0,
            nonReplaySampledTokenCount: 1,
            returnedVisibleTokenCount: 1,
            generationTermination:
                replayCase.generationTermination.inferenceTermination,
            visibleTokenFacts: [fact]
        )
    }

    private static func decisionField(
        _ key: String,
        in decisions: [AutocompleteSessionDecision]
    ) -> String? {
        decisions.lazy.compactMap { $0.fields[key] }.last
    }

    private static func resolvedDropReason(
        decisions: [AutocompleteSessionDecision],
        candidateAdmission: String,
        candidateReason: String?
    ) -> String? {
        if candidateAdmission == "reject" {
            return candidateReason
        }
        return decisionField("fit.reason", in: decisions) ??
            decisions.reversed().compactMap { $0.fields["reason"] }.first
    }
}

enum CodexQualityEvalInteractionReplay {
    private static let requiredCoverage: Set<String> = [
        "confirmed-tab-backspace-normal-clear",
        "local-double-triple-tab-without-model-wait",
        "manual-multichar-restore-normal-backspace",
        "multiline-draft-local-placement-projection",
        "pending-tab-backspace-restoration",
        "progressive-initial-complete-unit-lifecycle",
        "progressive-initial-final-contradiction",
        "progressive-initial-tab-before-completion",
        "progressive-initial-manual-before-completion",
        "progressive-initial-surface-readiness-retention",
        "progressive-role-shaped-code-admission",
        "progressive-role-shaped-prose-admission",
        "progressive-immediate-repeat-partial-word-admission",
        "progressive-internal-phrase-repetition-admission",
        "progressive-restoration-completed-successor-compaction",
        "progressive-restoration-inflight-successor-cancellation",
        "progressive-restoration-promoted-successor-compaction",
        "progressive-stable-context-phrase-admission",
        "progressive-top-up-promotion-provenance",
    ]

    static func validate() throws
        -> CodexQualityEvalInteractionReplaySummary {
        let report = try run()
        let actualCoverage = Set(report.cases.map(\.coverage))
        guard actualCoverage == requiredCoverage else {
            throw CodexQualityEvalReplayError.coverageMismatch(
                missing: requiredCoverage.subtracting(actualCoverage).sorted(),
                undeclared: actualCoverage.subtracting(requiredCoverage).sorted()
            )
        }
        guard report.summary.expectationFailedCaseCount == 0 else {
            throw CodexQualityEvalReplayError.interactionExpectationsFailed(
                report.summary.failedCaseIDs
            )
        }
        return report.summary
    }

    static func run() throws -> CodexQualityEvalInteractionReplayReport {
        let results = [
            try doubleTripleAcceptanceResult(),
            try pendingAcceptanceBackspaceResult(),
            try confirmedAcceptanceBackspaceResult(),
            try manualGhostBackspaceResult(),
            try multilinePlacementResult(),
            try progressiveInitialLifecycleResult(),
            try progressiveInitialContradictionResult(),
            try progressiveInitialTabConsumptionResult(),
            try progressiveInitialManualConsumptionResult(),
            try progressiveInitialSurfaceReadinessResult(),
            try progressiveRoleArtifactSafetyResult(),
            try progressiveRoleDisambiguationResult(),
            try progressiveTopUpPromotionResult(),
            try completedSuccessorRestorationResult(),
            try promotedSuccessorRestorationResult(),
            try inFlightSuccessorRestorationResult(),
            try stableContextPhraseAdmissionResult(),
            try immediateRepeatPartialWordAdmissionResult(),
            try internalPhraseRepetitionAdmissionResult(),
        ]
        return CodexQualityEvalInteractionReplayReport(
            schemaVersion: 1,
            evidenceScope:
                "deterministic AutoComplete session replay using synthetic " +
                "model facts and supplied surface proofs; no Application, AX, " +
                "host input, or overlay process",
            liveHostFactsUsed: false,
            limitations: [
                "The supplied live proof exercises confirmation policy but is " +
                    "not an AX observation.",
                "The multi-character restoration uses one deterministic " +
                    "deletedCount=3 mutation; literal Backspace key events " +
                    "would restore one manually consumed character at a time.",
                "Multiline placement uses a supplied second-line caret. Host " +
                    "caret extraction, wrapping, reflow, and overlay alignment " +
                    "remain Application/SurfaceAdapter/AX evidence.",
            ],
            cases: results,
            summary: CodexQualityEvalInteractionReplaySummary(
                results: results
            )
        )
    }

    private static func doubleTripleAcceptanceResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "local-double-triple-tab",
            draft: "Please auto",
            initialContinuation: "complete the",
            initialTermination: .visibleTokenBudget,
            topUpContinuation: " field now",
            remainingInlineWidth: 900
        )
        let initialCaretX = fixture.surfaceProof.placement.map {
            Double($0.caretRect.origin.x)
        }
        let initialRemainingWidth = fixture.surfaceProof.placement.map {
            Double($0.remainingInlineWidth)
        }
        let receivedChunkCountBeforeInteraction =
            fixture.modelChunkDeliveryCount
        for acceptedUnitIndex in 0..<3 {
            _ = try fixture.renderAndAcceptNext()
            if acceptedUnitIndex < 2 {
                // Repeated physical Tabs may be captured immediately, but the
                // next authorized injection waits for live proof that the
                // preceding host mutation settled. This remains entirely
                // local with respect to model inference.
                _ = try fixture.confirmPendingAcceptance()
            }
        }
        let tabAcceptedCount = fixture.decisions.count {
            $0.name == "tab.accepted"
        }
        let expectedInjections = ["complete", " the", " field"]
        let expectedRemainingSuggestions: [String?] = [
            " the field now",
            " field now",
            " now",
        ]
        let expectationMet =
            fixture.acceptedInjectionTexts == expectedInjections &&
            fixture.postAcceptanceSuggestionTexts ==
                expectedRemainingSuggestions &&
            tabAcceptedCount == 3 &&
            fixture.modelChunkDeliveryCount ==
                receivedChunkCountBeforeInteraction &&
            fixture.modelChunkDeliveryCountDuringInteraction == 0 &&
            fixture.topUpRequestCount == 1 &&
            fixture.fullChunkTopUpAnchorValidated == true &&
            fixture.plan?.suggestionText == " now"
        return result(
            id: "local-double-triple-tab",
            coverage: "local-double-triple-tab-without-model-wait",
            fixture: fixture,
            initialCaretX: initialCaretX,
            initialRemainingWidth: initialRemainingWidth,
            expectationMet: expectationMet
        )
    }

    private static func pendingAcceptanceBackspaceResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "pending-tab-backspace",
            draft: "Please auto",
            initialContinuation: "complete the field",
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let initialCaretX = fixture.surfaceProof.placement.map {
            Double($0.caretRect.origin.x)
        }
        let initialRemainingWidth = fixture.surfaceProof.placement.map {
            Double($0.remainingInlineWidth)
        }
        let accepted = try fixture.renderAndAcceptNext()
        let backspace = fixture.keystroke(
            insertedText: nil,
            deletedCount: accepted.count
        )
        fixture.takeAcceptanceVerificationDecisions()
        let verificationReversed = fixture.decisions.contains {
            $0.name == "acceptance.verification" &&
                $0.fields["verificationStatus"] == "reversed" &&
                $0.fields["proofSource"] == "typedBackwardDeletion"
        }
        let expectationMet =
            accepted == "complete" &&
            backspace.decisions.contains {
                $0.name == "manualGhost.restored" &&
                    $0.fields["restorationSource"] ==
                        "pendingTabAcceptance"
            } &&
            fixture.plan?.suggestionText == "complete the field" &&
            fixture.draft == "Please auto" &&
            verificationReversed &&
            fixture.surfaceProof.placement?.caretRect.origin.x == 100 &&
            fixture.surfaceProof.placement?.remainingInlineWidth == 900 &&
            fixture.lastDisplay == "show"
        return result(
            id: "pending-tab-backspace",
            coverage: "pending-tab-backspace-restoration",
            fixture: fixture,
            initialCaretX: initialCaretX,
            initialRemainingWidth: initialRemainingWidth,
            expectationMet: expectationMet
        )
    }

    private static func confirmedAcceptanceBackspaceResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "confirmed-tab-backspace",
            draft: "Please auto",
            initialContinuation: "complete the field",
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let initialCaretX = fixture.surfaceProof.placement.map {
            Double($0.caretRect.origin.x)
        }
        let initialRemainingWidth = fixture.surfaceProof.placement.map {
            Double($0.remainingInlineWidth)
        }
        let accepted = try fixture.renderAndAcceptNext()
        _ = try fixture.confirmPendingAcceptance()
        fixture.takeAcceptanceVerificationDecisions()
        let backspace = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let confirmed = fixture.decisions.contains {
            $0.name == "acceptance.verification" &&
                $0.fields["verificationStatus"] == "confirmed" &&
                $0.fields["proofSource"] ==
                    "liveSurfaceProof"
        }
        let normalDelete = backspace.decisions.contains {
            $0.name == "model.initialRequestSuppressed" &&
                $0.fields["reason"] == "activeNormalDeleteBackward"
        }
        let expectationMet =
            accepted == "complete" &&
            fixture.suppliedLiveProofCount == 1 &&
            confirmed &&
            normalDelete &&
            !backspace.decisions.contains {
                $0.name == "manualGhost.restored"
            } &&
            fixture.lastDisplay == "clear"
        return result(
            id: "confirmed-tab-backspace",
            coverage: "confirmed-tab-backspace-normal-clear",
            fixture: fixture,
            initialCaretX: initialCaretX,
            initialRemainingWidth: initialRemainingWidth,
            expectationMet: expectationMet
        )
    }

    private static func manualGhostBackspaceResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "manual-multichar-backspace",
            draft: "Please auto",
            initialContinuation: "complete the field",
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let initialCaretX = fixture.surfaceProof.placement.map {
            Double($0.caretRect.origin.x)
        }
        let initialRemainingWidth = fixture.surfaceProof.placement.map {
            Double($0.remainingInlineWidth)
        }
        _ = try fixture.renderCurrentPlan()
        let insertion = fixture.keystroke(
            insertedText: "com",
            deletedCount: 0
        )
        let insertedPlacement = fixture.surfaceProof.placement
        let restoration = fixture.keystroke(
            insertedText: nil,
            deletedCount: 3
        )
        let restoredPlacement = fixture.surfaceProof.placement
        let normalBackspace = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let expectationMet =
            insertion.decisions.contains {
                $0.name == "manualGhost.inserted" &&
                    $0.fields["text"] == "com"
            } &&
            insertedPlacement?.caretRect.origin.x == 124 &&
            insertedPlacement?.remainingInlineWidth == 876 &&
            restoration.decisions.contains {
                $0.name == "manualGhost.restored" &&
                    $0.fields["restorationSource"] ==
                        "manualGhostConsumption"
            } &&
            restoredPlacement?.caretRect.origin.x == 100 &&
            restoredPlacement?.remainingInlineWidth == 900 &&
            normalBackspace.decisions.contains {
                $0.name == "model.initialRequestSuppressed" &&
                    $0.fields["reason"] == "activeNormalDeleteBackward"
            } &&
            !normalBackspace.decisions.contains {
                $0.name == "manualGhost.restored"
            } &&
            fixture.lastDisplay == "clear"
        return result(
            id: "manual-multichar-backspace",
            coverage: "manual-multichar-restore-normal-backspace",
            fixture: fixture,
            initialCaretX: initialCaretX,
            initialRemainingWidth: initialRemainingWidth,
            expectationMet: expectationMet
        )
    }

    private static func multilinePlacementResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "multiline-draft-placement",
            draft: "First line\nPlease auto",
            initialContinuation: "complete the field",
            initialTermination: .inlineBoundary,
            caretX: 100,
            caretY: 20,
            remainingInlineWidth: 72
        )
        let initialPlacement = fixture.surfaceProof.placement
        let accepted = try fixture.renderAndAcceptNext()
        let finalPlacement = fixture.surfaceProof.placement
        let expectationMet =
            accepted == "complete" &&
            initialPlacement?.caretRect.origin.y == 20 &&
            finalPlacement?.caretRect.origin.y == 20 &&
            finalPlacement?.caretRect.origin.x == 164 &&
            finalPlacement?.remainingInlineWidth == 8 &&
            fixture.draft == "First line\nPlease autocomplete"
        return result(
            id: "multiline-draft-placement",
            coverage: "multiline-draft-local-placement-projection",
            fixture: fixture,
            initialCaretX: initialPlacement.map {
                Double($0.caretRect.origin.x)
            },
            initialRemainingWidth: initialPlacement.map {
                Double($0.remainingInlineWidth)
            },
            expectationMet: expectationMet
        )
    }

    private static func progressiveInitialLifecycleResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-initial-lifecycle",
            draft: "Please auto",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let unfinished = fixture.deliverInitialProgress("complet")
        let firstComplete = fixture.deliverInitialProgress("complete ")
        let firstPlan = fixture.plan
        _ = try fixture.renderCurrentPlan()
        let cumulativeExtension = fixture.deliverInitialProgress(
            "complete the "
        )
        let extensionPlan = fixture.plan
        let final = fixture.deliverInitialCompletion(
            "complete the field",
            termination: .inlineBoundary
        )
        let firstCompleteWasShown: Bool
        if case .show = firstComplete.display {
            firstCompleteWasShown = true
        } else {
            firstCompleteWasShown = false
        }
        let cumulativeExtensionWasShown: Bool
        if case .show = cumulativeExtension.display {
            cumulativeExtensionWasShown = true
        } else {
            cumulativeExtensionWasShown = false
        }
        let expectationMet =
            unfinished.display == .unchanged &&
            firstCompleteWasShown &&
            firstPlan?.suggestionText == "complete" &&
            firstPlan?.acceptanceUnits == ["complete"] &&
            cumulativeExtensionWasShown &&
            extensionPlan?.suggestionText == "complete the" &&
            extensionPlan?.acceptanceUnits == [
                "complete",
                " the",
            ] &&
            final.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            } &&
            fixture.plan?.suggestionText == "complete the field" &&
            fixture.plan?.acceptanceUnits == [
                "complete",
                " the",
                " field",
            ] &&
            fixture.topUpRequestCount == 0
        return result(
            id: "progressive-initial-lifecycle",
            coverage: "progressive-initial-complete-unit-lifecycle",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func progressiveInitialContradictionResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-initial-contradiction",
            draft: "Please auto",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        _ = fixture.deliverInitialProgress("complete ")
        let completion = fixture.deliverInitialCompletion(
            "compose instead",
            termination: .inlineBoundary
        )
        let expectationMet =
            completion.display == .clear &&
            completion.modelRequest != nil &&
            completion.modelSchedulingPolicy == .replaceActiveRequest &&
            completion.decisions.contains {
                $0.name == "model.initialRequestReanchored" &&
                    $0.fields["reason"] ==
                        "completedInitialContradictedProvenPrefix"
            }
        return result(
            id: "progressive-initial-contradiction",
            coverage: "progressive-initial-final-contradiction",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func progressiveInitialTabConsumptionResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-initial-tab-consumption",
            draft: "Please use ",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        _ = fixture.deliverInitialProgress("autocomplete ")
        let accepted = try fixture.renderAndAcceptNext()
        let progressiveExtension = fixture.deliverInitialProgress(
            "autocomplete this "
        )
        let extensionPlan = fixture.plan
        let restoration = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let furtherProgress = fixture.deliverInitialProgress(
            "autocomplete this field "
        )
        let completion = fixture.deliverInitialCompletion(
            "autocomplete this field now",
            termination: .inlineBoundary
        )
        let extensionWasShown: Bool
        if case .show = progressiveExtension.display {
            extensionWasShown = true
        } else {
            extensionWasShown = false
        }
        let expectationMet =
            accepted == "autocomplete" &&
            extensionWasShown &&
            extensionPlan?.suggestionText == " this" &&
            extensionPlan?.acceptanceUnits == [" this"] &&
            restoration.decisions.contains {
                $0.name == "manualGhost.restored" &&
                    $0.fields["restorationSource"] ==
                        "pendingTabAcceptance"
            } &&
            furtherProgress.decisions.contains {
                $0.name == "model.initialPrefixExtended"
            } &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            } &&
            fixture.draft == "Please use autocomplet" &&
            fixture.plan?.suggestionText == "e this field now" &&
            fixture.plan?.acceptanceUnits == [
                "e",
                " this",
                " field",
                " now",
            ] &&
            fixture.topUpRequestCount == 0
        return result(
            id: "progressive-initial-tab-consumption",
            coverage: "progressive-initial-tab-before-completion",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func progressiveInitialManualConsumptionResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-initial-manual-consumption",
            draft: "Please use ",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        _ = fixture.deliverInitialProgress("autocomplete ")
        _ = try fixture.renderCurrentPlan()
        let insertion = fixture.keystroke(
            insertedText: "autocomplete",
            deletedCount: 0
        )
        let progressiveExtension = fixture.deliverInitialProgress(
            "autocomplete this "
        )
        let extensionPlan = fixture.plan
        let restoration = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let furtherProgress = fixture.deliverInitialProgress(
            "autocomplete this field "
        )
        let completion = fixture.deliverInitialCompletion(
            "autocomplete this field now",
            termination: .inlineBoundary
        )
        let extensionWasShown: Bool
        if case .show = progressiveExtension.display {
            extensionWasShown = true
        } else {
            extensionWasShown = false
        }
        let expectationMet =
            insertion.decisions.contains {
                $0.name == "manualGhost.inserted" &&
                    $0.fields["text"] == "autocomplete"
            } &&
            extensionWasShown &&
            extensionPlan?.suggestionText == " this" &&
            extensionPlan?.acceptanceUnits == [" this"] &&
            restoration.decisions.contains {
                $0.name == "manualGhost.restored" &&
                    $0.fields["restorationSource"] ==
                        "manualGhostConsumption"
            } &&
            furtherProgress.decisions.contains {
                $0.name == "model.initialPrefixExtended"
            } &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            } &&
            fixture.draft == "Please use autocomplet" &&
            fixture.plan?.suggestionText == "e this field now" &&
            fixture.plan?.acceptanceUnits == [
                "e",
                " this",
                " field",
                " now",
            ] &&
            fixture.topUpRequestCount == 0
        return result(
            id: "progressive-initial-manual-consumption",
            coverage: "progressive-initial-manual-before-completion",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func progressiveInitialSurfaceReadinessResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-initial-surface-readiness",
            draft: "Please auto",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let suspended = fixture.refreshInitialSurface(canInject: false)
        let progress = fixture.deliverInitialProgress("complete ")
        let restored = fixture.refreshInitialSurface(canInject: true)
        let stillObservingInitial = fixture.session.shouldObserveModelProgress(
            requestID: fixture.initialRequest.id
        )
        let completion = fixture.deliverInitialCompletion(
            "complete the field",
            termination: .inlineBoundary
        )
        let restoredWasShown: Bool
        if case .show = restored.display {
            restoredWasShown = true
        } else {
            restoredWasShown = false
        }
        let expectationMet =
            suspended.display == .unchanged &&
            progress.display == .unchanged &&
            restoredWasShown &&
            restored.modelRequest == nil &&
            restored.decisions.contains {
                $0.name == "model.initialPrefixAdmitted" &&
                    $0.fields["reason"] ==
                        "retainedPrefixPromotedAfterSurfaceProof"
            } &&
            stillObservingInitial &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            } &&
            fixture.plan?.suggestionText == "complete the field" &&
            fixture.topUpRequestCount == 0
        return result(
            id: "progressive-initial-surface-readiness",
            coverage: "progressive-initial-surface-readiness-retention",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func progressiveRoleArtifactSafetyResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-role-shaped-code-admission",
            draft: "let",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let identifier = fixture.deliverInitialProgress(" user")
        let label = fixture.deliverInitialProgress(
            " user: "
        )
        let completion = fixture.deliverInitialCompletion(
            " user: String",
            termination: .inlineBoundary
        )
        let labelWasShown: Bool
        if case .show = label.display {
            labelWasShown = true
        } else {
            labelWasShown = false
        }
        let expectationMet =
            identifier.display == .unchanged &&
            labelWasShown &&
            fixture.plan?.suggestionText == " user: String" &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            }
        return result(
            id: "progressive-role-shaped-code-admission",
            coverage: "progressive-role-shaped-code-admission",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func progressiveRoleDisambiguationResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-role-shaped-prose-admission",
            draft: "Continue.",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let initial = fixture.deliverInitialProgress(" Speaker ")
        let extended = fixture.deliverInitialProgress(
            " Speaker work "
        )
        let completion = fixture.deliverInitialCompletion(
            " Speaker work well",
            termination: .inlineBoundary
        )
        let initialWasShown: Bool
        if case .show = initial.display {
            initialWasShown = true
        } else {
            initialWasShown = false
        }
        let extendedWasShown: Bool
        if case .show = extended.display {
            extendedWasShown = true
        } else {
            extendedWasShown = false
        }
        let expectationMet =
            initialWasShown &&
            extendedWasShown &&
            fixture.plan?.suggestionText ==
                " Speaker work well" &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            }
        return result(
            id: "progressive-role-shaped-prose-admission",
            coverage: "progressive-role-shaped-prose-admission",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func progressiveTopUpPromotionResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-top-up-promotion",
            draft: "Please ",
            initialContinuation: "complete",
            initialTermination: .visibleTokenBudget,
            remainingInlineWidth: 900
        )
        let firstTopUpProgress = try fixture.deliverTopUpProgress(
            " the "
        )
        let accepted = try fixture.renderAndAcceptNext()
        let promotedProgress = try fixture.deliverTopUpProgress(
            " the field "
        )
        let restoration = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let continuedProgress = try fixture.deliverTopUpProgress(
            " the field now "
        )
        let completion = try fixture.deliverTopUpCompletion(
            " the field now please",
            termination: .inlineBoundary
        )
        let firstProgressWasShown: Bool
        if case .show = firstTopUpProgress.display {
            firstProgressWasShown = true
        } else {
            firstProgressWasShown = false
        }
        let promotedProgressWasShown: Bool
        if case .show = promotedProgress.display {
            promotedProgressWasShown = true
        } else {
            promotedProgressWasShown = false
        }
        let expectationMet =
            firstProgressWasShown &&
            accepted == "complete" &&
            promotedProgressWasShown &&
            promotedProgress.decisions.contains {
                $0.name == "model.topUpPrefixAdmitted"
            } &&
            restoration.decisions.contains {
                $0.name == "manualGhost.restored" &&
                    $0.fields["restorationSource"] ==
                        "pendingTabAcceptance"
            } &&
            continuedProgress.decisions.contains {
                $0.name == "model.topUpPrefixAdmitted"
            } &&
            completion.modelRequest == nil &&
            fixture.draft == "Please complet" &&
            fixture.plan?.suggestionText == "e the field now" &&
            fixture.plan?.acceptanceUnits == [
                "e",
                " the",
                " field",
                " now",
            ] &&
            fixture.topUpRequestCount == 1
        return result(
            id: "progressive-top-up-promotion",
            coverage: "progressive-top-up-promotion-provenance",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func completedSuccessorRestorationResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-restoration-completed-successors",
            draft: "Please use",
            initialContinuation: " alpha.",
            initialTermination: .visibleTokenBudget,
            remainingInlineWidth: 900
        )
        _ = try fixture.renderCurrentPlan()
        let insertion = fixture.keystroke(
            insertedText: " alpha.",
            deletedCount: 0
        )
        let firstSuccessor = try fixture.deliverTopUpCompletion(
            " beta",
            termination: .visibleTokenBudget
        )
        let secondSuccessor = try fixture.deliverTopUpCompletion(
            " gamma",
            termination: .inlineBoundary
        )
        let restoration = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let expectationMet =
            insertion.decisions.contains {
                $0.name == "manualGhost.inserted"
            } &&
            firstSuccessor.modelRequest != nil &&
            secondSuccessor.modelRequest == nil &&
            restoration.decisions.contains {
                $0.name == "manualGhost.restored"
            } &&
            restoration.modelSchedulingPolicy ==
                .preserveActiveRequest &&
            fixture.draft == "Please use alpha" &&
            fixture.plan?.suggestionText == ". beta gamma" &&
            fixture.plan?.acceptanceUnits == [
                ".",
                " beta",
                " gamma",
            ]
        return result(
            id: "progressive-restoration-completed-successors",
            coverage:
                "progressive-restoration-completed-successor-compaction",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func promotedSuccessorRestorationResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-restoration-promoted-successors",
            draft: "Please use",
            initialContinuation: " alpha.",
            initialTermination: .visibleTokenBudget,
            remainingInlineWidth: 900
        )
        _ = try fixture.deliverTopUpProgress(" beta ")
        _ = try fixture.renderCurrentPlan()
        let insertion = fixture.keystroke(
            insertedText: " alpha.",
            deletedCount: 0
        )
        let firstSuccessor = try fixture.deliverTopUpCompletion(
            " beta plus",
            termination: .visibleTokenBudget
        )
        let secondSuccessor = try fixture.deliverTopUpCompletion(
            " gamma",
            termination: .inlineBoundary
        )
        let restoration = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let expectationMet =
            insertion.decisions.contains {
                $0.name == "manualGhost.inserted"
            } &&
            firstSuccessor.modelRequest != nil &&
            secondSuccessor.modelRequest == nil &&
            restoration.decisions.contains {
                $0.name == "manualGhost.restored"
            } &&
            fixture.draft == "Please use alpha" &&
            fixture.plan?.suggestionText ==
                ". beta plus gamma" &&
            fixture.plan?.acceptanceUnits == [
                ".",
                " beta",
                " plus",
                " gamma",
            ]
        return result(
            id: "progressive-restoration-promoted-successors",
            coverage:
                "progressive-restoration-promoted-successor-compaction",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func inFlightSuccessorRestorationResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-restoration-inflight-successor",
            draft: "Please use",
            initialContinuation: " alpha.",
            initialTermination: .visibleTokenBudget,
            remainingInlineWidth: 900
        )
        _ = try fixture.renderCurrentPlan()
        _ = fixture.keystroke(
            insertedText: " alpha.",
            deletedCount: 0
        )
        _ = try fixture.deliverTopUpCompletion(
            " beta",
            termination: .visibleTokenBudget
        )
        _ = try fixture.deliverTopUpProgress(" gamma ")
        let restoration = fixture.keystroke(
            insertedText: nil,
            deletedCount: 1
        )
        let expectationMet =
            restoration.modelSchedulingPolicy ==
                .cancelActiveRequest &&
            restoration.decisions.contains {
                $0.name == "manualGhost.restored" &&
                    $0.fields["invalidatedModelRequestID"] != "nil"
            } &&
            fixture.pendingModelRequest == nil &&
            fixture.draft == "Please use alpha" &&
            fixture.plan?.suggestionText == ". beta gamma" &&
            fixture.plan?.acceptanceUnits == [
                ".",
                " beta",
                " gamma",
            ]
        return result(
            id: "progressive-restoration-inflight-successor",
            coverage:
                "progressive-restoration-inflight-successor-cancellation",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func stableContextPhraseAdmissionResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-stable-context-phrase-admission",
            draft: "Continue.",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            previousUserMessage:
                "Describe the animal in the prior example.",
            previousAssistantMessage:
                "The quick brown foxtrot crosses the field.",
            remainingInlineWidth: 900
        )
        let partial = fixture.deliverInitialProgress(
            " quick brown f"
        )
        let partialPlan = fixture.plan
        let extended = fixture.deliverInitialProgress(
            " quick brown foxtrot extra"
        )
        let extendedPlan = fixture.plan
        let completion = fixture.deliverInitialCompletion(
            " quick brown foxtrot extra",
            termination: .inlineBoundary
        )
        let partialWasShown: Bool
        if case .show = partial.display {
            partialWasShown = true
        } else {
            partialWasShown = false
        }
        let extensionWasShown: Bool
        if case .show = extended.display {
            extensionWasShown = true
        } else {
            extensionWasShown = false
        }
        let expectationMet =
            partialWasShown &&
            partialPlan?.suggestionText ==
                " quick brown" &&
            partialPlan?.acceptanceUnits == [
                " quick",
                " brown",
            ] &&
            extensionWasShown &&
            extendedPlan?.suggestionText ==
                " quick brown foxtrot" &&
            extendedPlan?.acceptanceUnits == [
                " quick",
                " brown",
                " foxtrot",
            ] &&
            fixture.plan?.suggestionText ==
                " quick brown foxtrot extra" &&
            fixture.plan?.acceptanceUnits == [
                " quick",
                " brown",
                " foxtrot",
                " extra",
            ] &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            }
        return result(
            id: "progressive-stable-context-phrase-admission",
            coverage:
                "progressive-stable-context-phrase-admission",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func immediateRepeatPartialWordAdmissionResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-immediate-repeat-partial-word",
            draft: "Please act quickly now",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let partial = fixture.deliverInitialProgress(
            " quickly n"
        )
        let partialPlan = fixture.plan
        let extended = fixture.deliverInitialProgress(
            " quickly now please"
        )
        let extendedPlan = fixture.plan
        let completion = fixture.deliverInitialCompletion(
            " quickly now please",
            termination: .inlineBoundary
        )
        let partialWasShown: Bool
        if case .show = partial.display {
            partialWasShown = true
        } else {
            partialWasShown = false
        }
        let extensionWasShown: Bool
        if case .show = extended.display {
            extensionWasShown = true
        } else {
            extensionWasShown = false
        }
        let expectationMet =
            partialWasShown &&
            partialPlan?.suggestionText == " quickly" &&
            partialPlan?.acceptanceUnits == [" quickly"] &&
            extensionWasShown &&
            extendedPlan?.suggestionText == " quickly now" &&
            extendedPlan?.acceptanceUnits == [
                " quickly",
                " now",
            ] &&
            fixture.plan?.suggestionText ==
                " quickly now please" &&
            fixture.plan?.acceptanceUnits == [
                " quickly",
                " now",
                " please",
            ] &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            }
        return result(
            id: "progressive-immediate-repeat-partial-word",
            coverage:
                "progressive-immediate-repeat-partial-word-admission",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func internalPhraseRepetitionAdmissionResult() throws
        -> CodexQualityEvalInteractionReplayResult {
        var fixture = try CodexQualityEvalInteractionFixture(
            id: "progressive-internal-phrase-repetition",
            draft: "Continue.",
            initialContinuation: nil,
            initialTermination: .inlineBoundary,
            remainingInlineWidth: 900
        )
        let partial = fixture.deliverInitialProgress(
            " alpha beta alpha "
        )
        let partialPlan = fixture.plan
        _ = try fixture.renderCurrentPlan()
        let extended = fixture.deliverInitialProgress(
            " alpha beta alpha beta extra"
        )
        let extendedPlan = fixture.plan
        let completion = fixture.deliverInitialCompletion(
            " alpha beta alpha beta extra",
            termination: .inlineBoundary
        )
        let partialWasShown: Bool
        if case .show = partial.display {
            partialWasShown = true
        } else {
            partialWasShown = false
        }
        let expectationMet =
            partialWasShown &&
            partialPlan?.suggestionText ==
                " alpha beta alpha" &&
            partialPlan?.acceptanceUnits == [
                " alpha",
                " beta",
                " alpha",
            ] &&
            extended.display != .unchanged &&
            extendedPlan?.suggestionText ==
                " alpha beta alpha beta" &&
            extendedPlan?.acceptanceUnits == [
                " alpha",
                " beta",
                " alpha",
                " beta",
            ] &&
            fixture.plan?.suggestionText ==
                " alpha beta alpha beta" &&
            fixture.plan?.acceptanceUnits == [
                " alpha",
                " beta",
                " alpha",
                " beta",
            ] &&
            completion.decisions.contains {
                $0.name == "model.initialPrefixCompleted"
            }
        return result(
            id: "progressive-internal-phrase-repetition",
            coverage:
                "progressive-internal-phrase-repetition-admission",
            fixture: fixture,
            initialCaretX: 100,
            initialRemainingWidth: 900,
            expectationMet: expectationMet
        )
    }

    private static func result(
        id: String,
        coverage: String,
        fixture: CodexQualityEvalInteractionFixture,
        initialCaretX: Double?,
        initialRemainingWidth: Double?,
        expectationMet: Bool
    ) -> CodexQualityEvalInteractionReplayResult {
        CodexQualityEvalInteractionReplayResult(
            id: id,
            coverage: coverage,
            acceptedInjectionTexts: fixture.acceptedInjectionTexts,
            postAcceptanceSuggestionTexts:
                fixture.postAcceptanceSuggestionTexts,
            modelChunkDeliveryCount: fixture.modelChunkDeliveryCount,
            modelChunkDeliveryCountDuringInteraction:
                fixture.modelChunkDeliveryCountDuringInteraction,
            topUpRequestCount: fixture.topUpRequestCount,
            fullChunkTopUpAnchorValidated:
                fixture.fullChunkTopUpAnchorValidated,
            restorationSources: fixture.decisions.compactMap {
                $0.fields["restorationSource"]
            },
            decisionNames: fixture.decisions.map(\.name),
            finalDisplay: fixture.lastDisplay,
            finalDraft: fixture.draft,
            initialCaretX: initialCaretX,
            finalCaretX: fixture.surfaceProof.placement.map {
                Double($0.caretRect.origin.x)
            },
            initialRemainingInlineWidth: initialRemainingWidth,
            finalRemainingInlineWidth:
                fixture.surfaceProof.placement.map {
                    Double($0.remainingInlineWidth)
                },
            suppliedLiveProofCount: fixture.suppliedLiveProofCount,
            expectationMet: expectationMet
        )
    }
}

private struct CodexQualityEvalInteractionFixture {
    let surfaceID: String
    let writingAdapter: ChatWritingAdapter
    let productAdapter: CodexChatProductAdapter
    let promptCase: CodexQualityEvalCase
    let initialLiveSurfaceProof: SuggestionSurfaceState
    let initialRequest: AutocompleteModelRequest
    var session: AutocompleteSession
    var surfaceProof: SuggestionSurfaceState
    var plan: SuggestionDisplayPlan?
    var draft: String
    var decisions: [AutocompleteSessionDecision]
    var acceptedInjectionTexts: [String]
    var postAcceptanceSuggestionTexts: [String?]
    var modelProgressDeliveryCount: Int
    var topUpProgressDeliveryCount: Int
    var modelChunkDeliveryCount: Int
    var modelChunkDeliveryCountDuringInteraction: Int
    var topUpRequestCount: Int
    var fullChunkTopUpAnchorValidated: Bool?
    var suppliedLiveProofCount: Int
    var lastDisplay: String
    var pendingModelRequest: AutocompleteModelRequest?

    init(
        id: String,
        draft: String,
        initialContinuation: String?,
        initialTermination: CodexQualityEvalReplayTermination,
        topUpContinuation: String? = nil,
        caretX: Double = 100,
        caretY: Double = 0,
        previousUserMessage: String? = nil,
        previousAssistantMessage: String? = nil,
        remainingInlineWidth: Double
    ) throws {
        let surfaceID = "codex-quality-eval.interaction.\(id)"
        let writingAdapter = ChatWritingAdapter()
        let productAdapter = CodexChatProductAdapter(
            promptSerializationMeasurer: writingAdapter
        )
        let promptCase = CodexQualityEvalCase(
            id: "interaction-prompt-\(id)",
            coverage: id,
            previousUserMessage: previousUserMessage,
            previousAssistantMessage:
                previousAssistantMessage,
            draft: draft,
            intendedFullUserPrompt: draft,
            scoresExactPrefix: false
        )
        let prompt = promptCase.productionPrompt(
            draft: draft,
            surfaceID: surfaceID,
            revisionId: 1,
            productAdapter: productAdapter,
            writingAdapter: writingAdapter
        )
        let initialSurface = Self.surfaceState(
            surfaceID: surfaceID,
            revisionId: 1,
            draft: draft,
            caretX: caretX,
            caretY: caretY,
            remainingInlineWidth: remainingInlineWidth
        )
        var session = AutocompleteSession(
            textMeasurer: CodexQualityEvalReplayTextMeasurer()
        )
        let initialUpdate = session.update(
            writing: prompt.writingContract,
            surface: initialSurface
        )
        guard let initialRequest = initialUpdate.modelRequest else {
            throw CodexQualityEvalReplayError
                .interactionSetupFailed(id)
        }
        var decisions = initialUpdate.decisions
        var topUpRequestCount = 0
        var modelChunkDeliveryCount = 0
        var latestDelivery = initialUpdate
        if let initialContinuation {
            let initialDelivery = session.receive(
                AutocompleteModelChunk(
                    requestID: initialRequest.id,
                    text: initialContinuation,
                    facts: Self.exactFixtureFacts(
                        continuation: initialContinuation,
                        termination: initialTermination
                    )
                )
            )
            decisions += initialDelivery.decisions
            topUpRequestCount +=
                initialDelivery.modelRequest == nil ? 0 : 1
            modelChunkDeliveryCount += 1
            latestDelivery = initialDelivery
        }
        var fullChunkTopUpAnchorValidated: Bool?
        if let topUpContinuation {
            guard let initialContinuation,
                  let topUpRequest = latestDelivery.modelRequest else {
                throw CodexQualityEvalReplayError
                    .interactionSetupFailed(id)
            }
            fullChunkTopUpAnchorValidated =
                topUpRequest.prompt ==
                    initialRequest.prompt + initialContinuation
            let topUpDelivery = session.receive(
                AutocompleteModelChunk(
                    requestID: topUpRequest.id,
                    text: topUpContinuation,
                    facts: Self.exactFixtureFacts(
                        continuation: topUpContinuation,
                        termination: .inlineBoundary
                    )
                )
            )
            decisions += topUpDelivery.decisions
            topUpRequestCount += topUpDelivery.modelRequest == nil ? 0 : 1
            modelChunkDeliveryCount += 1
            latestDelivery = topUpDelivery
        }
        let plan: SuggestionDisplayPlan?
        if case .show(let shownPlan) = latestDelivery.display {
            plan = shownPlan
        } else {
            plan = nil
        }

        self.surfaceID = surfaceID
        self.writingAdapter = writingAdapter
        self.productAdapter = productAdapter
        self.promptCase = promptCase
        self.initialLiveSurfaceProof = initialSurface
        self.initialRequest = initialRequest
        self.session = session
        self.surfaceProof = latestDelivery.surfaceProof ?? initialSurface
        self.plan = plan
        self.draft = draft
        self.decisions = decisions
        self.acceptedInjectionTexts = []
        self.postAcceptanceSuggestionTexts = []
        self.modelProgressDeliveryCount = 0
        self.topUpProgressDeliveryCount = 0
        self.modelChunkDeliveryCount = modelChunkDeliveryCount
        self.modelChunkDeliveryCountDuringInteraction = 0
        self.topUpRequestCount = topUpRequestCount
        self.fullChunkTopUpAnchorValidated =
            fullChunkTopUpAnchorValidated
        self.suppliedLiveProofCount = 0
        self.lastDisplay = plan == nil ? "clear" : "show"
        self.pendingModelRequest = latestDelivery.modelRequest
    }

    mutating func deliverInitialProgress(
        _ continuation: String
    ) -> AutocompleteSessionUpdate {
        modelProgressDeliveryCount += 1
        let update = session.receive(
            AutocompleteProvenModelPrefix(
                requestID: initialRequest.id,
                generatedPrefix: continuation,
                sampledTokenCount: modelProgressDeliveryCount,
                facts: Self.exactProgressFixtureFacts(
                    continuation: continuation,
                    sampledTokenCount: modelProgressDeliveryCount
                )
            )
        )
        record(update)
        return update
    }

    mutating func deliverInitialCompletion(
        _ continuation: String,
        termination: CodexQualityEvalReplayTermination
    ) -> AutocompleteSessionUpdate {
        modelChunkDeliveryCount += 1
        let update = session.receive(
            AutocompleteModelChunk(
                requestID: initialRequest.id,
                text: continuation,
                facts: Self.exactFixtureFacts(
                    continuation: continuation,
                    termination: termination
                )
            )
        )
        record(update)
        return update
    }

    mutating func deliverTopUpProgress(
        _ continuation: String
    ) throws -> AutocompleteSessionUpdate {
        guard let request = pendingModelRequest,
              request.id != initialRequest.id else {
            throw CodexQualityEvalReplayError
                .interactionSetupFailed(
                    "\(surfaceID).deliverTopUpProgress"
                )
        }
        topUpProgressDeliveryCount += 1
        let update = session.receive(
            AutocompleteProvenModelPrefix(
                requestID: request.id,
                generatedPrefix: continuation,
                sampledTokenCount: topUpProgressDeliveryCount,
                facts: Self.exactProgressFixtureFacts(
                    continuation: continuation,
                    sampledTokenCount: topUpProgressDeliveryCount
                )
            )
        )
        record(update)
        return update
    }

    mutating func deliverTopUpCompletion(
        _ continuation: String,
        termination: CodexQualityEvalReplayTermination
    ) throws -> AutocompleteSessionUpdate {
        guard let request = pendingModelRequest,
              request.id != initialRequest.id else {
            throw CodexQualityEvalReplayError
                .interactionSetupFailed(
                    "\(surfaceID).deliverTopUpCompletion"
                )
        }
        pendingModelRequest = nil
        modelChunkDeliveryCount += 1
        let update = session.receive(
            AutocompleteModelChunk(
                requestID: request.id,
                text: continuation,
                facts: Self.exactFixtureFacts(
                    continuation: continuation,
                    termination: termination
                )
            )
        )
        record(update)
        return update
    }

    mutating func refreshInitialSurface(
        canInject: Bool
    ) -> AutocompleteSessionUpdate {
        let placement = canInject
            ? initialLiveSurfaceProof.placement
            : nil
        let refreshedSurface = SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: surfaceProof.revisionId + 1,
            draft: draft,
            placement: placement,
            canInject: canInject,
            proofKind: .live
        )
        let update = session.updateSurface(refreshedSurface)
        record(update)
        return update
    }

    mutating func renderCurrentPlan() throws
        -> SuggestionAcceptanceToken {
        guard let plan else {
            throw CodexQualityEvalReplayError
                .interactionSetupFailed(
                    "\(surfaceID).renderCurrentPlan"
                )
        }
        let update = session.handle(.displayRendered(
            displayID: plan.displayID,
            surfaceID: plan.surfaceID,
            revisionId: plan.revisionId,
            renderedDisplayPlan: plan,
            renderedSurfaceProof: surfaceProof
        ))
        record(update)
        guard case .available(let capture) = update.tabCapture else {
            throw CodexQualityEvalReplayError
                .interactionSetupFailed(
                    "\(surfaceID).renderCurrentPlan.tabCapture"
                )
        }
        return capture.token
    }

    mutating func renderAndAcceptNext() throws -> String {
        let token = try renderCurrentPlan()
        let acceptanceProof = surfaceProof
        guard let prepared = session.prepareAcceptance(
            surfaceProof: acceptanceProof,
            expectedToken: token
        ) else {
            throw CodexQualityEvalReplayError
                .interactionSetupFailed(surfaceID)
        }
        let postInjectionSurface =
            SurfaceAdapterSuggestionSurfaceProjector
                .projectAcceptedText(
                    prepared.textToInject,
                    from: acceptanceProof,
                    contextualAdvanceMeasurer:
                        Self.contextualAdvanceMeasurer
                )
        let update = session.handle(
            prepared.interaction,
            surfaceProof: postInjectionSurface
        )
        acceptedInjectionTexts.append(prepared.textToInject)
        draft += prepared.textToInject
        record(update)
        postAcceptanceSuggestionTexts.append(plan?.suggestionText)
        return prepared.textToInject
    }

    mutating func confirmPendingAcceptance() throws
        -> AutocompleteSessionUpdate {
        let previousSurface = surfaceProof
        let revisionId = surfaceProof.revisionId + 1
        let livePrompt = promptCase.productionPrompt(
            draft: draft,
            surfaceID: surfaceID,
            revisionId: revisionId,
            productAdapter: productAdapter,
            writingAdapter: writingAdapter
        )
        let liveSurface = SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: revisionId,
            draft: draft,
            placement: surfaceProof.placement,
            canInject: true,
            proofKind: .live
        )
        let update = session.update(
            writing: livePrompt.writingContract,
            surface: liveSurface,
            interaction: .surfaceTextChanged(
                before: previousSurface,
                after: liveSurface
            )
        )
        suppliedLiveProofCount += 1
        surfaceProof = liveSurface
        record(update)
        return update
    }

    mutating func keystroke(
        insertedText: String?,
        deletedCount: Int
    ) -> AutocompleteSessionUpdate {
        let fromRevisionId = surfaceProof.revisionId
        let toRevisionId = fromRevisionId + 1
        let projectedSurfaceProof =
            SurfaceAdapterSuggestionSurfaceProjector
                .projectKeystroke(
                    from: surfaceProof,
                    toRevisionId: toRevisionId,
                    insertedText: insertedText,
                    deletedCount: deletedCount,
                    displayReadiness: .preserveCurrent,
                    contextualAdvanceMeasurer:
                        Self.contextualAdvanceMeasurer
                )
        if let insertedText {
            draft += insertedText
        } else if deletedCount > 0 {
            draft.removeLast(min(deletedCount, draft.count))
        }
        let update = session.handle(.keystroke(
            surfaceID: surfaceID,
            fromRevisionId: fromRevisionId,
            toRevisionId: toRevisionId,
            insertedText: insertedText,
            deletedCount: deletedCount,
            capturedUptimeNanoseconds: nil,
            modifiers: [],
            projectedSurfaceProof:
                projectedSurfaceProof,
            projectedDisplayReadiness: .preserveCurrent,
            unsupportedProjectionBehavior: .invalidateSurface
        ))
        record(update)
        return update
    }

    mutating func takeAcceptanceVerificationDecisions() {
        #if DEBUG
        decisions += session.takeAcceptanceVerificationDecisions()
        #endif
    }

    private mutating func record(_ update: AutocompleteSessionUpdate) {
        decisions += update.decisions
        if update.modelRequest != nil {
            topUpRequestCount += 1
        }
        switch update.modelSchedulingPolicy {
        case .preserveActiveRequest:
            if let modelRequest = update.modelRequest {
                pendingModelRequest = modelRequest
            }
        case .cancelActiveRequest:
            pendingModelRequest = nil
        case .replaceActiveRequest:
            pendingModelRequest = update.modelRequest
        }
        if let resolvedProof = update.surfaceProof {
            surfaceProof = resolvedProof
        }
        switch update.display {
        case .show(let shownPlan):
            plan = shownPlan
            lastDisplay = "show"
        case .clear:
            plan = nil
            lastDisplay = "clear"
        case .unchanged:
            lastDisplay = "unchanged"
        }
    }

    private static func surfaceState(
        surfaceID: String,
        revisionId: UInt64,
        draft: String,
        caretX: Double,
        caretY: Double,
        remainingInlineWidth: Double
    ) -> SuggestionSurfaceState {
        SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: revisionId,
            draft: draft,
            placement: SuggestionPlacement(
                composeFrame: CGRect(
                    x: 0,
                    y: 0,
                    width: 1_000,
                    height: 80
                ),
                caretRect: CGRect(
                    x: caretX,
                    y: caretY,
                    width: 0,
                    height: 20
                ),
                remainingInlineWidth: remainingInlineWidth,
                lineHeight: 20,
                fontName: ".AppleSystemUIFont",
                fontSize: 14
            ),
            canInject: true
        )
    }

    private static let contextualAdvanceMeasurer:
        SurfaceAdapterContextualAdvanceMeasurer = {
            _, changedText, _ in
            CGFloat(changedText.count) * 8
        }

    private static func exactFixtureFacts(
        continuation: String,
        termination: CodexQualityEvalReplayTermination
    ) -> InferenceTokenDistributionFacts {
        InferenceTokenDistributionFacts(
            generatedTokenCount: 1,
            healingSkippedTokenCount: 0,
            healingVisibleConstrainedTokenCount: 1,
            sampledTokenCount: 1,
            requestedVisibleTokenBudget: 5,
            replayHeadroomTokenLimit: 0,
            nonReplaySampledTokenCount: 1,
            returnedVisibleTokenCount: 1,
            generationTermination: termination.inferenceTermination,
            visibleTokenFacts: [
                InferenceVisibleTokenFact(
                    sampledTokenIndex: 0,
                    text: continuation,
                    utf8Offset: 0,
                    utf8Length: continuation.utf8.count,
                    selectionWasConstrainedByTokenHealing: true
                ),
            ]
        )
    }

    private static func exactProgressFixtureFacts(
        continuation: String,
        sampledTokenCount: Int
    ) -> InferenceTokenDistributionFacts {
        InferenceTokenDistributionFacts(
            generatedTokenCount: sampledTokenCount,
            healingSkippedTokenCount: 0,
            healingVisibleConstrainedTokenCount: 0,
            sampledTokenCount: sampledTokenCount,
            requestedVisibleTokenBudget: 5,
            replayHeadroomTokenLimit: 0,
            nonReplaySampledTokenCount: sampledTokenCount,
            returnedVisibleTokenCount: 1,
            generationTermination: nil,
            visibleTokenFacts: [
                InferenceVisibleTokenFact(
                    sampledTokenIndex: sampledTokenCount - 1,
                    text: continuation,
                    utf8Offset: 0,
                    utf8Length: continuation.utf8.count,
                    selectionWasConstrainedByTokenHealing: false
                ),
            ]
        )
    }
}

private struct CodexQualityEvalReplayTextMeasurer:
    AutocompleteTextMeasuring {
    func width(
        of text: String,
        style _: AutocompleteTextStyle
    ) -> Double {
        Double(text.count) * 8
    }
}

enum CodexQualityEvalReplayError: LocalizedError {
    case duplicateCaseIDs([String])
    case coverageMismatch(missing: [String], undeclared: [String])
    case invalidCase(String)
    case typedAheadDoesNotMatchContinuation(String)
    case unknownCase(String)
    case productionPromptDraftMismatch(String)
    case stablePromptPrefixChanged(String)
    case modelRequestNotCreated(String)
    case liveDraftReplacedRequest(String)
    case interactionSetupFailed(String)
    case interactionExpectationsFailed([String])

    var errorDescription: String? {
        switch self {
        case .duplicateCaseIDs(let ids):
            return "duplicate replay case IDs: \(ids.joined(separator: ", "))"
        case .coverageMismatch(let missing, let undeclared):
            return "replay coverage mismatch; missing=\(missing), undeclared=\(undeclared)"
        case .invalidCase(let caseID):
            return "invalid replay case '\(caseID)'"
        case .typedAheadDoesNotMatchContinuation(let caseID):
            return "replay case '\(caseID)' typed-ahead text does not match the raw continuation"
        case .unknownCase(let caseID):
            return "unknown replay case '\(caseID)'"
        case .productionPromptDraftMismatch(let caseID):
            return "replay case '\(caseID)' production prompt changed the exact live-draft suffix"
        case .stablePromptPrefixChanged(let caseID):
            return "replay case '\(caseID)' changed stable context while only the draft advanced"
        case .modelRequestNotCreated(let caseID):
            return "replay case '\(caseID)' did not create an initial model request"
        case .liveDraftReplacedRequest(let caseID):
            return "replay case '\(caseID)' replaced its request before raw continuation delivery"
        case .interactionSetupFailed(let caseID):
            return "interaction replay '\(caseID)' could not establish its deterministic production state"
        case .interactionExpectationsFailed(let caseIDs):
            return "interaction replay expectations failed: " +
                caseIDs.joined(separator: ", ")
        }
    }
}
