import SpellTypeSuggestionHandoff

extension SuggestionInjectionResult {
    static func nativeTextInjection(
        _ result: NativeTextInjectionResult,
        diagnosticFields: [String: String] = [:]
    ) -> SuggestionInjectionResult {
        #if DEBUG
        if result.succeeded {
            return .posted(reason: result.reason, diagnosticFields: diagnosticFields)
        }
        if result.attempted {
            return .failedBeforePosting(
                reason: result.reason,
                attempted: true,
                diagnosticFields: diagnosticFields
            )
        }
        return .notAttempted(reason: result.reason, diagnosticFields: diagnosticFields)
        #else
        _ = diagnosticFields
        if result.succeeded {
            return .posted(reason: result.reason)
        }
        if result.attempted {
            return .failedBeforePosting(reason: result.reason, attempted: true)
        }
        return .notAttempted(reason: result.reason)
        #endif
    }
}
