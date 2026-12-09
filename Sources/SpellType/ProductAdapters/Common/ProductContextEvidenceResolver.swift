import Foundation
import SpellTypeSurfaceProductContracts

/// Product-layer resolution of one host context observation.
///
/// A successful read may preserve its conversation-boundary scope on the same
/// surface when its continuity proof is compatible with the previous read:
/// both absent, or both present and equal. Product-selected prompt context is
/// hashed with that scope later, so relevant context changes still produce a
/// new final context-frame identity. Preserving facts across an unresolved read
/// is stricter: it requires an independently matching, nonnil
/// conversation-continuity proof. Surface IDs identify compose fields; they are
/// not conversation-boundary proof.
struct ProductContextEvidenceResolution<Value: Equatable & Sendable> {
    let value: Value?
    let frameScopeID: String
}

/// Owns cross-refresh context continuity for product adapters.
///
/// SurfaceAdapters report what they read. This resolver decides whether an
/// unresolved read may retain the last product context and supplies the stable
/// scope from which the product derives its final context-frame identity.
final class ProductContextEvidenceResolver<
    Value: Equatable & Sendable
> {
    private struct CachedFrame {
        let surfaceID: String
        let readState: SurfaceContextReadState
        let value: Value?
        let frameScopeID: String
    }

    private let scope: String
    private let identityNamespace = UUID().uuidString.lowercased()
    private var nextIdentitySequence: UInt64 = 0
    private var cachedFrame: CachedFrame?

    init(scope: String) {
        self.scope = scope
    }

    func resolve(
        surfaceID: String,
        evidence: SurfaceContextEvidence<Value>
    ) -> ProductContextEvidenceResolution<Value> {
        let readState = evidence.readState
        guard readState.establishesContextContents else {
            if let cachedFrame,
               cachedFrame.surfaceID == surfaceID,
               let continuityProof = readState.continuityProof,
               cachedFrame.readState.continuityProof ==
                   continuityProof {
                return ProductContextEvidenceResolution(
                    value: cachedFrame.value,
                    frameScopeID: cachedFrame.frameScopeID
                )
            }

            // A skipped or failed read cannot preserve old context without an
            // independent host continuity proof. A nonnil proof still owns a
            // stable empty scope so repeated unresolved reads do not churn
            // the prompt frame on every refresh.
            let frameScopeID = freshFrameScopeID(
                surfaceID: surfaceID
            )
            if readState.continuityProof != nil {
                cachedFrame = CachedFrame(
                    surfaceID: surfaceID,
                    readState: readState,
                    value: nil,
                    frameScopeID: frameScopeID
                )
            } else {
                cachedFrame = nil
            }
            return ProductContextEvidenceResolution(
                value: nil,
                frameScopeID: frameScopeID
            )
        }

        let value = evidence.provenValue
        if let cachedFrame,
           cachedFrame.surfaceID == surfaceID,
           cachedFrame.readState.continuityProof ==
               readState.continuityProof {
            // Keep the boundary scope independent of raw host-context churn.
            // Product policy may discard older facts or metadata; the final
            // product frame identity incorporates only its selected context.
            let refreshedFrame = CachedFrame(
                surfaceID: surfaceID,
                readState: readState,
                value: value,
                frameScopeID: cachedFrame.frameScopeID
            )
            self.cachedFrame = refreshedFrame
            return ProductContextEvidenceResolution(
                value: value,
                frameScopeID: refreshedFrame.frameScopeID
            )
        }

        let frame = CachedFrame(
            surfaceID: surfaceID,
            readState: readState,
            value: value,
            frameScopeID: freshFrameScopeID(surfaceID: surfaceID)
        )
        cachedFrame = frame
        return ProductContextEvidenceResolution(
            value: value,
            frameScopeID: frame.frameScopeID
        )
    }

    private func freshFrameScopeID(surfaceID: String) -> String {
        nextIdentitySequence &+= 1
        if nextIdentitySequence == 0 {
            nextIdentitySequence = 1
        }
        return [
            "product-context",
            scope,
            surfaceID,
            identityNamespace,
            String(nextIdentitySequence),
        ].joined(separator: ":")
    }
}
