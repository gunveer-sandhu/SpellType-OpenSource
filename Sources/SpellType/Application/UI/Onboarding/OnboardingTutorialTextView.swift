import AppKit
import SwiftUI

enum OnboardingTutorialConfiguration {
    static let seedText = ""
    static let fontSize: CGFloat = 15
    static let textViewHeight: CGFloat = 86
    static let sender1 = "Jamie"
    static let message1 = "The client moved the deadline to next Friday."
    static let sender2 = "Alex"
    static let message2 = "Can you join a quick sync this afternoon to adjust the timeline?"
    static let replyPlaceholder = "Type: \(OnboardingDemoScript.starterDraft)"
}

@MainActor
final class OnboardingTutorialNSTextView: NSTextView {
    private enum KeyCode {
        static let tab: UInt16 = 48
        static let escape: UInt16 = 53
    }

    var placeholder: String = "" {
        didSet { needsDisplay = true }
    }

    private(set) var ghostSuggestion = ""
    private(set) var realTextLength = 0
    private var isGhostOperation = false

    var onAcceptRequested: (() -> Void)?
    var onDismissed: (() -> Void)?
    var onTypedWhileGhostShown: (() -> Void)?
    var onTextChanged: ((String) -> Void)?
    var onFocused: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let inset = textContainerInset
        let padding = textContainer?.lineFragmentPadding ?? 5
        let origin = NSPoint(x: inset.width + padding, y: inset.height)
        NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor.placeholderTextColor,
                .font: font ?? NSFont.systemFont(ofSize: OnboardingTutorialConfiguration.fontSize)
            ]
        ).draw(at: origin)
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            onFocused?()
        }
        return result
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCode.tab, !ghostSuggestion.isEmpty {
            onAcceptRequested?()
            return
        }
        if event.keyCode == KeyCode.escape, !ghostSuggestion.isEmpty {
            clearGhost()
            onDismissed?()
            return
        }
        super.keyDown(with: event)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let hadGhost = !ghostSuggestion.isEmpty
        if hadGhost {
            stripGhostFromStorage()
        }
        super.insertText(string, replacementRange: replacementRange)
        if hadGhost {
            onTypedWhileGhostShown?()
        }
    }

    override func deleteBackward(_ sender: Any?) {
        if !ghostSuggestion.isEmpty {
            stripGhostFromStorage()
        }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if !ghostSuggestion.isEmpty {
            clearGhost()
            onDismissed?()
            return
        }
        super.deleteForward(sender)
    }

    override func didChangeText() {
        super.didChangeText()
        guard !isGhostOperation else { return }
        realTextLength = textStorage?.length ?? 0
        onTextChanged?(string)
        if !placeholder.isEmpty {
            needsDisplay = true
        }
    }

    func showGhost(_ suggestion: String) {
        guard !suggestion.isEmpty else { return }
        if !ghostSuggestion.isEmpty {
            stripGhostFromStorage()
        }
        isGhostOperation = true
        defer { isGhostOperation = false }

        realTextLength = textStorage?.length ?? 0
        ghostSuggestion = suggestion

        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.58),
            .font: font ?? NSFont.systemFont(ofSize: OnboardingTutorialConfiguration.fontSize)
        ]
        textStorage?.append(NSAttributedString(string: suggestion, attributes: attributes))
        setSelectedRange(NSRange(location: realTextLength, length: 0))
    }

    func clearGhost() {
        guard !ghostSuggestion.isEmpty else { return }
        stripGhostFromStorage()
    }

    func insertAcceptedSuggestion(_ acceptedText: String) {
        guard let storage = textStorage, !acceptedText.isEmpty else { return }
        if !ghostSuggestion.isEmpty {
            stripGhostFromStorage()
        }

        isGhostOperation = true
        defer { isGhostOperation = false }

        let insertLocation = min(realTextLength, storage.length)
        let acceptedString = NSAttributedString(
            string: acceptedText,
            attributes: [
                .foregroundColor: NSColor.textColor,
                .font: font ?? NSFont.systemFont(ofSize: OnboardingTutorialConfiguration.fontSize)
            ]
        )
        storage.replaceCharacters(
            in: NSRange(location: insertLocation, length: 0),
            with: acceptedString
        )
        realTextLength = insertLocation + acceptedText.utf16.count
        ghostSuggestion = ""
        setSelectedRange(NSRange(location: realTextLength, length: 0))
    }

    var realText: String {
        guard let storage = textStorage else { return "" }
        let length = min(realTextLength, storage.length)
        return (storage.string as NSString).substring(to: length)
    }

    func setInitialText(_ text: String) {
        string = text
        realTextLength = text.utf16.count
    }

    private func stripGhostFromStorage() {
        guard let storage = textStorage, storage.length > realTextLength else {
            ghostSuggestion = ""
            return
        }
        isGhostOperation = true
        defer { isGhostOperation = false }

        let ghostRange = NSRange(
            location: realTextLength,
            length: storage.length - realTextLength
        )
        storage.deleteCharacters(in: ghostRange)
        ghostSuggestion = ""
    }
}

@MainActor
struct OnboardingTutorialTextViewRepresentable: NSViewRepresentable {
    let initialText: String
    var placeholder: String
    let font: NSFont
    var isEditable = true
    var onAcceptRequested: (() -> Void)? = nil
    var onDismissed: (() -> Void)? = nil
    var onTypedWhileGhostShown: (() -> Void)? = nil
    var onTextChanged: ((String) -> Void)? = nil
    var onFocused: (() -> Void)? = nil
    var onTextViewReady: ((OnboardingTutorialNSTextView) -> Void)? = nil
    var onTextViewRemoved: ((OnboardingTutorialNSTextView) -> Void)? = nil

    @MainActor
    final class Coordinator {
        weak var textView: OnboardingTutorialNSTextView?
        var isMounted = false
        var onTextViewReady:
            ((OnboardingTutorialNSTextView) -> Void)?
        var onTextViewRemoved:
            ((OnboardingTutorialNSTextView) -> Void)?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let initialFrame = NSRect(
            x: 0,
            y: 0,
            width: 1,
            height: OnboardingTutorialConfiguration.textViewHeight
        )
        let scrollView = NSScrollView(frame: initialFrame)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textView = OnboardingTutorialNSTextView(
            frame: scrollView.contentView.bounds
        )
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = font
        textView.textContainerInset = NSSize(width: 12, height: 10)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.backgroundColor = .clear
        textView.drawsBackground = false
        textView.minSize = NSSize(
            width: 0,
            height: OnboardingTutorialConfiguration.textViewHeight
        )
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(
            width: max(scrollView.contentSize.width, 1),
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true

        textView.setInitialText(initialText)
        textView.placeholder = placeholder
        textView.onAcceptRequested = onAcceptRequested
        textView.onDismissed = onDismissed
        textView.onTypedWhileGhostShown = onTypedWhileGhostShown
        textView.onTextChanged = onTextChanged
        textView.onFocused = onFocused

        scrollView.documentView = textView
        let coordinator = context.coordinator
        coordinator.textView = textView
        coordinator.isMounted = true
        coordinator.onTextViewReady = onTextViewReady
        coordinator.onTextViewRemoved = onTextViewRemoved

        Task { @MainActor [weak coordinator, weak textView] in
            await Task.yield()
            guard let coordinator,
                  coordinator.isMounted,
                  let textView,
                  coordinator.textView === textView else {
                return
            }
            coordinator.onTextViewReady?(textView)
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: initialText.utf16.count, length: 0))
        }

        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? OnboardingTutorialNSTextView else { return }
        textView.isEditable = isEditable
        textView.placeholder = placeholder
        textView.onAcceptRequested = onAcceptRequested
        textView.onDismissed = onDismissed
        textView.onTypedWhileGhostShown = onTypedWhileGhostShown
        textView.onTextChanged = onTextChanged
        textView.onFocused = onFocused
        context.coordinator.onTextViewReady = onTextViewReady
        context.coordinator.onTextViewRemoved = onTextViewRemoved
    }

    static func dismantleNSView(
        _ nsView: NSScrollView,
        coordinator: Coordinator
    ) {
        coordinator.isMounted = false
        guard let textView =
            nsView.documentView as? OnboardingTutorialNSTextView else {
            coordinator.textView = nil
            return
        }

        coordinator.onTextViewRemoved?(textView)
        textView.clearGhost()
        textView.onAcceptRequested = nil
        textView.onDismissed = nil
        textView.onTypedWhileGhostShown = nil
        textView.onTextChanged = nil
        textView.onFocused = nil
        coordinator.textView = nil
        coordinator.onTextViewReady = nil
        coordinator.onTextViewRemoved = nil
    }
}
