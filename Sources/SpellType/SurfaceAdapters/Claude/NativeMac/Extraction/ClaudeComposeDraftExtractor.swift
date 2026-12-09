import Foundation
import SpellTypeAccessibility

enum ClaudeComposeDraftRepresentation: String, Equatable {
    case exactAXValue
    case emptyEditorDecoration
}

struct ClaudeComposeDraftRead: Equatable {
    let draft: String
    let representation: ClaudeComposeDraftRepresentation
}

enum ClaudeComposeDraftExtractor {
    static func read<Reader: AXReading>(
        rawDraft: String,
        selectedRange: ClaudeTextRange,
        candidate:
            ClaudeFocusedEditableFinder
                .FocusedEditableCandidate<Reader.Element>,
        reader: Reader
    ) -> ClaudeComposeDraftRead? {
        if rawDraft.isEmpty {
            return ClaudeComposeDraftRead(
                draft: "",
                representation: .exactAXValue
            )
        }
        if selectedRange.location == 0,
           selectedRange.length == 0 {
            switch emptyEditorDecoration(
               in: candidate.element,
               reader: reader
            ) {
            case .absent:
                break
            case .proven(let decorationText):
                let provenEmptyRepresentation = decorationText.map {
                    $0 + "\n"
                } ?? "\n"
                guard rawDraft == provenEmptyRepresentation else {
                    return nil
                }
                return ClaudeComposeDraftRead(
                    draft: "",
                    representation: .emptyEditorDecoration
                )
            case .unavailable:
                return nil
            }
        }
        return ClaudeComposeDraftRead(
            draft: rawDraft,
            representation: .exactAXValue
        )
    }

    private enum EmptyEditorDecorationRead {
        case absent
        case proven(String?)
        case unavailable
    }

    private enum StaticTextShape {
        case none
        case one(String)
        case multiple
        case unavailable
    }

    private static func emptyEditorDecoration<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader
    ) -> EmptyEditorDecorationRead {
        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue, .failure:
            return .unavailable
        }
        var classReadsWereComplete = true
        let decorationChildren = children.filter { child in
            guard let classes = normalizedDOMClasses(
                from: child,
                reader: reader
            ) else {
                classReadsWereComplete = false
                return false
            }
            return classes.contains("is-empty") &&
                classes.contains("is-editor-empty") &&
                classes.contains {
                    $0.contains("content-[attr(data-placeholder)]")
                }
        }
        guard !decorationChildren.isEmpty else {
            return classReadsWereComplete ? .absent : .unavailable
        }
        guard children.count == 1,
              decorationChildren.count == 1 else {
            return .unavailable
        }

        let decorationChildrenRead: [Reader.Element]
        switch reader.childrenResult(
            of: decorationChildren[0],
            timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
        ) {
        case .available(let availableChildren):
            decorationChildrenRead = availableChildren
        case .noValue, .failure:
            return .unavailable
        }

        var trailingBreaks: [Reader.Element] = []
        var contentChildren: [Reader.Element] = []
        for child in decorationChildrenRead {
            guard let classes = normalizedDOMClasses(
                from: child,
                reader: reader
            ) else {
                return .unavailable
            }
            if classes.contains("prosemirror-trailingbreak") {
                trailingBreaks.append(child)
            } else {
                contentChildren.append(child)
            }
        }
        guard trailingBreaks.count == 1,
              case .none = staticTextShape(
                  in: trailingBreaks[0],
                  reader: reader,
                  remainingDepth: 2
              ) else {
            return .unavailable
        }

        switch contentChildren.count {
        case 0:
            return .proven(nil)
        case 1:
            guard case .one(let text) = staticTextShape(
                in: contentChildren[0],
                reader: reader,
                remainingDepth: 2
            ), !text.isEmpty else {
                return .unavailable
            }
            return .proven(text)
        default:
            return .unavailable
        }
    }

    private static func staticTextShape<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        remainingDepth: Int
    ) -> StaticTextShape {
        let role = reader.stringAttribute(
            "AXRole",
            from: element,
            timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
        ) ?? ""
        if role == "AXStaticText" {
            guard let value = reader.stringAttribute(
                "AXValue",
                from: element,
                timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
            ) else {
                return .unavailable
            }
            return .one(value)
        }
        guard remainingDepth > 0 else {
            return .unavailable
        }

        let children: [Reader.Element]
        switch reader.childrenResult(
            of: element,
            timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
        ) {
        case .available(let availableChildren):
            children = availableChildren
        case .noValue:
            return .none
        case .failure:
            return .unavailable
        }
        var soleText: String?
        for child in children {
            switch staticTextShape(
                in: child,
                reader: reader,
                remainingDepth: remainingDepth - 1
            ) {
            case .none:
                continue
            case .one(let text):
                guard soleText == nil else {
                    return .multiple
                }
                soleText = text
            case .multiple:
                return .multiple
            case .unavailable:
                return .unavailable
            }
        }
        return soleText.map(StaticTextShape.one) ?? .none
    }

    private static func normalizedDOMClasses<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> [String]? {
        let classes: [String]
        if let classList = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
        ) {
            classes = classList.flatMap {
                $0.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        } else if let classString = reader.stringAttribute(
            "AXDOMClassList",
            from: element,
            timeout: ClaudeExtractionDefaults.axSurfaceReadTimeout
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
