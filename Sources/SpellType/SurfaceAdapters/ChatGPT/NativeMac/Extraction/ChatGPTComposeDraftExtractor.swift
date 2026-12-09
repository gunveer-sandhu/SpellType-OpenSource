import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff

enum ChatGPTTerminalNewlineRepresentation: Equatable {
    case none
    case staticTextSentinel
}

enum ChatGPTComposeDraftRepresentation: String, Equatable {
    case exactAXValue
    case emptyPlaceholderDecoration
    case terminalNewlineSentinelRemoved
    case terminalProseMirrorNonbreakingSpaceNormalized
}

struct ChatGPTComposeDraftRead: Equatable {
    let draft: String
    let representation: ChatGPTComposeDraftRepresentation
}

enum ChatGPTComposeDraftExtractor {
    static func read<Reader: AXReading>(
        rawDraft: String,
        selectedRange: ChatGPTTextRange,
        candidate:
            ChatGPTFocusedEditableFinder
                .FocusedEditableCandidate<Reader.Element>,
        terminalNewlineRepresentation: ChatGPTTerminalNewlineRepresentation,
        reader: Reader
    ) -> ChatGPTComposeDraftRead? {
        if rawDraft.isEmpty {
            return ChatGPTComposeDraftRead(
                draft: "",
                representation: .exactAXValue
            )
        }

        if selectedRange.location == 0,
           selectedRange.length == 0 {
            switch placeholderDecoration(
                in: candidate.element,
                reader: reader
            ) {
            case .absent:
                break
            case .unavailable:
                return nil
            case .proven(let decorationText):
                guard SuggestionTextBytes.equals(
                    rawDraft,
                    decorationText
                ) ||
                    SuggestionTextBytes.equals(
                        rawDraft,
                        "\n" + decorationText
                    ) else {
                    return nil
                }
                return ChatGPTComposeDraftRead(
                    draft: "",
                    representation: .emptyPlaceholderDecoration
                )
            }
        }

        if selectedRange.length == 0,
           selectedRange.location == rawDraft.utf16.count,
           rawDraft.hasSuffix("\u{00a0}"),
           candidate.domClasses.contains(where: {
               $0 == "ProseMirror" ||
                   $0 == "ProseMirror-focused"
           }) {
            // Chromium exposes a plain trailing space in ProseMirror as NBSP
            // while it is the terminal character, then changes that same
            // character back to U+0020 when text is appended. Publish the
            // stable authored draft so a successful injection does not look
            // like an unrelated edit to AutoComplete. Both scalars occupy one
            // UTF-16 unit, so the proven AX selection remains unchanged.
            var authoredDraft = rawDraft
            authoredDraft.removeLast()
            authoredDraft.append(" ")
            return ChatGPTComposeDraftRead(
                draft: authoredDraft,
                representation:
                    .terminalProseMirrorNonbreakingSpaceNormalized
            )
        }

        if terminalNewlineRepresentation == .staticTextSentinel,
           rawDraft.hasSuffix("\n") {
            let authoredDraft = String(rawDraft.dropLast())
            if selectedRange.length == 0,
               selectedRange.location == authoredDraft.utf16.count,
               let soleStaticText = exactSoleStaticText(
                   in: candidate.element,
                   reader: reader,
                   remainingWrapperDepth: 2
               ),
               SuggestionTextBytes.equals(
                   soleStaticText,
                   authoredDraft
               ) {
                return ChatGPTComposeDraftRead(
                    draft: authoredDraft,
                    representation: .terminalNewlineSentinelRemoved
                )
            }
        }

        return ChatGPTComposeDraftRead(
            draft: rawDraft,
            representation: .exactAXValue
        )
    }

    private enum PlaceholderDecorationRead {
        case absent
        case proven(String)
        case unavailable
    }

    private static func placeholderDecoration<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader
    ) -> PlaceholderDecorationRead {
        guard let children = reader.children(
            of: element,
            timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return .unavailable
        }
        var classReadsWereComplete = true
        let placeholderChildren = children.filter {
            guard let classes = normalizedDOMClasses(
                from: $0,
                reader: reader
            ) else {
                classReadsWereComplete = false
                return false
            }
            return classes == ["placeholder"]
        }
        guard !placeholderChildren.isEmpty else {
            return classReadsWereComplete ? .absent : .unavailable
        }
        guard children.count == 1,
              placeholderChildren.count == 1,
              let placeholderText = exactSoleStaticText(
                  in: placeholderChildren[0],
                  reader: reader,
                  remainingWrapperDepth: 2
              ) else {
            return .unavailable
        }
        return .proven(placeholderText)
    }

    private static func exactSoleStaticText<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        remainingWrapperDepth: Int
    ) -> String? {
        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
        ) ?? ""
        if role == kAXStaticTextRole as String {
            return reader.stringAttribute(
                kAXValueAttribute,
                from: element,
                timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
            )
        }
        guard remainingWrapperDepth > 0,
              let children = reader.children(
                  of: element,
                  timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
              ),
              children.count == 1,
              let child = children.first else {
            return nil
        }
        return exactSoleStaticText(
            in: child,
            reader: reader,
            remainingWrapperDepth: remainingWrapperDepth - 1
        )
    }

    private static func normalizedDOMClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String]? {
        let classes: [String]
        if let classList = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
        ) {
            classes = classList.flatMap {
                $0.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        } else if let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ChatGPTExtractionDefaults.axSurfaceReadTimeout
        ) {
            classes = classString
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
        } else {
            return nil
        }
        return classes.map { $0.lowercased() }
    }
}
