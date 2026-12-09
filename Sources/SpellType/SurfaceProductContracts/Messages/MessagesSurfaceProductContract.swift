public struct MessagesSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let compose: MessagesComposeSnapshot
    /// One atomic observation of the transcript and its host provenance.
    ///
    /// Keeping the blocks and reply provenance together prevents product
    /// policy from combining facts from different surface reads.
    public let transcriptEvidence:
        SurfaceContextEvidence<MessagesTranscriptSnapshot>

    public init(
        surfaceID: String,
        revisionId: UInt64,
        compose: MessagesComposeSnapshot,
        transcriptEvidence:
            SurfaceContextEvidence<MessagesTranscriptSnapshot>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.compose = compose
        self.transcriptEvidence = transcriptEvidence
    }
}

public struct MessagesTranscriptSnapshot: Equatable, Sendable {
    public let containerDescription: String?
    public let blocks: [MessagesTranscriptBlockEvidence]

    public init(
        containerDescription: String?,
        blocks: [MessagesTranscriptBlockEvidence]
    ) {
        self.containerDescription = containerDescription
        self.blocks = blocks
    }
}

public struct MessagesTranscriptBlockEvidence: Equatable, Sendable {
    public let kind: MessagesTranscriptBlockKind
    public let rawDescription: String
    public let proximityRank: Int

    public init(
        kind: MessagesTranscriptBlockKind,
        rawDescription: String,
        proximityRank: Int
    ) {
        self.kind = kind
        self.rawDescription = rawDescription
        self.proximityRank = proximityRank
    }
}

public enum MessagesTranscriptBlockKind: Equatable, Sendable {
    case messageContainer
}

public struct MessagesComposeSnapshot: Equatable, Sendable {
    public let draft: String
    public let placeholder: String

    public init(
        draft: String,
        placeholder: String
    ) {
        self.draft = draft
        self.placeholder = placeholder
    }
}
