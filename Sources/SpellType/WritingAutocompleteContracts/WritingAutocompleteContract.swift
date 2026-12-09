public struct WritingPromptProjection: Equatable, Sendable {
    public let prompt: String
    public let promptUserDraft: String
    public let didAdvanceTailWindow: Bool

    public init(
        prompt: String,
        promptUserDraft: String,
        didAdvanceTailWindow: Bool
    ) {
        self.prompt = prompt
        self.promptUserDraft = promptUserDraft
        self.didAdvanceTailWindow = didAdvanceTailWindow
    }

    public static func == (
        lhs: WritingPromptProjection,
        rhs: WritingPromptProjection
    ) -> Bool {
        WritingAutocompleteUTF8.equals(lhs.prompt, rhs.prompt) &&
            WritingAutocompleteUTF8.equals(
                lhs.promptUserDraft,
                rhs.promptUserDraft
            ) &&
            lhs.didAdvanceTailWindow == rhs.didAdvanceTailWindow
    }
}

/// Writing-owned serialization for a caller-authorized prompt-capacity
/// fallback.
///
/// AutoComplete supplies the current live `promptUserDraft` and any complete
/// model continuation that must remain in the causal anchor. This value owns
/// every byte that precedes them and whether an empty user draft is authorized.
public struct WritingPromptCapacityFallback: Equatable, Sendable {
    private let serializedPromptPrefix: String
    private let requiresNonemptyPromptUserDraft: Bool

    @_spi(WritingAdapters)
    public init(
        serializedPromptPrefix: String,
        requiresNonemptyPromptUserDraft: Bool
    ) {
        self.serializedPromptPrefix = serializedPromptPrefix
        self.requiresNonemptyPromptUserDraft =
            requiresNonemptyPromptUserDraft
    }

    public func serializedPrompt(
        promptUserDraft: String,
        modelContinuation: String = ""
    ) -> String? {
        guard !requiresNonemptyPromptUserDraft ||
                !promptUserDraft.isEmpty else {
            return nil
        }
        return serializedPromptPrefix +
            promptUserDraft +
            modelContinuation
    }

    public static func == (
        lhs: WritingPromptCapacityFallback,
        rhs: WritingPromptCapacityFallback
    ) -> Bool {
        WritingAutocompleteUTF8.equals(
            lhs.serializedPromptPrefix,
            rhs.serializedPromptPrefix
        ) &&
            lhs.requiresNonemptyPromptUserDraft ==
                rhs.requiresNonemptyPromptUserDraft
    }
}

/// Writing-owned mechanical form of a product-selected prompt tail window.
///
/// When a growing prompt crosses the ceiling, projection advances by complete
/// word batches of `headroomWordCount + 1`. This restores up to the requested
/// headroom at a one-word crossing and keeps the resulting exact draft suffix
/// stable while those slots fill. Available draft capacity mechanically caps
/// headroom so a positive-capacity window retains at least one live draft word.
/// Zero headroom preserves one-word sliding. A window with no available draft
/// capacity fails closed instead of projecting a word-bearing draft to empty.
public struct WritingPromptTailWindowPolicy: Equatable, Sendable {
    public let maximumPromptWordCount: Int
    public let headroomWordCount: Int

    public init(
        maximumPromptWordCount: Int,
        headroomWordCount: Int = 0
    ) {
        let maximumPromptWordCount = max(0, maximumPromptWordCount)
        self.maximumPromptWordCount = maximumPromptWordCount
        self.headroomWordCount = min(
            max(0, headroomWordCount),
            maximumPromptWordCount
        )
    }
}

public struct WritingPromptProjectionConstraints: Equatable, Sendable {
    public let tailWindowPolicy: WritingPromptTailWindowPolicy?
    public var maximumPromptWordCount: Int? {
        tailWindowPolicy?.maximumPromptWordCount
    }
    public let invalidatesOnNewline: Bool

    public init(
        maximumPromptWordCount: Int? = nil,
        invalidatesOnNewline: Bool = false
    ) {
        self.tailWindowPolicy = maximumPromptWordCount.map {
            WritingPromptTailWindowPolicy(
                maximumPromptWordCount: $0
            )
        }
        self.invalidatesOnNewline = invalidatesOnNewline
    }

    public init(
        tailWindowPolicy: WritingPromptTailWindowPolicy?,
        invalidatesOnNewline: Bool = false
    ) {
        self.tailWindowPolicy = tailWindowPolicy
        self.invalidatesOnNewline = invalidatesOnNewline
    }

    public static let unrestricted = WritingPromptProjectionConstraints()

    public func projectedPromptRejectionReason(
        prompt: String,
        insertedText: String? = nil
    ) -> String? {
        if invalidatesOnNewline,
           insertedText?.contains(where: \.isNewline) == true {
            return "lineBoundaryRequiresProductContext"
        }
        if let maximumPromptWordCount,
           prompt.split(whereSeparator: \.isWhitespace).count >
                maximumPromptWordCount {
            return "maximumPromptWordCountExceeded"
        }
        return nil
    }

    /// Projects a live user draft against a stable product-authored prompt
    /// prefix. When the draft reaches the product ceiling, the prefix remains
    /// byte-for-byte stable and only complete leading user-draft words are
    /// removed. The retained draft is therefore an exact suffix of host truth
    /// and remains safe for surface-only typing projection.
    public func projectPrompt(
        promptPrefix: String,
        promptUserDraft: String,
        insertedText: String? = nil
    ) -> WritingPromptProjection? {
        if invalidatesOnNewline,
           insertedText?.contains(where: \.isNewline) == true {
            return nil
        }

        let proposedPrompt = promptPrefix + promptUserDraft
        guard let tailWindowPolicy else {
            return WritingPromptProjection(
                prompt: proposedPrompt,
                promptUserDraft: promptUserDraft,
                didAdvanceTailWindow: false
            )
        }

        let maximumPromptWordCount =
            tailWindowPolicy.maximumPromptWordCount
        let prefixWordCount = wordCount(in: promptPrefix)
        guard prefixWordCount <= maximumPromptWordCount else {
            return nil
        }
        let availableDraftWordCount =
            maximumPromptWordCount - prefixWordCount
        let proposedDraftWordCount = wordCount(in: promptUserDraft)
        guard availableDraftWordCount > 0 ||
                proposedDraftWordCount == 0 else {
            return nil
        }
        guard proposedDraftWordCount > availableDraftWordCount else {
            return WritingPromptProjection(
                prompt: proposedPrompt,
                promptUserDraft: promptUserDraft,
                didAdvanceTailWindow: false
            )
        }

        let effectiveHeadroomWordCount = min(
            tailWindowPolicy.headroomWordCount,
            max(0, availableDraftWordCount - 1)
        )
        let advancementWordCount =
            effectiveHeadroomWordCount + 1
        let overflowWordCount =
            proposedDraftWordCount - availableDraftWordCount
        let advancementBatchCount =
            ((overflowWordCount - 1) / advancementWordCount) + 1
        let droppedWordCount = min(
            proposedDraftWordCount,
            advancementBatchCount * advancementWordCount
        )
        let fittedPromptUserDraft = exactSuffix(
            of: promptUserDraft,
            droppingFirstWordCount: droppedWordCount
        )
        let fittedPrompt = promptPrefix + fittedPromptUserDraft
        guard wordCount(in: fittedPrompt) <= maximumPromptWordCount else {
            return nil
        }
        return WritingPromptProjection(
            prompt: fittedPrompt,
            promptUserDraft: fittedPromptUserDraft,
            didAdvanceTailWindow: !WritingAutocompleteUTF8.equals(
                fittedPromptUserDraft,
                promptUserDraft
            )
        )
    }

    private func wordCount(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    private func exactSuffix(
        of text: String,
        droppingFirstWordCount wordsToDrop: Int
    ) -> String {
        guard wordsToDrop > 0 else { return text }

        var index = text.startIndex
        var droppedWordCount = 0
        while index < text.endIndex,
              droppedWordCount < wordsToDrop {
            while index < text.endIndex,
                  text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { return "" }
            while index < text.endIndex,
                  !text[index].isWhitespace {
                index = text.index(after: index)
            }
            droppedWordCount += 1
        }
        while index < text.endIndex,
              text[index].isWhitespace {
            index = text.index(after: index)
        }
        return String(text[index...])
    }
}

public struct WritingAutocompleteContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    /// Content-free revision of the surrounding context serialized into this
    /// contract. A fresh surface observation with a different nonnil revision
    /// invalidates projection without comparing or retaining writing content.
    public let surroundingContextObservationRevision: UInt64?
    public let prompt: String
    /// The complete Writing-owned serialization before the exact live
    /// `promptUserDraft`. This boundary is carried explicitly because it may
    /// fall between Unicode scalars that Swift treats as one extended
    /// grapheme cluster after concatenation.
    public let promptPrefix: String
    public let promptContextFrameID: String?
    public let promptCapacityFallback:
        WritingPromptCapacityFallback?
    public let promptProjectionConstraints: WritingPromptProjectionConstraints
    public let promptUserDraft: String
    public let userDraft: String

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        promptPrefix: String,
        promptContextFrameID: String? = nil,
        promptCapacityFallback:
            WritingPromptCapacityFallback? = nil,
        promptProjectionConstraints: WritingPromptProjectionConstraints = .unrestricted,
        promptUserDraft: String,
        userDraft: String
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.surroundingContextObservationRevision =
            surroundingContextObservationRevision
        self.promptPrefix = promptPrefix
        self.prompt = promptPrefix + promptUserDraft
        self.promptContextFrameID = promptContextFrameID
        self.promptCapacityFallback =
            promptCapacityFallback
        self.promptProjectionConstraints = promptProjectionConstraints
        self.promptUserDraft = promptUserDraft
        self.userDraft = userDraft
    }

    public func promptPrefixMatchesExactly(_ other: String) -> Bool {
        WritingAutocompleteUTF8.equals(promptPrefix, other)
    }

    public func prompt(replacingPromptUserDraft nextPromptUserDraft: String) -> String {
        promptPrefix + nextPromptUserDraft
    }

    public static func == (
        lhs: WritingAutocompleteContract,
        rhs: WritingAutocompleteContract
    ) -> Bool {
        lhs.surfaceID == rhs.surfaceID &&
            lhs.revisionId == rhs.revisionId &&
            lhs.surroundingContextObservationRevision ==
                rhs.surroundingContextObservationRevision &&
            WritingAutocompleteUTF8.equals(lhs.prompt, rhs.prompt) &&
            WritingAutocompleteUTF8.equals(
                lhs.promptPrefix,
                rhs.promptPrefix
            ) &&
            lhs.promptContextFrameID == rhs.promptContextFrameID &&
            lhs.promptCapacityFallback == rhs.promptCapacityFallback &&
            lhs.promptProjectionConstraints ==
                rhs.promptProjectionConstraints &&
            WritingAutocompleteUTF8.equals(
                lhs.promptUserDraft,
                rhs.promptUserDraft
            ) &&
            WritingAutocompleteUTF8.equals(
                lhs.userDraft,
                rhs.userDraft
            )
    }
}

private enum WritingAutocompleteUTF8 {
    static func equals(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }
}
