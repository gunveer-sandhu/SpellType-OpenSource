/// Opaque host evidence that two context observations belong to the same
/// conversation boundary.
///
/// SurfaceAdapters derive this from host-owned identity facts. ProductAdapters
/// may use it to preserve a previously proven context frame across a skipped or
/// failed read, but must not infer continuity from `surfaceID` alone.
public struct SurfaceContextContinuityProof: Equatable, Sendable {
    private let opaqueIdentity: String

    public init(opaqueIdentity: String) {
        self.opaqueIdentity = opaqueIdentity
    }

    public static func == (
        lhs: SurfaceContextContinuityProof,
        rhs: SurfaceContextContinuityProof
    ) -> Bool {
        lhs.opaqueIdentity.utf8.elementsEqual(
            rhs.opaqueIdentity.utf8
        )
    }
}

/// Proof that the surface adapter completed the context read represented by an
/// evidence value.
public struct SurfaceContextReadProof: Equatable, Sendable {
    public let continuityProof: SurfaceContextContinuityProof?

    public init(
        continuityProof: SurfaceContextContinuityProof?
    ) {
        self.continuityProof = continuityProof
    }
}

/// A mechanically known omission from an otherwise usable context read.
public enum SurfaceContextOmission: Equatable, Sendable {
    /// The adapter read the newest complete host facts, but bounded surface
    /// traversal excluded older leading facts.
    case leadingFactsOutsideReadCapacity
    /// The adapter returned context whose task and turn ownership is proven,
    /// while omitting one or more host facts outside that returned context.
    case factsOmittedFromOtherwiseProvenContext
}

public enum SurfaceContextUnavailableReason: Equatable, Sendable {
    case sourceMissing
    case readFailed
    case unsupportedStructure
}

/// Facts for a requested context read that could not establish context
/// contents. A continuity proof, when present, proves only which host boundary
/// was observed; it does not turn the failed read into content evidence.
public struct SurfaceContextUnavailability: Equatable, Sendable {
    public let reason: SurfaceContextUnavailableReason
    public let continuityProof: SurfaceContextContinuityProof?

    public init(
        reason: SurfaceContextUnavailableReason,
        continuityProof: SurfaceContextContinuityProof?
    ) {
        self.reason = reason
        self.continuityProof = continuityProof
    }
}

/// Surface-owned epistemic state for host context.
///
/// The value remains host evidence. ProductAdapters still own context
/// relevance, cleanup, ordering, and prompt-window policy.
public enum SurfaceContextEvidence<Value: Equatable & Sendable>:
    Equatable,
    Sendable
{
    /// The caller intentionally skipped context extraction for this refresh.
    case notRead(continuityProof: SurfaceContextContinuityProof?)
    /// A complete read proved that the host context contains no usable facts.
    case provenEmpty(proof: SurfaceContextReadProof)
    /// A complete read produced the supplied ordered host facts.
    case proven(Value, proof: SurfaceContextReadProof)
    /// A usable read produced the supplied facts and proved a bounded
    /// mechanical omission.
    case partial(
        Value,
        proof: SurfaceContextReadProof,
        omission: SurfaceContextOmission
    )
    /// The adapter attempted the read but could not establish its contents.
    case unavailable(SurfaceContextUnavailability)

    public var readState: SurfaceContextReadState {
        switch self {
        case .notRead(let continuityProof):
            return .notRead(continuityProof: continuityProof)
        case .provenEmpty(let proof):
            return .provenEmpty(proof: proof)
        case .proven(_, let proof):
            return .proven(proof: proof)
        case .partial(_, let proof, let omission):
            return .partial(proof: proof, omission: omission)
        case .unavailable(let unavailability):
            return .unavailable(unavailability)
        }
    }

    /// The value supplied by a proven or partial read. `provenEmpty` is
    /// intentionally represented by nil because this generic contract cannot
    /// manufacture an empty value for arbitrary `Value`.
    public var provenValue: Value? {
        switch self {
        case .proven(let value, _),
             .partial(let value, _, _):
            return value
        case .notRead, .provenEmpty, .unavailable:
            return nil
        }
    }

    /// Transforms host facts without erasing the evidence that qualified the
    /// read. Surface contract builders use this when replacing adapter-local
    /// evidence values with app-neutral contract values.
    public func map<MappedValue: Equatable & Sendable>(
        _ transform: (Value) -> MappedValue
    ) -> SurfaceContextEvidence<MappedValue> {
        switch self {
        case .notRead(let continuityProof):
            return .notRead(continuityProof: continuityProof)
        case .provenEmpty(let proof):
            return .provenEmpty(proof: proof)
        case .proven(let value, let proof):
            return .proven(transform(value), proof: proof)
        case .partial(let value, let proof, let omission):
            return .partial(
                transform(value),
                proof: proof,
                omission: omission
            )
        case .unavailable(let unavailability):
            return .unavailable(unavailability)
        }
    }

}

/// Value-independent context read state used by ProductAdapters when applying
/// cache and continuity policy.
public enum SurfaceContextReadState: Equatable, Sendable {
    case notRead(continuityProof: SurfaceContextContinuityProof?)
    case provenEmpty(proof: SurfaceContextReadProof)
    case proven(proof: SurfaceContextReadProof)
    case partial(
        proof: SurfaceContextReadProof,
        omission: SurfaceContextOmission
    )
    case unavailable(SurfaceContextUnavailability)

    public var continuityProof: SurfaceContextContinuityProof? {
        switch self {
        case .notRead(let continuityProof):
            return continuityProof
        case .provenEmpty(let proof),
             .proven(let proof),
             .partial(let proof, _):
            return proof.continuityProof
        case .unavailable(let unavailability):
            return unavailability.continuityProof
        }
    }

    public var establishesContextContents: Bool {
        switch self {
        case .provenEmpty, .proven, .partial:
            return true
        case .notRead, .unavailable:
            return false
        }
    }
}
