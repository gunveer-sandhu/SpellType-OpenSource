public struct OutlookSubjectFieldEvidence: Equatable, Sendable {
    public let text: String

    public init(text: String) {
        self.text = text
    }
}

/// Host-owned ownership proof for the focused Outlook compose body.
///
/// A subject prefix is not ownership proof. Outlook's body structure is: a
/// standalone new message has no quoted body block, while a response owns one
/// or more blocks with a positive `AXBlockQuoteLevel`.
public enum OutlookComposerOwnershipProof: String, Equatable, Sendable {
    case standaloneNewMessage
    case response
}

public struct OutlookSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let subjectFieldEvidence: OutlookSubjectFieldEvidence
    public let composerOwnershipProof: OutlookComposerOwnershipProof
    public let userDraft: String
    public let priorMessageContextEvidence:
        SurfaceContextEvidence<[ContextTextBlock]>

    public init(
        surfaceID: String,
        revisionId: UInt64,
        subjectFieldEvidence: OutlookSubjectFieldEvidence,
        composerOwnershipProof: OutlookComposerOwnershipProof,
        userDraft: String,
        priorMessageContextEvidence:
            SurfaceContextEvidence<[ContextTextBlock]>
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.subjectFieldEvidence = subjectFieldEvidence
        self.composerOwnershipProof = composerOwnershipProof
        self.userDraft = userDraft
        self.priorMessageContextEvidence =
            priorMessageContextEvidence
    }
}
