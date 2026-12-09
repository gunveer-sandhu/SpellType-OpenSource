import ApplicationServices
import Foundation

@_spi(Validation)
public protocol CodexCaretPositioning {
    func moveCaretToDraftEnd(
        element: AXUIElement,
        draft: String
    ) -> Bool
}

@_spi(Validation)
public struct CodexNativeMacCaretPositioner: CodexCaretPositioning {
    public init() {}

    public func moveCaretToDraftEnd(
        element: AXUIElement,
        draft: String
    ) -> Bool {
        var range = CFRange(location: draft.utf16.count, length: 0)
        guard let value = AXValueCreate(.cfRange, &range) else {
            return false
        }
        AXUIElementSetMessagingTimeout(element, CodexExtractionDefaults.axGeometryTimeout)
        return AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            value
        ) == .success
    }
}
