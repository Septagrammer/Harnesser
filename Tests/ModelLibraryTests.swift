import XCTest
import CryptoKit
@testable import Harnesser

final class ModelLibraryTests: XCTestCase {
    @MainActor
    func testFailedLocalSelectionKeepsProviderAndDraft() async {
        let session = Harnesser.ChatSession()
        let previous = session.provider
        defer { session.selectProvider(previous) }
        for provider: AgentProvider in [.codex, .apple] {
            session.selectProvider(provider)
            session.draft = "Keep this draft"
            await session.selectLocalModel("nonexistent-model-for-selection-test")
            XCTAssertEqual(session.provider, provider)
            XCTAssertEqual(session.draft, "Keep this draft")
            XCTAssertFalse(session.selectingModel)
            XCTAssertNotNil(session.error)
        }
    }

    func testLibraryPagesPartitionEveryInstallationState() {
        for state: ModelInstallation in [.missing, .partial, .unverified, .installed] {
            XCTAssertEqual(ModelLibraryScope.downloaded.includes(state), state == .installed)
            XCTAssertEqual(ModelLibraryScope.available.includes(state), state != .installed)
            XCTAssertNotEqual(ModelLibraryScope.downloaded.includes(state), ModelLibraryScope.available.includes(state))
        }
    }

    func testDownloadMeterCountsNetworkBytesAndThrottlesUpdates() throws {
        var meter = ModelDownloadMeter(base: 800, fileSize: 200, total: 1000, time: 10)
        XCTAssertNil(meter.sample(bytes: 20, time: 10.1))
        let first = try XCTUnwrap(meter.sample(bytes: 50, time: 10.5))
        XCTAssertEqual(first.completed, 850)
        XCTAssertEqual(first.fraction, 0.85, accuracy: 0.001)
        XCTAssertEqual(first.bytesPerSecond, 100)
        let second = try XCTUnwrap(meter.sample(bytes: 150, time: 11))
        XCTAssertEqual(second.bytesPerSecond, 200)
        XCTAssertEqual(second.completed, 950)
        let stopped = try XCTUnwrap(meter.sample(bytes: 150, time: 12))
        XCTAssertEqual(stopped.bytesPerSecond, 0)
        let clamped = try XCTUnwrap(meter.sample(bytes: 9999, time: 13))
        XCTAssertEqual(clamped.completed, 1000)
        XCTAssertEqual(clamped.fraction, 1)
        XCTAssertNil(meter.sample(bytes: 200, time: 12))
    }

    // Controlled local HTTP fixture: two 3 MB chunked transfers, each > 1 second.
    // This catches URLSession async convenience APIs that suppress delegate progress.
    func testRealDownloadCallbacksAndCancellation() async throws {
        guard let address = ProcessInfo.processInfo.environment["HARNESSER_TRANSFER_TEST_URL"],
              let url = URL(string: address), url.host == "127.0.0.1" else {
            throw XCTSkip("Requires the controlled localhost transfer fixture")
        }
        let samples = DownloadSamples()
        let observer = ModelDownloadDelegate(base: 0, fileSize: 3_145_728, total: 3_145_728) { samples.append($0) }
        let (file, _) = try await observer.download(from: url, configuration: .ephemeral)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(try Data(contentsOf: file).count, 3_145_728)
        let values = samples.values
        XCTAssertGreaterThan(values.count, 1)
        XCTAssertTrue(values.contains { ($0.bytesPerSecond ?? 0) > 0 })
        XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { $0.completed <= $1.completed })

        let started = expectation(description: "received first progress")
        started.assertForOverFulfill = false
        let cancellable = ModelDownloadDelegate(base: 0, fileSize: 3_145_728, total: 3_145_728) { _ in started.fulfill() }
        let transfer = Task { try await cancellable.download(from: url, configuration: .ephemeral) }
        await fulfillment(of: [started], timeout: 10)
        transfer.cancel()
        do {
            let value = try await transfer.value
            try? FileManager.default.removeItem(at: value.0)
            XCTFail("Cancelled transfer completed")
        } catch is CancellationError {}
    }

    private let revision = String(repeating: "a", count: 40)
    private func fixture() throws -> (URL, URL, URL) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("LocalModels/" + revision)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = Data("model fixture".utf8)
        try bytes.write(to: root.appendingPathComponent("config.json"))
        let manifest = base.appendingPathComponent("manifest.json")
        let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try JSONSerialization.data(withJSONObject: ["repository": "fixtures/model", "revision": revision,
            "files": [["name": "config.json", "size": bytes.count, "sha256": sha]]]).write(to: manifest)
        return (base, root, manifest)
    }

    func testVerifySelectPersistDeletePreservesNotesAndSelection() async throws {
        let (base, root, manifest) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let note = base.appendingPathComponent("personal-note.md")
        try Data("keep me".utf8).write(to: note)
        let store = LocalModelStore(storageDirectory: base, manifestURL: manifest)
        let initial = try await store.librarySnapshot()
        XCTAssertEqual(initial.items.first?.installation, .unverified)
        do { try await store.selectModel(revision); XCTFail("Unverified model selected") } catch {}
        try await store.downloadModel(revision) { _ in }
        try await store.selectModel(revision)
        let restarted = LocalModelStore(storageDirectory: base, manifestURL: manifest)
        let saved = try await restarted.librarySnapshot()
        XCTAssertEqual(saved.items.first?.installation, .installed)
        XCTAssertEqual(saved.items.first?.selected, true)
        do { try await store.deleteModel("../personal-note.md"); XCTFail("Accepted arbitrary path") } catch {}
        try await store.deleteModel(revision)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "keep me")
        let deleted = try await store.librarySnapshot()
        XCTAssertEqual(deleted.items.first?.installation, .missing)
        XCTAssertEqual(deleted.items.first?.selected, true)
    }

    func testFailedReplacementKeepsExistingFileAndDoesNotInstall() async throws {
        let (base, root, manifest) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        let target = root.appendingPathComponent("config.json")
        try Data("old bytes".utf8).write(to: target)
        let store = LocalModelStore(storageDirectory: base, manifestURL: manifest, download: { _ in
            throw URLError(.notConnectedToInternet)
        })
        do { try await store.downloadModel(revision) { _ in }; XCTFail("Expected failure") } catch {}
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "old bytes")
        let snapshot = try await store.librarySnapshot()
        XCTAssertFalse(snapshot.busy)
        XCTAssertEqual(snapshot.items.first?.installation, .partial)
    }

    func testCancellationAndBusyGuard() async throws {
        let (base, root, manifest) = try fixture()
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.removeItem(at: root.appendingPathComponent("config.json"))
        let started = expectation(description: "download started")
        let store = LocalModelStore(storageDirectory: base, manifestURL: manifest, download: { _ in
            started.fulfill()
            try await Task.sleep(for: .seconds(30))
            throw URLError(.timedOut)
        })
        let task = Task { try await store.downloadModel(revision) { _ in } }
        await fulfillment(of: [started], timeout: 3)
        do { try await store.deleteModel(revision); XCTFail("Deleted during download") } catch {}
        do { try await store.selectModel(revision); XCTFail("Selected during download") } catch {}
        task.cancel()
        do { try await task.value; XCTFail("Cancellation ignored") } catch {}
        let snapshot = try await store.librarySnapshot()
        XCTAssertFalse(snapshot.busy)
        XCTAssertNotEqual(snapshot.items.first?.installation, .installed)
    }

    func testDownloadedBytesAndHTTPStatusMustBothVerify() async throws {
        for scenario in 0..<3 {
            let (base, root, manifest) = try fixture()
            defer { try? FileManager.default.removeItem(at: base) }
            try FileManager.default.removeItem(at: root.appendingPathComponent("config.json"))
            let id = revision
            let store = LocalModelStore(storageDirectory: base, manifestURL: manifest, download: { url in
                XCTAssertTrue(url.path.contains("/resolve/" + id + "/"))
                let downloaded = base.appendingPathComponent("temporary-download")
                try Data((scenario == 1 ? "corrupt bytes" : "model fixture").utf8).write(to: downloaded)
                return (downloaded, HTTPURLResponse(url: url, statusCode: scenario == 2 ? 503 : 200, httpVersion: nil, headerFields: nil)!)
            })
            do {
                try await store.downloadModel(revision) { _ in }
                XCTAssertEqual(scenario, 0)
            } catch { XCTAssertNotEqual(scenario, 0) }
            let snapshot = try await store.librarySnapshot()
            XCTAssertEqual(snapshot.items.first?.installation, scenario == 0 ? .installed : .partial)
            XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent("temporary-download").path))
        }
    }

    func testCatalogPinsValidRevisionsAndChecksums() async throws {
        let snapshot = try await LocalModelStore.shared.librarySnapshot()
        XCTAssertEqual(snapshot.items.count, 4)
        for item in snapshot.items { XCTAssertNoThrow(try item.entry.manifest.validate()) }
        let bad = LocalModelManifest(repository: "bad/../repo", revision: revision, files: [])
        XCTAssertThrowsError(try bad.validate())
    }
}


private final class DownloadSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [ModelDownloadProgress] = []
    func append(_ value: ModelDownloadProgress) { lock.lock(); storage.append(value); lock.unlock() }
    var values: [ModelDownloadProgress] { lock.lock(); defer { lock.unlock() }; return storage }
}
