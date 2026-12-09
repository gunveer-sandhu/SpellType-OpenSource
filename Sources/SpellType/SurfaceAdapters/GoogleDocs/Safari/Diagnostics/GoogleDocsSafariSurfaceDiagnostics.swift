import CoreGraphics
import Foundation
import SpellTypeDiagnostics
import SpellTypeSuggestionHandoff

extension GoogleDocsSurfaceDiagnostics {
    static func recordSafariPasteProof(
        result: String,
        reason: String,
        text: String,
        textLength: Int,
        surfaceID: String,
        beforePlacement: SuggestionPlacement?,
        afterPlacement: SuggestionPlacement?,
        appBundleId: String = "com.apple.Safari"
    ) {
        #if DEBUG
        guard isEnabled else { return }
        var fields: [String: String] = [
            "result": result,
            "reason": reason,
            "text": text,
            "textLength": String(textLength),
            "surfaceID": surfaceID,
            "beforeCaretRect": beforePlacement.map(caretRectField) ?? "nil",
            "afterCaretRect": afterPlacement.map(caretRectField) ?? "nil",
        ]
        if let beforePlacement, let afterPlacement {
            fields["caretDeltaX"] = String(format: "%.1f", afterPlacement.caretRect.minX - beforePlacement.caretRect.minX)
            fields["caretDeltaY"] = String(format: "%.1f", afterPlacement.caretRect.minY - beforePlacement.caretRect.minY)
        }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.safari.surface.pasteProof",
            subsystem: "surface.googleDocs.safari",
            appBundleId: appBundleId,
            fields: fields
        ))
        #else
        _ = result
        _ = reason
        _ = text
        _ = textLength
        _ = surfaceID
        _ = beforePlacement
        _ = afterPlacement
        _ = appBundleId
        #endif
    }

    static func recordSafariPasteDispatched(
        textLength: Int,
        surfaceID: String,
        revisionId: UInt64,
        appBundleId: String = "com.apple.Safari"
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.safari.surface.injection.dispatched",
            subsystem: "surface.googleDocs.safari",
            appBundleId: appBundleId,
            fields: [
                "completionKind": "pasteCommandPosted",
                "proofState": "pending",
                "textLength": String(textLength),
                "surfaceID": surfaceID,
                "revisionId": String(revisionId),
            ]
        ))
        #else
        _ = textLength
        _ = surfaceID
        _ = revisionId
        _ = appBundleId
        #endif
    }

    static func recordSafariPasteAccepted(
        textLength: Int,
        surfaceID: String,
        revisionId: UInt64,
        appBundleId: String = "com.apple.Safari"
    ) {
        #if DEBUG
        guard isEnabled else { return }
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.safari.surface.injection.accepted",
            subsystem: "surface.googleDocs.safari",
            appBundleId: appBundleId,
            fields: [
                "completionKind": "postPasteCaretProof",
                "textLength": String(textLength),
                "surfaceID": surfaceID,
                "revisionId": String(revisionId),
            ]
        ))
        #else
        _ = textLength
        _ = surfaceID
        _ = revisionId
        _ = appBundleId
        #endif
    }

    static func recordSafariFontSizeProof(
        outcome: GoogleDocsSafariFontSizeProofOutcome,
        surfaceID: String,
        appBundleId: String = "com.apple.Safari"
    ) {
        #if DEBUG
        guard isEnabled else { return }
        let fields = safariFontSizeProofFields(
            outcome: outcome,
            surfaceID: surfaceID
        )
        DevelopmentDiagnostics.shared.record(DevelopmentDiagnosticEvent(
            name: "googleDocs.safari.surface.fontSizeProof",
            subsystem: "surface.googleDocs.safari",
            appBundleId: appBundleId,
            fields: fields
        ))
        #else
        _ = outcome
        _ = surfaceID
        _ = appBundleId
        #endif
    }

    static func safariFontSizeProofFields(
        outcome: GoogleDocsSafariFontSizeProofOutcome,
        surfaceID: String
    ) -> [String: String] {
        if let proof = outcome.proof {
            return [
                "result": proof.stored ? "stored" : "retainedExisting",
                "surfaceID": surfaceID,
                "text": proof.text,
                "caretDeltaX": String(format: "%.1f", proof.caretDeltaX),
                "fontName": proof.fontName,
                "lineHeight": String(format: "%.1f", proof.lineHeight),
                "fontSize": String(format: "%.1f", proof.fontSize),
                "sampleWidth": String(format: "%.1f", proof.sampleWidth),
            ]
        }
        return [
            "result": "ignored",
            "ignoredReason": outcome.ignoredReason ?? "unknown",
            "surfaceID": surfaceID,
        ]
    }

    @_spi(Validation)
    public static func safariIgnoredFontSizeProofDiagnosticFields(
        ignoredReason: String,
        surfaceID: String
    ) -> [String: String] {
        safariFontSizeProofFields(
            outcome: .ignored(reason: ignoredReason),
            surfaceID: surfaceID
        )
    }

}
