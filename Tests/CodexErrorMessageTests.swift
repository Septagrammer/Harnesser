import XCTest
@testable import Harnesser

final class CodexErrorMessageTests: XCTestCase {
    func testNestedProviderAndProtocolErrorsRetainActionableMessage() throws {
        for message in ["The 'gpt-5.5' model is not supported when using Codex with a ChatGPT account.", "Your usage limit has been reached."] {
            let detail = String(decoding: try JSONSerialization.data(withJSONObject: ["detail": message]), as: UTF8.self)
            let outer = String(decoding: try JSONSerialization.data(withJSONObject: ["message": detail, "codexErrorInfo": "other"]), as: UTF8.self)
            XCTAssertEqual(CodexErrorMessage.display(outer), message)
        }
        XCTAssertEqual(CodexErrorMessage.display("Network disconnected"), "Network disconnected")
        XCTAssertEqual(CodexErrorMessage.display("{broken"), "{broken")
        XCTAssertEqual(CodexErrorMessage.display("{\"code\":123}"), "{\"code\":123}")
    }
}
