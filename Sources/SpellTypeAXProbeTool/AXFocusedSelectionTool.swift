import AppKit
import ApplicationServices
import Foundation

enum AXFocusedSelectionTool {
    enum SelectionLocation {
        case absolute(Int)
        case textEnd
    }

    static func selectFocusedText(
        bundleId: String,
        location: SelectionLocation,
        length: Int,
        allowBundleMismatch: Bool
    ) throws {
        guard AXIsProcessTrusted() else {
            throw AXProbeToolError("Accessibility permission is not granted for this process", exitCode: 3)
        }

        let systemWide = AXUIElementCreateSystemWide()
        let requestedApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first
        let systemFocusedAppElement = AXProbeArchive.elementAttribute(
            systemWide,
            kAXFocusedApplicationAttribute as String
        )
        let selectedAppElement: AXUIElement?
        if let requestedApp {
            selectedAppElement = AXUIElementCreateApplication(requestedApp.processIdentifier)
        } else {
            selectedAppElement = systemFocusedAppElement
        }

        guard let appElement = selectedAppElement else {
            throw AXProbeToolError("target/focused AX application is unavailable")
        }
        let actualBundleId = Self.bundleID(for: appElement) ?? "unknown"
        guard allowBundleMismatch || actualBundleId == bundleId else {
            throw AXProbeToolError(
                "focused app bundle '\(actualBundleId)' does not match --bundle '\(bundleId)' (use --allow-bundle-mismatch true to select anyway)",
                exitCode: 2
            )
        }

        guard let focusedElement = AXProbeArchive.elementAttribute(appElement, kAXFocusedUIElementAttribute as String)
            ?? AXProbeArchive.elementAttribute(systemWide, kAXFocusedUIElementAttribute as String)
        else {
            throw AXProbeToolError("focused AX element is unavailable")
        }

        let value = AXProbeArchive.stringValueAttribute(focusedElement, kAXValueAttribute as String) ?? ""
        let resolvedLocation: Int
        switch location {
        case .absolute(let location):
            resolvedLocation = location
        case .textEnd:
            resolvedLocation = value.utf16.count
        }

        let range = CFRange(location: resolvedLocation, length: length)
        guard let axRange = AXProbeArchive.axValue(for: range) else {
            throw AXProbeToolError("failed to create AX range")
        }
        let status = AXUIElementSetAttributeValue(
            focusedElement,
            kAXSelectedTextRangeAttribute as CFString,
            axRange
        )
        guard status == .success else {
            throw AXProbeToolError("failed to set AXSelectedTextRange: \(AXProbeArchive.statusDescription(AXCallError(status)))")
        }

        let selectedRange = AXProbeArchive.cfRangeAttribute(
            focusedElement,
            kAXSelectedTextRangeAttribute as String
        )
        print("bundle: \(actualBundleId)")
        print("focusedRole: \(AXProbeArchive.stringAttribute(focusedElement, kAXRoleAttribute as String) ?? "unknown")")
        print("focusedDescription: \(AXProbeArchive.stringAttribute(focusedElement, kAXDescriptionAttribute as String) ?? "")")
        print("textLength: \(value.count)")
        if let selectedRange {
            print("selectedRange: \(selectedRange.location)+\(selectedRange.length)")
        } else {
            print("selectedRange: unavailable")
        }
    }

    private static func bundleID(for appElement: AXUIElement) -> String? {
        guard let pid = AXProbeArchive.pid(for: appElement),
              let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        return app.bundleIdentifier
    }
}
