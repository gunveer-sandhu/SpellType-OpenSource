import Darwin
import Foundation
import SpellTypeInputEvents

public enum RuntimeSurfaceProofRefreshReason: String, Sendable, Equatable {
    case appSwitch
    case mouseFocusChanged
    case caretMoved
    case viewportChanged
    case nonTextKeyCommand
    /// Bounded, debounced authoritative read after a locally projected host
    /// mutation could not be matched to the live Docs selection immediately.
    case hostTextSettled
}

/// The host lifecycle that authorized a surface-proof refresh.
///
/// Pointer capture happens before the host applies mouse-down. The matching
/// post-delivery refresh is therefore the first observation that can prove a
/// browser tab or focus change caused by that exact gesture. Carrying the
/// gesture identity keeps that authority typed instead of inferring it from a
/// diagnostic reason or timing.
public enum RuntimeSurfaceProofRefreshOrigin: Sendable, Equatable {
    case independent
    case pointerHostDelivery(gestureIdentifier: UInt64)
}

enum RuntimeSurfaceProofRefreshTrigger {
    static func reason(for event: KeystrokeEvent) -> RuntimeSurfaceProofRefreshReason? {
        switch event.type {
        case .character:
            guard isKnownSurfaceProofCommand(event) else {
                return nil
            }
            return .nonTextKeyCommand
        case .systemKey:
            return .nonTextKeyCommand
        case .backspace, .enter, .tab, .escape, .navigation, .modifier:
            return nil
        }
    }

    private static func isKnownSurfaceProofCommand(_ event: KeystrokeEvent) -> Bool {
        guard !event.affectsTextEntry,
              event.modifiers.contains(.command),
              !event.modifiers.contains(.control),
              case .character(let character) = event.type else {
            return false
        }
        return ["-", "=", "+", "0"].contains(character)
    }

    /// Commands that let the host settle onto another browser tab, window, or
    /// writable focus target. Ordinary Command/Control actions still clear an
    /// obsolete suggestion, but must not reacquire and resurrect it.
    static func requiresPostFocusBoundaryAcquisition(
        _ event: KeystrokeEvent
    ) -> Bool {
        switch event.type {
        case .tab:
            return event.modifiers.intersection([
                .command,
                .option,
                .function,
            ]).isEmpty

        case .character(let character):
            guard event.modifiers.contains(.command),
                  !event.modifiers.contains(.control),
                  !event.modifiers.contains(.option) else {
                return false
            }
            let normalized = character.lowercased()
            if normalized == "t" {
                return event.modifiers.contains(.shift)
            }
            if normalized == "r" {
                return true
            }
            return ["1", "2", "3", "4", "5", "6", "7", "8", "9"]
                .contains(normalized) ||
                ["`", "~", "[", "]", "{", "}", "w"].contains(normalized)

        case .navigation:
            let isHorizontalArrow = event.keyCode == 123 || event.keyCode == 124
            let isPageBoundary = event.keyCode == 116 || event.keyCode == 121
            return (isHorizontalArrow &&
                event.modifiers.contains([.command, .option])) ||
                (isPageBoundary && event.modifiers.contains(.control))

        case .backspace, .enter, .escape, .modifier, .systemKey:
            return false
        }
    }
}

public struct RuntimeSurfaceProofRefresh: Sendable, Equatable {
    /// Stable only for copies of one requested refresh. Unified-app adapters
    /// use it to share one semantic AX route read while the router evaluates
    /// that refresh; a separately-created refresh receives a fresh identity.
    let routingIdentifier: UUID
    let idleModelPreparationToken: AutocompleteIdleModelPreparationToken?
    public let reason: RuntimeSurfaceProofRefreshReason
    public let origin: RuntimeSurfaceProofRefreshOrigin
    public let targetBundleId: String?
    public let targetProcessIdentifier: pid_t?
    public let allowsAdapterActivation: Bool
    /// Opt-in acquisition performed before the first text mutation. The router
    /// offers these reads only to adapters that require an authoritative host
    /// baseline before they can project local input safely.
    public let isPretypingSurfaceAcquisition: Bool
    /// Latest raw host-text mutation captured for the target when this refresh
    /// was requested. Surface readers use it as the before-read side of their
    /// publication fence.
    public let hostTextMutationGenerationFence: UInt64?
    public let hostTextMutationResolutionFence: UInt64?

    public init(
        reason: RuntimeSurfaceProofRefreshReason,
        origin: RuntimeSurfaceProofRefreshOrigin = .independent,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?,
        allowsAdapterActivation: Bool = false,
        isPretypingSurfaceAcquisition: Bool = false,
        idleModelPreparationCancellationGeneration: UInt64? = nil,
        hostTextMutationGenerationFence: UInt64? = nil,
        hostTextMutationResolutionFence: UInt64? = nil
    ) {
        let routingIdentifier = UUID()
        self.routingIdentifier = routingIdentifier
        self.reason = reason
        self.origin = origin
        self.targetBundleId = targetBundleId
        self.targetProcessIdentifier = targetProcessIdentifier
        self.allowsAdapterActivation = allowsAdapterActivation
        self.isPretypingSurfaceAcquisition = isPretypingSurfaceAcquisition
        if isPretypingSurfaceAcquisition,
           let idleModelPreparationCancellationGeneration {
            self.idleModelPreparationToken = AutocompleteIdleModelPreparationToken(
                focusRoutingIdentifier: routingIdentifier,
                interactiveCancellationGeneration:
                    idleModelPreparationCancellationGeneration
            )
        } else {
            self.idleModelPreparationToken = nil
        }
        self.hostTextMutationGenerationFence = hostTextMutationGenerationFence
        self.hostTextMutationResolutionFence =
            hostTextMutationResolutionFence
    }

    /// Creates a fresh route-observation identity for one bounded retry while
    /// preserving the semantic refresh and its original idle-preparation
    /// focus token. This prevents route caches from replaying the failed first
    /// observation without turning the retry into a new product lifecycle.
    func retryingRouteSelection() -> RuntimeSurfaceProofRefresh {
        RuntimeSurfaceProofRefresh(
            routingIdentifier: UUID(),
            idleModelPreparationToken:
                idleModelPreparationToken,
            reason: reason,
            origin: origin,
            targetBundleId: targetBundleId,
            targetProcessIdentifier:
                targetProcessIdentifier,
            allowsAdapterActivation:
                allowsAdapterActivation,
            isPretypingSurfaceAcquisition:
                isPretypingSurfaceAcquisition,
            hostTextMutationGenerationFence:
                hostTextMutationGenerationFence,
            hostTextMutationResolutionFence:
                hostTextMutationResolutionFence
        )
    }

    private init(
        routingIdentifier: UUID,
        idleModelPreparationToken:
            AutocompleteIdleModelPreparationToken?,
        reason: RuntimeSurfaceProofRefreshReason,
        origin: RuntimeSurfaceProofRefreshOrigin,
        targetBundleId: String?,
        targetProcessIdentifier: pid_t?,
        allowsAdapterActivation: Bool,
        isPretypingSurfaceAcquisition: Bool,
        hostTextMutationGenerationFence: UInt64?,
        hostTextMutationResolutionFence: UInt64?
    ) {
        self.routingIdentifier = routingIdentifier
        self.idleModelPreparationToken =
            idleModelPreparationToken
        self.reason = reason
        self.origin = origin
        self.targetBundleId = targetBundleId
        self.targetProcessIdentifier =
            targetProcessIdentifier
        self.allowsAdapterActivation =
            allowsAdapterActivation
        self.isPretypingSurfaceAcquisition =
            isPretypingSurfaceAcquisition
        self.hostTextMutationGenerationFence =
            hostTextMutationGenerationFence
        self.hostTextMutationResolutionFence =
            hostTextMutationResolutionFence
    }
}

struct AutocompleteIdleModelPreparationToken: Sendable, Equatable {
    let focusRoutingIdentifier: UUID
    let interactiveCancellationGeneration: UInt64
}
