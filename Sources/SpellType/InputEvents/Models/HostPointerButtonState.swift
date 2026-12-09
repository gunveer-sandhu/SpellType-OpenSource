import CoreGraphics

/// Content-free live pointer state exposed by the low-level input boundary.
///
/// Higher layers may use this fact to settle a captured gesture, but raw
/// CoreGraphics button-state reads remain owned by SpellTypeInputEvents.
public enum HostPointerButtonState {
    public static var isPrimaryButtonPressed: Bool {
        CGEventSource.buttonState(
            .combinedSessionState,
            button: .left
        )
    }
}
