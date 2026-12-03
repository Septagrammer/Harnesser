import Foundation
import CryptoKit

struct VaultSelection: Codable, Sendable {
    let id: String
    let name: String
    let bookmark: Data
    var cloudIdentity: Data? = nil
}
struct VaultChange: Codable, Identifiable, Sendable {
    let id: UUID
    let vaultID: String
    let path: String
    let before: String?
    let after: String?
    let date: Date
    var committedAt: Date?
}
struct NoteEntry: Codable, Identifiable, Sendable {
    var id: String { path }
    let path: String
    let title: String
    let excerpt: String
}
struct NotePage: Codable, Sendable {
    let notes: [NoteEntry]
    let nextOffset: Int?
}
enum VaultError: LocalizedError {
    case path, conflict, missing, tooLarge, unavailable, cloudConflict, downloading, scanLimit, wrongVault
    var errorDescription: String? {
        switch self {
        case .path: "Invalid path. Only Markdown files in the selected folder are supported. Hidden folders and symbolic links are not allowed."
        case .conflict: "The file has changed. Read the latest version and try again. The original text has not been overwritten."
        case .missing: "Note not found."
        case .tooLarge: "This note exceeds 256 KB or is not UTF-8 text."
        case .unavailable: "This folder is unavailable. Check iCloud and select the folder again."
        case .cloudConflict: "iCloud has conflicting versions of this file. Editing is paused to preserve both versions. Check the affected path in Settings → Notes & sync before resolving the conflict."
        case .downloading: "This note is downloading from iCloud. Try again when the download finishes."
        case .scanLimit: "This folder is too large to search. Select a smaller folder with up to 5,000 items."
        case .wrongVault: "This note belongs to another folder. Open it again in the correct vault."
        }
    }
}

final class ToolLease: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    func check() throws {
        lock.lock(); defer { lock.unlock() }
        if cancelled { throw CancellationError() }
    }
}
struct VaultPermit: Sendable {
    let lease: ToolLease
    let deadline: Date
    func check() throws {
        try lease.check()
        if Date() >= deadline { throw CancellationError() }
    }
}

// One mutation boundary for editor, agent and undo. No actor suspension occurs during a coordinated write.
actor VaultStore {
    nonisolated let identity: String
    nonisolated let name: String
    nonisolated let root: URL
    private let cloudIdentity: Data?
    private let history: URL
    private let external: Bool
    static let maxBytes = 256 * 1024

    init(root: URL, identity: String, name: String, history: URL, external: Bool = false, cloudIdentity: Data? = nil) {
        self.cloudIdentity = cloudIdentity
        self.root = root; self.identity = identity; self.name = name
        self.history = history.appendingPathComponent(identity, isDirectory: true); self.external = external
    }
    nonisolated static func revision(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func access<T>(_ operation: () throws -> T) throws -> T {
        if let cloudIdentity, !CloudAccount.matches(cloudIdentity) { throw CloudVaultError.accountChanged }
        let scoped = root.startAccessingSecurityScopedResource()
        defer { if scoped { root.stopAccessingSecurityScopedResource() } }
        if !external { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        guard (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw VaultError.unavailable }
        return try operation()
    }
    private func location(_ path: String) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 16, path.utf8.count <= 1024, path.lowercased().hasSuffix(".md"),
              parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\\") && !$0.contains(":") && !$0.contains("\0") }) else { throw VaultError.path }
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        var current = canonical
        for part in parts {
            current.appendPathComponent(String(part))
            if let attrs = try? FileManager.default.attributesOfItem(atPath: current.path), attrs[.type] as? FileAttributeType == .typeSymbolicLink { throw VaultError.path }
        }
        guard current.resolvingSymlinksInPath().path.hasPrefix(canonical.path + "/") else { throw VaultError.path }
        return current
    }
    private func coordinate<T>(_ url: URL, writing: Bool = false, _ operation: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        let coordinator = NSFileCoordinator()
        if writing {
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinated in result = Result { try operation(coordinated) } }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinated in result = Result { try operation(coordinated) } }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw VaultError.unavailable }
        return try result.get()
    }
    private func bytes(_ url: URL) throws -> String? {
        var url = url
        url.removeAllCachedResourceValues()
        let values: URLResourceValues
        do {
            values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey])
        } catch let error as NSError {
            // Unreadable/offline is not equivalent to missing: never overwrite it as a new file.
            if error.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(error.code) { return nil }
            throw error
        }
        switch CloudReadSafety.evaluate(cloud: values.isUbiquitousItem == true,
            status: values.ubiquitousItemDownloadingStatus,
            conflictFlag: values.ubiquitousItemHasUnresolvedConflicts == true,
            hasVersions: NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty == false) {
        case .ready: break
        case .download:
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw VaultError.downloading
        case .conflict: throw VaultError.cloudConflict
        case .unavailable: throw VaultError.unavailable
        }
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= Self.maxBytes else { throw VaultError.tooLarge }
        let data = try Data(contentsOf: url)
        guard data.count <= Self.maxBytes, let text = String(data: data, encoding: .utf8) else { throw VaultError.tooLarge }
        return text
    }
    func read(_ path: String) throws -> Note {
        try access {
            let url = try location(path)
            return try coordinate(url) { coordinated in
                _ = try location(path)
                guard let text = try bytes(coordinated) else { throw VaultError.missing }
                return Note(id: path, text: text, vaultID: identity)
            }
        }
    }
    // Metadata only: one unavailable/oversized cloud note must not hide the vault tree.
    func index() throws -> VaultIndex {
        try access {
            let base = root.resolvingSymlinksInPath().standardizedFileURL
            var failure: Error?
            let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            guard let enumerator = FileManager.default.enumerator(at: base, includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles], errorHandler: { _, error in failure = error; return false }) else { throw VaultError.unavailable }
            var items: [VaultItem] = []
            var count = 0
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                count += 1
                guard count <= 5000 else { throw VaultError.scanLimit }
                let values = try url.resourceValues(forKeys: Set(keys))
                if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                guard url.standardizedFileURL.path.hasPrefix(base.path + "/") else { throw VaultError.path }
                let path = String(url.standardizedFileURL.path.dropFirst(base.path.count + 1))
                let kind: VaultItem.Kind
                if values.isDirectory == true { kind = .folder }
                else if values.isRegularFile == true { kind = url.pathExtension.lowercased() == "md" ? .note : .attachment }
                else { continue }
                items.append(VaultItem(path: path, name: url.lastPathComponent, kind: kind))
            }
            if let failure { throw failure }
            return VaultIndex(items: items)
        }
    }

    func list(query: String = "", offset: Int = 0) throws -> NotePage {
        guard query.utf8.count <= 1024, offset >= 0, offset <= 5000 else { throw VaultError.path }
        return try access {
            var paths: [String] = []
            var enumerationError: Error?
            // Directory enumeration may resolve aliases such as /var -> /private/var.
            // Derive relative paths from the same canonical root that is enumerated.
            let enumerationRoot = root.resolvingSymlinksInPath().standardizedFileURL
            guard let enumerator = FileManager.default.enumerator(at: enumerationRoot, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles], errorHandler: { _, error in enumerationError = error; return false }) else { throw VaultError.unavailable }
            var count = 0
            for case let url as URL in enumerator {
                count += 1
                guard count <= 5000 else { throw VaultError.scanLimit }
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                if values.isRegularFile == true && url.pathExtension.lowercased() == "md" {
                    let normalizedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
                    guard normalizedPath.hasPrefix(enumerationRoot.path + "/") else { throw VaultError.path }
                    paths.append(String(normalizedPath.dropFirst(enumerationRoot.path.count + 1)))
                }
            }
            if let enumerationError { throw enumerationError }
            var matches: [NoteEntry] = []
            var totalBytes = 0
            for path in paths.sorted() {
                let note = try read(path)
                totalBytes += note.text.utf8.count
                guard totalBytes <= 16 * 1024 * 1024 else { throw VaultError.scanLimit }
                if query.isEmpty || path.localizedCaseInsensitiveContains(query) || note.text.localizedCaseInsensitiveContains(query) {
                    let excerpt: String
                    if let range = note.text.range(of: query, options: .caseInsensitive), !query.isEmpty {
                        excerpt = String(note.text[range.lowerBound...].prefix(180))
                    } else { excerpt = String(note.text.prefix(180)) }
                    matches.append(NoteEntry(path: path, title: note.title, excerpt: excerpt))
                }
            }
            let page = Array(matches.dropFirst(offset).prefix(100))
            return NotePage(notes: page, nextOffset: offset + page.count < matches.count ? offset + page.count : nil)
        }
    }
    func syncState(index: VaultIndex) throws -> VaultSyncState {
        try syncReport(index: index).state
    }
    func syncReport(index: VaultIndex) throws -> VaultSyncReport {
        try access {
            let isCloud = cloudIdentity != nil || FileManager.default.isUbiquitousItem(at: root)
            let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                .ubiquitousItemIsUploadingKey, .ubiquitousItemIsDownloadingKey,
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemUploadingErrorKey,
                .ubiquitousItemDownloadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey]
            var conflicts: [String] = []
            let files = index.items.filter { $0.kind != .folder }.map { item -> CloudFileState in
                var url = root.appendingPathComponent(item.path)
                url.removeAllCachedResourceValues()
                guard let value = try? url.resourceValues(forKeys: keys) else { return CloudFileState() }
                let conflict = value.ubiquitousItemHasUnresolvedConflicts == true
                    || NSFileVersion.unresolvedConflictVersionsOfItem(at: url)?.isEmpty == false
                if conflict { conflicts.append(item.path) }
                return CloudFileState(cloud: value.isUbiquitousItem == true,
                    uploaded: value.ubiquitousItemIsUploaded,
                    downloaded: value.ubiquitousItemDownloadingStatus.map { $0 == .current },
                    transferring: value.ubiquitousItemIsUploading == true || value.ubiquitousItemIsDownloading == true,
                    pending: value.ubiquitousItemIsUploaded == false || value.ubiquitousItemDownloadingStatus == .notDownloaded || value.ubiquitousItemDownloadingStatus == .downloaded,
                    conflict: conflict,
                    failed: value.ubiquitousItemUploadingError != nil || value.ubiquitousItemDownloadingError != nil)
            }
            return VaultSyncReport(state: VaultSyncState.aggregate(isCloud: isCloud, external: external, files: files), conflicts: conflicts.sorted())
        }
    }

    private func record(_ change: VaultChange) throws {
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        let url = history.appendingPathComponent(change.id.uuidString + ".json")
        let data = try JSONEncoder().encode(change)
        try data.write(to: url, options: .atomic)
        guard try Data(contentsOf: url) == data else { throw VaultError.unavailable }
    }
    func write(path: String, text: String, expectedRevision: String?, permit: VaultPermit? = nil) throws -> Note {
        try replace(path: path, text: text, expectedRevision: expectedRevision, permit: permit)
        return Note(id: path, text: text, vaultID: identity)
    }
    private func replace(path: String, text: String?, expectedRevision: String?, permit: VaultPermit? = nil) throws {
        try permit?.check()
        if let text, text.utf8.count > Self.maxBytes { throw VaultError.tooLarge }
        try access {
            let url = try location(path)
            // Empty directories may remain if a later file operation fails. No existing file is removed.
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try coordinate(url, writing: true) { coordinated in
                try permit?.check()
                _ = try location(path)
                let old = try bytes(coordinated)
                guard old.map(Self.revision) == expectedRevision else { throw VaultError.conflict }
                if old == text { return }
                // Durable before-image and intended after-image make interrupted writes recoverable.
                var change = VaultChange(id: UUID(), vaultID: identity, path: path, before: old, after: text, date: Date())
                try record(change)
                try permit?.check()
                if let text { try Data(text.utf8).write(to: coordinated, options: .atomic) }
                else if old != nil { try FileManager.default.removeItem(at: coordinated) }
                guard try bytes(coordinated) == text else { throw VaultError.unavailable }
                change.committedAt = Date()
                try record(change)
            }
        }
    }
    func changes() throws -> [VaultChange] {
        guard FileManager.default.fileExists(atPath: history.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: history, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.map { try JSONDecoder().decode(VaultChange.self, from: Data(contentsOf: $0)) }
            .sorted { $0.date > $1.date }
    }
    func undo(_ id: UUID) throws {
        guard let change = try changes().first(where: { $0.id == id }), change.vaultID == identity else { throw VaultError.wrongVault }
        try replace(path: change.path, text: change.before, expectedRevision: change.after.map(Self.revision))
    }
}
