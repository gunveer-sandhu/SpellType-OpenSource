import ApplicationServices
import Darwin
import Dispatch
import Foundation
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public struct CodexCapturedResponseSelection: Equatable, Sendable {
    public let processIdentifier: pid_t
    public let selectedExcerpt: String
    public let selectedExcerptUTF16Range: Range<Int>
    public let originatingUserTurn: CodexUserTurn
    public let originatingAssistantMessage: String
    /// Ephemeral, content-independent identity for one physical selection
    /// gesture. It is stable while the annotation draft changes.
    public let sourceSelectionIdentity: String

    public init(
        processIdentifier: pid_t,
        selectedExcerpt: String,
        selectedExcerptUTF16Range: Range<Int>,
        originatingUserTurn: CodexUserTurn,
        originatingAssistantMessage: String,
        sourceSelectionIdentity: String
    ) {
        self.processIdentifier = processIdentifier
        self.selectedExcerpt = selectedExcerpt
        self.selectedExcerptUTF16Range = selectedExcerptUTF16Range
        self.originatingUserTurn = originatingUserTurn
        self.originatingAssistantMessage = originatingAssistantMessage
        self.sourceSelectionIdentity = sourceSelectionIdentity
    }

    public static func == (
        lhs: CodexCapturedResponseSelection,
        rhs: CodexCapturedResponseSelection
    ) -> Bool {
        lhs.processIdentifier == rhs.processIdentifier &&
            SuggestionTextBytes.equals(
                lhs.selectedExcerpt,
                rhs.selectedExcerpt
            ) &&
            lhs.selectedExcerptUTF16Range ==
                rhs.selectedExcerptUTF16Range &&
            codexUserTurnsExactlyEqual(
                lhs.originatingUserTurn,
                rhs.originatingUserTurn
            ) &&
            SuggestionTextBytes.equals(
                lhs.originatingAssistantMessage,
                rhs.originatingAssistantMessage
            ) &&
            SuggestionTextBytes.equals(
                lhs.sourceSelectionIdentity,
                rhs.sourceSelectionIdentity
            )
    }
}

@_spi(Validation)
public struct CodexResponseSelectionCaptureCandidate: Equatable, Sendable {
    public let processIdentifier: pid_t
    public let windowIdentity: String
    public let responseAnchorIdentity: String
    public let selectedExcerpt: String
    public let selectedExcerptUTF16Range: Range<Int>
    public let originatingUserTurn: CodexUserTurn
    public let originatingAssistantMessage: String
    public let isSelectionCorroborated: Bool

    public init(
        processIdentifier: pid_t,
        windowIdentity: String,
        responseAnchorIdentity: String,
        selectedExcerpt: String,
        selectedExcerptUTF16Range: Range<Int>,
        originatingUserTurn: CodexUserTurn,
        originatingAssistantMessage: String,
        isSelectionCorroborated: Bool = false
    ) {
        self.processIdentifier = processIdentifier
        self.windowIdentity = windowIdentity
        self.responseAnchorIdentity = responseAnchorIdentity
        self.selectedExcerpt = selectedExcerpt
        self.selectedExcerptUTF16Range = selectedExcerptUTF16Range
        self.originatingUserTurn = originatingUserTurn
        self.originatingAssistantMessage = originatingAssistantMessage
        self.isSelectionCorroborated = isSelectionCorroborated
    }

    public static func == (
        lhs: CodexResponseSelectionCaptureCandidate,
        rhs: CodexResponseSelectionCaptureCandidate
    ) -> Bool {
        lhs.processIdentifier == rhs.processIdentifier &&
            SuggestionTextBytes.equals(
                lhs.windowIdentity,
                rhs.windowIdentity
            ) &&
            SuggestionTextBytes.equals(
                lhs.responseAnchorIdentity,
                rhs.responseAnchorIdentity
            ) &&
            SuggestionTextBytes.equals(
                lhs.selectedExcerpt,
                rhs.selectedExcerpt
            ) &&
            lhs.selectedExcerptUTF16Range ==
                rhs.selectedExcerptUTF16Range &&
            codexUserTurnsExactlyEqual(
                lhs.originatingUserTurn,
                rhs.originatingUserTurn
            ) &&
            SuggestionTextBytes.equals(
                lhs.originatingAssistantMessage,
                rhs.originatingAssistantMessage
            ) &&
            lhs.isSelectionCorroborated ==
                rhs.isSelectionCorroborated
    }
}

private func codexUserTurnsExactlyEqual(
    _ lhs: CodexUserTurn,
    _ rhs: CodexUserTurn
) -> Bool {
    switch (lhs, rhs) {
    case (.text(let lhsText), .text(let rhsText)):
        return SuggestionTextBytes.equals(lhsText, rhsText)
    case (
        .responseAnnotations(let lhsAnnotations),
        .responseAnnotations(let rhsAnnotations)
    ):
        return lhsAnnotations.count == rhsAnnotations.count
    case (.text, .responseAnnotations),
         (.responseAnnotations, .text):
        return false
    }
}

public enum CodexResponseAnnotationPopupBindingOutcome:
    String,
    Equatable,
    Sendable
{
    case bound
    case alreadyBound
    case missingCapture
    case expired
    case unsealed
    case processMismatch
    case windowMismatch
    case popupIdentityMismatch
}

/// Content-free proof returned when the runtime binds a completed response
/// selection to Codex' create-annotation popup.
public struct CodexResponseAnnotationPopupBindingResult:
    Equatable,
    Sendable
{
    public let outcome: CodexResponseAnnotationPopupBindingOutcome
    public let latestObservationSequence: UInt64?
    public let captureProcessMatched: Bool
    public let focusedWindowProcessMatched: Bool
    public let windowMatched: Bool

    public var isBound: Bool {
        outcome == .bound || outcome == .alreadyBound
    }

    fileprivate init(
        outcome: CodexResponseAnnotationPopupBindingOutcome,
        latestObservationSequence: UInt64?,
        captureProcessMatched: Bool,
        focusedWindowProcessMatched: Bool,
        windowMatched: Bool
    ) {
        self.outcome = outcome
        self.latestObservationSequence = latestObservationSequence
        self.captureProcessMatched = captureProcessMatched
        self.focusedWindowProcessMatched = focusedWindowProcessMatched
        self.windowMatched = windowMatched
    }
}

/// Content-free state used by the runtime's one-event-per-gesture diagnostics.
public struct CodexResponseSelectionSettlementFacts: Equatable, Sendable {
    public let latestObservationSequence: UInt64?
    public let selectionIdentifierMatched: Bool
    public let processIdentifierMatched: Bool
    public let sequenceMatchedLatest: Bool
    public let hasCorroboratedWindow: Bool
    public let isStableSuccessfulProof: Bool

    fileprivate init(
        latestObservationSequence: UInt64?,
        selectionIdentifierMatched: Bool,
        processIdentifierMatched: Bool,
        sequenceMatchedLatest: Bool,
        hasCorroboratedWindow: Bool,
        isStableSuccessfulProof: Bool
    ) {
        self.latestObservationSequence = latestObservationSequence
        self.selectionIdentifierMatched = selectionIdentifierMatched
        self.processIdentifierMatched = processIdentifierMatched
        self.sequenceMatchedLatest = sequenceMatchedLatest
        self.hasCorroboratedWindow = hasCorroboratedWindow
        self.isStableSuccessfulProof = isStableSuccessfulProof
    }
}

/// Content-free ownership token for one sealed response selection. Async
/// runtime work can retain this token and prove that the same selection still
/// owns the pending annotation transition before publishing its result.
public struct CodexResponseSelectionCaptureIdentity:
    Equatable,
    Sendable
{
    public let selectionIdentifier: UInt64
    public let processIdentifier: pid_t
    public let latestObservationSequence: UInt64

    fileprivate init(
        selectionIdentifier: UInt64,
        processIdentifier: pid_t,
        latestObservationSequence: UInt64
    ) {
        self.selectionIdentifier = selectionIdentifier
        self.processIdentifier = processIdentifier
        self.latestObservationSequence = latestObservationSequence
    }
}

/// Lock-backed transient bridge between Codex' WebArea selection lifecycle and
/// the response-annotation editor that replaces it. The store never logs
/// content and every read revalidates process and focused window. The short
/// expiry applies only while waiting for popup activation; a proven popup
/// binding remains valid until an incompatible process, window, or reset.
public final class CodexResponseSelectionCaptureStore: @unchecked Sendable {
    private struct GestureState {
        let identifier: UInt64
        let physicalGestureIdentifier: UInt64
        let processIdentifier: pid_t
        var latestCompletedSequence: UInt64
        var responseAnchorIdentity: String?
        var capture: CodexCapturedResponseSelection?
        var windowIdentity: String?
        var expiresAtUptimeNanoseconds: UInt64?
        var stableSuccessfulObservationSequence: UInt64?
        var isAmbiguous: Bool
        var isSealed: Bool
        var isBoundToAnnotationPopup: Bool
        var boundAnnotationIdentity: String?
        var boundAnnotationEditor: AXUIElement?
        var boundAnnotationEditorValidationIdentity: String?
    }

    private static let defaultTimeoutNanoseconds: UInt64 = 60_000_000_000

    private let lock = NSLock()
    private let timeoutNanoseconds: UInt64
    private let uptimeNanoseconds: @Sendable () -> UInt64
    private var nextSelectionIdentifier: UInt64 = 1
    private var gesture: GestureState?

    public convenience init() {
        self.init(
            timeoutNanoseconds: Self.defaultTimeoutNanoseconds,
            uptimeNanoseconds: { DispatchTime.now().uptimeNanoseconds }
        )
    }

    @_spi(Validation)
    public init(
        timeoutNanoseconds: UInt64,
        uptimeNanoseconds: @escaping @Sendable () -> UInt64
    ) {
        self.timeoutNanoseconds = max(1, timeoutNanoseconds)
        self.uptimeNanoseconds = uptimeNanoseconds
    }

    /// Begins a new physical selection gesture and invalidates every earlier
    /// selection before any delayed AX read can finish.
    @discardableResult
    public func beginSelectionGesture(
        processIdentifier: pid_t,
        physicalGestureIdentifier: UInt64
    ) -> UInt64? {
        guard processIdentifier > 0, physicalGestureIdentifier > 0 else {
            clear()
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        let identifier = nextSelectionIdentifier
        nextSelectionIdentifier &+= 1
        gesture = GestureState(
            identifier: identifier,
            physicalGestureIdentifier: physicalGestureIdentifier,
            processIdentifier: processIdentifier,
            latestCompletedSequence: 0,
            responseAnchorIdentity: nil,
            capture: nil,
            windowIdentity: nil,
            expiresAtUptimeNanoseconds: nil,
            stableSuccessfulObservationSequence: nil,
            isAmbiguous: false,
            isSealed: false,
            isBoundToAnnotationPopup: false,
            boundAnnotationIdentity: nil,
            boundAnnotationEditor: nil,
            boundAnnotationEditorValidationIdentity: nil
        )
        return identifier
    }

    /// Freezes a completed selected-marker proof while Codex activates its
    /// separate annotation popup. Sealing is process-bound and rejects every
    /// delayed sample from the completed generation.
    @discardableResult
    public func sealCompletedSelection(
        processIdentifier: pid_t? = nil
    ) -> Bool {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }
        guard var gesture,
              !gesture.isAmbiguous,
              let capture = gesture.capture,
              processIdentifier == nil ||
                processIdentifier == gesture.processIdentifier,
              capture.processIdentifier == gesture.processIdentifier,
              gesture.stableSuccessfulObservationSequence ==
                gesture.latestCompletedSequence else {
            self.gesture = nil
            return false
        }
        if gesture.isBoundToAnnotationPopup {
            return gesture.isSealed
        }
        guard let expiresAt = gesture.expiresAtUptimeNanoseconds,
              now <= expiresAt else {
            self.gesture = nil
            return false
        }
        if gesture.isSealed {
            return true
        }
        gesture.isSealed = true
        self.gesture = gesture
        return true
    }

    /// Commits a corroborated host read. Delayed results cannot cross gesture
    /// or sequence boundaries. A newer pointer observation is authoritative
    /// even when the user dragged back to a shorter selection; repeated
    /// settlement reads for the same observation may only extend the excerpt.
    @discardableResult
    @_spi(Validation)
    public func record(
        _ candidate: CodexResponseSelectionCaptureCandidate,
        selectionIdentifier: UInt64,
        physicalGestureIdentifier: UInt64,
        observationSequence: UInt64
    ) -> Bool {
        recordOutcome(
            candidate,
            selectionIdentifier: selectionIdentifier,
            physicalGestureIdentifier: physicalGestureIdentifier,
            observationSequence: observationSequence
        ) == .captured
    }

    func recordOutcome(
        _ candidate: CodexResponseSelectionCaptureCandidate,
        selectionIdentifier: UInt64,
        physicalGestureIdentifier: UInt64,
        observationSequence: UInt64
    ) -> CodexResponseSelectionCaptureAttemptOutcome {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }
        guard var gesture else {
            return .storeMissingGesture
        }
        guard gesture.identifier == selectionIdentifier else {
            return .storeSelectionIdentifierMismatch
        }
        guard gesture.physicalGestureIdentifier ==
                physicalGestureIdentifier else {
            return .storePhysicalGestureMismatch
        }
        guard gesture.processIdentifier ==
                candidate.processIdentifier else {
            return .storeProcessMismatch
        }
        guard !gesture.isAmbiguous else {
            return .storeAmbiguous
        }
        guard !gesture.isSealed else {
            return .storeAlreadySealed
        }
        guard observationSequence >=
                gesture.latestCompletedSequence else {
            return .storeStaleObservation
        }
        let isNewerObservation =
            observationSequence > gesture.latestCompletedSequence

        let responseAnchorChanged =
            gesture.responseAnchorIdentity.map {
                !SuggestionTextBytes.equals(
                    $0,
                    candidate.responseAnchorIdentity
                )
            } ?? false
        let windowChanged =
            gesture.windowIdentity.map {
                !SuggestionTextBytes.equals(
                    $0,
                    candidate.windowIdentity
                )
            } ?? false
        let originatingExchangeChanged = gesture.capture.map {
            !codexUserTurnsExactlyEqual(
                $0.originatingUserTurn,
                candidate.originatingUserTurn
            ) ||
                !SuggestionTextBytes.equals(
                    $0.originatingAssistantMessage,
                    candidate.originatingAssistantMessage
                )
        } ?? false
        if responseAnchorChanged ||
            windowChanged ||
            originatingExchangeChanged {
            if gesture.stableSuccessfulObservationSequence != nil {
                gesture.capture = nil
                gesture.responseAnchorIdentity = nil
                gesture.windowIdentity = nil
                gesture.expiresAtUptimeNanoseconds = nil
                gesture.stableSuccessfulObservationSequence = nil
                gesture.isAmbiguous = true
                self.gesture = gesture
                return .storeStableSourceChanged
            }
            // A single early AX sample is provisional. Chromium can briefly
            // expose the selection that preceded this drag; a later sample may
            // replace it until one owner/exchange is proven twice.
            gesture.capture = nil
            gesture.responseAnchorIdentity = nil
            gesture.windowIdentity = nil
            gesture.expiresAtUptimeNanoseconds = nil
            gesture.stableSuccessfulObservationSequence = nil
        }

        if let currentCapture = gesture.capture {
            if !isNewerObservation,
               !Self.range(
                   candidate.selectedExcerptUTF16Range,
                   contains: currentCapture.selectedExcerptUTF16Range
               ) {
                self.gesture = gesture
                return .storeNonExtendingReplay
            }
        }

        let selectedExcerpt = candidate.selectedExcerpt
        let selectedExcerptUTF16Range =
            candidate.selectedExcerptUTF16Range
        let originatingUserTurn = candidate.originatingUserTurn
        let originatingAssistantMessage =
            candidate.originatingAssistantMessage
        guard !selectedExcerpt.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              Self.isValid(originatingUserTurn),
              !originatingAssistantMessage.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              let exactSelectedExcerpt = Self.exactUTF16Slice(
                  selectedExcerptUTF16Range,
                  in: originatingAssistantMessage
              ),
              SuggestionTextBytes.equals(
                  exactSelectedExcerpt,
                  selectedExcerpt
              ) else {
            self.gesture = gesture
            return .storeInvalidCandidate
        }

        let nextCapture = CodexCapturedResponseSelection(
            processIdentifier: candidate.processIdentifier,
            selectedExcerpt: selectedExcerpt,
            selectedExcerptUTF16Range: selectedExcerptUTF16Range,
            originatingUserTurn: originatingUserTurn,
            originatingAssistantMessage: originatingAssistantMessage,
            sourceSelectionIdentity: "codex-selection-\(gesture.identifier)"
        )
        let isRepeatedStableProof =
            candidate.isSelectionCorroborated ||
            (
                observationSequence ==
                    gesture.latestCompletedSequence &&
                gesture.capture == nextCapture
            )
        gesture.latestCompletedSequence = observationSequence
        gesture.responseAnchorIdentity = candidate.responseAnchorIdentity
        gesture.windowIdentity = candidate.windowIdentity
        gesture.capture = nextCapture
        gesture.expiresAtUptimeNanoseconds = now &+ timeoutNanoseconds
        gesture.stableSuccessfulObservationSequence =
            isRepeatedStableProof ? observationSequence : nil
        self.gesture = gesture
        return .captured
    }

    /// Promotes one provisional delivered-drag capture only after pointer-up
    /// proves that the same observation was the final drag in the exact
    /// physical gesture. The reader snapshots selected-marker truth before
    /// release; this gesture fence replaces a post-release marker reread that
    /// Chromium cannot satisfy.
    @discardableResult
    func confirmFinalDeliveredDrag(
        selectionIdentifier: UInt64,
        physicalGestureIdentifier: UInt64,
        processIdentifier: pid_t,
        observationSequence: UInt64
    ) -> Bool {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }
        guard var gesture,
              gesture.identifier == selectionIdentifier,
              gesture.physicalGestureIdentifier ==
                physicalGestureIdentifier,
              gesture.processIdentifier == processIdentifier,
              gesture.latestCompletedSequence ==
                observationSequence,
              gesture.capture != nil,
              gesture.windowIdentity != nil,
              !gesture.isAmbiguous,
              !gesture.isSealed,
              let expiresAt = gesture.expiresAtUptimeNanoseconds,
              now <= expiresAt else {
            return false
        }
        gesture.stableSuccessfulObservationSequence =
            observationSequence
        self.gesture = gesture
        return true
    }

    private static func range(
        _ outer: Range<Int>,
        contains inner: Range<Int>
    ) -> Bool {
        outer.lowerBound <= inner.lowerBound &&
            outer.upperBound >= inner.upperBound
    }

    private static func exactUTF16Slice(
        _ range: Range<Int>,
        in text: String
    ) -> String? {
        guard range.lowerBound >= 0,
              range.lowerBound < range.upperBound,
              range.upperBound <= text.utf16.count else {
            return nil
        }
        let utf16 = text.utf16
        let lowerUTF16 = utf16.index(
            utf16.startIndex,
            offsetBy: range.lowerBound
        )
        let upperUTF16 = utf16.index(
            utf16.startIndex,
            offsetBy: range.upperBound
        )
        guard let lowerBound = String.Index(
                  lowerUTF16,
                  within: text
              ),
              let upperBound = String.Index(
                  upperUTF16,
                  within: text
              ) else {
            return nil
        }
        return String(text[lowerBound..<upperBound])
    }

    /// Promotes the sealed, short-lived selection only after the runtime proves
    /// Codex' create-mode response-annotation editor and its focused window.
    /// The resulting binding has no wall-clock expiry.
    @discardableResult
    public func bindToResponseAnnotationPopup(
        processIdentifier: pid_t,
        focusedWindow: AXUIElement?,
        annotationEditor: AXUIElement?,
        annotationIdentity: String
    ) -> CodexResponseAnnotationPopupBindingResult {
        guard processIdentifier > 0,
              let focusedWindow,
              let annotationEditor else {
            clear()
            return CodexResponseAnnotationPopupBindingResult(
                outcome: .popupIdentityMismatch,
                latestObservationSequence: nil,
                captureProcessMatched: false,
                focusedWindowProcessMatched: false,
                windowMatched: false
            )
        }
        var focusedWindowProcessIdentifier = pid_t(0)
        let focusedWindowProcessMatched =
            AXUIElementGetPid(
                focusedWindow,
                &focusedWindowProcessIdentifier
            ) == .success &&
            focusedWindowProcessIdentifier == processIdentifier
        var annotationEditorProcessIdentifier = pid_t(0)
        let annotationEditorProcessMatched =
            AXUIElementGetPid(
                annotationEditor,
                &annotationEditorProcessIdentifier
            ) == .success &&
            annotationEditorProcessIdentifier == processIdentifier
        return bindToResponseAnnotationPopup(
            processIdentifier: processIdentifier,
            focusedWindowProcessMatched: focusedWindowProcessMatched,
            windowIdentity: Self.windowIdentity(focusedWindow),
            annotationIdentity: annotationIdentity,
            annotationEditor: annotationEditor,
            annotationEditorValidationIdentity: nil,
            annotationEditorProcessMatched:
                annotationEditorProcessMatched
        )
    }

    @_spi(Validation)
    @discardableResult
    public func bindToResponseAnnotationPopup(
        processIdentifier: pid_t,
        focusedWindowProcessMatched: Bool,
        windowIdentity: String,
        annotationIdentity: String =
            "response-annotations-attachment:1",
        annotationEditorIdentity: String = "validation-editor"
    ) -> CodexResponseAnnotationPopupBindingResult {
        bindToResponseAnnotationPopup(
            processIdentifier: processIdentifier,
            focusedWindowProcessMatched: focusedWindowProcessMatched,
            windowIdentity: windowIdentity,
            annotationIdentity: annotationIdentity,
            annotationEditor: nil,
            annotationEditorValidationIdentity:
                annotationEditorIdentity,
            annotationEditorProcessMatched: true
        )
    }

    private func bindToResponseAnnotationPopup(
        processIdentifier: pid_t,
        focusedWindowProcessMatched: Bool,
        windowIdentity: String,
        annotationIdentity: String,
        annotationEditor: AXUIElement?,
        annotationEditorValidationIdentity: String?,
        annotationEditorProcessMatched: Bool
    ) -> CodexResponseAnnotationPopupBindingResult {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }

        let latestObservationSequence =
            gesture?.latestCompletedSequence
        guard var gesture, let capture = gesture.capture,
              !gesture.isAmbiguous else {
            self.gesture = nil
            return CodexResponseAnnotationPopupBindingResult(
                outcome: .missingCapture,
                latestObservationSequence: latestObservationSequence,
                captureProcessMatched: false,
                focusedWindowProcessMatched:
                    focusedWindowProcessMatched,
                windowMatched: false
            )
        }

        let captureProcessMatched =
            gesture.processIdentifier == processIdentifier &&
            capture.processIdentifier == processIdentifier
        let windowMatched = SuggestionTextBytes.equals(
            gesture.windowIdentity,
            Optional(windowIdentity)
        )
        let result: CodexResponseAnnotationPopupBindingResult
        if !captureProcessMatched || !focusedWindowProcessMatched {
            result = bindingResult(
                outcome: .processMismatch,
                gesture: gesture,
                captureProcessMatched: captureProcessMatched,
                focusedWindowProcessMatched:
                    focusedWindowProcessMatched,
                windowMatched: windowMatched
            )
            self.gesture = nil
            return result
        }
        guard windowMatched else {
            result = bindingResult(
                outcome: .windowMismatch,
                gesture: gesture,
                captureProcessMatched: true,
                focusedWindowProcessMatched: true,
                windowMatched: false
            )
            self.gesture = nil
            return result
        }
        guard annotationEditorProcessMatched,
              !annotationIdentity.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty,
              (annotationEditor != nil) !=
                (annotationEditorValidationIdentity != nil) else {
            result = bindingResult(
                outcome: .popupIdentityMismatch,
                gesture: gesture,
                captureProcessMatched: true,
                focusedWindowProcessMatched: true,
                windowMatched: true
            )
            self.gesture = nil
            return result
        }
        guard gesture.isSealed else {
            result = bindingResult(
                outcome: .unsealed,
                gesture: gesture,
                captureProcessMatched: true,
                focusedWindowProcessMatched: true,
                windowMatched: true
            )
            self.gesture = nil
            return result
        }
        if gesture.isBoundToAnnotationPopup {
            guard SuggestionTextBytes.equals(
                      gesture.boundAnnotationIdentity,
                      Optional(annotationIdentity)
                  ),
                  Self.boundAnnotationEditorMatches(
                      gesture: gesture,
                      annotationEditor: annotationEditor,
                      annotationEditorValidationIdentity:
                        annotationEditorValidationIdentity
                  ) else {
                result = bindingResult(
                    outcome: .popupIdentityMismatch,
                    gesture: gesture,
                    captureProcessMatched: true,
                    focusedWindowProcessMatched: true,
                    windowMatched: true
                )
                self.gesture = nil
                return result
            }
            return bindingResult(
                outcome: .alreadyBound,
                gesture: gesture,
                captureProcessMatched: true,
                focusedWindowProcessMatched: true,
                windowMatched: true
            )
        }
        guard let expiresAt = gesture.expiresAtUptimeNanoseconds,
              now <= expiresAt else {
            result = bindingResult(
                outcome: .expired,
                gesture: gesture,
                captureProcessMatched: true,
                focusedWindowProcessMatched: true,
                windowMatched: true
            )
            self.gesture = nil
            return result
        }

        gesture.expiresAtUptimeNanoseconds = nil
        gesture.isBoundToAnnotationPopup = true
        gesture.boundAnnotationIdentity = annotationIdentity
        gesture.boundAnnotationEditor = annotationEditor
        gesture.boundAnnotationEditorValidationIdentity =
            annotationEditorValidationIdentity
        self.gesture = gesture
        return bindingResult(
            outcome: .bound,
            gesture: gesture,
            captureProcessMatched: true,
            focusedWindowProcessMatched: true,
            windowMatched: true
        )
    }

    public func settlementFacts(
        selectionIdentifier: UInt64,
        processIdentifier: pid_t,
        observationSequence: UInt64
    ) -> CodexResponseSelectionSettlementFacts {
        lock.lock()
        defer { lock.unlock() }
        guard let gesture else {
            return CodexResponseSelectionSettlementFacts(
                latestObservationSequence: nil,
                selectionIdentifierMatched: false,
                processIdentifierMatched: false,
                sequenceMatchedLatest: false,
                hasCorroboratedWindow: false,
                isStableSuccessfulProof: false
            )
        }
        let selectionIdentifierMatched =
            gesture.identifier == selectionIdentifier
        let processIdentifierMatched =
            gesture.processIdentifier == processIdentifier
        let sequenceMatchedLatest =
            gesture.latestCompletedSequence == observationSequence
        return CodexResponseSelectionSettlementFacts(
            latestObservationSequence: gesture.latestCompletedSequence,
            selectionIdentifierMatched: selectionIdentifierMatched,
            processIdentifierMatched: processIdentifierMatched,
            sequenceMatchedLatest: sequenceMatchedLatest,
            hasCorroboratedWindow:
                gesture.capture != nil &&
                gesture.windowIdentity != nil &&
                !gesture.isAmbiguous,
            isStableSuccessfulProof:
                selectionIdentifierMatched &&
                processIdentifierMatched &&
                sequenceMatchedLatest &&
                gesture.stableSuccessfulObservationSequence ==
                    observationSequence
        )
    }

    public func currentSelection(
        processIdentifier: pid_t,
        focusedWindow: AXUIElement?,
        annotationEditor: AXUIElement?,
        annotationIdentity: String
    ) -> CodexCapturedResponseSelection? {
        guard processIdentifier > 0,
              let focusedWindow,
              let annotationEditor else {
            return nil
        }
        return currentSelection(
            processIdentifier: processIdentifier,
            windowIdentity: Self.windowIdentity(focusedWindow),
            annotationIdentity: annotationIdentity,
            annotationEditor: annotationEditor,
            annotationEditorValidationIdentity: nil
        )
    }

    @_spi(Validation)
    public func currentSelection(
        processIdentifier: pid_t,
        windowIdentity: String
    ) -> CodexCapturedResponseSelection? {
        currentSelection(
            processIdentifier: processIdentifier,
            windowIdentity: windowIdentity,
            annotationIdentity: nil,
            annotationEditor: nil,
            annotationEditorValidationIdentity: nil
        )
    }

    @_spi(Validation)
    public func currentSelection(
        processIdentifier: pid_t,
        windowIdentity: String,
        annotationIdentity: String,
        annotationEditorIdentity: String
    ) -> CodexCapturedResponseSelection? {
        currentSelection(
            processIdentifier: processIdentifier,
            windowIdentity: windowIdentity,
            annotationIdentity: annotationIdentity,
            annotationEditor: nil,
            annotationEditorValidationIdentity:
                annotationEditorIdentity
        )
    }

    private func currentSelection(
        processIdentifier: pid_t,
        windowIdentity: String,
        annotationIdentity: String?,
        annotationEditor: AXUIElement?,
        annotationEditorValidationIdentity: String?
    ) -> CodexCapturedResponseSelection? {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }
        guard var gesture,
              gesture.processIdentifier == processIdentifier,
              SuggestionTextBytes.equals(
                  gesture.windowIdentity,
                  Optional(windowIdentity)
              ),
              let capture = gesture.capture,
              !gesture.isAmbiguous else {
            return nil
        }
        if gesture.isBoundToAnnotationPopup {
            guard SuggestionTextBytes.equals(
                      gesture.boundAnnotationIdentity,
                      annotationIdentity
                  ),
                  Self.boundAnnotationEditorMatches(
                      gesture: gesture,
                      annotationEditor: annotationEditor,
                      annotationEditorValidationIdentity:
                        annotationEditorValidationIdentity
                  ) else {
                return nil
            }
        } else {
            guard let expiresAt = gesture.expiresAtUptimeNanoseconds,
                  now <= expiresAt else {
                self.gesture = nil
                return nil
            }
            gesture.expiresAtUptimeNanoseconds = now &+ timeoutNanoseconds
        }
        self.gesture = gesture
        return capture
    }

    /// Content-free proof used while the already-bound annotation editor is
    /// active. It never refreshes expiry or mutates the capture.
    public func boundPopupCaptureMatches(
        processIdentifier: pid_t,
        focusedWindow: AXUIElement?,
        annotationEditor: AXUIElement?,
        annotationIdentity: String?
    ) -> Bool {
        guard processIdentifier > 0,
              let focusedWindow,
              let annotationEditor,
              let annotationIdentity else {
            return false
        }
        return boundPopupCaptureMatches(
            processIdentifier: processIdentifier,
            windowIdentity: Self.windowIdentity(focusedWindow),
            annotationIdentity: annotationIdentity,
            annotationEditor: annotationEditor,
            annotationEditorValidationIdentity: nil
        )
    }

    @_spi(Validation)
    public func boundPopupCaptureMatches(
        processIdentifier: pid_t,
        windowIdentity: String,
        annotationIdentity: String,
        annotationEditorIdentity: String
    ) -> Bool {
        boundPopupCaptureMatches(
            processIdentifier: processIdentifier,
            windowIdentity: windowIdentity,
            annotationIdentity: annotationIdentity,
            annotationEditor: nil,
            annotationEditorValidationIdentity:
                annotationEditorIdentity
        )
    }

    private func boundPopupCaptureMatches(
        processIdentifier: pid_t,
        windowIdentity: String,
        annotationIdentity: String,
        annotationEditor: AXUIElement?,
        annotationEditorValidationIdentity: String?
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let gesture,
              gesture.isBoundToAnnotationPopup,
              gesture.processIdentifier == processIdentifier,
              SuggestionTextBytes.equals(
                  gesture.windowIdentity,
                  Optional(windowIdentity)
              ),
              SuggestionTextBytes.equals(
                  gesture.boundAnnotationIdentity,
                  Optional(annotationIdentity)
              ),
              gesture.capture?.processIdentifier == processIdentifier,
              Self.boundAnnotationEditorMatches(
                  gesture: gesture,
                  annotationEditor: annotationEditor,
                  annotationEditorValidationIdentity:
                    annotationEditorValidationIdentity
              ),
              !gesture.isAmbiguous else {
            return false
        }
        return true
    }

    private static func boundAnnotationEditorMatches(
        gesture: GestureState,
        annotationEditor: AXUIElement?,
        annotationEditorValidationIdentity: String?
    ) -> Bool {
        if let boundEditor = gesture.boundAnnotationEditor,
           let annotationEditor,
           gesture.boundAnnotationEditorValidationIdentity == nil,
           annotationEditorValidationIdentity == nil {
            return CFEqual(boundEditor, annotationEditor)
        }
        if let boundValidationIdentity =
                gesture.boundAnnotationEditorValidationIdentity,
           let annotationEditorValidationIdentity,
           gesture.boundAnnotationEditor == nil,
           annotationEditor == nil {
            return SuggestionTextBytes.equals(
                boundValidationIdentity,
                annotationEditorValidationIdentity
            )
        }
        return false
    }

    public func clear() {
        lock.lock()
        gesture = nil
        lock.unlock()
    }

    /// Clears only when delayed settlement work still owns the exact gesture
    /// and observation it sampled. A canceled task must never erase a newer
    /// selection that replaced it while the task was suspended.
    @discardableResult
    public func clearIfOwned(
        selectionIdentifier: UInt64,
        processIdentifier: pid_t,
        observationSequence: UInt64
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let gesture,
              gesture.identifier == selectionIdentifier,
              gesture.processIdentifier == processIdentifier,
              gesture.latestCompletedSequence ==
                observationSequence else {
            return false
        }
        self.gesture = nil
        return true
    }

    /// Clears failed work by its immutable gesture identity even when no AX
    /// candidate advanced `latestCompletedSequence`.
    @discardableResult
    func clearIfOwned(
        selectionIdentifier: UInt64,
        processIdentifier: pid_t,
        physicalGestureIdentifier: UInt64
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let gesture,
              gesture.identifier == selectionIdentifier,
              gesture.processIdentifier == processIdentifier,
              gesture.physicalGestureIdentifier ==
                physicalGestureIdentifier else {
            return false
        }
        self.gesture = nil
        return true
    }

    public var hasCapture: Bool {
        lock.lock()
        defer { lock.unlock() }
        return gesture?.capture != nil
    }

    public var hasPendingCapture: Bool {
        lock.lock()
        defer { lock.unlock() }
        return gesture?.capture != nil &&
            gesture?.isBoundToAnnotationPopup == false
    }

    public func ownsPhysicalGesture(
        _ physicalGestureIdentifier: UInt64
    ) -> Bool {
        guard physicalGestureIdentifier > 0 else {
            return false
        }
        lock.lock()
        defer { lock.unlock() }
        return gesture?
            .physicalGestureIdentifier ==
            physicalGestureIdentifier
    }

    /// Resolves only the exact gesture still owned by Surface settlement.
    /// This bridges pointer-up to the first sealed capture without extending
    /// ownership by time or by app-global state.
    func processIdentifier(
        owningPhysicalGesture physicalGestureIdentifier: UInt64
    ) -> pid_t? {
        guard physicalGestureIdentifier > 0 else {
            return nil
        }
        lock.lock()
        defer { lock.unlock() }
        guard let gesture,
              gesture.physicalGestureIdentifier ==
                physicalGestureIdentifier else {
            return nil
        }
        return gesture.processIdentifier
    }

    /// Process-only evidence retained by the existing selection/popup
    /// lifecycle. Pending selection expiry and every normal clear remain the
    /// authoritative invalidation boundaries.
    var protectedTargetProcessIdentifier: pid_t? {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }
        guard let gesture else { return nil }
        if !gesture.isBoundToAnnotationPopup,
           let expiresAt = gesture.expiresAtUptimeNanoseconds,
           now > expiresAt {
            self.gesture = nil
            return nil
        }
        guard !gesture.isAmbiguous,
              let capture = gesture.capture,
              capture.processIdentifier ==
                gesture.processIdentifier,
              gesture.isSealed else {
            return nil
        }
        if gesture.isBoundToAnnotationPopup {
            return gesture.processIdentifier
        }
        guard gesture.stableSuccessfulObservationSequence ==
                gesture.latestCompletedSequence else {
            return nil
        }
        return gesture.processIdentifier
    }

    public var hasStablePendingCapture: Bool {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }
        guard let gesture else { return false }
        if !gesture.isBoundToAnnotationPopup,
           let expiresAt =
                gesture.expiresAtUptimeNanoseconds,
           now > expiresAt {
            self.gesture = nil
            return false
        }
        return gesture.capture != nil &&
            !gesture.isBoundToAnnotationPopup &&
            gesture.isSealed &&
            gesture.stableSuccessfulObservationSequence ==
                gesture.latestCompletedSequence
    }

    public func stablePendingCaptureIdentity(
        processIdentifier: pid_t
    ) -> CodexResponseSelectionCaptureIdentity? {
        let now = uptimeNanoseconds()
        lock.lock()
        defer { lock.unlock() }
        guard let gesture,
              gesture.processIdentifier == processIdentifier,
              let expiresAt = gesture.expiresAtUptimeNanoseconds,
              now <= expiresAt,
              gesture.capture != nil,
              !gesture.isBoundToAnnotationPopup,
              gesture.isSealed,
              gesture.stableSuccessfulObservationSequence ==
                gesture.latestCompletedSequence else {
            if let gesture,
               !gesture.isBoundToAnnotationPopup,
               let expiresAt = gesture.expiresAtUptimeNanoseconds,
               now > expiresAt {
                self.gesture = nil
            }
            return nil
        }
        return CodexResponseSelectionCaptureIdentity(
            selectionIdentifier: gesture.identifier,
            processIdentifier: gesture.processIdentifier,
            latestObservationSequence:
                gesture.latestCompletedSequence
        )
    }

    public var hasBoundPopupCapture: Bool {
        lock.lock()
        defer { lock.unlock() }
        return gesture?.capture != nil &&
            gesture?.isBoundToAnnotationPopup == true
    }

    static func windowIdentity(_ window: AXUIElement) -> String {
        String(CFHash(window), radix: 16)
    }

    private func bindingResult(
        outcome: CodexResponseAnnotationPopupBindingOutcome,
        gesture: GestureState,
        captureProcessMatched: Bool,
        focusedWindowProcessMatched: Bool,
        windowMatched: Bool
    ) -> CodexResponseAnnotationPopupBindingResult {
        CodexResponseAnnotationPopupBindingResult(
            outcome: outcome,
            latestObservationSequence: gesture.latestCompletedSequence,
            captureProcessMatched: captureProcessMatched,
            focusedWindowProcessMatched: focusedWindowProcessMatched,
            windowMatched: windowMatched
        )
    }

    private static func isValid(_ userTurn: CodexUserTurn) -> Bool {
        switch userTurn {
        case .text(let text):
            return !text.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
        case .responseAnnotations(let annotations):
            return annotations.count > 0
        }
    }
}
