import EditorBridgeKit
import XCTest

final class EditorBridgeKitTests: XCTestCase {
    func testBuiltInCapabilitiesIncludeProbeTargets() {
        let adapters = BuiltInEditorAdapters.makeAll()
        let ids = Set(adapters.map { $0.capabilities.adapterID })

        XCTAssertTrue(ids.contains("markedit"))
        XCTAssertTrue(ids.contains("textastic"))
        XCTAssertTrue(ids.contains("textedit"))
        XCTAssertTrue(ids.contains("ia-writer"))
    }

    func testMarkEditRequiresSnapshotBeforeImmediateWrite() {
        let markEdit = BuiltInEditorAdapters.makeAll()
            .map(\.capabilities)
            .first { $0.adapterID == "markedit" }

        XCTAssertEqual(markEdit?.recommendedMode, .agentic)
        XCTAssertEqual(markEdit?.writeTouchesDiskImmediately, true)
        XCTAssertEqual(markEdit?.requiresSnapshotBeforeWrite, true)
        XCTAssertEqual(markEdit?.canSave, true)
        XCTAssertEqual(markEdit?.canUndo, true)
    }

    func testProbeRanksInstalledAutomationCandidates() {
        let probes = EditorBridgeProbe.probe([
            EditorCapabilities(
                adapterID: "missing",
                appName: "Missing",
                bundleID: "not.a.real.editorbridge.app",
                recommendedMode: .agentic,
                canReadWholeBuffer: true,
                canWriteWholeBuffer: true,
                canReadSelection: true,
                canWriteSelection: true,
                canSetSelectionRange: true,
                canReadFilePath: false,
                canSave: true,
                canUndo: true,
                writeTouchesDiskImmediately: false,
                requiresSnapshotBeforeWrite: true
            ),
            EditorCapabilities(
                adapterID: "textedit",
                appName: "TextEdit",
                bundleID: "com.apple.TextEdit",
                recommendedMode: .surgical,
                canReadWholeBuffer: true,
                canWriteWholeBuffer: true,
                canReadSelection: false,
                canWriteSelection: false,
                canSetSelectionRange: false,
                canReadFilePath: true,
                canSave: true,
                canUndo: true,
                writeTouchesDiskImmediately: false,
                requiresSnapshotBeforeWrite: true
            ),
        ])

        XCTAssertEqual(probes.first?.capabilities.adapterID, "textedit")
        XCTAssertGreaterThan(probes.first?.automationScore ?? 0, probes.last?.automationScore ?? 0)
        XCTAssertEqual(probes.last?.installed, false)
    }

    func testPatchEngineAppliesLiteralReplacement() throws {
        let patch = EditorPatch(hunks: [
            EditorPatchHunk(find: "Alpha", replace: "Beta"),
            EditorPatchHunk(find: "Tail", replace: "End"),
        ])

        let result = try EditorPatchEngine.apply(patch, to: "Alpha\nTail\n")

        XCTAssertEqual(result, "Beta\nEnd\n")
    }

    func testPatchEngineRejectsUnexpectedOccurrenceCount() {
        let patch = EditorPatch(hunks: [
            EditorPatchHunk(find: "Alpha", replace: "Beta", expectedOccurrences: 1),
        ])

        XCTAssertThrowsError(try EditorPatchEngine.apply(patch, to: "Alpha\nAlpha\n"))
    }

    func testUnifiedDiffReplacementParsesToPatch() throws {
        let diff = """
        --- a/test.md
        +++ b/test.md
        @@ -1,3 +1,3 @@
         Intro
        -Alpha line
        +Beta line
         Tail
        """

        let patch = try EditorPatchEngine.parseUnifiedDiff(diff)
        let result = try EditorPatchEngine.apply(patch, to: "Intro\nAlpha line\nTail")

        XCTAssertEqual(result, "Intro\nBeta line\nTail")
    }

    func testUnifiedDiffInsertionWithContextParsesToPatch() throws {
        let diff = """
        diff --git a/test.md b/test.md
        index 1111111..2222222 100644
        --- a/test.md
        +++ b/test.md
        @@ -1,2 +1,3 @@
         Intro
        +Inserted
         Tail
        """

        let patch = try EditorPatchEngine.parseUnifiedDiff(diff)
        let result = try EditorPatchEngine.apply(patch, to: "Intro\nTail")

        XCTAssertEqual(result, "Intro\nInserted\nTail")
    }

    func testUnifiedDiffReplacementMatchesDocumentWithoutTrailingNewline() throws {
        let diff = """
        --- a/test.md
        +++ b/test.md
        @@ -1,4 +1,4 @@
         # Title
         
        -Alpha line
        +Beta line
         Tail line
        """

        let patch = try EditorPatchEngine.parseUnifiedDiff(diff)
        let result = try EditorPatchEngine.apply(patch, to: "# Title\n\nAlpha line\nTail line")

        XCTAssertEqual(result, "# Title\n\nBeta line\nTail line")
    }

    func testSnapshotStoreReturnsNewestFirst() async {
        let store = EditorSnapshotStore()
        let older = EditorSnapshot(
            id: "older",
            document: sampleDocument(text: "older"),
            createdAt: Date(timeIntervalSince1970: 10)
        )
        let newer = EditorSnapshot(
            id: "newer",
            document: sampleDocument(text: "newer"),
            createdAt: Date(timeIntervalSince1970: 20)
        )

        await store.put(older)
        await store.put(newer)

        let listed = await store.list()
        XCTAssertEqual(listed.map(\.id), ["newer", "older"])
    }

    func testRestoreSnapshotBypassesStaleCurrentBuffer() async throws {
        let adapter = FakeEditorAdapter(text: "Original")
        let service = EditorBridgeService(adapters: [adapter])
        let snapshot = try await service.snapshot(adapterID: "fake")

        _ = try await service.applyWholeText(
            adapterID: "fake",
            text: "Changed",
            snapshotID: snapshot.id
        )

        let restore = try await service.restoreSnapshot(id: snapshot.id)
        let document = try await service.read(adapterID: "fake")

        XCTAssertTrue(restore.verified)
        XCTAssertEqual(document.text, "Original")
    }

    func testServiceRecordsRecentOperationEventsNewestFirst() async throws {
        let adapter = FakeEditorAdapter(text: "Original")
        let service = EditorBridgeService(adapters: [adapter])
        let snapshot = try await service.snapshot(adapterID: "fake")

        _ = try await service.applyWholeText(adapterID: "fake", text: "Changed", snapshotID: snapshot.id)
        _ = try await service.restoreSnapshot(id: snapshot.id)

        let events = await service.listEvents()
        XCTAssertEqual(events.prefix(3).map(\.operation), [.restoreSnapshot, .applyText, .snapshot])
        XCTAssertEqual(events.first?.adapterID, "fake")
        XCTAssertEqual(events.first?.snapshotID, snapshot.id)
        XCTAssertEqual(events.first?.verified, true)
    }

    func testEventStoreKeepsConfiguredLimit() async {
        let store = EditorBridgeEventStore(limit: 2)
        await store.append(EditorBridgeEvent(operation: .read, adapterID: "one"))
        await store.append(EditorBridgeEvent(operation: .save, adapterID: "two"))
        await store.append(EditorBridgeEvent(operation: .undo, adapterID: "three"))

        let events = await store.list()
        XCTAssertEqual(events.map(\.adapterID), ["three", "two"])
    }

    private func sampleDocument(text: String) -> EditorDocument {
        EditorDocument(
            adapterID: "test",
            appName: "Test",
            bundleID: "test.bundle",
            name: "test.md",
            path: nil,
            text: text
        )
    }
}

private actor FakeEditorState {
    var text: String

    init(text: String) {
        self.text = text
    }
}

private struct FakeEditorAdapter: EditorAdapter {
    let capabilities = EditorCapabilities(
        adapterID: "fake",
        appName: "Fake",
        bundleID: "fake.bundle",
        recommendedMode: .agentic,
        canReadWholeBuffer: true,
        canWriteWholeBuffer: true,
        canReadSelection: true,
        canWriteSelection: true,
        canSetSelectionRange: true,
        canReadFilePath: false,
        canSave: true,
        canUndo: true,
        writeTouchesDiskImmediately: false,
        requiresSnapshotBeforeWrite: true
    )

    private let state: FakeEditorState

    init(text: String) {
        self.state = FakeEditorState(text: text)
    }

    func readDocument() async throws -> EditorDocument {
        EditorDocument(
            adapterID: capabilities.adapterID,
            appName: capabilities.appName,
            bundleID: capabilities.bundleID,
            name: "fake.md",
            path: nil,
            text: await state.text
        )
    }

    func readSelection() async throws -> String {
        ""
    }

    func replaceSelection(with text: String) async throws -> EditorMutationResult {
        throw EditorBridgeError.unsupportedOperation("replaceSelection")
    }

    func selectRange(_ range: EditorTextRange) async throws -> EditorMutationResult {
        throw EditorBridgeError.unsupportedOperation("selectRange")
    }

    func applyWholeText(_ text: String, snapshot: EditorSnapshot?) async throws -> EditorMutationResult {
        guard let snapshot else {
            throw EditorBridgeError.missingSnapshot
        }
        guard await state.text == snapshot.document.text else {
            throw EditorBridgeError.staleSnapshot(expected: snapshot.id, actual: "fake")
        }
        await setText(text)
        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: "fake.md",
            path: nil,
            snapshotID: snapshot.id,
            verified: true
        )
    }

    func restoreSnapshot(_ snapshot: EditorSnapshot) async throws -> EditorMutationResult {
        await setText(snapshot.document.text)
        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: "fake.md",
            path: nil,
            snapshotID: snapshot.id,
            verified: true
        )
    }

    func save() async throws -> EditorCommandResult {
        EditorCommandResult(adapterID: capabilities.adapterID, documentName: "fake.md", path: nil, command: "save", verified: true)
    }

    func undo() async throws -> EditorCommandResult {
        EditorCommandResult(adapterID: capabilities.adapterID, documentName: "fake.md", path: nil, command: "undo", verified: true)
    }

    private func setText(_ text: String) async {
        await state.setText(text)
    }
}

private extension FakeEditorState {
    func setText(_ newText: String) {
        text = newText
    }
}
