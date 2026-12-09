public enum GoogleDocsBrowserKind: String, Equatable, Sendable {
    case chrome
    case safari
}

public enum GoogleDocsDraftSource: String, Equatable, Sendable {
    case verifiedAXDocumentText
    case verifiedAXDocumentTextRetainingInputBuffer
    case verifiedAXDocumentTextPlusInputBuffer
    case inputBuffer
}

public struct GoogleDocsSurfaceProductContract: Equatable, Sendable {
    public let surfaceID: String
    public let revisionId: UInt64
    public let browserKind: GoogleDocsBrowserKind
    public let pageURL: String
    public let userDraft: String
    public let draftSource: GoogleDocsDraftSource

    public init(
        surfaceID: String,
        revisionId: UInt64,
        browserKind: GoogleDocsBrowserKind,
        pageURL: String,
        userDraft: String,
        draftSource: GoogleDocsDraftSource
    ) {
        self.surfaceID = surfaceID
        self.revisionId = revisionId
        self.browserKind = browserKind
        self.pageURL = pageURL
        self.userDraft = userDraft
        self.draftSource = draftSource
    }
}
