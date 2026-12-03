import XCTest
@testable import Harnesser

#if DEBUG && HARNESSER_NATIVE
final class CodeModeTests: XCTestCase {
    private func check(_ scenario: UInt32) async throws {
        let response = await Task.detached {
            guard let raw = harnesser_code_mode_probe(scenario) else { return "missing result" }
            defer { harnesser_native_free(raw) }
            return String(cString: raw)
        }.value
        let result = try JSONDecoder().decode(ToolReply.self, from: Data(response.utf8))
        XCTAssertTrue(result.success, result.text)
    }
    func testRealJavaScriptAwaitAndToolComposition() async throws { try await check(0) }
    func testStoreIsolationAndUnavailableCapabilities() async throws { try await check(1) }
    func testInfiniteLoopCancellationAndRecovery() async throws { try await check(2) }
    func testMemoryOutputAndJavaScriptFailures() async throws { try await check(3) }
    func testYieldWaitOutputIsDeliveredOnce() async throws { try await check(4) }
    func testCancelledToolCannotStartNextMutation() async throws { try await check(5) }
}

#endif
