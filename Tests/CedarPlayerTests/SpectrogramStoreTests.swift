import XCTest
@testable import CedarPlayer

final class SpectrogramStoreTests: XCTestCase {
    func testAppendsColumnsAndKeepsCadence() {
        let store = SpectrogramStore()
        for _ in 0..<600 {
            store.append(Array(repeating: 0.5, count: SpectrumAnalyzer.bandCount))
        }
        XCTAssertEqual(store.count, 512)
    }

    func testClearRemovesHistory() {
        let store = SpectrogramStore()
        store.append(Array(repeating: 0.1, count: SpectrumAnalyzer.bandCount))
        store.clear()
        XCTAssertEqual(store.count, 0)
    }
}