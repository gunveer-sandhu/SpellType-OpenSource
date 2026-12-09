import Foundation

enum GmailBrowserURLExtractor {
    static func isGmailURL(_ url: String) -> Bool {
        guard let normalizedURL = normalizedURLString(url),
              let components = URLComponents(string: normalizedURL),
              let host = components.host?.lowercased() else {
            return false
        }
        return host == "mail.google.com"
    }

    private static func normalizedURLString(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              looksLikeURL(value) else {
            return nil
        }
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return value
        }
        return "https://" + value
    }

    private static func looksLikeURL(_ value: String) -> Bool {
        if value.hasPrefix("http://") || value.hasPrefix("https://") { return true }
        guard !value.contains(" "), value.contains(".") else { return false }
        return value.first?.isLetter == true || value.first?.isNumber == true
    }
}
