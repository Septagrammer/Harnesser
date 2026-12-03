import XCTest
@testable import Harnesser

final class ProbeTests: XCTestCase {
    func testValidSimulatorHandshakeNeverEnablesDevice() {
        let report = ProbeReport(exitCode: 0, output: "{\"id\":1,\"result\":{\"userAgent\":\"codex\"}}", errors: "")
        XCTAssertTrue(report.protocolResponded)
        XCTAssertFalse(report.deviceReady)
    }
    func testErrorsAndOtherResponsesAreNotHandshake() {
        for output in ["", "not json", "{\"id\":1,\"error\":{}}", "{\"id\":2,\"result\":{\"userAgent\":\"codex\"}}"] {
            XCTAssertFalse(ProbeReport(exitCode: 0, output: output, errors: "").protocolResponded)
        }
    }
    func testBundledRuntimeThroughAppBoundary() async {
        let report = await RuntimeProbe.run()
        XCTAssertNotEqual(report.exitCode, -1, report.errors)
        XCTAssertFalse(report.deviceReady)
        if RuntimeProbe.isNative {
            XCTAssertTrue(report.protocolResponded, report.errors)
            XCTAssertTrue(report.accountReadSucceeded, report.output)
        }
        // Failure is a valid feasibility finding, not a successful Codex integration.
        print("PRODUCTION_PROBE: \(report.exitCode) \(report.output) \(report.errors)")
    }
}
