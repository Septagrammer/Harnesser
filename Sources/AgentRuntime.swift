import Foundation

enum AgentProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex, apple, local
    var id: String { rawValue }
    var title: String { switch self { case .codex: "Codex"; case .apple: "Apple Intelligence"; case .local: "Local model" } }
}

enum AgentEvent: Sendable {
    case status(String)
    case delta(String)
    case activity(ToolActivity)
    case signIn(code: String, url: URL)
    case authenticated
}
struct AgentRequest: Sendable {
    let id: String
    let prompt: String
    var photos: [URL] = []
    var conversation: [AgentMessage] = []
    func codexPayload() throws -> String {
        struct Payload: Encodable { let harnesserInput: Int; let text: String; let images: [String] }
        return String(decoding: try JSONEncoder().encode(Payload(harnesserInput: 1, text: prompt, images: photos.map(\.path))), as: UTF8.self)
    }
}

@MainActor
protocol AgentAdapter: AnyObject {
    var provider: AgentProvider { get }
    var unavailableReason: String? { get }
    func respond(to request: AgentRequest, tools: any AgentToolExecuting,
                 emit: @escaping @MainActor @Sendable (AgentEvent) async -> Void) async throws -> String
    func cancel(runID: String)
}
extension AgentAdapter {
    var unavailableReason: String? { nil }
    func cancel(runID: String) {}
}

@MainActor
enum AgentAdapters {
    static func make(_ provider: AgentProvider) -> any AgentAdapter {
        switch provider {
        case .codex: CodexAgentAdapter()
        case .local: LocalAgentAdapter()
        case .apple: AppleAgentAdapter()
        }
    }
}

/// The chat owns one run; every adapter crosses this same completion boundary.
@MainActor
final class AgentRun {
    let request: AgentRequest
    let adapter: any AgentAdapter
    let tools: AgentToolSession
    private(set) var cancelled = false
    private var finished = false
    init(request: AgentRequest, adapter: any AgentAdapter, tools: AgentToolSession) {
        self.request = request; self.adapter = adapter; self.tools = tools
    }
    func cancel() {
        cancelled = true
        tools.cancel()
        adapter.cancel(runID: request.id)
    }
    func respond(emit: @escaping @MainActor @Sendable (AgentEvent) async -> Void) async throws -> String {
        defer { finished = true; tools.cancel() }
        guard !cancelled, !finished else { throw CancellationError() }
        try Task.checkCancellation()
        guard request.photos.isEmpty || adapter.provider != .apple else { throw ChatPhotoError.unsupported }
        if let reason = adapter.unavailableReason { throw AgentRunError(message: reason) }
        let response = try await adapter.respond(to: request, tools: tools) { [weak self] event in
            guard let self, !self.cancelled, !self.finished else { return }
            await emit(event)
        }
        guard !cancelled else { throw CancellationError() }
        try await tools.checkCompletion()
        guard !response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentRunError(message: "The agent returned no answer. Check Changes before retrying.")
        }
        return response
    }
}

@MainActor
final class LocalAgentAdapter: AgentAdapter {
    let provider = AgentProvider.local
    private let model: LocalModelStore
    init(model: LocalModelStore = .shared) { self.model = model }
    func respond(to request: AgentRequest, tools: any AgentToolExecuting,
                 emit: @escaping @MainActor @Sendable (AgentEvent) async -> Void) async throws -> String {
        try await model.respond(prompt: request.prompt, photos: request.photos, conversation: request.conversation, tools: tools,
            status: { await emit(.status($0)) }, activity: { await emit(.activity($0)) })
    }
}

@MainActor
final class AppleAgentAdapter: AgentAdapter {
    let provider = AgentProvider.apple
    var unavailableReason: String? { AppleAgent.unavailableReason }
    func respond(to request: AgentRequest, tools: any AgentToolExecuting,
                 emit: @escaping @MainActor @Sendable (AgentEvent) async -> Void) async throws -> String {
        guard #available(iOS 26.0, *) else { throw AgentRunError(message: "Apple Intelligence requires iOS 26 or later.") }
        do { return try await AppleAgent.respond(prompt: request.prompt, tools: tools) { await emit(.activity($0)) } }
        catch { throw AgentRunError(message: AppleAgent.errorMessage(error)) }
    }
}

private func receiveCodexAgentEvent(_ raw: UnsafePointer<CChar>?, _ rawID: UnsafePointer<CChar>?) {
    guard let raw, let rawID else { return }
    let text = String(cString: raw), id = String(cString: rawID), receivedAt = Date()
    Task { @MainActor in await CodexAgentAdapter.receive(text, id: id, receivedAt: receivedAt) }
}

@MainActor
final class CodexAgentAdapter: AgentAdapter {
    let provider = AgentProvider.codex
    private struct Context {
        let tools: any AgentToolExecuting
        let emit: @MainActor @Sendable (AgentEvent) async -> Void
    }
    private static var contexts: [String: Context] = [:]
    func cancel(runID: String) {
        Self.contexts[runID]?.tools.cancel()
        #if HARNESSER_NATIVE
        harnesser_cancel(runID)
        #endif
    }
    func respond(to request: AgentRequest, tools: any AgentToolExecuting,
                 emit: @escaping @MainActor @Sendable (AgentEvent) async -> Void) async throws -> String {
        try tools.lease.check()
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let home = base.appendingPathComponent("CodexAccount", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var protected = home; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protected.setResourceValues(values)
        Self.contexts[request.id] = Context(tools: tools, emit: emit)
        defer { Self.contexts.removeValue(forKey: request.id) }
        // Retry cancellation across the FFI startup window: the Rust cancellation
        // token is registered after its worker starts, so one early signal can miss it.
        let cancellationMonitor = Task { @MainActor in
            while !Task.isCancelled {
                do { try tools.lease.check() }
                catch {
                    #if HARNESSER_NATIVE
                    harnesser_cancel(request.id)
                    #endif
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { cancellationMonitor.cancel() }
        let path = home.path
        let payload = try request.codexPayload()
        let rawResponse = await Task.detached(priority: .userInitiated) {
            do { try tools.lease.check() } catch { return ToolReply(success: false, text: error.localizedDescription).json }
            #if HARNESSER_NATIVE
            guard let raw = harnesser_chat(path, request.id, payload, receiveCodexAgentEvent) else {
                return ToolReply(success: false, text: "Native runtime returned no response").json
            }
            defer { harnesser_native_free(raw) }
            return String(cString: raw)
            #else
            return ToolReply(success: false, text: "Build the native runtime first").json
            #endif
        }.value
        let result = try JSONDecoder().decode(ToolReply.self, from: Data(rawResponse.utf8))
        guard result.success else { throw AgentRunError(message: CodexErrorMessage.display(result.text)) }
        return result.text
    }
    static func receive(_ text: String, id: String, receivedAt: Date) async {
        guard let context = contexts[id], text.utf8.count <= 1024 * 1024,
              let event = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return }
        switch event["phase"] as? String {
        case "login":
            guard let code = event["code"] as? String, code.count <= 64,
                  let raw = event["url"] as? String, let url = URL(string: raw), url.scheme == "https",
                  ["auth.openai.com", "chatgpt.com"].contains(url.host ?? "") else { return }
            await context.emit(.signIn(code: code, url: url))
        case "authenticated": await context.emit(.authenticated)
        case "delta":
            if let delta = event["text"] as? String { await context.emit(.delta(delta)) }
        case "tool":
            guard let call = event["callId"] as? String, call.count <= 256,
                  let name = event["tool"] as? String, let args = event["arguments"] as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: args) else { return }
            var activity = ToolActivity(id: call, name: name, path: args["path"] as? String, state: .running)
            await context.emit(.activity(activity))
            let result = await context.tools.execute(id: call, name: name, arguments: data, deadline: receivedAt.addingTimeInterval(110))
            activity.complete(result)
            await context.emit(.activity(activity))
            // Publish the completed activity before allowing the native model to
            // finish its turn, so persisted history cannot retain a running tool.
            #if HARNESSER_NATIVE
            harnesser_tool_reply(id, call, result.json)
            #endif
        default: break
        }
    }
}
