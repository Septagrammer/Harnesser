import XCTest
@testable import Harnesser

final class LiveAgentTests: XCTestCase {
    // Explicit opt-in only: consumes the signed-in account's Codex subscription quota.
    // Exercises the actual UI session -> Rust app-server -> model -> native tools -> disk route.
    @MainActor
    func testSubscriptionAgentSearchReadAndWrite() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_AGENT"] == "1" else {
            throw XCTSkip("Set HARNESSER_LIVE_AGENT=1 to test the actual signed-in account")
        }
        let session = ChatSession.shared
        for _ in 0..<100 where session.loading { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(session.loading)
        XCTAssertFalse(session.running)
        let workspace = Workspace(root: try Workspace.applicationRoot())
        let previous = try await workspace.selection()
        let previousProvider = session.provider
        session.selectProvider(.codex)
        let previousConversation = session.selected
        let previousDraft = session.draft
        let previousAttachment = session.attached
        defer {
            session.selectProvider(previousProvider)
            session.selected = previousConversation
            session.draft = previousDraft
            session.attached = previousAttachment
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Harnesser-live-" + UUID().uuidString)
        let fixture = VaultStore(root: root, identity: "fixture", name: "Runtime proof", history: root.appendingPathComponent(".history"))
        let source = "# Runtime proof\nToken: " + UUID().uuidString + "\n"
        _ = try await fixture.write(path: "Proof.md", text: source, expectedRevision: nil)
        await session.connect(root)
        XCTAssertEqual(session.vaultName, root.lastPathComponent, session.error ?? "")
        session.newConversation()
        session.draft = "Hi. Reply with exactly HELLO_OK without using tools."
        session.send()
        for _ in 0..<240 where session.running { try await Task.sleep(for: .milliseconds(500)) }
        if session.running { session.stop() }
        XCTAssertFalse(session.running, "Plain model response timed out")
        XCTAssertNil(session.error, session.error ?? "")
        XCTAssertEqual(session.current?.messages.last?.text.trimmingCharacters(in: .whitespacesAndNewlines), "HELLO_OK")
        session.draft = "Search the selected vault for Runtime proof, read the matching note, and append a new line VERIFIED_BY_CODEX using the returned revision. Use list_notes, read_note and write_note. Preserve the original text exactly."
        session.send()
        for _ in 0..<600 where session.running { try await Task.sleep(for: .milliseconds(500)) }
        if session.running { session.stop() }
        XCTAssertFalse(session.running, "Native turn exceeded the integration test deadline")
        XCTAssertNil(session.error, session.error ?? "")
        let completed = Set(session.activities.filter { $0.state == .succeeded }.map(\.name))
        XCTAssertTrue(completed.isSuperset(of: ["list_notes", "read_note", "write_note"]), "Actual tool calls: \(completed)")
        let updated = try await fixture.read("Proof.md")
        XCTAssertTrue(updated.text.hasPrefix(source), "The model must preserve existing content")
        XCTAssertTrue(updated.text.contains("VERIFIED_BY_CODEX"), updated.text)
        XCTAssertTrue(session.changes.contains { $0.path == "Proof.md" && $0.committedAt != nil })
        print("LIVE_AGENT_FIXTURE: retained at \(root.path); use XCTest assertions for verification status")
        if let previous {
            var stale = false
            let url = try URL(resolvingBookmarkData: previous.bookmark, options: .withoutUI, bookmarkDataIsStale: &stale)
            await session.connect(url)
        } else { await session.connect(nil) }
    }
}
