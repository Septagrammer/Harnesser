import XCTest
import UIKit
import SwiftUI
import ImageIO
@testable import Harnesser

@MainActor
final class ChatPhotoTests: XCTestCase {
    private func fixture(_ text: String = "PHOTO 729") -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 300))
        return renderer.jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 600, height: 300))
            (text as NSString).draw(at: CGPoint(x: 40, y: 100), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 70), .foregroundColor: UIColor.black])
        }
    }
    private func shapeFixture() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 400, height: 400)).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
            UIColor.red.setFill(); UIBezierPath(ovalIn: CGRect(x: 80, y: 80, width: 240, height: 240)).fill()
        }
    }
    func testComposerWithPhotoLayout() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ChatSession(storageRoot: root)
        await session.load()
        await session.importPhotos { [self.fixture()] }
        session.draft = "Read this photo and add the details to my notes."
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = UIHostingController(rootView: ChatView(session: session))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await Task.sleep(for: .milliseconds(500))
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("photo-composer.png")
        try image.pngData()!.write(to: path)
        print("PHOTO_LAYOUT=\(path.path)")
        let attachment = XCTAttachment(image: image); attachment.lifetime = .keepAlways; add(attachment)
    }

    func testPhotoImportPersistsPixelsAndRejectsInvalidInput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatPhotoStore(root: root)
        let photo = try await store.importImage(fixture())
        XCTAssertLessThanOrEqual(photo.width, 2048)
        let url = await store.url(for: photo)
        XCTAssertNotNil(UIImage(contentsOfFile: url.path))
        do { _ = try await store.importImage(Data("not an image".utf8)); XCTFail() } catch {}
        do { _ = try await store.importImage(Data(repeating: 0, count: 31 * 1024 * 1024)); XCTFail() } catch {}
    }
    func testPhotoDraftSurvivesRestartAndStaysWithItsChat() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ChatSession(storageRoot: root)
        await session.load()
        await session.importPhotos { [self.fixture()] }
        let original = session.photos
        XCTAssertEqual(original.count, 1)
        let restored = ChatSession(storageRoot: root)
        await restored.load()
        XCTAssertEqual(restored.photos, original)
        restored.choose(UUID())
        XCTAssertTrue(restored.photos.isEmpty)
        restored.newConversation()
        XCTAssertEqual(restored.photos, original)
        await restored.removePhoto(try XCTUnwrap(original.first))
        XCTAssertTrue(restored.photos.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(restored.photoURL(original[0])).path), "Removing a draft reference must not delete a photo used by history")
    }
    func testFailedImportPreservesExistingPhotoDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ChatSession(storageRoot: root)
        await session.load()
        await session.importPhotos { [self.fixture()] }
        let original = session.photos
        await session.importPhotos { [Data("invalid".utf8)] }
        XCTAssertEqual(session.photos, original)
        XCTAssertNotNil(session.error)
        let previousProvider = session.provider
        defer { session.selectProvider(previousProvider) }
        session.selectProvider(.apple)
        session.draft = "Read the photo"
        session.send()
        XCTAssertFalse(session.running)
        XCTAssertEqual(session.photos, original)
        XCTAssertTrue(session.error?.contains("does not support photos") == true)
    }
    func testCodexPayloadCarriesImagePathsSeparatelyFromPrompt() throws {
        let photo = URL(fileURLWithPath: "/tmp/photo.jpg")
        let json = try AgentRequest(id: "test", prompt: "Read it", photos: [photo]).codexPayload()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(object["text"] as? String, "Read it")
        XCTAssertEqual(object["images"] as? [String], [photo.path])
    }
    func testOldConversationDecodesWithoutPhotos() throws {
        let message = ChatMessage(role: "user", text: "Old conversation")
        let decoded = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(message))
        XCTAssertNil(decoded.photos)
    }
    func testPhotoOCRKeepsTextAssociatedWithItsImage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ChatPhotoStore(root: root)
        for text in ["PHOTO 729", "ЛИМОН 583"] {
            let photo = try await store.importImage(fixture(text))
            let url = await store.url(for: photo)
            let recognized = try LocalPhotoContext.text(in: url)
            XCTAssertTrue(recognized.uppercased().contains(text), recognized)
            let message = try LocalPhotoContext.supplement(.init(role: "user", text: "Read", photos: [url]))
            XCTAssertEqual(message.photos, [url], "OCR must retain real image input")
            XCTAssertTrue(message.text.contains(text))
        }
    }

    func testVisionAnswersNeverExecuteMalformedActions() {
        for text in ["Photo 729", "ЛИМОН 418"] { XCTAssertEqual(LocalModelStore.visionAnswer(text), text) }
        for text in ["", "{\"notes\":[]}", "{\"name\":\"write_note\"", "<tool_call>write_note", "```json\n{}\n```"] {
            XCTAssertNil(LocalModelStore.visionAnswer(text))
        }
    }

    func testVisionCatalogAndTextOnlyRejection() async throws {
        let store = LocalModelStore(storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let snapshot = try await store.librarySnapshot()
        XCTAssertEqual(snapshot.items.filter { $0.entry.manifest.supportsImages == true }.count, 1)
        for item in snapshot.items { try item.entry.manifest.validate() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = VaultStore(root: root, identity: "fixture", name: "Fixture", history: root.appendingPathComponent("History"))
        do {
            _ = try await store.respond(prompt: "Read", photos: [root.appendingPathComponent("photo.jpg")], tools: VaultTools(vault: vault), status: { _ in }, activity: { _ in })
            XCTFail("Text-only model must reject photos before loading")
        } catch { XCTAssertTrue(error.localizedDescription.contains("does not support photos"), error.localizedDescription) }
    }

    func testLiveLocalVisionThroughSession() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_LOCAL_PHOTO"] == "1" else { throw XCTSkip("Enable local vision on a physical iPhone") }
        let store = LocalModelStore.shared
        let snapshot = try await store.librarySnapshot()
        let entry = try XCTUnwrap(snapshot.items.first { $0.entry.manifest.supportsImages == true })
        let previous = snapshot.items.first { $0.selected && $0.installation == .installed }?.id
        try await store.downloadModel(entry.id, status: { print("VISION_SETUP: \($0)") })
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Local-photo-proof-" + UUID().uuidString)
        let session = ChatSession(storageRoot: root)
        await session.load()
        let provider = session.provider
        await session.selectLocalModel(entry.id)
        for (text, prompt, newChat) in [
            ("PHOTO 729", "Read the text printed in this image. Reply with just that text. Do not use tools.", true),
            ("LIME 418", "Read the text in the latest attached image. Reply with just that text. Do not use tools.", false),
            ("ЛИМОН 583", "Прочитай надпись на картинке. Ответь только этой надписью. Не используй инструменты.", true),
            ("", "Describe the shape and its color in English. Do not use tools.", true)
        ] {
            if newChat { session.newConversation() }
            await session.importPhotos { [text.isEmpty ? self.shapeFixture() : self.fixture(text)] }
            if text.isEmpty {
                let url = try XCTUnwrap(session.photos.first.flatMap { session.photoURL($0) })
                XCTAssertEqual(try LocalPhotoContext.text(in: url), "", "Shape recognition must use pixels, not OCR")
            }
            session.draft = prompt
            let start = Date()
            session.send()
            XCTAssertTrue(session.running, session.error ?? "Send did not start")
            for tick in 0..<360 where session.running {
                if tick % 20 == 0 { print("LOCAL_VISION_STATUS: \(session.status)") }
                try await Task.sleep(for: .seconds(1))
            }
            if session.running {
                session.stop()
                for _ in 0..<60 where session.running { try await Task.sleep(for: .seconds(1)) }
                XCTFail("Local photo timed out")
                break
            }
            XCTAssertNil(session.error, session.error ?? "")
            let answer = session.current?.messages.last
            XCTAssertEqual(answer?.role, "assistant")
            if text.isEmpty {
                XCTAssertTrue(answer?.text.lowercased().contains("red") == true, answer?.text ?? "No answer")
                XCTAssertTrue(answer?.text.lowercased().contains("circle") == true, answer?.text ?? "No answer")
            } else {
                XCTAssertTrue(answer?.text.uppercased().contains(text) == true, answer?.text ?? "No answer")
            }
            print("LOCAL_VISION_RESULT: \(text) -> \(answer?.text ?? "none"); \(Date().timeIntervalSince(start))s; error=\(session.error ?? "none")")
            if session.error != nil { break }
        }
        if let previous { await session.selectLocalModel(previous) }
        session.selectProvider(provider)
    }

    func testLiveCodexReadsPhotoThroughSession() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_PHOTO"] == "1" else { throw XCTSkip("Requires signed-in Codex on iPhone") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Photo-proof-" + UUID().uuidString)
        let session = ChatSession(storageRoot: root)
        await session.load()
        let previousProvider = session.provider
        defer { session.selectProvider(previousProvider) }
        session.selectProvider(.codex)
        await session.importPhotos { [self.fixture()] }
        session.draft = "Read the text printed in this image. Reply with just the text. Do not use tools."
        for _ in 0..<240 where AccountProbe.shared.running { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(AccountProbe.shared.running)
        session.send()
        XCTAssertTrue(session.running, "Send did not start: \(session.error ?? "no error")")
        for tick in 0..<240 where session.running {
            if tick % 20 == 0 { print("PHOTO_STATUS: \(session.status); loginRequired=\(session.loginCode != nil)") }
            if session.loginCode != nil { session.stop(); XCTFail("Codex sign-in required on iPhone"); return }
            try await Task.sleep(for: .milliseconds(500))
        }
        if session.running { session.stop(); XCTFail("Photo request timed out: \(session.status)"); return }
        XCTAssertNil(session.error, session.error ?? "")
        let answer = try XCTUnwrap(session.current?.messages.last)
        XCTAssertEqual(answer.role, "assistant")
        XCTAssertTrue(answer.text.contains("729"), answer.text)
        XCTAssertTrue(answer.text.uppercased().contains("PHOTO"), answer.text)
        print("PHOTO_PROOF: \(answer.text)")
        let saved = try await Workspace(root: root).conversations()
        XCTAssertEqual(saved.first?.messages.first?.photos?.count, 1)
    }
}
