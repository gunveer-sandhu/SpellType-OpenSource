import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct GmailEmailProductAdapter {
    private let contextBuilder: GmailEmailContextBuilder

    public init(
        promptSerializationMeasurer:
            any EmailPromptSerializationMeasuring
    ) {
        contextBuilder = GmailEmailContextBuilder(
            promptSerializationMeasurer:
                promptSerializationMeasurer
        )
    }

    public func emailContract(
        from surface: GmailSurfaceProductContract
    ) -> EmailProductWritingContract {
        contextBuilder.contract(from: surface)
    }
}

private final class GmailEmailContextBuilder {
    private let evidenceResolver =
        ProductContextEvidenceResolver<[ContextTextBlock]>(
            scope: "gmail-email"
        )
    private let promptSerializationMeasurer:
        any EmailPromptSerializationMeasuring

    init(
        promptSerializationMeasurer:
            any EmailPromptSerializationMeasuring
    ) {
        self.promptSerializationMeasurer =
            promptSerializationMeasurer
    }

    func contract(
        from surface: GmailSurfaceProductContract
    ) -> EmailProductWritingContract {
        let resolution = evidenceResolver.resolve(
            surfaceID: surface.surfaceID,
            evidence: surface.priorMessageContextEvidence
        )
        let selectedMessage =
            GmailEmailContextPolicy.selectedMessage(
                from: resolution.value ?? []
            )
        let subject = GmailEmailContextPolicy.subject(from: surface)
        var writingContext =
            GmailEmailContextPolicy.writingContext(
                subject: subject,
                composerPresentation:
                    surface.composerPresentation,
                composerOwnershipProof:
                    surface.composerOwnershipProof,
                responseModeProof:
                    surface.responseModeProof
            )
        var contextMessage: EmailProductContextMessage?
        switch writingContext {
        case .response, .reply, .forward:
            contextMessage = selectedMessage
        case .none, .newMessage:
            contextMessage = nil
        }
        let fittedPrefix =
            GmailEmailContextPolicy.fittedPromptPrefix(
                writingContext: writingContext,
                contextMessage: contextMessage,
                measurer: promptSerializationMeasurer
            )
        writingContext = fittedPrefix.writingContext
        contextMessage = fittedPrefix.contextMessage

        let contextFrameID =
            GmailEmailContextPolicy.contextFrameID(
                frameScopeID: resolution.frameScopeID,
                writingContext: writingContext,
                contextMessage: contextMessage
            )
        let prefixWordCount =
            promptSerializationMeasurer
                .serializationMeasurement(
                    writingContext: writingContext,
                    contextMessage: contextMessage,
                    userContext: ""
                )
                .serializedPromptWordCount
        let userContext =
            GmailEmailContextPolicy.userContext(
                from: surface.userDraft,
                serializedPrefixWordCount: prefixWordCount
            )

        return EmailProductWritingContract(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                surface.surroundingContextObservationRevision,
            writingContext: writingContext,
            contextMessage: contextMessage,
            contextFrameID: contextFrameID,
            maximumPromptWordCount:
                GmailEmailContextPolicy.maximumPromptWords,
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            userContext: userContext,
            userDraft: surface.userDraft
        )
    }
}

enum GmailEmailContextPolicy {
    static let maximumPromptWords = 190
    static let maxContextWords = 100
    private static let maxSubjectWords = 24
    private static let maxSenderLabelWords = 12
    private static let contextWindowStrategy =
        EmailContextWindow.Strategy(
            maximumWordCount: maxContextWords,
            leadingWordCount: 60,
            trailingWordCount: 39,
            omissionMarker: "…"
        )

    static func selectedMessage(
        from evidence: [ContextTextBlock]
    ) -> EmailProductContextMessage? {
        guard let nearest = evidence.enumerated().min(by: {
            let leftRank = max(1, $0.element.proximityRank)
            let rightRank = max(1, $1.element.proximityRank)
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            return $0.offset < $1.offset
        })?.element else {
            return nil
        }

        let body = EmailContextWindow.cappedBody(
            nearest.text,
            strategy: contextWindowStrategy
        )
        guard !body.isEmpty else { return nil }
        let senderLabel = nearest.speakerLabel.map {
            EmailContextWindow.prefixWhitespaceWords(
                in: EmailTextCleanup.normalizedWhitespace($0),
                limit: maxSenderLabelWords
            )
        }
        return EmailProductContextMessage(
            senderLabel: senderLabel?.isEmpty == false
                ? senderLabel
                : nil,
            body: body
        )
    }

    static func subject(
        from surface: GmailSurfaceProductContract
    ) -> String {
        let normalized =
            EmailTextCleanup.normalizedWhitespace(
                surface.subject
            )
        return EmailContextWindow.prefixWhitespaceWords(
            in: normalized,
            limit: maxSubjectWords
        )
    }

    static func writingContext(
        subject: String,
        composerPresentation: GmailComposerPresentation,
        composerOwnershipProof:
            GmailComposerOwnershipProof,
        responseModeProof: GmailResponseModeProof
    ) -> EmailProductWritingContext {
        switch composerPresentation {
        case .inlineResponse:
            switch responseModeProof {
            case .forward:
                return .forward(subject: subject)
            case .unknown:
                return .response(subject: subject)
            }

        case .standalone:
            switch composerOwnershipProof {
            case .response:
                switch responseModeProof {
                case .forward:
                    return .forward(subject: subject)
                case .unknown:
                    return .response(subject: subject)
                }

            case .standaloneNewMessage:
                guard !subject.isEmpty else {
                    return .none
                }
                return .newMessage(subject: subject)

            case .unknown:
                return .none
            }

        case .unknown:
            return .none
        }
    }

    static func contextFrameID(
        frameScopeID: String,
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?
    ) -> String {
        let mode: String
        switch writingContext {
        case .none:
            mode = "none"
        case .newMessage:
            mode = "new"
        case .response:
            mode = "response"
        case .reply:
            mode = "reply"
        case .forward:
            mode = "forward"
        }
        let values = [
            frameScopeID,
            mode,
            writingContext.subject,
            contextMessage?.senderLabel ?? "",
            contextMessage?.body ?? "",
        ]

        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in values.joined(separator: "\u{1f}").utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "gmail-email:\(String(hash, radix: 16))"
    }

    static func userContext(
        from userDraft: String,
        serializedPrefixWordCount: Int
    ) -> String {
        let availableDraftWords = max(
            0,
            maximumPromptWords -
                max(0, serializedPrefixWordCount)
        )
        let totalDraftWords =
            EmailContextWindow.wordCount(
                in: userDraft
            )
        guard totalDraftWords > availableDraftWords else {
            return userDraft
        }
        return EmailContextWindow.exactSuffix(
            of: userDraft,
            droppingFirstWordCount:
                totalDraftWords - availableDraftWords
        )
    }

    static func fittedPromptPrefix(
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?,
        measurer: any EmailPromptSerializationMeasuring
    ) -> (
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?
    ) {
        var fittedWritingContext = writingContext
        var fittedContextMessage = contextMessage
        if serializedWordCount(
            writingContext: fittedWritingContext,
            contextMessage: fittedContextMessage,
            measurer: measurer
        ) <= maximumPromptWords {
            return (
                fittedWritingContext,
                fittedContextMessage
            )
        }

        fittedContextMessage = nil
        if serializedWordCount(
            writingContext: fittedWritingContext,
            contextMessage: nil,
            measurer: measurer
        ) <= maximumPromptWords {
            return (fittedWritingContext, nil)
        }

        fittedWritingContext = withoutSubject(
            fittedWritingContext
        )
        if serializedWordCount(
            writingContext: fittedWritingContext,
            contextMessage: nil,
            measurer: measurer
        ) <= maximumPromptWords {
            return (fittedWritingContext, nil)
        }

        // The empty common-writing context serializes to an empty prefix.
        // Keeping this final fallback at the product boundary makes the prompt
        // ceiling an enforced invariant even if shared formatting grows.
        return (.none, nil)
    }

    private static func serializedWordCount(
        writingContext: EmailProductWritingContext,
        contextMessage: EmailProductContextMessage?,
        measurer: any EmailPromptSerializationMeasuring
    ) -> Int {
        measurer.serializationMeasurement(
            writingContext: writingContext,
            contextMessage: contextMessage,
            userContext: ""
        )
        .serializedPromptWordCount
    }

    private static func withoutSubject(
        _ writingContext: EmailProductWritingContext
    ) -> EmailProductWritingContext {
        switch writingContext {
        case .none:
            return .none
        case .newMessage:
            return .newMessage(subject: "")
        case .response:
            return .response(subject: "")
        case .reply:
            return .reply(subject: "")
        case .forward:
            return .forward(subject: "")
        }
    }

}
