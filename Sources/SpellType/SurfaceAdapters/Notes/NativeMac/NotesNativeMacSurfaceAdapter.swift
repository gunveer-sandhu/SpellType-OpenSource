import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias NotesNativeMacSurfaceContracts = SurfaceContracts<NotesSurfaceProductContract>

@_spi(Validation) public enum NotesDraftTruthReadKind: String, Equatable, Sendable {
    case authoritative
    case projected
}

@_spi(Validation) public struct NotesNativeMacSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: NotesSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let role: String
    public let subrole: String
    public let editorIdentifier: String
    public let bodyContainerIdentifier: String
    public let readKind: NotesDraftTruthReadKind

    public init(
        product: NotesSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        role: String,
        subrole: String,
        editorIdentifier: String,
        bodyContainerIdentifier: String,
        readKind: NotesDraftTruthReadKind
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.role = role
        self.subrole = subrole
        self.editorIdentifier = editorIdentifier
        self.bodyContainerIdentifier = bodyContainerIdentifier
        self.readKind = readKind
    }
}

@_spi(Validation) public struct NotesNativeMacInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

@MainActor
public final class NotesNativeMacSurfaceAdapter {
    private struct TailProof {
        let rangeStartUTF16: Int
        let stableAnchor: String
        let previousTail: String
        let expectedTail: String
        let previousUTF16Length: Int
        let expectedUTF16Length: Int
    }

    private struct LiveObservation {
        let root: AXUIElement
        let processIdentifier: pid_t
        let window: AXUIElement
        let element: AXUIElement
        let bodyContainer: AXUIElement
        let elementIdentity: String
        let containerIdentity: String
        let windowIdentity: String
        let surfaceID: String
        var draft: String
        var draftUTF16Length: Int
        var selectedRange: NotesTextRange
        var placement: SuggestionPlacement?
        var tailProof: TailProof
    }

    private struct LiveCandidateBinding {
        let candidate: NotesFocusedEditableFinder.FocusedEditableCandidate<AXUIElement>
        let processIdentifier: pid_t
        let window: AXUIElement
        let windowIdentity: String
    }

    private var liveObservation: LiveObservation?
    private static let tailWindowCharacterCount = 160
    private static let stableAnchorCharacterCount = 32
    private static let maximumTailReadUTF16Length = 512

    public init() {}

    /// Mirrors the exact local surface projection already committed by the
    /// common NativeApp runtime. Notes does not reinterpret NSEvents here.
    /// The projection remains speculative until a bounded host tail read
    /// reconciles smart substitutions and autocorrection.
    public func applyRuntimeDraftProjection(
        processIdentifier: pid_t,
        previous: SuggestionSurfaceState,
        projected: SuggestionSurfaceState
    ) {
        guard var observation = liveObservation,
              observation.processIdentifier == processIdentifier,
              observation.surfaceID ==
                previous.surfaceID,
              projected.surfaceID ==
                previous.surfaceID,
              SuggestionTextBytes.equals(
                  observation.draft,
                  previous.draft
              ),
              observation.selectedRange.length == 0,
              observation.selectedRange.location ==
                observation.draftUTF16Length,
              let tailProof = tailProof(
                  previousDraft: previous.draft,
                  projectedDraft: projected.draft,
                  previousUTF16Length:
                    observation.draftUTF16Length
              ) else {
            invalidateDraftTruth()
            return
        }

        observation.draft = projected.draft
        observation.draftUTF16Length =
            tailProof.expectedUTF16Length
        observation.selectedRange = NotesTextRange(
            location: tailProof.expectedUTF16Length,
            length: 0
        )
        observation.placement = nil
        observation.tailProof = tailProof
        liveObservation = observation
    }

    public func projectAuthorizedInsertion(
        _ text: String,
        surfaceID: String
    ) {
        guard var observation = liveObservation,
              observation.surfaceID == surfaceID,
              !text.isEmpty,
              !text.contains(where: \.isNewline) else {
            invalidateDraftTruth()
            return
        }
        let previousDraft = observation.draft
        let projectedDraft = previousDraft + text
        guard let proof = tailProof(
            previousDraft: previousDraft,
            projectedDraft: projectedDraft,
            previousUTF16Length:
                observation.draftUTF16Length
        ) else {
            invalidateDraftTruth()
            return
        }
        observation.draft = projectedDraft
        observation.draftUTF16Length =
            proof.expectedUTF16Length
        observation.selectedRange = NotesTextRange(
            location: proof.expectedUTF16Length,
            length: 0
        )
        observation.placement = nil
        observation.tailProof = proof
        liveObservation = observation
    }

    public func invalidateDraftTruth() {
        liveObservation = nil
    }

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> NotesNativeMacSurfaceContracts? {
        let reader = LiveAXReader()
        guard let facts = authoritativeFacts(
            from: axRoot,
            revisionId: revisionId,
            reader: reader
        ) else {
            invalidateDraftTruth()
            return nil
        }
        return contracts(from: facts)
    }

    public func surfaceProductContract(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> NotesSurfaceProductContract? {
        surfaceContracts(
            from: axRoot,
            revisionId: revisionId
        )?.product
    }

    /// Ordinary typing takes this path. Once an authoritative observation has
    /// been acquired, this read never asks AX for the full note value or scans
    /// the app tree. It validates retained process/window/focus/body identity,
    /// the exact projected caret, and current placement.
    public func suggestionSurfaceState(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> SuggestionSurfaceState? {
        let reader = LiveAXReader()
        if liveObservation == nil {
            guard let facts = authoritativeFacts(
                from: axRoot,
                revisionId: revisionId,
                reader: reader
            ) else {
                return nil
            }
            return NotesSuggestionSurfaceStateBuilder
                .build(from: facts)
        }

        if let facts = projectedFacts(
                from: axRoot,
                revisionId: revisionId,
                reader: reader
        ) {
            return NotesSuggestionSurfaceStateBuilder
                .build(from: facts)
        }

        // A retained proof failure clears the observation. Reacquire the
        // authoritative full value immediately. A host-delivery race keeps the
        // observation alive and returns nil for the coordinator's bounded
        // settlement retry.
        guard liveObservation == nil,
              let facts = authoritativeFacts(
                  from: axRoot,
                  revisionId: revisionId,
                  reader: reader
              ) else {
            return nil
        }
        return NotesSuggestionSurfaceStateBuilder
            .build(from: facts)
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> NotesNativeMacSurfaceContracts? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            reader: reader
        ) else {
            return nil
        }
        return contracts(from: facts)
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> NotesNativeMacSurfaceValidationSnapshot? {
        guard let root,
              let candidate = NotesFocusedEditableFinder.find(
                  in: root,
                  reader: reader
              ),
              let facts = facts(
                  from: root,
                  candidate: candidate,
                  revisionId: revisionId,
                  reader: reader
              ),
              let contracts = contracts(from: facts) else {
            return nil
        }
        return NotesNativeMacSurfaceValidationSnapshot(
            product: contracts.product,
            suggestionSurface: contracts.suggestionSurface,
            role: candidate.role,
            subrole: candidate.subrole,
            editorIdentifier: candidate.editorIdentifier,
            bodyContainerIdentifier:
                NotesFocusedEditableFinder
                    .bodyContainerIdentifier,
            readKind: .authoritative
        )
    }

    @_spi(Validation)
    public func surfaceProductContract<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> NotesSurfaceProductContract? {
        surfaceContracts(
            from: root,
            revisionId: revisionId,
            reader: reader
        )?.product
    }

    @_spi(Validation)
    public func suggestionSurfaceState<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        guard let facts = facts(
            from: root,
            revisionId: revisionId,
            reader: reader
        ) else {
            return nil
        }
        return NotesSuggestionSurfaceStateBuilder.build(
            from: facts
        )
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        revisionId: UInt64
    ) -> NotesNativeMacInjectionTarget? {
        guard let surface = suggestionSurfaceState(
                  from: axRoot,
                  revisionId: revisionId
              ),
              let observation = liveObservation,
              observation.surfaceID == surface.surfaceID else {
            return nil
        }
        return NotesNativeMacInjectionTarget(
            surface: surface,
            element: observation.element
        )
    }

    private func authoritativeFacts(
        from root: AXUIElement?,
        revisionId: UInt64,
        reader: LiveAXReader
    ) -> NotesComposeFacts? {
        guard let root else { return nil }

        let binding: LiveCandidateBinding?
        if let observation = liveObservation,
           let retained = retainedBinding(
               root: root,
               observation: observation,
               reader: reader
           ) {
            binding = retained
        } else {
            binding = acquiredBinding(
                root: root,
                reader: reader
            )
        }
        guard let binding,
              let draft = reader.stringAttribute(
                  kAXValueAttribute,
                  from: binding.candidate.element,
                  timeout:
                    NotesExtractionDefaults
                        .axSurfaceReadTimeout
              ),
              let selectedRange = selectedTextRange(
                  from: binding.candidate.element,
                  reader: reader
              ),
              SurfaceAdapterTextSelection
                .isCollapsedAtUTF16End(
                    location: selectedRange.location,
                    length: selectedRange.length,
                    text: draft
                ) else {
            return nil
        }

        let placement = NotesPlacementExtractor.extract(
            from: binding.candidate,
            selectedRange: selectedRange,
            reader: reader
        )

        guard let postflight = bind(
                  root: root,
                  candidateElement:
                    binding.candidate.element,
                  expectedObservation: nil,
                  reader: reader
              ),
              postflight.processIdentifier ==
                binding.processIdentifier,
              reader.elementsEqual(
                  postflight.window,
                  binding.window
              ),
              postflight.candidate.elementIdentity ==
                binding.candidate.elementIdentity,
              postflight.candidate.containerIdentity ==
                binding.candidate.containerIdentity,
              selectedTextRange(
                  from: postflight.candidate.element,
                  reader: reader
              ) == selectedRange else {
            return nil
        }

        let surfaceID = NotesSurfaceIdentity.surfaceID(
            processIdentifier: binding.processIdentifier,
            windowIdentity: binding.windowIdentity,
            elementIdentity:
                binding.candidate.elementIdentity,
            containerIdentity:
                binding.candidate.containerIdentity
        )
        guard let initialTailProof = tailProof(
            previousDraft: draft,
            projectedDraft: draft,
            previousUTF16Length: draft.utf16.count
        ) else {
            return nil
        }
        liveObservation = LiveObservation(
            root: root,
            processIdentifier: binding.processIdentifier,
            window: binding.window,
            element: binding.candidate.element,
            bodyContainer: binding.candidate.bodyContainer,
            elementIdentity:
                binding.candidate.elementIdentity,
            containerIdentity:
                binding.candidate.containerIdentity,
            windowIdentity: binding.windowIdentity,
            surfaceID: surfaceID,
            draft: draft,
            draftUTF16Length: draft.utf16.count,
            selectedRange: selectedRange,
            placement: placement,
            tailProof: initialTailProof
        )
        return NotesComposeFacts(
            surfaceID: surfaceID,
            revisionId: revisionId,
            draft: draft,
            selectedRange: selectedRange,
            placement: placement
        )
    }

    private func projectedFacts(
        from root: AXUIElement?,
        revisionId: UInt64,
        reader: LiveAXReader
    ) -> NotesComposeFacts? {
        guard let root,
              var observation = liveObservation else {
            return nil
        }
        guard let binding = retainedBinding(
            root: root,
            observation: observation,
            reader: reader
        ) else {
            invalidateDraftTruth()
            return nil
        }
        guard let selectedRange = selectedTextRange(
                  from: binding.candidate.element,
                  reader: reader
              ),
              selectedRange.length == 0,
              let numberOfCharacters = reader.intAttribute(
                  kAXNumberOfCharactersAttribute,
                  from: binding.candidate.element,
                  timeout:
                    NotesExtractionDefaults
                        .axSurfaceReadTimeout
              ) else {
            invalidateDraftTruth()
            return nil
        }

        guard selectedRange.location ==
                numberOfCharacters else {
            invalidateDraftTruth()
            return nil
        }

        let proof = observation.tailProof
        guard proof.rangeStartUTF16 <=
                numberOfCharacters else {
            invalidateDraftTruth()
            return nil
        }
        let tailLength =
            numberOfCharacters -
            proof.rangeStartUTF16
        guard tailLength <=
                Self.maximumTailReadUTF16Length,
              let hostTail = reader.stringForTextRange(
                  CFRange(
                      location:
                        proof.rangeStartUTF16,
                      length: tailLength
                  ),
                  from: binding.candidate.element,
                  timeout:
                    NotesExtractionDefaults
                        .axSurfaceReadTimeout
              ),
              proof.stableAnchor.isEmpty ||
                SuggestionTextBytes.hasPrefix(
                    hostTail,
                    proof.stableAnchor
                ) else {
            invalidateDraftTruth()
            return nil
        }

        if numberOfCharacters ==
                proof.previousUTF16Length,
           proof.previousUTF16Length !=
                proof.expectedUTF16Length,
           SuggestionTextBytes.equals(
               hostTail,
               proof.previousTail
           ) {
            // The input tap projection is ahead of host delivery. Keep the
            // observation for the coordinator's bounded settlement retry.
            return nil
        }

        let exactDraft: String
        if numberOfCharacters ==
                proof.expectedUTF16Length,
           SuggestionTextBytes.equals(
               hostTail,
               proof.expectedTail
           ) {
            exactDraft = observation.draft
        } else {
            let cachedDraft = observation.draft
                as NSString
            guard proof.rangeStartUTF16 <=
                    cachedDraft.length else {
                invalidateDraftTruth()
                return nil
            }
            exactDraft =
                cachedDraft.substring(
                    to: proof.rangeStartUTF16
                ) + hostTail
        }
        guard proof.rangeStartUTF16 +
                hostTail.utf16.count ==
                numberOfCharacters,
              let nextTailProof = tailProof(
                  previousDraft: exactDraft,
                  projectedDraft: exactDraft,
                  previousUTF16Length:
                    numberOfCharacters
              ) else {
            invalidateDraftTruth()
            return nil
        }

        let placement = NotesPlacementExtractor.extract(
            from: binding.candidate,
            selectedRange: selectedRange,
            reader: reader
        )
        guard let postflight = retainedBinding(
                  root: root,
                  observation: observation,
                  reader: reader
              ),
              selectedTextRange(
                  from: postflight.candidate.element,
                  reader: reader
              ) == selectedRange,
              reader.intAttribute(
                  kAXNumberOfCharactersAttribute,
                  from:
                    postflight.candidate.element,
                  timeout:
                    NotesExtractionDefaults
                        .axSurfaceReadTimeout
              ) == numberOfCharacters,
              SuggestionTextBytes.equals(
                  reader.stringForTextRange(
                      CFRange(
                          location:
                            proof.rangeStartUTF16,
                          length: tailLength
                      ),
                      from:
                        postflight.candidate.element,
                      timeout:
                        NotesExtractionDefaults
                            .axSurfaceReadTimeout
                  ),
                  hostTail
              ),
              postflight.candidate.elementIdentity ==
                binding.candidate.elementIdentity,
              postflight.candidate.containerIdentity ==
                binding.candidate.containerIdentity else {
            invalidateDraftTruth()
            return nil
        }

        observation.draft = exactDraft
        observation.draftUTF16Length =
            numberOfCharacters
        observation.selectedRange = selectedRange
        observation.placement = placement
        observation.tailProof = nextTailProof
        liveObservation = observation
        return NotesComposeFacts(
            surfaceID: observation.surfaceID,
            revisionId: revisionId,
            draft: exactDraft,
            selectedRange: selectedRange,
            placement: placement
        )
    }

    private func acquiredBinding(
        root: AXUIElement,
        reader: LiveAXReader
    ) -> LiveCandidateBinding? {
        guard let candidate =
                NotesFocusedEditableFinder.find(
                    in: root,
                    reader: reader
                ) else {
            return nil
        }
        return bind(
            root: root,
            candidateElement: candidate.element,
            expectedObservation: nil,
            reader: reader
        )
    }

    private func retainedBinding(
        root: AXUIElement,
        observation: LiveObservation,
        reader: LiveAXReader
    ) -> LiveCandidateBinding? {
        bind(
            root: root,
            candidateElement: observation.element,
            expectedObservation: observation,
            reader: reader
        )
    }

    private func bind(
        root: AXUIElement,
        candidateElement: AXUIElement,
        expectedObservation: LiveObservation?,
        reader: LiveAXReader
    ) -> LiveCandidateBinding? {
        guard let processIdentifier = axProcessIdentifier(
                  of: root
              ),
              processIdentifier ==
                axProcessIdentifier(of: candidateElement),
              let focusedElement = reader.elementAttribute(
                  kAXFocusedUIElementAttribute,
                  from: root,
                  timeout:
                    NotesExtractionDefaults
                        .axTraversalTimeout
              ),
              reader.elementsEqual(
                  focusedElement,
                  candidateElement
              ),
              let candidate =
                NotesFocusedEditableFinder.renew(
                    candidateElement,
                    reader: reader
                ),
              reader.elementsEqual(
                  candidate.element,
                  candidateElement
              ),
              let focusedWindow = reader.elementAttribute(
                  kAXFocusedWindowAttribute,
                  from: root,
                  timeout:
                    NotesExtractionDefaults
                        .axWindowTimeout
              ),
              let elementWindow = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: candidateElement,
                  timeout:
                    NotesExtractionDefaults
                        .axWindowTimeout
              ),
              reader.elementsEqual(
                  focusedWindow,
                  elementWindow
              ),
              let windowIdentity =
                reader.stableIdentity(of: elementWindow) else {
            return nil
        }

        if let expectedObservation {
            guard reader.elementsEqual(
                      root,
                      expectedObservation.root
                  ),
                  processIdentifier ==
                    expectedObservation
                        .processIdentifier,
                  reader.elementsEqual(
                      elementWindow,
                      expectedObservation.window
                  ),
                  reader.elementsEqual(
                      candidate.bodyContainer,
                      expectedObservation.bodyContainer
                  ),
                  candidate.elementIdentity ==
                    expectedObservation.elementIdentity,
                  candidate.containerIdentity ==
                    expectedObservation.containerIdentity,
                  windowIdentity ==
                    expectedObservation.windowIdentity else {
                return nil
            }
        }

        return LiveCandidateBinding(
            candidate: candidate,
            processIdentifier: processIdentifier,
            window: elementWindow,
            windowIdentity: windowIdentity
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element?,
        revisionId: UInt64,
        reader: Reader
    ) -> NotesComposeFacts? {
        guard let root,
              let candidate = NotesFocusedEditableFinder.find(
                  in: root,
                  reader: reader
              ) else {
            return nil
        }
        return facts(
            from: root,
            candidate: candidate,
            revisionId: revisionId,
            reader: reader
        )
    }

    private func facts<Reader: AXReading>(
        from root: Reader.Element,
        candidate: NotesFocusedEditableFinder
            .FocusedEditableCandidate<Reader.Element>,
        revisionId: UInt64,
        reader: Reader
    ) -> NotesComposeFacts? {
        guard let draft = reader.stringAttribute(
                  kAXValueAttribute,
                  from: candidate.element,
                  timeout:
                    NotesExtractionDefaults
                        .axSurfaceReadTimeout
              ),
              let selectedRange = selectedTextRange(
                  from: candidate.element,
                  reader: reader
              ),
              let window = reader.elementAttribute(
                  kAXWindowAttribute,
                  from: candidate.element,
                  timeout:
                    NotesExtractionDefaults
                        .axWindowTimeout
              ),
              let rootIdentity = reader.stableIdentity(
                  of: root
              ),
              let windowIdentity = reader.stableIdentity(
                  of: window
              ) else {
            return nil
        }

        return NotesComposeFacts(
            surfaceID: NotesSurfaceIdentity.surfaceID(
                hostIdentity: rootIdentity,
                windowIdentity: windowIdentity,
                elementIdentity:
                    candidate.elementIdentity,
                containerIdentity:
                    candidate.containerIdentity
            ),
            revisionId: revisionId,
            draft: draft,
            selectedRange: selectedRange,
            placement: NotesPlacementExtractor.extract(
                from: candidate,
                selectedRange: selectedRange,
                reader: reader
            )
        )
    }

    private func contracts(
        from facts: NotesComposeFacts
    ) -> NotesNativeMacSurfaceContracts? {
        guard let product =
                NotesSurfaceProductContractBuilder.build(
                    from: facts
                ),
              let suggestionSurface =
                NotesSuggestionSurfaceStateBuilder.build(
                    from: facts
                ) else {
            return nil
        }
        return NotesNativeMacSurfaceContracts(
            product: product,
            suggestionSurface: suggestionSurface
        )
    }

    private func selectedTextRange<Reader: AXReading>(
        from element: Reader.Element,
        reader: Reader
    ) -> NotesTextRange? {
        guard let range = reader.textRangeAttribute(
            kAXSelectedTextRangeAttribute,
            from: element,
            timeout:
                NotesExtractionDefaults.axSurfaceReadTimeout
        ) else {
            return nil
        }
        return NotesTextRange(
            location: range.location,
            length: range.length
        )
    }

    private func tailProof(
        previousDraft: String,
        projectedDraft: String,
        previousUTF16Length: Int
    ) -> TailProof? {
        enum TailChange {
            case insertion(String)
            case deletion(String)
        }

        let change: TailChange
        if let insertedText =
            SuggestionTextBytes.droppingPrefix(
                previousDraft,
                from: projectedDraft
            ) {
            change = .insertion(insertedText)
        } else if let deletedText =
            SuggestionTextBytes.droppingPrefix(
                projectedDraft,
                from: previousDraft
            ) {
            change = .deletion(deletedText)
        } else {
            return nil
        }
        let changedText: String
        switch change {
        case .insertion(let text),
             .deletion(let text):
            changedText = text
        }
        guard !changedText.contains(
                  where: \.isNewline
              ) else {
            return nil
        }

        let windowCharacterCount = min(
            previousDraft.count,
            Self.tailWindowCharacterCount
        )
        let windowStart = previousDraft.index(
            previousDraft.endIndex,
            offsetBy: -windowCharacterCount
        )
        let previousWindow = String(
            previousDraft[windowStart...]
        )
        let previousWindowUTF16Length =
            previousWindow.utf16.count
        let rangeStartUTF16 =
            previousUTF16Length -
            previousWindowUTF16Length
        guard rangeStartUTF16 >= 0,
              rangeStartUTF16 <=
                previousUTF16Length else {
            return nil
        }

        let previousTail = previousWindow
        let expectedTail: String
        let projectedUTF16Length: Int
        switch change {
        case .insertion(let insertedText):
            expectedTail =
                previousTail + insertedText
            projectedUTF16Length =
                previousUTF16Length +
                insertedText.utf16.count
        case .deletion(let deletedText):
            guard let shortenedTail =
                SuggestionTextBytes.droppingSuffix(
                    deletedText,
                    from: previousTail
                ) else {
                return nil
            }
            expectedTail = shortenedTail
            projectedUTF16Length =
                previousUTF16Length -
                deletedText.utf16.count
        }
        guard previousTail.utf16.count <=
                Self
                    .maximumTailReadUTF16Length,
              expectedTail.utf16.count <=
                Self
                    .maximumTailReadUTF16Length else {
            return nil
        }

        let stableAnchor =
            rangeStartUTF16 == 0
            ? ""
            : String(
                previousTail.prefix(
                    Self
                        .stableAnchorCharacterCount
                )
            )
        return TailProof(
            rangeStartUTF16: rangeStartUTF16,
            stableAnchor: stableAnchor,
            previousTail: previousTail,
            expectedTail: expectedTail,
            previousUTF16Length:
                previousUTF16Length,
            expectedUTF16Length:
                projectedUTF16Length
        )
    }

    private func axProcessIdentifier(
        of element: AXUIElement
    ) -> pid_t? {
        var processIdentifier: pid_t = 0
        guard AXUIElementGetPid(
                  element,
                  &processIdentifier
              ) == .success else {
            return nil
        }
        return processIdentifier
    }
}

@_spi(Validation)
public enum NotesSurfaceIdentity {
    public static func surfaceID(
        processIdentifier: pid_t,
        windowIdentity: String,
        elementIdentity: String,
        containerIdentity: String
    ) -> String {
        surfaceID(
            hostIdentity: String(processIdentifier),
            windowIdentity: windowIdentity,
            elementIdentity: elementIdentity,
            containerIdentity: containerIdentity
        )
    }

    public static func surfaceID(
        hostIdentity: String,
        windowIdentity: String,
        elementIdentity: String,
        containerIdentity: String
    ) -> String {
        let components = [
            hostIdentity,
            windowIdentity,
            elementIdentity,
            containerIdentity,
            NotesFocusedEditableFinder.bodyIdentifier,
            NotesFocusedEditableFinder
                .bodyContainerIdentifier,
        ]
        let digest = stableHash(
            components.joined(separator: "\u{1f}")
        )
        return "notes:\(digest)"
    }

    private static func stableHash(_ value: String) -> String {
        var hash: UInt64 =
            14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
