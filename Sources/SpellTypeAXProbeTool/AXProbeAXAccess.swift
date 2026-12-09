import AppKit
import ApplicationServices
import Foundation

/// AX elements use `CFHash` only to select a bucket. `CFEqual` is the identity
/// decision: Chromium can expose different elements with the same hash.
struct AXProbeElementIdentitySet {
    private var elementsByHash: [String: [AXUIElement]] = [:]
    private(set) var count = 0

    func contains(_ element: AXUIElement) -> Bool {
        elementsByHash[AXProbeArchive.elementKey(element)]?
            .contains(where: { CFEqual($0, element) }) == true
    }

    @discardableResult
    mutating func insert(_ element: AXUIElement) -> Bool {
        let key = AXProbeArchive.elementKey(element)
        if elementsByHash[key]?.contains(where: { CFEqual($0, element) }) == true {
            return false
        }
        elementsByHash[key, default: []].append(element)
        count += 1
        return true
    }
}

struct AXProbeElementIdentityMap<Value> {
    private struct Entry {
        let element: AXUIElement
        let value: Value
    }

    private var entriesByHash: [String: [Entry]] = [:]

    func value(for element: AXUIElement) -> Value? {
        entriesByHash[AXProbeArchive.elementKey(element)]?
            .first(where: { CFEqual($0.element, element) })?
            .value
    }

    mutating func setValue(_ value: Value, for element: AXUIElement) {
        let key = AXProbeArchive.elementKey(element)
        if let index = entriesByHash[key]?.firstIndex(where: {
            CFEqual($0.element, element)
        }) {
            entriesByHash[key]?[index] = Entry(element: element, value: value)
            return
        }
        entriesByHash[key, default: []].append(
            Entry(element: element, value: value)
        )
    }
}

extension AXProbeArchive {
    static func nodeSummary(for element: AXUIElement) -> NodeSummary {
        NodeSummary(
            role: stringAttribute(element, kAXRoleAttribute as String),
            subrole: stringAttribute(element, kAXSubroleAttribute as String),
            identifier: stringAttribute(element, kAXIdentifierAttribute as String),
            domIdentifier: stringAttribute(element, "AXDOMIdentifier"),
            title: stringAttribute(element, kAXTitleAttribute as String),
            description: stringAttribute(element, kAXDescriptionAttribute as String),
            valueText: stringValueAttribute(element, kAXValueAttribute as String).map(summaryText),
            frame: frame(of: element)
        )
    }

    static func appVersion(for app: NSRunningApplication?) -> String? {
        guard let bundleURL = app?.bundleURL else { return nil }
        return AXProbeInstalledApplicationVersion.version(bundleURL: bundleURL)
    }

    static func elementKey(_ element: AXUIElement) -> String {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return "\(pid):\(CFHash(element))"
    }

    static func elementsEqual(
        _ lhs: AXUIElement,
        _ rhs: AXUIElement
    ) -> Bool {
        CFEqual(lhs, rhs)
    }

    static func pid(for element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return nil }
        return pid
    }

    static func attributeNames(_ element: AXUIElement) -> [String] {
        var rawNames: CFArray?
        guard AXUIElementCopyAttributeNames(element, &rawNames) == .success,
              let rawNames else { return [] }
        return (rawNames as NSArray).compactMap { $0 as? String }.sorted()
    }

    static func parameterizedAttributeNames(_ element: AXUIElement) -> [String] {
        var rawNames: CFArray?
        guard AXUIElementCopyParameterizedAttributeNames(element, &rawNames) == .success,
              let rawNames else { return [] }
        return (rawNames as NSArray).compactMap { $0 as? String }.sorted()
    }

    static func actionNames(_ element: AXUIElement) -> [String] {
        var rawNames: CFArray?
        guard AXUIElementCopyActionNames(element, &rawNames) == .success,
              let rawNames else { return [] }
        return (rawNames as NSArray).compactMap { $0 as? String }.sorted()
    }

    static func attributeValue(_ element: AXUIElement, _ name: String) -> AXCallResult<AnyObject?> {
        var value: AnyObject?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard status == .success else { return .failure(AXCallError(status)) }
        return .success(value)
    }

    static func attributeObject(_ element: AXUIElement, _ name: String) -> AnyObject? {
        guard case .success(let value) = attributeValue(element, name) else { return nil }
        return value
    }

    static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attributeObject(element, name),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    static func elementArrayAttribute(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        guard let value = attributeObject(element, name) else { return [] }
        return elements(from: value)
    }

    static func childElementReferences(_ element: AXUIElement, limit: Int) -> [AXChildReference] {
        let upwardAttributes = Set([
            kAXParentAttribute as String,
            kAXWindowAttribute as String,
            kAXTopLevelUIElementAttribute as String,
            kAXFocusedUIElementAttribute as String,
            kAXFocusedWindowAttribute as String,
            "AXServesAsTitleForUIElements",
            "AXLinkedUIElements",
        ])
        let prioritized = [
            kAXChildrenAttribute as String,
            "AXVisibleChildren",
            "AXRows",
            "AXColumns",
            "AXContents",
            "AXSections",
        ]
        let names = prioritized + attributeNames(element).filter { !prioritized.contains($0) }
        var output: [AXChildReference] = []
        var seen = AXProbeElementIdentitySet()
        for name in names where !upwardAttributes.contains(name) {
            guard let value = attributeObject(element, name) else { continue }
            let directElements: [AXUIElement]
            if CFGetTypeID(value) == AXUIElementGetTypeID() {
                directElements = [unsafeDowncast(value, to: AXUIElement.self)]
            } else {
                directElements = elements(from: value)
            }
            for (index, child) in directElements.enumerated() {
                guard seen.insert(child) else { continue }
                output.append(AXChildReference(element: child, sourceAttribute: name, sourceIndex: index))
                if output.count >= limit { return output }
            }
        }
        return output
    }

    static func elements(from value: AnyObject) -> [AXUIElement] {
        guard let array = value as? NSArray else { return [] }
        return array.compactMap { item in
            let object = item as AnyObject
            guard CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(object, to: AXUIElement.self)
        }
    }

    static func stringAttribute(_ element: AXUIElement, _ name: String) -> String? {
        guard let value = attributeObject(element, name) else { return nil }
        return string(from: value)
    }

    static func stringValueAttribute(_ element: AXUIElement, _ name: String) -> String? {
        guard let value = attributeObject(element, name) else { return nil }
        if let string = value as? String { return string }
        if let attributed = value as? NSAttributedString { return attributed.string }
        return nil
    }

    static func intAttribute(_ element: AXUIElement, _ name: String) -> Int? {
        guard let value = attributeObject(element, name) else { return nil }
        return (value as? NSNumber)?.intValue
    }

    static func cfRangeAttribute(_ element: AXUIElement, _ name: String) -> CFRange? {
        guard let value = attributeObject(element, name),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cfRange else { return nil }
        var range = CFRange(location: 0, length: 0)
        guard AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        return range
    }

    static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success else {
            return false
        }
        return settable.boolValue
    }

    static func frame(of element: AXUIElement) -> Rect? {
        if let value = attributeObject(element, "AXFrame"),
           let rect = rect(from: value) {
            return rect
        }
        guard let positionValue = attributeObject(element, kAXPositionAttribute as String),
              let sizeValue = attributeObject(element, kAXSizeAttribute as String),
              let point = point(from: positionValue),
              let size = size(from: sizeValue) else { return nil }
        return Rect(x: point.x, y: point.y, width: size.width, height: size.height)
    }

    static func parameterizedAttributeValue(
        _ element: AXUIElement,
        name: String,
        parameter: AnyObject
    ) -> AXCallResult<AnyObject?> {
        var value: AnyObject?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            name as CFString,
            parameter,
            &value
        )
        guard status == .success else { return .failure(AXCallError(status)) }
        return .success(value)
    }

    static func boundsForRange(_ element: AXUIElement, _ range: CFRange) -> AXCallResult<Rect?> {
        guard let parameter = axValue(for: range) else { return .failure(AXCallError(.failure)) }
        return parameterizedAttributeValue(
            element,
            name: kAXBoundsForRangeParameterizedAttribute as String,
            parameter: parameter
        ).map { rect(from: $0) }
    }

    static func rangeForLine(_ element: AXUIElement, _ line: Int) -> AXCallResult<CFRange> {
        parameterizedAttributeValue(
            element,
            name: kAXRangeForLineParameterizedAttribute as String,
            parameter: NSNumber(value: line)
        ).flatMap { value in
            guard let value,
                  CFGetTypeID(value) == AXValueGetTypeID() else {
                return .failure(AXCallError(.failure))
            }
            let axValue = unsafeDowncast(value, to: AXValue.self)
            guard AXValueGetType(axValue) == .cfRange else {
                return .failure(AXCallError(.failure))
            }
            var range = CFRange(location: 0, length: 0)
            guard AXValueGetValue(axValue, .cfRange, &range) else {
                return .failure(AXCallError(.failure))
            }
            return .success(range)
        }
    }

    static func axValue(for range: CFRange) -> AXValue? {
        var mutable = range
        return AXValueCreate(.cfRange, &mutable)
    }

    static func rect(from value: AnyObject?) -> Rect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgRect else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(axValue, .cgRect, &rect) else { return nil }
        return Rect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }

    static func point(from value: AnyObject?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        guard AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
        return point
    }

    static func size(from value: AnyObject?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        guard AXValueGetValue(axValue, .cgSize, &size) else { return nil }
        return size
    }

    static func formatValue(_ value: AnyObject?) -> (kind: String, text: String) {
        guard let value else { return ("nil", "nil") }
        if let string = value as? String { return ("String", string) }
        if let attributed = value as? NSAttributedString {
            guard attributed.length > 0 else {
                return ("NSAttributedString", attributed.string)
            }
            let attributes = attributed.attributes(
                at: 0,
                effectiveRange: nil
            ).map { key, attributeValue in
                "\(key.rawValue)=\(String(describing: attributeValue))"
            }.sorted().joined(separator: ", ")
            return (
                "NSAttributedString",
                "\(attributed.string) attributes={\(attributes)}"
            )
        }
        if let number = value as? NSNumber { return ("Number", number.stringValue) }
        if let date = value as? Date { return ("Date", ISO8601DateFormatter().string(from: date)) }
        if CFGetTypeID(value) == AXValueGetTypeID() {
            return formatAXValue(unsafeDowncast(value, to: AXValue.self))
        }
        if CFGetTypeID(value) == AXUIElementGetTypeID() {
            let element = unsafeDowncast(value, to: AXUIElement.self)
            let summary = nodeSummary(for: element)
            return ("AXUIElement", "role=\(summary.role ?? "nil") title=\(summary.title ?? "nil") id=\(summary.identifier ?? "nil")")
        }
        if let array = value as? NSArray {
            let parts = array.map { item -> String in
                let object = item as AnyObject
                if CFGetTypeID(object) == AXUIElementGetTypeID() {
                    let element = unsafeDowncast(object, to: AXUIElement.self)
                    let summary = nodeSummary(for: element)
                    return "AXUIElement(role=\(summary.role ?? "nil"), title=\(summary.title ?? "nil"))"
                }
                return String(describing: item)
            }
            return ("Array(count:\(array.count))", "[\(parts.joined(separator: ", "))]")
        }
        if let dict = value as? NSDictionary {
            let parts = dict.map { key, value in "\(key): \(value)" }.sorted()
            return ("Dictionary", "{\(parts.joined(separator: ", "))}")
        }
        return (String(describing: type(of: value)), String(describing: value))
    }

    static func formatAXValue(_ value: AXValue) -> (kind: String, text: String) {
        switch AXValueGetType(value) {
        case .cgPoint:
            var point = CGPoint.zero
            AXValueGetValue(value, .cgPoint, &point)
            return ("CGPoint", "x:\(point.x),y:\(point.y)")
        case .cgSize:
            var size = CGSize.zero
            AXValueGetValue(value, .cgSize, &size)
            return ("CGSize", "width:\(size.width),height:\(size.height)")
        case .cgRect:
            var rect = CGRect.zero
            AXValueGetValue(value, .cgRect, &rect)
            return ("CGRect", "x:\(rect.origin.x),y:\(rect.origin.y),width:\(rect.width),height:\(rect.height)")
        case .cfRange:
            var range = CFRange(location: 0, length: 0)
            AXValueGetValue(value, .cfRange, &range)
            return ("CFRange", rangeDescription(range))
        case .axError:
            var error = AXError.success
            AXValueGetValue(value, .axError, &error)
            return ("AXError", statusDescription(error))
        default:
            return ("AXValue", String(describing: value))
        }
    }

    static func string(from value: AnyObject) -> String? {
        if let string = value as? String { return string }
        if let attributed = value as? NSAttributedString { return attributed.string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func summaryText(_ text: String) -> String {
        text.count > 500 ? "\(text.prefix(500))" : text
    }

    static func rangeDescription(_ range: CFRange) -> String {
        "loc:\(range.location),len:\(range.length)"
    }

    static func statusDescription(_ error: AXError) -> String {
        switch error {
        case .success: return "success"
        case .failure: return "failure"
        case .illegalArgument: return "illegalArgument"
        case .invalidUIElement: return "invalidUIElement"
        case .invalidUIElementObserver: return "invalidUIElementObserver"
        case .cannotComplete: return "cannotComplete"
        case .attributeUnsupported: return "attributeUnsupported"
        case .actionUnsupported: return "actionUnsupported"
        case .notificationUnsupported: return "notificationUnsupported"
        case .notImplemented: return "notImplemented"
        case .notificationAlreadyRegistered: return "notificationAlreadyRegistered"
        case .notificationNotRegistered: return "notificationNotRegistered"
        case .apiDisabled: return "apiDisabled"
        case .noValue: return "noValue"
        case .parameterizedAttributeUnsupported: return "parameterizedAttributeUnsupported"
        case .notEnoughPrecision: return "notEnoughPrecision"
        @unknown default: return "AXError(\(error.rawValue))"
        }
    }

    static func statusDescription(_ error: AXCallError) -> String {
        statusDescription(error.error)
    }
}
