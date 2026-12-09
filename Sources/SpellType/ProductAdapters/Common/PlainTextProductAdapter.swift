import SpellTypeProductWritingContracts

public struct PlainTextContextPolicyDiagnostics: Equatable, Sendable {
    public let contextPolicy: String
    public let maxTailWords: Int
}

protocol PlainTextSurfaceProduct {
    var plainTextSurfaceID: String { get }
    var plainTextRevisionId: UInt64 { get }
    var plainTextDraft: String { get }
}

struct PlainTextContextPolicy {
    static let defaultMaxTailWords = 100

    let maxTailWords: Int
    let diagnostics: PlainTextContextPolicyDiagnostics
    private let normalizeTail: (String) -> String

    init(
        maxTailWords: Int = Self.defaultMaxTailWords,
        contextPolicy: String,
        normalizeTail: @escaping (String) -> String = { $0 }
    ) {
        self.maxTailWords = maxTailWords
        self.diagnostics = PlainTextContextPolicyDiagnostics(
            contextPolicy: contextPolicy,
            maxTailWords: maxTailWords
        )
        self.normalizeTail = normalizeTail
    }

    func userContext(from draft: String) -> String {
        normalizeTail(Self.trailingWordContext(from: draft, maxWords: maxTailWords))
    }

    static func trailingWordContext(
        from text: String,
        maxWords: Int
    ) -> String {
        guard maxWords > 0 else { return text }

        var wordStarts: [String.Index] = []
        var index = text.startIndex

        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }

            wordStarts.append(index)

            while index < text.endIndex, !text[index].isWhitespace {
                index = text.index(after: index)
            }
        }

        guard wordStarts.count > maxWords else { return text }
        return String(text[wordStarts[wordStarts.count - maxWords]...])
    }

    static func flattenWhitespace(_ text: String) -> String {
        var result = ""
        var isInWhitespace = false

        for character in text {
            if character.isWhitespace {
                isInWhitespace = true
                continue
            }
            if isInWhitespace, !result.isEmpty {
                result.append(" ")
            }
            result.append(character)
            isInWhitespace = false
        }

        if isInWhitespace, !result.isEmpty {
            result.append(" ")
        }
        return result
    }
}

struct PlainTextProductAdapter<Surface: PlainTextSurfaceProduct> {
    let policy: PlainTextContextPolicy
    var contextDiagnostics: PlainTextContextPolicyDiagnostics {
        policy.diagnostics
    }

    init(policy: PlainTextContextPolicy) {
        self.policy = policy
    }

    func plainTextContract(from surface: Surface) -> PlainTextProductWritingContract {
        PlainTextProductWritingContract(
            surfaceID: surface.plainTextSurfaceID,
            revisionId: surface.plainTextRevisionId,
            contextBoundary: "",
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            userContext: policy.userContext(from: surface.plainTextDraft),
            userDraft: surface.plainTextDraft
        )
    }
}
