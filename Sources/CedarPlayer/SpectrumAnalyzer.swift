import Foundation
import Accelerate
import AVFoundation

/// FFT spectrum analyzer: 1024-point transform, 48 logarithmic bands,
/// attack/decay smoothing and peak hold. Implemented in-house.
final class SpectrumAnalyzer {
    /// The analyzer runs on the audio tap thread; the UI handler is only ever
    /// called on the main queue, so the unchecked conformance is safe.
    private struct HandlerBox<T>: @unchecked Sendable {
        let handler: T
    }

    static let bandCount = 48

    private let fftSize: Int
    private let log2n: vDSP_Length
    private var fftSetup: FFTSetup?
    private var window: [Float]
    private var sampleRate: Float = 48000
    private var binRanges: [(lower: Int, upper: Int)] = []

    private var smoothed = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
    private var peaks = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
    private let lock = NSLock()

    /// Sliding mono accumulator so FFT works with arbitrary tap buffer sizes.
    private var pending = [Float](repeating: 0, count: 1024)
    private var pendingCount = 0

    /// Called with ready values (0…1) for bars and peaks.
    var onUpdate: (([Float], [Float]) -> Void)?

    private var lastUpdateAt = Date.distantPast

    init(fftSize: Int = 1024) {
        self.fftSize = fftSize
        self.log2n = vDSP_Length(log2(Float(fftSize)))
        self.window = vDSP.window(ofType: Float.self,
                                  usingSequence: .hanningDenormalized,
                                  count: fftSize,
                                  isHalfWindow: false)
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        self.pending = [Float](repeating: 0, count: fftSize)
        rebuildBands()
    }

    deinit {
        if let setup = fftSetup { vDSP_destroy_fftsetup(setup) }
    }

    func configure(sampleRate: Double) {
        guard sampleRate > 0 else { return }
        lock.lock()
        self.sampleRate = Float(sampleRate)
        rebuildBandsLocked()
        lock.unlock()
    }

    private func rebuildBands() {
        lock.lock(); rebuildBandsLocked(); lock.unlock()
    }

    private func rebuildBandsLocked() {
        let minHz: Float = 30
        let maxHz: Float = 16000
        let binWidth = sampleRate / Float(fftSize)
        var ranges: [(Int, Int)] = []
        let ratio = pow(maxHz / minHz, 1 / Float(SpectrumAnalyzer.bandCount))
        var previousUpper = 1
        for index in 0..<SpectrumAnalyzer.bandCount {
            let low = minHz * pow(ratio, Float(index))
            let high = low * ratio
            var lower = max(1, Int(low / binWidth))
            var upper = max(lower + 1, Int(high / binWidth))
            lower = max(lower, previousUpper)
            upper = max(upper, lower + 1)
            upper = min(upper, fftSize / 2 - 1)
            lower = min(lower, upper - 1)
            previousUpper = upper
            ranges.append((lower, upper))
        }
        binRanges = ranges
    }

    /// Processes an audio buffer. Keep this method light.
    func process(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        let channelCount = max(1, Int(buffer.format.channelCount))

        // Mono mix.
        var mix = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channelCount {
                sum += channels[channel][frame]
            }
            mix[frame] = sum / Float(channelCount)
        }

        // Snapshot the accumulator under the lock so reset()/configure() never
        // race with the audio thread. The FFT runs on a private copy.
        lock.lock()
        let ready = accumulate(mix, frames: frames)
        guard ready else {
            lock.unlock()
            return
        }
        let samples = pending
        pendingCount = 0
        lock.unlock()

        analyze(samples: samples,
                tapFrames: frames,
                tapRate: Float(buffer.format.sampleRate))
    }

    /// Appends frames to the mono accumulator. Caller holds `lock`.
    private func accumulate(_ mix: [Float], frames: Int) -> Bool {
        if frames >= fftSize {
            pending = Array(mix.suffix(fftSize))
            pendingCount = fftSize
            return true
        }
        let write = min(fftSize - pendingCount, frames)
        for frame in 0..<write {
            pending[pendingCount + frame] = mix[frame]
        }
        pendingCount += write
        return pendingCount == fftSize
    }

    private func analyze(samples: [Float],
                         tapFrames: Int,
                         tapRate: Float) {
        guard let setup = fftSetup else { return }
        var samples = samples
        vDSP.multiply(samples, window, result: &samples)

        var real = [Float](repeating: 0, count: fftSize / 2)
        var imaginary = [Float](repeating: 0, count: fftSize / 2)
        real.withUnsafeMutableBufferPointer { realPtr in
            imaginary.withUnsafeMutableBufferPointer { imagPtr in
                var split = DSPSplitComplex(realp: realPtr.baseAddress!, imagp: imagPtr.baseAddress!)
                samples.withUnsafeBufferPointer { samplePtr in
                    samplePtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                var magnitudes = [Float](repeating: 0, count: fftSize / 2)
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))

                let scale = Float(2) / Float(fftSize)
                vDSP.multiply(magnitudes, [Float](repeating: scale, count: magnitudes.count), result: &magnitudes)

                lock.lock()
                let ranges = binRanges
                lock.unlock()

                var newBands = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
                for (index, range) in ranges.enumerated() {
                    var sum: Float = 0
                    var count = 0
                    for bin in range.lower..<range.upper where bin < magnitudes.count {
                        sum += magnitudes[bin] * magnitudes[bin]
                        count += 1
                    }
                    guard count > 0 else { continue }
                    let rms = sqrt(sum / Float(count))
                    let db = 20 * log10(max(rms, 1e-7))
                    let normalized = (db + 60) / 60
                    newBands[index] = pow(max(0, min(1, normalized)), 0.72)
                }

                // Time-based ballistics: ~5 ms attack, ~90 ms decay, peaks hold longer.
                let dt = Float(tapFrames) / max(1, tapRate)
                let attack = 1 - exp(-dt / 0.005)
                let release = 1 - exp(-dt / 0.09)
                lock.lock()
                for index in 0..<SpectrumAnalyzer.bandCount {
                    let target = newBands[index]
                    let current = smoothed[index]
                    let coefficient = target > current ? attack : release
                    smoothed[index] = current + (target - current) * coefficient
                    peaks[index] = max(smoothed[index], peaks[index] - dt * 0.9)
                }
                let resultBands = smoothed
                let resultPeaks = peaks
                lock.unlock()

                // Throttle UI updates to ~30 fps: the FFT runs at the tap rate
                // (typically 43 Hz for 1024 samples at 44.1 kHz), which would
                // flood the main thread needlessly.
                let handlerBox = onUpdate.map { HandlerBox(handler: $0) }
                let now = Date()
                lock.lock()
                let shouldUpdate = now.timeIntervalSince(lastUpdateAt) >= 1.0 / 30.0
                if shouldUpdate { lastUpdateAt = now }
                lock.unlock()
                guard shouldUpdate, let handlerBox else { return }
                DispatchQueue.main.async {
                    handlerBox.handler(resultBands, resultPeaks)
                }
            }
        }
    }

    func reset() {
        lock.lock()
        smoothed = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
        peaks = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
        pending = [Float](repeating: 0, count: fftSize)
        pendingCount = 0
        lock.unlock()
    }
}
