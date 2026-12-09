import ApplicationServices
import Foundation

public struct AXHostAccessibilityBridgeAttributeReport: Equatable, Sendable {
    public let attributeName: String
    public let beforeValue: Bool?
    public let beforeReadErrorCode: Int
    public let beforeReadErrorName: String
    public let isSettable: Bool?
    public let settableErrorCode: Int
    public let settableErrorName: String
    public let setErrorCode: Int?
    public let setErrorName: String?
    public let afterValue: Bool?
    public let afterReadErrorCode: Int
    public let afterReadErrorName: String

    public init(
        attributeName: String,
        beforeValue: Bool?,
        beforeReadErrorCode: Int,
        beforeReadErrorName: String,
        isSettable: Bool?,
        settableErrorCode: Int,
        settableErrorName: String,
        setErrorCode: Int?,
        setErrorName: String?,
        afterValue: Bool?,
        afterReadErrorCode: Int,
        afterReadErrorName: String
    ) {
        self.attributeName = attributeName
        self.beforeValue = beforeValue
        self.beforeReadErrorCode = beforeReadErrorCode
        self.beforeReadErrorName = beforeReadErrorName
        self.isSettable = isSettable
        self.settableErrorCode = settableErrorCode
        self.settableErrorName = settableErrorName
        self.setErrorCode = setErrorCode
        self.setErrorName = setErrorName
        self.afterValue = afterValue
        self.afterReadErrorCode = afterReadErrorCode
        self.afterReadErrorName = afterReadErrorName
    }
}

public struct AXHostAccessibilityBridgeActivationReport: Equatable, Sendable {
    public let attributeReports: [AXHostAccessibilityBridgeAttributeReport]

    public init(attributeReports: [AXHostAccessibilityBridgeAttributeReport]) {
        self.attributeReports = attributeReports
    }

    public var isEnabled: Bool {
        attributeReports.contains {
            $0.attributeName == "AXEnhancedUserInterface"
                && ($0.beforeValue == true || $0.afterValue == true)
        }
    }

    /// True only when this activation changed Chromium from a disabled or
    /// unreadable enhanced-accessibility state to an enabled one. Callers can
    /// use this fact to discard AX elements captured from the old tree.
    public var didEnableEnhancedUserInterface: Bool {
        attributeReports.contains {
            $0.attributeName == "AXEnhancedUserInterface" &&
                $0.beforeValue != true &&
                $0.afterValue == true
        }
    }
}

/// Bounded activation proof for route discovery. OpenAI desktop routing needs
/// only Chromium's enhanced tree; it does not need the unsupported manual AX
/// attribute or a settable preflight before attempting the documented write.
public struct AXEnhancedUserInterfaceActivationReport: Equatable, Sendable {
    public let beforeValue: Bool?
    public let beforeReadErrorCode: Int
    public let setErrorCode: Int?
    public let afterValue: Bool?
    /// Nil when the initial read already proved the bridge enabled and no
    /// verification read was performed.
    public let afterReadErrorCode: Int?

    public init(
        beforeValue: Bool?,
        beforeReadErrorCode: Int,
        setErrorCode: Int?,
        afterValue: Bool?,
        afterReadErrorCode: Int?
    ) {
        self.beforeValue = beforeValue
        self.beforeReadErrorCode = beforeReadErrorCode
        self.setErrorCode = setErrorCode
        self.afterValue = afterValue
        self.afterReadErrorCode = afterReadErrorCode
    }

    public var isEnabled: Bool {
        beforeValue == true || afterValue == true
    }

    public var didEnable: Bool {
        beforeValue != true && afterValue == true
    }

    public var setWasAttempted: Bool {
        setErrorCode != nil
    }

    public var verificationReadWasAttempted: Bool {
        afterReadErrorCode != nil
    }
}

public struct LiveAXHostAccessibilityBridgeActivator {
    public init() {}

    /// Performs at most one short read, one activation write, and one short
    /// verification read. `activationTimeout` is therefore not multiplied by
    /// unrelated Chromium attributes or a settable query.
    public func ensureChromiumEnhancedUserInterface(
        on applicationElement: AXUIElement,
        readTimeout: Float = 0.05,
        activationTimeout: Float
    ) -> AXEnhancedUserInterfaceActivationReport {
        let attribute = "AXEnhancedUserInterface"
        let before = boolAttribute(
            attribute,
            from: applicationElement,
            timeout: readTimeout
        )
        guard before.value != true else {
            return AXEnhancedUserInterfaceActivationReport(
                beforeValue: before.value,
                beforeReadErrorCode: Int(before.error.rawValue),
                setErrorCode: nil,
                afterValue: nil,
                afterReadErrorCode: nil
            )
        }

        AXUIElementSetMessagingTimeout(
            applicationElement,
            activationTimeout
        )
        let setResult = AXUIElementSetAttributeValue(
            applicationElement,
            attribute as CFString,
            kCFBooleanTrue
        )
        let after = boolAttribute(
            attribute,
            from: applicationElement,
            timeout: readTimeout
        )
        return AXEnhancedUserInterfaceActivationReport(
            beforeValue: before.value,
            beforeReadErrorCode: Int(before.error.rawValue),
            setErrorCode: Int(setResult.rawValue),
            afterValue: after.value,
            afterReadErrorCode: Int(after.error.rawValue)
        )
    }

    public func activateChromiumAccessibility(
        on applicationElement: AXUIElement,
        timeout: Float = 0.05,
        forceSet: Bool = false
    ) -> AXHostAccessibilityBridgeActivationReport {
        let attributes = [
            "AXEnhancedUserInterface",
            "AXManualAccessibility",
        ]
        return AXHostAccessibilityBridgeActivationReport(
            attributeReports: attributes.map { attribute in
                activateBooleanAttribute(
                    attribute,
                    on: applicationElement,
                    timeout: timeout,
                    forceSet: forceSet
                )
            }
        )
    }

    private func activateBooleanAttribute(
        _ attribute: String,
        on element: AXUIElement,
        timeout: Float,
        forceSet: Bool
    ) -> AXHostAccessibilityBridgeAttributeReport {
        let before = boolAttribute(attribute, from: element, timeout: timeout)
        let settable = isAttributeSettable(attribute, on: element, timeout: timeout)
        let setResult: AXError?
        if before.value == true && !forceSet {
            setResult = nil
        } else {
            AXUIElementSetMessagingTimeout(element, timeout)
            setResult = AXUIElementSetAttributeValue(
                element,
                attribute as CFString,
                kCFBooleanTrue
            )
        }
        let after = boolAttribute(attribute, from: element, timeout: timeout)

        return AXHostAccessibilityBridgeAttributeReport(
            attributeName: attribute,
            beforeValue: before.value,
            beforeReadErrorCode: Int(before.error.rawValue),
            beforeReadErrorName: String(describing: before.error),
            isSettable: settable.value,
            settableErrorCode: Int(settable.error.rawValue),
            settableErrorName: String(describing: settable.error),
            setErrorCode: setResult.map { Int($0.rawValue) },
            setErrorName: setResult.map { String(describing: $0) },
            afterValue: after.value,
            afterReadErrorCode: Int(after.error.rawValue),
            afterReadErrorName: String(describing: after.error)
        )
    }

    private func boolAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> (value: Bool?, error: AXError) {
        AXUIElementSetMessagingTimeout(element, timeout)
        var rawValue: AnyObject?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &rawValue)
        guard error == .success, let rawValue else {
            return (nil, error)
        }
        if let boolValue = rawValue as? Bool {
            return (boolValue, error)
        }
        if let numberValue = rawValue as? NSNumber {
            return (numberValue.boolValue, error)
        }
        return (nil, error)
    }

    private func isAttributeSettable(
        _ attribute: String,
        on element: AXUIElement,
        timeout: Float
    ) -> (value: Bool?, error: AXError) {
        AXUIElementSetMessagingTimeout(element, timeout)
        var settable = DarwinBoolean(false)
        let error = AXUIElementIsAttributeSettable(
            element,
            attribute as CFString,
            &settable
        )
        guard error == .success else {
            return (nil, error)
        }
        return (settable.boolValue, error)
    }
}
