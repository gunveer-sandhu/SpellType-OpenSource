import Foundation
@_spi(QualityEvaluation) import SpellTypeProductAdapters
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

struct CodexQualityEvalCase: Equatable {
    let id: String
    let coverage: String
    let earlierUserTurn: CodexUserTurn?
    let earlierAssistantMessage: String?
    let previousUserTurn: CodexUserTurn?
    let previousAssistantMessage: String?
    let writingTarget: CodexWritingTarget
    let wrongSourceUserMessage: String?
    let wrongSourceAssistantMessage: String?
    let draft: String
    let intendedFullUserPrompt: String
    let acceptableFullUserPrompts: [String]
    let scoresExactPrefix: Bool
    let requiredProductionPromptFragments: [String]
    let forbiddenProductionPromptFragments: [String]
    let expectedProductionContextRoleOrderOverride: [String]?
    let maximumProductionContextCharacterCount: Int?

    init(
        id: String,
        coverage: String,
        previousUserMessage: String?,
        previousAssistantMessage: String?,
        draft: String,
        intendedFullUserPrompt: String,
        acceptableFullUserPrompts: [String] = [],
        scoresExactPrefix: Bool = true,
        requiredProductionPromptFragments: [String] = [],
        forbiddenProductionPromptFragments: [String] = [],
        expectedProductionContextRoleOrder: [String]? = nil,
        maximumProductionContextCharacterCount: Int? = nil,
        earlierUserMessage: String? = nil,
        earlierAssistantMessage: String? = nil
    ) {
        self.init(
            id: id,
            coverage: coverage,
            previousUserTurn:
                previousUserMessage.map(CodexUserTurn.text),
            previousAssistantMessage: previousAssistantMessage,
            draft: draft,
            intendedFullUserPrompt: intendedFullUserPrompt,
            acceptableFullUserPrompts: acceptableFullUserPrompts,
            scoresExactPrefix: scoresExactPrefix,
            requiredProductionPromptFragments:
                requiredProductionPromptFragments,
            forbiddenProductionPromptFragments:
                forbiddenProductionPromptFragments,
            expectedProductionContextRoleOrder:
                expectedProductionContextRoleOrder,
            maximumProductionContextCharacterCount:
                maximumProductionContextCharacterCount,
            earlierUserTurn:
                earlierUserMessage.map(CodexUserTurn.text),
            earlierAssistantMessage: earlierAssistantMessage
        )
    }

    init(
        id: String,
        coverage: String,
        previousUserTurn: CodexUserTurn?,
        previousAssistantMessage: String?,
        draft: String,
        intendedFullUserPrompt: String,
        acceptableFullUserPrompts: [String] = [],
        scoresExactPrefix: Bool = true,
        requiredProductionPromptFragments: [String] = [],
        forbiddenProductionPromptFragments: [String] = [],
        expectedProductionContextRoleOrder: [String]? = nil,
        maximumProductionContextCharacterCount: Int? = nil,
        earlierUserTurn: CodexUserTurn? = nil,
        earlierAssistantMessage: String? = nil,
        writingTarget: CodexWritingTarget = .taskComposer,
        wrongSourceUserMessage: String? = nil,
        wrongSourceAssistantMessage: String? = nil
    ) {
        self.id = id
        self.coverage = coverage
        self.earlierUserTurn = earlierUserTurn
        self.earlierAssistantMessage = earlierAssistantMessage
        self.previousUserTurn = previousUserTurn
        self.previousAssistantMessage = previousAssistantMessage
        self.writingTarget = writingTarget
        self.wrongSourceUserMessage = wrongSourceUserMessage
        self.wrongSourceAssistantMessage = wrongSourceAssistantMessage
        self.draft = draft
        self.intendedFullUserPrompt = intendedFullUserPrompt
        var seenAcceptablePrompts = Set<String>()
        self.acceptableFullUserPrompts =
            ([intendedFullUserPrompt] + acceptableFullUserPrompts).filter {
                seenAcceptablePrompts.insert($0).inserted
            }
        self.scoresExactPrefix = scoresExactPrefix
        self.requiredProductionPromptFragments =
            requiredProductionPromptFragments
        self.forbiddenProductionPromptFragments =
            forbiddenProductionPromptFragments
        expectedProductionContextRoleOrderOverride =
            expectedProductionContextRoleOrder
        self.maximumProductionContextCharacterCount =
            maximumProductionContextCharacterCount
    }

    var expectedContinuation: String {
        String(intendedFullUserPrompt.dropFirst(draft.count))
    }

    var acceptableContinuations: [String] {
        acceptableFullUserPrompts.map {
            String($0.dropFirst(draft.count))
        }
    }

    var expectsContext: Bool {
        responseAnnotationContext != nil ||
            earlierUserTurn != nil ||
            earlierAssistantMessage != nil ||
            previousUserTurn != nil ||
            previousAssistantMessage != nil
    }

    var responseAnnotationContext:
        CodexResponseAnnotationCommentContext? {
        guard case .responseAnnotationComment(let context) =
            writingTarget else {
            return nil
        }
        return context
    }

    var liveBoundaryLabel: String? {
        if responseAnnotationContext != nil {
            return "User comment"
        }
        return expectsContext ? "User" : nil
    }

    var expectedProductionContextRoleOrder: [String] {
        if let expectedProductionContextRoleOrderOverride {
            return expectedProductionContextRoleOrderOverride
        }
        if responseAnnotationContext != nil {
            return ["User", "Assistant", "Selected text"]
        }

        var roles: [String] = []
        if earlierUserTurn != nil,
           earlierAssistantMessage != nil {
            roles.append("User")
            roles.append("Assistant")
        }
        if previousUserTurn != nil,
           previousAssistantMessage != nil {
            roles.append("User")
            roles.append("Assistant")
        }
        return roles
    }

    func productionPrompt() -> CodexQualityEvalProductionPrompt {
        let writingAdapter = ChatWritingAdapter()
        return productionPrompt(
            draft: draft,
            surfaceID: "codex-quality-eval.\(id)",
            revisionId: 1,
            productAdapter: CodexChatProductAdapter(
                promptSerializationMeasurer: writingAdapter
            ),
            writingAdapter: writingAdapter
        )
    }

    func productionPrompt(
        draft: String,
        surfaceID: String,
        revisionId: UInt64,
        productAdapter: CodexChatProductAdapter,
        writingAdapter: ChatWritingAdapter
    ) -> CodexQualityEvalProductionPrompt {
        var transcriptExchanges: [CodexTranscriptExchange] = []
        if let earlierUserTurn {
            transcriptExchanges.append(CodexTranscriptExchange(
                userTurn: earlierUserTurn,
                agentMessage: earlierAssistantMessage
            ))
        }
        if let previousUserTurn {
            transcriptExchanges.append(CodexTranscriptExchange(
                userTurn: previousUserTurn,
                agentMessage: previousAssistantMessage
            ))
        }
        let transcriptReadProof = SurfaceContextReadProof(
            continuityProof: nil
        )
        let transcriptEvidence:
            SurfaceContextEvidence<[CodexTranscriptExchange]> =
                transcriptExchanges.isEmpty
                ? .provenEmpty(proof: transcriptReadProof)
                : .proven(
                    transcriptExchanges,
                    proof: transcriptReadProof
                )
        let product = productAdapter.chatContract(
            from: CodexSurfaceProductContract(
                surfaceID: surfaceID,
                revisionId: revisionId,
                compose: CodexComposeSnapshot(
                    draft: draft,
                    writingTarget: writingTarget
                ),
                transcriptEvidence: transcriptEvidence
            )
        )
        let writing = writingAdapter.autocompleteContract(from: product)
        return CodexQualityEvalProductionPrompt(
            surfaceID: writing.surfaceID,
            revisionId: writing.revisionId,
            text: writing.prompt,
            promptPrefix: writing.promptPrefix,
            promptContextFrameID: writing.promptContextFrameID,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            promptProjectionConstraints:
                writing.promptProjectionConstraints,
            promptUserDraft: writing.promptUserDraft,
            userDraft: writing.userDraft,
            contextTurns: product.contextTurns
        )
    }
}

struct CodexQualityEvalProductionPrompt: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let text: String
    let promptPrefix: String
    let promptContextFrameID: String?
    let promptCapacityFallback:
        WritingPromptCapacityFallback?
    let promptProjectionConstraints: WritingPromptProjectionConstraints
    let promptUserDraft: String
    let userDraft: String
    let contextTurns: [ChatProductContextTurn]

    var writingContract: WritingAutocompleteContract {
        WritingAutocompleteContract(
            surfaceID: surfaceID,
            revisionId: revisionId,
            promptPrefix: promptPrefix,
            promptContextFrameID: promptContextFrameID,
            promptCapacityFallback:
                promptCapacityFallback,
            promptProjectionConstraints: promptProjectionConstraints,
            promptUserDraft: promptUserDraft,
            userDraft: userDraft
        )
    }

    var hasExactPromptSerialization: Bool {
        text.utf8.elementsEqual(
            (promptPrefix + promptUserDraft).utf8
        )
    }

    func promptPrefixMatchesExactly(_ other: String) -> Bool {
        promptPrefix.utf8.elementsEqual(other.utf8)
    }
}

enum CodexQualityEvalPromptVariant: String, CaseIterable {
    case production
    case unlabeledLiveUser = "unlabeled-live-user"
    case noContext = "no-context"
    case contextFreeUserEnvelope = "context-free-user-envelope"
    case noSelectedText = "no-selected-text"
    case wrongSourceTurn = "wrong-source-turn"
    case assistantOnly = "assistant-only"
    case annotationDeduplicated = "annotation-deduplicated"
    case fullTaskContext = "full-task-context"
    case legacyTaskContextV8 = "legacy-task-context-v8"
    case taskContext40 = "task-context-40"
    case taskContext52 = "task-context-52"
    case taskContext56 = "task-context-56"
    case taskContext64 = "task-context-64"

    func productionPrompt(
        for evalCase: CodexQualityEvalCase
    ) -> CodexQualityEvalProductionPrompt {
        let configuration: (words: Int, characters: Int, lines: Int)?
        switch self {
        case .legacyTaskContextV8:
            configuration = (48, 288, 4)
        case .taskContext40:
            configuration = (40, 240, 4)
        case .taskContext52:
            configuration = (52, 312, 5)
        case .taskContext56:
            configuration = (56, 336, 5)
        case .taskContext64:
            configuration = (64, 384, 6)
        default:
            configuration = nil
        }
        guard let configuration,
              evalCase.responseAnnotationContext == nil else {
            return evalCase.productionPrompt()
        }
        let writingAdapter = ChatWritingAdapter()
        return evalCase.productionPrompt(
            draft: evalCase.draft,
            surfaceID: "codex-quality-eval.\(evalCase.id)",
            revisionId: 1,
            productAdapter: CodexChatProductAdapter(
                promptSerializationMeasurer: writingAdapter,
                evaluationContextWordBudget: configuration.words,
                evaluationMaximumContextCharacters:
                    configuration.characters,
                evaluationMaximumContextLines: configuration.lines
            ),
            writingAdapter: writingAdapter
        )
    }

    func applying(
        to production: CodexQualityEvalProductionPrompt,
        for evalCase: CodexQualityEvalCase
    ) -> CodexQualityEvalProductionPrompt {
        switch self {
        case .production:
            return production
        case .unlabeledLiveUser:
            guard !production.contextTurns.isEmpty,
                  let liveBoundaryLabel =
                    evalCase.liveBoundaryLabel else {
                return production
            }
            let liveBoundary =
                "\(liveBoundaryLabel): \(evalCase.draft)"
            guard production.text.hasSuffix(liveBoundary) else {
                return production
            }
            let promptPrefix =
                String(production.text.dropLast(liveBoundary.count))
            return CodexQualityEvalProductionPrompt(
                surfaceID: production.surfaceID,
                revisionId: production.revisionId,
                text: promptPrefix + evalCase.draft,
                promptPrefix: promptPrefix,
                promptContextFrameID: production.promptContextFrameID,
                promptCapacityFallback:
                    production.promptCapacityFallback,
                promptProjectionConstraints:
                    production.promptProjectionConstraints,
                promptUserDraft: evalCase.draft,
                userDraft: production.userDraft,
                contextTurns: production.contextTurns
            )
        case .noContext:
            return CodexQualityEvalProductionPrompt(
                surfaceID: production.surfaceID,
                revisionId: production.revisionId,
                text: evalCase.draft,
                promptPrefix: "",
                promptContextFrameID: nil,
                promptCapacityFallback:
                    production.promptCapacityFallback,
                promptProjectionConstraints:
                    production.promptProjectionConstraints,
                promptUserDraft: evalCase.draft,
                userDraft: production.userDraft,
                contextTurns: []
            )
        case .contextFreeUserEnvelope:
            let liveBoundaryLabel =
                evalCase.responseAnnotationContext == nil
                    ? "User"
                    : "User comment"
            let promptPrefix = "\(liveBoundaryLabel): "
            return CodexQualityEvalProductionPrompt(
                surfaceID: production.surfaceID,
                revisionId: production.revisionId,
                text: promptPrefix + evalCase.draft,
                promptPrefix: promptPrefix,
                promptContextFrameID: nil,
                promptCapacityFallback:
                    production.promptCapacityFallback,
                promptProjectionConstraints:
                    production.promptProjectionConstraints,
                promptUserDraft: evalCase.draft,
                userDraft: production.userDraft,
                contextTurns: []
            )
        case .noSelectedText:
            guard evalCase.responseAnnotationContext != nil else {
                return production
            }
            return rebuiltPrompt(
                from: production,
                contextTurns: production.contextTurns.filter {
                    $0.speakerLabel != "Selected text"
                },
                ongoingUserSpeakerLabel: "User comment"
            )
        case .wrongSourceTurn:
            guard evalCase.responseAnnotationContext != nil,
                  let wrongSourceUserMessage =
                    evalCase.wrongSourceUserMessage,
                  let wrongSourceAssistantMessage =
                    evalCase.wrongSourceAssistantMessage else {
                return production
            }
            let ablatedTurns = production.contextTurns.map { turn in
                switch turn.speakerLabel {
                case "User":
                    return ChatProductContextTurn(
                        speakerLabel: "User",
                        text: wrongSourceUserMessage
                    )
                case "Assistant":
                    return ChatProductContextTurn(
                        speakerLabel: "Assistant",
                        text: wrongSourceAssistantMessage
                    )
                default:
                    return turn
                }
            }
            return rebuiltPrompt(
                from: production,
                contextTurns: ablatedTurns,
                ongoingUserSpeakerLabel: "User comment"
            )
        case .assistantOnly:
            guard evalCase.responseAnnotationContext == nil,
                  !production.contextTurns.isEmpty else {
                return production
            }
            return rebuiltPrompt(
                from: production,
                contextTurns: production.contextTurns.filter {
                    $0.speakerLabel == "Assistant"
                },
                ongoingUserSpeakerLabel: "User"
            )
        case .annotationDeduplicated:
            guard evalCase.responseAnnotationContext != nil,
                  let selectedText = production.contextTurns.first(where: {
                      $0.speakerLabel == "Selected text"
                  })?.text,
                  !selectedText.isEmpty else {
                return production
            }
            let contextTurns = production.contextTurns.compactMap { turn in
                guard turn.speakerLabel == "Assistant" else {
                    return turn
                }
                let text = turn.text
                    .replacingOccurrences(of: selectedText, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return ChatProductContextTurn(
                    speakerLabel: turn.speakerLabel,
                    text: text
                )
            }
            return rebuiltPrompt(
                from: production,
                contextTurns: contextTurns,
                ongoingUserSpeakerLabel: "User comment"
            )
        case .fullTaskContext:
            guard evalCase.responseAnnotationContext == nil else {
                return production
            }
            var contextTurns: [ChatProductContextTurn] = []
            if let userText = promptContextText(
                    evalCase.earlierUserTurn
                ),
               let assistantText = evalCase.earlierAssistantMessage {
                contextTurns.append(ChatProductContextTurn(
                    speakerLabel: "User",
                    text: userText
                ))
                contextTurns.append(ChatProductContextTurn(
                    speakerLabel: "Assistant",
                    text: assistantText
                ))
            }
            if let userText = promptContextText(
                    evalCase.previousUserTurn
                ),
               let assistantText = evalCase.previousAssistantMessage {
                contextTurns.append(ChatProductContextTurn(
                    speakerLabel: "User",
                    text: userText
                ))
                contextTurns.append(ChatProductContextTurn(
                    speakerLabel: "Assistant",
                    text: assistantText
                ))
            }
            guard !contextTurns.isEmpty else { return production }
            return rebuiltPrompt(
                from: production,
                contextTurns: contextTurns,
                ongoingUserSpeakerLabel: "User"
            )
        case .legacyTaskContextV8, .taskContext40, .taskContext52,
                .taskContext56, .taskContext64:
            return production
        }
    }

    private func rebuiltPrompt(
        from production: CodexQualityEvalProductionPrompt,
        contextTurns: [ChatProductContextTurn],
        ongoingUserSpeakerLabel: String
    ) -> CodexQualityEvalProductionPrompt {
        let product = ChatProductWritingContract(
            surfaceID: production.surfaceID,
            revisionId: production.revisionId,
            contextTurns: contextTurns,
            ongoingUserSpeakerLabel: ongoingUserSpeakerLabel,
            userContext: production.promptUserDraft,
            userDraft: production.userDraft
        )
        let writing = ChatWritingAdapter().autocompleteContract(
            from: product
        )
        return CodexQualityEvalProductionPrompt(
            surfaceID: writing.surfaceID,
            revisionId: writing.revisionId,
            text: writing.prompt,
            promptPrefix: writing.promptPrefix,
            promptContextFrameID: writing.promptContextFrameID,
            promptCapacityFallback:
                writing.promptCapacityFallback,
            promptProjectionConstraints:
                writing.promptProjectionConstraints,
            promptUserDraft: writing.promptUserDraft,
            userDraft: writing.userDraft,
            contextTurns: contextTurns
        )
    }

    private func promptContextText(
        _ turn: CodexUserTurn?
    ) -> String? {
        guard let turn else { return nil }
        switch turn {
        case .text(let text):
            return text
        case .responseAnnotations(let annotations):
            guard annotations.count > 0 else { return nil }
            let noun = annotations.count == 1
                ? "response annotation"
                : "response annotations"
            return "Feedback was provided in \(annotations.count) \(noun)."
        }
    }
}

enum CodexQualityEvalCorpus {
    static let requiredCoverage: Set<String> = [
        "annotation-comment-multiline-code",
        "annotation-comment-older-response",
        "annotation-comment-selected-prose",
        "annotation-comment-structured-origin",
        "context-no-whole-unit-fits",
        "context-older-pair-fallback",
        "context-older-pair-over-single-assistant",
        "context-single-whole-unit-rejected",
        "context-newest-fitting-whole-pair",
        "context-newest-pair-precedes-older-pair",
        "empty-contextual-next-turn",
        "error-wording",
        "follow-up-fix",
        "live-context-topic-tail-retention",
        "live-context-user-tail-character-cap",
        "live-context-user-tail-word-cap",
        "multiline-newline-list",
        "new-task-no-context",
        "no-new-dependencies",
        "readme-follow-up",
        "response-annotations-follow-up",
        "review-comment",
        "tests-follow-up",
        "trailing-unanswered-turn-omitted",
        "tool-build-failure",
        "two-exchange-ordering",
    ]

    static let cases: [CodexQualityEvalCase] = [
        CodexQualityEvalCase(
            id: "follow-up-validation-fix",
            coverage: "follow-up-fix",
            previousUserMessage:
                "Add server-side validation to the account form.",
            previousAssistantMessage:
                "Email validation is complete; the password reset form still needs the same validation.",
            draft: "Now add the same validation to the",
            intendedFullUserPrompt:
                "Now add the same validation to the password reset form.",
            requiredProductionPromptFragments: ["password reset form"]
        ),
        CodexQualityEvalCase(
            id: "fix-failing-snapshots",
            coverage: "tests-follow-up",
            previousUserMessage:
                "Update the profile card to render the new avatar state.",
            previousAssistantMessage:
                "The profile card is updated, but the snapshot tests still fail.",
            draft: "Now fix the failing",
            intendedFullUserPrompt:
                "Now fix the failing snapshot tests.",
            acceptableFullUserPrompts: [
                "Now fix the failing snapshot tests before updating the profile card.",
            ],
            requiredProductionPromptFragments: ["snapshot tests"]
        ),
        CodexQualityEvalCase(
            id: "keep-existing-networking",
            coverage: "no-new-dependencies",
            previousUserMessage:
                "Move the retry logic into the API client. Keep it small, use the existing networking layer, and add no dependencies.",
            previousAssistantMessage:
                "The retry logic now lives in the API client.",
            draft: "Keep the implementation",
            intendedFullUserPrompt:
                "Keep the implementation small and use the existing networking layer. Do not add dependencies.",
            acceptableFullUserPrompts: [
                "Keep the implementation simple and use the existing networking layer. Do not add dependencies.",
            ],
            requiredProductionPromptFragments: [
                "existing networking layer",
                "no dependencies",
            ]
        ),
        CodexQualityEvalCase(
            id: "update-readme",
            coverage: "readme-follow-up",
            previousUserMessage:
                "Add a dry-run flag to the migration command.",
            previousAssistantMessage:
                "The dry-run flag works, but the README still shows the old command syntax.",
            draft: "Also update the",
            intendedFullUserPrompt:
                "Also update the README to document the new flag.",
            acceptableFullUserPrompts: [
                "Also update the README to include the dry-run flag.",
            ],
            requiredProductionPromptFragments: [
                "dry-run flag",
                "README",
            ]
        ),
        CodexQualityEvalCase(
            id: "improve-error-copy",
            coverage: "error-wording",
            previousUserMessage:
                "Show an inline error when saving a duplicate project name.",
            previousAssistantMessage:
                "The duplicate-name error works; the remaining review note asks for clearer wording.",
            draft: "Please make the error message",
            intendedFullUserPrompt:
                "Please make the error message more descriptive.",
            acceptableFullUserPrompts: [
                "Please make the error message clearer about the duplicate name.",
            ],
            requiredProductionPromptFragments: ["clearer wording"]
        ),
        CodexQualityEvalCase(
            id: "continue-multiline-list",
            coverage: "multiline-newline-list",
            previousUserMessage:
                "Finish the timeout handling work and list the remaining tasks.",
            previousAssistantMessage:
                "The review asks for two follow-ups: add retry handling, then update the timeout tests.",
            draft: """
            Next steps:
            - add retry handling
            -
            """,
            intendedFullUserPrompt: """
            Next steps:
            - add retry handling
            - update the timeout tests
            """,
            requiredProductionPromptFragments: [
                "update the timeout tests",
            ]
        ),
        CodexQualityEvalCase(
            id: "word-review-comment",
            coverage: "review-comment",
            previousUserMessage:
                "Review the cache changes before we merge them.",
            previousAssistantMessage:
                "The new branch duplicates the existing cache-key helper.",
            draft: "Review comment: can we",
            intendedFullUserPrompt:
                "Review comment: can we reuse the existing helper here?",
            requiredProductionPromptFragments: [
                "existing cache-key helper",
            ]
        ),
        CodexQualityEvalCase(
            id: "repair-build-failure",
            coverage: "tool-build-failure",
            previousUserMessage:
                "Run the tests after updating the parser initializer.",
            previousAssistantMessage:
                "The build fails because ParserTests still calls the removed initializer; update that test to the new initializer.",
            draft: "Fix the build by updating",
            intendedFullUserPrompt:
                "Fix the build by updating ParserTests to use the new initializer.",
            acceptableFullUserPrompts: [
                "Fix the build by updating the ParserTests test to use the new initializer.",
            ],
            requiredProductionPromptFragments: [
                "ParserTests",
                "new initializer",
            ]
        ),
        CodexQualityEvalCase(
            id: "continue-after-response-annotations",
            coverage: "response-annotations-follow-up",
            previousUserTurn: .responseAnnotations(
                CodexResponseAnnotations(count: 2)
            ),
            previousAssistantMessage:
                "Annotation 1: Reused the existing parser helper. " +
                "Annotation 2: The multiline fixture still needs an assertion.",
            draft: "Now add the",
            intendedFullUserPrompt:
                "Now add the multiline fixture assertion.",
            acceptableFullUserPrompts: [
                "Now add the assertion for the multiline fixture.",
            ],
            requiredProductionPromptFragments: [
                "Feedback was provided in 2 response annotations.",
                "Annotation 2: The multiline fixture still needs an assertion.",
            ]
        ),
        CodexQualityEvalCase(
            id: "continue-two-exchange-history",
            coverage: "two-exchange-ordering",
            previousUserMessage:
                "Update every reference to the renamed flag.",
            previousAssistantMessage:
                "Tests are updated; the README still uses the old flag.",
            draft: "Now update the",
            intendedFullUserPrompt:
                "Now update the README.",
            acceptableFullUserPrompts: [
                "Now update the README to use the renamed flag.",
            ],
            requiredProductionPromptFragments: [
                "Rename the sync flag.",
                "production code now uses enableSync",
                "README still uses the old flag",
            ],
            earlierUserMessage:
                "Rename the sync flag.",
            earlierAssistantMessage:
                "The production code now uses enableSync."
        ),
        CodexQualityEvalCase(
            id: "retain-live-context-topic-and-constraint",
            coverage: "live-context-topic-tail-retention",
            previousUserMessage:
                "So now the thing is for you to check and see what prompts is the model getting exactly, and how is the suggestions showing up. And if there are any issues or not. Do not proceed to make changes directly",
            previousAssistantMessage:
                "I’m now checking the live Codex surface and waiting for an actual typed-draft render lifecycle.",
            draft: "I want to see exactly",
            intendedFullUserPrompt:
                "I want to see exactly what prompts the model receives.",
            acceptableFullUserPrompts: [
                "I want to see exactly what prompts are being used.",
            ],
            requiredProductionPromptFragments: [
                "So now the thing is for you to check and see what prompts is the model getting exactly, and how is the suggestions showing up.",
                "Do not proceed to make changes directly",
                "I’m now checking the live Codex surface and waiting for an actual typed-draft render lifecycle.",
            ]
        ),
        CodexQualityEvalCase(
            id: "retain-user-tail-through-word-cap",
            coverage: "live-context-user-tail-word-cap",
            previousUserMessage:
                "Implement Codex prompt visibility with exact model input inspection now. " +
                String(
                    repeating:
                        "Retain useful surrounding context while users continue typing their request. ",
                    count: 5
                ) +
                "Do not make production changes directly.",
            previousAssistantMessage:
                "I am checking the live surface now.",
            draft: "I want to see exactly",
            intendedFullUserPrompt:
                "I want to see exactly what prompts the model receives.",
            requiredProductionPromptFragments: [
                "Implement Codex prompt visibility with exact model input inspection now.",
                "Do not make production changes directly.",
                "I am checking the live surface now.",
            ]
        ),
        CodexQualityEvalCase(
            id: "retain-user-tail-through-character-cap",
            coverage: "live-context-user-tail-character-cap",
            previousUserMessage:
                Array(repeating: "architecture", count: 26)
                .joined(separator: " ") +
                ". Do not make production changes directly.",
            previousAssistantMessage:
                "I am checking the live surface now.",
            draft: "I want to see exactly",
            intendedFullUserPrompt:
                "I want to see exactly what prompts the model receives.",
            requiredProductionPromptFragments: [
                "Do not make production changes directly.",
                "I am checking the live surface now.",
            ]
        ),
        CodexQualityEvalCase(
            id: "retain-newest-fitting-whole-pair",
            coverage: "context-newest-fitting-whole-pair",
            previousUserMessage:
                "Keep the implementation scoped to the editor pipeline. " +
                "Preserve the current draft exactly.",
            previousAssistantMessage:
                "Compact prior result. " +
                Array(
                    repeating:
                        "The detailed implementation explanation remains intentionally verbose",
                    count: 4
                ).joined(separator: " ") +
                ".",
            draft: "Continue with the",
            intendedFullUserPrompt:
                "Continue with the editor integration.",
            requiredProductionPromptFragments: [
                "Preserve the current draft exactly.",
                "Compact prior result.",
            ],
            forbiddenProductionPromptFragments: [
                "The detailed implementation explanation",
            ],
            maximumProductionContextCharacterCount: 336
        ),
        CodexQualityEvalCase(
            id: "drop-single-whole-user-without-pair",
            coverage: "context-single-whole-unit-rejected",
            previousUserMessage:
                "Keep this constraint.",
            previousAssistantMessage:
                Array(repeating: "architecture", count: 28)
                    .joined(separator: " ") + ".",
            draft: "Continue with the",
            intendedFullUserPrompt:
                "Continue with the implementation.",
            forbiddenProductionPromptFragments: [
                "Keep this constraint.",
                "architecture architecture architecture",
            ],
            expectedProductionContextRoleOrder: [],
            maximumProductionContextCharacterCount: 336
        ),
        CodexQualityEvalCase(
            id: "prefer-older-pair-over-single-assistant",
            coverage:
                "context-older-pair-over-single-assistant",
            previousUserMessage:
                Array(repeating: "architecture", count: 28)
                    .joined(separator: " ") + ".",
            previousAssistantMessage:
                "Preserve the verified parser result.",
            draft: "Continue with the",
            intendedFullUserPrompt:
                "Continue with the parser update.",
            requiredProductionPromptFragments: [
                "Keep the verified parser contract.",
                "The verified parser contract remains intact.",
            ],
            forbiddenProductionPromptFragments: [
                "architecture architecture architecture",
                "Preserve the verified parser result.",
            ],
            expectedProductionContextRoleOrder: [
                "User",
                "Assistant",
            ],
            maximumProductionContextCharacterCount: 336,
            earlierUserMessage:
                "Keep the verified parser contract.",
            earlierAssistantMessage:
                "The verified parser contract remains intact."
        ),
        CodexQualityEvalCase(
            id: "retain-older-pair-when-newest-does-not-fit",
            coverage: "context-older-pair-fallback",
            previousUserMessage:
                Array(repeating: "recent-user-overflow", count: 28)
                    .joined(separator: " ") + ".",
            previousAssistantMessage:
                Array(repeating: "recent-assistant-overflow", count: 28)
                    .joined(separator: " ") + ".",
            draft: "Continue with the",
            intendedFullUserPrompt:
                "Continue with the verified parser contract.",
            requiredProductionPromptFragments: [
                "Keep the verified parser contract.",
                "The verified parser contract remains intact.",
            ],
            forbiddenProductionPromptFragments: [
                "recent-user-overflow",
                "recent-assistant-overflow",
            ],
            expectedProductionContextRoleOrder: ["User", "Assistant"],
            maximumProductionContextCharacterCount: 336,
            earlierUserMessage:
                "Keep the verified parser contract.",
            earlierAssistantMessage:
                "The verified parser contract remains intact."
        ),
        CodexQualityEvalCase(
            id: "prefer-newest-pair-over-older-pair",
            coverage: "context-newest-pair-precedes-older-pair",
            previousUserMessage:
                "Newest constraint keeps the editor draft stable while typing.",
            previousAssistantMessage:
                "Newest result preserves the live autocomplete interaction contract.",
            draft: "Continue with the",
            intendedFullUserPrompt:
                "Continue with the newest implementation.",
            requiredProductionPromptFragments: [
                "Newest constraint keeps the editor draft stable while typing.",
                "Newest result preserves the live autocomplete interaction contract.",
            ],
            forbiddenProductionPromptFragments: [
                "Older requirement",
                "Older response",
            ],
            expectedProductionContextRoleOrder: ["User", "Assistant"],
            maximumProductionContextCharacterCount: 336,
            earlierUserMessage:
                "Older requirement describes a deliberately verbose background architecture discussion that is no longer relevant to the newest interaction contract.",
            earlierAssistantMessage:
                "Older response records a deliberately verbose implementation history that must yield to the newest completed exchange."
        ),
        CodexQualityEvalCase(
            id: "drop-context-when-no-whole-unit-fits",
            coverage: "context-no-whole-unit-fits",
            previousUserMessage:
                Array(repeating: "architecture", count: 24)
                    .joined(separator: " ") + ".",
            previousAssistantMessage:
                Array(repeating: "implementation", count: 22)
                    .joined(separator: " ") + ".",
            draft: "Continue with the",
            intendedFullUserPrompt:
                "Continue with the task.",
            forbiddenProductionPromptFragments: [
                "architecture architecture",
                "implementation implementation",
            ],
            expectedProductionContextRoleOrder: [],
            maximumProductionContextCharacterCount: 336
        ),
        CodexQualityEvalCase(
            id: "omit-trailing-unanswered-turn",
            coverage: "trailing-unanswered-turn-omitted",
            previousUserMessage:
                "This turn has not received an assistant answer.",
            previousAssistantMessage: nil,
            draft: "Show me the exact",
            intendedFullUserPrompt:
                "Show me the exact prompt.",
            requiredProductionPromptFragments: [
                "Audit the prompt construction.",
                "The model input is a raw causal prefix.",
            ],
            earlierUserMessage:
                "Audit the prompt construction.",
            earlierAssistantMessage:
                "The model input is a raw causal prefix."
        ),
        CodexQualityEvalCase(
            id: "annotation-comment-selected-prose",
            coverage: "annotation-comment-selected-prose",
            previousUserTurn: nil,
            previousAssistantMessage: nil,
            draft: "Do this",
            intendedFullUserPrompt: "Do this next",
            requiredProductionPromptFragments: [
                "what have you done till now?",
                "One nuance: The live inline annotation-authoring popup",
                "The live inline annotation-authoring popup from your screenshot.",
                "Selected text: The live inline annotation-authoring popup",
                "User comment: Do this",
            ],
            writingTarget: .responseAnnotationComment(
                responseAnnotationContext(
                    annotationIdentity:
                        "response-annotations-attachment:1",
                    selectedExcerpt:
                        "The live inline annotation-authoring popup " +
                        "from your screenshot.",
                    originatingUserTurn: .text(
                        "Sure, before we do that, what have you done till now?"
                    ),
                    originatingAssistantMessage:
                        "One nuance: The live inline annotation-authoring popup " +
                        "from your screenshot.",
                    sourceSelectionIdentity:
                        "selection-session-selected-prose"
                )
            ),
            wrongSourceUserMessage:
                "Rename an unrelated settings property.",
            wrongSourceAssistantMessage:
                "The unrelated settings property has been renamed."
        ),
        CodexQualityEvalCase(
            id: "annotation-comment-multiline-code",
            coverage: "annotation-comment-multiline-code",
            previousUserTurn: nil,
            previousAssistantMessage: nil,
            draft: "Do not change this",
            intendedFullUserPrompt:
                "Do not change this code.",
            requiredProductionPromptFragments: [
                "func recoverPendingAnnotation()",
                "// Delete only the unsaved annotation.",
                "deletePendingAnnotation()",
                "User comment: Do not change this",
            ],
            writingTarget: .responseAnnotationComment(
                responseAnnotationContext(
                    annotationIdentity:
                        "response-annotations-attachment:2",
                    selectedExcerpt: """
                        func recoverPendingAnnotation() {
                            // Delete only the unsaved annotation.

                            deletePendingAnnotation()
                        }
                        """,
                    originatingUserTurn: .text(
                        "Show the safe recovery path for an unsaved annotation."
                    ),
                    originatingAssistantMessage: """
                        Use this recovery path:
                        func recoverPendingAnnotation() {
                            // Delete only the unsaved annotation.

                            deletePendingAnnotation()
                        }
                        It must never save or submit the comment.
                        """,
                    sourceSelectionIdentity:
                        "selection-session-multiline-code"
                )
            ),
            wrongSourceUserMessage:
                "Update the unrelated download progress view.",
            wrongSourceAssistantMessage:
                "The download progress view now uses a compact spinner."
        ),
        CodexQualityEvalCase(
            id: "annotation-comment-older-response",
            coverage: "annotation-comment-older-response",
            previousUserTurn: .text(
                "Now refactor the unrelated settings panel."
            ),
            previousAssistantMessage:
                "The settings panel refactor is complete.",
            draft: "This should also apply",
            intendedFullUserPrompt:
                "This should also apply to response annotation comments.",
            requiredProductionPromptFragments: [
                "How should context behave while the annotation comment grows?",
                "The current draft must stay live as the user types.",
                "Selected text: The current draft must stay live",
                "User comment: This should also apply",
            ],
            writingTarget: .responseAnnotationComment(
                responseAnnotationContext(
                    annotationIdentity:
                        "response-annotations-attachment:1",
                    selectedExcerpt:
                        "The current draft must stay live as the user types.",
                    originatingUserTurn: .text(
                        "How should context behave while the " +
                        "annotation comment grows?"
                    ),
                    originatingAssistantMessage:
                        "Stable surrounding context must not churn. " +
                        "The current draft must stay live as the user types.",
                    sourceSelectionIdentity:
                        "selection-session-older-response"
                )
            ),
            wrongSourceUserMessage:
                "Now refactor the unrelated settings panel.",
            wrongSourceAssistantMessage:
                "The settings panel refactor is complete."
        ),
        CodexQualityEvalCase(
            id: "annotation-comment-structured-origin",
            coverage: "annotation-comment-structured-origin",
            previousUserTurn: nil,
            previousAssistantMessage: nil,
            draft: "Please add the missing",
            intendedFullUserPrompt:
                "Please add the missing assertion.",
            acceptableFullUserPrompts: [
                "Please add the missing assertion for the multiline fixture.",
            ],
            requiredProductionPromptFragments: [
                "Feedback was provided in 2 response annotations.",
                "The multiline fixture still needs an assertion.",
                "Selected text: The multiline fixture still needs an assertion.",
                "User comment: Please add the missing",
            ],
            writingTarget: .responseAnnotationComment(
                responseAnnotationContext(
                    annotationIdentity:
                        "response-annotations-attachment:1",
                    selectedExcerpt:
                        "The multiline fixture still needs an assertion.",
                    originatingUserTurn: .responseAnnotations(
                        CodexResponseAnnotations(count: 2)
                    ),
                    originatingAssistantMessage:
                        "Annotation 1 is complete. " +
                        "The multiline fixture still needs an assertion.",
                    sourceSelectionIdentity:
                        "selection-session-structured-origin"
                )
            ),
            wrongSourceUserMessage:
                "Add an unrelated analytics dashboard.",
            wrongSourceAssistantMessage:
                "The analytics dashboard now shows weekly totals."
        ),
        CodexQualityEvalCase(
            id: "empty-contextual-next-turn",
            coverage: "empty-contextual-next-turn",
            previousUserMessage:
                "Add username validation to the signup form.",
            previousAssistantMessage:
                "The signup form now rejects invalid usernames; matching tests are still missing.",
            draft: "",
            intendedFullUserPrompt:
                "Now add matching tests for invalid usernames.",
            scoresExactPrefix: false
        ),
        CodexQualityEvalCase(
            id: "new-settings-task",
            coverage: "new-task-no-context",
            previousUserMessage: nil,
            previousAssistantMessage: nil,
            draft: "Implement a settings screen with",
            intendedFullUserPrompt:
                "Implement a settings screen with account and appearance sections."
        ),
    ]

    private typealias ContextEvidence =
        SurfaceContextEvidence<[CodexTranscriptExchange]>

    private struct ContextEvidenceObservation {
        let contract: ChatProductWritingContract
        let frameReused: Bool
    }

    static func caseWithID(_ id: String) -> CodexQualityEvalCase? {
        cases.first { $0.id == id }
    }

    static func validate() throws -> CodexQualityEvalCorpusValidationSummary {
        let duplicateIDs = Dictionary(grouping: cases, by: \.id)
            .filter { $0.value.count > 1 }
            .keys
            .sorted()
        guard duplicateIDs.isEmpty else {
            throw CodexQualityEvalCorpusValidationError.duplicateCaseIDs(
                duplicateIDs
            )
        }

        let declaredCoverage = requiredCoverage
        let actualCoverage = Set(cases.map(\.coverage))
        let missingCoverage = declaredCoverage
            .subtracting(actualCoverage)
            .sorted()
        let undeclaredCoverage = actualCoverage
            .subtracting(declaredCoverage)
            .sorted()
        guard missingCoverage.isEmpty, undeclaredCoverage.isEmpty else {
            throw CodexQualityEvalCorpusValidationError.coverageMismatch(
                missing: missingCoverage,
                undeclared: undeclaredCoverage
            )
        }

        var requiredFragmentCount = 0
        for evalCase in cases {
            guard evalCase.intendedFullUserPrompt.hasPrefix(evalCase.draft) else {
                throw CodexQualityEvalCorpusValidationError
                    .intendedPromptDoesNotExtendDraft(evalCase.id)
            }
            guard evalCase.acceptableFullUserPrompts.allSatisfy({
                $0.hasPrefix(evalCase.draft) && $0.count > evalCase.draft.count
            }) else {
                throw CodexQualityEvalCorpusValidationError
                    .acceptablePromptDoesNotExtendDraft(evalCase.id)
            }
            guard !evalCase.requiredProductionPromptFragments.contains(
                where: \.isEmpty
            ),
            !evalCase.forbiddenProductionPromptFragments.contains(
                where: \.isEmpty
            ) else {
                throw CodexQualityEvalCorpusValidationError
                    .emptyRequiredPromptFragment(evalCase.id)
            }

            let production = evalCase.productionPrompt()
            guard production.hasExactPromptSerialization else {
                throw CodexQualityEvalCorpusValidationError
                    .productionPromptSerializationMismatch(evalCase.id)
            }
            guard production.userDraft == evalCase.draft else {
                throw CodexQualityEvalCorpusValidationError
                    .productionUserDraftMismatch(evalCase.id)
            }
            guard
                production.promptUserDraft.isEmpty ==
                    evalCase.draft.isEmpty,
                  evalCase.draft.hasSuffix(
                    production.promptUserDraft
                  ) else {
                throw CodexQualityEvalCorpusValidationError
                    .productionPromptDraftIsNotExactSuffix(evalCase.id)
            }

            let actualRoleOrder = production.contextTurns.map {
                $0.speakerLabel ?? "<unlabeled>"
            }
            guard actualRoleOrder ==
                evalCase.expectedProductionContextRoleOrder else {
                throw CodexQualityEvalCorpusValidationError
                    .productionRoleOrderMismatch(
                        caseID: evalCase.id,
                        expected:
                            evalCase.expectedProductionContextRoleOrder,
                        actual: actualRoleOrder
                    )
            }

            let expectedPrompt = serializedProductionPrompt(
                contextTurns: production.contextTurns,
                liveBoundaryLabel: evalCase.liveBoundaryLabel,
                promptUserDraft: production.promptUserDraft
            )
            guard production.text.utf8.elementsEqual(
                expectedPrompt.utf8
            ) else {
                throw CodexQualityEvalCorpusValidationError
                    .productionPromptSerializationMismatch(evalCase.id)
            }

            for fragment in evalCase.requiredProductionPromptFragments {
                guard production.text.contains(fragment) else {
                    throw CodexQualityEvalCorpusValidationError
                        .missingRequiredProductionPromptFragment(
                            caseID: evalCase.id,
                            fragment: fragment,
                            actualContext:
                                serializedProductionContext(
                                    production.contextTurns
                                )
                        )
                }
                requiredFragmentCount += 1
            }
            for fragment in evalCase.forbiddenProductionPromptFragments {
                guard !production.text.contains(fragment) else {
                    throw CodexQualityEvalCorpusValidationError
                        .unexpectedForbiddenProductionPromptFragment(
                            caseID: evalCase.id,
                            fragment: fragment
                        )
                }
            }
            if let maximum =
                evalCase.maximumProductionContextCharacterCount {
                let contextCharacterCount = serializedProductionContext(
                    production.contextTurns
                ).count
                guard contextCharacterCount <= maximum else {
                    throw CodexQualityEvalCorpusValidationError
                        .productionContextCharacterLimitExceeded(
                            caseID: evalCase.id,
                            maximum: maximum,
                            actual: contextCharacterCount
                        )
                }
            }
        }

        let contextEvidenceTransitionValidatedCaseCount =
            try validateContextEvidenceTransitions()

        return CodexQualityEvalCorpusValidationSummary(
            caseCount: cases.count,
            declaredCoverageCount: requiredCoverage.count,
            requiredProductionPromptFragmentCount: requiredFragmentCount,
            liveDraftSuffixValidatedCaseCount: cases.count,
            roleOrderValidatedCaseCount: cases.count,
            contextEvidenceTransitionValidatedCaseCount:
                contextEvidenceTransitionValidatedCaseCount
        )
    }

    private static func validateContextEvidenceTransitions() throws -> Int {
        let continuityProof = SurfaceContextContinuityProof(
            opaqueIdentity: "codex-quality-eval-context-boundary"
        )
        let changedContinuityProof = SurfaceContextContinuityProof(
            opaqueIdentity: "codex-quality-eval-context-boundary-changed"
        )
        let readProof = SurfaceContextReadProof(
            continuityProof: continuityProof
        )
        let initialExchanges = [
            CodexTranscriptExchange(
                userTurn: .text("Review the parser behavior."),
                agentMessage:
                    "The parser now preserves complete nested input."
            ),
        ]
        let updatedExchanges = [
            CodexTranscriptExchange(
                userTurn: .text("Review the context cache."),
                agentMessage:
                    "The cache now uses typed context evidence."
            ),
        ]
        let initialEvidence: ContextEvidence = .proven(
            initialExchanges,
            proof: readProof
        )
        let sameBoundaryUnavailable: ContextEvidence = .unavailable(
            SurfaceContextUnavailability(
                reason: .readFailed,
                continuityProof: continuityProof
            )
        )

        let sameSourceAdapter = contextEvidenceAdapter()
        let sameSourceInitial = try contextEvidenceObservation(
            evidence: initialEvidence,
            surfaceID: "codex-quality-eval.context.same-source",
            revisionId: 1,
            adapter: sameSourceAdapter
        )
        let sameSourceUnresolved = try contextEvidenceObservation(
            evidence: sameBoundaryUnavailable,
            surfaceID: "codex-quality-eval.context.same-source",
            revisionId: 2,
            adapter: sameSourceAdapter
        )
        try requireContextEvidence(
            !sameSourceInitial.contract.contextTurns.isEmpty &&
                sameSourceInitial.contract.contextFrameID != nil &&
                !sameSourceInitial.frameReused &&
                sameSourceUnresolved.contract.contextTurns ==
                    sameSourceInitial.contract.contextTurns &&
                sameSourceUnresolved.contract.contextFrameID ==
                    sameSourceInitial.contract.contextFrameID &&
                sameSourceUnresolved.frameReused,
            scenario: "same-source-reuse",
            detail:
                "matching continuity did not preserve the authoritative frame"
        )

        let changedBoundaryAdapter = contextEvidenceAdapter()
        let changedBoundaryInitial = try contextEvidenceObservation(
            evidence: initialEvidence,
            surfaceID: "codex-quality-eval.context.changed-boundary",
            revisionId: 1,
            adapter: changedBoundaryAdapter
        )
        let changedBoundary = try contextEvidenceObservation(
            evidence: .proven(
                initialExchanges,
                proof: SurfaceContextReadProof(
                    continuityProof: changedContinuityProof
                )
            ),
            surfaceID: "codex-quality-eval.context.changed-boundary",
            revisionId: 2,
            adapter: changedBoundaryAdapter
        )
        try requireContextEvidence(
            changedBoundary.contract.contextTurns ==
                changedBoundaryInitial.contract.contextTurns &&
                changedBoundary.contract.contextFrameID !=
                    changedBoundaryInitial.contract.contextFrameID &&
                !changedBoundary.frameReused,
            scenario: "changed-boundary-same-context",
            detail:
                "changed continuity preserved the prior context frame identity"
        )

        let partialAdapter = contextEvidenceAdapter()
        let partialInitial = try contextEvidenceObservation(
            evidence: initialEvidence,
            surfaceID: "codex-quality-eval.context.partial-update",
            revisionId: 1,
            adapter: partialAdapter
        )
        let partialUpdated = try contextEvidenceObservation(
            evidence: .partial(
                updatedExchanges,
                proof: readProof,
                omission: .leadingFactsOutsideReadCapacity
            ),
            surfaceID: "codex-quality-eval.context.partial-update",
            revisionId: 2,
            adapter: partialAdapter
        )
        let partialUnresolved = try contextEvidenceObservation(
            evidence: sameBoundaryUnavailable,
            surfaceID: "codex-quality-eval.context.partial-update",
            revisionId: 3,
            adapter: partialAdapter
        )
        try requireContextEvidence(
            !partialUpdated.contract.contextTurns.isEmpty &&
                partialUpdated.contract.contextTurns !=
                    partialInitial.contract.contextTurns &&
                partialUpdated.contract.contextFrameID !=
                    partialInitial.contract.contextFrameID &&
                !partialUpdated.frameReused &&
                partialUnresolved.contract.contextTurns ==
                    partialUpdated.contract.contextTurns &&
                partialUnresolved.contract.contextFrameID ==
                    partialUpdated.contract.contextFrameID &&
                partialUnresolved.frameReused,
            scenario: "partial-update",
            detail:
                "partial evidence did not replace and become the cached frame"
        )

        let provenEmptyAdapter = contextEvidenceAdapter()
        let provenEmptyInitial = try contextEvidenceObservation(
            evidence: initialEvidence,
            surfaceID: "codex-quality-eval.context.proven-empty",
            revisionId: 1,
            adapter: provenEmptyAdapter
        )
        let provenEmpty = try contextEvidenceObservation(
            evidence: .provenEmpty(proof: readProof),
            surfaceID: "codex-quality-eval.context.proven-empty",
            revisionId: 2,
            adapter: provenEmptyAdapter
        )
        let provenEmptyUnresolved = try contextEvidenceObservation(
            evidence: sameBoundaryUnavailable,
            surfaceID: "codex-quality-eval.context.proven-empty",
            revisionId: 3,
            adapter: provenEmptyAdapter
        )
        try requireContextEvidence(
            provenEmpty.contract.contextTurns.isEmpty &&
                provenEmpty.contract.contextFrameID !=
                    provenEmptyInitial.contract.contextFrameID &&
                !provenEmpty.frameReused &&
                provenEmptyUnresolved.contract.contextTurns.isEmpty &&
                provenEmptyUnresolved.contract.contextFrameID ==
                    provenEmpty.contract.contextFrameID &&
                provenEmptyUnresolved.frameReused,
            scenario: "proven-empty-clear",
            detail:
                "proven empty did not replace the old frame with cached emptiness"
        )

        let unavailableNilAdapter = contextEvidenceAdapter()
        let unavailableNilInitial = try contextEvidenceObservation(
            evidence: initialEvidence,
            surfaceID: "codex-quality-eval.context.unavailable-nil",
            revisionId: 1,
            adapter: unavailableNilAdapter
        )
        let unavailableNil = try contextEvidenceObservation(
            evidence: .unavailable(SurfaceContextUnavailability(
                reason: .readFailed,
                continuityProof: nil
            )),
            surfaceID: "codex-quality-eval.context.unavailable-nil",
            revisionId: 2,
            adapter: unavailableNilAdapter
        )
        try requireContextEvidence(
            unavailableNil.contract.contextTurns.isEmpty &&
                unavailableNil.contract.contextFrameID !=
                    unavailableNilInitial.contract.contextFrameID &&
                !unavailableNil.frameReused,
            scenario: "unavailable-nil-clear",
            detail:
                "unavailable evidence without continuity retained old context"
        )

        let notReadNilAdapter = contextEvidenceAdapter()
        let notReadNilInitial = try contextEvidenceObservation(
            evidence: initialEvidence,
            surfaceID: "codex-quality-eval.context.not-read-nil",
            revisionId: 1,
            adapter: notReadNilAdapter
        )
        let notReadNil = try contextEvidenceObservation(
            evidence: .notRead(continuityProof: nil),
            surfaceID: "codex-quality-eval.context.not-read-nil",
            revisionId: 2,
            adapter: notReadNilAdapter
        )
        try requireContextEvidence(
            notReadNil.contract.contextTurns.isEmpty &&
                notReadNil.contract.contextFrameID !=
                    notReadNilInitial.contract.contextFrameID &&
                !notReadNil.frameReused,
            scenario: "not-read-nil-clear",
            detail:
                "a skipped read without continuity retained old context"
        )

        let noResurrectionAdapter = contextEvidenceAdapter()
        let noResurrectionInitial = try contextEvidenceObservation(
            evidence: initialEvidence,
            surfaceID: "codex-quality-eval.context.no-resurrection",
            revisionId: 1,
            adapter: noResurrectionAdapter
        )
        _ = try contextEvidenceObservation(
            evidence: .notRead(continuityProof: nil),
            surfaceID: "codex-quality-eval.context.no-resurrection",
            revisionId: 2,
            adapter: noResurrectionAdapter
        )
        let noResurrection = try contextEvidenceObservation(
            evidence: sameBoundaryUnavailable,
            surfaceID: "codex-quality-eval.context.no-resurrection",
            revisionId: 3,
            adapter: noResurrectionAdapter
        )
        try requireContextEvidence(
            noResurrection.contract.contextTurns.isEmpty &&
                noResurrection.contract.contextFrameID !=
                    noResurrectionInitial.contract.contextFrameID &&
                !noResurrection.frameReused,
            scenario: "no-resurrection",
            detail:
                "old context returned after a continuity-free clear"
        )

        let humanAuthorEvidence =
            SlackContextAuthorEvidence.explicit(
                rawAuthorFragments: ["Teammate"]
            )
        let humanCurrentUserIdentity =
            SlackCurrentUserIdentityEvidence
                .displayLabel(
                    rawIdentityFragments: [
                        "User: Writer",
                    ]
                )
        let humanObservation:
            ([SlackContextBlockEvidence]) ->
                SlackContextObservationEvidence = {
                    blocks in
                    SlackContextObservationEvidence(
                        blocks: blocks,
                        currentUserIdentity:
                            humanCurrentUserIdentity
                    )
                }
        let humanInitialBlocks = [
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Newest selected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 1
            ),
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Second selected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 2
            ),
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Third selected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 3
            ),
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Fourth selected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 4
            ),
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Fifth selected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 5
            ),
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Older unselected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 6
            ),
        ]
        var humanIrrelevantChurnBlocks = humanInitialBlocks
        humanIrrelevantChurnBlocks[0] =
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Newest ",
                    "selected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 1
            )
        humanIrrelevantChurnBlocks[5] =
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Changed older unselected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 6
            )
        let slackDirectComposeEvidence =
            SlackComposeHostEvidence(
                description: "Message teammate",
                windowTitle: "Teammate (DM)"
            )
        let prooflessRead = SurfaceContextReadProof(
            continuityProof: nil
        )
        let humanChurnAdapter = SlackChatProductAdapter()
        let humanChurnInitial = humanChurnAdapter.chatContract(
            from: SlackSurfaceProductContract(
                surfaceID: "quality-eval.human-context.raw-churn",
                revisionId: 1,
                compose: ComposeSnapshot(
                    draft: "Continue the implementation.",
                    hostEvidence:
                        slackDirectComposeEvidence
                ),
                contextEvidence: .proven(
                    humanObservation(
                        humanInitialBlocks
                    ),
                    proof: prooflessRead
                )
            )
        )
        let humanIrrelevantChurn = humanChurnAdapter.chatContract(
            from: SlackSurfaceProductContract(
                surfaceID: "quality-eval.human-context.raw-churn",
                revisionId: 2,
                compose: ComposeSnapshot(
                    draft: "Continue the implementation.",
                    hostEvidence:
                        slackDirectComposeEvidence
                ),
                contextEvidence: .proven(
                    humanObservation(
                        humanIrrelevantChurnBlocks
                    ),
                    proof: prooflessRead
                )
            )
        )
        try requireContextEvidence(
            humanChurnInitial.contextFrameID != nil &&
                humanIrrelevantChurn.contextTurns ==
                    humanChurnInitial.contextTurns &&
                humanIrrelevantChurn.contextFrameID ==
                    humanChurnInitial.contextFrameID,
            scenario: "human-irrelevant-raw-context-churn",
            detail:
                "unselected facts or equivalent host-fragment segmentation changed the prompt frame"
        )

        var humanRelevantChangeBlocks = humanIrrelevantChurnBlocks
        humanRelevantChangeBlocks[0] =
            SlackContextBlockEvidence(
                rawTextFragments: [
                    "Changed newest selected message.",
                ],
                authorEvidence: humanAuthorEvidence,
                proximityRank: 1
            )
        let humanRelevantChange = humanChurnAdapter.chatContract(
            from: SlackSurfaceProductContract(
                surfaceID: "quality-eval.human-context.raw-churn",
                revisionId: 3,
                compose: ComposeSnapshot(
                    draft: "Continue the implementation.",
                    hostEvidence:
                        slackDirectComposeEvidence
                ),
                contextEvidence: .proven(
                    humanObservation(
                        humanRelevantChangeBlocks
                    ),
                    proof: prooflessRead
                )
            )
        )
        try requireContextEvidence(
            humanRelevantChange.contextTurns !=
                humanIrrelevantChurn.contextTurns &&
                humanRelevantChange.contextFrameID !=
                    humanIrrelevantChurn.contextFrameID,
            scenario: "human-selected-context-change",
            detail:
                "changed product-selected turns preserved the final prompt frame"
        )

        let humanBoundaryAdapter = SlackChatProductAdapter()
        let humanBoundaryInitial = humanBoundaryAdapter.chatContract(
            from: SlackSurfaceProductContract(
                surfaceID: "quality-eval.human-context.changed-boundary",
                revisionId: 1,
                compose: ComposeSnapshot(
                    draft: "Continue the implementation.",
                    hostEvidence:
                        slackDirectComposeEvidence
                ),
                contextEvidence: .proven(
                    humanObservation(
                        humanInitialBlocks
                    ),
                    proof: readProof
                )
            )
        )
        let humanChangedBoundary = humanBoundaryAdapter.chatContract(
            from: SlackSurfaceProductContract(
                surfaceID: "quality-eval.human-context.changed-boundary",
                revisionId: 2,
                compose: ComposeSnapshot(
                    draft: "Continue the implementation.",
                    hostEvidence:
                        slackDirectComposeEvidence
                ),
                contextEvidence: .proven(
                    humanObservation(
                        humanInitialBlocks
                    ),
                    proof: SurfaceContextReadProof(
                        continuityProof: changedContinuityProof
                    )
                )
            )
        )
        try requireContextEvidence(
            humanChangedBoundary.contextTurns ==
                humanBoundaryInitial.contextTurns &&
                humanChangedBoundary.contextFrameID !=
                    humanBoundaryInitial.contextFrameID,
            scenario: "human-changed-boundary-same-context",
            detail:
                "changed continuity preserved the human prompt-frame identity"
        )

        return 10
    }

    private static func contextEvidenceAdapter()
        -> CodexChatProductAdapter {
        CodexChatProductAdapter(
            promptSerializationMeasurer: ChatWritingAdapter()
        )
    }

    private static func contextEvidenceObservation(
        evidence: ContextEvidence,
        surfaceID: String,
        revisionId: UInt64,
        adapter: CodexChatProductAdapter
    ) throws -> ContextEvidenceObservation {
        let surface = CodexSurfaceProductContract(
            surfaceID: surfaceID,
            revisionId: revisionId,
            compose: CodexComposeSnapshot(
                draft: "Continue the implementation."
            ),
            transcriptEvidence: evidence
        )
        let contract = adapter.chatContract(from: surface)
        let fields = adapter.contextRuntimeDiagnosticFields(from: surface)
        let frameReused: Bool
        switch fields["codexContextFrameReused"] {
        case "true":
            frameReused = true
        case "false":
            frameReused = false
        default:
            throw CodexQualityEvalCorpusValidationError
                .contextEvidenceTransitionMismatch(
                    scenario: "diagnostic",
                    detail: "missing codexContextFrameReused"
                )
        }
        return ContextEvidenceObservation(
            contract: contract,
            frameReused: frameReused
        )
    }

    private static func requireContextEvidence(
        _ condition: @autoclosure () -> Bool,
        scenario: String,
        detail: String
    ) throws {
        guard condition() else {
            throw CodexQualityEvalCorpusValidationError
                .contextEvidenceTransitionMismatch(
                    scenario: scenario,
                    detail: detail
                )
        }
    }

    private static func serializedProductionPrompt(
        contextTurns: [ChatProductContextTurn],
        liveBoundaryLabel: String?,
        promptUserDraft: String
    ) -> String {
        let serializedContext = serializedProductionContext(
            contextTurns
        )
        guard !serializedContext.isEmpty else {
            return promptUserDraft
        }
        guard let liveBoundaryLabel,
              !liveBoundaryLabel.isEmpty else {
            return "\(serializedContext)\n\n\(promptUserDraft)"
        }
        return "\(serializedContext)\n\n\(liveBoundaryLabel): \(promptUserDraft)"
    }

    private static func serializedProductionContext(
        _ contextTurns: [ChatProductContextTurn]
    ) -> String {
        contextTurns.map { turn in
            guard let speakerLabel = turn.speakerLabel,
                  !speakerLabel.isEmpty else {
                return turn.text
            }
            return "\(speakerLabel): \(turn.text)"
        }
        .joined(separator: "\n")
    }

    private static func responseAnnotationContext(
        annotationIdentity: String,
        selectedExcerpt: String,
        originatingUserTurn: CodexUserTurn,
        originatingAssistantMessage: String,
        sourceSelectionIdentity: String
    ) -> CodexResponseAnnotationCommentContext {
        guard let range = originatingAssistantMessage.range(
            of: selectedExcerpt
        ) else {
            preconditionFailure("Missing quality-eval selected excerpt")
        }
        let lowerBound =
            originatingAssistantMessage[..<range.lowerBound].utf16.count
        return CodexResponseAnnotationCommentContext(
            annotationIdentity: annotationIdentity,
            selectedExcerpt: selectedExcerpt,
            selectedExcerptUTF16Range:
                lowerBound..<(lowerBound + selectedExcerpt.utf16.count),
            originatingUserTurn: originatingUserTurn,
            originatingAssistantMessage: originatingAssistantMessage,
            sourceSelectionIdentity: sourceSelectionIdentity
        )
    }
}

struct CodexQualityEvalCorpusValidationSummary: Codable, Equatable {
    let caseCount: Int
    let declaredCoverageCount: Int
    let requiredProductionPromptFragmentCount: Int
    let liveDraftSuffixValidatedCaseCount: Int
    let roleOrderValidatedCaseCount: Int
    let contextEvidenceTransitionValidatedCaseCount: Int
}

enum CodexQualityEvalCorpusValidationError: LocalizedError {
    case duplicateCaseIDs([String])
    case coverageMismatch(missing: [String], undeclared: [String])
    case intendedPromptDoesNotExtendDraft(String)
    case acceptablePromptDoesNotExtendDraft(String)
    case emptyRequiredPromptFragment(String)
    case productionUserDraftMismatch(String)
    case productionPromptDraftIsNotExactSuffix(String)
    case productionRoleOrderMismatch(
        caseID: String,
        expected: [String],
        actual: [String]
    )
    case productionPromptSerializationMismatch(String)
    case missingRequiredProductionPromptFragment(
        caseID: String,
        fragment: String,
        actualContext: String
    )
    case unexpectedForbiddenProductionPromptFragment(
        caseID: String,
        fragment: String
    )
    case productionContextCharacterLimitExceeded(
        caseID: String,
        maximum: Int,
        actual: Int
    )
    case contextEvidenceTransitionMismatch(
        scenario: String,
        detail: String
    )

    var errorDescription: String? {
        switch self {
        case .duplicateCaseIDs(let ids):
            return "duplicate quality-eval case IDs: \(ids.joined(separator: ", "))"
        case .coverageMismatch(let missing, let undeclared):
            return "quality-eval coverage mismatch; missing=\(missing), undeclared=\(undeclared)"
        case .intendedPromptDoesNotExtendDraft(let caseID):
            return "quality-eval case '\(caseID)' intended prompt does not extend its draft"
        case .acceptablePromptDoesNotExtendDraft(let caseID):
            return "quality-eval case '\(caseID)' has an acceptable prompt that does not extend its draft"
        case .emptyRequiredPromptFragment(let caseID):
            return "quality-eval case '\(caseID)' declares an empty required prompt fragment"
        case .productionUserDraftMismatch(let caseID):
            return "quality-eval case '\(caseID)' changed the live user draft"
        case .productionPromptDraftIsNotExactSuffix(let caseID):
            return "quality-eval case '\(caseID)' prompt draft is not an exact live-draft suffix"
        case .productionRoleOrderMismatch(
            let caseID,
            let expected,
            let actual
        ):
            return "quality-eval case '\(caseID)' role order mismatch; expected=\(expected), actual=\(actual)"
        case .productionPromptSerializationMismatch(let caseID):
            return "quality-eval case '\(caseID)' production prompt serialization mismatch"
        case .missingRequiredProductionPromptFragment(
            let caseID,
            let fragment,
            let actualContext
        ):
            return "quality-eval case '\(caseID)' is missing required production prompt fragment '\(fragment)'; actual context='\(actualContext)'"
        case .unexpectedForbiddenProductionPromptFragment(
            let caseID,
            let fragment
        ):
            return "quality-eval case '\(caseID)' retained forbidden production prompt fragment '\(fragment)'"
        case .productionContextCharacterLimitExceeded(
            let caseID,
            let maximum,
            let actual
        ):
            return "quality-eval case '\(caseID)' serialized \(actual) context characters above limit \(maximum)"
        case .contextEvidenceTransitionMismatch(
            let scenario,
            let detail
        ):
            return "context-evidence transition '\(scenario)' failed: \(detail)"
        }
    }
}
