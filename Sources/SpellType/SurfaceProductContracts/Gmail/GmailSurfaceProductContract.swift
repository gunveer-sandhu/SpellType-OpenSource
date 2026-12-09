public enum GmailComposerPresentation: String, Equatable, Sendable {
    case unknown
    case inlineResponse
    case standalone
}

/// Host-owned proof of what the focused Gmail composer belongs to.
///
/// Presentation alone is insufficient: both a detached response and a new
/// message use Gmail's standalone composer. Product policy may attach sibling
/// thread context only when the surface proves response ownership.
public enum GmailComposerOwnershipProof: String, Equatable, Sendable {
    case unknown
    case standaloneNewMessage
    case response
}

/// Host-owned proof from the focused composer's response-mode control or
/// structurally embedded forwarded-message boundary.
///
/// Product policy must not infer Reply or Forward from localized subject text
/// or a compose-window title.
public enum GmailResponseModeProof: String, Equatable, Sendable {
    case unknown
    case forward
}

public struct GmailSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    /// Opaque, content-free revision of the conversation boundary observed by
    /// the surface adapter. The value carries no URL, message, or draft text.
    public let surroundingContextObservationRevision: UInt64?
    /// Exact subject text read from the focused Gmail composer's structural
    /// subject element. Product policy owns cleanup and prompt shaping.
    public let subject: String
    public let userDraft: String
    /// Structured host evidence for the message associated with the focused
    /// response composer. The surface adapter proves message-body boundaries;
    /// the product adapter still owns relevance, ordering, cleanup, and prompt
    /// window policy.
    public let priorMessageContextEvidence:
        SurfaceContextEvidence<[ContextTextBlock]>
    public let responseModeProof: GmailResponseModeProof
    public let composerPresentation: GmailComposerPresentation
    public let composerOwnershipProof: GmailComposerOwnershipProof

    public init(
        surfaceID: String,
        revisionId: UInt64,
        surroundingContextObservationRevision: UInt64? = nil,
        subject: String,
        userDraft: String,
        priorMessageContextEvidence:
            SurfaceContextEvidence<[ContextTextBlock]>,
        responseModeProof: GmailResponseModeProof = .unknown,
        composerPresentation: GmailComposerPresentation = .unknown,
        composerOwnershipProof: GmailComposerOwnershipProof = .unknown
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.surroundingContextObservationRevision =
            surroundingContextObservationRevision
        self.subject = subject
        self.userDraft = userDraft
        self.priorMessageContextEvidence = priorMessageContextEvidence
        self.responseModeProof = responseModeProof
        self.composerPresentation = composerPresentation
        self.composerOwnershipProof = composerOwnershipProof
    }
}
