import XCTest
@testable import Harnesser

final class AppleAgentTests: XCTestCase {
    func testOldMessagesKeepCodexIdentity() throws {
        let data = Data("{\"id\":\"00000000-0000-0000-0000-000000000001\",\"role\":\"assistant\",\"text\":\"Old answer\"}".utf8)
        let message = try JSONDecoder().decode(ChatMessage.self, from: data)
        XCTAssertEqual(message.provider ?? .codex, .codex)
        var apple = message
        apple.provider = .apple
        XCTAssertEqual(try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(apple)).provider, .apple)
    }

    @available(iOS 26.0, *)
    func testAppleToolsPreserveConflictAndCancellationGuards() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = VaultStore(root: root, identity: "test", name: "Test", history: root.appendingPathComponent(".history"))
        let original = try await vault.write(path: "A.md", text: "Original", expectedRevision: nil)
        let tools = VaultTools(vault: vault)
        let bridge = AppleNoteBridge(tools: tools, activity: { _ in })
        let writer = AppleWriteNote(bridge: bridge)
        _ = try await vault.write(path: "A.md", text: "Concurrent edit", expectedRevision: original.revision)
        let conflict = try await writer.call(arguments: .init(path: "A.md", content: "Wrong", expected_revision: original.revision))
        XCTAssertFalse(try JSONDecoder().decode(ToolReply.self, from: Data(conflict.utf8)).success)
        tools.cancel()
        let stopped = try await writer.call(arguments: .init(path: "B.md", content: "Wrong", expected_revision: ""))
        XCTAssertFalse(try JSONDecoder().decode(ToolReply.self, from: Data(stopped.utf8)).success)
        let note = try await vault.read("A.md")
        XCTAssertEqual(note.text, "Concurrent edit")
    }

    @MainActor
    func testLocalModelReadsAndEditsOnDevice() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_APPLE"] == "1" else { throw XCTSkip("Opt in with HARNESSER_LIVE_APPLE=1") }
        XCTAssertNil(AppleAgent.unavailableReason, AppleAgent.unavailableReason ?? "")
        guard AppleAgent.unavailableReason == nil else { return }
        let session = ChatSession.shared
        for _ in 0..<100 where session.loading { try await Task.sleep(for: .milliseconds(100)) }
        let workspace = Workspace(root: try Workspace.applicationRoot())
        let previous = try await workspace.selection()
        let previousProvider = session.provider
        let previousConversation = session.selected
        let previousDraft = session.draft
        let previousAttachment = session.attached
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Harnesser-Apple-" + UUID().uuidString)
        let vault = VaultStore(root: root, identity: "test", name: "Apple proof", history: root.appendingPathComponent(".history"))
        let source = "# Apple proof\nKeep this token: " + UUID().uuidString + "\n"
        _ = try await vault.write(path: "Proof.md", text: source, expectedRevision: nil)
        await session.connect(root)
        session.selectProvider(.apple)
        session.newConversation()
        session.draft = "Find Apple proof using list_notes. Read Proof.md using read_note. Then append a line VERIFIED_BY_APPLE to Proof.md using write_note with its revision. Preserve all existing text exactly."
        session.send()
        for _ in 0..<360 where session.running { try await Task.sleep(for: .milliseconds(500)) }
        if session.running {
            session.stop()
            for _ in 0..<40 where session.running { try await Task.sleep(for: .milliseconds(500)) }
        }
        XCTAssertFalse(session.running, "Local model timed out")
        XCTAssertNil(session.error, session.error ?? "")
        let completed = Set(session.activities.filter { $0.state == .succeeded }.map(\.name))
        XCTAssertTrue(completed.isSuperset(of: ["list_notes", "read_note", "write_note"]), "Actual tools: \(completed)")
        let updated = try await vault.read("Proof.md")
        XCTAssertTrue(updated.text.hasPrefix(source), updated.text)
        XCTAssertTrue(updated.text.contains("VERIFIED_BY_APPLE"), updated.text)
        XCTAssertTrue(session.changes.contains { $0.path == "Proof.md" && $0.committedAt != nil })
        XCTAssertEqual(session.current?.messages.last?.provider, .apple)
        print("APPLE_AGENT_PROOF: \(root.path)")
        if let previous {
            var stale = false
            let url = try URL(resolvingBookmarkData: previous.bookmark, options: .withoutUI, bookmarkDataIsStale: &stale)
            await session.connect(url)
        } else { await session.connect(nil) }
        session.selectProvider(previousProvider)
        session.selected = previousConversation
        session.draft = previousDraft
        session.attached = previousAttachment
    }
}
