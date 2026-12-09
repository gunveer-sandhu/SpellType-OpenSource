import Foundation

/// Errors that can occur during input monitoring.
public enum InputMonitorError: Error, LocalizedError {
    /// Event listening may still be available, but macOS will reject the
    /// synthesized events required to release captured physical input.
    case eventPostAccessDenied

    /// The executable or its signed resources changed after this process
    /// captured its identity. Permission prompts cannot repair that lifetime.
    case processImageChanged

    /// Failed to create or start the CGEvent tap.
    case eventTapCreationFailed

    /// Startup failed while an event-tap callback remained in flight after
    /// capture was disabled. The caller must not reconcile captured mutations
    /// until that callback lifetime is proven quiescent.
    case eventTapStartupQuarantineNotQuiesced

    /// Monitor is already running
    case alreadyRunning

    public var errorDescription: String? {
        switch self {
        case .eventPostAccessDenied:
            return "SpellType cannot safely capture input because macOS denied event-posting access."
        case .processImageChanged:
            return "SpellType changed on disk and must be reopened before it can safely capture input."
        case .eventTapCreationFailed:
            return "Failed to create the input event tap. SpellType may need refreshed Accessibility access, or macOS rejected the event tap."
        case .eventTapStartupQuarantineNotQuiesced:
            return "The input event tap failed to start and an in-flight callback did not quiesce safely."
        case .alreadyRunning:
            return "Input monitor is already running."
        }
    }
}
