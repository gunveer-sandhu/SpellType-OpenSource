import AppKit
import SpellTypeDiagnostics
import SwiftUI

private enum OnboardingLayout {
    static let contentCardMaxWidth: CGFloat = 520
}

@MainActor
public struct OnboardingView: View {
    private enum Step {
        static let welcome = 0
        static let permissions = 1
        static let model = 2
        static let demo = 3
        static let complete = 4
    }

    @State private var currentStep: Int
    @StateObject private var setup = OnboardingSetupViewModel()

    @State private var direction = 1
    @State private var showPermissionError = false

    @StateObject private var demo = OnboardingDemoViewModel()

    private let timer = Timer.publish(
        every: OnboardingConfiguration.permissionPollIntervalSeconds,
        on: .main,
        in: .common
    ).autoconnect()

    public init() {
        let initialStep = Self.initialStep()
        _currentStep = State(initialValue: initialStep)
        DiagnosticLog.log("[Onboarding] init complete initialStep=\(initialStep)")
    }

    public var body: some View {
        HStack(spacing: 0) {
            stepRail

            VStack(spacing: 0) {
                Group {
                    switch currentStep {
                    case Step.welcome:
                        welcomeStep
                    case Step.permissions:
                        permissionsStep
                    case Step.model:
                        modelStep
                    case Step.demo:
                        demoStep
                    default:
                        completeStep
                    }
                }
                .id(min(currentStep, Self.maxStep))
                .transition(slideTransition)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                footer
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(
            minWidth: OnboardingConfiguration.windowWidth,
            minHeight: OnboardingConfiguration.windowHeight
        )
        .onReceive(timer) { _ in
            if currentStep == Step.permissions {
                checkPermissions()
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            if currentStep == Step.permissions {
                checkPermissions(forceInputEventAccessRetry: true)
            }
        }
    }

    private var accessibilityGranted: Bool {
        setup.accessibilityGranted
    }

    private var permissionsGranted: Bool {
        accessibilityGranted && setup.inputEventAccessGranted
    }

    private var tutorialComplete: Bool {
        demo.isComplete
    }

    private var permissionErrorText: String {
        if !accessibilityGranted {
            return "Turn on Text Field & Keyboard Access to continue."
        }
        if setup.inputEventAccessIsChecking {
            return "Checking Text Field & Keyboard Access..."
        }
        return "Refresh Text Field & Keyboard Access to continue."
    }

    private var permissionButtonLabel: String {
        accessibilityGranted ? "Refresh" : "Turn On"
    }

    private var slideTransition: AnyTransition {
        let insertion: AnyTransition =
            direction > 0
            ? .move(edge: .trailing).combined(with: .opacity)
            : .move(edge: .leading).combined(with: .opacity)
        let removal: AnyTransition =
            direction > 0
            ? .move(edge: .leading).combined(with: .opacity)
            : .move(edge: .trailing).combined(with: .opacity)
        return .asymmetric(insertion: insertion, removal: removal)
    }

    // MARK: - Chrome

    private var stepRail: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 38, height: 38)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text("SpellType")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Setup")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    OnboardingStepRow(
                        step: step,
                        state: state(forStepAt: index)
                    )
                }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 6) {
                Label("Private by design", systemImage: "lock.shield")
                Label("Tab stays in control", systemImage: "keyboard")
                Label("No draft pasting", systemImage: "text.bubble")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(width: 214)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.78))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor).opacity(0.65))
                .frame(width: 1)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if currentStep == Step.permissions, showPermissionError, !permissionsGranted {
                Text(permissionErrorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.bottom, 8)
                    .transition(.opacity)
            }

            HStack(spacing: 12) {
                if currentStep > Step.welcome {
                    Button("Back") {
                        direction = -1
                        withAnimation(.easeInOut(duration: 0.28)) { currentStep -= 1 }
                    }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                }

                Spacer()

                footerContinueButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(.bar)
    }

    @ViewBuilder
    private var footerContinueButton: some View {
        switch currentStep {
        case Step.welcome:
            Button("Continue") { advanceStep() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

        case Step.demo:
            if tutorialComplete {
                Button("Continue") {
                    advanceStep()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Skip Demo") {
                    advanceStep()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.defaultAction)
            }

        case Step.permissions:
            Button("Continue") {
                Task { @MainActor in
                    if await setup.confirmTextFieldAccessReady() {
                        showPermissionError = false
                        advanceStep()
                    } else {
                        withAnimation { showPermissionError = true }
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(permissionsGranted ? nil : .gray)
            .keyboardShortcut(.defaultAction)

        case Step.model:
            Button("Continue") { advanceStep() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(setup.modelState != .ready)

        default:
            Button("Start Writing") { completeOnboarding() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Steps

    private var welcomeStep: some View {
        OnboardingPage(
            eyebrow: "Private AI autocomplete for Mac",
            title: "Finish emails, docs, messages, and work chat faster.",
            subtitle: "SpellType suggests useful next words inline while you type. Press Tab when it helps, or keep typing when it does not."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    WelcomeMetric(
                        symbol: "lock.shield.fill",
                        title: "Private",
                        subtitle: "Autocomplete runs on this Mac.",
                        tint: .green
                    )
                    WelcomeMetric(
                        symbol: "text.cursor",
                        title: "In flow",
                        subtitle: "No pasting drafts into a chatbot.",
                        tint: .blue
                    )
                    WelcomeMetric(
                        symbol: "bolt.fill",
                        title: "Work writing",
                        subtitle: "Emails, docs, notes, messages, chat.",
                        tint: .orange
                    )
                }
            }
        }
    }

    private var demoStep: some View {
        OnboardingPage(
            eyebrow: "Guided practice",
            title: "Type a short reply, then practice Tab and Esc.",
            subtitle: "This fixed example teaches the controls reliably. In your apps, SpellType generates suggestions privately on this Mac."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    ChatBubble(
                        sender: OnboardingTutorialConfiguration.sender1,
                        message: OnboardingTutorialConfiguration.message1
                    )
                    ChatBubble(
                        sender: OnboardingTutorialConfiguration.sender2,
                        message: OnboardingTutorialConfiguration.message2
                    )

                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Your reply")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            HStack(spacing: 6) {
                                if demo.isBusy {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Circle()
                                        .fill(demoStatusColor)
                                        .frame(width: 5, height: 5)
                                }
                                Text(demo.statusText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        OnboardingTutorialTextViewRepresentable(
                            initialText: demo.initialText,
                            placeholder: OnboardingTutorialConfiguration.replyPlaceholder,
                            font: NSFont.systemFont(ofSize: OnboardingTutorialConfiguration.fontSize),
                            isEditable: !demo.isComplete,
                            onAcceptRequested: { handleTutorialAcceptRequest() },
                            onDismissed: { handleTutorialDismiss() },
                            onTypedWhileGhostShown: { handleTutorialTypedWhileGhostShown() },
                            onTextChanged: { text in handleTutorialTextChange(text) },
                            onFocused: { handleTutorialFocus() },
                            onTextViewReady: { textView in demo.bindTextView(textView) },
                            onTextViewRemoved: { textView in
                                demo.unbindTextView(textView)
                            }
                        )
                        .frame(height: OnboardingTutorialConfiguration.textViewHeight)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.82))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    }

                    Divider().opacity(0.55)

                    VStack(alignment: .leading, spacing: 8) {
                        DemoChecklistRow(
                            done: demo.hasAcceptedSuggestion,
                            active: demo.hasVisibleSuggestion &&
                                !demo.hasAcceptedSuggestion,
                            keyLabel: "Tab",
                            description: "Accept the next word"
                        )
                        DemoChecklistRow(
                            done: demo.hasDismissedSuggestion,
                            active: demo.hasVisibleSuggestion &&
                                demo.hasAcceptedSuggestion &&
                                !demo.hasDismissedSuggestion,
                            keyLabel: "Esc",
                            description: "Dismiss the rest"
                        )
                    }
                }
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.88))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            tutorialComplete ? Color.green.opacity(0.42) : Color.primary.opacity(0.08),
                            lineWidth: 1
                        )
                )

                if tutorialComplete {
                    OnboardingInlineStatus(
                        symbol: "checkmark.circle.fill",
                        text: "That is the core loop: Tab accepts the next useful word; Esc—or continuing to type—dismisses the rest.",
                        tint: .green
                    )
                } else if let demoError = demo.errorText {
                    OnboardingInlineStatus(
                        symbol: "exclamationmark.triangle.fill",
                        text: demoError,
                        tint: .orange
                    )
                }
            }
            .frame(maxWidth: 500, alignment: .leading)
            .onDisappear {
                demo.deactivate()
            }
        }
    }

    private var demoStatusColor: Color {
        switch demo.status {
        case .failed:
            return .orange
        case .suggestionVisible:
            return .green
        case .idle, .waitingForStarter, .preparingSuggestion, .accepting:
            return .secondary
        }
    }

    private var permissionsStep: some View {
        OnboardingPage(
            eyebrow: "macOS access",
            title: "Give SpellType enough access to place suggestions correctly.",
            subtitle: "This lets the app read the focused field and insert only the suggestions you accept."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                PermissionCard(
                    icon: "accessibility",
                    title: "Text Field & Keyboard Access",
                    description: "Read the focused field, follow typing, and insert accepted suggestions.",
                    isGranted: permissionsGranted,
                    buttonLabel: permissionButtonLabel,
                    action: {
                        setup.requestAccessibilityPermission()
                    }
                )

                if !permissionsGranted {
                    permissionInstructions
                }
            }
            .onAppear {
                showPermissionError = false
                checkPermissions()
            }
        }
    }

    private var permissionInstructions: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    InstructionStep(number: 1, text: "Click Turn On")
                    InstructionStep(number: 2, text: "Find SpellType in Accessibility")
                    InstructionStep(number: 3, text: "Turn SpellType on")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 8) {
                    InstructionStep(number: 4, text: "Enter your Mac password")
                    InstructionStep(number: 5, text: "Return here")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .frame(maxWidth: OnboardingLayout.contentCardMaxWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.blue.opacity(0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.2), lineWidth: 1)
        )
    }

    private var modelStep: some View {
        OnboardingPage(
            eyebrow: "Local model",
            title: setup.modelState == .ready ? "The model is ready." : "Install the autocomplete model.",
            subtitle: "Choose an existing SpellType model folder. The app verifies its files before installing it on this Mac."
        ) {
            VStack(alignment: .leading, spacing: 16) {
                switch setup.modelState {
                case .idle:
                    chooseModelButton
                case .importing:
                    ProgressView("Installing and verifying the model…")
                case .ready:
                    OnboardingInlineStatus(
                        symbol: "checkmark.circle.fill",
                        text: "Model verified and ready to use offline.",
                        tint: .green
                    )
                case .failed(let message):
                    OnboardingInlineStatus(
                        symbol: "exclamationmark.circle.fill",
                        text: message,
                        tint: .red
                    )
                    chooseModelButton
                }
            }
            .frame(maxWidth: 500, alignment: .leading)
            .onAppear { setup.refreshModelState() }
        }
    }

    private var chooseModelButton: some View {
        Button {
            let panel = NSOpenPanel()
            panel.title = "Choose a SpellType Model Folder"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = "Import"
            panel.begin { response in
                guard response == .OK, let directory = panel.url else { return }
                Task { @MainActor in await setup.importModel(from: directory) }
            }
        } label: {
            Label("Choose Model Folder…", systemImage: "folder")
        }
        .buttonStyle(.bordered)
    }

    private var completeStep: some View {
        OnboardingPage(
            eyebrow: "Ready",
            title: "SpellType is ready.",
            subtitle: "Stay in your writing app. Press Tab when a suggestion helps, or keep typing when it does not."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                ReadyRow(symbol: "checkmark.circle.fill", text: "Text Field & Keyboard Access checked")
                ReadyRow(symbol: "checkmark.circle.fill", text: "Local model ready")
                ReadyRow(symbol: "menubar.rectangle", text: "Menu bar controls available")
            }
        }
    }

    // MARK: - Actions

    private static let maxStep = Step.complete

    private func advanceStep() {
        guard currentStep < Self.maxStep else {
            DiagnosticLog.log("[Onboarding] advanceStep() blocked: already at max step \(currentStep)")
            return
        }
        let fromStep = currentStep
        direction = 1
        withAnimation(.easeInOut(duration: 0.28)) { currentStep += 1 }
        DiagnosticLog.log("[Onboarding] Step transition: \(fromStep) -> \(fromStep + 1)")
    }

    private func checkPermissions(forceInputEventAccessRetry: Bool = false) {
        setup.refreshAccessibilityPermission(
            forceInputEventAccessRetry: forceInputEventAccessRetry
        )
        if permissionsGranted {
            showPermissionError = false
        }
    }

    private func handleTutorialTextChange(_ text: String) {
        guard !tutorialComplete else { return }
        demo.handleTextChanged(text)
    }

    private func handleTutorialFocus() {
        demo.handleFocus(demo.draft)
    }

    private func handleTutorialAcceptRequest() {
        guard !tutorialComplete else { return }
        Task { @MainActor in
            guard await demo.acceptVisibleSuggestion() else { return }
            DiagnosticLog.log(
                "[Tutorial] Tab accepted guided autocomplete during onboarding demo"
            )
        }
    }

    private func handleTutorialDismiss() {
        demo.dismissVisibleSuggestion()
        DiagnosticLog.log("[Tutorial] Suggestion dismissed during onboarding demo")
    }

    private func handleTutorialTypedWhileGhostShown() {
        demo.handleTypedWhileGhostShown()
        guard demo.hasAcceptedSuggestion else { return }
        DiagnosticLog.log("[Tutorial] User kept typing after accepting onboarding demo suggestion")
    }

    private func completeOnboarding() {
        if setup.completeOnboarding() {
            NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: nil, from: nil)
        }
    }

    private func state(forStepAt index: Int) -> OnboardingStepState {
        if index < currentStep { return .complete }
        if index == currentStep { return .current }
        return .upcoming
    }

    private static let steps: [OnboardingStepInfo] = [
        .init(symbol: "sparkles", title: "Welcome"),
        .init(symbol: "accessibility", title: "Access"),
        .init(symbol: "arrow.down.circle", title: "Model"),
        .init(symbol: "text.cursor", title: "Demo"),
        .init(symbol: "checkmark.seal", title: "Ready")
    ]

    private static func initialStep() -> Int {
        #if DEBUG
        let defaults = UserDefaults.standard
        let key = OnboardingConfiguration.debugInitialStepDefaultsKey
        if let rawString = defaults.string(forKey: key),
           let step = stepIndex(from: rawString) {
            return step
        }

        let rawInteger = defaults.integer(forKey: key)
        if defaults.object(forKey: key) != nil {
            return clampedStep(rawInteger)
        }
        #endif

        return Step.welcome
    }

    #if DEBUG
    private static func stepIndex(from rawValue: String) -> Int? {
        let normalizedValue = rawValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalizedValue {
        case "welcome":
            return Step.welcome
        case "access", "permissions":
            return Step.permissions
        case "model", "download":
            return Step.model
        case "demo":
            return Step.demo
        case "ready", "complete":
            return Step.complete
        default:
            guard let integerValue = Int(normalizedValue) else {
                return nil
            }
            return clampedStep(integerValue)
        }
    }

    private static func clampedStep(_ step: Int) -> Int {
        min(max(step, Step.welcome), Step.complete)
    }
    #endif
}

private struct OnboardingStepInfo {
    var symbol: String
    var title: String
}

private enum OnboardingStepState {
    case complete
    case current
    case upcoming
}

private struct OnboardingStepRow: View {
    let step: OnboardingStepInfo
    let state: OnboardingStepState

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(background)
                    .frame(width: 28, height: 28)
                Image(systemName: state == .complete ? "checkmark" : step.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(foreground)
            }

            Text(step.title)
                .font(.system(size: 13, weight: state == .current ? .semibold : .regular))
                .foregroundStyle(state == .upcoming ? Color.secondary : Color.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(state == .current ? Color.primary.opacity(0.08) : Color.clear)
        )
    }

    private var background: Color {
        switch state {
        case .complete:
            return .green
        case .current:
            return .accentColor.opacity(0.18)
        case .upcoming:
            return Color.secondary.opacity(0.12)
        }
    }

    private var foreground: Color {
        switch state {
        case .complete:
            return .white
        case .current:
            return .accentColor
        case .upcoming:
            return .secondary
        }
    }
}

private struct OnboardingPage<Content: View>: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(eyebrow.uppercased())
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 560, alignment: .leading)

                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 34)
            .padding(.top, 36)
            .padding(.bottom, 30)
        }
        .scrollContentBackground(.hidden)
    }
}

private struct WelcomeMetric: View {
    let symbol: String
    let title: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(Circle().fill(tint.opacity(0.13)))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(width: 146, height: 132, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.84))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }
}

private struct PermissionCard: View {
    let icon: String
    let title: String
    let description: String
    let isGranted: Bool
    var buttonLabel = "Turn On"
    let action: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isGranted ? Color.green : Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Circle().fill((isGranted ? Color.green : Color.accentColor).opacity(0.13)))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 14)

            if isGranted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
            } else {
                Button(buttonLabel) { action() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(maxWidth: OnboardingLayout.contentCardMaxWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.86))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isGranted ? Color.green.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.22), value: isGranted)
    }
}

private struct InstructionStep: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(spacing: 9) {
            Text("\(number)")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
        }
    }
}

private struct ChatBubble: View {
    let sender: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(sender.prefix(1)))
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.accentColor))

            VStack(alignment: .leading, spacing: 3) {
                Text(sender)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DemoChecklistRow: View {
    let done: Bool
    let active: Bool
    let keyLabel: String
    let description: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(done ? Color.green : (active ? Color.accentColor : Color.secondary))

            Text(keyLabel)
                .font(.caption.weight(.semibold))
                .frame(minWidth: 42)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.secondary.opacity(active ? 0.18 : 0.1))
                )

            Text(description)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct ReadyRow: View {
    let symbol: String
    let text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout)
            .foregroundStyle(symbol.contains("checkmark") ? Color.green : Color.primary)
    }
}

private struct OnboardingInlineStatus: View {
    let symbol: String
    let text: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(0.2), lineWidth: 1)
        )
    }
}

private struct Dot: View {
    var body: some View {
        Circle()
            .fill(Color.secondary)
            .frame(width: 3, height: 3)
    }
}
