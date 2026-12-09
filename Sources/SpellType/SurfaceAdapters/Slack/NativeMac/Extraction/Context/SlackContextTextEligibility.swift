import ApplicationServices
import Foundation
import SpellTypeAccessibility

enum SlackContextTextEligibility {
    static func isMessageBodyContainer<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        let classes = reader.stringListAttribute(
            "AXDOMClassList",
            from: element,
            timeout: SlackExtractionDefaults.axSurfaceReadTimeout
        ) ?? []
        return classes.contains(where: isRichTextClass)
    }

    static func isMessageBodyText<Reader: AXReading>(
        _ element: Reader.Element,
        reader: Reader
    ) -> Bool {
        var current: Reader.Element? = element

        for _ in 0..<SlackExtractionDefaults.contextTextAncestorLimit {
            guard let element = current else { return false }
            let classes = reader.stringListAttribute(
                "AXDOMClassList",
                from: element,
                timeout: SlackExtractionDefaults.axSurfaceReadTimeout
            ) ?? []

            if classes.contains(where: isRichTextClass) {
                return true
            }
            if classes.contains(where: isKnownNonMessageContextClass) {
                return false
            }

            current = reader.elementAttribute(
                kAXParentAttribute,
                from: element,
                timeout: SlackExtractionDefaults.axTraversalTimeout
            )
        }

        return false
    }

    private static func isRichTextClass(_ value: String) -> Bool {
        value.hasPrefix("p-rich_text")
    }

    private static func isKnownNonMessageContextClass(_ value: String) -> Bool {
        value == "c-timestamp" ||
            value == "c-message__reply_bar_description" ||
            value == "c-message_list__day_divider__label__pill" ||
            value.hasPrefix("p-message_pane__foreword")
    }
}
