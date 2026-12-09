import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

struct AXCodexLiveHost {
    let focusedWindow: AXUIElement?
    let focusedElement: AXUIElement?
    let processIdentifier: pid_t
}

struct AXCodexAnnotationAuthoringSurface {
    enum Mode {
        case createEmpty
        case createDraft
        case edit
    }

    let wrapper: AXUIElement
    let form: AXUIElement
    let editor: AXUIElement
    let mode: Mode
    let dictateButton: AXUIElement?
    let deleteButton: AXUIElement?
    let cancelButton: AXUIElement?
    let saveButton: AXUIElement?
    let commentButton: AXUIElement?
}

/// Resolves the live Codex host and exposes AX surface facts used by validators
/// and bounded scenario automation.
enum AXCodexLiveSurfaceReader {
    private static let codexBundleID =
        AXCodexScenarioCatalog.codexBundleID
    private static let annotationAuthoringPlaceholder =
        AXCodexScenarioCatalog.annotationAuthoringPlaceholder
    private static let annotationAuthoringEditorDescription =
        AXCodexScenarioCatalog.annotationAuthoringEditorDescription
    private static let annotationAuthoringWrapperClass =
        AXCodexScenarioCatalog.annotationAuthoringWrapperClass

    static func resolveLiveCodexHost() throws -> AXCodexLiveHost {
        guard AXIsProcessTrusted() else {
            throw AXProbeToolError(
                "Accessibility permission is not granted for this process",
                exitCode: 3
            )
        }
        guard let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: codexBundleID)
            .first else {
            throw AXProbeToolError("Codex desktop app is not running")
        }
        let initialApplication = AXUIElementCreateApplication(app.processIdentifier)
        _ = AXProbeChromiumAccessibilityActivator.live(
            applicationElement: initialApplication
        ).activate()
        let application = AXUIElementCreateApplication(app.processIdentifier)
        return AXCodexLiveHost(
            focusedWindow: AXProbeArchive.elementAttribute(
                application,
                kAXFocusedWindowAttribute as String
            ),
            focusedElement: AXProbeArchive.elementAttribute(
                application,
                kAXFocusedUIElementAttribute as String
            ),
            processIdentifier: app.processIdentifier
        )
    }

    static func requireComposer(in host: AXCodexLiveHost) throws -> AXUIElement {
        if let focusedElement = host.focusedElement,
           AXProbeArchive.pid(for: focusedElement) == host.processIdentifier,
           AXProbeArchive.stringAttribute(
                focusedElement,
                kAXRoleAttribute as String
           ) == (kAXTextAreaRole as String),
           AXCodexLiveAXDriver.stringArrayAttribute(
                focusedElement,
                "AXDOMClassList"
           ).contains("ProseMirror"),
           !isAnnotationAuthoringEditor(focusedElement) {
            return focusedElement
        }

        guard let focusedWindow = host.focusedWindow else {
            throw AXProbeToolError("Codex focused window is unavailable")
        }
        let candidates = AXCodexLiveAXDriver.descendants(
            of: focusedWindow,
            role: kAXTextAreaRole as String,
            nodeBudget: 20_000
        ).filter {
            AXCodexLiveAXDriver.stringArrayAttribute($0, "AXDOMClassList").contains("ProseMirror")
                && !isAnnotationAuthoringEditor($0)
        }
        guard candidates.count == 1, let composer = candidates.first,
              AXProbeArchive.pid(for: composer) == host.processIdentifier else {
            throw AXProbeToolError(
                "expected exactly one ProseMirror AXTextArea in the Codex focused window, "
                    + "found \(candidates.count)"
            )
        }
        return composer
    }

    static func requireProvenEmptyMainComposer(
        _ composer: AXUIElement
    ) throws {
        let value = try AXCodexLiveAXDriver.requiredStringValue(
            composer,
            kAXValueAttribute as String
        )
        guard let selectedRange = AXProbeArchive.cfRangeAttribute(
            composer,
            kAXSelectedTextRangeAttribute as String
        ), AXCodexScenarioCatalog.isProvenEmptyComposer(
            value: value,
            selectedRange: selectedRange,
            hasEmptyPlaceholderDecoration:
                hasEmptyPlaceholderDecoration(in: composer)
        ) else {
            throw AXProbeToolError(
                "the main Codex composer is not proven exact-empty"
            )
        }
    }

    static func requireAnnotationAuthoringSurface(
        in host: AXCodexLiveHost
    ) throws -> AXCodexAnnotationAuthoringSurface {
        guard let focusedWindow = host.focusedWindow else {
            throw AXProbeToolError(
                "annotation authoring requires a focused Codex window"
            )
        }
        let wrappers = annotationAuthoringWrappers(in: focusedWindow)
        let editors = annotationAuthoringEditors(in: focusedWindow)
        guard wrappers.count == 1, let wrapper = wrappers.first,
              editors.count == 1, let editor = editors.first,
              AXProbeArchive.pid(for: editor) == host.processIdentifier else {
            throw AXProbeToolError(
                "annotation authoring proof requires exactly one wrapper and "
                    + "Note editor; found \(wrappers.count)/\(editors.count)"
            )
        }
        guard AXCodexLiveAXDriver.hasAncestor(
            wrapper,
            from: editor,
            maxDepth: 20
        ) else {
            throw AXProbeToolError(
                "annotation authoring Note editor is not inside the exact wrapper"
            )
        }
        let forms = AXCodexLiveAXDriver.descendants(
            of: wrapper,
            role: kAXGroupRole as String,
            nodeBudget: 2_000
        ).filter {
            AXProbeArchive.stringAttribute(
                $0,
                kAXSubroleAttribute as String
            ) == "AXLandmarkForm"
                && !AXProbeArchive.elementsEqual($0, wrapper)
        }
        let form: AXUIElement
        if AXProbeArchive.stringAttribute(
            wrapper,
            kAXSubroleAttribute as String
        ) == "AXLandmarkForm" {
            guard forms.isEmpty else {
                throw AXProbeToolError(
                    "annotation authoring landmark form contains another "
                        + "landmark form"
                )
            }
            form = wrapper
        } else if forms.count == 1, let landmarkForm = forms.first {
            form = landmarkForm
        } else {
            throw AXProbeToolError(
                "annotation authoring wrapper must be or contain exactly one "
                    + "landmark form"
            )
        }
        let buttons = AXCodexLiveAXDriver.descendants(
            of: form,
            role: kAXButtonRole as String,
            nodeBudget: 2_000
        )
        let deleteButton = exactlyOneButton(
                buttons,
                title: "",
                description: "Delete"
              )
        let dictateButton = exactlyOneButton(
                buttons,
                title: "",
                description: "Dictate"
              )
        let cancelButton = exactlyOneButton(
                buttons,
                title: "Cancel",
                description: ""
              )
        let saveButton = exactlyOneButton(
                buttons,
                title: "Save",
                description: ""
              )
        let commentButton = exactlyOneButton(
            buttons,
            title: "",
            description: "Comment"
        )
        let knownButtons = [
            deleteButton,
            dictateButton,
            cancelButton,
            saveButton,
            commentButton,
        ]
            .compactMap { $0 }
        guard knownButtons.count == buttons.count else {
            throw AXProbeToolError(
                "annotation authoring controls root contains an unknown or "
                    + "duplicate control"
            )
        }
        let mode: AXCodexAnnotationAuthoringSurface.Mode
        if dictateButton != nil,
           deleteButton == nil,
           cancelButton == nil,
           saveButton == nil,
           commentButton == nil {
            mode = .createEmpty
        } else if deleteButton == nil,
                  cancelButton == nil,
                  saveButton == nil,
                  commentButton != nil {
            mode = .createDraft
        } else if dictateButton != nil,
                  deleteButton != nil,
                  cancelButton != nil,
                  saveButton != nil,
                  commentButton == nil {
            mode = .edit
        } else {
            throw AXProbeToolError(
                "annotation authoring controls root does not match exact "
                    + "create-empty, create-draft, or edit controls"
            )
        }
        return AXCodexAnnotationAuthoringSurface(
            wrapper: wrapper,
            form: form,
            editor: editor,
            mode: mode,
            dictateButton: dictateButton,
            deleteButton: deleteButton,
            cancelButton: cancelButton,
            saveButton: saveButton,
            commentButton: commentButton
        )
    }

    static func annotationAuthoringWrappers(
        in root: AXUIElement
    ) -> [AXUIElement] {
        AXCodexLiveAXDriver.descendants(
            of: root,
            role: kAXGroupRole as String,
            nodeBudget: 20_000
        ).filter {
            let classes = AXCodexLiveAXDriver.stringArrayAttribute(
                $0,
                "AXDOMClassList"
            )
            return classes == [
                    "pointer-events-none",
                    "absolute",
                    "z-50",
                    "cursor-auto",
                    annotationAuthoringWrapperClass,
                ] || isAnnotationAuthoringLandmarkForm($0)
        }
    }

    static func annotationAuthoringEditors(
        in root: AXUIElement
    ) -> [AXUIElement] {
        let wrappers = annotationAuthoringWrappers(in: root)
        return annotationAuthoringNoteEditors(in: root).filter { editor in
            wrappers.contains(where: { wrapper in
                AXCodexLiveAXDriver.hasAncestor(
                    wrapper,
                    from: editor,
                    maxDepth: 20
                )
            })
        }
    }

    static func annotationAuthoringNoteEditors(
        in root: AXUIElement
    ) -> [AXUIElement] {
        AXCodexLiveAXDriver.descendants(
            of: root,
            role: kAXTextAreaRole as String,
            nodeBudget: 20_000
        ).filter { editor in
            AXProbeArchive.stringAttribute(
                editor,
                kAXDescriptionAttribute as String
            ) == annotationAuthoringEditorDescription
                && AXCodexLiveAXDriver.stringArrayAttribute(
                    editor,
                    "AXDOMClassList"
                ).contains("ProseMirror")
        }
    }

    private static func isAnnotationAuthoringEditor(
        _ element: AXUIElement
    ) -> Bool {
        AXProbeArchive.stringAttribute(
            element,
            kAXDescriptionAttribute as String
        ) == annotationAuthoringEditorDescription
    }

    private static func isAnnotationAuthoringLandmarkForm(
        _ element: AXUIElement
    ) -> Bool {
        guard AXProbeArchive.stringAttribute(
                  element,
                  kAXSubroleAttribute as String
              ) == "AXLandmarkForm" else {
            return false
        }
        let editors = AXCodexLiveAXDriver.descendants(
            of: element,
            role: kAXTextAreaRole as String,
            nodeBudget: 512
        ).filter { editor in
            isAnnotationAuthoringEditor(editor)
                && AXCodexLiveAXDriver.stringArrayAttribute(
                    editor,
                    "AXDOMClassList"
                ).contains("ProseMirror")
        }
        return editors.count == 1
    }

    static func pendingAnnotationAttachmentRemoveButtons(
        in root: AXUIElement,
        near composer: AXUIElement
    ) -> [AXUIElement] {
        guard let composerFrame = AXProbeArchive.frame(of: composer) else {
            return []
        }
        return AXCodexLiveAXDriver.descendants(
            of: root,
            role: kAXButtonRole as String,
            nodeBudget: 20_000
        ).filter {
            guard AXProbeArchive.stringAttribute(
                $0,
                kAXDescriptionAttribute as String
            ) == "Remove annotations attachment",
                  let popup = AXCodexLiveAXDriver.ancestor(
                      of: $0,
                      role: kAXPopUpButtonRole as String,
                      maxDepth: 6
                  ),
                  let popupTitle = AXProbeArchive.stringAttribute(
                      popup,
                      kAXTitleAttribute as String
                  ),
                  isPendingAnnotationAttachmentTitle(popupTitle),
                  let frame = AXProbeArchive.frame(of: $0) else {
                return false
            }
            return frame.x + frame.width >= composerFrame.x - 40
                && frame.x <= composerFrame.x + composerFrame.width + 40
                && frame.y >= composerFrame.y - 140
                && frame.y
                    <= composerFrame.y + composerFrame.height + 40
        }
    }

    static func isPendingAnnotationAttachmentTitle(
        _ title: String
    ) -> Bool {
        pendingAnnotationAttachmentCount(from: title) != nil
    }

    static func pendingAnnotationAttachmentCount(
        in root: AXUIElement,
        near composer: AXUIElement
    ) -> Int? {
        let removeButtons = pendingAnnotationAttachmentRemoveButtons(
            in: root,
            near: composer
        )
        guard removeButtons.count == 1,
              let removeButton = removeButtons.first,
              let popup = AXCodexLiveAXDriver.ancestor(
                  of: removeButton,
                  role: kAXPopUpButtonRole as String,
                  maxDepth: 6
              ),
              let title = AXProbeArchive.stringAttribute(
                  popup,
                  kAXTitleAttribute as String
              ) else {
            return nil
        }
        return pendingAnnotationAttachmentCount(from: title)
    }

    private static func pendingAnnotationAttachmentCount(
        from title: String
    ) -> Int? {
        let suffix = " Remove annotations attachment"
        guard title.hasSuffix(suffix) else { return nil }
        let countLabel = String(title.dropLast(suffix.count))
        let parts = countLabel.split(separator: " ")
        guard parts.count == 2,
              let count = Int(parts[0]),
              count > 0 else {
            return nil
        }
        guard parts[1] == (count == 1 ? "annotation" : "annotations") else {
            return nil
        }
        return count
    }

    static func selectedTextAddToChatButtons(
        in root: AXUIElement,
        near selectionFrame: Rect
    ) -> [AXUIElement] {
        AXCodexLiveAXDriver.descendants(
            of: root,
            role: kAXButtonRole as String,
            nodeBudget: 20_000
        ).filter {
            let title = AXProbeArchive.stringAttribute(
                $0,
                kAXTitleAttribute as String
            ) ?? ""
            let description = AXProbeArchive.stringAttribute(
                $0,
                kAXDescriptionAttribute as String
            ) ?? ""
            guard (title == "Add to chat" && description.isEmpty)
                    || (description == "Add to chat" && title.isEmpty),
                  AXCodexLiveAXDriver.boolAttribute(
                      $0,
                      kAXEnabledAttribute as String
                  ) != false,
                  let frame = AXProbeArchive.frame(of: $0) else {
                return false
            }
            let isNearSelection =
                frame.x + frame.width >= selectionFrame.x - 100
                    && frame.x
                        <= selectionFrame.x + selectionFrame.width + 100
                    && frame.y >= selectionFrame.y - 120
                    && frame.y
                        <= selectionFrame.y + selectionFrame.height + 20
                    && frame.width >= 30
                    && frame.width <= 240
                    && frame.height >= 20
                    && frame.height <= 60
            let hasSelectionOverlayAncestry =
                AXCodexLiveAXDriver.hasAncestorDOMClasses(
                    ["pointer-events-none", "fixed", "z-50"],
                    from: $0,
                    maxDepth: 12
                )
                    || AXCodexLiveAXDriver.hasAncestorDOMClasses(
                        [
                            "pointer-events-auto",
                            "overflow-hidden",
                            "rounded-lg",
                            "backdrop-blur-sm",
                        ],
                        from: $0,
                        maxDepth: 12
                    )
            return isNearSelection && hasSelectionOverlayAncestry
        }
    }

    static func exactlyOneButton(
        _ buttons: [AXUIElement],
        title: String,
        description: String
    ) -> AXUIElement? {
        let matches = buttons.filter {
            (AXProbeArchive.stringAttribute(
                $0,
                kAXTitleAttribute as String
            ) ?? "") == title
                && (AXProbeArchive.stringAttribute(
                    $0,
                    kAXDescriptionAttribute as String
                ) ?? "") == description
        }
        return matches.count == 1 ? matches[0] : nil
    }

    static func annotationButtons(in application: AXUIElement) -> [AXUIElement] {
        AXCodexLiveAXDriver.descendants(
            of: application,
            role: kAXPopUpButtonRole as String,
            nodeBudget: 20_000
        ).filter {
            guard let title = AXProbeArchive.stringAttribute(
                $0,
                kAXTitleAttribute as String
            ) else {
                return false
            }
            return AXCodexScenarioCatalog
                .isAnnotationCountTitle(title)
        }
    }

    static func hasAnnotationAuthoringPlaceholder(
        in editor: AXUIElement
    ) -> Bool {
        let children = AXProbeArchive.elementArrayAttribute(
            editor,
            kAXChildrenAttribute as String
        )
        guard children.count == 1, let placeholderRoot = children.first,
              AXCodexLiveAXDriver.stringArrayAttribute(
                placeholderRoot,
                "AXDOMClassList"
              ).contains("placeholder") else {
            return false
        }
        let staticText = AXCodexLiveAXDriver.descendants(
            of: placeholderRoot,
            role: kAXStaticTextRole as String,
            nodeBudget: 100
        )
        return staticText.count == 1
            && AXProbeArchive.stringValueAttribute(
                staticText[0],
                kAXValueAttribute as String
            ) == annotationAuthoringPlaceholder
    }

    static func hasEmptyPlaceholderDecoration(
        in composer: AXUIElement
    ) -> Bool {
        let children = AXProbeArchive.elementArrayAttribute(
            composer,
            kAXChildrenAttribute as String
        )
        guard children.count == 1, let child = children.first else {
            return false
        }
        return AXCodexLiveAXDriver.stringArrayAttribute(child, "AXDOMClassList")
            .flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .contains { $0.lowercased() == "placeholder" }
    }

    static func hasDOMComposerFocus(
        _ composer: AXUIElement
    ) -> Bool {
        AXCodexLiveAXDriver.stringArrayAttribute(composer, "AXDOMClassList")
            .flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
            .contains { $0.lowercased() == "prosemirror-focused" }
    }

}
