import SpellTypeProductAdapters

enum PlainTextPipelineSupport {
    static func contextDiagnosticFields(
        keyPrefix: String,
        diagnostics: PlainTextContextPolicyDiagnostics
    ) -> [String: String] {
        [
            "\(keyPrefix)ContextPolicy": diagnostics.contextPolicy,
            "\(keyPrefix)TailMaxWords": String(diagnostics.maxTailWords),
        ]
    }
}
