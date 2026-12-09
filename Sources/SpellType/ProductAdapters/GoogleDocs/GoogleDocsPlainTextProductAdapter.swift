import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

private struct GoogleDocsDocumentContextFrame {
    let surfaceID: String
    var fullDraft: String
    let context: String
    var userContext: String
    let id: String
}

/// Keeps completed document text stable while the current paragraph remains
/// the live autoregressive suffix. The stable prefix includes the host's real
/// paragraph boundary, so prompt framing never invents or normalizes text. A
/// frame starts at 80 words and can grow to 100 before it is rebuilt, so Docs
/// never exceeds the former prompt budget and ordinary typing no longer shifts
/// the entire prompt on every word.
private struct GoogleDocsDocumentContextPolicy {
    static let targetPromptWords = 80
    static let maximumPromptWords = 100

    func rebuiltFrame(
        surfaceID: String,
        draft: String
    ) -> GoogleDocsDocumentContextFrame {
        let frameParts =
            partitionAtRealParagraphBoundary(draft)
        let currentParagraphWordCount =
            wordCount(frameParts.currentParagraph)

        let context: String
        let userContext: String
        if currentParagraphWordCount > Self.targetPromptWords {
            context = ""
            userContext =
                PlainTextContextPolicy.trailingWordContext(
                    from: frameParts.currentParagraph,
                    maxWords: Self.targetPromptWords
                )
        } else {
            let remainingContextWords =
                Self.targetPromptWords - currentParagraphWordCount
            context = remainingContextWords > 0
                ? PlainTextContextPolicy.trailingWordContext(
                    from: frameParts.completedContext,
                    maxWords: remainingContextWords
                )
                : ""
            userContext = frameParts.currentParagraph
        }

        return GoogleDocsDocumentContextFrame(
            surfaceID: surfaceID,
            fullDraft: draft,
            context: context,
            userContext: userContext,
            id: stableFrameID(
                surfaceID: surfaceID,
                context: context
            )
        )
    }

    func canReuse(
        _ frame: GoogleDocsDocumentContextFrame,
        for surfaceID: String,
        draft: String
    ) -> String? {
        guard frame.surfaceID == surfaceID else {
            return nil
        }

        let nextUserContext: String
        if let appendedText = ProductTextBytes.droppingPrefix(
            frame.fullDraft,
            from: draft
        ) {
            guard !appendedText.contains(where: \.isNewline) else {
                return nil
            }
            nextUserContext = frame.userContext + appendedText
        } else if let removedText = ProductTextBytes.droppingPrefix(
            draft,
            from: frame.fullDraft
        ) {
            guard !removedText.contains(where: \.isNewline),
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

        guard wordCount(frame.context) + wordCount(nextUserContext) <=
                Self.maximumPromptWords else {
            return nil
        }
        return nextUserContext
    }

    private func partitionAtRealParagraphBoundary(
        _ draft: String
    ) -> (completedContext: String, currentParagraph: String) {
        guard let lastNewline = draft.lastIndex(where: \.isNewline) else {
            return ("", draft)
        }
        let currentStart = draft.index(after: lastNewline)
        return (
            String(draft[..<currentStart]),
            String(draft[currentStart...])
        )
    }

    private func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    private func stableFrameID(
        surfaceID: String,
        context: String
    ) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "\(surfaceID)\u{1f}\(context)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "google-docs:\(String(hash, radix: 16))"
    }
}

private final class GoogleDocsDocumentContextFrameCache {
    private let policy = GoogleDocsDocumentContextPolicy()
    private var cachedFrame: GoogleDocsDocumentContextFrame?

    func contract(
        from surface: GoogleDocsSurfaceProductContract
    ) -> PlainTextProductWritingContract {
        var frame: GoogleDocsDocumentContextFrame
        if var cachedFrame,
           let nextUserContext = policy.canReuse(
               cachedFrame,
               for: surface.surfaceID,
               draft: surface.userDraft
           ) {
            cachedFrame.fullDraft = surface.userDraft
            cachedFrame.userContext = nextUserContext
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
                GoogleDocsDocumentContextPolicy.maximumPromptWords,
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            invalidatesPromptProjectionOnNewline: true,
            userContext: frame.userContext,
            userDraft: surface.userDraft
        )
    }
}

public struct GoogleDocsPlainTextProductAdapter {
    private let contextFrameCache: GoogleDocsDocumentContextFrameCache

    public init() {
        self.contextFrameCache = GoogleDocsDocumentContextFrameCache()
    }

    public func plainTextContract(
        from surface: GoogleDocsSurfaceProductContract
    ) -> PlainTextProductWritingContract {
        contextFrameCache.contract(from: surface)
    }

    public var contextDiagnostics: PlainTextContextPolicyDiagnostics {
        PlainTextContextPolicyDiagnostics(
            contextPolicy: "stableDocumentFrame",
            maxTailWords: GoogleDocsDocumentContextPolicy.maximumPromptWords
        )
    }
}
