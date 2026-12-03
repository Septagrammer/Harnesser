import Foundation

struct VaultSetupNotice: Codable, Sendable {
    let message: String
    var acknowledged: Bool
}

enum CloudAccount {
    static let container = "iCloud.com.septagrammer.harnesser"
    static func identity() throws -> Data {
        guard let token = FileManager.default.ubiquityIdentityToken else { throw CloudVaultError.unavailable }
        return try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
    }
    static func matches(_ data: Data) -> Bool {
        guard let current = FileManager.default.ubiquityIdentityToken as? NSObject,
              let saved = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: [NSObject.self], from: data) as? NSObject else { return false }
        return current.isEqual(saved)
    }
}
enum CloudVaultError: LocalizedError {
    case unavailable, accountChanged, copyConflict(String), tooLarge
    var errorDescription: String? {
        switch self {
        case .unavailable: "iCloud Drive is unavailable. Check your Apple Account, iCloud Drive settings and this app's iCloud entitlement. Your local notes are unchanged."
        case .accountChanged: "The iCloud account changed or is unavailable. Reconnect the intended vault before editing. Your notes have not been moved."
        case .copyConflict(let path): "iCloud already contains different contents at \(path). No existing file was overwritten. Resolve this conflict and retry."
        case .tooLarge: "This local vault is too large for automatic transfer (256 MB total, 16 MB per file). Connect its folder directly instead."
        }
    }
}

struct CloudVaultDestination: Sendable { let url: URL; let identity: Data }
actor CloudVaultStorage {
    static let shared = CloudVaultStorage()
    func prepare() throws -> CloudVaultDestination {
        let identity = try CloudAccount.identity()
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: CloudAccount.container), CloudAccount.matches(identity) else {
            throw CloudVaultError.unavailable
        }
        let vault = container.appendingPathComponent("Documents/Vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        return .init(url: vault, identity: identity)
    }

    // Copy-verify-switch. The caller switches selection only after this finishes.
    // Source files and conflicting destination files are never removed or overwritten.
    func copyLocal(source: URL, destination: URL, account: Data? = nil) throws {
        // Enumeration/copy below is synchronous and coordinated; no callbacks mutate source state.
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let destination = destination.standardizedFileURL
        guard (try? destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw VaultError.path }
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey], options: [.skipsHiddenFiles], errorHandler: { _, error in enumerationError = error; return false }) else { throw VaultError.unavailable }
        var count = 0, total = 0
        for case let item as URL in enumerator {
            try Task.checkCancellation()
            if let account, !CloudAccount.matches(account) { throw CloudVaultError.accountChanged }
            count += 1
            guard count <= 5000 else { throw VaultError.scanLimit }
            let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values.isSymbolicLink == true { enumerator.skipDescendants(); continue }
            guard item.standardizedFileURL.path.hasPrefix(source.path + "/") else { throw VaultError.path }
            // iOS may enumerate /private/var while the standardized root is /var.
            // Derive the suffix from the same normalized path used by the containment check.
            let relative = String(item.standardizedFileURL.path.dropFirst(source.path.count + 1))
            var target = destination
            for part in relative.split(separator: "/") {
                target.appendPathComponent(String(part))
                if (try? target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { throw VaultError.path }
            }
            if try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            guard values.isRegularFile == true else { continue }
            let size = values.fileSize ?? Int.max
            guard size <= 16 * 1024 * 1024, total <= 256 * 1024 * 1024 - size else { throw CloudVaultError.tooLarge }
            total += size
            var coordinationError: NSError?
            var outcome: Result<Void, Error>?
            NSFileCoordinator().coordinate(readingItemAt: item, options: [], writingItemAt: target, options: [], error: &coordinationError) { input, output in
                outcome = Result {
                    if let account, !CloudAccount.matches(account) { throw CloudVaultError.accountChanged }
                    let bytes = try Data(contentsOf: input)
                    guard bytes.count <= 16 * 1024 * 1024 else { throw CloudVaultError.tooLarge }
                    if FileManager.default.fileExists(atPath: output.path) {
                        guard try Data(contentsOf: output) == bytes else { throw CloudVaultError.copyConflict(relative) }
                    } else {
                        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                        let staging = output.deletingLastPathComponent().appendingPathComponent(".harnesser-copy-" + UUID().uuidString)
                        defer { try? FileManager.default.removeItem(at: staging) }
                        try bytes.write(to: staging, options: .withoutOverwriting)
                        guard try Data(contentsOf: staging) == bytes else { throw VaultError.unavailable }
                        // moveItem refuses an existing destination; staging is on the same volume.
                        try FileManager.default.moveItem(at: staging, to: output)
                    }
                    guard try Data(contentsOf: output) == bytes else { throw VaultError.unavailable }
                }
            }
            if let coordinationError { throw coordinationError }
            guard let outcome else { throw VaultError.unavailable }
            try outcome.get()
        }
        if let enumerationError { throw enumerationError }
    }
}

enum VaultSyncState: Equatable, Sendable {
    case local, providerManaged, checking, ready, pending, transferring, current, conflict, failed
    var label: String {
        switch self {
        case .local: "On this device · Not synced"
        case .providerManaged: "Folder connected · Provider manages sync"
        case .checking: "iCloud Drive · Status unavailable"
        case .ready: "iCloud Drive · Ready"
        case .pending: "iCloud Drive · Waiting to sync"
        case .transferring: "iCloud Drive · Syncing"
        case .current: "iCloud Drive · Files up to date"
        case .conflict: "iCloud Drive · Conflict needs attention"
        case .failed: "iCloud Drive · Sync error"
        }
    }
    static func aggregate(isCloud: Bool, external: Bool, files: [CloudFileState]) -> Self {
        guard isCloud || files.contains(where: \.cloud) else { return external ? .providerManaged : .local }
        if files.contains(where: \.conflict) { return .conflict }
        if files.contains(where: \.failed) { return .failed }
        if files.contains(where: \.transferring) { return .transferring }
        if files.contains(where: \.pending) { return .pending }
        if files.isEmpty { return .ready }
        return files.allSatisfy { $0.cloud && $0.uploaded == true && $0.downloaded == true } ? .current : .checking
    }
}
struct CloudFileState: Sendable {
    var cloud = false
    var uploaded: Bool?
    var downloaded: Bool?
    var transferring = false
    var pending = false
    var conflict = false
    var failed = false
}

// One policy for cloud reads and every coordinated editor/agent/undo mutation.
// A downloaded copy can be stale; only .current is safe to use as an edit base.
enum CloudReadSafety: Equatable {
    case ready, download, conflict, unavailable
    static func evaluate(cloud: Bool, status: URLUbiquitousItemDownloadingStatus?, conflictFlag: Bool, hasVersions: Bool) -> Self {
        if conflictFlag || hasVersions { return .conflict }
        if status == .notDownloaded || status == .downloaded { return .download }
        if cloud && status != .current { return .unavailable }
        return .ready
    }
}

struct VaultSyncReport: Sendable {
    let state: VaultSyncState
    let conflicts: [String]
}
