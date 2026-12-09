public struct WhatsAppSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let compose: WhatsAppComposeSnapshot
    /// Ordered host context facts together with the outcome of the surface
    /// read. Bubble accessibility descriptions stay raw here. ProductAdapters
    /// own their grammar, sender/body interpretation, cleanup, relevance, and
    /// prompt-window policy.
    public let contextEvidence:
        SurfaceContextEvidence<WhatsAppTranscriptSnapshot>

    public init(
        surfaceID: String,
        revisionId: UInt64,
        compose: WhatsAppComposeSnapshot,
        contextEvidence:
            SurfaceContextEvidence<WhatsAppTranscriptSnapshot>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.compose = compose
        self.contextEvidence = contextEvidence
    }
}

public struct WhatsAppComposeSnapshot: Equatable, Sendable {
    public let draft: String
    public let transcriptIdentityEvidence:
        WhatsAppTranscriptIdentityEvidence

    public init(
        draft: String,
        transcriptIdentityEvidence:
            WhatsAppTranscriptIdentityEvidence
    ) {
        self.draft = draft
        self.transcriptIdentityEvidence =
            transcriptIdentityEvidence
    }
}

public struct WhatsAppTranscriptIdentityEvidence:
    Equatable,
    Sendable
{
    public let rawDescription: String

    public init(rawDescription: String) {
        self.rawDescription = rawDescription
    }
}

public struct WhatsAppTranscriptSnapshot: Equatable, Sendable {
    public let identityEvidence:
        WhatsAppTranscriptIdentityEvidence
    public let bubbles: [WhatsAppBubbleEvidence]

    public init(
        identityEvidence: WhatsAppTranscriptIdentityEvidence,
        bubbles: [WhatsAppBubbleEvidence]
    ) {
        self.identityEvidence = identityEvidence
        self.bubbles = bubbles
    }
}

public struct WhatsAppBubbleEvidence: Equatable, Sendable {
    public let rawText: String
    public let proximityRank: Int

    public init(
        rawText: String,
        proximityRank: Int
    ) {
        self.rawText = rawText
        self.proximityRank = proximityRank
    }
}
