public struct TeamsSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let compose: TeamsComposeSnapshot
    public let contextEvidence:
        SurfaceContextEvidence<
            [TeamsTranscriptMessageEvidence]
        >

    public init(
        surfaceID: String,
        revisionId: UInt64,
        compose: TeamsComposeSnapshot,
        contextEvidence:
            SurfaceContextEvidence<
                [TeamsTranscriptMessageEvidence]
            >
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.compose = compose
        self.contextEvidence = contextEvidence
    }
}

public struct TeamsTranscriptMessageEvidence:
    Equatable,
    Sendable
{
    public let kind: TeamsTranscriptMessageKind
    public let rawAuthorFragments: [String]
    public let rawContentFragments: [String]
    public let proximityRank: Int

    public init(
        kind: TeamsTranscriptMessageKind,
        rawAuthorFragments: [String],
        rawContentFragments: [String],
        proximityRank: Int
    ) {
        self.kind = kind
        self.rawAuthorFragments = rawAuthorFragments
        self.rawContentFragments = rawContentFragments
        self.proximityRank = proximityRank
    }
}

public enum TeamsTranscriptMessageKind:
    Equatable,
    Sendable
{
    case authored
    case hostControl
}

public struct TeamsComposeSnapshot: Equatable, Sendable {
    public let draft: String
    public let windowTitle: String
    /// Structurally separate, non-editable prefix observed beside the authored
    /// text branch. ProductAdapters decide whether it is a usable quoted reply
    /// and how it should enter context.
    public let quotedPrefixEvidence: TeamsQuotedPrefixEvidence?

    public init(
        draft: String,
        windowTitle: String,
        quotedPrefixEvidence: TeamsQuotedPrefixEvidence? = nil
    ) {
        self.draft = draft
        self.windowTitle = windowTitle
        self.quotedPrefixEvidence = quotedPrefixEvidence
    }
}

public struct TeamsQuotedPrefixEvidence: Equatable, Sendable {
    public let rawText: String

    public init(rawText: String) {
        self.rawText = rawText
    }
}
