import Combine

@MainActor
final class AppCompatibilityViewModel:
    ObservableObject {
    let rows: [AppCompatibilityRowPresentation]

    init(
        catalogService:
            (any AppCompatibilityCatalogServing)? =
                nil
    ) {
        let catalogService =
            catalogService ??
            AppCompatibilityCatalogService()
        rows = catalogService.rowPresentations()
    }
}
