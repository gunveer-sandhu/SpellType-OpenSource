public struct ContextTextBlock: Equatable, Sendable {
    /// Mechanically extracted host message-body text, excluding transcript
    /// chrome. ProductAdapters still own cleanup, relevance, and prompt-window
    /// policy.
    public let text: String
    public let speakerLabel: String?
    public let displayText: String?
    /// 1 is the context block closest to the focused compose surface; larger
    /// values move farther away from what the user is writing.
    public let proximityRank: Int

    public init(
        text: String,
        proximityRank: Int,
        speakerLabel: String? = nil,
        displayText: String? = nil
    ) {
        self.text = text
        self.speakerLabel = speakerLabel
        self.displayText = displayText
        self.proximityRank = proximityRank
    }
}

/// App-neutral transcript evidence observed by a surface adapter.
///
/// This is deliberately an ordered host fact, not a selected prompt window.
/// ProductAdapters decide which turns are relevant, how they are paired, and
/// whether incomplete exchanges belong in product context.
public struct AgentTranscriptMessageEvidence: Equatable, Sendable {
    public enum Speaker: Equatable, Sendable {
        case user
        case agent
    }

    public let speaker: Speaker
    public let text: String

    public init(speaker: Speaker, text: String) {
        self.speaker = speaker
        self.text = text
    }
}
