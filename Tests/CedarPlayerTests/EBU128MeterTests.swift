import XCTest
import AVFoundation
@testable import CedarPlayer

final class EBU128MeterTests: XCTestCase {
    private let sampleRate = 48_000.0

    private func makeBuffer(amplitude: Float,
                            frequency: Double = 1_000,
                            seconds: Double = 4,
                            channels: AVAudioChannelCount = 2,
                            phase: Double = 0,
                            frameCount: Int? = nil,
                            startFrame: Int = 0) throws -> AVAudioPCMBuffer {
        let layoutTag: AudioChannelLayoutTag
        switch channels {
        case 1: layoutTag = kAudioChannelLayoutTag_Mono
        case 2: layoutTag = kAudioChannelLayoutTag_Stereo
        case 6: layoutTag = kAudioChannelLayoutTag_MPEG_5_1_A
        default: layoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
        }
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: layoutTag))
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                 sampleRate: sampleRate,
                                                 interleaved: false,
                                                 channelLayout: layout))
        let frames = AVAudioFrameCount(frameCount ?? Int(sampleRate * seconds))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format,
                                                    frameCapacity: frames))
        buffer.frameLength = frames
        let data = try XCTUnwrap(buffer.floatChannelData)
        let omega = 2 * Double.pi * frequency / sampleRate
        for frame in 0..<Int(frames) {
            let value = Float(sin(omega * Double(frame + startFrame) + phase)) * amplitude
            for channel in 0..<Int(channels) {
                data[channel][frame] = value
            }
        }
        return buffer
    }

    private func measure(amplitude: Float,
                         frequency: Double = 1_000,
                         seconds: Double = 4,
                         channels: AVAudioChannelCount = 2,
                         phase: Double = 0) throws -> EBU128Measurement {
        let buffer = try makeBuffer(amplitude: amplitude,
                                    frequency: frequency,
                                    seconds: seconds,
                                    channels: channels,
                                    phase: phase)
        let meter = EBU128Meter(sampleRate: sampleRate,
                                channelCount: Int(channels),
                                weights: EBU128Meter.defaultWeights(Int(channels)))
        meter.process(buffer)
        return meter.measurement()
    }

    func testSineLoudnessAndPeak() throws {
        let measurement = try measure(amplitude: 0.1)
        let loudness = try XCTUnwrap(measurement.integratedLoudness)
        // Two coherent channels add 3 dB; a -20 dBFS peak sine measures
        // around -20.7 LUFS with the K-weighting filter.
        XCTAssertEqual(loudness, -20.7, accuracy: 0.9)
        XCTAssertEqual(measurement.samplePeak, 0.1, accuracy: 0.0001)
        XCTAssertEqual(measurement.truePeak, 0.1, accuracy: 0.001)
        XCTAssertFalse(measurement.blockEnergies.isEmpty)
    }

    func testSixDecibelLevelDifference() throws {
        let loud = try XCTUnwrap(try measure(amplitude: 0.2).integratedLoudness)
        let quiet = try XCTUnwrap(try measure(amplitude: 0.1).integratedLoudness)
        XCTAssertEqual(loud - quiet, 6.0206, accuracy: 0.08)
    }

    func testSilenceHasNoLoudnessButKeepsZeroPeak() throws {
        let measurement = try measure(amplitude: 0)
        XCTAssertNil(measurement.integratedLoudness)
        XCTAssertEqual(measurement.samplePeak, 0, accuracy: 0.0001)
        XCTAssertEqual(measurement.truePeak, 0, accuracy: 0.0001)
    }

    func testMonoAndMultichannelRun() throws {
        let mono = try XCTUnwrap(try measure(amplitude: 0.1, channels: 1).integratedLoudness)
        let stereo = try XCTUnwrap(try measure(amplitude: 0.1, channels: 2).integratedLoudness)
        XCTAssertEqual(stereo - mono, 3.0103, accuracy: 0.1)

        let surround = try measure(amplitude: 0.1, channels: 6)
        XCTAssertNotNil(surround.integratedLoudness)
        XCTAssertGreaterThan(surround.samplePeak, 0)
        XCTAssertGreaterThan(surround.truePeak, 0)
    }

    func testTruePeakFindsIntersamplePeak() throws {
        // fs/4 with a 45° phase puts every sample at ±0.707 of the
        // continuous sine's amplitude, hiding the true peak from sample
        // peak detection.
        let measurement = try measure(amplitude: 0.7,
                                      frequency: sampleRate / 4,
                                      seconds: 2,
                                      channels: 1,
                                      phase: .pi / 4)
        XCTAssertLessThan(measurement.samplePeak, 0.51)
        XCTAssertGreaterThan(measurement.truePeak, 0.68)
        XCTAssertLessThan(measurement.truePeak, 0.72)
    }

    func testTruePeakIsStableAcrossBuffers() throws {
        let frequency = sampleRate / 4
        let full = try measure(amplitude: 0.7,
                               frequency: frequency,
                               seconds: 0.1,
                               channels: 1,
                               phase: .pi / 4)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                                 channels: 1))
        let meter = EBU128Meter(sampleRate: sampleRate, channelCount: 1)
        for start in stride(from: 0, to: 4_800, by: 1_200) {
            let buffer = try makeBuffer(amplitude: 0.7,
                                        frequency: frequency,
                                        channels: 1,
                                        phase: .pi / 4,
                                        frameCount: 1_200,
                                        startFrame: start)
            XCTAssertEqual(buffer.format.channelCount, format.channelCount)
            meter.process(buffer)
        }
        XCTAssertEqual(meter.measurement().truePeak, full.truePeak, accuracy: 0.0005)
    }

    func testAlbumMeasurementCombinesBlocks() throws {
        let first = try measure(amplitude: 0.1)
        let second = try measure(amplitude: 0.1)
        let combined = EBU128Meter.integratedLoudness(
            from: first.blockEnergies + second.blockEnergies
        )
        let single = try XCTUnwrap(first.integratedLoudness)
        XCTAssertEqual(try XCTUnwrap(combined), single, accuracy: 0.05)
    }

    func testVeryShortFileHasNoBlock() throws {
        let measurement = try measure(amplitude: 0.1, seconds: 0.2)
        XCTAssertNil(measurement.integratedLoudness)
    }
}
