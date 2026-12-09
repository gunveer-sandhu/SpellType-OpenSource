import Foundation
import SpellTypeProductAdapters
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts
import SpellTypeWritingAdapters
import SpellTypeWritingAutocompleteContracts

enum AutocompletePromptExport {
    static func writeJSONLines(from inputURL: URL) throws {
        let sourceText = try String(contentsOf: inputURL, encoding: .utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        var compiledCases: [CompiledCase] = []
        var seenCaseIDs: Set<String> = []
        let sourceLines = sourceText.split(
            separator: "\n",
            omittingEmptySubsequences: false
        )

        for (offset, rawSourceLine) in sourceLines.enumerated() {
            let lineNumber = offset + 1
            let sourceLine = rawSourceLine.last == "\r"
                ? rawSourceLine.dropLast()
                : rawSourceLine[...]
            guard sourceLine.contains(where: { !$0.isWhitespace }) else {
                continue
            }

            do {
                let sourceCase = try decoder.decode(
                    SourceCase.self,
                    from: Data(sourceLine.utf8)
                )
                let compiledCase = try compile(
                    sourceCase,
                    seenCaseIDs: &seenCaseIDs
                )
                compiledCases.append(compiledCase)
            } catch {
                throw ExportError.invalidCase(
                    inputURL: inputURL,
                    lineNumber: lineNumber,
                    reason: errorReason(error)
                )
            }
        }

        guard !compiledCases.isEmpty else {
            throw ExportError.emptyInput(inputURL)
        }

        try writeJSONLines(compiledCases)
    }

    static func writeEvaluationJSONLines() throws {
        var compiledCases: [CompiledEvaluationCase] = []
        for evalCase in CodexQualityEvalCorpus.cases {
            let productionPrompt = evalCase.productionPrompt()
            guard productionPrompt.hasExactPromptSerialization else {
                throw ExportError.invalidValue(
                    "evaluation case '\(evalCase.id)' generated " +
                        "non-exact prompt serialization"
                )
            }
            guard !evalCase.expectedContinuation.isEmpty else {
                throw ExportError.invalidValue(
                    "evaluation case '\(evalCase.id)' has an empty completion"
                )
            }
            guard !productionPrompt.text.contains("<|endoftext|>"),
                  !evalCase.expectedContinuation.contains("<|endoftext|>") else {
                throw ExportError.invalidValue(
                    "evaluation case '\(evalCase.id)' contains EOS text"
                )
            }
            compiledCases.append(CompiledEvaluationCase(
                id: evalCase.id,
                sourceId: evalCase.id,
                mode: "chat",
                expectation: "suggest",
                prompt: productionPrompt.text,
                completion: evalCase.expectedContinuation,
                acceptableCompletions:
                    evalCase.acceptableContinuations,
                scoresExactPrefix: evalCase.scoresExactPrefix,
                promptUserDraft: productionPrompt.promptUserDraft,
                contextTurns: productionPrompt.contextTurns.map {
                    CompiledEvaluationContextTurn(
                        speakerLabel: $0.speakerLabel,
                        text: $0.text
                    )
                },
                contextEchoMinimumWordCount:
                    CodexQualityEvalScoring.contextEchoMinimumWordCount
            ))
        }
        try writeJSONLines(compiledCases)
    }

    private static func writeJSONLines<Value: Encodable>(
        _ values: [Value]
    ) throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        var output = Data()
        for value in values {
            output.append(try encoder.encode(value))
            output.append(0x0A)
        }
        FileHandle.standardOutput.write(output)
    }

    private static func errorReason(_ error: Error) -> String {
        if let exportError = error as? ExportError,
           let description = exportError.errorDescription {
            return description
        }
        return String(describing: error)
    }

    private static func compile(
        _ sourceCase: SourceCase,
        seenCaseIDs: inout Set<String>
    ) throws -> CompiledCase {
        guard sourceCase.schemaVersion == 1 else {
            throw ExportError.invalidValue(
                "schema_version must be 1"
            )
        }
        guard !sourceCase.id.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else {
            throw ExportError.invalidValue("id must be nonempty")
        }
        guard !sourceCase.sourceId.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty else {
            throw ExportError.invalidValue("source_id must be nonempty")
        }
        if let familyId = sourceCase.familyId {
            guard !familyId.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty else {
                throw ExportError.invalidValue(
                    "family_id must be nonempty when present"
                )
            }
        }
        guard seenCaseIDs.insert(sourceCase.id).inserted else {
            throw ExportError.invalidValue(
                "duplicate id '\(sourceCase.id)'"
            )
        }
        guard !sourceCase.completion.isEmpty else {
            throw ExportError.invalidValue("completion must be nonempty")
        }
        guard !sourceCase.completion.contains("<|endoftext|>") else {
            throw ExportError.invalidValue(
                "completion must not contain EOS text"
            )
        }
        if let acceptableCompletions = sourceCase.acceptableCompletions {
            guard acceptableCompletions.allSatisfy({
                !$0.isEmpty && !$0.contains("<|endoftext|>")
            }) else {
                throw ExportError.invalidValue(
                    "acceptable_completions must contain only nonempty, " +
                        "non-EOS text"
                )
            }
            guard acceptableCompletions.contains(where: {
                $0.utf8.elementsEqual(sourceCase.completion.utf8)
            }) else {
                throw ExportError.invalidValue(
                    "acceptable_completions must include completion exactly"
                )
            }
        }
        if (sourceCase.numericCopy == nil) != (sourceCase.numericCutName == nil) {
            throw ExportError.invalidValue(
                "numeric_copy and numeric_cut_name must be supplied together"
            )
        }
        if let numericCopy = sourceCase.numericCopy,
           let numericCutName = sourceCase.numericCutName {
            guard !numericCopy.category.isEmpty,
                  !numericCopy.value.isEmpty,
                  numericCopy.value.contains(where: { $0.isNumber }) else {
                throw ExportError.invalidValue(
                    "numeric_copy requires a category and a digit-bearing value"
                )
            }
            guard ["boundary", "numeric_partial", "true_healing"].contains(
                numericCutName
            ) else {
                throw ExportError.invalidValue(
                    "numeric_cut_name is not a supported numeric seam"
                )
            }
        }
        guard sourceCase.mode == sourceCase.writingContract.kind else {
            throw ExportError.invalidValue(
                "mode '\(sourceCase.mode.rawValue)' does not match " +
                    "writing_contract kind " +
                    "'\(sourceCase.writingContract.kind.rawValue)'"
            )
        }

        let writingContract = try sourceCase.writingContract.productionContract(
            surfaceID: "autocomplete-evaluation.\(sourceCase.id)"
        )
        guard !writingContract.prompt.isEmpty else {
            throw ExportError.invalidValue(
                "production writing contract generated an empty prompt"
            )
        }
        guard !writingContract.prompt.contains("<|endoftext|>") else {
            throw ExportError.invalidValue(
                "production writing contract generated prompt containing EOS text"
            )
        }
        guard writingContract.prompt.utf8.elementsEqual(
            (writingContract.promptPrefix + writingContract.promptUserDraft).utf8
        ) else {
            throw ExportError.invalidValue(
                "production writing contract generated non-exact prompt serialization"
            )
        }

        return CompiledCase(
            schemaVersion: 1,
            id: sourceCase.id,
            sourceId: sourceCase.sourceId,
            familyId: sourceCase.familyId,
            mode: sourceCase.mode.evaluationMode,
            expectation: "suggest",
            prompt: writingContract.prompt,
            completion: sourceCase.completion,
            acceptableCompletions: sourceCase.acceptableCompletions,
            numericCopy: sourceCase.numericCopy,
            numericCutName: sourceCase.numericCutName,
            writingKind: sourceCase.mode,
            promptPrefix: writingContract.promptPrefix,
            promptUserDraft: writingContract.promptUserDraft,
            userDraft: writingContract.userDraft
        )
    }
}

private struct SourceCase: Decodable {
    let schemaVersion: Int
    let id: String
    let sourceId: String
    let familyId: String?
    let mode: WritingKind
    let completion: String
    let acceptableCompletions: [String]?
    let numericCopy: NumericCopy?
    let numericCutName: String?
    let writingContract: SourceWritingContract

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard !container.contains(.expectation) else {
            throw DecodingError.dataCorruptedError(
                forKey: .expectation,
                in: container,
                debugDescription:
                    "expectation is not supported; every semantic source " +
                    "case must be a positive completion"
            )
        }
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        id = try container.decode(String.self, forKey: .id)
        sourceId = try container.decode(String.self, forKey: .sourceId)
        familyId = try container.decodeIfPresent(
            String.self,
            forKey: .familyId
        )
        mode = try container.decode(WritingKind.self, forKey: .mode)
        completion = try container.decode(String.self, forKey: .completion)
        acceptableCompletions = try container.decodeIfPresent(
            [String].self,
            forKey: .acceptableCompletions
        )
        numericCopy = try container.decodeIfPresent(
            NumericCopy.self,
            forKey: .numericCopy
        )
        numericCutName = try container.decodeIfPresent(
            String.self,
            forKey: .numericCutName
        )
        writingContract = try container.decode(
            SourceWritingContract.self,
            forKey: .writingContract
        )
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case sourceId
        case familyId
        case mode
        case expectation
        case completion
        case acceptableCompletions
        case numericCopy
        case numericCutName
        case writingContract
    }
}

private struct NumericCopy: Codable {
    let category: String
    let value: String
}

private enum WritingKind: String, Codable {
    case chat
    case email
    case plainText = "plain_text"

    var evaluationMode: String {
        switch self {
        case .chat:
            return "chat"
        case .email:
            return "email"
        case .plainText:
            return "plain"
        }
    }
}

private enum SourceWritingContract: Decodable {
    case chat(ChatSourceWritingContract)
    case email(EmailSourceWritingContract)
    case plainText(PlainTextSourceWritingContract)

    var kind: WritingKind {
        switch self {
        case .chat:
            return .chat
        case .email:
            return .email
        case .plainText:
            return .plainText
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(WritingKind.self, forKey: .kind)
        switch kind {
        case .chat:
            self = .chat(try ChatSourceWritingContract(from: decoder))
        case .email:
            self = .email(try EmailSourceWritingContract(from: decoder))
        case .plainText:
            self = .plainText(
                try PlainTextSourceWritingContract(from: decoder)
            )
        }
    }

    func productionContract(
        surfaceID: String
    ) throws -> WritingAutocompleteContract {
        switch self {
        case .chat(let source):
            let contract = ChatProductWritingContract(
                surfaceID: surfaceID,
                revisionId: 1,
                contextTurns: source.contextTurns.map {
                    ChatProductContextTurn(
                        speakerLabel: $0.roleLabel,
                        text: $0.text
                    )
                },
                ongoingUserSpeakerLabel: source.ongoingRoleLabel,
                userContext: source.userContext,
                userDraft: source.userDraft
            )
            return ChatWritingAdapter().autocompleteContract(from: contract)

        case .email(let source):
            let contextMessage = source.contextMessage.map {
                EmailProductContextMessage(
                    senderLabel: $0.senderLabel,
                    body: $0.body
                )
            }
            let contract = EmailProductWritingContract(
                surfaceID: surfaceID,
                revisionId: 1,
                writingContext:
                    try source.writingContext.productionContext(),
                contextMessage: contextMessage,
                userContext: source.userContext,
                userDraft: source.userDraft
            )
            return EmailWritingAdapter().autocompleteContract(from: contract)

        case .plainText(let source):
            let contract: PlainTextProductWritingContract
            switch source.product {
            case .notes:
                contract = NotesPlainTextProductAdapter().plainTextContract(
                    from: NotesSurfaceProductContract(
                        surfaceID: surfaceID,
                        revisionId: 1,
                        userDraft: source.documentDraft
                    )
                )
            case .googleDocs:
                contract = GoogleDocsPlainTextProductAdapter()
                    .plainTextContract(
                        from: GoogleDocsSurfaceProductContract(
                            surfaceID: surfaceID,
                            revisionId: 1,
                            browserKind: .chrome,
                            pageURL: "about:blank",
                            userDraft: source.documentDraft,
                            draftSource: .verifiedAXDocumentText
                        )
                    )
            }
            return PlainTextWritingAdapter().autocompleteContract(
                from: contract
            )
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
    }
}

private struct ChatSourceWritingContract: Decodable {
    let contextTurns: [ChatSourceContextTurn]
    let ongoingRoleLabel: String?
    let userContext: String
    let userDraft: String
}

private struct ChatSourceContextTurn: Decodable {
    let roleLabel: String?
    let text: String
}

private struct EmailSourceWritingContract: Decodable {
    let writingContext: EmailSourceWritingContext
    let contextMessage: EmailSourceContextMessage?
    let userContext: String
    let userDraft: String
}

private struct EmailSourceContextMessage: Decodable {
    let senderLabel: String?
    let body: String
}

private struct EmailSourceWritingContext: Decodable {
    let kind: Kind
    let subject: String?

    func productionContext() throws -> EmailProductWritingContext {
        switch kind {
        case .none:
            return .none
        case .newMessage:
            return .newMessage(subject: try requiredSubject())
        case .response:
            return .response(subject: try requiredSubject())
        case .reply:
            return .reply(subject: try requiredSubject())
        case .forward:
            return .forward(subject: try requiredSubject())
        }
    }

    private func requiredSubject() throws -> String {
        guard let subject else {
            throw ExportError.invalidValue(
                "email writing_context kind '\(kind.rawValue)' requires subject"
            )
        }
        return subject
    }

    enum Kind: String, Decodable {
        case none
        case newMessage = "new_message"
        case response
        case reply
        case forward
    }
}

private struct PlainTextSourceWritingContract: Decodable {
    let product: Product
    let documentDraft: String

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacyKeys: [CodingKeys] = [
            .context,
            .contextBoundary,
            .userContext,
            .userDraft,
        ]
        guard !legacyKeys.contains(where: container.contains) else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription:
                    "plain_text writing_contract supports only kind, " +
                    "product, and document_draft"
            )
        }
        product = try container.decode(Product.self, forKey: .product)
        documentDraft = try container.decode(
            String.self,
            forKey: .documentDraft
        )
    }

    enum Product: String, Decodable {
        case notes
        case googleDocs = "google_docs"
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case product
        case documentDraft
        case context
        case contextBoundary
        case userContext
        case userDraft
    }
}

private struct CompiledCase: Encodable {
    let schemaVersion: Int
    let id: String
    let sourceId: String
    let familyId: String?
    let mode: String
    let expectation: String
    let prompt: String
    let completion: String
    let acceptableCompletions: [String]?
    let numericCopy: NumericCopy?
    let numericCutName: String?
    let writingKind: WritingKind
    let promptPrefix: String
    let promptUserDraft: String
    let userDraft: String
}

private struct CompiledEvaluationCase: Encodable {
    let id: String
    let sourceId: String
    let mode: String
    let expectation: String
    let prompt: String
    let completion: String
    let acceptableCompletions: [String]
    let scoresExactPrefix: Bool
    let promptUserDraft: String
    let contextTurns: [CompiledEvaluationContextTurn]
    let contextEchoMinimumWordCount: Int
}

private struct CompiledEvaluationContextTurn: Encodable {
    let speakerLabel: String?
    let text: String
}

private enum ExportError: LocalizedError {
    case emptyInput(URL)
    case invalidCase(inputURL: URL, lineNumber: Int, reason: String)
    case invalidValue(String)

    var errorDescription: String? {
        switch self {
        case .emptyInput(let inputURL):
            return "prompt source is empty: \(inputURL.path)"
        case .invalidCase(let inputURL, let lineNumber, let reason):
            return "\(inputURL.path):\(lineNumber): \(reason)"
        case .invalidValue(let reason):
            return reason
        }
    }
}
