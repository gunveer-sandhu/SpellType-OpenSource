import AppKit
import Foundation

typealias AXProbeInstalledAppVersionProvider = (String) -> String?

enum AXProbeInstalledApplicationVersion {
    static func version(bundleIdentifier: String) -> String? {
        guard let applicationURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) else {
            return nil
        }
        return version(bundleURL: applicationURL)
    }

    static func version(bundleURL: URL) -> String? {
        guard let bundle = Bundle(url: bundleURL) else {
            return nil
        }
        return (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? (bundle.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String)
    }

    static func isMismatch(capturedVersion: String?, installedVersion: String?) -> Bool {
        guard let capturedVersion = comparableVersion(capturedVersion),
              let installedVersion = comparableVersion(installedVersion) else {
            return false
        }
        return capturedVersion != installedVersion
    }

    private static func comparableVersion(_ value: String?) -> String? {
        guard let normalized = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !normalized.isEmpty,
              !["fixture", "self-test", "unknown"].contains(normalized.lowercased()) else {
            return nil
        }
        return normalized
    }
}
