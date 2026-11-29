import XCTest
@testable import CedarPlayer

final class DSPStateTests: XCTestCase {
    func testSanitizedClampsEveryRange() {
        var state = DSPState()
        state.stereoWidth = 3.5
        state.lowPassFrequency = 0
        state.lowPassQ = 0
        state.highPassFrequency = 30_000
        state.highPassQ = 50
        state.notchFrequency = -10
        state.notchQ = 0
        state.reverbRoom = -0.5
        state.reverbWet = 1.5

        let clean = state.sanitized()

        XCTAssertEqual(clean.stereoWidth, 2)
        XCTAssertEqual(clean.lowPassFrequency, 20)
        XCTAssertEqual(clean.lowPassQ, 0.1)
        XCTAssertEqual(clean.highPassFrequency, 20_000)
        XCTAssertEqual(clean.highPassQ, 10)
        XCTAssertEqual(clean.notchFrequency, 20)
        XCTAssertEqual(clean.notchQ, 0.1)
        XCTAssertEqual(clean.reverbRoom, 0)
        XCTAssertEqual(clean.reverbWet, 1)
    }

    func testSanitizedKeepsValidValues() {
        var state = DSPState()
        state.stereoWidth = 1.25
        state.lowPassFrequency = 12_000
        state.lowPassQ = 0.8
        state.highPassFrequency = 80
        state.highPassQ = 1.4
        state.notchFrequency = 1_500
        state.notchQ = 2.5
        state.reverbRoom = 0.6
        state.reverbWet = 0.35

        XCTAssertEqual(state.sanitized(), state)
    }
}
