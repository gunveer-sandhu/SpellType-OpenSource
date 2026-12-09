import ApplicationServices
import Foundation

enum AXProbeAccessibilityPermission {
    static func request() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        print("accessibilityTrusted: \(trusted ? "true" : "false")")
        if !trusted {
            print("Approve spelltype-axprobe in System Settings > Privacy & Security > Accessibility, then rerun capture.")
        }
    }
}
