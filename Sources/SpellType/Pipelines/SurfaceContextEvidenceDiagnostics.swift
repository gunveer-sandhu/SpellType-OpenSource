import SpellTypeSurfaceProductContracts

enum SurfaceContextEvidenceDiagnostics {
    static func fields<Value>(
        _ evidence: SurfaceContextEvidence<Value>,
        prefix: String
    ) -> [String: String] where Value: Equatable & Sendable {
        let readState = evidence.readState
        var fields: [String: String] = [
            "\(prefix).readState": readStateDescription(readState),
            "\(prefix).continuityProofAvailable":
                RuntimePipelineDiagnostics.bool(
                    readState.continuityProof != nil
                ),
        ]
        switch readState {
        case .partial(_, let omission):
            fields["\(prefix).omission"] =
                omissionDescription(omission)
        case .unavailable(let unavailability):
            fields["\(prefix).unavailableReason"] =
                unavailableReasonDescription(
                    unavailability.reason
                )
        case .notRead, .provenEmpty, .proven:
            break
        }
        return fields
    }

    private static func readStateDescription(
        _ readState: SurfaceContextReadState
    ) -> String {
        switch readState {
        case .notRead:
            return "notRead"
        case .provenEmpty:
            return "provenEmpty"
        case .proven:
            return "proven"
        case .partial:
            return "partial"
        case .unavailable:
            return "unavailable"
        }
    }

    private static func omissionDescription(
        _ omission: SurfaceContextOmission
    ) -> String {
        switch omission {
        case .leadingFactsOutsideReadCapacity:
            return "leadingFactsOutsideReadCapacity"
        case .factsOmittedFromOtherwiseProvenContext:
            return "factsOmittedFromOtherwiseProvenContext"
        }
    }

    private static func unavailableReasonDescription(
        _ reason: SurfaceContextUnavailableReason
    ) -> String {
        switch reason {
        case .sourceMissing:
            return "sourceMissing"
        case .readFailed:
            return "readFailed"
        case .unsupportedStructure:
            return "unsupportedStructure"
        }
    }
}
