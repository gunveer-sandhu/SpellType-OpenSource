import ApplicationServices
import Foundation

let schemaVersion = 3
let freshnessDays = 30
let maxInlineValueCharacters = 4_000
let defaultLiveCaptureDepth = 128
let defaultLiveCaptureNodeBudget = 100_000
let defaultLiveCaptureChildrenLimit = 10_000

enum AXProbeCaptureScope: String {
    case focused
    case focusedWindow = "focused-window"
    case allWindows = "all-windows"
}

struct AXProbeCaptureOptions {
    let scenarioID: String
    let workflow: String
    let maxDepth: Int
    let nodeBudget: Int
    let childrenLimit: Int
    let scope: AXProbeCaptureScope
    let allowBundleMismatch: Bool
}

struct AXProbeToolError: Error {
    let message: String
    let exitCode: Int32

    init(_ message: String, exitCode: Int32 = 1) {
        self.message = message
        self.exitCode = exitCode
    }
}

struct AXCallError: Error {
    let error: AXError

    init(_ error: AXError) {
        self.error = error
    }
}

typealias AXCallResult<Value> = Result<Value, AXCallError>

struct AXProbeArchiveIdentity {
    let bundleId: String
    let surfaceId: String

    var safeBundleId: String { Self.safePathComponent(bundleId) }
    var safeSurfaceId: String { Self.safePathComponent(surfaceId) }

    static func safePathComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let scalars = value.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "_"
        }
        return String(scalars)
    }
}

enum AXProbeFixture: String {
    case slack
    case teams
    case messages

    var appName: String {
        switch self {
        case .slack: return "Slack"
        case .teams: return "Microsoft Teams"
        case .messages: return "Messages"
        }
    }

    var identityDefaults: AXProbeArchiveIdentity {
        switch self {
        case .slack:
            AXProbeArchiveIdentity(
                bundleId: "com.tinyspeck.slackmacgap",
                surfaceId: "native-slack-chat"
            )
        case .teams:
            AXProbeArchiveIdentity(
                bundleId: "com.microsoft.teams2",
                surfaceId: "native-teams-chat"
            )
        case .messages:
            AXProbeArchiveIdentity(
                bundleId: "com.apple.MobileSMS",
                surfaceId: "native-messages-chat"
            )
        }
    }
}

struct AXProbeScenario {
    let id: String
    let label: String
    let instructions: String
    let required: Bool
}

enum AXProbeScenarioCatalog {
    static func scenarios(for identity: AXProbeArchiveIdentity) -> [AXProbeScenario] {
        if identity.bundleId == "com.openai.codex",
           identity.surfaceId == "openai-desktop-unified" {
            let composerScenarios = [
                AXProbeScenario(
                    id: "openai.codex.compose.empty",
                    label: "Unified desktop Codex empty compose",
                    instructions: "Open a Codex task in the ChatGPT desktop app, focus the main Codex composer, leave it empty, then run capture.",
                    required: true
                ),
            ] + AXCodexScenarioCatalog.composerScenarios.map { scenario in
                AXProbeScenario(
                    id: scenario.id,
                    label: "Unified desktop Codex catalogued composer state",
                    instructions: "Drive separate focus, value, selection, validation, capture, recovery, and empty-validation invocations for this exact catalogued ID. Capture validation rejects any value, selection, focus, or window mismatch.",
                    required: true
                )
            }
            return composerScenarios + [
                AXProbeScenario(
                    id: "openai.codex.annotation-authoring.empty",
                    label: "Unified desktop Codex empty response-annotation comment",
                    instructions: "In one bounded phase, scroll to and drag-select the fixed assistant sentence, require the exact pre-mouse-up AXStringForTextMarkerRange proof, and press only the nearby Add to chat action. Validate and capture the focused Note editor, exact visual placeholder, landmark form, exact available controls, and pending-annotations attachment. A numbered response marker is optional corroboration because it leaves AX when its source scrolls offscreen. Recover only through Remove annotations attachment.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.annotation-authoring.edit-empty",
                    label: "Unified desktop Codex empty existing response-annotation edit",
                    instructions: "Open an existing response annotation whose optional comment is empty, then capture the focused Note editor with exact Delete, Dictate, Cancel, and disabled Save controls. This surface is encyclopedia evidence only: SpellType must fail closed until its source can be bound durably.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.annotation-authoring.multiline-draft",
                    label: "Unified desktop Codex multiline response-annotation comment at end caret",
                    instructions: "From the proven empty response-annotation editor, drive separate value, end-caret selection, validation, and capture invocations for the catalogued multiline comment.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.annotation-authoring.code-comment-draft",
                    label: "Unified desktop Codex fenced-code response-annotation comment",
                    instructions: "From the proven empty response-annotation editor, drive separate value, end-caret selection, validation, and capture invocations for the catalogued multiline comment containing a fenced Swift block and // source comment.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.annotation-authoring.multiline-mid-caret",
                    label: "Unified desktop Codex multiline response-annotation comment at mid-caret",
                    instructions: "With the exact catalogued multiline annotation comment present, drive the separate mid-caret selection phase, validate the exact UTF-16 range, then capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.annotation-authoring.multiline-selection-replacement",
                    label: "Unified desktop Codex multiline response-annotation comment with replacement selection",
                    instructions: "With the exact catalogued multiline annotation comment present, drive the separate selected-text replacement range, validate the exact UTF-16 range, then capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.annotation-authoring.absent",
                    label: "Unified desktop Codex response-annotation authoring recovered absent",
                    instructions: "After exact Remove annotations attachment recovery, capture proof that there is no annotation authoring popup, no Note editor, no pending-annotations attachment, and the unique main composer is exact-empty.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.transcript.response-annotations-collapsed",
                    label: "Unified desktop Codex response annotations collapsed",
                    instructions: "Open a Codex task with a response-annotations user turn and leave its exact annotation-count pop-up collapsed, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.transcript.response-annotations-expanded",
                    label: "Unified desktop Codex response annotations expanded",
                    instructions: "With one response-annotations turn visible, drive separate exact expand, validate, capture, collapse, and collapsed-validation invocations.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.transcript.inline-code-comments",
                    label: "Unified desktop Codex inline code-review comments",
                    instructions: "Open a completed Codex response with inline code-review comments visible, focus the main composer, and capture the focused window. Validation requires the exact top-level icon, counted comment summary, visible View rows, and optional counted Show more row.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.transcript.markdown-table",
                    label: "Unified desktop Codex Markdown table response",
                    instructions: "Open a Codex task with a rendered Markdown table inside a retained assistant turn, focus the empty main composer, and capture the focused window. Validation requires a transcript-scoped semantic row-major grid with exact cell coordinates and duplicate references; surrounding table controls are not part of the content proof.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.transcript.completed-controls",
                    label: "Unified desktop Codex completed transcript controls",
                    instructions: "Open a completed Codex task whose latest user and assistant turns expose Copy message plus Continue in new chat from here (Continue in new task from here in older versions) or Fork from this point, focus the main composer, then run a focused-window capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.codex.transcript.active-no-controls",
                    label: "Unified desktop Codex active transcript without controls",
                    instructions: "Open an actively running Codex task before the latest turn controls appear, focus the main composer, then run a focused-window capture to prove the active progress-row and incomplete-response structure.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.chat.embedded.empty",
                    label: "Unified desktop embedded Chat empty compose",
                    instructions: "Open the Chat side panel inside the ChatGPT desktop app, focus the exact Message ChatGPT editor, leave it empty, then capture with focused-window or all-windows scope. Validation requires exact placeholder, selection, focus, form, and product-boundary proof.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.chat.embedded.existing-draft",
                    label: "Unified desktop embedded Chat existing draft",
                    instructions: "Open the Chat side panel, type exactly 'This is a temporary SpellType probe sentence' in the exact Message ChatGPT editor, keep the caret at the end, then capture with focused-window or all-windows scope.",
                    required: true
                ),
                AXProbeScenario(
                    id: "openai.chat.detached.existing-draft",
                    label: "Unified desktop detached Chat existing draft",
                    instructions: "Open Chat in a separate ChatGPT window, type exactly 'This is a temporary SpellType probe sentence' in the exact Message ChatGPT editor, keep the caret at the end, then run an all-windows capture.",
                    required: true
                ),
            ]
        }

        if identity.bundleId == "com.tinyspeck.slackmacgap" {
            return [
                AXProbeScenario(
                    id: "slack.channel.compose.empty",
                    label: "Slack channel empty compose",
                    instructions: "Open a Slack channel, focus the main message composer, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.channel.compose.existing-draft",
                    label: "Slack channel existing draft",
                    instructions: "Open a Slack channel, type a multi-word draft in the main composer, focus the composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.channel.compose.multiline-draft",
                    label: "Slack channel multiline draft",
                    instructions: "Open a Slack channel, type a controlled draft spanning multiple lines in the main composer, focus the composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.channel.compose.long-draft",
                    label: "Slack channel long draft",
                    instructions: "Open a Slack channel, type a long controlled paragraph in the main composer, focus the composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.channel.compose.selection-replacement",
                    label: "Slack channel active selection",
                    instructions: "Open a Slack channel, focus the main composer with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.channel.compose.formatting-active",
                    label: "Slack channel formatting-active draft",
                    instructions: "Open a Slack channel, enable a formatting control such as bold or list, focus the composer with controlled text, run select-focused with --location end --length 0, verify there is no selected text, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.dm.compose",
                    label: "Slack 1:1 DM empty compose",
                    instructions: "Open a 1:1 direct message, focus the main composer, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.dm.compose.existing-draft",
                    label: "Slack 1:1 DM existing draft",
                    instructions: "Open a 1:1 direct message, type a controlled draft in the main composer, focus the composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.dm.compose.selection-replacement",
                    label: "Slack 1:1 DM active selection",
                    instructions: "Open a 1:1 direct message, focus the main composer with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.group-dm.compose.empty",
                    label: "Slack group DM empty compose",
                    instructions: "Open a group direct message, focus the main composer, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.group-dm.compose.existing-draft",
                    label: "Slack group DM existing draft",
                    instructions: "Open a group direct message, type a controlled draft in the main composer, focus the composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.group-dm.compose.selection-replacement",
                    label: "Slack group DM active selection",
                    instructions: "Open a group direct message, focus the main composer with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.app-dm.compose.empty",
                    label: "Slack app DM empty compose",
                    instructions: "Open a Slack app or bot direct message such as Slackbot, focus the composer, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.app-dm.compose.existing-draft",
                    label: "Slack app DM existing draft",
                    instructions: "Open a Slack app or bot direct message such as Slackbot, type a controlled draft, focus the composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.thread.reply.empty",
                    label: "Slack thread empty reply",
                    instructions: "Open a thread side panel, focus the thread reply composer, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.thread.reply.existing-draft",
                    label: "Slack thread existing draft",
                    instructions: "Open a thread side panel, type a controlled reply draft, focus the reply composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.thread.reply.selection-replacement",
                    label: "Slack thread active selection",
                    instructions: "Open a thread side panel, focus the reply composer with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.thread.reply.also-send-to-channel",
                    label: "Slack thread also-send enabled",
                    instructions: "Open a thread side panel, enable Also send to channel, type a controlled reply draft, focus the reply composer, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.threads.inbox.multiple",
                    label: "Slack Threads inbox with multiple threads",
                    instructions: "Open Slack's Threads view with multiple expanded thread cards visible, make sure no inline reply composer is focused, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.threads.inbox.long-collapsed",
                    label: "Slack Threads inbox long collapsed thread",
                    instructions: "Open Slack's Threads view with a long thread showing Slack's compressed replies affordance such as Show more replies; do not expand it before capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.threads.inbox.long-expanded",
                    label: "Slack Threads inbox long expanded thread",
                    instructions: "Open Slack's Threads view with a long thread already expanded by the user so the additional replies are visible, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.threads.inbox.mixed-collapsed-expanded",
                    label: "Slack Threads inbox mixed collapsed and expanded threads",
                    instructions: "Open Slack's Threads view with at least one compressed long thread and one expanded/open thread visible, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.threads.inbox.reply.empty",
                    label: "Slack Threads inbox empty inline reply",
                    instructions: "Open Slack's Threads view, focus an inline thread reply composer, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.threads.inbox.reply.existing-draft",
                    label: "Slack Threads inbox existing inline reply",
                    instructions: "Open Slack's Threads view, focus an inline thread reply composer with a controlled draft, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.threads.inbox.reply.selection-replacement",
                    label: "Slack Threads inbox inline reply selection",
                    instructions: "Open Slack's Threads view, focus an inline thread reply composer with a controlled draft, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.compose.selection-replacement",
                    label: "Slack generic compose active selection",
                    instructions: "Focus any Slack composer with controlled text and select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.new-message.modal.empty",
                    label: "Slack new-message modal empty",
                    instructions: "Open Slack's new-message surface, leave recipient/body empty or at the first editable field, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.new-message.modal.with-recipient",
                    label: "Slack new-message modal with recipient",
                    instructions: "Open Slack's new-message surface, choose a controlled recipient or channel, focus the body composer text area rather than the window or To field, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.message-edit.existing-draft",
                    label: "Slack message edit existing draft",
                    instructions: "Open edit mode on a controlled Slack message, focus the edit composer with the existing text, run select-focused with --location end --length 0, verify selectedRange is at the text end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.message-edit.selection-replacement",
                    label: "Slack message edit active selection",
                    instructions: "Open edit mode on a controlled Slack message, select a chunk inside the edit composer, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "slack.search.field.focused",
                    label: "Slack search field focused",
                    instructions: "Close any new-message modal, focus Slack's search field with controlled text or empty state, verify the focused element is the search field, then run capture to support no-autocomplete routing.",
                    required: true
                ),
            ]
        }

        if identity.bundleId == "com.microsoft.teams2" {
            return [
                AXProbeScenario(
                    id: "teams.channel.compose.empty",
                    label: "Teams channel empty compose",
                    instructions: "Open a Teams community/channel surface, focus the channel composer, leave it empty or placeholder-only, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.channel.compose.existing-draft",
                    label: "Teams channel existing draft",
                    instructions: "Open a Teams channel, type a controlled draft in the composer, keep the caret at the end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.channel.compose.selection-replacement",
                    label: "Teams channel active selection",
                    instructions: "Open a Teams channel, focus the channel composer with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.group-chat.compose.empty",
                    label: "Teams group chat empty compose",
                    instructions: "Open a Teams group chat, focus the main composer, leave it empty or placeholder-only, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.group-chat.compose.existing-draft",
                    label: "Teams group chat existing draft",
                    instructions: "Open a Teams group chat, type a controlled draft in the composer, keep the caret at the end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.group-chat.compose.selection-replacement",
                    label: "Teams group chat active selection",
                    instructions: "Open a Teams group chat, focus the composer with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.direct-chat.compose.empty",
                    label: "Teams direct chat empty compose",
                    instructions: "Open a Teams 1:1 chat, focus the main composer, leave it empty or placeholder-only, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.direct-chat.compose.existing-draft",
                    label: "Teams direct chat existing draft",
                    instructions: "Open a Teams 1:1 chat, type a controlled draft in the composer, keep the caret at the end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.direct-chat.compose.selection-replacement",
                    label: "Teams direct chat active selection",
                    instructions: "Open a Teams 1:1 chat, focus the composer with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.reply-with-quote.compose.empty",
                    label: "Teams reply-with-quote empty compose",
                    instructions: "Hover a Teams message, click its Reply with quote action so the composer changes to quoted-reply mode, leave the reply body empty or placeholder-only, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.reply-with-quote.compose.existing-draft",
                    label: "Teams reply-with-quote existing draft",
                    instructions: "Open Teams reply-with-quote mode, type a controlled reply body below the quote, keep the caret at the end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.reply-with-quote.compose.selection-replacement",
                    label: "Teams reply-with-quote active selection",
                    instructions: "Open Teams reply-with-quote mode with a controlled reply body, select a chunk inside the reply body, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.new-message.empty",
                    label: "Teams new-message empty compose",
                    instructions: "Open Teams' new-message flow before choosing a recipient, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.new-message.with-recipient",
                    label: "Teams new-message with recipient",
                    instructions: "Open Teams' new-message flow, choose a controlled recipient, focus the body composer, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.find-in-chat.focused",
                    label: "Teams find-in-chat focused",
                    instructions: "Open Teams' find-in-current-chat panel, focus its search field, then run capture to support no-autocomplete routing.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.global-search.focused",
                    label: "Teams global search focused",
                    instructions: "Focus Teams' global search box, then run capture to support no-autocomplete routing.",
                    required: true
                ),
                AXProbeScenario(
                    id: "teams.compose.selection-replacement",
                    label: "Teams generic compose active selection",
                    instructions: "Focus any Teams composer with controlled text and select a chunk inside the draft, then run capture.",
                    required: true
                ),
            ]
        }

        if identity.bundleId == "com.apple.MobileSMS" {
            return [
                AXProbeScenario(
                    id: "messages.existing-chat.compose.empty",
                    label: "Messages existing chat empty compose",
                    instructions: "Open an existing Messages conversation, focus the message body field, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "messages.existing-chat.compose.existing-draft",
                    label: "Messages existing chat existing draft",
                    instructions: "Open an existing Messages conversation, type a controlled draft in the message body field, keep the caret at the end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "messages.existing-chat.compose.selection-replacement",
                    label: "Messages existing chat active selection",
                    instructions: "Open an existing Messages conversation, focus the message body field with controlled text, select a chunk inside the draft, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "messages.reply.compose.empty",
                    label: "Messages reply empty compose",
                    instructions: "Choose Reply on a controlled message so Messages opens the reply transcript, focus the reply body field, leave it empty, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "messages.reply.compose.existing-draft",
                    label: "Messages reply existing draft",
                    instructions: "Choose Reply on a controlled message, type a controlled reply draft, keep the caret at the end, then run capture.",
                    required: true
                ),
                AXProbeScenario(
                    id: "messages.search.focused",
                    label: "Messages search focused",
                    instructions: "Focus Messages' Search field, then run capture to support no-autocomplete routing.",
                    required: true
                ),
                AXProbeScenario(
                    id: "messages.new-message.empty",
                    label: "Messages new-message empty recipient",
                    instructions: "Open Messages' new-message flow before choosing a recipient, focus the To field, then run capture.",
                    required: true
                ),
            ]
        }

        return [
            AXProbeScenario(
                id: "focused.default",
                label: "Focused editable surface",
                instructions: "Focus the target editable surface in the host app, then run capture.",
                required: true
            ),
        ]
    }
}

struct Rect {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct ArchivedTextValue {
    let inlineText: String
    let length: Int
    let isTruncated: Bool
    let fullValuePath: String?
}

struct LiveCaptureResult {
    let captureID: String
    let bundleId: String
    let scenarioID: String
    let focusedNodeID: String
    let status: String
    let incompleteReason: String?
    let nodeCount: Int
    let attributeCount: Int
    let parameterizedAttributeCount: Int
    let actionCount: Int
    let textSurfaceCount: Int
    let caretGeometryCount: Int
    let lineGeometryCount: Int
    let windowCount: Int
    let capabilityCount: Int
    let chromiumAccessibilityActivation: AXProbeChromiumAccessibilityActivationReport
}

struct CaptureCounters {
    var nodes = 0
    var attributes = 0
    var parameterizedAttributes = 0
    var actions = 0
    var textSurfaces = 0
    var caretGeometry = 0
    var lineGeometry = 0
    var windows = 0
    var capabilities = 0
}

struct CapturedElement {
    let nodeID: String
    let element: AXUIElement
    let depth: Int
}

struct AXChildReference {
    let element: AXUIElement
    let sourceAttribute: String
    let sourceIndex: Int
}

struct NodeSummary {
    let role: String?
    let subrole: String?
    let identifier: String?
    let domIdentifier: String?
    let title: String?
    let description: String?
    let valueText: String?
    let frame: Rect?
}

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
