import ApplicationServices
import Foundation

public protocol AccessibilityTrustRequesting: Sendable {
    func isTrusted() -> Bool
}

public struct LiveAccessibilityTrustRequester: AccessibilityTrustRequesting {
    public init() {}

    public func isTrusted() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": false] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}
