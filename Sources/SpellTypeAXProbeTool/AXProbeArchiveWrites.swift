import Foundation

extension AXProbeArchive {
    func seedFixture(_ fixture: AXProbeFixture) throws {
        let now = Date()
        let captureID = "\(fixture.rawValue)-fixture-\(Int(now.timeIntervalSince1970))"
        let expires = Calendar.current.date(byAdding: .day, value: freshnessDays, to: now) ?? now
        let scenario = scenario(id: "\(fixture.rawValue).fixture")
        try database.transaction {
            try database.run("DELETE FROM captures WHERE id = ?", [captureID])
            try insertCapture(
                id: captureID,
                appName: fixture.appName,
                workflow: "synthetic-\(fixture.rawValue)",
                scenario: scenario,
                captureScope: .focused,
                capturedAt: now,
                expiresAt: expires
            )
            switch fixture {
            case .slack:
                try seedSlack(captureID: captureID)
            case .teams:
                try seedTeams(captureID: captureID)
            case .messages:
                try seedMessages(captureID: captureID)
            }
            try updateCaptureCompletion(
                captureID: captureID,
                focusedNodeID: "compose",
                rootNodeID: "app",
                status: "complete",
                incompleteReason: nil
            )
        }
    }

    private func seedSlack(captureID: String) throws {
        try insertNode(
            captureID: captureID,
            nodeID: "app",
            parentID: nil,
            role: "AXApplication",
            subrole: nil,
            identifier: "Slack",
            domID: nil,
            title: "Slack",
            description: nil,
            value: nil,
            depth: 0,
            childIndex: 0,
            frame: nil
        )
        try insertNode(
            captureID: captureID,
            nodeID: "compose",
            parentID: "app",
            role: "AXTextArea",
            subrole: nil,
            identifier: "message-input",
            domID: "message-input",
            title: nil,
            description: "Message",
            value: "I can review this today",
            depth: 1,
            childIndex: 0,
            frame: Rect(x: 420, y: 920, width: 860, height: 44)
        )
        try insertEdge(captureID: captureID, parentID: "app", childID: "compose", childIndex: 0, sourceAttribute: "fixture")
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXValue", kind: "String", value: "I can review this today")
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXSelectedTextRange", kind: "CFRange", value: "loc:23,len:0")
        try insertParameterizedAttribute(
            captureID: captureID,
            nodeID: "compose",
            name: "AXBoundsForTextMarkerRange",
            inputKind: "TextMarkerRange",
            inputLabel: "selection",
            inputValue: "AXSelectedTextMarkerRange",
            status: "available",
            resultKind: "CGRect",
            resultText: "x:610,y:929,width:0,height:19"
        )
        try insertAction(captureID: captureID, nodeID: "compose", name: "AXConfirm")
        try insertTextSurface(
            captureID: captureID,
            nodeID: "compose",
            observedText: "I can review this today",
            selectedLocation: 23,
            selectedLength: 0,
            numberOfCharacters: 23,
            placeholder: nil
        )
        try insertCaret(
            captureID: captureID,
            nodeID: "compose",
            source: "textMarker",
            rangeLocation: 23,
            rangeLength: 0,
            markerIndex: nil,
            lineNumber: 0,
            rect: Rect(x: 610, y: 929, width: 0, height: 19),
            status: "available",
            evidence: "TextMarker bounds are the primary Slack cursor path in current adapter code."
        )
        try insertCapability(
            captureID: captureID,
            name: "sameFocusedSurfaceProof",
            status: "required",
            evidenceNodeID: "compose",
            evidence: "Deferred injection should re-check focused element/signature before posting text."
        )
        try insertCapability(
            captureID: captureID,
            name: "textMarkerCaretBounds",
            status: "available",
            evidenceNodeID: "compose",
            evidence: "Synthetic Slack fixture exposes AXBoundsForTextMarkerRange."
        )
    }

    private func seedTeams(captureID: String) throws {
        try insertNode(
            captureID: captureID,
            nodeID: "app",
            parentID: nil,
            role: "AXApplication",
            subrole: nil,
            identifier: "Teams",
            domID: nil,
            title: "Microsoft Teams",
            description: nil,
            value: nil,
            depth: 0,
            childIndex: 0,
            frame: nil
        )
        try insertNode(
            captureID: captureID,
            nodeID: "compose",
            parentID: "app",
            role: "AXTextArea",
            subrole: nil,
            identifier: "new-message-compose",
            domID: "new-message-compose",
            title: nil,
            description: "Type a message",
            value: "Type a message",
            depth: 1,
            childIndex: 0,
            frame: Rect(x: 360, y: 900, width: 940, height: 52)
        )
        try insertEdge(captureID: captureID, parentID: "app", childID: "compose", childIndex: 0, sourceAttribute: "fixture")
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXValue", kind: "String", value: "Type a message")
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXSelectedTextRange", kind: "CFRange", value: "loc:0,len:0")
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXNumberOfCharacters", kind: "Int", value: "0")
        try insertParameterizedAttribute(
            captureID: captureID,
            nodeID: "compose",
            name: "AXTextMarkerForIndex",
            inputKind: "Int",
            inputLabel: "cursor",
            inputValue: "0",
            status: "available",
            resultKind: "TextMarker",
            resultText: "opaque"
        )
        try insertAction(captureID: captureID, nodeID: "compose", name: "AXConfirm")
        try insertTextSurface(
            captureID: captureID,
            nodeID: "compose",
            observedText: "Type a message",
            selectedLocation: 0,
            selectedLength: 0,
            numberOfCharacters: 0,
            placeholder: "Type a message"
        )
        try insertCaret(
            captureID: captureID,
            nodeID: "compose",
            source: "selectedRange+markerIndex+axChars",
            rangeLocation: 0,
            rangeLength: 0,
            markerIndex: 0,
            lineNumber: 0,
            rect: Rect(x: 370, y: 913, width: 0, height: 18),
            status: "requiresProof",
            evidence: "Teams fixture models marker/selected-range/AX-character-count agreement."
        )
        try insertCapability(
            captureID: captureID,
            name: "placeholderValueFiltering",
            status: "required",
            evidenceNodeID: "compose",
            evidence: "AXValue can equal placeholder text and should not overwrite draft buffer."
        )
        try insertCapability(
            captureID: captureID,
            name: "caretProof",
            status: "required",
            evidenceNodeID: "compose",
            evidence: "Synthetic Teams fixture requires marker/range/character-count proof before repaint."
        )
    }

    private func seedMessages(captureID: String) throws {
        let draft = "I can join on Tuesday"
        let quotedBody = "We are giving Emily a birthday surprise gift. Everyone is pitching in a 100 dollars."

        try insertNode(
            captureID: captureID,
            nodeID: "app",
            parentID: nil,
            role: "AXApplication",
            subrole: nil,
            identifier: "Messages",
            domID: nil,
            title: "Messages",
            description: nil,
            value: nil,
            depth: 0,
            childIndex: 0,
            frame: nil
        )
        try insertNode(
            captureID: captureID,
            nodeID: "window",
            parentID: "app",
            role: "AXWindow",
            subrole: nil,
            identifier: nil,
            domID: nil,
            title: "Bhupender Singh",
            description: nil,
            value: nil,
            depth: 1,
            childIndex: 0,
            frame: Rect(x: 0, y: 0, width: 1200, height: 1080)
        )
        try insertNode(
            captureID: captureID,
            nodeID: "transcript",
            parentID: "window",
            role: "AXGroup",
            subrole: nil,
            identifier: "TranscriptCollectionView",
            domID: nil,
            title: nil,
            description: "Messages",
            value: nil,
            depth: 2,
            childIndex: 0,
            frame: Rect(x: 360, y: 120, width: 640, height: 820)
        )
        try insertNode(
            captureID: captureID,
            nodeID: "message",
            parentID: "transcript",
            role: "AXGroup",
            subrole: nil,
            identifier: nil,
            domID: nil,
            title: nil,
            description: "Bhupender Singh, \(quotedBody), 9:35 PM",
            value: nil,
            depth: 3,
            childIndex: 0,
            frame: Rect(x: 420, y: 760, width: 520, height: 44)
        )
        try insertNode(
            captureID: captureID,
            nodeID: "entry",
            parentID: "window",
            role: "AXGroup",
            subrole: nil,
            identifier: "MessageEntryView",
            domID: nil,
            title: nil,
            description: nil,
            value: nil,
            depth: 2,
            childIndex: 1,
            frame: Rect(x: 386, y: 1000, width: 600, height: 48)
        )
        try insertNode(
            captureID: captureID,
            nodeID: "compose",
            parentID: "entry",
            role: "AXTextField",
            subrole: nil,
            identifier: "messageBodyField",
            domID: nil,
            title: nil,
            description: "Message",
            value: draft,
            depth: 3,
            childIndex: 0,
            frame: Rect(x: 393, y: 1008, width: 580, height: 37)
        )

        try insertEdge(captureID: captureID, parentID: "app", childID: "window", childIndex: 0, sourceAttribute: "fixture")
        try insertEdge(captureID: captureID, parentID: "window", childID: "transcript", childIndex: 0, sourceAttribute: "fixture")
        try insertEdge(captureID: captureID, parentID: "transcript", childID: "message", childIndex: 0, sourceAttribute: "fixture")
        try insertEdge(captureID: captureID, parentID: "window", childID: "entry", childIndex: 1, sourceAttribute: "fixture")
        try insertEdge(captureID: captureID, parentID: "entry", childID: "compose", childIndex: 0, sourceAttribute: "fixture")

        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXValue", kind: "String", value: draft)
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXSelectedTextRange", kind: "CFRange", value: "loc:21,len:0")
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXPlaceholderValue", kind: "String", value: "iMessage")
        try insertAttribute(captureID: captureID, nodeID: "compose", name: "AXHelp", kind: "String", value: "Bhupender Singh")
        try insertParameterizedAttribute(
            captureID: captureID,
            nodeID: "compose",
            name: "AXBoundsForRange",
            inputKind: "CFRange",
            inputLabel: "selection",
            inputValue: "loc:21,len:0",
            status: "available",
            resultKind: "CGRect",
            resultText: "x:565,y:1015,width:0,height:22"
        )
        try insertAction(captureID: captureID, nodeID: "compose", name: "AXConfirm")
        try insertTextSurface(
            captureID: captureID,
            nodeID: "compose",
            observedText: draft,
            selectedLocation: 21,
            selectedLength: 0,
            numberOfCharacters: 21,
            placeholder: "iMessage"
        )
        try insertCaret(
            captureID: captureID,
            nodeID: "compose",
            source: "selectedRange+boundsForRange",
            rangeLocation: 21,
            rangeLength: 0,
            markerIndex: nil,
            lineNumber: 0,
            rect: Rect(x: 565, y: 1015, width: 0, height: 22),
            status: "available",
            evidence: "Messages fixture models the probed AXBoundsForRange caret path for messageBodyField."
        )
        try insertCapability(
            captureID: captureID,
            name: "messageBodyFieldOnly",
            status: "required",
            evidenceNodeID: "compose",
            evidence: "Messages search and To fields are AXTextField too, so the adapter must require messageBodyField/Message."
        )
        try insertCapability(
            captureID: captureID,
            name: "replyTranscriptProvenance",
            status: "required",
            evidenceNodeID: "transcript",
            evidence: "Messages reply context is allowed only when transcript description proves Reply transcript provenance."
        )
    }

    func insertNode(
        captureID: String,
        nodeID: String,
        parentID: String?,
        role: String,
        subrole: String?,
        identifier: String?,
        domID: String?,
        title: String?,
        description: String?,
        value: String?,
        depth: Int,
        childIndex: Int,
        frame: Rect?
    ) throws {
        try database.run(
            """
            INSERT INTO nodes(
              capture_id, node_id, parent_node_id, role, subrole, identifier,
              dom_identifier, title, description, value_text, depth, child_index,
              frame_x, frame_y, frame_width, frame_height
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                captureID, nodeID, parentID, role, subrole, identifier, domID,
                title, description, value, depth, childIndex,
                frame?.x, frame?.y, frame?.width, frame?.height,
            ]
        )
    }

    func insertEdge(
        captureID: String,
        parentID: String,
        childID: String,
        childIndex: Int,
        sourceAttribute: String?
    ) throws {
        try database.run(
            """
            INSERT OR IGNORE INTO edges(
              capture_id, parent_node_id, child_node_id, child_index, source_attribute
            ) VALUES (?, ?, ?, ?, ?)
            """,
            [captureID, parentID, childID, childIndex, sourceAttribute]
        )
    }

    private func insertAttribute(captureID: String, nodeID: String, name: String, kind: String, value: String) throws {
        try insertAttributeRecord(
            captureID: captureID,
            nodeID: nodeID,
            name: name,
            status: "available",
            kind: kind,
            value: value
        )
    }

    func insertAttributeRecord(
        captureID: String,
        nodeID: String,
        name: String,
        status: String,
        kind: String?,
        value: String?
    ) throws {
        let archived = try archiveTextValue(
            value ?? "",
            captureID: captureID,
            nodeID: nodeID,
            bucket: "attributes",
            name: name
        )
        try database.run(
            """
            INSERT INTO attributes(
              capture_id, node_id, name, status, value_kind, value_text,
              value_length, is_truncated, full_value_path
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                captureID, nodeID, name, status, kind, value == nil ? nil : archived.inlineText,
                value == nil ? nil : archived.length, value == nil ? false : archived.isTruncated,
                value == nil ? nil : archived.fullValuePath,
            ]
        )
    }

    private func insertParameterizedAttribute(
        captureID: String,
        nodeID: String,
        name: String,
        inputKind: String,
        inputLabel: String,
        inputValue: String,
        status: String,
        resultKind: String,
        resultText: String
    ) throws {
        try insertParameterizedAttributeRecord(
            captureID: captureID,
            nodeID: nodeID,
            name: name,
            inputKind: inputKind,
            inputLabel: inputLabel,
            inputValue: inputValue,
            status: status,
            resultKind: resultKind,
            resultText: resultText
        )
    }

    func insertParameterizedAttributeRecord(
        captureID: String,
        nodeID: String,
        name: String,
        inputKind: String,
        inputLabel: String?,
        inputValue: String?,
        status: String,
        resultKind: String?,
        resultText: String?
    ) throws {
        let archived = try archiveTextValue(
            resultText ?? "",
            captureID: captureID,
            nodeID: nodeID,
            bucket: "parameterized-attributes",
            name: "\(name)-\(inputLabel ?? "none")"
        )
        try database.run(
            """
            INSERT INTO parameterized_attributes(
              capture_id, node_id, name, input_kind, input_label, input_value,
              status, result_kind, result_text, result_length, is_truncated,
              full_value_path
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                captureID, nodeID, name, inputKind, inputLabel, inputValue,
                status, resultKind, resultText == nil ? nil : archived.inlineText,
                resultText == nil ? nil : archived.length,
                resultText == nil ? false : archived.isTruncated,
                resultText == nil ? nil : archived.fullValuePath,
            ]
        )
    }

    func archiveTextValue(
        _ value: String,
        captureID: String,
        nodeID: String,
        bucket: String,
        name: String
    ) throws -> ArchivedTextValue {
        guard value.count > maxInlineValueCharacters else {
            return ArchivedTextValue(
                inlineText: value,
                length: value.count,
                isTruncated: false,
                fullValuePath: nil
            )
        }

        let directory = databasePath
            .deletingLastPathComponent()
            .appendingPathComponent("values")
            .appendingPathComponent(AXProbeArchiveIdentity.safePathComponent(captureID))
            .appendingPathComponent(AXProbeArchiveIdentity.safePathComponent(nodeID))
            .appendingPathComponent(AXProbeArchiveIdentity.safePathComponent(bucket))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory
            .appendingPathComponent(AXProbeArchiveIdentity.safePathComponent(name))
            .appendingPathExtension("txt")
        try value.write(to: file, atomically: true, encoding: .utf8)

        return ArchivedTextValue(
            inlineText: String(value.prefix(maxInlineValueCharacters)),
            length: value.count,
            isTruncated: true,
            fullValuePath: file.path
        )
    }

    func insertAction(captureID: String, nodeID: String, name: String) throws {
        try database.run(
            "INSERT INTO actions(capture_id, node_id, name) VALUES (?, ?, ?)",
            [captureID, nodeID, name]
        )
    }

    func insertTextSurface(
        captureID: String,
        nodeID: String,
        observedText: String?,
        selectedLocation: Int?,
        selectedLength: Int?,
        numberOfCharacters: Int?,
        placeholder: String?,
        valueReadable: Bool = true,
        valueSettable: Bool = true,
        visibleLocation: Int? = nil,
        visibleLength: Int? = nil
    ) throws {
        let archivedObservedText: ArchivedTextValue?
        if let observedText {
            archivedObservedText = try archiveTextValue(
                observedText,
                captureID: captureID,
                nodeID: nodeID,
                bucket: "text-surfaces",
                name: "observed-text"
            )
        } else {
            archivedObservedText = nil
        }
        try database.run(
            """
            INSERT INTO text_surfaces(
              capture_id, node_id, value_readable, value_settable,
              selected_range_location, selected_range_length,
              visible_range_location, visible_range_length,
              number_of_characters, placeholder_text, observed_text,
              observed_text_length, observed_text_is_truncated,
              observed_text_full_value_path
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                captureID, nodeID, valueReadable, valueSettable, selectedLocation,
                selectedLength, visibleLocation, visibleLength, numberOfCharacters,
                placeholder, archivedObservedText?.inlineText,
                archivedObservedText?.length, archivedObservedText?.isTruncated ?? false,
                archivedObservedText?.fullValuePath,
            ]
        )
    }

    func insertCaret(
        captureID: String,
        nodeID: String,
        source: String,
        rangeLocation: Int,
        rangeLength: Int,
        markerIndex: Int?,
        lineNumber: Int,
        rect: Rect?,
        status: String,
        evidence: String
    ) throws {
        try database.run(
            """
            INSERT INTO caret_geometry(
              capture_id, node_id, source, range_location, range_length,
              marker_index, line_number, x, y, width, height, status, evidence
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                captureID, nodeID, source, rangeLocation, rangeLength,
                markerIndex, lineNumber, rect?.x, rect?.y, rect?.width, rect?.height,
                status, evidence,
            ]
        )
    }

    func insertLineGeometry(
        captureID: String,
        nodeID: String,
        lineNumber: Int,
        rangeLocation: Int?,
        rangeLength: Int?,
        rect: Rect?,
        status: String,
        evidence: String
    ) throws {
        try database.run(
            """
            INSERT INTO line_geometry(
              capture_id, node_id, line_number, range_location, range_length,
              x, y, width, height, status, evidence
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                captureID, nodeID, lineNumber, rangeLocation, rangeLength,
                rect?.x, rect?.y, rect?.width, rect?.height, status, evidence,
            ]
        )
    }

    func insertWindow(
        captureID: String,
        index: Int,
        nodeID: String,
        title: String?,
        role: String?,
        subrole: String?,
        isFocused: Bool,
        frame: Rect?
    ) throws {
        try database.run(
            """
            INSERT INTO windows(
              capture_id, window_index, node_id, title, role, subrole, is_focused,
              frame_x, frame_y, frame_width, frame_height
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                captureID, index, nodeID, title, role, subrole, isFocused,
                frame?.x, frame?.y, frame?.width, frame?.height,
            ]
        )
    }

    func insertCapability(
        captureID: String,
        name: String,
        status: String,
        evidenceNodeID: String?,
        evidence: String
    ) throws {
        try database.run(
            "INSERT INTO capabilities(capture_id, name, status, evidence_node_id, evidence) VALUES (?, ?, ?, ?, ?)",
            [captureID, name, status, evidenceNodeID, evidence]
        )
    }
}
