import Foundation

@MainActor
final class OnboardingDemoViewModel: ObservableObject {
    @Published private(set) var status: OnboardingDemoAutocompleteStatus = .idle
    @Published private(set) var hasVisibleSuggestion = false
    @Published private(set) var hasAcceptedSuggestion = false
    @Published private(set) var hasDismissedSuggestion = false
    @Published private(set) var draft = ""

    private let service: OnboardingDemoAutocompleteService
    private weak var textView: OnboardingTutorialNSTextView?
    private var isPresented = false
    private var presentationGeneration: UInt64 = 0
    private var activationTask: Task<Void, Never>?
    private var dismissalTask: Task<Void, Never>?

    init(
        service: OnboardingDemoAutocompleteService =
            OnboardingDemoAutocompleteService()
    ) {
        self.service = service
        service.onStatusChanged = { [weak self] status in
            self?.status = status
        }
        service.onShowSuggestion = { [weak self] suggestion in
            guard let self,
                  isPresented,
                  let textView else {
                return false
            }
            hasVisibleSuggestion = true
            textView.showGhost(suggestion)
            return true
        }
        service.onClearSuggestion = { [weak self] in
            guard let self else { return }
            hasVisibleSuggestion = false
            textView?.clearGhost()
        }
        service.onInjectSuggestion = { [weak self] text in
            guard let self,
                  isPresented,
                  let textView else {
                return nil
            }
            textView.insertAcceptedSuggestion(text)
            draft = textView.realText
            return draft
        }
    }

    deinit {
        activationTask?.cancel()
        dismissalTask?.cancel()
    }

    var isComplete: Bool {
        hasAcceptedSuggestion && hasDismissedSuggestion
    }

    var initialText: String {
        isComplete ? draft : ""
    }

    var statusText: String {
        if isComplete {
            return "Practice complete"
        }
        switch status {
        case .idle, .waitingForStarter:
            return "Model ready"
        case .preparingSuggestion:
            return "Preparing example"
        case .suggestionVisible:
            return "Suggestion ready"
        case .accepting:
            return "Accepting"
        case .failed:
            return "Practice unavailable"
        }
    }

    var isBusy: Bool {
        switch status {
        case .preparingSuggestion, .accepting:
            return true
        case .idle, .waitingForStarter, .suggestionVisible, .failed:
            return false
        }
    }

    var errorText: String? {
        guard case .failed(let message) = status else { return nil }
        return message
    }

    func bindTextView(_ nextTextView: OnboardingTutorialNSTextView) {
        guard textView !== nextTextView else { return }
        if textView != nil {
            activationTask?.cancel()
            activationTask = nil
            dismissalTask?.cancel()
            dismissalTask = nil
            service.deactivate()
        }
        advancePresentationGeneration()
        textView?.clearGhost()
        textView = nextTextView
        isPresented = true

        if isComplete {
            nextTextView.setInitialText(draft)
            nextTextView.clearGhost()
            hasVisibleSuggestion = false
            return
        }

        resetIncompleteProgress()
        draft = nextTextView.realText
        activationTask?.cancel()
        activationTask = Task { @MainActor [weak self, weak nextTextView] in
            guard let self,
                  let nextTextView,
                  isPresented,
                  textView === nextTextView else {
                return
            }
            await service.activate(initialDraft: nextTextView.realText)
        }
    }

    func unbindTextView(_ removedTextView: OnboardingTutorialNSTextView) {
        guard textView === removedTextView else { return }
        deactivate()
    }

    func deactivate() {
        guard isPresented || textView != nil else { return }
        advancePresentationGeneration()
        isPresented = false
        activationTask?.cancel()
        activationTask = nil
        dismissalTask?.cancel()
        dismissalTask = nil
        textView?.clearGhost()
        textView = nil
        hasVisibleSuggestion = false
        service.deactivate()

        if !isComplete {
            resetIncompleteProgress()
            draft = ""
            status = .idle
        }
    }

    func handleTextChanged(_ text: String) {
        guard isPresented, !isComplete else { return }
        draft = text
        service.updateDraft(text)
    }

    func handleFocus(_ text: String) {
        guard isPresented, !isComplete, !text.isEmpty else { return }
        service.focusCurrentDraft(text)
    }

    @discardableResult
    func acceptVisibleSuggestion() async -> Bool {
        guard isPresented, !isComplete else { return false }
        let generation = presentationGeneration
        let acceptingTextView = textView
        guard await service.acceptVisibleSuggestion() else { return false }
        guard isCurrentPresentation(
            generation,
            textView: acceptingTextView
        ) else {
            return false
        }
        hasAcceptedSuggestion = true
        draft = textView?.realText ?? draft
        return true
    }

    func dismissVisibleSuggestion() {
        guard isPresented, !isComplete else { return }
        let generation = presentationGeneration
        let dismissingTextView = textView
        dismissalTask?.cancel()
        dismissalTask = Task { @MainActor [weak self] in
            guard let self,
                  await service.dismissVisibleSuggestion(),
                  isCurrentPresentation(
                      generation,
                      textView: dismissingTextView
                  ) else {
                return
            }
            hasVisibleSuggestion = false
            guard hasAcceptedSuggestion else { return }
            hasDismissedSuggestion = true
            draft = textView?.realText ?? draft
        }
    }

    func handleTypedWhileGhostShown() {
        guard isPresented, hasAcceptedSuggestion, !isComplete else { return }
        hasDismissedSuggestion = true
        hasVisibleSuggestion = false
        draft = textView?.realText ?? draft
    }

    func isBoundForValidation(
        to candidate: OnboardingTutorialNSTextView
    ) -> Bool {
        textView === candidate
    }

    private func resetIncompleteProgress() {
        hasAcceptedSuggestion = false
        hasDismissedSuggestion = false
        hasVisibleSuggestion = false
    }

    private func advancePresentationGeneration() {
        presentationGeneration &+= 1
        if presentationGeneration == 0 {
            presentationGeneration = 1
        }
    }

    private func isCurrentPresentation(
        _ generation: UInt64,
        textView expectedTextView: OnboardingTutorialNSTextView?
    ) -> Bool {
        isPresented &&
            presentationGeneration == generation &&
            textView === expectedTextView
    }
}
