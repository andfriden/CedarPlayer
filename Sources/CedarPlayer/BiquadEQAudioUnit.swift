@preconcurrency import AVFoundation
import Accelerate

struct BiquadFilterSettings: Equatable {
    var enabled = false
    var frequency = 1000.0
    var q = 0.5
}

struct BiquadDSPConfiguration: Equatable {
    var lowPass = BiquadFilterSettings()
    var highPass = BiquadFilterSettings()
    var notch = BiquadFilterSettings(frequency: 1000, q: 0.5)
    var trebleEnhance = false
    var dynamicBass = false
    var stereoWidth = 1.0
    var stereoToMono = false
}

/// Built-in DSP equalizer: a peaking-biquad cascade per channel,
/// processing through vDSP_biquadm inside an AUAudioUnit.
final class BiquadEQAudioUnit: AUAudioUnit {

    static let bandCount = 12
    static let extraSectionCount = 5
    static let sectionCount = bandCount + extraSectionCount

    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x43445245,          // 'CDRE'
        componentManufacturer: 0x43445231,     // 'CDR1'
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var inputBusArray: AUAudioUnitBusArray!
    private var outputBusArray: AUAudioUnitBusArray!

    private var setup: OpaquePointer?
    private var setupChannels: Int = 0
    private var sampleRate: Double = 44100

    private var gains = [Double](repeating: 0, count: BiquadEQAudioUnit.bandCount)
    private var frequencies: [Double] = [60, 120, 300, 500, 1000, 2000, 5000, 8000, 10000, 12000, 14000, 16000]
    private var quality: Double = 3
    private var preampLinear: Float = 1
    private var isEnabled = false
    private var dsp = BiquadDSPConfiguration()

    private let configLock = NSLock()

    override init(componentDescription: AudioComponentDescription,
                  options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)

        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        inputBus = try AUAudioUnitBus(format: format)
        outputBus = try AUAudioUnitBus(format: format)
        inputBus.maximumChannelCount = 8
        outputBus.maximumChannelCount = 8
        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])

        maximumFramesToRender = 4096
    }

    override var inputBusses: AUAudioUnitBusArray { inputBusArray }
    override var outputBusses: AUAudioUnitBusArray { outputBusArray }
    override var canProcessInPlace: Bool { true }

    // MARK: Settings

    func setBands(_ values: [Double], frequencies: [Double], q: Double) {
        configLock.lock()
        self.gains = (0..<Self.bandCount).map { $0 < values.count ? values[$0] : 0 }
        self.frequencies = (0..<Self.bandCount).map {
            $0 < frequencies.count ? frequencies[$0] : 1000
        }
        self.quality = q
        configLock.unlock()
        rebuildCoefficients()
    }

    func setDSP(_ configuration: BiquadDSPConfiguration) {
        configLock.lock()
        self.dsp = configuration
        configLock.unlock()
        rebuildCoefficients()
    }

    func setPreamp(_ decibels: Double) {
        configLock.lock()
        preampLinear = Float(pow(10, decibels / 20))
        configLock.unlock()
    }

    func setEnabled(_ enabled: Bool) {
        configLock.lock()
        guard enabled != isEnabled else {
            configLock.unlock()
            return
        }
        isEnabled = enabled
        configLock.unlock()
        rebuildCoefficients()
    }

    // MARK: Resources

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        sampleRate = outputBus.format.sampleRate
        rebuildSetup(channels: Int(outputBus.format.channelCount))
    }

    override func deallocateRenderResources() {
        configLock.lock()
        if let setup { vDSP_biquadm_DestroySetup(setup) }
        setup = nil
        configLock.unlock()
        super.deallocateRenderResources()
    }

    private func rebuildSetup(channels: Int) {
        configLock.lock()
        if let setup { vDSP_biquadm_DestroySetup(setup) }
        setupChannels = max(1, channels)
        let coefficients = makeCoefficientsLocked(sampleRate: sampleRate, channels: setupChannels)
        var mutable = coefficients
        setup = mutable.withUnsafeMutableBufferPointer { buffer in
            vDSP_biquadm_CreateSetup(buffer.baseAddress!, vDSP_Length(BiquadEQAudioUnit.sectionCount),
                                     vDSP_Length(setupChannels))
        }
        configLock.unlock()
    }

    private func rebuildCoefficients() {
        configLock.lock()
        defer { configLock.unlock() }
        guard let setup else { return }
        // Coefficient reads must see a consistent snapshot of the EQ state.
        let coefficients = makeCoefficientsLocked(sampleRate: sampleRate, channels: setupChannels)
        var mutable = coefficients
        mutable.withUnsafeMutableBufferPointer { buffer in
            vDSP_biquadm_SetCoefficientsDouble(setup, buffer.baseAddress!,
                                               0, 0,
                                               vDSP_Length(Self.sectionCount),
                                               vDSP_Length(setupChannels))
        }
    }

    /// Builds coefficients; the caller must hold `configLock`.
    private func makeCoefficientsLocked(sampleRate: Double, channels: Int) -> [Double] {
        makeCoefficients(sampleRate: sampleRate, channels: channels,
                         enabled: isEnabled, gains: gains, frequencies: frequencies,
                         quality: quality, dsp: dsp)
    }

    /// Coefficients in order: section → channel → (b0, b1, b2, a1, a2), a0 = 1.
    /// Pure function; the caller supplies a consistent snapshot of EQ state.
    private func makeCoefficients(sampleRate: Double, channels: Int,
                                  enabled: Bool, gains: [Double], frequencies: [Double],
                                  quality: Double, dsp: BiquadDSPConfiguration) -> [Double] {
        let count = BiquadEQAudioUnit.sectionCount * channels * 5
        var result = [Double](repeating: 0, count: count)
        for section in 0..<BiquadEQAudioUnit.bandCount {
            let gain = enabled ? gains[section] : 0
            let frequency = min(frequencies[section], sampleRate * 0.45)
            let coefficients = Self.peakingCoefficients(
                gainDB: gain, frequency: frequency, sampleRate: sampleRate, q: quality
            )
            write(coefficients, section: section, channels: channels, into: &result)
        }

        let baseSection = BiquadEQAudioUnit.bandCount
        write(dsp.lowPass.enabled
              ? Self.lowPassCoefficients(frequency: dsp.lowPass.frequency,
                                         sampleRate: sampleRate, q: dsp.lowPass.q)
              : Self.identity,
              section: baseSection, channels: channels, into: &result)
        write(dsp.highPass.enabled
              ? Self.highPassCoefficients(frequency: dsp.highPass.frequency,
                                          sampleRate: sampleRate, q: dsp.highPass.q)
              : Self.identity,
              section: baseSection + 1, channels: channels, into: &result)
        write(dsp.notch.enabled
              ? Self.notchCoefficients(frequency: dsp.notch.frequency,
                                       sampleRate: sampleRate, q: dsp.notch.q)
              : Self.identity,
              section: baseSection + 2, channels: channels, into: &result)
        write(dsp.dynamicBass
              ? Self.peakingCoefficients(gainDB: 4, frequency: 140,
                                         sampleRate: sampleRate, q: 0.7)
              : Self.identity,
              section: baseSection + 3, channels: channels, into: &result)
        write(dsp.trebleEnhance
              ? Self.peakingCoefficients(gainDB: 3, frequency: 8000,
                                         sampleRate: sampleRate, q: 0.7)
              : Self.identity,
              section: baseSection + 4, channels: channels, into: &result)
        return result
    }

    private func write(_ coefficients: (Double, Double, Double, Double, Double),
                       section: Int, channels: Int, into result: inout [Double]) {
        for channel in 0..<channels {
            let base = (section * channels + channel) * 5
            result[base] = coefficients.0
            result[base + 1] = coefficients.1
            result[base + 2] = coefficients.2
            result[base + 3] = coefficients.3
            result[base + 4] = coefficients.4
        }
    }

    private static func peakingCoefficients(gainDB: Double, frequency: Double,
                                            sampleRate: Double, q: Double)
        -> (Double, Double, Double, Double, Double) {
        let q = max(q, 0.1)
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosW0 = cos(w0)

        let b0 = 1 + alpha * a
        let b1 = -2 * cosW0
        let b2 = 1 - alpha * a
        let a0 = 1 + alpha / a
        let a1 = -2 * cosW0
        let a2 = 1 - alpha / a

        return (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }


    private static let identity = (1.0, 0.0, 0.0, 0.0, 0.0)

    private static func lowPassCoefficients(frequency: Double, sampleRate: Double, q: Double)
        -> (Double, Double, Double, Double, Double) {
        let f = min(max(frequency, 20), sampleRate * 0.45)
        let q = max(q, 0.1)
        let w0 = 2 * Double.pi * f / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosW0 = cos(w0)
        let b0 = (1 - cosW0) / 2
        let b1 = 1 - cosW0
        let b2 = (1 - cosW0) / 2
        let a0 = 1 + alpha
        let a1 = -2 * cosW0
        let a2 = 1 - alpha
        return (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }

    private static func highPassCoefficients(frequency: Double, sampleRate: Double, q: Double)
        -> (Double, Double, Double, Double, Double) {
        let f = min(max(frequency, 20), sampleRate * 0.45)
        let q = max(q, 0.1)
        let w0 = 2 * Double.pi * f / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosW0 = cos(w0)
        let b0 = (1 + cosW0) / 2
        let b1 = -(1 + cosW0)
        let b2 = (1 + cosW0) / 2
        let a0 = 1 + alpha
        let a1 = -2 * cosW0
        let a2 = 1 - alpha
        return (b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0)
    }

    private static func notchCoefficients(frequency: Double, sampleRate: Double, q: Double)
        -> (Double, Double, Double, Double, Double) {
        let f = min(max(frequency, 20), sampleRate * 0.45)
        let q = max(q, 0.1)
        let w0 = 2 * Double.pi * f / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosW0 = cos(w0)
        let a0 = 1 + alpha
        return (1 / a0, -2 * cosW0 / a0, 1 / a0, -2 * cosW0 / a0, (1 - alpha) / a0)
    }

    // MARK: Rendering

    override var internalRenderBlock: AUInternalRenderBlock {
        let state = self
        return { actionFlags, timestamp, frameCount, outputBusNumber, outputData, _, pullInputBlock in
            guard let pullInputBlock else { return kAudioUnitErr_NoConnection }

            var flags = AudioUnitRenderActionFlags()
            let status = pullInputBlock(&flags, timestamp, frameCount, 0, outputData)
            if status != noErr { return status }

            // The vDSP setup was built for a fixed channel count; processing
            // with a different buffer count would read/write past the arrays.
            state.configLock.lock()
            let activeSetup = state.setup
            let activeChannels = state.setupChannels
            let enabled = state.isEnabled
            let preamp = state.preampLinear
            let dsp = state.dsp
            let stereoToMono = dsp.stereoToMono
            let stereoWidth = dsp.stereoWidth
            state.configLock.unlock()

            // Fast path: nothing to shape. The setup still contains identity
            // coefficients when disabled, so skip the whole biquad cascade —
            // otherwise vDSP_biquadm burns CPU on no-op sections per buffer.
            let dspActive = dsp.lowPass.enabled || dsp.highPass.enabled ||
                dsp.notch.enabled || dsp.dynamicBass || dsp.trebleEnhance
            let width = stereoToMono ? 0 : max(0, min(2, stereoWidth))
            let widthActive = stereoToMono || abs(width - 1) > 0.001
            if !enabled, !dspActive, !widthActive, preamp == 1 { return noErr }

            guard let setup = activeSetup,
                  Int(outputData.pointee.mNumberBuffers) == activeChannels else { return noErr }
            let channelCount = Int(outputData.pointee.mNumberBuffers)
            guard channelCount > 0 else { return noErr }

            let buffers = UnsafeMutableAudioBufferListPointer(outputData)
            var inputs = [UnsafePointer<Float>]()
            var outputs = [UnsafeMutablePointer<Float>]()
            inputs.reserveCapacity(channelCount)
            outputs.reserveCapacity(channelCount)

            for channel in 0..<channelCount {
                guard let data = buffers[channel].mData else { return noErr }
                let pointer = data.assumingMemoryBound(to: Float.self)
                inputs.append(UnsafePointer(pointer))
                outputs.append(pointer)
            }

            inputs.withUnsafeMutableBufferPointer { inBuffer in
                outputs.withUnsafeMutableBufferPointer { outBuffer in
                    vDSP_biquadm(setup, inBuffer.baseAddress!, 1,
                                 outBuffer.baseAddress!, 1, vDSP_Length(frameCount))
                }
            }

            var gain = enabled ? preamp : 1
            if enabled, gain != 1 {
                for pointer in outputs {
                    vDSP_vsmul(pointer, 1, &gain, pointer, 1, vDSP_Length(frameCount))
                }
            }

            if channelCount >= 2, stereoToMono || abs(width - 1) > 0.001 {
                let left = outputs[0]
                let right = outputs[1]
                let sideGain = Float(width)
                for frame in 0..<Int(frameCount) {
                    let mid = (left[frame] + right[frame]) * 0.5
                    let side = (left[frame] - right[frame]) * 0.5 * sideGain
                    left[frame] = mid + side
                    right[frame] = mid - side
                }
            }
            return noErr
        }
    }

    // MARK: Node creation

    static func registerOnce() {
        _ = registerLock
    }

    private static let registerLock: Void = {
        AUAudioUnit.registerSubclass(BiquadEQAudioUnit.self,
                                     as: componentDescription,
                                     name: "Cedar Biquad EQ",
                                     version: 1)
    }()

    static func makeNode() -> AVAudioUnit? {
        registerOnce()
        let result = LockedBox<AVAudioUnit?>(nil)
        let semaphore = DispatchSemaphore(value: 0)
        AVAudioUnit.instantiate(with: componentDescription, options: [.loadInProcess]) { unit, _ in
            result.withLock { $0 = unit }
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return result.current
    }
}
