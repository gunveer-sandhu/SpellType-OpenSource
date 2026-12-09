import ApplicationServices
import CoreGraphics
import Foundation

public enum AXChildrenReadResult<Element> {
    case available([Element])
    case noValue
    case failure
}

public enum AXStringReadResult {
    case available(String)
    case noValue
    case failure
}

public enum AXIntReadResult {
    case available(Int)
    case noValue
    case failure
}

public enum AXBoolReadResult {
    case available(Bool)
    case noValue
    case failure
}

public protocol AXReading {
    associatedtype Element

    func children(of element: Element, timeout: Float) -> [Element]?
    func childCount(of element: Element, timeout: Float) -> Int?
    func children(
        of element: Element,
        in range: Range<Int>,
        timeout: Float
    ) -> [Element]?
    func childIndex(
        of child: Element,
        in parent: Element,
        timeout: Float
    ) -> Int?
    func childrenResult(
        of element: Element,
        timeout: Float
    ) -> AXChildrenReadResult<Element>
    func elementAttribute(_ attribute: String, from element: Element, timeout: Float) -> Element?
    func stringAttribute(_ attribute: String, from element: Element, timeout: Float) -> String?
    func stringAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXStringReadResult
    func stringListAttribute(_ attribute: String, from element: Element, timeout: Float) -> [String]?
    func intAttribute(_ attribute: String, from element: Element, timeout: Float) -> Int?
    func intAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXIntReadResult
    func boolAttribute(_ attribute: String, from element: Element, timeout: Float) -> Bool?
    func boolAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXBoolReadResult
    func isAttributeSettable(_ attribute: String, from element: Element, timeout: Float) -> Bool?
    func stableIdentity(of element: Element) -> String?
    func elementsEqual(_ lhs: Element, _ rhs: Element) -> Bool
    func frame(of element: Element, timeout: Float) -> CGRect?
    func textRangeAttribute(_ attribute: String, from element: Element, timeout: Float) -> CFRange?
    func rangeForLine(_ line: Int, from element: Element, timeout: Float) -> CFRange?
    func selectedTextMarkerRangeBounds(from element: Element, timeout: Float) -> CGRect?
    func boundsForTextRange(_ range: CFRange, from element: Element, timeout: Float) -> CGRect?
    func stringForTextRange(
        _ range: CFRange,
        from element: Element,
        timeout: Float
    ) -> String?
    func attributedString(for range: CFRange, from element: Element, timeout: Float) -> NSAttributedString?
    func fontDictionary(from element: Element, timeout: Float) -> NSDictionary?
}

public extension AXReading {
    func childCount(
        of element: Element,
        timeout: Float
    ) -> Int? {
        children(of: element, timeout: timeout)?.count
    }

    func children(
        of element: Element,
        in range: Range<Int>,
        timeout: Float
    ) -> [Element]? {
        guard range.lowerBound >= 0,
              range.lowerBound <= range.upperBound,
              let children = children(
                  of: element,
                  timeout: timeout
              ),
              range.upperBound <= children.count else {
            return nil
        }
        return Array(children[range])
    }

    func childIndex(
        of child: Element,
        in parent: Element,
        timeout: Float
    ) -> Int? {
        children(of: parent, timeout: timeout)?
            .firstIndex(where: {
                elementsEqual($0, child)
            })
    }

    func childrenResult(
        of element: Element,
        timeout: Float
    ) -> AXChildrenReadResult<Element> {
        guard let children = children(of: element, timeout: timeout) else {
            return .noValue
        }
        return .available(children)
    }

    func stableIdentity(of element: Element) -> String? { nil }

    func stringAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXStringReadResult {
        guard let value = stringAttribute(
            attribute,
            from: element,
            timeout: timeout
        ) else {
            return .noValue
        }
        return .available(value)
    }

    func intAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXIntReadResult {
        guard let value = intAttribute(
            attribute,
            from: element,
            timeout: timeout
        ) else {
            return .noValue
        }
        return .available(value)
    }

    func boolAttributeResult(
        _ attribute: String,
        from element: Element,
        timeout: Float
    ) -> AXBoolReadResult {
        guard let value = boolAttribute(
            attribute,
            from: element,
            timeout: timeout
        ) else {
            return .noValue
        }
        return .available(value)
    }

    func elementsEqual(_ lhs: Element, _ rhs: Element) -> Bool {
        guard let lhsIdentity = stableIdentity(of: lhs),
              let rhsIdentity = stableIdentity(of: rhs) else {
            return false
        }
        return lhsIdentity == rhsIdentity
    }

    func stringForTextRange(
        _ range: CFRange,
        from element: Element,
        timeout: Float
    ) -> String? {
        attributedString(
            for: range,
            from: element,
            timeout: timeout
        )?.string
    }
}

public struct LiveAXReader: AXReading {
    public typealias Element = AXUIElement

    public init() {}

    public func children(of element: AXUIElement, timeout: Float) -> [AXUIElement]? {
        guard case .available(let children) = childrenResult(
            of: element,
            timeout: timeout
        ) else {
            return nil
        }
        return children
    }

    public func childCount(
        of element: AXUIElement,
        timeout: Float
    ) -> Int? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var count = 0
        guard AXUIElementGetAttributeValueCount(
                  element,
                  kAXChildrenAttribute as CFString,
                  &count
              ) == .success,
              count >= 0 else {
            return nil
        }
        return count
    }

    public func children(
        of element: AXUIElement,
        in range: Range<Int>,
        timeout: Float
    ) -> [AXUIElement]? {
        guard range.lowerBound >= 0,
              range.lowerBound <= range.upperBound else {
            return nil
        }
        if range.isEmpty {
            return []
        }
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFArray?
        guard AXUIElementCopyAttributeValues(
                  element,
                  kAXChildrenAttribute as CFString,
                  range.lowerBound,
                  range.count,
                  &value
              ) == .success,
              let value,
              let children = value as? [AXUIElement],
              children.count == range.count else {
            return nil
        }
        return children
    }

    public func childIndex(
        of child: AXUIElement,
        in parent: AXUIElement,
        timeout: Float
    ) -> Int? {
        AXUIElementSetMessagingTimeout(parent, timeout)
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                  parent,
                  "AXIndexForChildUIElement" as CFString,
                  child,
                  &value
              ) == .success,
              let number = value as? NSNumber else {
            return nil
        }
        let index = number.intValue
        return index >= 0 ? index : nil
    }

    public func childrenResult(
        of element: AXUIElement,
        timeout: Float
    ) -> AXChildrenReadResult<AXUIElement> {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        switch result {
        case .success:
            guard let children = value as? [AXUIElement] else {
                return .failure
            }
            return .available(children)
        case .noValue, .attributeUnsupported:
            return .noValue
        default:
            return .failure
        }
    }

    public func elementAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    public func stringAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> String? {
        guard case .available(let value) = stringAttributeResult(
            attribute,
            from: element,
            timeout: timeout
        ) else {
            return nil
        }
        return value
    }

    public func stringAttributeResult(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> AXStringReadResult {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        switch result {
        case .success:
            if let url = value as? URL {
                return .available(url.absoluteString)
            }
            guard let string = value as? String else {
                return .failure
            }
            return .available(string)
        case .noValue, .attributeUnsupported:
            return .noValue
        default:
            return .failure
        }
    }

    public func stringListAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> [String]? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success else { return nil }
        if let strings = value as? [String] {
            return strings
        }
        if let string = value as? String {
            return [string]
        }
        return nil
    }

    public func intAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> Int? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let string = value as? String {
            return Int(string)
        }
        return nil
    }

    public func intAttributeResult(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> AXIntReadResult {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        )
        switch result {
        case .success:
            guard let value else { return .failure }
            if let number = value as? NSNumber {
                return .available(number.intValue)
            }
            if let string = value as? String,
               let integer = Int(string) {
                return .available(integer)
            }
            return .failure
        case .noValue, .attributeUnsupported:
            return .noValue
        default:
            return .failure
        }
    }

    public func boolAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> Bool? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        if let bool = value as? Bool {
            return bool
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    public func boolAttributeResult(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> AXBoolReadResult {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &value
        )
        switch result {
        case .success:
            guard let value else { return .failure }
            if let bool = value as? Bool {
                return .available(bool)
            }
            if let number = value as? NSNumber {
                return .available(number.boolValue)
            }
            return .failure
        case .noValue, .attributeUnsupported:
            return .noValue
        default:
            return .failure
        }
    }

    public func isAttributeSettable(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> Bool? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var isSettable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(
            element,
            attribute as CFString,
            &isSettable
        )
        guard result == .success else { return nil }
        return isSettable.boolValue
    }

    public func stableIdentity(of element: AXUIElement) -> String? {
        String(CFHash(element), radix: 16)
    }

    public func elementsEqual(_ lhs: AXUIElement, _ rhs: AXUIElement) -> Bool {
        CFEqual(lhs, rhs)
    }

    public func frame(of element: AXUIElement, timeout: Float) -> CGRect? {
        guard let positionValue = axValueAttribute(kAXPositionAttribute, from: element, timeout: timeout),
              let sizeValue = axValueAttribute(kAXSizeAttribute, from: element, timeout: timeout) else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: position, size: size)
    }

    public func textRangeAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> CFRange? {
        guard let value = axValueAttribute(attribute, from: element, timeout: timeout) else {
            return nil
        }

        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(value, .cfRange, &range),
              range.location >= 0,
              range.length >= 0 else {
            return nil
        }
        return range
    }

    public func rangeForLine(
        _ line: Int,
        from element: AXUIElement,
        timeout: Float
    ) -> CFRange? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXRangeForLineParameterizedAttribute as CFString,
            NSNumber(value: line),
            &value
        )
        guard result == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }

        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue((value as! AXValue), .cfRange, &range),
              range.location >= 0,
              range.length >= 0 else {
            return nil
        }
        return range
    }

    public func selectedTextMarkerRangeBounds(from element: AXUIElement, timeout: Float) -> CGRect? {
        guard let markerRange = textMarkerRangeAttribute(
            kAXSelectedTextMarkerRangeAttribute as String,
            from: element,
            timeout: timeout
        ) else {
            return nil
        }

        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForTextMarkerRangeParameterizedAttribute as CFString,
            markerRange,
            &value
        )
        guard result == .success, let value else { return nil }

        if let rectValue = value as? NSValue {
            return rectValue.rectValue
        }

        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue((value as! AXValue), .cgRect, &rect) else { return nil }
        return rect
    }

    public func boundsForTextRange(
        _ range: CFRange,
        from element: AXUIElement,
        timeout: Float
    ) -> CGRect? {
        var mutableRange = range
        guard let rangeValue = AXValueCreate(.cfRange, &mutableRange) else { return nil }

        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &value
        )
        guard result == .success, let value else { return nil }

        if let rectValue = value as? NSValue {
            return rectValue.rectValue
        }

        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue((value as! AXValue), .cgRect, &rect) else { return nil }
        return rect
    }

    public func stringForTextRange(
        _ range: CFRange,
        from element: AXUIElement,
        timeout: Float
    ) -> String? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var parameter = range
        guard let rangeValue = AXValueCreate(
                  .cfRange,
                  &parameter
              ) else {
            return nil
        }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                  element,
                  kAXStringForRangeParameterizedAttribute
                      as CFString,
                  rangeValue,
                  &value
              ) == .success else {
            return nil
        }
        return value as? String
    }

    public func attributedString(
        for range: CFRange,
        from element: AXUIElement,
        timeout: Float
    ) -> NSAttributedString? {
        var mutableRange = range
        guard let rangeValue = AXValueCreate(.cfRange, &mutableRange) else { return nil }

        AXUIElementSetMessagingTimeout(element, timeout)
        var attributedValue: AnyObject?
        let result = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXAttributedStringForRangeParameterizedAttribute as CFString,
            rangeValue,
            &attributedValue
        )
        guard result == .success else { return nil }
        return attributedValue as? NSAttributedString
    }

    public func fontDictionary(
        from element: AXUIElement,
        timeout: Float
    ) -> NSDictionary? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var fontValue: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, "AXFont" as CFString, &fontValue)
        guard result == .success else { return nil }
        return fontValue as? NSDictionary
    }

    private func textMarkerRangeAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> AnyObject? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        guard CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
        return value
    }

    private func axValueAttribute(
        _ attribute: String,
        from element: AXUIElement,
        timeout: Float
    ) -> AXValue? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: AnyObject?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }
}

public extension AXReading {
    func rangeForLine(_ line: Int, from element: Element, timeout: Float) -> CFRange? {
        _ = line
        _ = element
        _ = timeout
        return nil
    }

    func isAttributeSettable(_ attribute: String, from element: Element, timeout: Float) -> Bool? {
        _ = attribute
        _ = element
        _ = timeout
        return nil
    }

    func intAttribute(_ attribute: String, from element: Element, timeout: Float) -> Int? {
        _ = attribute
        _ = element
        _ = timeout
        return nil
    }
}
