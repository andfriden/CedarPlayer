import XCTest
import AVFoundation
@testable import CedarPlayer

final class SpectrumAnalyzerTests: XCTestCase {
    private let sampleRate = 48_000.0

    private func makeBuffer(frequency: Double,
                            amplitude: Float = 0.5,
                            frames: Int) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let data = try XCTUnwrap(buffer.floatChannelData)
        let omega = 2 * Double.pi * frequency / sampleRate
        for frame in 0..<frames {
            let value = Float(sin(omega * Double(frame))) * amplitude
            data[0][frame] = value
            data[1][frame] = value
        }
        return buffer
    }

    func testAccumulatesAcrossSmallTapBuffers() async throws {
        let analyzer = SpectrumAnalyzer(fftSize: 1024)
        let counter = Counter()
        let expectation = expectation(description: "band update")
        await MainActor.run {
            analyzer.onUpdate = { _, _ in
                counter.increment()
                expectation.fulfill()
            }
        }

        // Feed 512-frame buffers (smaller than the 1024 FFT window).
        for _ in 0..<4 {
            let buffer = try makeBuffer(frequency: 1000, frames: 512)
            analyzer.process(buffer)
        }

        // After buffering 1024+ samples a band update should have fired.
        await fulfillment(of: [expectation], timeout: 2)
        XCTAssertGreaterThan(counter.value, 0, "arena: spectrum never updated")
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var _value = 0
        var value: Int {
            lock.lock(); defer { lock.unlock() }
            return _value
        }
        func increment() {
            lock.lock(); _value += 1; lock.unlock()
        }
    }

    func testProducesStrongBandsForTone() async throws {
        let analyzer = SpectrumAnalyzer(fftSize: 1024)
        final class Box: @unchecked Sendable {
            var captured: [Float] = []
        }
        let box = Box()
        let expectation = expectation(description: "band update")
        await MainActor.run {
            analyzer.onUpdate = { bands, _ in
                if box.captured.isEmpty {
                    box.captured = bands
                    expectation.fulfill()
                }
            }
        }

        for _ in 0..<4 {
            let buffer = try makeBuffer(frequency: 1000, frames: 512)
            analyzer.process(buffer)
        }
        await fulfillment(of: [expectation], timeout: 2)

        guard !box.captured.isEmpty else {
            return XCTFail("no spectrum update")
        }
        let maxBand = box.captured.max() ?? 0
        XCTAssertGreaterThan(maxBand, 0.1, "expected a strong 1 kHz band, got \(maxBand)")
    }
}