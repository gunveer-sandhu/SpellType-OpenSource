import SwiftUI

enum SettingsSupportMode: Equatable {
    case overview
    case reportIssue
}

enum SettingsTab: String, CaseIterable, Hashable {
    case general
    case suggestions
    case apps
    case privacy
    case support
    case about

    var title: String {
        switch self {
        case .general: return "General"
        case .suggestions: return "Suggestions"
        case .apps: return "Apps"
        case .privacy: return "Privacy"
        case .support: return "Support"
        case .about: return "About"
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            return "Status, startup, and macOS inline predictions."
        case .suggestions:
            return "Keyboard shortcuts and suggestion behavior."
        case .apps:
            return "Supported app integrations and issue reporting."
        case .privacy:
            return "Clear privacy controls for SpellType."
        case .support:
            return "Prepare a local issue report."
        case .about:
            return "About SpellType and the installed version."
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .suggestions: return "text.cursor"
        case .apps: return "app.badge.checkmark"
        case .privacy: return "hand.raised"
        case .support: return "questionmark.bubble"
        case .about: return "info.circle"
        }
    }
}

struct SettingsRoute: Equatable {
    let tab: SettingsTab
    let supportMode: SettingsSupportMode
}
