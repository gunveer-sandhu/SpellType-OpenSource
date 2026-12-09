import AppKit
import Foundation

@MainActor
final class InputLifecycleObservers {
    typealias Callback = @MainActor @Sendable () -> Void
    typealias ImmediateCallback = @MainActor @Sendable () -> Void
    typealias MouseFocusCallback =
        @MainActor @Sendable (Int64?) -> Void
    typealias PointerDragDeliveryCallback =
        @MainActor @Sendable (Int64?) -> Void
    typealias PointerUpDeliveryCallback =
        @MainActor @Sendable (Int64?) -> Void

    private var appSwitchObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?
    private var mouseFocusMonitor: Any?
    private var pointerDragDeliveryMonitor: Any?
    private var pointerUpDeliveryMonitor: Any?
    private var scrollViewportMonitor: Any?
    private var trailingScrollRefreshTask: Task<Void, Never>?
    private var lastScrollRefreshUptimeNanoseconds: UInt64?
    private static let scrollRefreshIntervalNanoseconds: UInt64 = 80_000_000

    func start(
        onAppSwitchObserved: @escaping ImmediateCallback,
        onAppSwitch: @escaping Callback,
        onMouseFocusChanged:
            @escaping MouseFocusCallback,
        onPointerDragDelivered:
            @escaping PointerDragDeliveryCallback,
        onPointerUpDelivered:
            @escaping PointerUpDeliveryCallback,
        onViewportChanged: @escaping Callback
    ) {
        stop()

        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                onAppSwitchObserved()
            }
            Task { @MainActor in
                onAppSwitch()
            }
        }

        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onViewportChanged()
            }
        }

        mouseFocusMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
            Task { @MainActor in
                onMouseFocusChanged(
                    Int64(event.eventNumber)
                )
            }
        }

        pointerDragDeliveryMonitor =
            NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDragged]
            ) { event in
                // AppKit invokes global-monitor handlers on the main thread.
                // Preserve that delivery boundary synchronously: queuing a
                // new main-actor task lets ordered mouse-up processing erase
                // the exact drag correlation before this callback runs.
                MainActor.assumeIsolated {
                    onPointerDragDelivered(
                        Int64(event.eventNumber)
                    )
                }
            }

        pointerUpDeliveryMonitor =
            NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseUp]
            ) { event in
                MainActor.assumeIsolated {
                    onPointerUpDelivered(
                        Int64(event.eventNumber)
                    )
                }
            }

        scrollViewportMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.scrollWheel]
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleScrollViewportEvent(onViewportChanged)
            }
        }
    }

    func stop() {
        if let observer = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appSwitchObserver = nil
        }
        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParametersObserver = nil
        }
        if let monitor = mouseFocusMonitor {
            NSEvent.removeMonitor(monitor)
            mouseFocusMonitor = nil
        }
        if let monitor = pointerDragDeliveryMonitor {
            NSEvent.removeMonitor(monitor)
            pointerDragDeliveryMonitor = nil
        }
        if let monitor = pointerUpDeliveryMonitor {
            NSEvent.removeMonitor(monitor)
            pointerUpDeliveryMonitor = nil
        }
        if let monitor = scrollViewportMonitor {
            NSEvent.removeMonitor(monitor)
            scrollViewportMonitor = nil
        }
        trailingScrollRefreshTask?.cancel()
        trailingScrollRefreshTask = nil
        lastScrollRefreshUptimeNanoseconds = nil
    }

    private func handleScrollViewportEvent(_ callback: @escaping Callback) {
        let now = DispatchTime.now().uptimeNanoseconds
        let shouldRefreshImmediately: Bool
        if let lastScrollRefreshUptimeNanoseconds {
            shouldRefreshImmediately = now &- lastScrollRefreshUptimeNanoseconds >=
                Self.scrollRefreshIntervalNanoseconds
        } else {
            shouldRefreshImmediately = true
        }
        if shouldRefreshImmediately {
            trailingScrollRefreshTask?.cancel()
            trailingScrollRefreshTask = nil
            lastScrollRefreshUptimeNanoseconds = now
            callback()
            return
        }

        trailingScrollRefreshTask?.cancel()
        trailingScrollRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(
                    nanoseconds: Self.scrollRefreshIntervalNanoseconds
                )
            } catch {
                return
            }
            guard let self else { return }
            self.trailingScrollRefreshTask = nil
            self.lastScrollRefreshUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
            callback()
        }
    }
}
