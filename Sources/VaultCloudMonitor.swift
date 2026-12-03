import Foundation

/// Watches only the connected folder. File bytes stay behind VaultStore coordination.
@MainActor
final class VaultCloudMonitor: NSObject {
    private let root: URL
    private let query = NSMetadataQuery()
    private let changed: @MainActor () async -> Void
    private var scoped = false
    private var active = false
    private var pending: Task<Void, Never>?
    init(root: URL, changed: @escaping @MainActor () async -> Void) {
        self.root = root; self.changed = changed
    }
    func start() {
        active = true
        scoped = root.startAccessingSecurityScopedResource()
        query.searchScopes = [NSMetadataQueryUbiquitousDocumentsScope]
        query.predicate = NSPredicate(format: "%K BEGINSWITH %@", NSMetadataItemPathKey, root.path + "/")
        query.notificationBatchingInterval = 1
        query.operationQueue = .main
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(updated), name: .NSMetadataQueryDidFinishGathering, object: query)
        center.addObserver(self, selector: #selector(updated), name: .NSMetadataQueryDidUpdate, object: query)
        center.addObserver(self, selector: #selector(updated), name: .NSUbiquityIdentityDidChange, object: nil)
        query.start()
    }
    @objc nonisolated private func updated(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.active else { return }
            self.pending?.cancel()
            self.pending = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                guard let self, self.active, !Task.isCancelled else { return }
                await self.changed()
            }
        }
    }
    func stop() {
        active = false
        pending?.cancel(); pending = nil
        query.stop()
        NotificationCenter.default.removeObserver(self)
        if scoped { root.stopAccessingSecurityScopedResource(); scoped = false }
    }
}
