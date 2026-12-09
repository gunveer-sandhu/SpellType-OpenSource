import Foundation

public struct InputEventAccessProbeReport: Equatable, Sendable {
    public let canCreateDefaultEventTap: Bool
    public let canPostEvents: Bool
    public let failure: InputEventAccessProbeFailure?

    public var isAvailable: Bool {
        canCreateDefaultEventTap && canPostEvents && failure == nil
    }

    public init(
        canCreateDefaultEventTap: Bool,
        canPostEvents: Bool,
        failure: InputEventAccessProbeFailure?
    ) {
        self.canCreateDefaultEventTap = canCreateDefaultEventTap
        self.canPostEvents = canPostEvents
        self.failure = failure
    }

    public static let available = InputEventAccessProbeReport(
        canCreateDefaultEventTap: true,
        canPostEvents: true,
        failure: nil
    )

}

public enum InputEventAccessProbeFailure: String, Equatable, Sendable {
    case eventPostAccessDenied
    case processImageChanged
    case eventTapCreationFailed
    case eventTapCleanupTimedOut
}

public enum InputEventAccessProbe {
    public static func evaluate() -> InputEventAccessProbeReport {
        evaluate(
            eventPostAuthorization:
                EventPostAuthorizationState()
        )
    }

    static func evaluate(
        eventPostAuthorization: EventPostAuthorizationState
    ) -> InputEventAccessProbeReport {
        let bridge = InputTapBridge(
            eventPostAuthorization: eventPostAuthorization
        )
        do {
            try bridge.start()
        } catch InputMonitorError.eventPostAccessDenied {
            return InputEventAccessProbeReport(
                canCreateDefaultEventTap: false,
                canPostEvents: false,
                failure: .eventPostAccessDenied
            )
        } catch InputMonitorError.processImageChanged {
            return InputEventAccessProbeReport(
                canCreateDefaultEventTap: false,
                canPostEvents: false,
                failure: .processImageChanged
            )
        } catch InputMonitorError.eventTapCreationFailed {
            return InputEventAccessProbeReport(
                canCreateDefaultEventTap: false,
                canPostEvents: true,
                failure: .eventTapCreationFailed
            )
        } catch {
            return InputEventAccessProbeReport(
                canCreateDefaultEventTap: false,
                canPostEvents: true,
                failure: .eventTapCreationFailed
            )
        }

        guard bridge.stop() else {
            return InputEventAccessProbeReport(
                canCreateDefaultEventTap: true,
                canPostEvents: true,
                failure: .eventTapCleanupTimedOut
            )
        }
        return .available
    }
}
