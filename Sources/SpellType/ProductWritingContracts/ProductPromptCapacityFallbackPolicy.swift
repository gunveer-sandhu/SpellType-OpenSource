/// Product-owned authorization for handling a serialized prompt that cannot
/// fit the loaded model's positional capacity.
///
/// Product adapters decide whether their surrounding context is optional.
/// Writing adapters translate this policy into a concrete fallback
/// serialization value; neither AutoComplete nor ModelRuntime may invent a
/// context-removal policy or fallback formatting.
public enum ProductPromptCapacityFallbackPolicy:
    Equatable,
    Sendable
{
    /// Preserve the product-selected context. If the complete prompt cannot
    /// fit, the model request must be skipped.
    case preserveContextOrSkip

    /// When nonempty, the exact product-selected user context remains a valid
    /// causal prefix without the surrounding product context. An empty user
    /// context does not authorize a context-free model request; if the
    /// complete prompt cannot fit, it must be skipped.
    case nonemptyUserContextOnly
}
