import XCTest
import SwiftUI
import MLXLMCommon
@testable import Harnesser

final class LocalAgentTests: XCTestCase {
    #if targetEnvironment(simulator)
    func testSimulatorRejectsInferenceBeforeLoadingOrWriting() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = VaultStore(root: root, identity: "fixture", name: "Fixture", history: root.appendingPathComponent(".history"))
        for prompt in ["Измени заметку", "Edit a note"] {
            do {
                _ = try await LocalModelStore.shared.respond(prompt: prompt, tools: VaultTools(vault: vault), status: { _ in XCTFail("Must not load") }, activity: { _ in XCTFail("Must not call tools") })
                XCTFail("Simulator must reject inference")
            } catch { XCTAssertTrue(error.localizedDescription.contains("physical iPhone")) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    #endif

    func testLocalToolPayloadExposesRevisionAndContentWithoutDoubleEncoding() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = VaultStore(root: root, identity: "fixture", name: "Fixture", history: root.appendingPathComponent(".history"))
        let dispatch = LocalToolDispatch(tools: VaultTools(vault: vault), activity: { _ in })
        for path in ["English.md", "Русский.md"] {
            let text = "# Original\nKeep \"quotes\", \\slashes, and single newlines.\n"
            let note = try await vault.write(path: path, text: text, expectedRevision: nil)
            let reply = try await dispatch.execute(.init(function: .init(name: "read_note", arguments: ["path": path])))
            let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any])
            XCTAssertEqual(fields["revision"] as? String, note.revision)
            XCTAssertEqual(fields["content"] as? String, text)
            XCTAssertNil(fields["text"], "The model must see fields, not an escaped JSON string")
            let written = try await dispatch.execute(.init(function: .init(name: "write_note", arguments: ["path": path, "content": text + "Appended\n", "expected_revision": note.revision])))
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(written.utf8)) as? [String: Any])
            XCTAssertEqual(saved["saved"] as? Bool, true)
            let actual = try await vault.read(path)
            XCTAssertEqual(actual.text, text + "Appended\n")
        }
    }

    func testRepeatedObservationsStopButFreshReadsRemainAllowed() async throws {
        for path in ["English.md", "Русский.md"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let vault = VaultStore(root: root, identity: "fixture", name: "Fixture", history: root.appendingPathComponent(".history"))
            let original = try await vault.write(path: path, text: "Original", expectedRevision: nil)
            let dispatch = LocalToolDispatch(tools: VaultTools(vault: vault), activity: { _ in })
            let read = ToolCall(function: .init(name: "read_note", arguments: ["path": path]))
            _ = try await dispatch.execute(read)
            _ = try await dispatch.execute(read)
            let newer = try await vault.write(path: path, text: "Concurrent edit", expectedRevision: original.revision)
            _ = try await dispatch.execute(read) // Same path, new revision: legitimate progress.
            _ = try await dispatch.execute(read)
            do { _ = try await dispatch.execute(read); XCTFail("Repeated observations must stop") }
            catch { XCTAssertTrue(error.localizedDescription.contains("without making progress")) }
            let actual = try await vault.read(path)
            XCTAssertEqual(actual.revision, newer.revision)
        }
    }

    func testFinishIsAnExplicitValidatedAction() throws {
        for message in ["Готово", "Done"] {
            let call = ToolCall(function: .init(name: "finish", arguments: ["message": message]))
            XCTAssertEqual(try LocalModelStore.finishMessage(call), message)
        }
        for args in [["message": ""], ["message": 3], ["message": "Done", "path": "note.md"]] as [[String: any Sendable]] {
            XCTAssertThrowsError(try LocalModelStore.finishMessage(.init(function: .init(name: "finish", arguments: args))))
        }
        XCTAssertNil(LocalModelStore.bareToolCall("I saved the note."))
        XCTAssertNil(LocalModelStore.bareToolCall("Заметка сохранена."))
    }

    func testUnresolvedWriteFailureCannotBecomeSuccessfulFinish() async throws {
        for path in ["English.md", "Русский.md"] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let vault = VaultStore(root: root, identity: "fixture", name: "Fixture", history: root.appendingPathComponent(".history"))
            let original = try await vault.write(path: path, text: "Original", expectedRevision: nil)
            let dispatch = LocalToolDispatch(tools: VaultTools(vault: vault), activity: { _ in })
            _ = try await dispatch.execute(.init(function: .init(name: "write_note", arguments: ["path": path, "content": "Updated", "expected_revision": "incorrect"])))
            do { try await dispatch.checkCompletion(); XCTFail("A failed write must not be reported as success") }
            catch { XCTAssertTrue(error.localizedDescription.contains("operation failed")) }
            _ = try await dispatch.execute(.init(function: .init(name: "read_note", arguments: ["path": path])))
            do { try await dispatch.checkCompletion(); XCTFail("A read does not resolve a failed save") } catch {}
            _ = try await dispatch.execute(.init(function: .init(name: "write_note", arguments: ["path": path, "content": "Updated", "expected_revision": original.revision])))
            try await dispatch.checkCompletion()
            let actual = try await vault.read(path)
            XCTAssertEqual(actual.text, "Updated")
        }
    }

    func testBareToolProtocolRequiresEntireExactObject() throws {
        for query in ["поездка", "garden"] {
            let text = "{\"name\":\"list_notes\",\"arguments\":{\"query\":\"\(query)\"}}"
            XCTAssertEqual(LocalModelStore.bareToolCall(text)?.function.name, "list_notes")
            XCTAssertNil(LocalModelStore.bareToolCall("Example: " + text))
            XCTAssertNil(LocalModelStore.bareToolCall("```json\n" + text + "\n```"))
        }
        XCTAssertNil(LocalModelStore.bareToolCall("{\"name\":\"write_note\",\"arguments\":[],\"extra\":true}"))
    }

    func testDispatchRejectsUnknownToolsStaleWritesAndCancelledWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = VaultStore(root: root, identity: "fixture", name: "Fixture", history: root.appendingPathComponent(".history"))
        let tools = VaultTools(vault: vault)
        let dispatch = LocalToolDispatch(tools: tools, activity: { _ in })
        for path in ["English.md", "Русский.md"] {
            let original = try await vault.write(path: path, text: "Original", expectedRevision: nil)
            _ = try await vault.write(path: path, text: "Newer edit", expectedRevision: original.revision)
            let reply = try await dispatch.execute(.init(function: .init(name: "write_note", arguments: ["path": path, "content": "Wrong", "expected_revision": original.revision])))
            XCTAssertFalse(try JSONDecoder().decode(ToolReply.self, from: Data(reply.utf8)).success)
            let actual = try await vault.read(path)
            XCTAssertEqual(actual.text, "Newer edit")
        }
        do {
            _ = try await dispatch.execute(.init(function: .init(name: "delete_everything", arguments: [:])))
            XCTFail("Unknown tool must fail")
        } catch { XCTAssertTrue(error is LocalAgentError) }
        tools.cancel()
        do {
            _ = try await dispatch.execute(.init(function: .init(name: "write_note", arguments: ["path": "New.md", "content": "Wrong"])))
            XCTFail("Cancelled lease must fail")
        } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("New.md").path))
    }

    @MainActor
    func testLocalChatPresentation() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let session = Harnesser.ChatSession()
        let provider = session.provider
        session.selectProvider(.local)
        defer { window.isHidden = true; previous?.makeKeyAndVisible(); session.selectProvider(provider) }
        for size in [DynamicTypeSize.large, .accessibility3] {
            let host = UIHostingController(rootView: ChatView(session: session).environment(\.dynamicTypeSize, size))
            window.rootViewController = host; window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(300))
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Qwen-local-\(size)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor
    func testRussianAndEnglishLocalModelEditsOnPhone() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_LOCAL"] == "1" else { throw XCTSkip("Enable HARNESSER_LIVE_LOCAL=1 for the real iPhone model") }
        let session = Harnesser.ChatSession.shared
        for _ in 0..<100 where session.loading { try await Task.sleep(for: .milliseconds(100)) }
        let workspace = Workspace(root: try Workspace.applicationRoot())
        let previous = try await workspace.selection()
        let provider = session.provider, conversation = session.selected, draft = session.draft
        let attachment = session.attached
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Harnesser-Qwen-" + UUID().uuidString)
        let vault = VaultStore(root: root, identity: "fixture", name: "Qwen proof", history: root.appendingPathComponent(".history"))
        let ru = "# Поездка\nКупить билеты в Прагу.\nКод: " + UUID().uuidString + "\n"
        let en = "# Garden\nWater the flowers.\nToken: " + UUID().uuidString + "\n"
        _ = try await vault.write(path: "Поездка.md", text: ru, expectedRevision: nil)
        _ = try await vault.write(path: "Garden.md", text: en, expectedRevision: nil)
        await session.connect(root)
        session.selectProvider(.local)
        let cases = [
            ("Поездка.md", ru, "ПРОВЕРЕНО_ЛОКАЛЬНО", "Найди заметку о поездке, прочитай её и добавь в конце новую строку ПРОВЕРЕНО_ЛОКАЛЬНО. Весь исходный текст сохрани без изменений. Ответь по-русски."),
            ("Garden.md", en, "VERIFIED_LOCALLY", "Find the Garden note, read it, and append a new line VERIFIED_LOCALLY. Preserve all existing text exactly. Reply in English.")
        ]
        for (path, source, marker, prompt) in cases {
            session.newConversation(); session.draft = prompt; session.send()
            session.selectProvider(.codex)
            XCTAssertEqual(session.provider, .local, "Provider cannot change during generation")
            for tick in 0..<1800 where session.running {
                if tick % 30 == 0 { print("LOCAL_AGENT_PROGRESS: \(session.status)") }
                try await Task.sleep(for: .seconds(1))
            }
            if session.running {
                session.stop()
                for _ in 0..<60 where session.running { try await Task.sleep(for: .seconds(1)) }
            }
            XCTAssertFalse(session.running)
            XCTAssertNil(session.error, session.error ?? "")
            let completed = Set(session.activities.filter { $0.state == .succeeded }.map(\.name))
            XCTAssertTrue(completed.isSuperset(of: ["list_notes", "read_note", "write_note"]), "Tools: \(completed)")
            let actual = try await vault.read(path)
            XCTAssertTrue(actual.text.hasPrefix(source), actual.text)
            XCTAssertTrue(actual.text.contains(marker), actual.text)
            XCTAssertTrue(session.changes.contains { $0.path == path && $0.committedAt != nil })
            XCTAssertEqual(session.current?.messages.last?.provider, .local)
            print("LOCAL_AGENT_RESPONSE \(path): \(session.current?.messages.last?.text ?? "none")")
            if session.error != nil { break }
        }
        print("LOCAL_AGENT_PROOF: \(root.path)")
        if let previous {
            var stale = false
            let url = try URL(resolvingBookmarkData: previous.bookmark, options: .withoutUI, bookmarkDataIsStale: &stale)
            await session.connect(url)
        } else { await session.connect(nil) }
        session.selectProvider(provider); session.selected = conversation; session.draft = draft; session.attached = attachment
    }
}
