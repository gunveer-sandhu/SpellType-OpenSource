import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// Reusable live AX and physical-input operations for Codex scenario work.
///
/// Callers must prove the target surface before invoking mutating operations;
/// this type deliberately contains no scenario catalog or recovery policy.
enum AXCodexLiveAXDriver {
    /// Marks only the fixed, catalogued input emitted by this development
    /// exerciser. Recovery ownership monitoring rejects every other physical
    /// input source except SpellType's separately tagged replay/injection.
    static let controlledProbeEventUserData: Int64 =
        0x5354_4158_5052_4F42

    /// The only non-text keyboard keys the Codex exerciser may post.
    ///
    /// Return, Enter, and every submission shortcut are intentionally absent.
    enum FixedSafeKey: UInt16, Equatable {
        case selectAllLetter = 0
        case tab = 48
        case deleteBackward = 51
    }

    static func descendants(
        of root: AXUIElement,
        role: String,
        nodeBudget: Int
    ) -> [AXUIElement] {
        var queue = [root]
        var index = 0
        var seen = AXProbeElementIdentitySet()
        var matches: [AXUIElement] = []
        while index < queue.count,
              seen.count < nodeBudget {
            let element = queue[index]
            index += 1
            guard seen.insert(element) else { continue }
            if AXProbeArchive.stringAttribute(
                element,
                kAXRoleAttribute as String
            ) == role {
                matches.append(element)
            }
            queue.append(
                contentsOf:
                    AXProbeArchive.elementArrayAttribute(
                        element,
                        kAXChildrenAttribute as String
                    )
            )
        }
        return matches
    }

    static func ancestor(
        of element: AXUIElement,
        role: String,
        maxDepth: Int
    ) -> AXUIElement? {
        var current = element
        for _ in 0..<maxDepth {
            guard let parent =
                    AXProbeArchive.elementAttribute(
                        current,
                        kAXParentAttribute as String
                    ) else {
                return nil
            }
            if AXProbeArchive.stringAttribute(
                parent,
                kAXRoleAttribute as String
            ) == role {
                return parent
            }
            current = parent
        }
        return nil
    }

    static func hasAncestor(
        _ expectedAncestor: AXUIElement,
        from element: AXUIElement,
        maxDepth: Int
    ) -> Bool {
        var current = element
        for _ in 0..<maxDepth {
            guard let parent =
                    AXProbeArchive.elementAttribute(
                        current,
                        kAXParentAttribute as String
                    ) else {
                return false
            }
            if AXProbeArchive.elementsEqual(
                parent,
                expectedAncestor
            ) {
                return true
            }
            current = parent
        }
        return false
    }

    static func hasAncestorDOMClass(
        _ expectedClass: String,
        from element: AXUIElement,
        maxDepth: Int
    ) -> Bool {
        var current = element
        for _ in 0..<maxDepth {
            guard let parent =
                    AXProbeArchive.elementAttribute(
                        current,
                        kAXParentAttribute as String
                    ) else {
                return false
            }
            if stringArrayAttribute(
                parent,
                "AXDOMClassList"
            ).contains(expectedClass) {
                return true
            }
            current = parent
        }
        return false
    }

    static func hasAncestorDOMClasses(
        _ expectedClasses: Set<String>,
        from element: AXUIElement,
        maxDepth: Int
    ) -> Bool {
        var current = element
        for _ in 0..<maxDepth {
            guard let parent =
                    AXProbeArchive.elementAttribute(
                        current,
                        kAXParentAttribute as String
                    ) else {
                return false
            }
            let classes = Set(
                stringArrayAttribute(
                    parent,
                    "AXDOMClassList"
                )
            )
            if expectedClasses.isSubset(of: classes) {
                return true
            }
            current = parent
        }
        return false
    }

    static func dragTextSelection(
        from start: CGPoint,
        to end: CGPoint,
        expectedSelectedText: String,
        selectedTextBeforeMouseUp:
            () throws -> String
    ) throws -> String {
        guard let source = CGEventSource(
            stateID: .hidSystemState
        ) else {
            throw AXProbeToolError(
                "annotation authoring drag could not create a CGEvent source"
            )
        }
        guard let move = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: start,
            mouseButton: .left
        ), let down = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: start,
            mouseButton: .left
        ), let up = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: end,
            mouseButton: .left
        ) else {
            throw AXProbeToolError(
                "annotation authoring drag could not create pointer events"
            )
        }
        var postedMouseUp = false
        move.post(tap: .cghidEventTap)
        usleep(20_000)
        down.post(tap: .cghidEventTap)
        defer {
            if !postedMouseUp {
                up.post(tap: .cghidEventTap)
            }
        }
        usleep(20_000)
        for step in 1...12 {
            let fraction = CGFloat(step) / 12
            let point = CGPoint(
                x: start.x +
                    (end.x - start.x) * fraction,
                y: start.y +
                    (end.y - start.y) * fraction
            )
            guard let drag = CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseDragged,
                mouseCursorPosition: point,
                mouseButton: .left
            ) else {
                throw AXProbeToolError(
                    "annotation authoring drag could not create a drag event"
                )
            }
            drag.post(tap: .cghidEventTap)
            usleep(10_000)
        }
        var selectedTextResult:
            Result<String, Error>?
        for _ in 0..<5 {
            usleep(20_000)
            do {
                let selectedText =
                    try selectedTextBeforeMouseUp()
                selectedTextResult = .success(
                    selectedText
                )
                if selectedText ==
                    expectedSelectedText {
                    break
                }
            } catch {
                selectedTextResult = .failure(error)
            }
        }
        guard let selectedTextResult else {
            throw AXProbeToolError(
                "annotation authoring drag produced no pre-mouse-up selection proof"
            )
        }
        let selectedText =
            try selectedTextResult.get()
        guard selectedText == expectedSelectedText else {
            throw AXProbeToolError(
                "annotation authoring drag refused: pre-mouse-up "
                    + "AXStringForTextMarkerRange was "
                    + "\(String(reflecting: selectedText)), expected "
                    + "\(String(reflecting: expectedSelectedText))"
            )
        }
        up.post(tap: .cghidEventTap)
        postedMouseUp = true
        usleep(200_000)
        return selectedText
    }

    static func textSelectionDragEndpoints(
        for markerRange: AnyObject,
        in webArea: AXUIElement
    ) throws -> (start: CGPoint, end: CGPoint) {
        guard CFGetTypeID(markerRange) ==
                AXTextMarkerRangeGetTypeID() else {
            throw AXProbeToolError(
                "annotation authoring source has no text-marker range"
            )
        }
        let typedRange = unsafeDowncast(
            markerRange,
            to: AXTextMarkerRange.self
        )
        let startMarker =
            AXTextMarkerRangeCopyStartMarker(
                typedRange
            )
        let endMarker =
            AXTextMarkerRangeCopyEndMarker(typedRange)
        let nextMarker = try adjacentTextMarker(
            startMarker,
            attribute:
                "AXNextTextMarkerForTextMarker",
            in: webArea
        )
        let previousMarker = try adjacentTextMarker(
            endMarker,
            attribute:
                "AXPreviousTextMarkerForTextMarker",
            in: webArea
        )
        let firstCharacterRange =
            AXTextMarkerRangeCreate(
                kCFAllocatorDefault,
                startMarker,
                nextMarker
            )
        let lastCharacterRange =
            AXTextMarkerRangeCreate(
                kCFAllocatorDefault,
                previousMarker,
                endMarker
            )
        let firstBounds =
            try textMarkerRangeBounds(
                firstCharacterRange,
                in: webArea
            )
        let lastBounds =
            try textMarkerRangeBounds(
                lastCharacterRange,
                in: webArea
            )
        guard firstBounds.width > 0,
              firstBounds.height > 0,
              lastBounds.width > 0,
              lastBounds.height > 0 else {
            throw AXProbeToolError(
                "annotation authoring source character bounds are empty"
            )
        }
        let firstInset =
            min(1, firstBounds.width / 4)
        let lastInset =
            min(1, lastBounds.width / 4)
        return (
            CGPoint(
                x: firstBounds.x + firstInset,
                y: firstBounds.y +
                    firstBounds.height / 2
            ),
            CGPoint(
                x: lastBounds.x +
                    lastBounds.width - lastInset,
                y: lastBounds.y +
                    lastBounds.height / 2
            )
        )
    }

    static func terminalCharacterBounds(
        for element: AXUIElement,
        in webArea: AXUIElement
    ) throws -> Rect {
        let markerRange = try selectedTextMarkerRange(
            in: element
        )
        let typedRange = unsafeDowncast(
            markerRange,
            to: AXTextMarkerRange.self
        )
        let endMarker =
            AXTextMarkerRangeCopyEndMarker(typedRange)
        let previousMarker = try adjacentTextMarker(
            endMarker,
            attribute:
                "AXPreviousTextMarkerForTextMarker",
            in: webArea
        )
        let terminalRange =
            AXTextMarkerRangeCreate(
                kCFAllocatorDefault,
                previousMarker,
                endMarker
            )
        let bounds = try textMarkerRangeBounds(
            terminalRange,
            in: webArea
        )
        guard bounds.width > 0,
              bounds.height > 0 else {
            throw AXProbeToolError(
                "Codex composer terminal character has empty text-marker bounds"
            )
        }
        return bounds
    }

    static func terminalCharacterSelectionDragEndpoints(
        for element: AXUIElement,
        in webArea: AXUIElement
    ) throws -> (start: CGPoint, end: CGPoint) {
        let bounds = try terminalCharacterBounds(
            for: element,
            in: webArea
        )
        let centerY = bounds.y + bounds.height / 2
        return (
            start: CGPoint(
                x: bounds.x + bounds.width - min(1, bounds.width / 4),
                y: centerY
            ),
            end: CGPoint(
                x: bounds.x - 2,
                y: centerY
            )
        )
    }

    static func point(
        _ point: CGPoint,
        isInside frame: Rect
    ) -> Bool {
        point.x >= frame.x &&
            point.y >= frame.y &&
            point.x <= frame.x + frame.width &&
            point.y <= frame.y + frame.height
    }

    static func physicallyClick(
        frame: Rect,
        inside windowFrame: Rect,
        controlName: String
    ) throws {
        guard frame.width >= 20,
              frame.width <= 300,
              frame.height >= 16,
              frame.height <= 80,
              frame.x >= windowFrame.x,
              frame.y >= windowFrame.y,
              frame.x + frame.width <=
                windowFrame.x + windowFrame.width,
              frame.y + frame.height <=
                windowFrame.y + windowFrame.height,
              let source = CGEventSource(
                  stateID: .hidSystemState
              ) else {
            throw AXProbeToolError(
                "annotation authoring refused to physically click the proven "
                    + "\(controlName) control because its focused-window "
                    + "geometry or event source was invalid"
            )
        }
        let point = CGPoint(
            x: frame.x + frame.width / 2,
            y: frame.y + frame.height / 2
        )
        guard let move = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        ), let down = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: point,
            mouseButton: .left
        ), let up = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseUp,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            throw AXProbeToolError(
                "annotation authoring could not create the proven "
                    + "\(controlName) pointer events"
            )
        }
        var postedMouseUp = false
        move.post(tap: .cghidEventTap)
        usleep(20_000)
        down.post(tap: .cghidEventTap)
        defer {
            if !postedMouseUp {
                up.post(tap: .cghidEventTap)
            }
        }
        usleep(20_000)
        up.post(tap: .cghidEventTap)
        postedMouseUp = true
        usleep(50_000)
    }

    static func physicallyTypePlainText(
        _ text: String
    ) throws {
        guard !text.isEmpty,
              !text.contains(where: \.isNewline),
              !text.contains("\t"),
              let source = CGEventSource(
                  stateID: .hidSystemState
              ) else {
            throw AXProbeToolError(
                "controlled Codex input refused to type a non-plain or empty "
                    + "controlled prefix"
            )
        }
        source.localEventsSuppressionInterval = 0
        for character in text {
            var utf16 =
                Array(String(character).utf16)
            guard !utf16.isEmpty,
                  let down = CGEvent(
                      keyboardEventSource: source,
                      virtualKey: 0,
                      keyDown: true
                  ),
                  let up = CGEvent(
                      keyboardEventSource: source,
                      virtualKey: 0,
                      keyDown: false
                  ) else {
                throw AXProbeToolError(
                    "controlled Codex input could not create keyboard "
                        + "events"
                )
            }
            down.keyboardSetUnicodeString(
                stringLength: utf16.count,
                unicodeString: &utf16
            )
            up.keyboardSetUnicodeString(
                stringLength: utf16.count,
                unicodeString: &utf16
            )
            // A prior synthetic shortcut must never leak its modifier state
            // into a controlled plain-text event sourced from HID state.
            down.flags = []
            up.flags = []
            markAsControlledProbeInput(down)
            markAsControlledProbeInput(up)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(25_000)
        }
    }

    static func physicallyTypePlainTextAsOneEvent(
        _ text: String
    ) throws {
        var utf16 = Array(text.utf16)
        guard !utf16.isEmpty,
              utf16.count <= 64,
              !text.contains(where: \.isNewline),
              !text.contains("\t"),
              !text.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0)
              }),
              let source = CGEventSource(
                  stateID: .hidSystemState
              ),
              let down = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: 0,
                  keyDown: true
              ),
              let up = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: 0,
                  keyDown: false
              ) else {
            throw AXProbeToolError(
                "controlled Codex input refused a non-plain, empty, or "
                    + "oversized fixed prefix"
            )
        }
        source.localEventsSuppressionInterval = 0
        down.keyboardSetUnicodeString(
            stringLength: utf16.count,
            unicodeString: &utf16
        )
        up.keyboardSetUnicodeString(
            stringLength: utf16.count,
            unicodeString: &utf16
        )
        // Keep this fixed text event independent of any synthetic modifier
        // lifecycle that preceded it.
        down.flags = []
        up.flags = []
        markAsControlledProbeInput(down)
        markAsControlledProbeInput(up)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    static func physicallyPostKeyTap(
        _ key: FixedSafeKey
    ) throws {
        let events = try fixedKeyEvents(
            key,
            keyDown: true,
            isAutorepeat: false
        )
        events.down.post(tap: .cghidEventTap)
        events.up.post(tap: .cghidEventTap)
    }

    static func physicallyPostKeyDown(
        _ key: FixedSafeKey,
        isAutorepeat: Bool
    ) throws {
        let events = try fixedKeyEvents(
            key,
            keyDown: true,
            isAutorepeat: isAutorepeat
        )
        events.down.post(tap: .cghidEventTap)
    }

    static func physicallyPostKeyUp(
        _ key: FixedSafeKey
    ) throws {
        let events = try fixedKeyEvents(
            key,
            keyDown: false,
            isAutorepeat: false
        )
        events.up.post(tap: .cghidEventTap)
    }

    static func physicallyPostCommandSelectAll() throws {
        guard let source = CGEventSource(
                  stateID: .hidSystemState
              ),
              let commandDown = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: 55,
                  keyDown: true
              ),
              let selectAllDown = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: FixedSafeKey.selectAllLetter.rawValue,
                  keyDown: true
              ),
              let selectAllUp = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: FixedSafeKey.selectAllLetter.rawValue,
                  keyDown: false
              ),
              let commandUp = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: 55,
                  keyDown: false
              ) else {
            throw AXProbeToolError(
                "controlled Codex input could not create the fixed "
                    + "Command-A lifecycle"
            )
        }
        source.localEventsSuppressionInterval = 0
        commandDown.flags = .maskCommand
        selectAllDown.flags = .maskCommand
        selectAllUp.flags = .maskCommand
        commandUp.flags = []
        for event in [
            commandDown,
            selectAllDown,
            selectAllUp,
            commandUp,
        ] {
            markAsControlledProbeInput(event)
        }

        var commandWasReleased = false
        commandDown.post(tap: .cghidEventTap)
        defer {
            if !commandWasReleased {
                commandUp.post(tap: .cghidEventTap)
            }
        }
        selectAllDown.post(tap: .cghidEventTap)
        selectAllUp.post(tap: .cghidEventTap)
        commandUp.post(tap: .cghidEventTap)
        commandWasReleased = true
    }

    static func selectedTextMarkerRange(
        in element: AXUIElement
    ) throws -> AnyObject {
        guard let markerRange =
                AXProbeArchive.attributeObject(
                    element,
                    "AXSelectedTextMarkerRange"
                ),
              CFGetTypeID(markerRange) ==
                AXTextMarkerRangeGetTypeID() else {
            throw AXProbeToolError(
                "AXSelectedTextMarkerRange returned no text-marker range"
            )
        }
        return markerRange
    }

    static func textMarkerRange(
        for element: AXUIElement,
        in webArea: AXUIElement
    ) throws -> AnyObject {
        switch AXProbeArchive
            .parameterizedAttributeValue(
                webArea,
                name:
                    "AXTextMarkerRangeForUIElement",
                parameter: element
            ) {
        case .success(let value):
            guard let value,
                  CFGetTypeID(value) ==
                    AXTextMarkerRangeGetTypeID() else {
                throw AXProbeToolError(
                    "AXTextMarkerRangeForUIElement returned no text-marker range"
                )
            }
            return value
        case .failure(let error):
            throw AXProbeToolError(
                "AXTextMarkerRangeForUIElement failed: "
                    + AXProbeArchive
                        .statusDescription(error)
            )
        }
    }

    static func string(
        forTextMarkerRange markerRange: AnyObject,
        in webArea: AXUIElement
    ) throws -> String {
        switch AXProbeArchive
            .parameterizedAttributeValue(
                webArea,
                name: "AXStringForTextMarkerRange",
                parameter: markerRange
            ) {
        case .success(let value):
            guard let value,
                  let string =
                    AXProbeArchive.string(
                        from: value
                    ) else {
                throw AXProbeToolError(
                    "AXStringForTextMarkerRange returned no string"
                )
            }
            return string
        case .failure(let error):
            throw AXProbeToolError(
                "AXStringForTextMarkerRange failed: "
                    + AXProbeArchive
                        .statusDescription(error)
            )
        }
    }

    static func stringArrayAttribute(
        _ element: AXUIElement,
        _ name: String
    ) -> [String] {
        guard let value =
                AXProbeArchive.attributeObject(
                    element,
                    name
                ) else {
            return []
        }
        if let strings = value as? [String] {
            return strings
        }
        if let array = value as? NSArray {
            return array.compactMap {
                $0 as? String
            }
        }
        return []
    }

    static func boolAttribute(
        _ element: AXUIElement,
        _ name: String
    ) -> Bool? {
        (
            AXProbeArchive.attributeObject(
                element,
                name
            ) as? NSNumber
        )?.boolValue
    }

    static func requiredStringValue(
        _ element: AXUIElement,
        _ attribute: String
    ) throws -> String {
        guard let value =
                AXProbeArchive.stringValueAttribute(
                    element,
                    attribute
                ) else {
            throw AXProbeToolError(
                "\(attribute) is unavailable or not string-valued"
            )
        }
        return value
    }

    static func requestSelectedTextRange(
        _ selection: CFRange,
        controlledUTF16Length: Int,
        composer: AXUIElement
    ) throws {
        guard selection.location >= 0,
              selection.length >= 0,
              selection.location + selection.length <=
                controlledUTF16Length,
              let rangeValue =
                AXProbeArchive.axValue(
                    for: selection
                ) else {
            throw AXProbeToolError(
                "selection refused: catalogued UTF-16 range is out of bounds"
            )
        }
        guard AXProbeArchive.isSettable(
            composer,
            kAXSelectedTextRangeAttribute as String
        ) else {
            throw AXProbeToolError(
                "selection refused: AXSelectedTextRange is not settable"
            )
        }
        let status = AXUIElementSetAttributeValue(
            composer,
            kAXSelectedTextRangeAttribute as CFString,
            rangeValue
        )
        guard status == .success else {
            throw AXProbeToolError(
                "failed to request catalogued Codex AXSelectedTextRange: "
                    + AXProbeArchive
                        .statusDescription(status)
            )
        }
    }

    private static func adjacentTextMarker(
        _ marker: AXTextMarker,
        attribute: String,
        in webArea: AXUIElement
    ) throws -> AXTextMarker {
        switch AXProbeArchive
            .parameterizedAttributeValue(
                webArea,
                name: attribute,
                parameter: marker
            ) {
        case .success(let value):
            guard let value,
                  CFGetTypeID(value) ==
                    AXTextMarkerGetTypeID() else {
                throw AXProbeToolError(
                    "\(attribute) returned no text marker"
                )
            }
            return unsafeDowncast(
                value,
                to: AXTextMarker.self
            )
        case .failure(let error):
            throw AXProbeToolError(
                "\(attribute) failed: "
                    + AXProbeArchive
                        .statusDescription(error)
            )
        }
    }

    private static func fixedKeyEvents(
        _ key: FixedSafeKey,
        keyDown: Bool,
        isAutorepeat: Bool
    ) throws -> (down: CGEvent, up: CGEvent) {
        guard key != .selectAllLetter,
              let source = CGEventSource(
                  stateID: .hidSystemState
              ),
              let down = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: key.rawValue,
                  keyDown: true
              ),
              let up = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: key.rawValue,
                  keyDown: false
              ) else {
            throw AXProbeToolError(
                "controlled Codex input could not create the fixed safe key events"
            )
        }
        source.localEventsSuppressionInterval = 0
        down.flags = []
        up.flags = []
        if keyDown && isAutorepeat {
            down.setIntegerValueField(
                .keyboardEventAutorepeat,
                value: 1
            )
        }
        markAsControlledProbeInput(down)
        markAsControlledProbeInput(up)
        return (down, up)
    }

    private static func markAsControlledProbeInput(
        _ event: CGEvent
    ) {
        event.setIntegerValueField(
            .eventSourceUserData,
            value: controlledProbeEventUserData
        )
    }

    private static func textMarkerRangeBounds(
        _ markerRange: AXTextMarkerRange,
        in webArea: AXUIElement
    ) throws -> Rect {
        switch AXProbeArchive
            .parameterizedAttributeValue(
                webArea,
                name:
                    "AXBoundsForTextMarkerRange",
                parameter: markerRange
            ) {
        case .success(let value):
            guard let value,
                  let bounds =
                    AXProbeArchive.rect(
                        from: value
                    ) else {
                throw AXProbeToolError(
                    "AXBoundsForTextMarkerRange returned no bounds"
                )
            }
            return bounds
        case .failure(let error):
            throw AXProbeToolError(
                "AXBoundsForTextMarkerRange failed: "
                    + AXProbeArchive
                        .statusDescription(error)
            )
        }
    }
}
