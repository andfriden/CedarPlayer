import XCTest
import AVFoundation
@testable import CedarPlayer

final class WaveformAnalyzerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testPeaksAreBoundedAndFollowSignal() throws {
        let url = try makeWave(named: "tone.wav", amplitude: 0.5)
        let peaks = try XCTUnwrap(WaveformAnalyzer.peaks(url: url, bucketCount: 128))

        XCTAssertEqual(peaks.count, 128)
        XCTAssertEqual(try XCTUnwrap(peaks.max()), 0.5, accuracy: 0.01)
        XCTAssertTrue(peaks.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
    }

    func testSilenceProducesZeroPeaks() throws {
        let url = try makeWave(named: "silence.wav", amplitude: 0)
        let peaks = try XCTUnwrap(WaveformAnalyzer.peaks(url: url, bucketCount: 64))
        XCTAssertEqual(peaks.count, 64)
        XCTAssertLessThan(try XCTUnwrap(peaks.max()), 0.001)
    }

    func testWaveformStoreWritesAndReusesCache() async throws {
        let audioURL = try makeWave(named: "cached.wav", amplitude: 0.25)
        var track = Track(url: audioURL)
        track.title = "Cached"
        let cacheURL = directory.appendingPathComponent("waveform-cache.json")
        let store = WaveformStore(cacheURL: cacheURL)

        let first = await store.samples(for: track)
        XCTAssertNotNil(first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))

        let secondStore = WaveformStore(cacheURL: cacheURL)
        let second = await secondStore.samples(for: track)
        XCTAssertEqual(first, second)
    }

    private func makeWave(named name: String, amplitude: Float) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(44_100 * 2)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try XCTUnwrap(buffer.floatChannelData)
        let omega = 2 * Double.pi * 220 / 44_100
        for frame in 0..<Int(frames) {
            let value = Float(sin(omega * Double(frame))) * amplitude
            data[0][frame] = value
            data[1][frame] = value
        }
        try file.write(from: buffer)
        return url
    }
}
