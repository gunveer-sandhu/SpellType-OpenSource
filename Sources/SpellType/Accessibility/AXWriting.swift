import ApplicationServices
import Foundation

public protocol AXWriting {
    associatedtype Element

    func setSelectedText(_ text: String, in element: Element, timeout: Float) -> AXTextWriteResult
}

public struct AXTextWriteResult: Equatable, Sendable {
    public let attempted: Bool
    public let succeeded: Bool
    public let axErrorCode: Int?
    public let axErrorName: String

    public init(
        attempted: Bool,
        succeeded: Bool,
        axErrorCode: Int?,
        axErrorName: String
    ) {
        self.attempted = attempted
        self.succeeded = succeeded
        self.axErrorCode = axErrorCode
        self.axErrorName = axErrorName
    }

    public init(axError: AXError) {
        self.init(
            attempted: true,
            succeeded: axError == .success,
            axErrorCode: Int(axError.rawValue),
            axErrorName: String(describing: axError)
        )
    }

    public static let cancelledBeforeAttempt = AXTextWriteResult(
        attempted: false,
        succeeded: false,
        axErrorCode: nil,
        axErrorName: "cancelledBeforeAttempt"
    )

    public static func notAttempted(reason: String) -> AXTextWriteResult {
        AXTextWriteResult(
            attempted: false,
            succeeded: false,
            axErrorCode: nil,
            axErrorName: reason
        )
    }
}

public struct LiveAXWriter: AXWriting {
    public typealias Element = AXUIElement

    public init() {}

    public func setSelectedText(_ text: String, in element: AXUIElement, timeout: Float) -> AXTextWriteResult {
        AXUIElementSetMessagingTimeout(element, timeout)
        let result = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        return AXTextWriteResult(axError: result)
    }
}
