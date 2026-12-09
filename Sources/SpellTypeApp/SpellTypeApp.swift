import AppKit
import SpellType
import SwiftUI

@main
struct SpellTypeApp: App {
    private static let compatibilitySmokeReadyMarker = "SPELLTYPE_COMPATIBILITY_SMOKE_READY\n"

    private static var isRunningUnderXCTest: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil
    }

    private let menuBarController: MenuBarStatusItemController
    private let windowPresenter: ApplicationWindowPresenter

    @StateObject private var appState: AppState
    @StateObject private var orchestrator: SpellTypeOrchestrator

    init() {
        Self.installCompatibilitySmokeReadyMarkerIfRequested()

        let appState = AppState()
        AcceptedSuggestionUsageRecorder.shared.attach(appState: appState)
        let tabCaptureGate = RuntimeTabCaptureGate()
        let openAIDesktopRouteResolver = OpenAIDesktopRuntimeRouteResolver()
        let runtimePipelineRouter = RuntimePipelineRouter(
            adapters: [
                SlackRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                TeamsRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                MessagesRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                NotesRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                CodexRuntimeAdapter.live(
                    tabCaptureGate: tabCaptureGate,
                    routeResolver: openAIDesktopRouteResolver
                ),
                ChatGPTRuntimeAdapter.liveUnifiedDesktop(
                    tabCaptureGate: tabCaptureGate,
                    routeResolver: openAIDesktopRouteResolver
                ),
                ClaudeRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                ChatGPTBrowserRuntimeAdapter.liveChrome(tabCaptureGate: tabCaptureGate),
                ChatGPTBrowserRuntimeAdapter.liveSafari(tabCaptureGate: tabCaptureGate),
                WhatsAppRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                OutlookRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                GoogleDocsChromeRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                GoogleDocsSafariRuntimeAdapter.live(tabCaptureGate: tabCaptureGate),
                GmailBrowserRuntimeAdapter.liveChrome(tabCaptureGate: tabCaptureGate),
                GmailBrowserRuntimeAdapter.liveSafari(tabCaptureGate: tabCaptureGate),
            ],
            tabCaptureGate: tabCaptureGate
        )
        let inputController = InputController(
            runtimeEventHandler: runtimePipelineRouter,
            tabCaptureGate: tabCaptureGate
        )
        let permissionPresenter = AccessibilityPermissionAlertPresenter()
        let orchestrator = SpellTypeOrchestrator(
            appState: appState,
            inputController: inputController,
            accessibilityPermissionPresenter: permissionPresenter
        )
        let windowPresenter = ApplicationWindowPresenter(appState: appState)

        let menuBarController = MenuBarStatusItemController(
            appState: appState,
            requestAutocompletePaused: { paused in
                orchestrator.setAutocompletePaused(paused)
            }
        )
        menuBarController.installOpenOnboardingHandler { [weak windowPresenter] in
            windowPresenter?.openOnboarding()
        }
        menuBarController.installOpenSettingsWindowHandler { [weak windowPresenter] destination in
            windowPresenter?.openSettings(destination: destination)
        }
        menuBarController.installOpenPermissionSettingsHandler { permissionRequirement in
            switch permissionRequirement {
            case .accessibility, .textFieldAccessRefresh:
                permissionPresenter.openAccessibilitySettings()
            }
        }
        menuBarController.installOpenModelRecoveryHandler { [weak windowPresenter] in
            orchestrator.openCurrentModelRecovery {
                windowPresenter?.openModelRecovery($0)
            }
        }
        windowPresenter.onOnboardingCompleted = { [weak windowPresenter] in
            orchestrator.start(
                openOnboarding: {
                    windowPresenter?.openOnboarding()
                },
                openModelRecovery: {
                    windowPresenter?.openModelRecovery($0)
                },
                closeModelRecovery: {
                    windowPresenter?.closeModelRecovery()
                }
            )
        }

        self.menuBarController = menuBarController
        self.windowPresenter = windowPresenter
        _appState = StateObject(wrappedValue: appState)
        _orchestrator = StateObject(wrappedValue: orchestrator)

        if !Self.isRunningUnderXCTest {
            Task { @MainActor [weak windowPresenter] in
                orchestrator.start(
                    openOnboarding: {
                        windowPresenter?.openOnboarding()
                    },
                    openModelRecovery: {
                        windowPresenter?.openModelRecovery($0)
                    },
                    closeModelRecovery: {
                        windowPresenter?.closeModelRecovery()
                    }
                )
            }
        }
    }

    private static func installCompatibilitySmokeReadyMarkerIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard isRunningUnderXCTest,
              environment["SPELLTYPE_COMPATIBILITY_SMOKE"] == "1"
        else {
            return
        }

        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didFinishLaunchingNotification,
            object: nil,
            queue: .main
        ) { _ in
            DispatchQueue.main.async {
                FileHandle.standardOutput.write(Data(compatibilitySmokeReadyMarker.utf8))
            }
        }
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings...") {
                    windowPresenter.openSettings(destination: .general)
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .help) {
            }
        }
    }
}
