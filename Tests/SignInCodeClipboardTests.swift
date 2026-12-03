import XCTest
import UIKit
@testable import Harnesser

final class SignInCodeClipboardTests: XCTestCase {
    @MainActor
    func testCopiesCurrentCodeExactlyAndReplacesPreviousCode() {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        for code in ["ABCD-1234", "WXYZ-9876"] {
            SignInCodeClipboard.copy(code, to: pasteboard)
            XCTAssertEqual(pasteboard.string, code)
            XCTAssertEqual(pasteboard.numberOfItems, 1)
        }
    }
}
