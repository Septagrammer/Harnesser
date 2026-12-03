import XCTest
import SwiftUI
import WebKit
@testable import Harnesser

@MainActor
final class AgentAdapterTests: XCTestCase {
    private final class FixtureAdapter: AgentAdapter {
        let provider: AgentProvider
        let operation: @MainActor (any AgentToolExecuting) async throws -> String
        init(_ provider: AgentProvider, operation: @escaping @MainActor (any AgentToolExecuting) async throws -> String) {
            self.provider = provider; self.operation = operation
        }
        func respond(to request: AgentRequest, tools: any AgentToolExecuting, emit: @escaping @MainActor @Sendable (AgentEvent) async -> Void) async throws -> String { try await operation(tools) }
    }
    func testEveryAdapterUsesSameWriteAndCompletionBoundary() async throws {
        for provider in AgentProvider.allCases {
            for path in ["English.md", "Русский.md"] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: root) }
                let vault = VaultStore(root: root, identity: "test", name: "Test", history: root.appendingPathComponent(".history"))
                let original = try await vault.write(path: path, text: "Original", expectedRevision: nil)
                for valid in [false, true] {
                    let tools = AgentToolSession(backend: VaultTools(vault: vault))
                    let adapter = FixtureAdapter(provider) { tools in
                        let args = try JSONSerialization.data(withJSONObject: ["path": path, "content": "Updated", "expected_revision": valid ? original.revision : "stale"])
                        _ = await tools.execute(id: UUID().uuidString, name: "write_note", arguments: args)
                        return "Saved"
                    }
                    let run = AgentRun(request: .init(id: UUID().uuidString, prompt: "Edit"), adapter: adapter, tools: tools)
                    do { _ = try await run.respond { _ in }; XCTAssertTrue(valid) }
                    catch { XCTAssertFalse(valid); XCTAssertTrue(error.localizedDescription.contains("Could not save")) }
                    let actual = try await vault.read(path)
                    XCTAssertEqual(actual.text, valid ? "Updated" : "Original")
                }
            }
        }
    }
    func testCancelledRunNeverStartsAdapterOrWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = VaultStore(root: root, identity: "test", name: "Test", history: root.appendingPathComponent(".history"))
        let tools = AgentToolSession(backend: VaultTools(vault: vault))
        let run = AgentRun(request: .init(id: UUID().uuidString, prompt: "Edit"), adapter: FixtureAdapter(.local) { _ in XCTFail("Cancelled run started"); return "Done" }, tools: tools)
        run.cancel()
        do { _ = try await run.respond { _ in }; XCTFail() } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testFactoryReturnsRequestedProviderWithoutFallback() {
        for provider in AgentProvider.allCases { XCTAssertEqual(AgentAdapters.make(provider).provider, provider) }
    }
}

@MainActor
final class BrowserToolsTests: XCTestCase {
    private final class FixtureBrowser: WebReading {
        var visited: [URL] = []
        func read(_ url: URL, search: Bool) async throws -> WebDocument {
            visited.append(url)
            return WebDocument(url: url.absoluteString, title: "Fixture", text: "Visible data", links: [], truncated: false, fetchedAt: Date())
        }
    }
    func testManualResearchPagePreventsAgentNavigation() async throws {
        let browser = BrowserReader()
        XCTAssertTrue(browser.presentToUser())
        XCTAssertFalse(browser.presentToUser())
        do {
            _ = try await browser.read(WebAddress.validate("https://example.com"), search: false)
            XCTFail("Research navigated a page under user control")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Close the research page")) }
        XCTAssertNil(browser.view.url)
        browser.endPresentation()
        XCTAssertFalse(browser.presentedToUser)
        XCTAssertTrue(browser.presentToUser())
        browser.endPresentation()
    }
    func testAddressValidationAndSearchEncoding() throws {
        for raw in ["http://example.com", "https://127.0.0.1", "https://[::1]", "https://user:password@example.com", "file:///etc/passwd", "https://printer.local", "https://example.com:8080"] { XCTAssertThrowsError(try WebAddress.validate(raw)) }
        for query in ["кабель & зарядка", "charger site:alza.cz"] {
            let url = try WebAddress.search(query)
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value, query)
        }
        XCTAssertThrowsError(try WebAddress.search(""))
    }
    func testWebRoutingCancellationAndNoNoteMutation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let vault = VaultStore(root: root, identity: "test", name: "Test", history: root.appendingPathComponent(".history"))
        let browser = FixtureBrowser()
        let tools = ResearchTools(notes: VaultTools(vault: vault), browser: browser)
        let reply = await tools.execute(id: "one", name: "web_search", arguments: Data("{\"query\":\"USB-C cable\"}".utf8))
        XCTAssertTrue(reply.success)
        XCTAssertEqual(browser.visited.count, 1)
        tools.cancel()
        let cancelled = await tools.execute(id: "two", name: "web_open", arguments: Data("{\"url\":\"https://example.com\"}".utf8))
        XCTAssertFalse(cancelled.success)
        XCTAssertEqual(browser.visited.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
    func testSearchExtractionSupportsBothHeadingLinkLayouts() async throws {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 700), configuration: config)
        view.loadHTMLString("<html><body><a href='https://shop.example/mobile'><h2>Mobile product</h2></a><h2><a href='https://shop.example/desktop'>Desktop product</a></h2></body></html>", baseURL: URL(string: "https://search.example"))
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(20))
            let count = try? await view.evaluateJavaScript("document.querySelectorAll('h2').length") as? Int
            if count == 2 { break }
        }
        let value = try await view.evaluateJavaScript(BrowserReader.searchScript)
        let raw = try XCTUnwrap(value as? String)
        let document = try JSONDecoder().decode(WebDocument.self, from: Data(raw.utf8))
        XCTAssertEqual(document.links.map(\.url), ["https://shop.example/mobile", "https://shop.example/desktop"])
        XCTAssertEqual(document.links.map(\.title), ["Mobile product", "Desktop product"])
    }
    func testLivePageRead() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_WEB"] == "1" else { throw XCTSkip("Set HARNESSER_LIVE_WEB=1") }
        let page = try await BrowserReader.shared.read(WebAddress.validate("https://example.org"), search: false)
        XCTAssertEqual(page.title, "Example Domain")
        XCTAssertTrue(page.text.contains("documentation examples"))
        XCTAssertTrue(["example.org", "www.example.org"].contains(URL(string: page.url)?.host ?? ""))
        print("WEB_PAGE_PROOF: \(page.title), \(page.text.count) characters")
    }
    func testLiveBrowserSearchAndOpen() async throws {
        guard ProcessInfo.processInfo.environment["HARNESSER_LIVE_WEB"] == "1" else { throw XCTSkip("Set HARNESSER_LIVE_WEB=1 for live browser verification") }
        let browser = BrowserReader.shared
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = try XCTUnwrap(previous)
        browser.view.frame = window.bounds
        window.addSubview(browser.view)
        defer { browser.view.removeFromSuperview() }
        let query = try WebAddress.search("site:alza.cz USB-C kabel nabijecka")
        let search: WebDocument
        do { search = try await browser.read(query, search: true) }
        catch {
            guard ProcessInfo.processInfo.environment["HARNESSER_MANUAL_WEB"] == "1" else {
                let snapshot = try? await browser.view.evaluateJavaScript("JSON.stringify({text:document.body.innerText.slice(0,4000),headings:Array.from(document.querySelectorAll('h1,h2,h3')).map(h=>h.outerHTML).slice(0,8)})")
                print("PUBLIC_SEARCH_DOM: \(snapshot ?? "none")")
                print("WEB_FAILURE: cancelled=\(Task.isCancelled), error=\(String(reflecting: error)), url=\(browser.view.url?.absoluteString ?? "none")")
                throw error
            }
            print("WEB_MANUAL_CHECK: \(browser.view.url?.absoluteString ?? "unknown")")
            try await Task.sleep(for: .seconds(180))
            search = try await browser.read(query, search: true)
        }
        XCTAssertFalse(search.links.isEmpty)
        let link = try XCTUnwrap(search.links.first { URL(string: $0.url)?.host?.hasSuffix("alza.cz") == true })
        print("WEB_SEARCH_PROOF: \(search.links.map(\.url))")
        let page = try await browser.read(WebAddress.validate(link.url), search: false)
        XCTAssertFalse(page.text.isEmpty)
        XCTAssertTrue(page.url.contains("alza.cz"))
        print("WEB_OPEN_PROOF: \(page.url) \(page.title) text=\(page.text.count) truncated=\(page.truncated)")
    }
}
