import XCTest
import SwiftUI
@testable import Harnesser

final class DictationTests: XCTestCase {
    func testQuietSpeechAdmissionRejectsSilenceAndInvalidSamples() {
        for amplitude: Float in [0.001, -0.002, 0.004] {
            XCTAssertTrue(DictationAudio.accepts(Array(repeating: amplitude, count: 16_000)))
        }
        for amplitude: Float in [0, 0.0001, .nan, .infinity] {
            XCTAssertFalse(DictationAudio.accepts(Array(repeating: amplitude, count: 16_000)))
        }
        var corrupted = Array(repeating: Float(0.002), count: 16_000)
        corrupted[100] = .nan
        XCTAssertFalse(DictationAudio.accepts(corrupted))
        XCTAssertFalse(DictationAudio.accepts([0.1]))
    }

    func testQuietNormalizationPreservesShapeAndLeavesSilenceAlone() {
        let quiet = Array(repeating: Float(-0.002), count: 16_000)
        let normalized = DictationAudio.normalized(quiet)
        XCTAssertEqual(normalized.count, quiet.count)
        XCTAssertEqual(normalized[0], -0.1, accuracy: 0.00001)
        let ordinary = Array(repeating: Float(0.2), count: 16_000)
        XCTAssertEqual(DictationAudio.normalized(ordinary), ordinary)
        let silence = Array(repeating: Float(0.0001), count: 16_000)
        XCTAssertEqual(DictationAudio.normalized(silence), silence)
    }

    func testLiveDenseAndQuietSpeech() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_DICTATION"] == "1" else {
            throw XCTSkip("Requires installed speech model on device")
        }
        let engine = DictationEngine.shared
        try await engine.warmUp()
        for (name, checkpoints) in [
            ("dense-dictation", ["железнодорожную станцию", "третьего предложения", "фиолетовый маяк"]),
            ("quiet-dictation", ["swift", "github", "заметк"])
        ] {
            let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "wav"))
            let start = Date()
            let text = try await engine.transcribe(file)
            print("DICTATION_ADAPTATION \(name) seconds=\(Date().timeIntervalSince(start)) text=\(text)")
            for checkpoint in checkpoints { XCTAssertTrue(text.lowercased().contains(checkpoint), text) }
        }
        let silence = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "silent-dictation", withExtension: "wav"))
        do { _ = try await engine.transcribe(silence); XCTFail("Silence must not become text") }
        catch { XCTAssertTrue(error is DictationFailure) }
    }

    @MainActor
    func testDownloadRowLayout() throws {
        for preparing in [false, true] {
            let view = Form {
                DictationDownloadView(progress: DictationDownloadProgress(fraction: 0.47, bytesPerSecond: 3_400_000, preparing: preparing)) {}
            }
            let host = UIHostingController(rootView: view)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 220)
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = preparing ? "Preparing model" : "Download progress and speed"
            attachment.lifetime = .keepAlways
            add(attachment)
            let path = FileManager.default.temporaryDirectory.appendingPathComponent(preparing ? "dictation-preparing.png" : "dictation-download.png")
            try image.pngData()!.write(to: path)
            print("DOWNLOAD_LAYOUT=\(path.path)")
            window.isHidden = true
        }
    }

    func testDownloadUsesNetworkThroughputNotFileCounts() {
        let source = Progress(totalUnitCount: 10)
        source.completedUnitCount = 4
        source.setUserInfoObject(2_000_000.0, forKey: .throughputKey)
        let progress = DictationDownloadProgress(source)
        XCTAssertEqual(progress.fraction, 0.4)
        XCTAssertEqual(progress.bytesPerSecond, 2_000_000)
        XCTAssertTrue(progress.speedLabel.hasSuffix("/s"))
        XCTAssertNil(DictationDownloadProgress(fraction: 1, bytesPerSecond: 2_000_000, preparing: true).bytesPerSecond)
    }

    func testDownloadRejectsInvalidProgressAndSpeed() {
        XCTAssertEqual(DictationDownloadProgress(fraction: .nan).fraction, 0)
        XCTAssertEqual(DictationDownloadProgress(fraction: 2).fraction, 1)
        for speed in [-1.0, .infinity, .nan] {
            XCTAssertNil(DictationDownloadProgress(bytesPerSecond: speed).bytesPerSecond)
        }
        XCTAssertEqual(DictationDownloadProgress().speedLabel, "Connecting…")
    }

    func testLiveMixedLanguageTranscription() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_DICTATION"] == "1" else {
            throw XCTSkip("Requires explicit speech-model download and real inference")
        }
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "mixed-dictation", withExtension: "wav"))
        let engine = DictationEngine.shared
        if !(await engine.installed()) { try await engine.prepare { _ in } }
        let preparation = Date()
        try await engine.warmUp()
        print("DICTATION_PREPARATION seconds=\(Date().timeIntervalSince(preparation))")
        let started = Date()
        let text = try await engine.transcribe(file)
        print("DICTATION_PROOF seconds=\(Date().timeIntervalSince(started)) text=\(text)")
        let lower = text.lowercased()
        XCTAssertTrue(lower.contains("swift"), text)
        XCTAssertTrue(lower.contains("github"), text)
        XCTAssertTrue(lower.contains("проверь"), text)
        XCTAssertTrue(lower.contains("заметк"), text)
        let longFile = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "long-dictation", withExtension: "wav"))
        let longStarted = Date()
        let longText = try await engine.transcribe(longFile)
        print("DICTATION_LONG_PROOF seconds=\(Date().timeIntervalSince(longStarted)) text=\(longText)")
        XCTAssertTrue(longText.lowercased().contains("swift"), longText)
        XCTAssertTrue(longText.lowercased().contains("pull"), longText)
        XCTAssertTrue(longText.lowercased().contains("github"), longText)
        XCTAssertTrue(longText.lowercased().contains("проверь"), longText)
        XCTAssertTrue(longText.lowercased().contains("резервн"), longText)
        XCTAssertTrue(longText.lowercased().contains("вечер"), longText)
        XCTAssertTrue(longText.lowercased().contains("список задач"), longText)
        XCTAssertTrue(longText.lowercased().contains("не меняй исходные файлы"), longText)
        XCTAssertTrue(longText.lowercased().contains("описанием проекта"), longText)
    }

    func testDestinationDoesNotInsertIntoDifferentChatVaultOrEditedDraft() {
        let chat = UUID()
        let target = DictationDestination(conversation: chat, vault: "one", draft: "Existing")
        XCTAssertTrue(target.accepts(conversation: chat, vault: "one", draft: "Existing"))
        XCTAssertFalse(target.accepts(conversation: UUID(), vault: "one", draft: "Existing"))
        XCTAssertFalse(target.accepts(conversation: chat, vault: "two", draft: "Existing"))
        XCTAssertFalse(target.accepts(conversation: chat, vault: "one", draft: "Edited"))
        XCTAssertFalse(target.accepts(conversation: nil, vault: "one", draft: "Existing"))
    }
    func testMixedTextInsertionDoesNotTranslateOrReplaceDraft() {
        let text = "Открой pull request в GitHub и обнови README."
        XCTAssertEqual(DictationDestination.inserting(text, into: ""), text)
        XCTAssertEqual(DictationDestination.inserting(text, into: "Keep this"), "Keep this\n" + text)
        XCTAssertEqual(DictationDestination.inserting(text, into: "Keep this\n"), "Keep this\n" + text)
    }
    func testRecoveryIsDurableBeforeAudioRemoval() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try DictationFiles(root: root)
        try Data("recording".utf8).write(to: files.audio)
        XCTAssertThrowsError(try files.finishInsertion())
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.audio.path))
        try files.save("Проверь Swift code")
        try files.finishInsertion()
        XCTAssertEqual(try String(contentsOf: files.recovery, encoding: .utf8), "Проверь Swift code")
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.audio.path))
    }
    @MainActor
    func testRecoveredTranscriptNeedsExplicitInsertionAndPreservesDraft() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try DictationFiles(root: root).save("Русский and English")
        let controller = DictationController(root: root, engine: FailingSpeech())
        let session = Harnesser.ChatSession()
        session.draft = "Existing draft"
        controller.insert(into: session, automatic: true)
        XCTAssertEqual(session.draft, "Existing draft")
        XCTAssertEqual(controller.phase, .result)
        controller.insert(into: session, automatic: false)
        XCTAssertEqual(session.draft, "Existing draft\nРусский and English")
        XCTAssertEqual(controller.phase, .idle)
    }
    @MainActor
    func testCancellationDrainsRecognitionBeforeDiscard() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try DictationFiles(root: root)
        try Data("audio".utf8).write(to: files.audio)
        let controller = DictationController(root: root, engine: SlowSpeech())
        controller.recognize()
        controller.cancel()
        controller.discard()
        XCTAssertEqual(controller.phase, .cancelling)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.audio.path))
        for _ in 0..<100 where controller.active { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.phase, .failed)
        XCTAssertTrue(controller.text.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.audio.path))
    }

    @MainActor
    func testFailedRecognitionKeepsAudioForRetry() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try DictationFiles(root: root)
        try Data("audio".utf8).write(to: files.audio)
        let controller = DictationController(root: root, engine: FailingSpeech())
        controller.recognize()
        for _ in 0..<100 where controller.active { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(controller.phase, .failed)
        XCTAssertNotNil(controller.error)
        XCTAssertEqual(try Data(contentsOf: files.audio), Data("audio".utf8))
    }
}
private actor FailingSpeech: DictationBackend {
    func installed() -> Bool { true }
    func prepare(progress: @escaping @Sendable (DictationDownloadProgress) -> Void) async throws {}
    func transcribe(_ audio: URL) async throws -> String { throw DictationFailure("Test failure") }
}

private actor SlowSpeech: DictationBackend {
    func installed() -> Bool { true }
    func prepare(progress: @escaping @Sendable (DictationDownloadProgress) -> Void) async throws {}
    func transcribe(_ audio: URL) async throws -> String {
        // Simulate a native decoder that returns despite Task cancellation.
        try? await Task.sleep(for: .milliseconds(100))
        return "Must not be inserted"
    }
}
