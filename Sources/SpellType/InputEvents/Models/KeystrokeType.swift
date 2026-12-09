/// A semantic label for a low-level key event.
public enum KeystrokeType: Sendable, Equatable {
    case character(String)
    case backspace
    case enter
    case tab
    case escape
    case navigation(NavigationDirection)
    case modifier
    case systemKey

    /// Directions for moving the cursor or paging through content.
    public enum NavigationDirection: Sendable {
        case left, right, up, down
        case home, end
        case pageUp, pageDown
    }

    /// macOS function-key virtual keycodes. CoreGraphics can expose a control
    /// scalar for these keys; that scalar is not user text.
    static let functionKeyCodes: Set<UInt16> = [
        64, 79, 80, 90, 96, 97, 98, 99, 100, 101,
        103, 105, 106, 107, 109, 111, 113, 118, 120, 122
    ]

    /// Maps raw key codes to semantic key types.
    static func classify(keyCode: UInt16) -> KeystrokeType {
        if functionKeyCodes.contains(keyCode) {
            return .systemKey
        }
        switch keyCode {
        case 51: return .backspace  // Delete (labeled Backspace on most keyboards)
        case 117: return .backspace  // Forward Delete (fn+Delete on laptops)
        case 36, 52, 76: return .enter  // Return and keypad/PowerBook Enter variants.
        case 48: return .tab  // Tab
        case 53: return .escape  // Escape

        case 123: return .navigation(.left)
        case 124: return .navigation(.right)
        case 125: return .navigation(.down)
        case 126: return .navigation(.up)
        case 115: return .navigation(.home)
        case 119: return .navigation(.end)
        case 116: return .navigation(.pageUp)
        case 121: return .navigation(.pageDown)

        case 54...63: return .modifier  // Shift, Option, Command, and related modifier keys.
        default:
            return .systemKey
        }
    }
}
