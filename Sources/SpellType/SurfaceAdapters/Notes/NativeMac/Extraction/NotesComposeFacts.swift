import CoreGraphics
import Foundation
import SpellTypeSuggestionHandoff

struct NotesComposeFacts: Equatable {
    let surfaceID: String
    let revisionId: UInt64
    let draft: String
    let selectedRange: NotesTextRange
    let placement: SuggestionPlacement?
}

struct NotesTextRange: Equatable {
    let location: Int
    let length: Int
}
