import ApplicationServices
import Foundation

struct AXProbeBooleanAttributeRead {
    let value: Bool?
    let error: AXError
}

struct AXProbeSettableAttributeRead {
    let value: Bool?
    let error: AXError
}

struct AXProbeChromiumAccessibilityAttributeReport {
    let attributeName: String
    let before: AXProbeBooleanAttributeRead
    let settable: AXProbeSettableAttributeRead
    let setError: AXError
    let after: AXProbeBooleanAttributeRead

    var isEnabled: Bool {
        after.value == true
    }

    var evidence: String {
        [
            "before=\(Self.optionalBool(before.value)) read=\(Self.errorDescription(before.error))",
            "settable=\(Self.optionalBool(settable.value)) query=\(Self.errorDescription(settable.error))",
            "set=true result=\(Self.errorDescription(setError))",
            "after=\(Self.optionalBool(after.value)) read=\(Self.errorDescription(after.error))",
        ].joined(separator: "; ")
    }

    private static func optionalBool(_ value: Bool?) -> String {
        value.map(String.init) ?? "unavailable"
    }

    private static func errorDescription(_ error: AXError) -> String {
        "\(AXProbeArchive.statusDescription(error))(\(error.rawValue))"
    }
}

struct AXProbeChromiumAccessibilityActivationReport {
    let attributeReports: [AXProbeChromiumAccessibilityAttributeReport]

    var didEnableEnhancedUserInterface: Bool {
        attributeReports.contains {
            $0.attributeName == "AXEnhancedUserInterface"
                && $0.before.value != true
                && $0.after.value == true
        }
    }
}

/// Standalone Chromium AX bridge activation for the encyclopedia tool.
///
/// Chromium can expose only its native shell until these application-level
/// attributes are set. The probe deliberately force-sets both attributes on
/// every capture, then re-reads them, so a capture records proof of the exact
/// bridge state it traversed instead of inheriting state from SpellType.
struct AXProbeChromiumAccessibilityActivator {
    typealias BooleanReader = (String) -> AXProbeBooleanAttributeRead
    typealias SettableReader = (String) -> AXProbeSettableAttributeRead
    typealias BooleanSetter = (String) -> AXError

    private static let attributeNames = [
        "AXEnhancedUserInterface",
        "AXManualAccessibility",
    ]

    private let readBoolean: BooleanReader
    private let readSettable: SettableReader
    private let setTrue: BooleanSetter

    init(
        readBoolean: @escaping BooleanReader,
        readSettable: @escaping SettableReader,
        setTrue: @escaping BooleanSetter
    ) {
        self.readBoolean = readBoolean
        self.readSettable = readSettable
        self.setTrue = setTrue
    }

    static func live(
        applicationElement: AXUIElement,
        messagingTimeout: Float = 0.2
    ) -> AXProbeChromiumAccessibilityActivator {
        AXProbeChromiumAccessibilityActivator(
            readBoolean: { attributeName in
                AXUIElementSetMessagingTimeout(applicationElement, messagingTimeout)
                var rawValue: AnyObject?
                let error = AXUIElementCopyAttributeValue(
                    applicationElement,
                    attributeName as CFString,
                    &rawValue
                )
                let value: Bool?
                if let boolValue = rawValue as? Bool {
                    value = boolValue
                } else if let numberValue = rawValue as? NSNumber {
                    value = numberValue.boolValue
                } else {
                    value = nil
                }
                return AXProbeBooleanAttributeRead(value: value, error: error)
            },
            readSettable: { attributeName in
                AXUIElementSetMessagingTimeout(applicationElement, messagingTimeout)
                var settable = DarwinBoolean(false)
                let error = AXUIElementIsAttributeSettable(
                    applicationElement,
                    attributeName as CFString,
                    &settable
                )
                return AXProbeSettableAttributeRead(
                    value: error == .success ? settable.boolValue : nil,
                    error: error
                )
            },
            setTrue: { attributeName in
                AXUIElementSetMessagingTimeout(applicationElement, messagingTimeout)
                return AXUIElementSetAttributeValue(
                    applicationElement,
                    attributeName as CFString,
                    kCFBooleanTrue
                )
            }
        )
    }

    func activate() -> AXProbeChromiumAccessibilityActivationReport {
        AXProbeChromiumAccessibilityActivationReport(
            attributeReports: Self.attributeNames.map { attributeName in
                let before = readBoolean(attributeName)
                let settable = readSettable(attributeName)
                let setError = setTrue(attributeName)
                let after = readBoolean(attributeName)
                return AXProbeChromiumAccessibilityAttributeReport(
                    attributeName: attributeName,
                    before: before,
                    settable: settable,
                    setError: setError,
                    after: after
                )
            }
        )
    }
}
