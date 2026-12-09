import AppKit
import ApplicationServices
import Foundation

extension AXProbeArchive {
    func captureLive(options: AXProbeCaptureOptions) throws -> LiveCaptureResult {
        guard AXIsProcessTrusted() else {
            throw AXProbeToolError("Accessibility permission is not granted for this process", exitCode: 3)
        }

        let systemWide = AXUIElementCreateSystemWide()
        let systemFocusedAppElement = Self.elementAttribute(systemWide, kAXFocusedApplicationAttribute as String)
        let requestedApp = NSRunningApplication.runningApplications(withBundleIdentifier: identity.bundleId).first
        let frontmostApp = NSWorkspace.shared.frontmostApplication
        let systemFocusedRunningApp = systemFocusedAppElement
            .flatMap { Self.pid(for: $0) }
            .flatMap { NSRunningApplication(processIdentifier: $0) }

        let selectedRunningApp: NSRunningApplication?
        let selectedAppElement: AXUIElement?
        if let requestedApp {
            selectedRunningApp = requestedApp
            selectedAppElement = AXUIElementCreateApplication(requestedApp.processIdentifier)
        } else if let systemFocusedAppElement {
            selectedRunningApp = systemFocusedRunningApp
            selectedAppElement = systemFocusedAppElement
        } else if let frontmostApp {
            selectedRunningApp = frontmostApp
            selectedAppElement = AXUIElementCreateApplication(frontmostApp.processIdentifier)
        } else {
            selectedRunningApp = nil
            selectedAppElement = nil
        }

        guard let initialAppElement = selectedAppElement else {
            throw AXProbeToolError("target/focused/frontmost AX application is unavailable")
        }
        let appPID = Self.pid(for: initialAppElement)
        let runningApp = appPID.flatMap { NSRunningApplication(processIdentifier: $0) } ?? selectedRunningApp
        let actualBundleId = runningApp?.bundleIdentifier ?? "unknown"
        guard options.allowBundleMismatch || actualBundleId == identity.bundleId else {
            throw AXProbeToolError(
                "focused app bundle '\(actualBundleId)' does not match --bundle '\(identity.bundleId)' (use --allow-bundle-mismatch true to capture anyway)",
                exitCode: 2
            )
        }

        let chromiumAccessibilityActivation = AXProbeChromiumAccessibilityActivator.live(
            applicationElement: initialAppElement
        ).activate()

        // Enabling Chromium accessibility can replace the host's exposed AX
        // subtree. Resolve every focus/window element from a fresh application
        // root after activation so the capture never traverses pre-activation
        // shell references.
        let appElement = appPID.map(AXUIElementCreateApplication) ?? initialAppElement
        let focusedWindow = Self.elementAttribute(appElement, kAXFocusedWindowAttribute as String)
        let appFocusedElement = Self.elementAttribute(appElement, kAXFocusedUIElementAttribute as String)
        let systemFocusedElement = Self.elementAttribute(systemWide, kAXFocusedUIElementAttribute as String)
        let matchingSystemFocusedElement: AXUIElement?
        if let systemFocusedElement, Self.pid(for: systemFocusedElement) == appPID {
            matchingSystemFocusedElement = systemFocusedElement
        } else {
            matchingSystemFocusedElement = nil
        }
        let focusedElement: AXUIElement
        let focusedElementSource: String
        if let appFocusedElement {
            focusedElement = appFocusedElement
            focusedElementSource = "targetApplication"
        } else if let matchingSystemFocusedElement {
            focusedElement = matchingSystemFocusedElement
            focusedElementSource = "matchingSystemWide"
        } else if let focusedWindow {
            focusedElement = focusedWindow
            focusedElementSource = "targetFocusedWindowFallback"
        } else {
            focusedElement = appElement
            focusedElementSource = "targetApplicationFallback"
        }

        let now = Date()
        let expires = Calendar.current.date(byAdding: .day, value: freshnessDays, to: now) ?? now
        let captureID = "live-\(Int(now.timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        let appName = runningApp?.localizedName ?? Self.stringAttribute(appElement, kAXTitleAttribute as String) ?? identity.bundleId
        let appVersion = Self.appVersion(for: runningApp) ?? "unknown"
        let scenario = scenario(id: options.scenarioID)

        var recorder = LiveAXCaptureRecorder(
            archive: self,
            captureID: captureID,
            options: options
        )

        try database.transaction {
            try insertCapture(
                id: captureID,
                appName: appName,
                workflow: options.workflow,
                scenario: scenario,
                captureScope: options.scope,
                capturedAt: now,
                expiresAt: expires,
                appVersion: appVersion,
                actualBundleID: actualBundleId,
                maxDepth: options.maxDepth,
                nodeBudget: options.nodeBudget,
                childrenLimit: options.childrenLimit
            )
            try recorder.capture(
                appElement: appElement,
                focusedElement: focusedElement,
                focusedWindow: focusedWindow,
                bundleMatched: actualBundleId == identity.bundleId,
                actualBundleId: actualBundleId,
                focusedElementSource: focusedElementSource,
                chromiumAccessibilityActivation: chromiumAccessibilityActivation
            )
            try updateCaptureCompletion(
                captureID: captureID,
                focusedNodeID: recorder.focusedNodeID,
                rootNodeID: recorder.rootNodeID,
                status: recorder.status,
                incompleteReason: recorder.incompleteReason
            )
        }

        return LiveCaptureResult(
            captureID: captureID,
            bundleId: actualBundleId,
            scenarioID: options.scenarioID,
            focusedNodeID: recorder.focusedNodeID,
            status: recorder.status,
            incompleteReason: recorder.incompleteReason,
            nodeCount: recorder.counters.nodes,
            attributeCount: recorder.counters.attributes,
            parameterizedAttributeCount: recorder.counters.parameterizedAttributes,
            actionCount: recorder.counters.actions,
            textSurfaceCount: recorder.counters.textSurfaces,
            caretGeometryCount: recorder.counters.caretGeometry,
            lineGeometryCount: recorder.counters.lineGeometry,
            windowCount: recorder.counters.windows,
            capabilityCount: recorder.counters.capabilities,
            chromiumAccessibilityActivation: chromiumAccessibilityActivation
        )
    }
}

struct LiveAXCaptureRecorder {
    let archive: AXProbeArchive
    let captureID: String
    let options: AXProbeCaptureOptions

    var focusedNodeID = "focused"
    var rootNodeID = "app"
    var counters = CaptureCounters()

    private var nodeIDsByElement = AXProbeElementIdentityMap<String>()
    private var capturedElements: [CapturedElement] = []
    private var expandedElements = AXProbeElementIdentitySet()
    private var nodeCounter = 0
    private var incompleteReasons: [String] = []

    init(archive: AXProbeArchive, captureID: String, options: AXProbeCaptureOptions) {
        self.archive = archive
        self.captureID = captureID
        self.options = options
    }

    var status: String {
        incompleteReasons.isEmpty ? "complete" : "incomplete"
    }

    var incompleteReason: String? {
        incompleteReasons.isEmpty ? nil : Array(Set(incompleteReasons)).sorted().joined(separator: "; ")
    }

    mutating func capture(
        appElement: AXUIElement,
        focusedElement: AXUIElement,
        focusedWindow: AXUIElement?,
        bundleMatched: Bool,
        actualBundleId: String,
        focusedElementSource: String,
        chromiumAccessibilityActivation: AXProbeChromiumAccessibilityActivationReport
    ) throws {
        let appNodeID = try registerNode(appElement, preferredID: "app", parentID: nil, depth: 0, childIndex: 0)
        rootNodeID = appNodeID
        let chain = ancestorChain(from: focusedElement)
        let focusedDepth = try captureAncestorChain(chain, appElement: appElement, appNodeID: appNodeID)
        let windows = try captureWindows(appElement: appElement, appNodeID: appNodeID, focusedWindow: focusedWindow)

        switch options.scope {
        case .focused:
            try captureDescendants(
                from: focusedElement,
                parentID: focusedNodeID,
                depth: focusedDepth + 1,
                remainingDepth: options.maxDepth
            )
        case .focusedWindow:
            if let focusedWindow {
                let windowNodeID = try registerNode(
                    focusedWindow,
                    preferredID: "focused-window",
                    parentID: appNodeID,
                    depth: 1,
                    childIndex: 0
                )
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: appNodeID,
                    childID: windowNodeID,
                    childIndex: 0,
                    sourceAttribute: kAXFocusedWindowAttribute as String
                )
                try captureDescendants(from: focusedWindow, parentID: windowNodeID, depth: 2, remainingDepth: options.maxDepth)
            } else {
                markIncomplete("focusedWindowUnavailable")
                try captureDescendants(
                    from: focusedElement,
                    parentID: focusedNodeID,
                    depth: focusedDepth + 1,
                    remainingDepth: options.maxDepth
                )
            }
        case .allWindows:
            if windows.isEmpty {
                markIncomplete("windowsUnavailable")
                try captureDescendants(
                    from: focusedElement,
                    parentID: focusedNodeID,
                    depth: focusedDepth + 1,
                    remainingDepth: options.maxDepth
                )
            } else {
                for window in windows {
                    try captureDescendants(from: window.element, parentID: window.nodeID, depth: 2, remainingDepth: options.maxDepth)
                }
            }
        }

        try captureLinkedUIElementRelations()
        try captureFactsForInsertedElements()
        try recordCapability(
            "focusedElementAvailable",
            status: "available",
            evidenceNodeID: focusedNodeID,
            evidence: "Target-app focused AX element was captured via \(focusedElementSource)."
        )
        try recordCapability(
            "focusedBundleMatchesArchive",
            status: bundleMatched ? "available" : "mismatch",
            evidenceNodeID: "app",
            evidence: "focusedBundle=\(actualBundleId), archiveBundle=\(archive.identity.bundleId)"
        )
        for attributeReport in chromiumAccessibilityActivation.attributeReports {
            try recordCapability(
                "chromiumAccessibilityActivation.\(attributeReport.attributeName)",
                status: attributeReport.isEnabled ? "available" : "unavailable",
                evidenceNodeID: appNodeID,
                evidence: attributeReport.evidence
            )
        }
        if !incompleteReasons.isEmpty {
            try recordCapability(
                "captureCompleteness",
                status: "incomplete",
                evidenceNodeID: nil,
                evidence: incompleteReason ?? "Capture hit one or more safety rails."
            )
        }
    }

    private mutating func captureAncestorChain(
        _ chain: [AXUIElement],
        appElement: AXUIElement,
        appNodeID: String
    ) throws -> Int {
        let reversed = Array(chain.reversed())
        var parentID = appNodeID
        var childIndex = 0
        var depth = 1
        var focusedDepth = 0
        for element in reversed {
            if AXProbeArchive.elementsEqual(element, appElement) {
                parentID = appNodeID
                continue
            }
            let preferredID = AXProbeArchive.elementsEqual(element, chain.first!)
                ? focusedNodeID
                : "ancestor-\(depth)"
            let nodeID = try registerNode(
                element,
                preferredID: preferredID,
                parentID: parentID,
                depth: depth,
                childIndex: childIndex
            )
            if parentID != nodeID {
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: parentID,
                    childID: nodeID,
                    childIndex: childIndex,
                    sourceAttribute: kAXParentAttribute as String
                )
            }
            if nodeID == focusedNodeID {
                focusedDepth = depth
            }
            parentID = nodeID
            childIndex = 0
            depth += 1
        }
        return focusedDepth
    }

    private mutating func captureWindows(
        appElement: AXUIElement,
        appNodeID: String,
        focusedWindow: AXUIElement?
    ) throws -> [(element: AXUIElement, nodeID: String)] {
        let axWindows = AXProbeArchive.elementArrayAttribute(appElement, kAXWindowsAttribute as String)
        let mainWindow = AXProbeArchive.elementAttribute(appElement, kAXMainWindowAttribute as String)
        var windows: [(element: AXUIElement, sourceAttribute: String)] = axWindows.map {
            ($0, kAXWindowsAttribute as String)
        }
        if windows.isEmpty {
            var seen = AXProbeElementIdentitySet()
            for (window, source) in [
                (focusedWindow, kAXFocusedWindowAttribute as String),
                (mainWindow, kAXMainWindowAttribute as String),
            ] {
                guard let window else { continue }
                guard seen.insert(window) else { continue }
                windows.append((window, source))
            }
            if !windows.isEmpty {
                try recordCapability(
                    "windowEnumerationFallback",
                    status: "available",
                    evidenceNodeID: appNodeID,
                    evidence: "AXWindows was empty; captured focused/main window roots instead."
                )
            }
        }
        if windows.count >= options.childrenLimit {
            markIncomplete("windowListHitChildrenLimit(\(options.childrenLimit))")
        }
        var output: [(AXUIElement, String)] = []
        for (index, window) in windows.prefix(options.childrenLimit).enumerated() {
            let nodeID = try registerNode(
                window.element,
                preferredID: "window-\(index)",
                parentID: appNodeID,
                depth: 1,
                childIndex: index
            )
            try archive.insertEdge(
                captureID: captureID,
                parentID: appNodeID,
                childID: nodeID,
                childIndex: index,
                sourceAttribute: window.sourceAttribute
            )
            try archive.insertWindow(
                captureID: captureID,
                index: index,
                nodeID: nodeID,
                title: AXProbeArchive.stringAttribute(window.element, kAXTitleAttribute as String),
                role: AXProbeArchive.stringAttribute(window.element, kAXRoleAttribute as String),
                subrole: AXProbeArchive.stringAttribute(window.element, kAXSubroleAttribute as String),
                isFocused: focusedWindow.map {
                    AXProbeArchive.elementsEqual($0, window.element)
                } == true,
                frame: AXProbeArchive.frame(of: window.element)
            )
            counters.windows += 1
            output.append((window.element, nodeID))
        }
        return output
    }

    private mutating func captureDescendants(
        from parent: AXUIElement,
        parentID: String,
        depth: Int,
        remainingDepth: Int
    ) throws {
        guard expandedElements.insert(parent) else { return }

        guard remainingDepth > 0 else {
            if !AXProbeArchive.childElementReferences(parent, limit: 1).isEmpty {
                markIncomplete("depthLimitReached(\(options.maxDepth))")
            }
            return
        }
        guard counters.nodes < options.nodeBudget else {
            markIncomplete("nodeBudgetReached(\(options.nodeBudget))")
            return
        }

        let children = AXProbeArchive.childElementReferences(parent, limit: options.childrenLimit)
        if children.count >= options.childrenLimit {
            markIncomplete("childrenLimitReached(\(options.childrenLimit))")
        }
        for child in children {
            guard counters.nodes < options.nodeBudget else {
                markIncomplete("nodeBudgetReached(\(options.nodeBudget))")
                return
            }
            let nodeID = try registerNode(
                child.element,
                preferredID: nil,
                parentID: parentID,
                depth: depth,
                childIndex: child.sourceIndex
            )
            try archive.insertEdge(
                captureID: captureID,
                parentID: parentID,
                childID: nodeID,
                childIndex: child.sourceIndex,
                sourceAttribute: child.sourceAttribute
            )
            try captureDescendants(
                from: child.element,
                parentID: nodeID,
                depth: depth + 1,
                remainingDepth: remainingDepth - 1
            )
        }
    }

    private mutating func registerNode(
        _ element: AXUIElement,
        preferredID: String?,
        parentID: String?,
        depth: Int,
        childIndex: Int
    ) throws -> String {
        if let existing = nodeIDsByElement.value(for: element) {
            return existing
        }
        let nodeID = preferredID ?? "node-\(nodeCounter)"
        nodeCounter += 1
        nodeIDsByElement.setValue(nodeID, for: element)
        capturedElements.append(CapturedElement(nodeID: nodeID, element: element, depth: depth))
        let summary = AXProbeArchive.nodeSummary(for: element)
        try archive.insertNode(
            captureID: captureID,
            nodeID: nodeID,
            parentID: parentID,
            role: summary.role ?? "unknown",
            subrole: summary.subrole,
            identifier: summary.identifier,
            domID: summary.domIdentifier,
            title: summary.title,
            description: summary.description,
            value: summary.valueText,
            depth: depth,
            childIndex: childIndex,
            frame: summary.frame
        )
        counters.nodes += 1
        return nodeID
    }

    private func captureLinkedUIElementRelations() throws {
        for captured in capturedElements {
            let linkedElements = AXProbeArchive.elementArrayAttribute(
                captured.element,
                "AXLinkedUIElements"
            )
            for (index, linkedElement) in linkedElements.enumerated() {
                guard let linkedNodeID = nodeIDsByElement.value(for: linkedElement),
                      linkedNodeID != captured.nodeID else {
                    continue
                }
                try archive.insertEdge(
                    captureID: captureID,
                    parentID: captured.nodeID,
                    childID: linkedNodeID,
                    childIndex: index,
                    sourceAttribute: "AXLinkedUIElements"
                )
            }
        }
    }

    private mutating func captureFactsForInsertedElements() throws {
        for captured in capturedElements {
            try captureAttributes(for: captured)
            try captureParameterizedAttributes(for: captured)
            try captureActions(for: captured)
            try captureTextSurface(for: captured)
            try captureCaretAndLineGeometry(for: captured)
        }
    }

    private mutating func captureAttributes(for captured: CapturedElement) throws {
        let names = AXProbeArchive.attributeNames(captured.element)
        for name in names {
            let result = AXProbeArchive.attributeValue(captured.element, name)
            switch result {
            case .success(let value):
                let formatted = AXProbeArchive.formatValue(value)
                try archive.insertAttributeRecord(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    name: name,
                    status: "available",
                    kind: formatted.kind,
                    value: formatted.text
                )
            case .failure(let error):
                try archive.insertAttributeRecord(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    name: name,
                    status: AXProbeArchive.statusDescription(error),
                    kind: nil,
                    value: nil
                )
            }
            counters.attributes += 1
        }
    }

    private mutating func captureParameterizedAttributes(for captured: CapturedElement) throws {
        let names = AXProbeArchive.parameterizedAttributeNames(captured.element)
        guard !names.isEmpty else { return }

        let selectedRange = AXProbeArchive.cfRangeAttribute(captured.element, kAXSelectedTextRangeAttribute as String)
        let visibleRange = AXProbeArchive.cfRangeAttribute(captured.element, kAXVisibleCharacterRangeAttribute as String)
        let lineNumber = AXProbeArchive.intAttribute(captured.element, kAXInsertionPointLineNumberAttribute as String)
        let selectedTextMarkerRange = AXProbeArchive.attributeObject(captured.element, "AXSelectedTextMarkerRange")

        for name in names {
            var attempted = false
            if name == (kAXBoundsForRangeParameterizedAttribute as String) {
                if let selectedRange {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "CFRange",
                        inputLabel: "selectedTextRange",
                        inputValue: AXProbeArchive.rangeDescription(selectedRange),
                        parameter: AXProbeArchive.axValue(for: selectedRange)
                    )
                    attempted = true
                }
                if let visibleRange {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "CFRange",
                        inputLabel: "visibleCharacterRange",
                        inputValue: AXProbeArchive.rangeDescription(visibleRange),
                        parameter: AXProbeArchive.axValue(for: visibleRange)
                    )
                    attempted = true
                }
            } else if name == (kAXStringForRangeParameterizedAttribute as String)
                || name == (kAXAttributedStringForRangeParameterizedAttribute as String) {
                if let selectedRange {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "CFRange",
                        inputLabel: "selectedTextRange",
                        inputValue: AXProbeArchive.rangeDescription(selectedRange),
                        parameter: AXProbeArchive.axValue(for: selectedRange)
                    )
                    attempted = true
                    if selectedRange.location > 0,
                       selectedRange.length == 0 {
                        let precedingRange = CFRange(
                            location: selectedRange.location - 1,
                            length: 1
                        )
                        try attemptParameterized(
                            captured,
                            name: name,
                            inputKind: "CFRange",
                            inputLabel: "precedingSelectedUTF16Unit",
                            inputValue: AXProbeArchive.rangeDescription(
                                precedingRange
                            ),
                            parameter: AXProbeArchive.axValue(
                                for: precedingRange
                            )
                        )
                    }
                }
            } else if name == (kAXLineForIndexParameterizedAttribute as String) {
                if let location = selectedRange?.location {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "Int",
                        inputLabel: "selectedLocation",
                        inputValue: "\(location)",
                        parameter: NSNumber(value: location)
                    )
                    attempted = true
                }
            } else if name == (kAXRangeForLineParameterizedAttribute as String) {
                if let lineNumber {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "Int",
                        inputLabel: "insertionPointLine",
                        inputValue: "\(lineNumber)",
                        parameter: NSNumber(value: lineNumber)
                    )
                    attempted = true
                }
                try attemptParameterized(
                    captured,
                    name: name,
                    inputKind: "Int",
                    inputLabel: "lineZero",
                    inputValue: "0",
                    parameter: NSNumber(value: 0)
                )
                attempted = true
            } else if name == "AXBoundsForTextMarkerRange" {
                if let selectedTextMarkerRange {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "TextMarkerRange",
                        inputLabel: "selectedTextMarkerRange",
                        inputValue: "AXSelectedTextMarkerRange",
                        parameter: selectedTextMarkerRange
                    )
                    attempted = true
                }
            } else if name == "AXStringForTextMarkerRange" {
                if let selectedTextMarkerRange {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "TextMarkerRange",
                        inputLabel: "selectedTextMarkerRange",
                        inputValue: "AXSelectedTextMarkerRange",
                        parameter: selectedTextMarkerRange
                    )
                    attempted = true
                }
            } else if name == "AXTextMarkerForIndex" {
                if let location = selectedRange?.location {
                    try attemptParameterized(
                        captured,
                        name: name,
                        inputKind: "Int",
                        inputLabel: "selectedLocation",
                        inputValue: "\(location)",
                        parameter: NSNumber(value: location)
                    )
                    attempted = true
                }
            }

            if !attempted {
                try archive.insertParameterizedAttributeRecord(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    name: name,
                    inputKind: "notAttempted",
                    inputLabel: nil,
                    inputValue: nil,
                    status: "exposed",
                    resultKind: nil,
                    resultText: nil
                )
                counters.parameterizedAttributes += 1
            }
        }
    }

    private mutating func attemptParameterized(
        _ captured: CapturedElement,
        name: String,
        inputKind: String,
        inputLabel: String,
        inputValue: String,
        parameter: AnyObject?
    ) throws {
        guard let parameter else {
            try archive.insertParameterizedAttributeRecord(
                captureID: captureID,
                nodeID: captured.nodeID,
                name: name,
                inputKind: inputKind,
                inputLabel: inputLabel,
                inputValue: inputValue,
                status: "inputUnavailable",
                resultKind: nil,
                resultText: nil
            )
            counters.parameterizedAttributes += 1
            return
        }
        let result = AXProbeArchive.parameterizedAttributeValue(captured.element, name: name, parameter: parameter)
        switch result {
        case .success(let value):
            let formatted = AXProbeArchive.formatValue(value)
            try archive.insertParameterizedAttributeRecord(
                captureID: captureID,
                nodeID: captured.nodeID,
                name: name,
                inputKind: inputKind,
                inputLabel: inputLabel,
                inputValue: inputValue,
                status: "available",
                resultKind: formatted.kind,
                resultText: formatted.text
            )
        case .failure(let error):
            try archive.insertParameterizedAttributeRecord(
                captureID: captureID,
                nodeID: captured.nodeID,
                name: name,
                inputKind: inputKind,
                inputLabel: inputLabel,
                inputValue: inputValue,
                status: AXProbeArchive.statusDescription(error),
                resultKind: nil,
                resultText: nil
            )
        }
        counters.parameterizedAttributes += 1
    }

    private mutating func captureActions(for captured: CapturedElement) throws {
        for action in AXProbeArchive.actionNames(captured.element) {
            try archive.insertAction(captureID: captureID, nodeID: captured.nodeID, name: action)
            counters.actions += 1
        }
    }

    private mutating func captureTextSurface(for captured: CapturedElement) throws {
        let role = AXProbeArchive.stringAttribute(captured.element, kAXRoleAttribute as String) ?? ""
        let value = AXProbeArchive.stringValueAttribute(captured.element, kAXValueAttribute as String)
        let selectedRange = AXProbeArchive.cfRangeAttribute(captured.element, kAXSelectedTextRangeAttribute as String)
        let visibleRange = AXProbeArchive.cfRangeAttribute(captured.element, kAXVisibleCharacterRangeAttribute as String)
        let numberOfCharacters = AXProbeArchive.intAttribute(captured.element, kAXNumberOfCharactersAttribute as String)
        let placeholder = AXProbeArchive.stringValueAttribute(captured.element, "AXPlaceholderValue")
            ?? AXProbeArchive.stringValueAttribute(captured.element, "AXPlaceholder")
        let valueSettable = AXProbeArchive.isSettable(captured.element, kAXValueAttribute as String)
        let looksTextual = role.localizedCaseInsensitiveContains("Text")
            || value != nil
            || selectedRange != nil
            || numberOfCharacters != nil
            || placeholder != nil
        guard looksTextual else { return }
        try archive.insertTextSurface(
            captureID: captureID,
            nodeID: captured.nodeID,
            observedText: value,
            selectedLocation: selectedRange?.location,
            selectedLength: selectedRange?.length,
            numberOfCharacters: numberOfCharacters,
            placeholder: placeholder,
            valueReadable: value != nil,
            valueSettable: valueSettable,
            visibleLocation: visibleRange?.location,
            visibleLength: visibleRange?.length
        )
        counters.textSurfaces += 1

        try recordCapability(
            "textSurface.\(captured.nodeID).valueReadable",
            status: value != nil ? "available" : "unavailable",
            evidenceNodeID: captured.nodeID,
            evidence: value == nil ? "AXValue is unavailable or non-string." : "AXValue is readable."
        )
        try recordCapability(
            "textSurface.\(captured.nodeID).valueSettable",
            status: valueSettable ? "available" : "unavailable",
            evidenceNodeID: captured.nodeID,
            evidence: valueSettable ? "AXValue is settable." : "AXValue is not settable."
        )
        if placeholder != nil {
            try recordCapability(
                "textSurface.\(captured.nodeID).placeholderExposed",
                status: "available",
                evidenceNodeID: captured.nodeID,
                evidence: "Placeholder-like AX attribute is exposed."
            )
        }
    }

    private mutating func captureCaretAndLineGeometry(for captured: CapturedElement) throws {
        let selectedRange = AXProbeArchive.cfRangeAttribute(captured.element, kAXSelectedTextRangeAttribute as String)
        let lineNumber = AXProbeArchive.intAttribute(captured.element, kAXInsertionPointLineNumberAttribute as String)
        if let selectedRange {
            let rectResult = AXProbeArchive.boundsForRange(captured.element, selectedRange)
            switch rectResult {
            case .success(let rect):
                try archive.insertCaret(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    source: "AXBoundsForRange",
                    rangeLocation: selectedRange.location,
                    rangeLength: selectedRange.length,
                    markerIndex: nil,
                    lineNumber: lineNumber ?? -1,
                    rect: rect,
                    status: "available",
                    evidence: "Bounds for AXSelectedTextRange."
                )
            case .failure(let error):
                try archive.insertCaret(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    source: "AXBoundsForRange",
                    rangeLocation: selectedRange.location,
                    rangeLength: selectedRange.length,
                    markerIndex: nil,
                    lineNumber: lineNumber ?? -1,
                    rect: nil,
                    status: AXProbeArchive.statusDescription(error),
                    evidence: "Bounds for AXSelectedTextRange failed."
                )
            }
            counters.caretGeometry += 1
        }

        if let markerRange = AXProbeArchive.attributeObject(captured.element, "AXSelectedTextMarkerRange") {
            let result = AXProbeArchive.parameterizedAttributeValue(
                captured.element,
                name: "AXBoundsForTextMarkerRange",
                parameter: markerRange
            )
            switch result {
            case .success(let value):
                let rect = AXProbeArchive.rect(from: value)
                try archive.insertCaret(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    source: "AXBoundsForTextMarkerRange",
                    rangeLocation: selectedRange?.location ?? -1,
                    rangeLength: selectedRange?.length ?? -1,
                    markerIndex: selectedRange?.location,
                    lineNumber: lineNumber ?? -1,
                    rect: rect,
                    status: rect == nil ? "availableNonRect" : "available",
                    evidence: "Bounds for AXSelectedTextMarkerRange."
                )
            case .failure(let error):
                try archive.insertCaret(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    source: "AXBoundsForTextMarkerRange",
                    rangeLocation: selectedRange?.location ?? -1,
                    rangeLength: selectedRange?.length ?? -1,
                    markerIndex: selectedRange?.location,
                    lineNumber: lineNumber ?? -1,
                    rect: nil,
                    status: AXProbeArchive.statusDescription(error),
                    evidence: "Bounds for AXSelectedTextMarkerRange failed."
                )
            }
            counters.caretGeometry += 1
        }

        if let lineNumber {
            let lineRangeResult = AXProbeArchive.rangeForLine(captured.element, lineNumber)
            switch lineRangeResult {
            case .success(let range):
                let rect = try? AXProbeArchive.boundsForRange(captured.element, range).get()
                try archive.insertLineGeometry(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    lineNumber: lineNumber,
                    rangeLocation: range.location,
                    rangeLength: range.length,
                    rect: rect,
                    status: rect == nil ? "rangeOnly" : "available",
                    evidence: "AXRangeForLine at insertion point line."
                )
            case .failure(let error):
                try archive.insertLineGeometry(
                    captureID: captureID,
                    nodeID: captured.nodeID,
                    lineNumber: lineNumber,
                    rangeLocation: nil,
                    rangeLength: nil,
                    rect: nil,
                    status: AXProbeArchive.statusDescription(error),
                    evidence: "AXRangeForLine failed at insertion point line."
                )
            }
            counters.lineGeometry += 1
        }
    }

    private mutating func recordCapability(
        _ name: String,
        status: String,
        evidenceNodeID: String?,
        evidence: String
    ) throws {
        try archive.insertCapability(
            captureID: captureID,
            name: name,
            status: status,
            evidenceNodeID: evidenceNodeID,
            evidence: evidence
        )
        counters.capabilities += 1
    }

    private mutating func markIncomplete(_ reason: String) {
        incompleteReasons.append(reason)
    }

    private func ancestorChain(from focused: AXUIElement) -> [AXUIElement] {
        var output: [AXUIElement] = [focused]
        var current = focused
        var seen = AXProbeElementIdentitySet()
        seen.insert(focused)
        for _ in 0..<80 {
            guard let parent = AXProbeArchive.elementAttribute(current, kAXParentAttribute as String) else { break }
            guard seen.insert(parent) else { break }
            output.append(parent)
            current = parent
        }
        return output
    }
}
