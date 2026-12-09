import ApplicationServices
import CoreGraphics
import Foundation
import SpellTypeAccessibility

/// Resolves only the structurally-owned Apple Notes body editor.
///
/// Notes exposes the writable body as `Note Body Text View` or `Note[id=<UUID>]`
/// directly inside `Note Body Scroll View`. These identifiers and the immediate
/// parent relationship establish ownership of the editor.
struct NotesFocusedEditableFinder {
    static let bodyIdentifier = "Note Body Text View"
    static let bodyContainerIdentifier = "Note Body Scroll View"
    private static let noteIdentifierPrefix = "Note[id="

    struct FocusedEditableCandidate<Element> {
        let element: Element
        let bodyContainer: Element
        let role: String
        let subrole: String
        let editorIdentifier: String
        let frame: CGRect
        let elementIdentity: String
        let containerIdentity: String
    }

    static func find<Reader: AXReading>(
        in root: Reader.Element?,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        guard let root else { return nil }

        if let candidate = candidate(
            from: root,
            reader: reader,
            focusConfirmed: false
        ) {
            return candidate
        }

        guard let focusedElement = reader.elementAttribute(
            kAXFocusedUIElementAttribute,
            from: root,
            timeout: NotesExtractionDefaults.axTraversalTimeout
        ) else {
            return nil
        }

        return candidate(
            from: focusedElement,
            reader: reader,
            focusConfirmed: true
        )
    }

    static func renew<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> FocusedEditableCandidate<Reader.Element>? {
        candidate(
            from: element,
            reader: reader,
            focusConfirmed: false
        )
    }

    private static func candidate<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader,
        focusConfirmed: Bool
    ) -> FocusedEditableCandidate<Reader.Element>? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: NotesExtractionDefaults.axTraversalTimeout
        ) ?? ""
        guard role == kAXTextAreaRole as String,
              let editorIdentifier = reader.stringAttribute(
                  kAXIdentifierAttribute,
                  from: element,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ),
              editorIdentifier == bodyIdentifier || isPerNoteIdentifier(editorIdentifier),
              focusConfirmed ||
              reader.boolAttribute(
                  kAXFocusedAttribute,
                  from: element,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ) == true,
              reader.boolAttribute(
                  kAXEnabledAttribute,
                  from: element,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ) != false,
              reader.boolAttribute(
                  "AXEditable",
                  from: element,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ) != false,
              reader.isAttributeSettable(
                  kAXValueAttribute,
                  from: element,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ) == true,
              let bodyContainer = reader.elementAttribute(
                  kAXParentAttribute,
                  from: element,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ),
              reader.stringAttribute(
                  kAXRoleAttribute,
                  from: bodyContainer,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ) == kAXScrollAreaRole as String,
              reader.stringAttribute(
                  kAXIdentifierAttribute,
                  from: bodyContainer,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ) == bodyContainerIdentifier,
              let frame = reader.frame(
                  of: element,
                  timeout: NotesExtractionDefaults.axTraversalTimeout
              ),
              frame.isFiniteNonEmpty,
              let accessibilityIdentity = reader.stableIdentity(of: element),
              let containerIdentity = reader.stableIdentity(of: bodyContainer)
        else {
            return nil
        }

        // The per-note identifier keeps retained proof tied to the same note
        // even if Notes reuses the Accessibility editor when switching notes.
        let elementIdentity = editorIdentifier == bodyIdentifier
            ? accessibilityIdentity
            : "\(accessibilityIdentity):\(editorIdentifier)"
        return FocusedEditableCandidate(
            element: element,
            bodyContainer: bodyContainer,
            role: role,
            subrole: reader.stringAttribute(
                kAXSubroleAttribute,
                from: element,
                timeout: NotesExtractionDefaults.axTraversalTimeout
            ) ?? "",
            editorIdentifier: editorIdentifier,
            frame: frame,
            elementIdentity: elementIdentity,
            containerIdentity: containerIdentity
        )
    }

    private static func isPerNoteIdentifier(_ identifier: String) -> Bool {
        guard identifier.hasPrefix(noteIdentifierPrefix),
              identifier.hasSuffix("]") else { return false }
        let noteID = identifier.dropFirst(noteIdentifierPrefix.count).dropLast()
        return UUID(uuidString: String(noteID)) != nil
    }
}

private extension CGRect {
    var isFiniteNonEmpty: Bool {
        !isNull &&
            !isInfinite &&
            origin.x.isFinite &&
            origin.y.isFinite &&
            size.width.isFinite &&
            size.height.isFinite &&
            width > 0 &&
            height > 0
    }
}
