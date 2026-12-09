import ApplicationServices
import Foundation
import SpellTypeAccessibility
import SpellTypeSuggestionHandoff
import SpellTypeSurfaceProductContracts

public typealias ChatGPTBrowserSurfaceContracts = SurfaceContracts<ChatGPTSurfaceProductContract>

@_spi(Validation) public struct ChatGPTBrowserSurfaceValidationSnapshot: Equatable, Sendable {
    public let product: ChatGPTSurfaceProductContract
    public let suggestionSurface: SuggestionSurfaceState
    public let browserKind: ChatGPTBrowserKind
    public let pageURL: String

    public init(
        product: ChatGPTSurfaceProductContract,
        suggestionSurface: SuggestionSurfaceState,
        browserKind: ChatGPTBrowserKind,
        pageURL: String
    ) {
        self.product = product
        self.suggestionSurface = suggestionSurface
        self.browserKind = browserKind
        self.pageURL = pageURL
    }
}

@_spi(Validation) public struct ChatGPTBrowserInjectionTarget {
    public let surface: SuggestionSurfaceState
    public let element: AXUIElement

    public init(surface: SuggestionSurfaceState, element: AXUIElement) {
        self.surface = surface
        self.element = element
    }
}

public struct ChatGPTBrowserSurfaceAdapter {
    public let browserKind: ChatGPTBrowserKind

    private let nativeSurfaceAdapter: ChatGPTNativeMacSurfaceAdapter

    public init(browserKind: ChatGPTBrowserKind) {
        self.browserKind = browserKind
        self.nativeSurfaceAdapter = ChatGPTNativeMacSurfaceAdapter(
            terminalNewlineRepresentation:
                browserKind == .safari
                    ? .staticTextSentinel
                    : .none,
            fallbackTranscriptRootToFocusedAncestry: true,
            diagnosticBrowser: browserKind.rawValue
        )
    }

    public func surfaceContracts(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> ChatGPTBrowserSurfaceContracts? {
        surfaceContracts(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: LiveAXReader()
        )
    }

    public func suggestionSurfaceState(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> SuggestionSurfaceState? {
        suggestionSurfaceState(
            from: axRoot,
            pageURL: pageURL,
            revisionId: revisionId,
            reader: LiveAXReader()
        )
    }

    @_spi(Validation)
    public func surfaceContracts<Reader: AXReading>(
        from root: Reader.Element?,
        pageURL: String?,
        revisionId: UInt64,
        reader: Reader
    ) -> ChatGPTBrowserSurfaceContracts? {
        guard let pageURL = validatedPageURL(
            pageURL,
            revisionId: revisionId,
            operation: "surfaceContracts"
        ) else {
            return nil
        }
        guard let contracts = nativeSurfaceAdapter.surfaceContracts(
            from: root,
            revisionId: revisionId,
            reader: reader
        ) else {
            ChatGPTSurfaceDiagnostics.recordExtractionFailure(
                browser: browserKind.rawValue,
                source: "browser",
                phase: "nativeContractsMissing",
                revisionId: revisionId,
                fields: [
                    "pageURL": pageURL,
                ]
            )
            return nil
        }
        return browserContracts(from: contracts, pageURL: pageURL)
    }

    @_spi(Validation)
    public func surfaceValidationSnapshot<Reader: AXReading>(
        from root: Reader.Element?,
        pageURL: String?,
        revisionId: UInt64,
        reader: Reader
    ) -> ChatGPTBrowserSurfaceValidationSnapshot? {
        guard let pageURL = validatedPageURL(
                pageURL,
                revisionId: revisionId,
                operation: "surfaceValidationSnapshot"
              ),
              let contracts = nativeSurfaceAdapter.surfaceContracts(
                from: root,
                revisionId: revisionId,
                reader: reader
              ) else {
            return nil
        }
        let browserContracts = browserContracts(from: contracts, pageURL: pageURL)
        return ChatGPTBrowserSurfaceValidationSnapshot(
            product: browserContracts.product,
            suggestionSurface: browserContracts.suggestionSurface,
            browserKind: browserKind,
            pageURL: pageURL
        )
    }

    @_spi(Validation)
    public func suggestionSurfaceState<Reader: AXReading>(
        from root: Reader.Element?,
        pageURL: String?,
        revisionId: UInt64,
        reader: Reader
    ) -> SuggestionSurfaceState? {
        guard let pageURL = validatedPageURL(
            pageURL,
            revisionId: revisionId,
            operation: "suggestionSurfaceState"
        ) else {
            return nil
        }
        guard let surface = nativeSurfaceAdapter.suggestionSurfaceState(
            from: root,
            revisionId: revisionId,
            reader: reader
        ) else {
            ChatGPTSurfaceDiagnostics.recordExtractionFailure(
                browser: browserKind.rawValue,
                source: "browser",
                phase: "nativeSurfaceMissing",
                revisionId: revisionId,
                fields: [
                    "pageURL": pageURL,
                ]
            )
            return nil
        }
        return browserSurfaceState(surface, pageURL: pageURL)
    }

    func injectionTarget(
        from axRoot: AXUIElement?,
        pageURL: String?,
        revisionId: UInt64
    ) -> ChatGPTBrowserInjectionTarget? {
        guard let axRoot,
              let pageURL = validatedPageURL(
                pageURL,
                revisionId: revisionId,
                operation: "injectionTarget"
              ),
              let target = nativeSurfaceAdapter.injectionTarget(
                from: axRoot,
                revisionId: revisionId
              ) else {
            return nil
        }
        return ChatGPTBrowserInjectionTarget(
            surface: browserSurfaceState(target.surface, pageURL: pageURL),
            element: target.element
        )
    }

    private func validatedPageURL(
        _ suppliedPageURL: String?,
        revisionId: UInt64?,
        operation: String
    ) -> String? {
        guard let url = suppliedPageURL else {
            ChatGPTSurfaceDiagnostics.recordExtractionFailure(
                browser: browserKind.rawValue,
                source: "browser",
                phase: "pageURLMissing",
                revisionId: revisionId,
                fields: [
                    "operation": operation,
                ]
            )
            return nil
        }
        guard ChatGPTBrowserURLExtractor.isChatGPTURL(url) else {
            ChatGPTSurfaceDiagnostics.recordExtractionFailure(
                browser: browserKind.rawValue,
                source: "browser",
                phase: "pageURLNotChatGPT",
                revisionId: revisionId,
                fields: [
                    "operation": operation,
                    "pageURL": url,
                ]
            )
            return nil
        }
        guard let normalizedURL = ChatGPTBrowserURLExtractor.normalizedURLString(url) else {
            ChatGPTSurfaceDiagnostics.recordExtractionFailure(
                browser: browserKind.rawValue,
                source: "browser",
                phase: "pageURLNormalizationMissing",
                revisionId: revisionId,
                fields: [
                    "operation": operation,
                    "pageURL": url,
                ]
            )
            return nil
        }
        return normalizedURL
    }

    private func browserContracts(
        from contracts: ChatGPTNativeMacSurfaceContracts,
        pageURL: String
    ) -> ChatGPTBrowserSurfaceContracts {
        let surfaceID = browserSurfaceID(
            nativeSurfaceID: contracts.suggestionSurface.surfaceID,
            pageURL: pageURL
        )
        return ChatGPTBrowserSurfaceContracts(
            product: ChatGPTSurfaceProductContract(
                surfaceID: surfaceID,
                revisionId: contracts.product.revisionId,
                compose: contracts.product.compose,
                transcriptEvidence: contracts.product.transcriptEvidence
            ),
            suggestionSurface: surfaceState(
                contracts.suggestionSurface,
                surfaceID: surfaceID
            )
        )
    }

    private func browserSurfaceState(
        _ surface: SuggestionSurfaceState,
        pageURL: String
    ) -> SuggestionSurfaceState {
        surfaceState(
            surface,
            surfaceID: browserSurfaceID(
                nativeSurfaceID: surface.surfaceID,
                pageURL: pageURL
            )
        )
    }

    private func surfaceState(
        _ surface: SuggestionSurfaceState,
        surfaceID: String
    ) -> SuggestionSurfaceState {
        SuggestionSurfaceState(
            surfaceID: surfaceID,
            revisionId: surface.revisionId,
            surroundingContextObservationRevision:
                surface.surroundingContextObservationRevision,
            draft: surface.draft,
            placementReadiness: surface.placementReadiness,
            canInject: surface.canInject,
            proofKind: surface.proofKind,
            projectionBaseDraft: surface.projectionBaseDraft
        )
    }

    private func browserSurfaceID(
        nativeSurfaceID: String,
        pageURL: String
    ) -> String {
        let identity = [
            browserKind.rawValue,
            pageURL,
            nativeSurfaceID,
        ].joined(separator: "\u{1f}")
        return "chatgpt.\(browserKind.rawValue):\(stableHash(identity))"
    }

    private func stableHash(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
