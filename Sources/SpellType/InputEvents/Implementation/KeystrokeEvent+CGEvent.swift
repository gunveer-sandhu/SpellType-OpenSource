import AppKit
import CoreGraphics
import Darwin
import Dispatch

extension KeystrokeEvent {
    /// Creates a KeystrokeEvent from a CGEvent using only event-tap-safe APIs.
    ///
    /// The event tap runs on `SpellType.EventTap`, not the main thread. Avoid
    /// `NSEvent(cgEvent:)` and `NSEvent.characters` here; AppKit/HIToolbox can
    /// assert when keyboard layout state is read from the tap run loop.
    /// - Parameter cgEvent: The raw Core Graphics event
    /// - Returns: A structured KeystrokeEvent, or nil if conversion fails
    init?(from cgEvent: CGEvent) {
        let keyCode = UInt16(truncatingIfNeeded: cgEvent.getIntegerValueField(.keyboardEventKeycode))
        let modifiers = EventTapKeystrokeDecoder.modifierFlags(from: cgEvent.flags)
        let baseType = KeystrokeType.classify(keyCode: keyCode)

        let finalType: KeystrokeType

        let decodedCharacters = EventTapKeystrokeDecoder.characters(from: cgEvent)
        let characters = decodedCharacters
        if case .systemKey = baseType,
           let chars = decodedCharacters,
           EventTapKeystrokeDecoder.isUserText(chars) {
            finalType = .character(chars)
        } else {
            finalType = baseType
        }

        let capturedUptimeNanoseconds = DispatchTime.now().uptimeNanoseconds
        let sourceTimestampUptimeNanoseconds = CGEventTiming.uptimeNanoseconds(
            for: cgEvent.timestamp
        )
        let rawTargetProcessIdentifier = cgEvent.getIntegerValueField(.eventTargetUnixProcessID)
        let targetProcessIdentifier = rawTargetProcessIdentifier > 0
            ? pid_t(rawTargetProcessIdentifier)
            : nil
        let isAutorepeat = cgEvent.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let hostTextMutationGeneration: UInt64? = targetProcessIdentifier.flatMap { processIdentifier in
            guard Self.isGenericHostTextMutation(
                type: finalType,
                modifiers: modifiers
            ) else {
                return nil
            }
            return HostTextMutationCaptureFence.recordMutation(
                for: processIdentifier
            )
        }

        self.init(
            timestamp: CFAbsoluteTimeGetCurrent(),
            sourceTimestampUptimeNanoseconds: sourceTimestampUptimeNanoseconds,
            capturedUptimeNanoseconds: capturedUptimeNanoseconds,
            targetProcessIdentifier: targetProcessIdentifier,
            hostTextMutationGeneration: hostTextMutationGeneration,
            hostFocusBoundarySnapshot:
                HostFocusBoundaryCaptureFence.snapshot(
                    for: targetProcessIdentifier ?? 0
                ),
            keyCode: keyCode,
            characters: characters,
            modifiers: modifiers,
            type: finalType,
            isAutorepeat: isAutorepeat
        )
    }
}

enum EventTapKeystrokeDecoder {
    private static let maxUTF16UnitsPerKeyEvent = 32

    static func characters(from cgEvent: CGEvent) -> String? {
        var actualLength = 0
        var units = Array<UniChar>(repeating: 0, count: maxUTF16UnitsPerKeyEvent)

        units.withUnsafeMutableBufferPointer { buffer in
            cgEvent.keyboardGetUnicodeString(
                maxStringLength: buffer.count,
                actualStringLength: &actualLength,
                unicodeString: buffer.baseAddress
            )
        }

        let safeLength = min(actualLength, units.count)
        guard safeLength > 0 else { return nil }
        let text = units.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return "" }
            return String(utf16CodeUnits: baseAddress, count: safeLength)
        }
        return text.isEmpty ? nil : text
    }

    /// CoreGraphics reports control scalars for several non-text keys (for
    /// example Help and keypad Clear) and AppKit reserves private-use scalars
    /// for special keys. Neither class is draft text.
    static func isUserText(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .privateUse:
                return false
            default:
                return true
            }
        }
    }

    static func modifierFlags(from flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var modifiers: NSEvent.ModifierFlags = []
        if flags.contains(.maskAlphaShift) { modifiers.insert(.capsLock) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        if flags.contains(.maskNumericPad) { modifiers.insert(.numericPad) }
        if flags.contains(.maskHelp) { modifiers.insert(.help) }
        if flags.contains(.maskSecondaryFn) { modifiers.insert(.function) }
        return modifiers
    }
}

enum CGEventTiming {
    static func uptimeNanoseconds(for timestamp: CGEventTimestamp) -> UInt64? {
        guard timestamp > 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS,
              timebase.denom != 0 else {
            return nil
        }
        return UInt64((Double(timestamp) * Double(timebase.numer)) / Double(timebase.denom))
    }
}
