import AppKit
import Combine
import SwiftUI

private let menuBarIcon: NSImage = {
    let size = NSSize(
        width: MenuBarIconMetrics.iconWidth,
        height: MenuBarIconMetrics.iconHeight
    )
    let image = NSImage(size: size, flipped: true) { _ in
        NSColor.black.setFill()

        NSBezierPath(
            roundedRect: NSRect(
                x: MenuBarIconMetrics.cursorLineX,
                y: MenuBarIconMetrics.cursorLineY,
                width: MenuBarIconMetrics.cursorLineWidth,
                height: MenuBarIconMetrics.cursorLineHeight
            ),
            xRadius: MenuBarIconMetrics.cursorLineCornerRadius,
            yRadius: MenuBarIconMetrics.cursorLineCornerRadius
        ).fill()

        let dotRadius = MenuBarIconMetrics.dotRadius
        let centerY = MenuBarIconMetrics.dotCenterY
        for (x, alpha) in MenuBarIconMetrics.dots {
            NSColor.black.withAlphaComponent(alpha).setFill()
            NSBezierPath(
                ovalIn: NSRect(
                    x: x - dotRadius,
                    y: centerY - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
            ).fill()
        }
        return true
    }
    image.isTemplate = true
    return image
}()

@MainActor
public final class MenuBarStatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let appState: AppState
    private let requestAutocompletePaused: @MainActor (Bool) -> Void
    private var openOnboarding: (@MainActor () -> Void)?
    private var openSettingsWindow: (@MainActor (AppState.SettingsDestination) -> Void)?
    private var openPermissionSettings: (@MainActor (AppState.PermissionRequirement) -> Void)?
    private var openModelRecovery: (@MainActor () -> Void)?
    private var statusItemCancellables: Set<AnyCancellable> = []
    nonisolated(unsafe) private var localMouseMonitor: Any?
    nonisolated(unsafe) private var globalMouseMonitor: Any?

    public init(
        appState: AppState,
        requestAutocompletePaused: @escaping @MainActor (Bool) -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.appState = appState
        self.requestAutocompletePaused = requestAutocompletePaused
        super.init()
        configureStatusItem()
        configurePopover()
        observeStatusItemState()
    }

    public func installOpenOnboardingHandler(
        _ handler: @escaping @MainActor () -> Void
    ) {
        openOnboarding = handler
        refreshPopoverContentIfLoaded()
    }

    public func installOpenSettingsWindowHandler(
        _ handler: @escaping @MainActor (AppState.SettingsDestination) -> Void
    ) {
        openSettingsWindow = handler
        refreshPopoverContentIfLoaded()
    }

    public func installOpenPermissionSettingsHandler(
        _ handler: @escaping @MainActor (AppState.PermissionRequirement) -> Void
    ) {
        openPermissionSettings = handler
        refreshPopoverContentIfLoaded()
    }

    public func installOpenModelRecoveryHandler(
        _ handler: @escaping @MainActor () -> Void
    ) {
        openModelRecovery = handler
        refreshPopoverContentIfLoaded()
    }

    var isPopoverContentLoaded: Bool {
        popover.contentViewController != nil
    }

    var statusItemTooltip: String? {
        statusItem.button?.toolTip
    }

    func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    @objc private func togglePopover(_: Any?) {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp])
        refreshStatusItemAppearance()
    }

    private func configurePopover() {
        popover.behavior = .applicationDefined
        popover.animates = true
        popover.delegate = self
    }

    private func observeStatusItemState() {
        AppSettings.shared.$autocompletePaused
            .sink { [weak self] autocompletePaused in
                guard let self else { return }
                self.applyStatusItemAppearance(
                    status: self.appState.status,
                    modeLabel: self.appState.modeLabel,
                    autocompletePaused: autocompletePaused
                )
            }
            .store(in: &statusItemCancellables)

        appState.$status
            .combineLatest(appState.$modeLabel)
            .sink { [weak self] status, modeLabel in
                self?.applyStatusItemAppearance(
                    status: status,
                    modeLabel: modeLabel,
                    autocompletePaused: AppSettings.shared.autocompletePaused
                )
            }
            .store(in: &statusItemCancellables)
    }

    private func refreshStatusItemAppearance() {
        applyStatusItemAppearance(
            status: appState.status,
            modeLabel: appState.modeLabel,
            autocompletePaused: AppSettings.shared.autocompletePaused
        )
    }

    private func applyStatusItemAppearance(
        status: AppState.Status,
        modeLabel: String,
        autocompletePaused: Bool
    ) {
        guard let button = statusItem.button else { return }
        let description = currentStatusItemDescription(
            status: status,
            modeLabel: modeLabel,
            autocompletePaused: autocompletePaused
        )
        button.image = currentStatusItemImage(
            description: description,
            status: status,
            autocompletePaused: autocompletePaused
        )
        button.toolTip = description
        button.setAccessibilityLabel(description)
        button.setAccessibilityHelp("Open SpellType menu. \(description)")
    }

    private func currentStatusItemImage(
        description: String,
        status: AppState.Status,
        autocompletePaused: Bool
    ) -> NSImage {
        if status == .disabled {
            return NSImage(
                systemSymbolName: "exclamationmark.circle",
                accessibilityDescription: description
            ) ?? menuBarIcon
        }
        if status == .paused || autocompletePaused {
            return NSImage(
                systemSymbolName: "pause.circle",
                accessibilityDescription: description
            ) ?? menuBarIcon
        }
        return menuBarIcon
    }

    private func currentStatusItemDescription(
        status: AppState.Status,
        modeLabel: String,
        autocompletePaused: Bool
    ) -> String {
        if status == .disabled {
            return "SpellType — \(modeLabel)"
        }
        if status == .paused || autocompletePaused {
            return "SpellType — \(AppStateModeLabels.autocompletePaused)"
        }
        return "SpellType — \(AppStateModeLabels.suggestionsReady)"
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        refreshPopoverContent()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        beginOutsideClickMonitoring()
    }

    private func refreshPopoverContentIfLoaded() {
        guard isPopoverContentLoaded else { return }
        refreshPopoverContent()
    }

    private func refreshPopoverContent() {
        let rootView = MenuBarView(
            appState: appState,
            requestAutocompletePaused: requestAutocompletePaused,
            dismissMenu: { [weak self] in
                self?.closePopover()
            },
            openOnboarding: { [weak self] in
                self?.openOnboarding?()
            },
            openSettingsWindow: { [weak self] destination in
                self?.openSettingsWindow?(destination)
            },
            openPermissionSettings: { [weak self] permission in
                self?.openPermissionSettings?(permission)
            },
            openModelRecovery: { [weak self] in
                self?.openModelRecovery?()
            }
        )

        let hostingController = NSHostingController(rootView: rootView)
        hostingController.loadView()
        let fittingSize = hostingController.view.fittingSize
        popover.contentViewController = hostingController
        popover.contentSize = NSSize(
            width: max(318, fittingSize.width),
            height: max(1, fittingSize.height)
        )
    }

    public func popoverWillShow(_: Notification) {
        statusItem.button?.highlight(true)
    }

    public func popoverDidClose(_: Notification) {
        endOutsideClickMonitoring()
        statusItem.button?.highlight(false)
    }

    private func beginOutsideClickMonitoring() {
        guard localMouseMonitor == nil, globalMouseMonitor == nil else { return }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.closeForOutsideClickIfNeeded(event)
            }
            return event
        }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.closeForOutsideClickIfNeeded(event)
            }
        }
    }

    private func endOutsideClickMonitoring() {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
    }

    private func closeForOutsideClickIfNeeded(_ event: NSEvent) {
        guard popover.isShown else { return }
        let screenPoint = screenPoint(for: event)
        if popoverFrame.contains(screenPoint) || statusItemButtonFrame.contains(screenPoint) {
            return
        }
        closePopover()
    }

    private var popoverFrame: NSRect {
        popover.contentViewController?.view.window?.frame ?? .null
    }

    private var statusItemButtonFrame: NSRect {
        guard
            let button = statusItem.button,
            let window = button.window
        else {
            return .null
        }

        let buttonFrameInWindow = button.convert(button.bounds, to: nil)
        return window.convertToScreen(buttonFrameInWindow)
    }

    private func screenPoint(for event: NSEvent) -> NSPoint {
        guard let eventWindow = event.window else {
            return NSEvent.mouseLocation
        }
        return eventWindow.convertPoint(toScreen: event.locationInWindow)
    }

    deinit {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
        }
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
        }
    }
}
