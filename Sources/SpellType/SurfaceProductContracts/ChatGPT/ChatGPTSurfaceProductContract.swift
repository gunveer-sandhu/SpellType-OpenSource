public enum ChatGPTBrowserKind: String, Equatable, Sendable {
    case chrome
    case safari
}

public struct ChatGPTSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let compose: ChatGPTComposeSnapshot
    public let transcriptEvidence:
        SurfaceContextEvidence<[AgentTranscriptMessageEvidence]>

    public init(
        surfaceID: String,
        revisionId: UInt64,
        compose: ChatGPTComposeSnapshot,
        transcriptEvidence:
            SurfaceContextEvidence<[AgentTranscriptMessageEvidence]>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.compose = compose
        self.transcriptEvidence = transcriptEvidence
    }
}

public struct ChatGPTComposeSnapshot: Equatable, Sendable {
    public let draft: String

    public init(draft: String) {
        self.draft = draft
    }
}
