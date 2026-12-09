/// The production decoding behavior requested by AutoComplete.
///
/// Autocomplete must be stable for an unchanged prefix, so production uses the
/// model's highest-logit valid token. Stochastic sampling belongs in an
/// explicitly isolated experiment, not in the default product contract.
public enum AutocompleteDecodingStrategy: String, Equatable, Hashable, Sendable {
    case deterministicArgmax
}

/// Stable diagnostic schema identifiers. Runtime diagnostics records these
/// only in development builds; session decisions do not carry diagnostic-only
/// strings through the production hot path.
public enum AutocompleteBehaviorSchema {
    public static let generationPolicy = "deterministicArgmax-v1"
    public static let authorization = "append-only-unit-ledger-v1"
    public static let visiblePolicy = "structural-complete-unit-fitting-v3"
}

public struct AutocompleteGenerationPolicy: Equatable, Hashable, Sendable {
    public let maxChunkTokens: Int
    public let decodingStrategy: AutocompleteDecodingStrategy

    public init(
        maxChunkTokens: Int,
        decodingStrategy: AutocompleteDecodingStrategy = .deterministicArgmax
    ) {
        self.maxChunkTokens = max(1, maxChunkTokens)
        self.decodingStrategy = decodingStrategy
    }
}
