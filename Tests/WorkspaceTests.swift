import XCTest
@testable import Harnesser

final class WorkspaceTests: XCTestCase {
    private func vault(_ root: URL) -> VaultStore {
        VaultStore(root: root.appendingPathComponent("Notes"), identity: "test", name: "Test", history: root.appendingPathComponent("History"))
    }
    func testListingUsesNormalizedRootPaths() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let physical = root.appendingPathComponent("Physical")
        let alternate = URL(fileURLWithPath: physical.path + "/../Physical", isDirectory: true)
        try FileManager.default.createDirectory(at: physical, withIntermediateDirectories: true)
        let paths = ["English.md", "Nested/Русский.md"]
        let writer = VaultStore(root: physical, identity: "test", name: "Fixture", history: root.appendingPathComponent("History"))
        for path in paths { _ = try await writer.write(path: path, text: "# Original\nunique content", expectedRevision: nil) }
        for folder in [physical, alternate] {
            let reader = VaultStore(root: folder, identity: "test", name: "Fixture", history: root.appendingPathComponent("History"))
            let page = try await reader.list()
            XCTAssertEqual(Set(page.notes.map(\.path)), Set(paths))
            let matches = try await reader.list(query: "unique content")
            XCTAssertEqual(matches.notes.count, 2)
            for entry in page.notes {
                let note = try await reader.read(entry.path)
                XCTAssertEqual(note.text, "# Original\nunique content")
            }
        }
    }

    func testNoteEditsKeepBackupAndRejectStaleEditors() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = vault(root)
        for path in ["First.md", "Nested/Second.md"] {
            let first = try await store.write(path: path, text: "# Original", expectedRevision: nil)
            _ = try await store.write(path: path, text: "# Updated", expectedRevision: first.revision)
            do { _ = try await store.write(path: path, text: "Stale overwrite", expectedRevision: first.revision); XCTFail("Stale editor accepted") }
            catch VaultError.conflict { }
            let current = try await store.read(path)
            XCTAssertEqual(current.text, "# Updated")
            let changes = try await store.changes()
            XCTAssertEqual(changes.first?.before, "# Original")
            try await store.undo(changes[0].id)
            let restored = try await store.read(path)
            XCTAssertEqual(restored.text, "# Original")
        }
    }
    func testCreationUndoAndConflictProtectExternalWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = vault(root)
        _ = try await store.write(path: "New.md", text: "Created", expectedRevision: nil)
        let creation = try await store.changes()[0]
        // Another writer bypasses our actor, as Obsidian/iCloud would.
        try Data("External writer".utf8).write(to: root.appendingPathComponent("Notes/New.md"), options: .atomic)
        do { try await store.undo(creation.id); XCTFail("Undo overwrote external edit") } catch VaultError.conflict { }
        let current = try await store.read("New.md")
        XCTAssertEqual(current.text, "External writer")
        _ = try await store.write(path: "Other.md", text: "Other", expectedRevision: nil)
        let other = try await store.changes()[0]
        try await store.undo(other.id)
        do { _ = try await store.read("Other.md"); XCTFail("Created file not removed by undo") } catch VaultError.missing { }
        let journal = try await store.changes()
        XCTAssertTrue(journal.contains { $0.before == "Other" && $0.after == nil })
    }
    func testPathsSymlinksAndNewFileOverwriteRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = vault(root)
        _ = try await store.write(path: "Valid.md", text: "Original", expectedRevision: nil)
        for path in ["../escape.md", "/absolute.md", ".obsidian/config.md", "a/../../escape.md", "not-markdown.txt"] {
            do { _ = try await store.write(path: path, text: "Wrong", expectedRevision: nil); XCTFail(path) } catch VaultError.path { }
        }
        let outside = root.appendingPathComponent("Outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Notes/Link"), withDestinationURL: outside)
        do { _ = try await store.write(path: "Link/escape.md", text: "Wrong", expectedRevision: nil); XCTFail("Symlink accepted") } catch VaultError.path { }
        do { _ = try await store.write(path: "Valid.md", text: "Wrong", expectedRevision: nil); XCTFail("Create overwrote file") } catch VaultError.conflict { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("escape.md").path))
    }
    func testRealToolDispatchSearchReadWriteAndReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = vault(root), tools = VaultTools(vault: vault(root))
        let create = Data(#"{"path":"Projects/Orion.md","content":"Launch code ORION-4827","expected_revision":null}"#.utf8)
        let written = await tools.execute(id: "one", name: "write_note", arguments: create)
        XCTAssertTrue(written.success, written.text)
        let replay = await tools.execute(id: "one", name: "write_note", arguments: create)
        XCTAssertEqual(replay.text, written.text)
        let mismatchedReplay = await tools.execute(id: "one", name: "read_note", arguments: Data(#"{"path":"Projects/Orion.md"}"#.utf8))
        XCTAssertFalse(mismatchedReplay.success)
        let changes = try await store.changes()
        XCTAssertNotNil(changes.first?.committedAt)
        XCTAssertEqual(changes.count, 1)
        let found = await tools.execute(id: "two", name: "list_notes", arguments: Data(#"{"query":"4827","offset":0}"#.utf8))
        XCTAssertTrue(found.success); XCTAssertTrue(found.text.contains("Orion"))
        let read = await tools.execute(id: "three", name: "read_note", arguments: Data(#"{"path":"Projects/Orion.md"}"#.utf8))
        XCTAssertTrue(read.success); XCTAssertTrue(read.text.contains("revision"))
        let invalid = await tools.execute(id: "four", name: "write_note", arguments: Data(#"{"path":"Projects/Orion.md","content":"Overwrite","expected_revision":"stale"}"#.utf8))
        XCTAssertFalse(invalid.success)
        let bad = await tools.execute(id: "five", name: "unknown_tool", arguments: Data("{}".utf8))
        XCTAssertFalse(bad.success)
    }
    func testCoordinatedWritersCannotBothCommitTheSameRevision() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = vault(root)
        let note = try await store.write(path: "Race.md", text: "Original", expectedRevision: nil)
        let one = VaultTools(vault: vault(root)), two = VaultTools(vault: vault(root))
        @Sendable func arguments(_ text: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["path":"Race.md", "content":text, "expected_revision":note.revision])
        }
        async let first = one.execute(id: "a", name: "write_note", arguments: try arguments("One"))
        async let second = two.execute(id: "b", name: "write_note", arguments: try arguments("Two"))
        let replies = try await [first, second]
        XCTAssertEqual(replies.filter(\.success).count, 1)
        let final = try await store.read("Race.md")
        XCTAssertTrue(["One", "Two"].contains(final.text))
    }
    func testVaultRegistrySurvivesSwitchingBackToLocal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = Workspace(root: root)
        let selection = VaultSelection(id: "external", name: "Example", bookmark: Data([1, 2, 3]))
        try await workspace.select(selection)
        try await workspace.select(nil)
        let current = try await workspace.selection()
        let known = try await workspace.knownSelections()
        XCTAssertNil(current)
        XCTAssertEqual(known.first?.id, "external")
    }
    func testCancelledAndExpiredToolsCannotCommit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = vault(root)
        let first = try await store.write(path: "Existing.md", text: "Keep me", expectedRevision: nil)
        let lease = ToolLease(); lease.cancel()
        for path in ["Existing.md", "New.md"] {
            do {
                _ = try await store.write(path: path, text: "Wrong", expectedRevision: path == "Existing.md" ? first.revision : nil,
                    permit: VaultPermit(lease: lease, deadline: .distantFuture))
                XCTFail("Cancelled write committed")
            } catch is CancellationError { }
        }
        do {
            _ = try await store.write(path: "Expired.md", text: "Wrong", expectedRevision: nil,
                permit: VaultPermit(lease: ToolLease(), deadline: .distantPast))
            XCTFail("Expired write committed")
        } catch is CancellationError { }
        let existing = try await store.read("Existing.md")
        let changes = try await store.changes()
        XCTAssertEqual(existing.text, "Keep me")
        XCTAssertEqual(changes.count, 1)
    }
    func testConversationPersistsAndCorruptionIsNotEmptySuccess() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = Workspace(root: root)
        var conversation = Conversation()
        conversation.messages = [ChatMessage(role: "user", text: "Hello"), ChatMessage(role: "assistant", text: "Hi")]
        try await store.save([conversation])
        let reloaded = try await Workspace(root: root).conversations()
        XCTAssertEqual(reloaded.first?.id, conversation.id)
        XCTAssertEqual(reloaded.first?.messages.last?.text, "Hi")
        try Data("broken".utf8).write(to: root.appendingPathComponent("conversations.json"))
        do { _ = try await store.conversations(); XCTFail("Corruption must surface") } catch { }
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("conversations.json"), encoding: .utf8), "broken")
    }
}
