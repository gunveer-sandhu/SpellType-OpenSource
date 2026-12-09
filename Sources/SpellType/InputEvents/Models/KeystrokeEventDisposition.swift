public enum KeystrokeEventDisposition: Sendable, Equatable {
    /// Deliver the raw event to its original destination and emit its semantic
    /// key-down when one exists.
    case passThroughAndEmit
    /// Deliver the raw event without publishing a semantic key-down.
    case passThroughWithoutEmit
    /// Retain the raw event and publish its semantic key-down when one exists.
    case consumeAndEmit
    /// Retain the raw event without publishing a semantic key-down.
    case consumeWithoutEmit
}

public enum PointerEventDisposition: Sendable, Equatable {
    case passThrough
    case consume
}
