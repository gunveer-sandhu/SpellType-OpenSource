public struct ClaudeSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let compose: ClaudeComposeSnapshot
    public let transcriptEvidence:
        SurfaceContextEvidence<[AgentTranscriptMessageEvidence]>

    public init(
        surfaceID: String,
        revisionId: UInt64,
        compose: ClaudeComposeSnapshot,
        transcriptEvidence:
            SurfaceContextEvidence<[AgentTranscriptMessageEvidence]>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.compose = compose
        self.transcriptEvidence = transcriptEvidence
    }
}

public struct ClaudeComposeSnapshot: Equatable, Sendable {
    public let draft: String

    public init(draft: String) {
        self.draft = draft
    }
}
