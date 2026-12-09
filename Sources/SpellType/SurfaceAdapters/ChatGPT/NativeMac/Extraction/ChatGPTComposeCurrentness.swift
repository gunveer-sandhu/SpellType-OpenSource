enum ChatGPTComposeCurrentness {
    static func isCollapsedComposerSelection(_ facts: ChatGPTComposeFacts) -> Bool {
        facts.caretBoundaryProof != nil
    }

    static func needsChromeProseMirrorEndGeometryProof(
        selectedRange: ChatGPTTextRange,
        draft: String,
        role: String,
        description: String,
        domClasses: [String]
    ) -> Bool {
        selectedRange.location == 0 &&
            selectedRange.length == 0 &&
            !draft.isEmpty &&
            role == "AXTextArea" &&
            description == "Chat with ChatGPT" &&
            domClasses.contains("ProseMirror-focused")
    }
}
