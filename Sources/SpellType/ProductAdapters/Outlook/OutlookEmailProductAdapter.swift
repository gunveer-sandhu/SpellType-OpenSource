import Foundation
import SpellTypeProductWritingContracts
import SpellTypeSurfaceProductContracts

public struct OutlookEmailProductAdapter {
    private let contextBuilder:
        OutlookEmailContextBuilder

    public init(
        promptSerializationMeasurer:
            any EmailPromptSerializationMeasuring
    ) {
        contextBuilder = OutlookEmailContextBuilder(
            promptSerializationMeasurer:
                promptSerializationMeasurer
        )
    }

    public func emailContract(
        from surface: OutlookSurfaceProductContract
    ) -> EmailProductWritingContract {
        contextBuilder.contract(from: surface)
    }
}

private final class OutlookEmailContextBuilder {
    private let evidenceResolver =
        ProductContextEvidenceResolver<
            [ContextTextBlock]
        >(scope: "outlook-email")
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
        from surface: OutlookSurfaceProductContract
    ) -> EmailProductWritingContract {
        let resolution = evidenceResolver.resolve(
            surfaceID: surface.surfaceID,
            evidence:
                surface.priorMessageContextEvidence
        )
        let subject =
            OutlookEmailContextPolicy.subject(
                from:
                    surface
                        .subjectFieldEvidence.text
            )
        let writingContext =
            OutlookEmailContextPolicy.writingContext(
                subject: subject,
                composerOwnershipProof:
                    surface.composerOwnershipProof
            )
        let contextMessage:
            EmailProductContextMessage?
        switch writingContext {
        case .response, .reply, .forward:
            contextMessage =
                OutlookEmailContextPolicy
                    .selectedMessage(
                        from:
                            resolution.value ?? []
                    )
        case .none, .newMessage:
            contextMessage = nil
        }
        let contextFrameID =
            OutlookEmailContextPolicy
                .contextFrameID(
                    frameScopeID:
                        resolution.frameScopeID,
                    writingContext:
                        writingContext,
                    contextMessage:
                        contextMessage
                )
        let serializedPrefixWordCount =
            promptSerializationMeasurer
                .serializationMeasurement(
                    writingContext:
                        writingContext,
                    contextMessage:
                        contextMessage,
                    userContext: ""
                )
                .serializedPromptWordCount
        let userContext =
            OutlookEmailContextPolicy
                .userContext(
                    from: surface.userDraft,
                    serializedPrefixWordCount:
                        serializedPrefixWordCount
                )

        return EmailProductWritingContract(
            surfaceID: surface.surfaceID,
            revisionId: surface.revisionId,
            writingContext: writingContext,
            contextMessage: contextMessage,
            contextFrameID: contextFrameID,
            maximumPromptWordCount:
                OutlookEmailContextPolicy
                    .maximumPromptWords,
            capacityFallbackPolicy:
                .nonemptyUserContextOnly,
            userContext: userContext,
            userDraft: surface.userDraft
        )
    }
}

enum OutlookEmailContextPolicy {
    static let maximumPromptWords = 190
    private static let maxSubjectWords = 24
    private static let contextWindowStrategy =
        EmailContextWindow.Strategy(
            maximumWordCount: 100,
            leadingWordCount: 60,
            trailingWordCount: 39,
            omissionMarker: "…"
        )

    static func subject(from rawSubject: String) -> String {
        EmailContextWindow.prefixWhitespaceWords(
            in: EmailTextCleanup
                .normalizeNewlines(rawSubject)
                .trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),
            limit: maxSubjectWords
        )
    }

    static func selectedMessage(
        from evidence: [ContextTextBlock]
    ) -> EmailProductContextMessage? {
        guard let nearest = evidence
            .enumerated()
            .min(by: {
                let leftRank = max(
                    1,
                    $0.element.proximityRank
                )
                let rightRank = max(
                    1,
                    $1.element.proximityRank
                )
                if leftRank != rightRank {
                    return leftRank < rightRank
                }
                return $0.offset < $1.offset
            })?
            .element else {
            return nil
        }
        let body = EmailContextWindow.cappedBody(
            nearest.text,
            strategy: contextWindowStrategy
        )
        guard !body.isEmpty else { return nil }
        return EmailProductContextMessage(
            body: body
        )
    }

    static func writingContext(
        subject: String,
        composerOwnershipProof:
            OutlookComposerOwnershipProof
    ) -> EmailProductWritingContext {
        switch composerOwnershipProof {
        case .response:
            return .response(subject: subject)
        case .standaloneNewMessage:
            if !subject.isEmpty {
                return .newMessage(subject: subject)
            }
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
            contextMessage?.body ?? "",
        ]
        var hash: UInt64 =
            14_695_981_039_346_656_037
        for byte in values
            .joined(separator: "\u{1f}")
            .utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "outlook-email:\(String(hash, radix: 16))"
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
        guard totalDraftWords >
            availableDraftWords else {
            return userDraft
        }
        return EmailContextWindow.exactSuffix(
            of: userDraft,
            droppingFirstWordCount:
                totalDraftWords -
                availableDraftWords
        )
    }
}
