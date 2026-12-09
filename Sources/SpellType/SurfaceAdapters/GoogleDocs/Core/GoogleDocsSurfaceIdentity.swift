import CoreGraphics
import Foundation
import SpellTypeSurfaceProductContracts

/// Stable identity shared by all Google Docs browser hosts.
enum GoogleDocsSurfaceIdentity {
    static func surfaceID(
        browserKind: GoogleDocsBrowserKind,
        pageURL: String,
        webAreaTitle: String,
        composeFrame: CGRect
    ) -> String {
        let trimmedTitle = webAreaTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let documentID = GoogleDocsBrowserURLPolicy.documentID(from: pageURL)
            ?? (trimmedTitle.isEmpty ? nil : trimmedTitle)
            ?? "unknown-document"
        let documentTabID = GoogleDocsBrowserURLPolicy.documentTabID(
            from: pageURL
        ) ?? "unknown-tab"
        let frameKey = [
            Int(composeFrame.minX.rounded()),
            Int(composeFrame.minY.rounded()),
            Int(composeFrame.width.rounded()),
            Int(composeFrame.height.rounded()),
        ]
        .map(String.init)
        .joined(separator: "x")
        return "googleDocs.\(browserKind.rawValue):\(escaped(documentID)):\(escaped(documentTabID)):\(frameKey)"
    }

    static func documentID(fromSurfaceID surfaceID: String) -> String? {
        let prefix = "googleDocs."
        guard surfaceID.hasPrefix(prefix),
              let kindSeparator = surfaceID.firstIndex(of: ":") else {
            return nil
        }
        let suffix = surfaceID[surfaceID.index(after: kindSeparator)...]
        guard let separator = suffix.firstIndex(of: ":") else { return nil }
        let documentID = unescaped(String(suffix[..<separator]))
        guard !documentID.isEmpty,
              documentID != "unknown-document" else {
            return nil
        }
        return documentID
    }

    static func documentTabID(fromSurfaceID surfaceID: String) -> String? {
        let prefix = "googleDocs."
        guard surfaceID.hasPrefix(prefix),
              let kindSeparator = surfaceID.firstIndex(of: ":") else {
            return nil
        }
        let suffix = surfaceID[surfaceID.index(after: kindSeparator)...]
        guard let documentSeparator = suffix.firstIndex(of: ":") else {
            return nil
        }
        let tabAndFrame = suffix[suffix.index(after: documentSeparator)...]
        guard let tabSeparator = tabAndFrame.firstIndex(of: ":") else {
            return nil
        }
        let tabID = unescaped(String(tabAndFrame[..<tabSeparator]))
        guard !tabID.isEmpty,
              tabID != "unknown-tab" else {
            return nil
        }
        return tabID
    }

    private static let surfaceComponentAllowedCharacters = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._"))

    private static func escaped(_ value: String) -> String {
        value.addingPercentEncoding(
            withAllowedCharacters: surfaceComponentAllowedCharacters
        ) ?? value
    }

    private static func unescaped(_ value: String) -> String {
        value.removingPercentEncoding ?? value
    }
}
