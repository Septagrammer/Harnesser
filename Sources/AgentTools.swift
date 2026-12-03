import Foundation

/// A run owns its tool executor and cancellation lease. Adapters never own files.
protocol AgentToolExecuting: Sendable {
    var lease: ToolLease { get }
    var toolNames: Set<String> { get }
    func cancel()
    func execute(id: String, name: String, arguments: Data, deadline: Date) async -> ToolReply
}
extension AgentToolExecuting {
    var toolNames: Set<String> { ["list_notes", "read_note", "write_note"] }
    func execute(id: String, name: String, arguments: Data) async -> ToolReply {
        await execute(id: id, name: name, arguments: arguments, deadline: Date().addingTimeInterval(110))
    }
}
extension VaultTools: AgentToolExecuting {}

/// Shared completion guard, independent of model or transport. A failed write
/// is resolved only by a successful write to the same path in the same run.
actor AgentToolSession: AgentToolExecuting {
    nonisolated let lease: ToolLease
    nonisolated let toolNames: Set<String>
    private let backend: any AgentToolExecuting
    private var failedWrites: [String: String] = [:]
    private var active = 0
    init(backend: any AgentToolExecuting) { self.backend = backend; lease = backend.lease; toolNames = backend.toolNames }
    nonisolated func cancel() { lease.cancel() }
    func execute(id: String, name: String, arguments: Data, deadline: Date) async -> ToolReply {
        do { try lease.check(); try Task.checkCancellation() }
        catch { return ToolReply(success: false, text: error.localizedDescription) }
        active += 1
        defer { active -= 1 }
        let reply = await backend.execute(id: id, name: name, arguments: arguments, deadline: deadline)
        if name == "write_note" {
            let args = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
            let path = args?["path"] as? String ?? "<invalid path>"
            if reply.success { failedWrites.removeValue(forKey: path) }
            else { failedWrites[path] = reply.text }
        }
        return reply
    }
    func checkCompletion() throws {
        try Task.checkCancellation()
        try lease.check()
        guard active == 0 else { throw AgentRunError(message: "Tools are still running. Check Changes before retrying.") }
        if let path = failedWrites.keys.sorted().first, let error = failedWrites[path] {
            throw AgentRunError(message: "Could not save \(path): \(error) Check Changes for completed edits.")
        }
    }
}
struct AgentRunError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
