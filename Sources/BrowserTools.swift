import Foundation
import WebKit
import SwiftUI
import Observation
import SafariServices

struct WebDocument: Codable, Sendable {
    struct Link: Codable, Sendable { let title: String; let url: String }
    let url: String
    let title: String
    let text: String
    let links: [Link]
    let truncated: Bool
    let fetchedAt: Date
}

@MainActor
protocol WebReading: Sendable {
    func read(_ url: URL, search: Bool) async throws -> WebDocument
}

enum WebAddress {
    static func validate(_ raw: String) throws -> URL {
        guard raw.utf8.count <= 4096, let url = URL(string: raw), url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              !host.hasSuffix(".internal"), !host.hasSuffix(".lan"),
              host.range(of: "^[0-9.]+$", options: .regularExpression) == nil,
              !host.contains(":"), !host.contains("[") else {
            throw AgentRunError(message: "Use a public HTTPS website without credentials or a custom port.")
        }
        return url
    }
    static func search(_ query: String) throws -> URL {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, query.utf8.count <= 600 else {
            throw AgentRunError(message: "Search needs a query of 1–600 bytes.")
        }
        var url = URLComponents(string: "https://www.bing.com/search")!
        url.queryItems = [.init(name: "q", value: query)]
        return url.url!
    }
}

/// A real WebKit browser with a separate, ephemeral cookie store. Only navigation
/// and fixed, read-only DOM extraction are exposed to agents, never arbitrary JS.
@MainActor @Observable
final class BrowserReader: NSObject, WebReading, WKNavigationDelegate {
    static let shared = BrowserReader()
    let view: WKWebView
    private var pending: CheckedContinuation<Void, Error>?
    private var busy = false
    private(set) var needsAttention = false
    private(set) var presentedToUser = false
    func presentToUser() -> Bool {
        guard !busy, !presentedToUser else { return false }
        presentedToUser = true
        return true
    }
    func endPresentation() { presentedToUser = false }
    func clearAttention() { needsAttention = false }
    private var requestID: UUID?
    private var navigation: WKNavigation?
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        super.init()
        view.navigationDelegate = self
    }
    func read(_ url: URL, search: Bool) async throws -> WebDocument {
        _ = try WebAddress.validate(url.absoluteString)
        guard !busy, !presentedToUser else { throw AgentRunError(message: "Close the research page before retrying web research.") }
        needsAttention = false
        busy = true
        let id = UUID(); requestID = id
        defer { busy = false; requestID = nil; navigation = nil; view.stopLoading() }
        do { return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(25))
                if !Task.isCancelled, self?.requestID == id { self?.finish(.failure(AgentRunError(message: "The website timed out. Open the research page in chat or try another source."))) }
            }
            defer { timeout.cancel() }
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                navigation = view.load(URLRequest(url: url, timeoutInterval: 25))
            }
            // Search sites can perform a client-side redirect after didFinish.
            // A cancelled JS evaluation is not user cancellation unless the task
            // is cancelled. Retry extraction only, never an action on the site.
            let script = search ? Self.searchScript : Self.pageScript
            var extracted: String?
            for _ in 0..<6 {
                try await Task.sleep(for: .milliseconds(800))
                try Task.checkCancellation()
                guard !view.isLoading else { continue }
                let address = view.url
                do {
                    if let value = try await view.evaluateJavaScript(script) as? String,
                       address == view.url, !view.isLoading {
                        extracted = value
                        if !search || (try? JSONDecoder().decode(WebDocument.self, from: Data(value.utf8)))?.links.isEmpty == false { break }
                    }
                } catch { try Task.checkCancellation() }
            }
            guard let raw = extracted else {
                throw AgentRunError(message: "This page kept changing or could not be read. Try another source.")
            }
            guard raw.utf8.count <= 32_000 else { throw AgentRunError(message: "The webpage result is too large. Try a more specific page.") }
            let document = try JSONDecoder().decode(WebDocument.self, from: Data(raw.utf8))
            _ = try WebAddress.validate(document.url)
            let text = document.text.lowercased()
            if document.url.contains("/sorry/") || document.url.contains("consent.google.") || text.contains("unusual traffic") || text.contains("verify you are human") || text.contains("before you continue to google") {
                throw AgentRunError(message: "The website requires consent or a human check. Open the research page in chat, complete it yourself, close the page, then retry. No results were verified.")
            }
            if search && document.links.isEmpty {
                throw AgentRunError(message: "No readable search results. Open the research page in chat to check for consent or CAPTCHA, or try another query.")
            }
            guard !document.text.isEmpty else { throw AgentRunError(message: "This page has no readable text.") }
            return document
        } onCancel: { Task { @MainActor [weak self] in guard self?.requestID == id else { return }; self?.view.stopLoading(); self?.finish(.failure(CancellationError())) } }
        } catch {
            if !Task.isCancelled, !(error is CancellationError) { needsAttention = true }
            throw error
        }
    }
    private func finish(_ result: Result<Void, Error>) {
        guard let continuation = pending else { return }
        pending = nil
        continuation.resume(with: result)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { if navigation === self.navigation { finish(.success(())) } }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { if navigation === self.navigation { finish(.failure(error)) } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if navigation === self.navigation { finish(.failure(error)) } }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(AgentRunError(message: "The research browser stopped. Try again."))) }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if busy, navigationAction.navigationType == .linkActivated || busy && navigationAction.navigationType == .formSubmitted {
            finish(.failure(AgentRunError(message: "Browser navigation interrupted research. Retry the request.")))
            decisionHandler(.cancel); return
        }
        guard let url = navigationAction.request.url, (try? WebAddress.validate(url.absoluteString)) != nil else {
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame != false { finish(.failure(AgentRunError(message: "This navigation is not a public HTTPS page."))) }
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame,
           (!(navigationResponse.response.mimeType?.contains("html") ?? false) || (navigationResponse.response as? HTTPURLResponse).map({ $0.statusCode >= 400 }) == true) {
            decisionHandler(.cancel)
            finish(.failure(AgentRunError(message: "The website returned an error or an unsupported document. Try another source.")))
        } else { decisionHandler(.allow) }
    }
    // Fixed scripts, independent of model output. Return only bounded visible text.
    static let pageScript = """
    (() => { const text = (document.querySelector('main, [role=main], article') || document.body)?.innerText || ''; return JSON.stringify({url:location.href,title:document.title,text:text.slice(0,4500),links:Array.from(document.querySelectorAll('a[href]')).filter(a=>a.innerText.trim() && a.href.startsWith('https://')).slice(0,12).map(a=>({title:a.innerText.trim().slice(0,120),url:a.href})),truncated:text.length>4500,fetchedAt:Date.now()/1000-978307200}); })()
    """
    static let searchScript = """
    (() => { const links = Array.from(document.querySelectorAll('h2')).map(h=>({h,a:h.closest('a') || h.querySelector('a')})).filter(x=>x.a && x.a.href.startsWith('https://')).slice(0,6).map(x=>({title:x.h.innerText.slice(0,160),url:(()=>{try {const u=new URL(x.a.href); const v=u.searchParams.get('u'); if(u.hostname.endsWith('.bing.com') && u.pathname==='/ck/a' && v?.startsWith('a1')) return atob(v.slice(2).replace(/-/g,'+').replace(/_/g,'/'));}catch{} return x.a.href;})()})); const text=document.body?.innerText || ''; return JSON.stringify({url:location.href,title:document.title,text:links.length ? links.map(l=>l.title+' '+l.url).join('\\n') : text.slice(0,3000),links,truncated:links.length>=6,fetchedAt:Date.now()/1000-978307200}); })()
    """
}

actor ResearchTools: AgentToolExecuting {
    nonisolated let lease: ToolLease
    private let notes: any AgentToolExecuting
    private let browser: any WebReading
    init(notes: any AgentToolExecuting, browser: any WebReading) { self.notes = notes; self.browser = browser; lease = notes.lease }
    nonisolated var toolNames: Set<String> { ["list_notes", "read_note", "write_note", "web_search", "web_open"] }
    nonisolated func cancel() { lease.cancel() }
    func execute(id: String, name: String, arguments: Data, deadline: Date) async -> ToolReply {
        guard name == "web_search" || name == "web_open" else { return await notes.execute(id: id, name: name, arguments: arguments, deadline: deadline) }
        do {
            try lease.check(); try Task.checkCancellation()
            guard deadline > Date(), arguments.count <= 5000 else { throw AgentRunError(message: "Web request expired or is too large.") }
            let args = try JSONDecoder().decode([String: String].self, from: arguments)
            let url: URL
            if name == "web_search" {
                guard Set(args.keys) == ["query"], let query = args["query"] else { throw AgentRunError(message: "web_search requires query.") }
                url = try WebAddress.search(query)
            } else {
                guard Set(args.keys) == ["url"], let raw = args["url"] else { throw AgentRunError(message: "web_open requires url.") }
                url = try WebAddress.validate(raw)
            }
            let document = try await browser.read(url, search: name == "web_search")
            try lease.check(); try Task.checkCancellation()
            guard deadline > Date() else { throw AgentRunError(message: "Web request expired. Retry the search.") }
            return ToolReply(success: true, text: String(decoding: try JSONEncoder().encode(document), as: UTF8.self))
        } catch { return ToolReply(success: false, text: error.localizedDescription) }
    }
}

struct ResearchBrowserView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView { BrowserReader.shared.view }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// Source viewing uses its own browser, so it cannot navigate the agent's WebKit page.
struct SourceBrowserView: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    func makeCoordinator() -> Coordinator { Coordinator(close: { dismiss() }) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let close: () -> Void
        init(close: @escaping () -> Void) { self.close = close }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { close() }
    }
}

enum ChatBrowserPage: Identifiable {
    case source(URL), research
    var id: String {
        switch self {
        case .source(let url): "source:" + url.absoluteString
        case .research: "research"
        }
    }
}
