import SpellTypeSuggestionHandoff

public struct SurfaceContracts<ProductContract: Equatable & Sendable>: Equatable, Sendable {
    public let product: ProductContract
    public let suggestionSurface: SuggestionSurfaceState

    public init(
        product: ProductContract,
        suggestionSurface: SuggestionSurfaceState
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
    }
}
