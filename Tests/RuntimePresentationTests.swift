import XCTest
import SwiftUI
@testable import Harnesser

final class RuntimePresentationTests: XCTestCase {
    private var response: String {
        """
        {"id":1,"result":{"userAgent":"codex"}}
        {"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}
        """
    }

    func testSuccessRequiresCompleteProbeAndSuccessfulExit() {
        for agent in ["codex", "harnesser_native_probe"] {
            let output = response.replacingOccurrences(of: "codex", with: agent)
            XCTAssertTrue(ProbeReport(exitCode: 0, output: output, errors: "").succeeded)
            XCTAssertFalse(ProbeReport(exitCode: 1, output: output, errors: "failed").succeeded)
            XCTAssertFalse(ProbeReport(exitCode: 0, output: output.components(separatedBy: "\n")[0], errors: "").succeeded)
        }
        XCTAssertFalse(ProbeReport(exitCode: 0, output: "not json", errors: "").succeeded)
    }

    @MainActor
    func testAccountStateComesFromRuntimeAndSurvivesErrors() throws {
        let account = AccountProbe()
        XCTAssertNil(account.signedIn)
        try account.applyAccountState(#"{"signedIn":true}"#, logout: false)
        XCTAssertEqual(account.signedIn, true)
        XCTAssertThrowsError(try account.applyAccountState("NATIVE_ERROR: offline", logout: true))
        XCTAssertEqual(account.signedIn, true)
        XCTAssertThrowsError(try account.applyAccountState("{}", logout: false))
        try account.applyAccountState(#"{"signedIn":false}"#, logout: true)
        XCTAssertEqual(account.signedIn, false)
        account.didAuthenticate()
        XCTAssertEqual(account.signedIn, true)
    }

    @MainActor
    func testRenderProductionScreenVariants() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        let cases: [(String, ColorScheme, DynamicTypeSize, Bool?, Bool)] = [
            ("signed-in", .dark, .large, true, false),
            ("signed-out", .light, .large, false, false),
            ("accessibility-sign-in", .dark, .accessibility3, false, true),
            ("unknown-account", .light, .large, nil, false),
            ("sign-in-code", .dark, .large, false, true)
        ]
        for (name, appearance, size, signedIn, login) in cases {
            let screen = TabView {
                RuntimeScreen(
                    accountStatus: login ? "Open the sign-in page and enter the code." : signedIn == true ? "Signed in to ChatGPT." : signedIn == false ? "Sign in with your ChatGPT subscription." : "Could not check account. Try again.",
                    code: login ? "ABCD-1234" : nil,
                    loginURL: login ? URL(string: "https://auth.openai.com/codex/device") : nil,
                    accountRunning: login, chatRunning: false, signedIn: signedIn, onSignIn: {}, onSignOut: {}, onRefresh: {})
                    .tabItem { Label("Settings", systemImage: "gearshape") }
            }.environment(\.colorScheme, appearance).environment(\.dynamicTypeSize, size)
            let host = UIHostingController(rootView: screen)
            host.overrideUserInterfaceStyle = appearance == .dark ? .dark : .light
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(300))
            host.view.layoutIfNeeded()
            let image = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            XCTAssertGreaterThan(image.size.width, 0)
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
