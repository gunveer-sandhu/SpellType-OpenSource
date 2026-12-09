import Foundation

/// Browser-neutral route truth for one Google Docs document tab.
public struct GoogleDocsBrowserRoute: Equatable, Sendable {
    public let url: String
    public let documentID: String?
    public let documentTabID: String?

    public init(url: String) {
        self.init(
            url: url,
            documentID: GoogleDocsBrowserURLPolicy.documentID(from: url)
        )
    }

    public init(url: String, documentID: String?) {
        self.url = url
        self.documentID = documentID
        self.documentTabID = documentID == nil
            ? nil
            : GoogleDocsBrowserURLPolicy.documentTabID(from: url)
    }

    public var isGoogleDocsDocument: Bool {
        documentID != nil
    }

    public func matches(surfaceID: String) -> Bool {
        guard let documentID,
              let documentTabID else { return false }
        return GoogleDocsSurfaceIdentity.documentID(fromSurfaceID: surfaceID) ==
            documentID &&
            GoogleDocsSurfaceIdentity.documentTabID(fromSurfaceID: surfaceID) ==
            documentTabID
    }

    public static func documentID(fromSurfaceID surfaceID: String) -> String? {
        GoogleDocsSurfaceIdentity.documentID(fromSurfaceID: surfaceID)
    }

    public static func documentTabID(fromSurfaceID surfaceID: String) -> String? {
        GoogleDocsSurfaceIdentity.documentTabID(fromSurfaceID: surfaceID)
    }
}
