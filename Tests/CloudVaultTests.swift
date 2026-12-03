import XCTest
@testable import Harnesser

final class CloudVaultTests: XCTestCase {
    // Explicit read-only diagnostic against the user's selected device vault.
    // No note bytes are read, and no file version is resolved or removed.
    func testSelectedDeviceVaultConflictMetadata() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_DIAGNOSE_CLOUD"] == "1" else {
            throw XCTSkip("Opt in to inspect the selected device vault's metadata")
        }
        let root = try Workspace.applicationRoot()
        let workspace = Workspace(root: root)
        let savedSelection = try await workspace.selection()
        let selection = try XCTUnwrap(savedSelection)
        var stale = false
        let url = try URL(resolvingBookmarkData: selection.bookmark, options: .withoutUI, bookmarkDataIsStale: &stale)
        XCTAssertFalse(stale)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let vault = VaultStore(root: url, identity: selection.id, name: selection.name,
                              history: root.appendingPathComponent("History"), external: true, cloudIdentity: selection.cloudIdentity)
        let index = try await vault.index()
        let state = try await vault.syncState(index: index)
        var findings: [[String: Any]] = []
        var errors: [[String: String]] = []
        for item in index.items where item.kind != .folder {
            var file = url.appendingPathComponent(item.path)
            file.removeAllCachedResourceValues()
            do {
                let values = try file.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey, .isUbiquitousItemKey])
                let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: file)
                if values.ubiquitousItemHasUnresolvedConflicts == true || versions?.isEmpty == false {
                    findings.append(["path": item.path, "cloud": values.isUbiquitousItem == true,
                                     "conflictFlag": values.ubiquitousItemHasUnresolvedConflicts == true,
                                     "unresolvedVersions": versions?.count ?? 0,
                                     "versionDates": (versions ?? []).map { $0.modificationDate?.description ?? "unknown" }])
                }
            } catch { errors.append(["path": item.path, "error": error.localizedDescription]) }
        }
        let report: [String: Any] = ["vault": selection.name, "state": state.label,
            "files": index.items.filter { $0.kind != .folder }.count, "findings": findings, "errors": errors]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: root.appendingPathComponent("cloud-diagnostic.json"), options: .atomic)
        print("CLOUD_DIAGNOSTIC: " + String(decoding: data, as: UTF8.self))
        XCTAssertTrue(errors.isEmpty, "Some metadata could not be checked")
    }

    func testCloudReadSafetyRejectsStaleAndUncertainEditBases() {
        for status in [URLUbiquitousItemDownloadingStatus.downloaded, .notDownloaded] {
            XCTAssertEqual(CloudReadSafety.evaluate(cloud: true, status: status, conflictFlag: false, hasVersions: false), .download)
        }
        XCTAssertEqual(CloudReadSafety.evaluate(cloud: true, status: nil, conflictFlag: false, hasVersions: false), .unavailable)
        XCTAssertEqual(CloudReadSafety.evaluate(cloud: true, status: .current, conflictFlag: false, hasVersions: false), .ready)
        XCTAssertEqual(CloudReadSafety.evaluate(cloud: false, status: nil, conflictFlag: false, hasVersions: false), .ready)
    }

    func testEitherConflictSignalBlocksEvenWhenOtherSignalIsAbsent() {
        for signals in [(true, false), (false, true), (true, true)] {
            for status: URLUbiquitousItemDownloadingStatus in [.current, .downloaded, .notDownloaded] {
                XCTAssertEqual(CloudReadSafety.evaluate(cloud: true, status: status,
                    conflictFlag: signals.0, hasVersions: signals.1), .conflict)
            }
        }
    }

    func testSyncStatusNeverInventsCompletion() {
        XCTAssertEqual(VaultSyncState.aggregate(isCloud: false, external: false, files: []), .local)
        XCTAssertEqual(VaultSyncState.aggregate(isCloud: false, external: true, files: []), .providerManaged)
        XCTAssertEqual(VaultSyncState.aggregate(isCloud: true, external: true, files: []), .ready)
        XCTAssertEqual(VaultSyncState.aggregate(isCloud: true, external: true, files: [.init(cloud: true)]), .checking)
        let current = CloudFileState(cloud: true, uploaded: true, downloaded: true)
        XCTAssertEqual(VaultSyncState.aggregate(isCloud: false, external: true, files: [current]), .current)
        for (file, expected) in [(CloudFileState(cloud: true, pending: true), VaultSyncState.pending),
                                 (.init(cloud: true, transferring: true), .transferring),
                                 (.init(cloud: true, failed: true), .failed),
                                 (.init(cloud: true, conflict: true), .conflict)] {
            XCTAssertEqual(VaultSyncState.aggregate(isCloud: true, external: true, files: [current, file]), expected)
        }
    }

    func testCopyVerifyRetryAndConflictKeepSource() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("Local"), cloud = base.appendingPathComponent("Cloud")
        try FileManager.default.createDirectory(at: source.appendingPathComponent("Folder/Empty"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        let bytes = Data("# Original\nРусский текст".utf8)
        try bytes.write(to: source.appendingPathComponent("Folder/Note.md"))
        let store = CloudVaultStorage()
        try await store.copyLocal(source: source, destination: cloud)
        let alternateSource = URL(fileURLWithPath: source.path + "/../Local", isDirectory: true)
        try await store.copyLocal(source: alternateSource, destination: cloud)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloud.appendingPathComponent("Local").path))
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("Folder/Note.md")), bytes)
        XCTAssertEqual(try Data(contentsOf: cloud.appendingPathComponent("Folder/Note.md")), bytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloud.appendingPathComponent("Folder/Empty").path))
        try Data("Remote version".utf8).write(to: cloud.appendingPathComponent("Folder/Note.md"))
        do { try await store.copyLocal(source: source, destination: cloud); XCTFail("Conflict overwritten") }
        catch CloudVaultError.copyConflict { }
        XCTAssertEqual(try String(contentsOf: cloud.appendingPathComponent("Folder/Note.md"), encoding: .utf8), "Remote version")
        XCTAssertEqual(try Data(contentsOf: source.appendingPathComponent("Folder/Note.md")), bytes)
    }

    @MainActor
    func testLocalCreationNoticePersistsWithoutRecreatingOrMigratingNotes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ChatSession(storageRoot: root)
        await session.load()
        XCTAssertEqual(session.vaultID, "local")
        XCTAssertEqual(session.syncState, .local)
        XCTAssertEqual(session.setupNotice?.acknowledged, false)
        let result = await session.persistNote(nil, text: "User note", newPath: "Keep.md")
        XCTAssertNotNil(result)
        await session.acknowledgeSetup()
        let restarted = ChatSession(storageRoot: root)
        await restarted.load()
        XCTAssertEqual(restarted.setupNotice?.acknowledged, true)
        XCTAssertEqual(restarted.notes.map(\.path), ["Keep.md"])
    }

    func testLegacySelectionStillDecodes() throws {
        let selection = try JSONDecoder().decode(VaultSelection.self, from: Data(#"{"id":"old","name":"Obsidian","bookmark":""}"#.utf8))
        XCTAssertNil(selection.cloudIdentity)
    }
}
