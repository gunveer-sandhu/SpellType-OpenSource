import Foundation

struct GmailComposeBodySplit: Equatable {
    let userDraft: String
    let rawPostCaretContext: String
}

enum GmailComposeBodySplitter {
    static func split(rawBody: String, selectedRange: GmailTextRange) -> GmailComposeBodySplit? {
        guard selectedRange.location >= 0,
              selectedRange.length == 0 else {
            return nil
        }

        let nsBody = rawBody as NSString
        guard selectedRange.location <= nsBody.length else {
            return nil
        }

        let userDraft = nsBody.substring(with: NSRange(location: 0, length: selectedRange.location))
        let remainingLength = nsBody.length - selectedRange.location
        let postCaretContext = nsBody.substring(
            with: NSRange(location: selectedRange.location, length: remainingLength)
        )
        return GmailComposeBodySplit(
            userDraft: userDraft,
            rawPostCaretContext: postCaretContext
        )
    }
}
