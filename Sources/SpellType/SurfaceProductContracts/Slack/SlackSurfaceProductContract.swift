public struct SlackSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let compose: ComposeSnapshot
    /// Ordered host context facts together with proof of whether the surface
    /// read completed. Product adapters own relevance and prompt-window policy.
    ///
    /// Consumers that need nearest/latest context must use each block's
    /// `proximityRank`, not array position.
    public let contextEvidence:
        SurfaceContextEvidence<SlackContextObservationEvidence>

    public init(
        surfaceID: String,
        revisionId: UInt64,
        compose: ComposeSnapshot,
        contextEvidence:
            SurfaceContextEvidence<SlackContextObservationEvidence>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.compose = compose
        self.contextEvidence = contextEvidence
    }
}

/// One atomic Slack context observation.
///
/// Keeping the current-account label evidence beside its message blocks
/// prevents product-layer context reuse from pairing messages with evidence
/// captured during a different read.
public struct SlackContextObservationEvidence:
    Equatable,
    Sendable
{
    public let blocks: [SlackContextBlockEvidence]
    public let currentUserIdentity:
        SlackCurrentUserIdentityEvidence

    public init(
        blocks: [SlackContextBlockEvidence],
        currentUserIdentity:
            SlackCurrentUserIdentityEvidence
    ) {
        self.blocks = blocks
        self.currentUserIdentity = currentUserIdentity
    }
}

public struct SlackContextBlockEvidence:
    Equatable,
    Sendable
{
    public let rawTextFragments: [String]
    /// Structural ownership evidence for this exact Slack message body.
    ///
    /// A compact continuation carries the raw author read from its immediately
    /// preceding message row only after the SurfaceAdapter proves both rows
    /// belong to the same complete host sequence.
    public let authorEvidence: SlackContextAuthorEvidence
    public let proximityRank: Int

    public init(
        rawTextFragments: [String],
        authorEvidence: SlackContextAuthorEvidence,
        proximityRank: Int
    ) {
        self.rawTextFragments = rawTextFragments
        self.authorEvidence = authorEvidence
        self.proximityRank = proximityRank
    }
}

public enum SlackContextAuthorEvidence: Equatable, Sendable {
    case explicit(rawAuthorFragments: [String])
    case compactContinuation(
        rawAuthorFragments: [String]
    )
    case unresolved
}

public enum SlackCurrentUserIdentityEvidence:
    Equatable,
    Sendable
{
    /// Slack exposes the current account's display label without a durable
    /// user identifier. An equal message-author label is not identity proof
    /// and must not be reclassified as the current user.
    case displayLabel(rawIdentityFragments: [String])
    case unresolved
}

public struct ComposeSnapshot: Equatable, Sendable {
    public let draft: String
    /// Raw host attributes captured from the focused editable and its window.
    ///
    /// These are evidence, not a Slack product classification. ProductAdapters
    /// decide whether the surface is a channel, direct message, thread, edit,
    /// modal, or an unsupported/unknown context.
    public let hostEvidence: SlackComposeHostEvidence

    public init(
        draft: String,
        hostEvidence: SlackComposeHostEvidence
    ) {
        self.draft = draft
        self.hostEvidence = hostEvidence
    }
}

public struct SlackComposeHostEvidence: Equatable, Sendable {
    public let description: String
    public let windowTitle: String

    public init(
        description: String,
        windowTitle: String
    ) {
        self.description = description
        self.windowTitle = windowTitle
    }
}
