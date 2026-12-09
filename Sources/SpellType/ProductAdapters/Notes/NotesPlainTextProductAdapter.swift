import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

private struct NotesDocumentContextFrame {
    let surfaceID: String
    var fullDraft: String
    let context: String
    var userContext: String
    let id: String
}

/// Owns Notes document framing. The stable context is an exact suffix ending
/// at the real paragraph boundary; the current paragraph remains the live
/// autoregressive suffix. No whitespace is invented or normalized.
private struct NotesDocumentContextPolicy {
    static let targetPromptWords = 80
    static let maximumPromptWords = 100

    func rebuiltFrame(
        surfaceID: String,
        draft: String
    ) -> NotesDocumentContextFrame {
        let split =
            splitCompletedContextAndCurrentParagraph(
                draft
            )
        let currentParagraphWordCount =
            wordCount(split.currentParagraph)

        let context: String
        let userContext: String
        if currentParagraphWordCount >
            Self.targetPromptWords {
            context = ""
            userContext =
                PlainTextContextPolicy
                    .trailingWordContext(
                        from:
                            split.currentParagraph,
                        maxWords:
                            Self.targetPromptWords
                    )
        } else {
            let remainingContextWords =
                Self.targetPromptWords -
                currentParagraphWordCount
            context =
                remainingContextWords > 0
                ? PlainTextContextPolicy
                    .trailingWordContext(
                        from:
                            split.completedContext,
                        maxWords:
                            remainingContextWords
                    )
                : ""
            userContext = split.currentParagraph
        }

        return NotesDocumentContextFrame(
            surfaceID: surfaceID,
            fullDraft: draft,
            context: context,
            userContext: userContext,
            id: stableFrameID(
                surfaceID: surfaceID,
                initialPrompt:
                    context + userContext
            )
        )
    }

    func reusedUserContext(
        from frame: NotesDocumentContextFrame,
        for surfaceID: String,
        draft: String
    ) -> String? {
        guard frame.surfaceID == surfaceID else {
            return nil
        }

        let nextUserContext: String
        if let appendedText =
            ProductTextBytes.droppingPrefix(
                frame.fullDraft,
                from: draft
            ) {
            guard !appendedText.contains(
                      where: \.isNewline
                  ) else {
                return nil
            }
            nextUserContext =
                frame.userContext + appendedText
        } else if let removedText =
            ProductTextBytes.droppingPrefix(
                draft,
                from: frame.fullDraft
            ) {
            guard !removedText.contains(
                      where: \.isNewline
                  ),
                  let shortenedUserContext =
                    ProductTextBytes.droppingSuffix(
                        removedText,
                        from: frame.userContext
                    ) else {
                return nil
            }
            nextUserContext = shortenedUserContext
        } else {
            return nil
        }

        guard wordCount(frame.context) +
                wordCount(nextUserContext) <=
                Self.maximumPromptWords else {
            return nil
        }
        return nextUserContext
    }

    private func splitCompletedContextAndCurrentParagraph(
        _ draft: String
    ) -> (
        completedContext: String,
        currentParagraph: String
    ) {
        guard let lastNewline = draft.lastIndex(
            where: \.isNewline
        ) else {
            return ("", draft)
        }
        let currentStart = draft.index(
            after: lastNewline
        )
        return (
            String(draft[..<currentStart]),
            String(draft[currentStart...])
        )
    }

    private func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace)
            .count
    }

    private func stableFrameID(
        surfaceID: String,
        initialPrompt: String
    ) -> String {
        var hash: UInt64 =
            14_695_981_039_346_656_037
        for byte in
            "\(surfaceID)\u{1f}\(initialPrompt)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "notes:\(String(hash, radix: 16))"
    }
}

private final class NotesDocumentContextFrameCache {
    private let policy =
        NotesDocumentContextPolicy()
    private var cachedFrame:
        NotesDocumentContextFrame?

    func contract(
        from surface: NotesSurfaceProductContract
    ) -> PlainTextProductWritingContract {
        var frame: NotesDocumentContextFrame
        if var cachedFrame,
           let nextUserContext =
                policy.reusedUserContext(
                    from: cachedFrame,
                    for: surface.surfaceID,
                    draft: surface.userDraft
                ) {
            cachedFrame.fullDraft =
                surface.userDraft
            cachedFrame.userContext =
                nextUserContext
            self.cachedFrame = cachedFrame
            frame = cachedFrame
        } else {
            frame = policy.rebuiltFrame(
                surfaceID: surface.surfaceID,
                draft: surface.userDraft
            )
            cachedFrame = frame
        }

        return PlainTextProductWritingContract(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            context: frame.context,
            contextBoundary: "",
            contextFrameID: frame.id,
            maximumPromptWordCount:
                NotesDocumentContextPolicy
                    .maximumPromptWords,
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            invalidatesPromptProjectionOnNewline:
                true,
            userContext: frame.userContext,
            userDraft: surface.userDraft
        )
    }
}

public struct NotesPlainTextProductAdapter {
    private let contextFrameCache:
        NotesDocumentContextFrameCache

    public init() {
        contextFrameCache =
            NotesDocumentContextFrameCache()
    }

    public func plainTextContract(
        from surface: NotesSurfaceProductContract
    ) -> PlainTextProductWritingContract {
        contextFrameCache.contract(from: surface)
    }

    public var contextDiagnostics:
        PlainTextContextPolicyDiagnostics {
        PlainTextContextPolicyDiagnostics(
            contextPolicy:
                "stableDocumentFrame",
            maxTailWords:
                NotesDocumentContextPolicy
                    .maximumPromptWords
        )
    }
}
