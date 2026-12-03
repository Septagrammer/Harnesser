import Foundation

struct ModelCatalogEntry: Identifiable, Sendable {
    let manifest: LocalModelManifest
    let description: String
    var id: String { manifest.revision }
    var name: String { manifest.repository.split(separator: "/").last.map(String.init) ?? manifest.repository }
    var size: String { ByteCountFormatter.string(fromByteCount: Int64(manifest.files.reduce(0) { $0 + $1.size }), countStyle: .decimal) }
    var source: URL { URL(string: "https://huggingface.co/\(manifest.repository)/tree/\(manifest.revision)")! }
}

enum ModelInstallation: String, Sendable {
    case missing = "Not downloaded"
    case partial = "Incomplete download"
    case unverified = "Needs verification"
    case installed = "Downloaded"
}
struct ModelLibraryItem: Identifiable, Sendable {
    let entry: ModelCatalogEntry
    let installation: ModelInstallation
    let selected: Bool
    var id: String { entry.id }
}
enum ModelLibraryScope {
    case downloaded, available
    func includes(_ installation: ModelInstallation) -> Bool {
        switch self {
        case .downloaded: installation == .installed
        case .available: installation != .installed
        }
    }
}

struct ModelLibrarySnapshot: Sendable {
    let items: [ModelLibraryItem]
    let busy: Bool
}

extension LocalModelManifest {
    func validate() throws {
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        func validHex(_ text: String, count: Int) -> Bool {
            text.count == count && text.unicodeScalars.allSatisfy { hex.contains($0) }
        }
        let repoParts = repository.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard repoParts.count == 2, repoParts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy { allowed.contains($0) } }),
              validHex(revision, count: 40), !files.isEmpty, files.count <= 100,
              Set(files.map(\.name)).count == files.count,
              files.allSatisfy({ !$0.name.isEmpty && !$0.name.hasPrefix(".") && !$0.name.contains("/") && !$0.name.contains("\\") && $0.size > 0 && $0.size < 20_000_000_000 && validHex($0.sha256, count: 64) }) else {
            throw LocalAgentError(message: "Invalid model download configuration.")
        }
    }
}


struct ModelDownloadProgress: Sendable {
    enum Phase: Sendable { case downloading, verifying }
    let completed: Int64
    let total: Int64
    let bytesPerSecond: Double?
    let phase: Phase
    let timestamp: TimeInterval
    var fraction: Double { total > 0 ? min(1, max(0, Double(completed) / Double(total))) : 0 }
}

// Delegate callbacks are throttled before touching UI state. Speed counts only
// network bytes in the current file, never files retained from a previous attempt.
struct ModelDownloadMeter {
    let base: Int64
    let fileSize: Int64
    let total: Int64
    private var lastBytes: Int64 = 0
    private var lastTime: TimeInterval
    init(base: Int64, fileSize: Int64, total: Int64, time: TimeInterval) {
        self.base = base; self.fileSize = fileSize; self.total = total; lastTime = time
    }
    mutating func sample(bytes: Int64, time: TimeInterval) -> ModelDownloadProgress? {
        guard time > lastTime, time - lastTime >= 0.25 else { return nil }
        let count = min(fileSize, max(0, bytes))
        let rate = Double(max(0, count - lastBytes)) / (time - lastTime)
        lastBytes = count; lastTime = time
        return ModelDownloadProgress(completed: min(total, base + count), total: total,
            bytesPerSecond: rate, phase: .downloading, timestamp: time)
    }
}

final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var meter: ModelDownloadMeter
    private let report: @Sendable (ModelDownloadProgress) -> Void
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var task: URLSessionDownloadTask?
    private var result: Result<(URL, URLResponse), Error>?
    private var cancelled = false
    init(base: Int64, fileSize: Int64, total: Int64, report: @escaping @Sendable (ModelDownloadProgress) -> Void) {
        meter = ModelDownloadMeter(base: base, fileSize: fileSize, total: total, time: ProcessInfo.processInfo.systemUptime)
        self.report = report
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        let value = meter.sample(bytes: totalBytesWritten, time: ProcessInfo.processInfo.systemUptime)
        lock.unlock()
        if let value { report(value) }
    }
    func download(from url: URL, configuration: URLSessionConfiguration) async throws -> (URL, URLResponse) {
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock(); continuation.resume(throwing: CancellationError()); return
                }
                self.continuation = continuation
                let task = session.downloadTask(with: url)
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }
    private func cancel() {
        lock.lock(); cancelled = true; let task = task; lock.unlock()
        task?.cancel()
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // URLSession deletes its temporary file when this callback returns.
        let saved: Result<(URL, URLResponse), Error> = Result {
            guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("harnesser-download-" + UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: target)
            return (target, response)
        }
        lock.lock(); result = saved; lock.unlock()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil; self.task = nil
        let saved = result
        let failure: Error? = cancelled ? CancellationError() : error
        lock.unlock()
        if let failure {
            if case .success(let value) = saved { try? FileManager.default.removeItem(at: value.0) }
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume(with: saved ?? .failure(URLError(.badServerResponse)))
        }
    }
}
