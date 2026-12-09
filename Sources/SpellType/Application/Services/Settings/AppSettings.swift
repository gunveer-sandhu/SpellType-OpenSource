import Combine
import CoreFoundation
import ServiceManagement

import SpellTypeDiagnostics

// MARK: - AppSettings

/// Centralized app settings with persistence and observation.
///
/// All user preferences are stored here and automatically persisted to UserDefaults.
/// Components can observe changes via Combine publishers.
@MainActor
public final class AppSettings: ObservableObject {

    // MARK: - Singleton

    public static let shared = AppSettings()

    private enum Keys {
        static let hasCompletedOnboarding = "hasCompletedOnboarding"
        static let autocompletePaused = "autocompletePaused"
        static let didDisableSystemPredictions = "SpellType.didDisableSystemPredictions"
    }

    // MARK: - Published Properties

    /// Whether user has completed onboarding
    public var hasCompletedOnboarding: Bool {
        get {
            UserDefaults.standard.bool(forKey: Keys.hasCompletedOnboarding)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Keys.hasCompletedOnboarding)
        }
    }

    /// Whether autocomplete is paused by the user.
    /// Persisted across app launches so the pause state survives restarts.
    @Published public var autocompletePaused: Bool {
        didSet {
            UserDefaults.standard.set(autocompletePaused, forKey: Keys.autocompletePaused)
        }
    }

    /// Whether the app should launch at login.
    /// Mirrors the system login item registration.
    @Published public private(set) var launchAtLogin: Bool

    /// Last user-facing launch-at-login error, if system registration fails.
    @Published public private(set) var launchAtLoginError: String?

    /// Whether macOS system inline predictions are currently enabled.
    /// Read from NSGlobalDomain; written via CFPreferences.
    @Published public var systemInlinePredictionsEnabled: Bool

    // MARK: - Initialization

    private init() {
        Self.removeRetiredOnboardingIdentityState()
        self.autocompletePaused = UserDefaults.standard.object(forKey: Keys.autocompletePaused) as? Bool ?? false
        self.launchAtLogin = SMAppService.mainApp.status == .enabled
        self.systemInlinePredictionsEnabled = Self.readSystemInlinePredictionsEnabled()
    }

    // MARK: - Public API

    /// Resets all settings to defaults
    public func resetToDefaults() {
        autocompletePaused = false
        _ = setLaunchAtLogin(false)
    }

    static func removeRetiredOnboardingIdentityState(
        defaults: UserDefaults = .standard
    ) {
        for key in defaults.dictionaryRepresentation().keys {
            let isRetiredEmail = key.range(
                of: #"^SpellType\.onboarding\.email(?:-[0-9a-f]{16})?(?:-debug)?$"#,
                options: .regularExpression
            ) != nil
            let isRetiredCompletion = key.range(
                of: #"^SpellType\.onboardingCompletion\.state\.v1\.(?:debug|stable)(?:-[0-9a-f]{16})?$"#,
                options: .regularExpression
            ) != nil
            if isRetiredEmail || isRetiredCompletion {
                defaults.removeObject(forKey: key)
            }
        }
    }

    /// Registers or unregisters SpellType as a login item.
    @discardableResult
    public func setLaunchAtLogin(_ enabled: Bool) -> Bool {
        let service = SMAppService.mainApp
        do {
            if enabled {
                if service.status != .enabled {
                    try service.register()
                }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }

            refreshLaunchAtLoginState()
            launchAtLoginError = nil
            return true
        } catch {
            refreshLaunchAtLoginState()
            launchAtLoginError = error.localizedDescription
            DiagnosticLog.log("[Settings] Launch at login update failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Refreshes the cached login item state from ServiceManagement.
    public func refreshLaunchAtLoginState() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: - System Inline Predictions

    private static let inlinePredictionKey = "NSAutomaticInlinePredictionEnabled" as CFString

    /// Disables macOS system inline predictions globally.
    /// Writes to NSGlobalDomain.
    public func disableSystemInlinePredictions() {
        Self.setSystemInlinePredictionsEnabled(false)
        UserDefaults.standard.set(true, forKey: Keys.didDisableSystemPredictions)
        systemInlinePredictionsEnabled = false
    }

    /// Re-enables macOS system inline predictions globally.
    public func enableSystemInlinePredictions() {
        Self.setSystemInlinePredictionsEnabled(true)
        UserDefaults.standard.set(false, forKey: Keys.didDisableSystemPredictions)
        systemInlinePredictionsEnabled = true
    }

    private static func setSystemInlinePredictionsEnabled(_ enabled: Bool) {
        CFPreferencesSetValue(
            Self.inlinePredictionKey,
            enabled ? kCFBooleanTrue : kCFBooleanFalse,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
    }

    private static func readSystemInlinePredictionsEnabled() -> Bool {
        let value = CFPreferencesCopyValue(
            Self.inlinePredictionKey,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        if let boolValue = value as? Bool {
            return boolValue
        }
        if let numberValue = value as? NSNumber {
            return numberValue.boolValue
        }
        return true
    }

    /// Refreshes the cached state of system inline predictions.
    public func refreshSystemInlinePredictionState() {
        systemInlinePredictionsEnabled = Self.readSystemInlinePredictionsEnabled()
    }

    /// Whether SpellType previously disabled system predictions.
    public var didDisableSystemPredictions: Bool {
        UserDefaults.standard.bool(forKey: Keys.didDisableSystemPredictions)
    }

}
