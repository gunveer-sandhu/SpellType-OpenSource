import AppKit
import SwiftUI

@MainActor
public final class ApplicationWindowPresenter: NSObject, NSWindowDelegate {
    private let appState: AppState
    private let settings: AppSettings
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var modelRecoveryWindow: NSWindow?

    public var onOnboardingCompleted: (() -> Void)?

    public init(
        appState: AppState,
        settings: AppSettings = .shared
    ) {
        self.appState = appState
        self.settings = settings
        super.init()
    }

    public func openSettings(destination: AppState.SettingsDestination) {
        appState.pendingSettingsDestination = destination
        if let settingsWindow {
            show(settingsWindow, centerOnShow: false)
            return
        }

        let window = makeWindow(
            title: "SpellType Settings",
            defaultSize: NSSize(width: 720, height: 540),
            rootView: SettingsView(appState: appState)
        )
        settingsWindow = window
        show(window, centerOnShow: true)
    }

    public func openOnboarding() {
        if let onboardingWindow {
            show(onboardingWindow, centerOnShow: false)
            return
        }

        let window = makeWindow(
            title: "Welcome to SpellType",
            defaultSize: NSSize(
                width: OnboardingConfiguration.windowWidth,
                height: OnboardingConfiguration.windowHeight
            ),
            rootView: OnboardingView()
        )
        onboardingWindow = window
        show(window, centerOnShow: true)
    }

    public func openModelRecovery(_ coordinator: ModelRecoveryCoordinator) {
        if let modelRecoveryWindow {
            show(modelRecoveryWindow, centerOnShow: false)
            return
        }

        let window = makeWindow(
            title: "SpellType Model Setup",
            defaultSize: NSSize(width: 500, height: 380),
            rootView: ModelRecoveryView(coordinator: coordinator)
        )
        modelRecoveryWindow = window
        show(window, centerOnShow: true)
    }

    public func closeModelRecovery() {
        guard let modelRecoveryWindow else { return }
        modelRecoveryWindow.close()
        self.modelRecoveryWindow = nil
    }

    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            settingsWindow = nil
        } else if window === onboardingWindow {
            onboardingWindow = nil
            if settings.hasCompletedOnboarding {
                onOnboardingCompleted?()
            }
        } else if window === modelRecoveryWindow {
            modelRecoveryWindow = nil
        }
        restoreAccessoryActivationPolicyIfIdle()
    }

    private func makeWindow<Content: View>(
        title: String,
        defaultSize: NSSize,
        rootView: Content
    ) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.contentViewController = NSHostingController(rootView: rootView)
        window.isReleasedWhenClosed = false
        window.delegate = self
        center(window)
        return window
    }

    private func show(_ window: NSWindow, centerOnShow: Bool) {
        NSApp.setActivationPolicy(.regular)
        if centerOnShow {
            center(window)
        }
        window.makeKeyAndOrderFront(nil)
        if centerOnShow {
            center(window)
        }
        window.orderFrontRegardless()
        NSApp.activate()
        guard centerOnShow else { return }
        Task { @MainActor [weak self, weak window] in
            await Task.yield()
            guard let self, let window else { return }
            self.center(window)
        }
    }

    private func center(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main else {
            window.center()
            return
        }

        let visibleFrame = screen.visibleFrame
        let windowSize = window.frame.size
        window.setFrameOrigin(NSPoint(
            x: visibleFrame.midX - windowSize.width / 2,
            y: visibleFrame.midY - windowSize.height / 2
        ))
    }

    private func restoreAccessoryActivationPolicyIfIdle() {
        guard settingsWindow == nil,
              onboardingWindow == nil,
              modelRecoveryWindow == nil
        else { return }

        NSApp.setActivationPolicy(.accessory)
    }
}
