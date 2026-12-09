import ApplicationServices
import CoreGraphics
import Darwin
import SpellTypeAccessibility

public struct CodexResponseAnnotationActivationTargetProof:
    Equatable,
    Sendable
{
    public let processIdentifier: pid_t
    public let focusedWindowIdentity: String
    public let minX: Double
    public let minY: Double
    public let maxX: Double
    public let maxY: Double

    fileprivate init(
        processIdentifier: pid_t,
        focusedWindowIdentity: String,
        frame: CGRect
    ) {
        self.processIdentifier = processIdentifier
        self.focusedWindowIdentity = focusedWindowIdentity
        minX = frame.minX
        minY = frame.minY
        maxX = frame.maxX
        maxY = frame.maxY
    }

    fileprivate func contains(
        screenX: Double,
        screenY: Double
    ) -> Bool {
        screenX >= minX - 1 &&
            screenX <= maxX + 1 &&
            screenY >= minY - 1 &&
            screenY <= maxY + 1
    }
}

/// Proves that a capture-time pointer-down targeted Codex' selected-response
/// `Add to chat` action. The proof is content-free and fail-closed.
public enum CodexResponseAnnotationActivationTargetReader {
    private static let axTimeout: Float = 0.02
    private static let ancestryLimit = 12
    private static let directChildLimit = 64

    @MainActor
    public static func currentProof(
        root: AXUIElement?,
        processIdentifier expectedProcessIdentifier: pid_t
    ) -> CodexResponseAnnotationActivationTargetProof? {
        guard expectedProcessIdentifier > 0,
              let root,
              processIdentifier(of: root) ==
                expectedProcessIdentifier else {
            return nil
        }
        let reader = LiveAXReader()
        guard let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute as String,
                  from: root,
                  timeout: axTimeout
              ),
              let webArea =
                CodexResponseSelectionCaptureReader
                    .focusedCodexWebArea(
                    in: root,
                    focusedWindow: focusedWindow,
                    reader: reader
                ),
              let webAreaChildren = reader.children(
                  of: webArea,
                  timeout: axTimeout
              ),
              webAreaChildren.count == 1,
              let webAreaRoot = webAreaChildren.first,
              let overlay = uniqueSelectedTextOverlay(
                  below: webAreaRoot,
                  reader: reader
              ),
              let button = exactAddToChatButtons(
                  in: overlay,
                  reader: reader
              ).onlyElement,
              let frame = reader.frame(
                  of: button,
                  timeout: axTimeout
              ),
              frame.width >= 30,
              frame.width <= 240,
              frame.height >= 20,
              frame.height <= 60 else {
            return nil
        }
        return CodexResponseAnnotationActivationTargetProof(
            processIdentifier: expectedProcessIdentifier,
            focusedWindowIdentity:
                windowIdentity(focusedWindow),
            frame: frame
        )
    }

    @MainActor
    public static func matches(
        _ proof: CodexResponseAnnotationActivationTargetProof,
        root: AXUIElement?,
        processIdentifier expectedProcessIdentifier: pid_t,
        screenX: Double,
        screenY: Double
    ) -> Bool {
        guard proof.processIdentifier ==
                    expectedProcessIdentifier,
              screenX.isFinite,
              screenY.isFinite,
              proof.contains(
                  screenX: screenX,
                  screenY: screenY
              ),
              let root,
              processIdentifier(of: root) ==
                    expectedProcessIdentifier else {
            return false
        }
        let reader = LiveAXReader()
        guard let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute as String,
                  from: root,
                  timeout: axTimeout
              ) else {
            return false
        }
        return windowIdentity(focusedWindow) ==
            proof.focusedWindowIdentity
    }

    @MainActor
    public static func isProvenAddToChatTarget(
        root: AXUIElement?,
        processIdentifier expectedProcessIdentifier: pid_t,
        screenX: Double,
        screenY: Double
    ) -> Bool {
        guard expectedProcessIdentifier > 0,
              screenX.isFinite,
              screenY.isFinite,
              let root,
              processIdentifier(of: root) ==
                expectedProcessIdentifier else {
            return false
        }

        let reader = LiveAXReader()
        guard let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute as String,
                  from: root,
                  timeout: axTimeout
              ),
              let hitElement = element(
                  atScreenX: screenX,
                  screenY: screenY,
                  in: root
              ),
              let button = addToChatButton(
                  containing: hitElement,
                  reader: reader
              ),
              let buttonWindow = reader.elementAttribute(
                  kAXWindowAttribute as String,
                  from: button,
                  timeout: axTimeout
              ),
              reader.elementsEqual(buttonWindow, focusedWindow),
              let frame = reader.frame(
                  of: button,
                  timeout: axTimeout
              ),
              frame.width >= 30,
              frame.width <= 240,
              frame.height >= 20,
              frame.height <= 60,
              frame.insetBy(dx: -1, dy: -1).contains(
                  CGPoint(x: screenX, y: screenY)
              ),
              let overlay = selectedTextOverlayAncestor(
                  of: button,
                  reader: reader
              ) else {
            return false
        }

        let matchingButtons = exactAddToChatButtons(
            in: overlay,
            reader: reader
        )
        return matchingButtons.count == 1 &&
            reader.elementsEqual(matchingButtons[0], button)
    }

    private static func processIdentifier(
        of element: AXUIElement
    ) -> pid_t? {
        var processIdentifier = pid_t(0)
        guard AXUIElementGetPid(
                  element,
                  &processIdentifier
              ) == .success,
              processIdentifier > 0 else {
            return nil
        }
        return processIdentifier
    }

    private static func element(
        atScreenX screenX: Double,
        screenY: Double,
        in root: AXUIElement
    ) -> AXUIElement? {
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(
                  root,
                  Float(screenX),
                  Float(screenY),
                  &element
              ) == .success else {
            return nil
        }
        return element
    }

    private static func addToChatButton(
        containing element: AXUIElement,
        reader: LiveAXReader
    ) -> AXUIElement? {
        var current: AXUIElement? = element
        for _ in 0..<ancestryLimit {
            guard let candidate = current else { return nil }
            if isExactAddToChatButton(candidate, reader: reader) {
                return candidate
            }
            current = reader.elementAttribute(
                kAXParentAttribute as String,
                from: candidate,
                timeout: axTimeout
            )
        }
        return nil
    }

    private static func isExactAddToChatButton(
        _ element: AXUIElement,
        reader: LiveAXReader
    ) -> Bool {
        guard reader.stringAttribute(
                  kAXRoleAttribute as String,
                  from: element,
                  timeout: axTimeout
              ) == kAXButtonRole as String,
              reader.boolAttribute(
                  kAXEnabledAttribute as String,
                  from: element,
                  timeout: axTimeout
              ) != false else {
            return false
        }
        let title = reader.stringAttribute(
            kAXTitleAttribute as String,
            from: element,
            timeout: axTimeout
        ) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute as String,
            from: element,
            timeout: axTimeout
        ) ?? ""
        guard (title == "Add to chat" && description.isEmpty) ||
                (description == "Add to chat" && title.isEmpty) else {
            return false
        }

        var actionNames: CFArray?
        guard AXUIElementCopyActionNames(
                  element,
                  &actionNames
              ) == .success,
              let actionNames = actionNames as? [String] else {
            return false
        }
        return actionNames.contains(kAXPressAction as String)
    }

    private static func selectedTextOverlayAncestor(
        of element: AXUIElement,
        reader: LiveAXReader
    ) -> AXUIElement? {
        var current = reader.elementAttribute(
            kAXParentAttribute as String,
            from: element,
            timeout: axTimeout
        )
        for _ in 0..<ancestryLimit {
            guard let candidate = current else { return nil }
            let classes = Set(
                reader.stringListAttribute(
                    "AXDOMClassList",
                    from: candidate,
                    timeout: axTimeout
                ) ?? []
            )
            let isOuterSelectionOverlay = [
                "pointer-events-none",
                "fixed",
                "z-50",
            ].allSatisfy(classes.contains)
            if isOuterSelectionOverlay {
                return candidate
            }
            current = reader.elementAttribute(
                kAXParentAttribute as String,
                from: candidate,
                timeout: axTimeout
            )
        }
        return nil
    }

    private static func exactAddToChatButtons(
        in root: AXUIElement,
        reader: LiveAXReader
    ) -> [AXUIElement] {
        guard let children = reader.children(
                  of: root,
                  timeout: axTimeout
              ),
              children.count <= directChildLimit else {
            return []
        }
        return children.filter {
            isExactAddToChatButton($0, reader: reader)
        }
    }

    private static func uniqueSelectedTextOverlay(
        below root: AXUIElement,
        reader: LiveAXReader
    ) -> AXUIElement? {
        guard let children = reader.children(
                  of: root,
                  timeout: axTimeout
              ),
              children.count <= directChildLimit else {
            return nil
        }
        let matches = children.filter { child in
            let classes = Set(
                reader.stringListAttribute(
                    "AXDOMClassList",
                    from: child,
                    timeout: axTimeout
                ) ?? []
            )
            return [
                "pointer-events-none",
                "fixed",
                "z-50",
            ].allSatisfy(classes.contains)
        }
        return matches.onlyElement
    }

    private static func windowIdentity(
        _ window: AXUIElement
    ) -> String {
        String(CFHash(window), radix: 16)
    }
}

private extension Array {
    var onlyElement: Element? {
        count == 1 ? self[0] : nil
    }
}
