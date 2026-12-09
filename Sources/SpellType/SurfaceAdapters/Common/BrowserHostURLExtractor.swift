import AppKit
import ApplicationServices
import Darwin
import Foundation
import SpellTypeAccessibility

fileprivate struct BrowserHostFocusSnapshot<Element> {
    let focusedElement: Element?
    let focusedWindow: Element?
}

fileprivate struct BrowserHostSelectedRoute<Element> {
    let element: Element
    let url: String?
    let selectedTabElement: Element?
}

fileprivate struct BrowserHostSelectedRouteScan<Element> {
    var addressRoute: BrowserHostSelectedRoute<Element>?
    var selectedTabElement: Element?

    var isComplete: Bool {
        addressRoute != nil &&
            selectedTabElement != nil
    }
}

public enum BrowserHostURLExtractor {
    fileprivate static func readFocusSnapshot<Reader: AXReading>(
        from root: Reader.Element,
        reader: Reader
    ) -> BrowserHostFocusSnapshot<Reader.Element> {
        BrowserHostFocusSnapshot(
            focusedElement: reader.elementAttribute(
                kAXFocusedUIElementAttribute,
                from: root,
                timeout: Defaults.traversalTimeout
            ),
            focusedWindow: reader.elementAttribute(
                kAXFocusedWindowAttribute,
                from: root,
                timeout: Defaults.traversalTimeout
            )
        )
    }

    fileprivate static func focusedWebArea<
        Reader: AXReading
    >(
        from focusedElement: Reader.Element,
        reader: Reader
    ) -> Reader.Element? {
        var current: Reader.Element? =
            focusedElement
        var depth = 0
        while let element = current,
              depth <=
                Defaults.focusAncestryMaxDepth {
            if reader.stringAttribute(
                kAXRoleAttribute,
                from: element,
                timeout:
                    Defaults.traversalTimeout
            ) == "AXWebArea" {
                return element
            }
            current = reader.elementAttribute(
                kAXParentAttribute,
                from: element,
                timeout:
                    Defaults.traversalTimeout
            )
            depth += 1
        }
        return nil
    }

    fileprivate static func webAreaURL<
        Reader: AXReading
    >(
        from webArea: Reader.Element,
        reader: Reader
    ) -> String? {
        normalizedURLString(
            reader.stringAttribute(
                "AXURL",
                from: webArea,
                timeout:
                    Defaults.traversalTimeout
            )
        )
    }

    public static func normalizedURLString(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              looksLikeURL(value) else {
            return nil
        }
        if value.hasPrefix("http://") || value.hasPrefix("https://") {
            return value
        }
        return "https://" + value
    }

    fileprivate static var validationTimeout: Float {
        Defaults.traversalTimeout
    }

    fileprivate static func findSelectedTabAddressRoute<
        Reader: AXReading
    >(
        in element: Reader.Element,
        reader: Reader
    ) -> BrowserHostSelectedRoute<Reader.Element>? {
        var visitedNodeCount = 0
        var scan =
            BrowserHostSelectedRouteScan<
                Reader.Element
            >()
        scanSelectedTabRoute(
            in: element,
            reader: reader,
            depth: 0,
            visitedNodeCount: &visitedNodeCount,
            scan: &scan
        )
        guard let addressRoute =
                scan.addressRoute else {
            return nil
        }
        return BrowserHostSelectedRoute(
            element: addressRoute.element,
            url: addressRoute.url,
            selectedTabElement:
                scan.selectedTabElement
        )
    }

    private static func scanSelectedTabRoute<Reader: AXReading>(
        in element: Reader.Element,
        reader: Reader,
        depth: Int,
        visitedNodeCount: inout Int,
        scan:
            inout BrowserHostSelectedRouteScan<
                Reader.Element
            >
    ) {
        guard depth <= Defaults.maxDepth,
              visitedNodeCount <
                Defaults.nodeBudget,
              !scan.isComplete else {
            return
        }
        visitedNodeCount += 1

        let role = reader.stringAttribute(
            kAXRoleAttribute,
            from: element,
            timeout: Defaults.traversalTimeout
        ) ?? ""
        if scan.addressRoute == nil {
            scan.addressRoute =
                selectedAddressBarRoute(
                    from: element,
                    role: role,
                    reader: reader
                )
        }
        if scan.selectedTabElement == nil,
           isSelectedBrowserTab(
               element,
               role: role,
               reader: reader
           ) {
            scan.selectedTabElement =
                element
        }
        guard !scan.isComplete else {
            return
        }

        guard let children = reader.children(
            of: element,
            timeout: Defaults.traversalTimeout
        ) else {
            return
        }

        for child in children.prefix(Defaults.childrenLimit) {
            scanSelectedTabRoute(
                in: child,
                reader: reader,
                depth: depth + 1,
                visitedNodeCount:
                    &visitedNodeCount,
                scan: &scan
            )
            if scan.isComplete {
                return
            }
        }
    }

    private static func selectedAddressBarRoute<
        Reader: AXReading
    >(
        from element: Reader.Element,
        role: String,
        reader: Reader
    ) -> BrowserHostSelectedRoute<Reader.Element>? {
        guard role == kAXTextFieldRole as String else {
            return nil
        }
        let identifier = reader.stringAttribute(
            kAXIdentifierAttribute,
            from: element,
            timeout: Defaults.traversalTimeout
        ) ?? ""
        let description = reader.stringAttribute(
            kAXDescriptionAttribute,
            from: element,
            timeout: Defaults.traversalTimeout
        ) ?? ""
        let looksLikeAddressBar =
            identifier.contains("ADDRESS_AND_SEARCH") ||
            description.localizedCaseInsensitiveContains("address and search") ||
            description.localizedCaseInsensitiveContains("smart search")
        guard looksLikeAddressBar else { return nil }
        return BrowserHostSelectedRoute(
            element: element,
            url: normalizedURLString(
                reader.stringAttribute(
                    kAXValueAttribute,
                    from: element,
                    timeout: Defaults.traversalTimeout
                )
            ),
            selectedTabElement: nil
        )
    }

    private static func isSelectedBrowserTab<
        Reader: AXReading
    >(
        _ element: Reader.Element,
        role: String,
        reader: Reader
    ) -> Bool {
        guard role == "AXRadioButton",
              reader.stringAttribute(
                  kAXSubroleAttribute,
                  from: element,
                  timeout:
                    Defaults.traversalTimeout
              ) == "AXTabButton" else {
            return false
        }
        if let isSelected =
                reader.boolAttribute(
                    kAXValueAttribute,
                    from: element,
                    timeout:
                        Defaults.traversalTimeout
                ) {
            return isSelected
        }
        return reader.stringAttribute(
            kAXIdentifierAttribute,
            from: element,
            timeout: Defaults.traversalTimeout
        )?.contains("isActive=true") == true
    }

    private static func looksLikeURL(_ value: String) -> Bool {
        if value.hasPrefix("http://") || value.hasPrefix("https://") { return true }
        guard !value.contains(" "), value.contains(".") else { return false }
        return value.first?.isLetter == true || value.first?.isNumber == true
    }

    private enum Defaults {
        static let traversalTimeout: Float = 0.025
        static let windowTimeout: Float = 0.05
        static let maxDepth = 10
        // Captured Chromium Gmail compose trees place the URL-bearing web area
        // 19 ancestors above the focused body. Keep this bounded above that
        // proven depth so physical-event routing usually avoids a window scan.
        static let focusAncestryMaxDepth = 24
        static let nodeBudget = 600
        static let childrenLimit = 80
    }
}

public struct BrowserHostProcessIdentity: Equatable, Sendable {
    public let processIdentifier: pid_t
    public let targetBundleId: String
    public let launchDateReferenceInterval: TimeInterval?

    public init(
        processIdentifier: pid_t,
        targetBundleId: String,
        launchDateReferenceInterval: TimeInterval?
    ) {
        self.processIdentifier = processIdentifier
        self.targetBundleId = targetBundleId
        self.launchDateReferenceInterval =
            launchDateReferenceInterval
    }
}

public struct BrowserHostFocusIdentity: Equatable, Sendable {
    public let focusedWindowIdentity: String?
    public let focusedElementIdentity: String?
    public let focusedWebAreaIdentity: String?
    public let selectedRouteIdentity: String?
    public let selectedTabIdentity: String?

    public init(
        focusedWindowIdentity: String?,
        focusedElementIdentity: String?,
        focusedWebAreaIdentity: String?,
        selectedRouteIdentity: String?,
        selectedTabIdentity: String?
    ) {
        self.focusedWindowIdentity =
            focusedWindowIdentity
        self.focusedElementIdentity =
            focusedElementIdentity
        self.focusedWebAreaIdentity =
            focusedWebAreaIdentity
        self.selectedRouteIdentity =
            selectedRouteIdentity
        self.selectedTabIdentity =
            selectedTabIdentity
    }
}

public struct BrowserHostRouteProof: Equatable, Sendable {
    public let url: String

    public init(url: String) {
        self.url = url
    }
}

public enum BrowserHostObservationUnavailableReason:
    String,
    Equatable,
    Sendable {
    case processUnavailable
    case processLaunchIdentityUnavailable
    case processBundleMismatch
    case focusedElementMissing
    case focusedWindowMissing
    case focusedWebAreaMissing
    case focusedIdentityUnavailable
    case routeURLMissing
}

public enum BrowserHostRouteEvidence: Equatable, Sendable {
    case available(BrowserHostRouteProof)
    case unavailable(
        BrowserHostObservationUnavailableReason
    )
}

/// One focus-scoped browser observation. Route selection and surface reads use
/// the same application root, process launch, focused window, and focused web
/// area. Callers may retain the observation across draft-only mutations, while
/// `BrowserHostObservationBinding` revalidates the proof before host reads and
/// again before publication.
@MainActor
public final class BrowserHostObservation {
    public let processIdentity:
        BrowserHostProcessIdentity
    public let focusIdentity:
        BrowserHostFocusIdentity
    public let routeEvidence:
        BrowserHostRouteEvidence

    fileprivate let root: AXUIElement
    fileprivate let focusedWebArea: AXUIElement?
    fileprivate let selectedRouteElement: AXUIElement?
    fileprivate let selectedTabElement: AXUIElement?

    fileprivate init(
        processIdentity:
            BrowserHostProcessIdentity,
        focusIdentity:
            BrowserHostFocusIdentity,
        routeEvidence:
            BrowserHostRouteEvidence,
        root: AXUIElement,
        focusedWebArea: AXUIElement?,
        selectedRouteElement: AXUIElement?,
        selectedTabElement: AXUIElement?
    ) {
        self.processIdentity = processIdentity
        self.focusIdentity = focusIdentity
        self.routeEvidence = routeEvidence
        self.root = root
        self.focusedWebArea = focusedWebArea
        self.selectedRouteElement =
            selectedRouteElement
        self.selectedTabElement =
            selectedTabElement
    }
}

/// Surface-owned access to the observation root and its publication fence.
///
/// Runtime code can bind and clear lifecycle state, but all host inspection
/// remains here. Validation is scoped to process launch plus the directly
/// observed focused window, focused element, and focused web area. A
/// selected-address fallback directly re-reads only its retained address and
/// selected-tab elements; it never performs an ancestry/window traversal.
@MainActor
public final class BrowserHostObservationBinding {
    private var observation:
        BrowserHostObservation?

    public init() {}

    public func bind(
        _ observation: BrowserHostObservation
    ) {
        self.observation = observation
    }

    public func clear() {
        observation = nil
    }

    public var routeEvidence:
        BrowserHostRouteEvidence? {
        observation?.routeEvidence
    }

    public var routeProof:
        BrowserHostRouteProof? {
        guard case .available(let proof) =
                observation?.routeEvidence else {
            return nil
        }
        return proof
    }

    public func validatedRoot(
        processIdentifier: pid_t
    ) -> AXUIElement? {
        guard let observation,
              observation.processIdentity
                .processIdentifier ==
                processIdentifier,
              validates(observation) else {
            return nil
        }
        return observation.root
    }

    public func isCurrent(
        processIdentifier: pid_t
    ) -> Bool {
        guard let observation,
              observation.processIdentity
                .processIdentifier ==
                processIdentifier else {
            return false
        }
        return validates(observation)
    }

    /// Advances only the draft-local focused child of an otherwise identical
    /// web-area route after the host has applied a captured text mutation.
    ///
    /// WebKit may replace a contenteditable AX object as its value changes.
    /// Process launch, focused window, focused web area, and URL remain the
    /// publication fence; a different tab, window, route, or non-web focus
    /// fails closed. Callers must use this only for the exact captured text
    /// mutation whose host delivery preceded runtime handling.
    public func advanceFocusedElementAfterTextMutation(
        processIdentifier: pid_t
    ) -> Bool {
        guard let observation,
              observation.processIdentity
                .processIdentifier ==
                processIdentifier,
              case .available(let routeProof) =
                observation.routeEvidence,
              validatesProcessIdentity(
                  observation
              ),
              let retainedFocusedWindowIdentity =
                observation.focusIdentity
                    .focusedWindowIdentity,
              let retainedFocusedWebAreaIdentity =
                observation.focusIdentity
                    .focusedWebAreaIdentity else {
            return false
        }

        let reader = LiveAXReader()
        let focusSnapshot =
            BrowserHostURLExtractor.readFocusSnapshot(
                from: observation.root,
                reader: reader
            )
        guard let focusedWindow =
                focusSnapshot.focusedWindow,
              reader.stableIdentity(
                  of: focusedWindow
              ) == retainedFocusedWindowIdentity,
              let focusedElement =
                focusSnapshot.focusedElement,
              let focusedWebArea =
                BrowserHostURLExtractor
                    .focusedWebArea(
                        from: focusedElement,
                        reader: reader
                    ),
              reader.stableIdentity(
                  of: focusedWebArea
              ) == retainedFocusedWebAreaIdentity,
              BrowserHostURLExtractor
                .webAreaURL(
                    from: focusedWebArea,
                    reader: reader
                ) == routeProof.url,
              let focusedElementIdentity =
                reader.stableIdentity(
                    of: focusedElement
                ) else {
            return false
        }

        let advancedObservation =
            BrowserHostObservation(
                processIdentity:
                    observation.processIdentity,
                focusIdentity:
                    BrowserHostFocusIdentity(
                        focusedWindowIdentity:
                            retainedFocusedWindowIdentity,
                        focusedElementIdentity:
                            focusedElementIdentity,
                        focusedWebAreaIdentity:
                            retainedFocusedWebAreaIdentity,
                        selectedRouteIdentity: nil,
                        selectedTabIdentity: nil
                    ),
                routeEvidence:
                    observation.routeEvidence,
                root: observation.root,
                focusedWebArea: focusedWebArea,
                selectedRouteElement: nil,
                selectedTabElement: nil
            )
        guard validates(advancedObservation) else {
            return false
        }
        self.observation = advancedObservation
        return true
    }

    private func validates(
        _ observation: BrowserHostObservation
    ) -> Bool {
        guard case .available(let routeProof) =
                observation.routeEvidence,
              validatesProcessIdentity(
                  observation
              ) else {
            return false
        }

        let reader = LiveAXReader()
        let focusSnapshot =
            BrowserHostURLExtractor.readFocusSnapshot(
                from: observation.root,
                reader: reader
            )
        let currentFocusedElementIdentity =
            focusSnapshot.focusedElement
                .flatMap {
                    reader.stableIdentity(
                        of: $0
                    )
                }
        guard let focusedWindow =
                focusSnapshot.focusedWindow,
              reader.stableIdentity(
                  of: focusedWindow
              ) ==
                observation.focusIdentity
                    .focusedWindowIdentity,
              currentFocusedElementIdentity ==
                observation.focusIdentity
                    .focusedElementIdentity else {
            return false
        }
        if let focusedWebAreaIdentity =
                observation.focusIdentity
                    .focusedWebAreaIdentity {
            guard let focusedWebArea =
                    observation.focusedWebArea else {
                return false
            }
            return reader.stableIdentity(
                of: focusedWebArea
            ) == focusedWebAreaIdentity &&
                BrowserHostURLExtractor
                    .webAreaURL(
                        from: focusedWebArea,
                        reader: reader
                    ) == routeProof.url
        }
        if let selectedRouteIdentity =
                observation.focusIdentity
                    .selectedRouteIdentity {
            guard let selectedRouteElement =
                    observation
                        .selectedRouteElement,
                  reader.stableIdentity(
                      of: selectedRouteElement
                  ) == selectedRouteIdentity,
                  BrowserHostURLExtractor
                    .normalizedURLString(
                        reader.stringAttribute(
                            kAXValueAttribute,
                            from:
                                selectedRouteElement,
                            timeout:
                                BrowserHostURLExtractor
                                    .validationTimeout
                        )
                    ) == routeProof.url else {
                return false
            }
            if let selectedTabIdentity =
                    observation.focusIdentity
                        .selectedTabIdentity {
                guard let selectedTabElement =
                        observation
                            .selectedTabElement else {
                    return false
                }
                return reader.stableIdentity(
                    of: selectedTabElement
                ) == selectedTabIdentity &&
                    reader.boolAttribute(
                        kAXValueAttribute,
                        from:
                            selectedTabElement,
                        timeout:
                            BrowserHostURLExtractor
                                .validationTimeout
                    ) == true
            }
            return true
        }
        return false
    }

    private func validatesProcessIdentity(
        _ observation: BrowserHostObservation
    ) -> Bool {
        guard let launchDateReferenceInterval =
                observation.processIdentity
                    .launchDateReferenceInterval,
              let runningApplication =
                NSRunningApplication(
                    processIdentifier:
                        observation
                            .processIdentity
                            .processIdentifier
                ),
              runningApplication.bundleIdentifier ==
                observation.processIdentity
                    .targetBundleId,
              runningApplication.launchDate?
                .timeIntervalSinceReferenceDate ==
                launchDateReferenceInterval else {
            return false
        }
        return true
    }
}

@MainActor
public enum BrowserHostObservationProvider {
    private struct BrowserProcessIdentity: Hashable {
        let processIdentifier: pid_t
        let launchDate: Date?
    }

    private struct BrowserFocusScope: Equatable {
        let focusedWindowIdentity: String?
        let focusedElementIdentity: String?
    }

    private struct ChromiumActivationRetryState {
        let focusScope: BrowserFocusScope
        var attemptCount: Int
    }

    private static let chromiumActivationAttemptLimitPerFocusScope = 2
    private static var chromiumActivationSuccesses = Set<BrowserProcessIdentity>()
    private static var chromiumActivationRetryStates:
        [BrowserProcessIdentity: ChromiumActivationRetryState] = [:]

    public static func observe(
        processIdentifier: pid_t,
        targetBundleId: String
    ) -> BrowserHostObservation {
        #if DEBUG
        let startedAt = ProcessInfo.processInfo.systemUptime
        #endif
        let root = AXUIElementCreateApplication(processIdentifier)
        let runningApplication =
            NSRunningApplication(
                processIdentifier:
                    processIdentifier
            )
        let processIdentity = BrowserProcessIdentity(
            processIdentifier: processIdentifier,
            launchDate:
                runningApplication?.launchDate
        )
        if chromiumActivationSuccesses.count +
            chromiumActivationRetryStates.count >= 16,
           !chromiumActivationSuccesses.contains(processIdentity),
           chromiumActivationRetryStates[processIdentity] == nil {
            chromiumActivationSuccesses.removeAll(keepingCapacity: true)
            chromiumActivationRetryStates.removeAll(keepingCapacity: true)
        }
        let reader = LiveAXReader()
        var activationFocusSnapshot =
            BrowserHostURLExtractor
                .readFocusSnapshot(
                    from: root,
                    reader: reader
                )
        if targetBundleId == "com.google.Chrome",
           !chromiumActivationSuccesses.contains(processIdentity) {
            let preActivationFocusSnapshot =
                activationFocusSnapshot
            prepareRetryState(
                for: processIdentity,
                focusScope: browserFocusScope(
                    preActivationFocusSnapshot,
                    reader: reader
                )
            )
            if chromiumActivationRetryStates[processIdentity]?.attemptCount == 0 {
                let didEnableAccessibility = attemptChromiumActivation(
                    root: root,
                    processIdentity: processIdentity
                )
                if didEnableAccessibility {
                    // Cold activation can replace a nil/minimal Chromium tree
                    // synchronously. Route only from post-activation focus
                    // truth; the already-enabled path keeps the shared pre-read.
                    activationFocusSnapshot =
                        BrowserHostURLExtractor.readFocusSnapshot(
                            from: root,
                            reader: reader
                        )
                }
            }
        }
        // Route proof is read only from the focused web-area ancestry. The
        // broader URL extractor remains available to probes, but runtime route
        // ownership must never walk unrelated tabs or windows.
        var focusedWebArea =
            activationFocusSnapshot
                .focusedElement
                .flatMap {
                    BrowserHostURLExtractor
                        .focusedWebArea(
                            from: $0,
                            reader: reader
                        )
                }
        var scopedURL =
            focusedWebArea.flatMap {
                BrowserHostURLExtractor
                    .webAreaURL(
                        from: $0,
                        reader: reader
                    )
            }
        var selectedRoute =
            scopedURL == nil
                ? activationFocusSnapshot
                    .focusedWindow
                    .flatMap {
                        BrowserHostURLExtractor
                            .findSelectedTabAddressRoute(
                                in: $0,
                                reader: reader
                            )
                    }
                : nil
        var routeURL =
            scopedURL ?? selectedRoute?.url
        if targetBundleId == "com.google.Chrome",
           routeURL == nil,
           !chromiumActivationSuccesses.contains(processIdentity),
           let retryState = chromiumActivationRetryStates[processIdentity],
           retryState.attemptCount < chromiumActivationAttemptLimitPerFocusScope {
            // Missing selected-route truth is a bounded retry boundary. One
            // failed bridge write is not cached as success, and a changed
            // focus scope receives a fresh bounded budget.
            _ = attemptChromiumActivation(
                root: root,
                processIdentity: processIdentity
            )
            activationFocusSnapshot =
                BrowserHostURLExtractor
                    .readFocusSnapshot(
                        from: root,
                        reader: reader
                    )
            focusedWebArea =
                activationFocusSnapshot
                    .focusedElement
                    .flatMap {
                        BrowserHostURLExtractor
                            .focusedWebArea(
                                from: $0,
                                reader: reader
                            )
                    }
            scopedURL =
                focusedWebArea.flatMap {
                    BrowserHostURLExtractor
                        .webAreaURL(
                            from: $0,
                            reader: reader
                        )
                }
            selectedRoute =
                scopedURL == nil
                    ? activationFocusSnapshot
                        .focusedWindow
                        .flatMap {
                            BrowserHostURLExtractor
                                .findSelectedTabAddressRoute(
                                    in: $0,
                                    reader: reader
                                )
                        }
                    : nil
            routeURL =
                scopedURL ?? selectedRoute?.url
        }
        // Reading a selected browser route can take long enough for an app
        // activation or pointer focus change to settle. Never publish the
        // route with the focus identity captured before that traversal. Safari
        // in particular can move focus from no element to the web composer
        // while its selected-address fallback is being read.
        let settledFocusSnapshot =
            BrowserHostURLExtractor
                .readFocusSnapshot(
                    from: root,
                    reader: reader
                )
        if browserFocusScope(
            settledFocusSnapshot,
            reader: reader
        ) != browserFocusScope(
            activationFocusSnapshot,
            reader: reader
        ) {
            activationFocusSnapshot =
                settledFocusSnapshot
            focusedWebArea =
                activationFocusSnapshot
                    .focusedElement
                    .flatMap {
                        BrowserHostURLExtractor
                            .focusedWebArea(
                                from: $0,
                                reader: reader
                            )
                    }
            scopedURL =
                focusedWebArea.flatMap {
                    BrowserHostURLExtractor
                        .webAreaURL(
                            from: $0,
                            reader: reader
                        )
                }
            selectedRoute =
                scopedURL == nil
                    ? activationFocusSnapshot
                        .focusedWindow
                        .flatMap {
                            BrowserHostURLExtractor
                                .findSelectedTabAddressRoute(
                                    in: $0,
                                    reader: reader
                                )
                        }
                    : nil
            routeURL =
                scopedURL ?? selectedRoute?.url
        }
        let publicationFocusSnapshot =
            BrowserHostURLExtractor
                .readFocusSnapshot(
                    from: root,
                    reader: reader
                )
        var focusScopeStableForPublication =
            browserFocusScope(
                publicationFocusSnapshot,
                reader: reader
            ) == browserFocusScope(
                activationFocusSnapshot,
                reader: reader
            )
        if !focusScopeStableForPublication {
            let publicationFocusedWebArea =
                publicationFocusSnapshot
                    .focusedElement
                    .flatMap {
                        BrowserHostURLExtractor
                            .focusedWebArea(
                                from: $0,
                                reader: reader
                            )
                    }
            let publicationScopedURL =
                publicationFocusedWebArea.flatMap {
                    BrowserHostURLExtractor
                        .webAreaURL(
                            from: $0,
                            reader: reader
                        )
                }
            let retainedWindowIdentity =
                activationFocusSnapshot
                    .focusedWindow
                    .flatMap {
                        reader.stableIdentity(
                            of: $0
                        )
                    }
            let publicationWindowIdentity =
                publicationFocusSnapshot
                    .focusedWindow
                    .flatMap {
                        reader.stableIdentity(
                            of: $0
                        )
                    }
            let retainedWebAreaIdentity =
                focusedWebArea.flatMap {
                    reader.stableIdentity(
                        of: $0
                    )
                }
            let publicationWebAreaIdentity =
                publicationFocusedWebArea.flatMap {
                    reader.stableIdentity(
                        of: $0
                    )
                }

            // Chromium can replace the focused contenteditable AX child while
            // preserving the exact browser route. Treat that descendant churn
            // as stable only when the focused window, focused web area, and URL
            // all remain identical. A tab, address, window, or non-web focus
            // change still fails closed.
            if retainedWindowIdentity != nil,
               retainedWindowIdentity ==
                    publicationWindowIdentity,
               retainedWebAreaIdentity != nil,
               retainedWebAreaIdentity ==
                    publicationWebAreaIdentity,
               routeURL != nil,
               routeURL == publicationScopedURL {
                activationFocusSnapshot =
                    publicationFocusSnapshot
                focusedWebArea =
                    publicationFocusedWebArea
                scopedURL = publicationScopedURL
                selectedRoute = nil
                routeURL = publicationScopedURL
                focusScopeStableForPublication = true
            }
        }
        #if DEBUG
        let durationMilliseconds = max(
            0,
            (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000
        )
        if durationMilliseconds >= 12 {
            BrowserRouteDiagnostics.recordSlowRead(
                appBundleId: targetBundleId,
                processIdentifier: processIdentifier,
                result:
                    routeURL == nil
                        ? "urlMissing"
                        : "urlAvailable",
                durationMilliseconds: durationMilliseconds
            )
        }
        #endif
        let hostProcessIdentity =
            BrowserHostProcessIdentity(
                processIdentifier:
                    processIdentifier,
                targetBundleId: targetBundleId,
                launchDateReferenceInterval:
                    runningApplication?
                        .launchDate?
                        .timeIntervalSinceReferenceDate
            )
        let focusIdentity =
            BrowserHostFocusIdentity(
                focusedWindowIdentity:
                    activationFocusSnapshot
                        .focusedWindow
                        .flatMap {
                            reader.stableIdentity(
                                of: $0
                            )
                        },
                focusedElementIdentity:
                    activationFocusSnapshot
                        .focusedElement
                        .flatMap {
                            reader.stableIdentity(
                                of: $0
                            )
                        },
                focusedWebAreaIdentity:
                    focusedWebArea.flatMap {
                        reader.stableIdentity(
                            of: $0
                        )
                    },
                selectedRouteIdentity:
                    selectedRoute.flatMap {
                        reader.stableIdentity(
                            of: $0.element
                        )
                    },
                selectedTabIdentity:
                    selectedRoute?
                        .selectedTabElement
                        .flatMap {
                            reader.stableIdentity(
                                of: $0
                            )
                        }
            )
        let routeEvidence:
            BrowserHostRouteEvidence
        if runningApplication == nil {
            routeEvidence = .unavailable(
                .processUnavailable
            )
        } else if runningApplication?
            .launchDate == nil {
            routeEvidence = .unavailable(
                .processLaunchIdentityUnavailable
            )
        } else if runningApplication?
            .bundleIdentifier != targetBundleId {
            routeEvidence = .unavailable(
                .processBundleMismatch
            )
        } else if activationFocusSnapshot
            .focusedWindow == nil {
            routeEvidence = .unavailable(
                .focusedWindowMissing
            )
        } else if focusIdentity
            .focusedWindowIdentity == nil {
            routeEvidence = .unavailable(
                .focusedIdentityUnavailable
            )
        } else if !focusScopeStableForPublication {
            routeEvidence = .unavailable(
                .focusedIdentityUnavailable
            )
        } else if let routeURL,
                  (
                      focusIdentity
                        .focusedWebAreaIdentity != nil ||
                        focusIdentity
                            .selectedRouteIdentity != nil
                  ) {
            routeEvidence = .available(
                BrowserHostRouteProof(
                    url: routeURL
                )
            )
        } else if selectedRoute != nil,
                  focusIdentity
                    .selectedRouteIdentity != nil {
            routeEvidence = .unavailable(
                .routeURLMissing
            )
        } else if activationFocusSnapshot
            .focusedElement == nil,
                  selectedRoute == nil {
            routeEvidence = .unavailable(
                .focusedElementMissing
            )
        } else if focusedWebArea == nil,
                  selectedRoute == nil {
            routeEvidence = .unavailable(
                .focusedWebAreaMissing
            )
        } else if focusIdentity
            .focusedWindowIdentity == nil ||
            focusIdentity
                .focusedElementIdentity == nil ||
            (
                focusIdentity
                    .focusedWebAreaIdentity == nil &&
                    focusIdentity
                        .selectedRouteIdentity == nil
            ) {
            routeEvidence = .unavailable(
                .focusedIdentityUnavailable
            )
        } else {
            routeEvidence = .unavailable(
                .routeURLMissing
            )
        }
        return BrowserHostObservation(
            processIdentity:
                hostProcessIdentity,
            focusIdentity:
                focusIdentity,
            routeEvidence:
                routeEvidence,
            root: root,
            focusedWebArea:
                focusedWebArea,
            selectedRouteElement:
                selectedRoute?.element,
            selectedTabElement:
                selectedRoute?
                    .selectedTabElement
        )
    }

    private static func browserFocusScope(
        _ focusSnapshot: BrowserHostFocusSnapshot<AXUIElement>,
        reader: LiveAXReader
    ) -> BrowserFocusScope {
        return BrowserFocusScope(
            focusedWindowIdentity: focusSnapshot.focusedWindow.flatMap {
                reader.stableIdentity(of: $0)
            },
            focusedElementIdentity: focusSnapshot.focusedElement.flatMap {
                reader.stableIdentity(of: $0)
            }
        )
    }

    private static func prepareRetryState(
        for processIdentity: BrowserProcessIdentity,
        focusScope: BrowserFocusScope
    ) {
        guard chromiumActivationRetryStates[processIdentity]?.focusScope ==
                focusScope else {
            chromiumActivationRetryStates[processIdentity] =
                ChromiumActivationRetryState(
                    focusScope: focusScope,
                    attemptCount: 0
                )
            return
        }
    }

    private static func attemptChromiumActivation(
        root: AXUIElement,
        processIdentity: BrowserProcessIdentity
    ) -> Bool {
        guard var retryState =
                chromiumActivationRetryStates[processIdentity],
              retryState.attemptCount <
                chromiumActivationAttemptLimitPerFocusScope else {
            return false
        }
        retryState.attemptCount += 1
        chromiumActivationRetryStates[processIdentity] = retryState
        let report = LiveAXHostAccessibilityBridgeActivator()
            .activateChromiumAccessibility(on: root)
        let didEnableAccessibility =
            report.didEnableEnhancedUserInterface
        guard report.isEnabled else { return false }
        chromiumActivationSuccesses.insert(processIdentity)
        chromiumActivationRetryStates[processIdentity] = nil
        return didEnableAccessibility
    }
}
