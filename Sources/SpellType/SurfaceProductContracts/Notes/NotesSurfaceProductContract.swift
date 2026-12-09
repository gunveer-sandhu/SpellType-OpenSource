public struct NotesSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let userDraft: String

    public init(
        surfaceID: String,
        revisionId: UInt64,
        userDraft: String
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.userDraft = userDraft
    }
}
