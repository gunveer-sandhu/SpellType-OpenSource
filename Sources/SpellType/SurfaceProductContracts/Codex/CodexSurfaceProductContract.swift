public struct CodexSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let compose: CodexComposeSnapshot
    /// Ordered, structurally proven host transcript facts.
    ///
    /// This surface contract deliberately does not identify "relevant",
    /// "earlier", or "last" exchanges. Product adapters own that policy.
    public let transcriptEvidence:
        SurfaceContextEvidence<[CodexTranscriptExchange]>

    public init(
        surfaceID: String,
        revisionId: UInt64,
        compose: CodexComposeSnapshot,
        transcriptEvidence:
            SurfaceContextEvidence<[CodexTranscriptExchange]>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.compose = compose
        self.transcriptEvidence = transcriptEvidence
    }

}

/// One ordered Codex exchange proven by the surface extractor.
///
/// Message units preserve surface structure for product-local cleanup. A nil
/// assistant message represents a structurally proven unanswered user turn.
public struct CodexTranscriptExchange: Equatable, Sendable {
    public let userTurn: CodexUserTurn
    public let agentMessage: String?
    public let agentMessageUnits: [CodexAgentMessageUnit]

    public init(
        userTurn: CodexUserTurn,
        agentMessage: String?,
        agentMessageUnits: [CodexAgentMessageUnit] = []
    ) {
        self.userTurn = userTurn
        self.agentMessage = agentMessage
        self.agentMessageUnits = agentMessageUnits
    }
}

public enum CodexUserTurn: Equatable, Sendable {
    case text(String)
    case responseAnnotations(CodexResponseAnnotations)

    public var text: String? {
        guard case .text(let text) = self else { return nil }
        return text
    }
}

/// Surface facts for a response-annotations user turn.
///
/// A collapsed Codex turn currently proves only the annotation count. Future
/// expanded-popup facts can extend this payload without changing the user-turn
/// case carried across the surface and product boundaries.
public struct CodexResponseAnnotations: Equatable, Sendable {
    public let count: Int

    public init(count: Int) {
        self.count = count
    }
}

public struct CodexAgentMessageUnit: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case content
        case heading
    }

    public let text: String
    public let kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

public struct CodexComposeSnapshot: Equatable, Sendable {
    public let draft: String
    public let writingTarget: CodexWritingTarget

    public init(
        draft: String,
        writingTarget: CodexWritingTarget = .taskComposer
    ) {
        self.draft = draft
        self.writingTarget = writingTarget
    }
}

public enum CodexWritingTarget: Equatable, Sendable {
    case taskComposer
    case responseAnnotationComment(CodexResponseAnnotationCommentContext)
}

/// Exact source facts retained while a Codex response-annotation comment is
/// being authored.
///
/// The selected excerpt and its bound user/assistant exchange come from the
/// pre-popup selection capture. The annotation identity comes from the
/// independently proven pending-annotations attachment count. A numbered
/// source marker is only optional corroboration because Codex removes it from
/// AX when the selected response scrolls offscreen.
public struct CodexResponseAnnotationCommentContext: Equatable, Sendable {
    public let annotationIdentity: String
    public let selectedExcerpt: String
    public let selectedExcerptUTF16Range: Range<Int>
    public let originatingUserTurn: CodexUserTurn
    public let originatingAssistantMessage: String
    public let sourceSelectionIdentity: String

    public init(
        annotationIdentity: String,
        selectedExcerpt: String,
        selectedExcerptUTF16Range: Range<Int>,
        originatingUserTurn: CodexUserTurn,
        originatingAssistantMessage: String,
        sourceSelectionIdentity: String
    ) {
        self.annotationIdentity = annotationIdentity
        self.selectedExcerpt = selectedExcerpt
        self.selectedExcerptUTF16Range = selectedExcerptUTF16Range
        self.originatingUserTurn = originatingUserTurn
        self.originatingAssistantMessage = originatingAssistantMessage
        self.sourceSelectionIdentity = sourceSelectionIdentity
    }
}
