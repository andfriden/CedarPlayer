import Foundation
import AVFoundation
import Accelerate

/// Result of an EBU R128 measurement. Block energies are kept so that
/// several tracks can be combined into an album measurement without
/// rescanning the audio.
struct EBU128Measurement: Equatable {
    let blockEnergies: [Double]
    let samplePeak: Double
    let truePeak: Double
    let duration: TimeInterval

    var integratedLoudness: Double? {
        EBU128Meter.integratedLoudness(from: blockEnergies)
    }
}

/// A streaming EBU R128 loudness meter (ITU-R BS.1770-4).
///
/// The meter applies K-weighting, accumulates 400 ms blocks with 75%
/// overlap, and gates blocks at -70 LUFS and at -10 LU below the
/// absolute-gated mean. Peak detection runs a 4× windowed-sinc
/// oversampler so inter-sample peaks are included in ReplayGain tags.
final class EBU128Meter {
    static let absoluteGate: Double = -70
    static let relativeGateOffset: Double = -10

    private struct Biquad {
        var b0: Double
        var b1: Double
        var b2: Double
        var a1: Double
        var a2: Double
        var z1: Double = 0
        var z2: Double = 0

        @inline(__always)
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    private let sampleRate: Double
    private let channels: Int
    private let weights: [Double]
    private let blockFrames: Int
    private let stepFrames: Int
    private var shelf: [Biquad]
    private var highpass: [Biquad]
    private var ring: [Double]
    private var ringIndex = 0
    private var ringSum = 0.0
    private var framesSeen = 0
    private var blockEnergies: [Double] = []
    private var samplePeak: Double = 0
    private var truePeak: Double = 0
    private let truePeakFilters: [[Float]]
    private let truePeakHistoryCount: Int
    private var truePeakHistory: [[Float]]

    init(sampleRate: Double, channelCount: Int, weights: [Double]? = nil) {
        precondition(sampleRate > 0, "sample rate must be positive")
        precondition(channelCount > 0, "channel count must be positive")
        self.sampleRate = sampleRate
        self.channels = channelCount
        self.weights = Self.normalizedWeights(weights ?? Self.defaultWeights(channelCount),
                                              channels: channelCount)
        self.blockFrames = max(1, Int((sampleRate * 0.4).rounded()))
        self.stepFrames = max(1, Int((sampleRate * 0.1).rounded()))
        let coefficients = Self.kWeightingCoefficients(sampleRate: sampleRate)
        self.shelf = Array(repeating: coefficients.shelf, count: channelCount)
        self.highpass = Array(repeating: coefficients.highpass, count: channelCount)
        self.ring = Array(repeating: 0, count: blockFrames)
        let filters = Self.truePeakCoefficients()
        self.truePeakFilters = filters
        let historyCount = max(0, (filters.first?.count ?? 1) - 1)
        self.truePeakHistoryCount = historyCount
        self.truePeakHistory = Array(repeating: Array(repeating: 0, count: historyCount),
                                     count: channelCount)
    }

    /// Processes a float PCM buffer. The buffer must be non-interleaved
    /// (AVAudioFile's standard float format), which is what the scanner uses.
    func process(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        let usableChannels = min(channels, Int(buffer.format.channelCount))
        guard usableChannels > 0 else { return }

        processTruePeak(buffer, channelCount: usableChannels)

        for frame in 0..<frames {
            var energy = 0.0
            for channel in 0..<usableChannels {
                let x = Double(data[channel][frame])
                let magnitude = abs(x)
                if magnitude > samplePeak { samplePeak = magnitude }

                var s = shelf[channel]
                var h = highpass[channel]
                let y = h.process(s.process(x))
                shelf[channel] = s
                highpass[channel] = h
                energy += weights[channel] * y * y
            }
            appendFrameEnergy(energy)
        }
    }

    func measurement() -> EBU128Measurement {
        EBU128Measurement(blockEnergies: blockEnergies,
                          samplePeak: samplePeak,
                          truePeak: truePeak,
                          duration: Double(framesSeen) / sampleRate)
    }

    /// Runs the four polyphase FIRs over one buffer with vDSP. The input is
    /// prefixed with the previous samples so peaks on buffer boundaries are
    /// measured exactly like peaks inside a buffer.
    private func processTruePeak(_ buffer: AVAudioPCMBuffer, channelCount: Int) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0,
              let firstFilter = truePeakFilters.first,
              !firstFilter.isEmpty else { return }

        let taps = firstFilter.count
        let historyCount = truePeakHistoryCount
        let paddedCount = historyCount + frames
        var padded = [Float](repeating: 0, count: paddedCount)
        var output = [Float](repeating: 0, count: frames)

        for channel in 0..<channelCount {
            for index in 0..<historyCount {
                padded[index] = truePeakHistory[channel][index]
            }
            padded.withUnsafeMutableBufferPointer { destination in
                destination.baseAddress!.advanced(by: historyCount)
                    .update(from: data[channel], count: frames)
            }

            for filter in truePeakFilters {
                padded.withUnsafeBufferPointer { input in
                    filter.withUnsafeBufferPointer { coefficients in
                        output.withUnsafeMutableBufferPointer { result in
                            vDSP_conv(input.baseAddress!, 1,
                                      coefficients.baseAddress!, 1,
                                      result.baseAddress!, 1,
                                      vDSP_Length(frames),
                                      vDSP_Length(taps))
                        }
                    }
                }
                var maximum: Float = 0
                output.withUnsafeBufferPointer { result in
                    vDSP_maxmgv(result.baseAddress!, 1, &maximum, vDSP_Length(frames))
                }
                if Double(maximum) > truePeak {
                    truePeak = Double(maximum)
                }
            }

            if historyCount > 0 {
                truePeakHistory[channel] = Array(padded[(paddedCount - historyCount)..<paddedCount])
            }
        }
    }

    /// 4× windowed-sinc interpolation coefficients, 12 taps per phase.
    /// Each phase is normalised to unity DC gain and reversed for vDSP's
    /// correlation convention.
    private static func truePeakCoefficients() -> [[Float]] {
        let oversample = 4
        let tapsPerPhase = 12
        let total = oversample * tapsPerPhase
        let cutoff = 0.5 / Double(oversample)
        let center = Double(total - 1) / 2
        var impulse = [Double](repeating: 0, count: total)
        for index in 0..<total {
            let offset = Double(index) - center
            let sinc = abs(offset) < 1e-12
                ? 1
                : sin(2 * Double.pi * cutoff * offset) / (Double.pi * offset)
            let phase = 2 * Double.pi * Double(index) / Double(total - 1)
            let window = 0.42 - 0.5 * cos(phase) + 0.08 * cos(2 * phase)
            impulse[index] = sinc * window
        }
        return (0..<oversample).map { phase in
            var coefficients = (0..<tapsPerPhase).map { tap in
                impulse[phase + oversample * tap]
            }
            let sum = coefficients.reduce(0, +)
            if abs(sum) > 1e-12 {
                for index in coefficients.indices { coefficients[index] /= sum }
            }
            return coefficients.reversed().map(Float.init)
        }
    }

    private func appendFrameEnergy(_ energy: Double) {
        if framesSeen >= blockFrames {
            ringSum -= ring[ringIndex]
        }
        ring[ringIndex] = energy
        ringSum += energy
        ringIndex += 1
        if ringIndex == blockFrames { ringIndex = 0 }
        framesSeen += 1

        if framesSeen >= blockFrames,
           (framesSeen - blockFrames) % stepFrames == 0 {
            blockEnergies.append(ringSum / Double(blockFrames))
        }
    }

    // MARK: - Gating

    static func loudness(energy: Double) -> Double {
        guard energy > 0, energy.isFinite else { return -.infinity }
        return -0.691 + 10 * log10(energy)
    }

    static func integratedLoudness(from blockEnergies: [Double]) -> Double? {
        guard !blockEnergies.isEmpty else { return nil }

        var absolute: [Double] = []
        absolute.reserveCapacity(blockEnergies.count)
        for energy in blockEnergies where loudness(energy: energy) > absoluteGate {
            absolute.append(energy)
        }
        guard !absolute.isEmpty else { return nil }

        let absoluteMean = absolute.reduce(0, +) / Double(absolute.count)
        let relativeThreshold = loudness(energy: absoluteMean) + relativeGateOffset

        var relative: [Double] = []
        relative.reserveCapacity(absolute.count)
        for energy in absolute where loudness(energy: energy) > relativeThreshold {
            relative.append(energy)
        }
        guard !relative.isEmpty else { return nil }

        let relativeMean = relative.reduce(0, +) / Double(relative.count)
        return loudness(energy: relativeMean)
    }

    // MARK: - K-weighting

    private static func kWeightingCoefficients(sampleRate: Double)
        -> (shelf: Biquad, highpass: Biquad) {
        // ITU-R BS.1770-4 analogue prototypes, bilinear-transformed for
        // the source sample rate. At 48 kHz these produce the published
        // coefficients.
        let shelfFrequency = 1681.974450955533
        let shelfGain = 3.999843853973347
        let shelfQ = 0.7071752369554196
        let kShelf = tan(Double.pi * shelfFrequency / sampleRate)
        let vh = pow(10.0, shelfGain / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let shelfA0 = 1.0 + kShelf / shelfQ + kShelf * kShelf
        let shelf = Biquad(
            b0: (vh + vb * kShelf / shelfQ + kShelf * kShelf) / shelfA0,
            b1: 2.0 * (kShelf * kShelf - vh) / shelfA0,
            b2: (vh - vb * kShelf / shelfQ + kShelf * kShelf) / shelfA0,
            a1: 2.0 * (kShelf * kShelf - 1.0) / shelfA0,
            a2: (1.0 - kShelf / shelfQ + kShelf * kShelf) / shelfA0
        )

        let highpassFrequency = 38.13547087602444
        let highpassQ = 0.5003270373238773
        let kHighpass = tan(Double.pi * highpassFrequency / sampleRate)
        let highpassA0 = 1.0 + kHighpass / highpassQ + kHighpass * kHighpass
        let highpass = Biquad(
            b0: 1.0,
            b1: -2.0,
            b2: 1.0,
            a1: 2.0 * (kHighpass * kHighpass - 1.0) / highpassA0,
            a2: (1.0 - kHighpass / highpassQ + kHighpass * kHighpass) / highpassA0
        )
        return (shelf, highpass)
    }

    // MARK: - Channel weights

    /// BS.1770 channel weights. Surround channels get +1.5 dB (1.41),
    /// LFE is excluded. The fallback table covers the common macOS layouts;
    /// callers with a channel layout can pass exact weights.
    static func defaultWeights(_ channelCount: Int) -> [Double] {
        switch channelCount {
        case 1: return [1.0]
        case 2: return [1.0, 1.0]
        case 3: return [1.0, 1.0, 1.0]
        case 4: return [1.0, 1.0, 1.41, 1.41]
        case 5: return [1.0, 1.0, 1.0, 1.41, 1.41]
        case 6: return [1.0, 1.0, 1.0, 0.0, 1.41, 1.41]
        case 7: return [1.0, 1.0, 1.0, 0.0, 1.41, 1.41, 1.41]
        case 8: return [1.0, 1.0, 1.0, 0.0, 1.41, 1.41, 1.41, 1.41]
        default: return Array(repeating: 1.0, count: channelCount)
        }
    }

    static func weights(for format: AVAudioFormat) -> [Double] {
        guard let layout = format.channelLayout else {
            return defaultWeights(Int(format.channelCount))
        }
        let count = Int(layout.layout.pointee.mNumberChannelDescriptions)
        guard count == Int(format.channelCount), count > 0 else {
            return defaultWeights(Int(format.channelCount))
        }
        return withUnsafePointer(to: layout.layout.pointee.mChannelDescriptions) { tuple in
            tuple.withMemoryRebound(to: AudioChannelDescription.self, capacity: count) { descriptions in
                var weights: [Double] = []
                weights.reserveCapacity(count)
                for index in 0..<count {
                    switch descriptions[index].mChannelLabel {
                    case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2:
                        weights.append(0.0)
                    case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
                         kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight,
                         kAudioChannelLabel_CenterSurround,
                         kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_RightSurroundDirect:
                        weights.append(1.41)
                    default:
                        weights.append(1.0)
                    }
                }
                return weights
            }
        }
    }

    private static func normalizedWeights(_ weights: [Double], channels: Int) -> [Double] {
        if weights.count == channels { return weights }
        if weights.count > channels { return Array(weights.prefix(channels)) }
        return weights + Array(repeating: 1.0, count: channels - weights.count)
    }
}
