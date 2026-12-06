import Foundation
import AVFoundation
import AudioToolbox
import Combine

/// Playback engine: AVAudioEngine + equalizer node + rate adjustment.
/// Implemented in-house; no third-party players are used.
@MainActor
final class PlayerEngine: ObservableObject {

    // MARK: State

    @Published private(set) var isPlaying = false
    @Published private(set) var currentTrack: Track?
    @Published private(set) var currentStation: RadioStation?
    private var radioPlayer: AVPlayer?
    private var icyReader: IcyMetadataReader?
    private var radioItemObservation: NSKeyValueObservation?
    private var radioTimeObservation: NSKeyValueObservation?
    private var radioRetryWork: DispatchWorkItem?
    private var radioRetryAttempts = 0
    @Published private(set) var radioBuffering = false
    @Published private(set) var radioNowPlaying: String?

    private func loadDSD(_ track: Track, autoplay: Bool) {
        stopRadioPlayback()
        cancelCrossfade()
        player.stop()
        fadePlayer.stop()
        engine.stop()
        dsd?.stop()
        dsd = nil
        file = nil
        generation += 1
        isDSD = true
        do {
            let player = try DSDPlayer(url: track.url, deviceUID: selectedOutputUID)
            dsd = player
            currentTrack = track
            sampleRate = player.carrierRate
            duration = player.duration
            totalFrames = 0
            startFrame = 0
            endFrame = 0
            seekFrame = 0
            position = 0
            spectrumAnalyzer.reset()
            levelMeter.reset()
            errorMessage = nil
            if autoplay {
                try player.play()
                isPlaying = true
            } else {
                isPlaying = false
            }
        } catch {
            isDSD = false
            isPlaying = false
            currentTrack = track
            duration = track.duration
            errorMessage = L10n.format("Не удалось воспроизвести DSD: %@", error.localizedDescription)
        }
    }

    // MARK: Output device

    @Published private(set) var outputDevices: [AudioOutputDevice] = []
    @Published private(set) var selectedOutputUID: String?
    @Published private(set) var outputFormatDescription = "—"

    /// Gap between track switch and the next start (for gapless checks).
    @Published private(set) var lastTransitionGap: TimeInterval?
    private var transitionStartedAt: Date?

    /// True crossfade: the next track overlaps the last seconds of the current one.
    @Published var crossfadeSeconds: Double = 0 {
        didSet { UserDefaults.standard.set(crossfadeSeconds, forKey: "crossfadeSeconds") }
    }
    @Published private(set) var radioArtist: String?
    @Published private(set) var radioTrack: String?

    /// Replaces the playing track metadata after a tag edit.
    func syncCurrentTrack(with track: Track) {
        guard let current = currentTrack, current.id == track.id else { return }
        currentTrack = track
        applyReplayGain()
    }

    /// ReplayGain volume leveling: a separate EQ node with zero bands.
    private func applyReplayGain() {
        guard isReplayGainEnabled, let track = currentTrack else {
            replayGainNode.globalGain = 0
            return
        }
        replayGainNode.globalGain = Float(
            ReplayGain.effectiveDB(trackGainDB: track.replayGainDB,
                                   trackPeak: track.replayGainPeak,
                                   albumGainDB: track.replayGainAlbumDB,
                                   albumPeak: track.replayGainAlbumPeak,
                                   mode: replayGainMode,
                                   settings: replayGainSettings)
        )
    }

    @Published private(set) var position: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published var volume: Double = 0.8 {
        didSet {
            engine.mainMixerNode.outputVolume = Float(volume)
            radioPlayer?.volume = Float(isMuted ? 0 : volume)
        }
    }
    @Published var isMuted = false {
        didSet {
            engine.mainMixerNode.outputVolume = isMuted ? 0 : Float(volume)
            radioPlayer?.volume = Float(isMuted ? 0 : volume)
        }
    }
    @Published var isShuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var playbackRate: Double = 1.0 {
        didSet { timePitch.rate = Float(playbackRate) }
    }
    @Published private(set) var pitchCents: Double = 0

    func setPitchCents(_ value: Double) {
        let clamped = value.isFinite ? min(max(value, -2400), 2400) : 0
        guard clamped != pitchCents else { return }
        pitchCents = clamped
        timePitch.pitch = Float(clamped)
        UserDefaults.standard.set(clamped, forKey: "pitchCents")
    }
    @Published var isEQEnabled = false {
        didSet { applyEQState(); persistEQ() }
    }
    @Published var preamp: Double = 0 {
        didSet { applyEQState(); persistEQ() }
    }
    @Published var bands: [Double] = Array(repeating: 0, count: 12) {
        didSet { applyBands(); persistEQ() }
    }
    /// Width of every peaking band, common to the whole cascade.
    @Published var eqQ: Double = 3.0 {
        didSet { applyBands(); persistEQ() }
    }
    @Published var dsp = DSPState() {
        didSet { applyDSP(); persistDSP() }
    }
    /// Smooth fade-out at the end and fade-in at the start of a track.
    @Published var transitionFadeSeconds: Double = 1.0 {
        didSet {
            UserDefaults.standard.set(transitionFadeSeconds, forKey: "transitionFadeSeconds")
            applyFade()
        }
    }

    @Published var isReplayGainEnabled = false {
        didSet {
            UserDefaults.standard.set(isReplayGainEnabled, forKey: "replayGainEnabled")
            applyReplayGain()
        }
    }
    @Published var replayGainMode: ReplayGainMode = .track {
        didSet {
            UserDefaults.standard.set(replayGainMode.rawValue, forKey: "replayGainMode")
            applyReplayGain()
        }
    }
    @Published private(set) var replayGainSettings = ReplayGainPlaybackSettings() {
        didSet {
            persistReplayGainSettings()
            applyReplayGain()
        }
    }

    func setReplayGainPreamp(_ value: Double) {
        updateReplayGainSettings { $0.preampDB = value }
    }

    func setReplayGainClippingProtection(_ enabled: Bool) {
        updateReplayGainSettings { $0.preventClipping = enabled }
    }

    func setReplayGainMaxPeak(_ value: Double) {
        updateReplayGainSettings { $0.maxPeakDBFS = value }
    }

    private func updateReplayGainSettings(_ mutate: (inout ReplayGainPlaybackSettings) -> Void) {
        var settings = replayGainSettings
        mutate(&settings)
        settings = settings.sanitized()
        guard settings != replayGainSettings else { return }
        replayGainSettings = settings
    }

    private func persistReplayGainSettings() {
        guard let data = try? JSONEncoder().encode(replayGainSettings) else { return }
        UserDefaults.standard.set(data, forKey: "replayGainSettings")
    }

    // MARK: Hosted Audio Unit

    @Published private(set) var hostedAUInfo: HostedAudioUnitInfo?
    @Published private(set) var hostedAUParameters: [HostedAudioUnitParameter] = []
    @Published private(set) var hostedAULoading = false
    @Published private(set) var hostedAUError: String?
    @Published var isHostedAUEnabled = true {
        didSet {
            guard !isRestoringHostedAU else { return }
            hostedAUNode?.auAudioUnit.shouldBypassEffect = !isHostedAUEnabled
            persistHostedAudioUnitState()
        }
    }
    private var isRestoringHostedAU = false
    private static let hostedAUStateKey = "hostedAudioUnitState"

    @Published private(set) var loopStart: TimeInterval?
    @Published private(set) var loopEnd: TimeInterval?

    var hasPlaybackLoop: Bool {
        guard let start = loopStart, let end = loopEnd else { return false }
        return end > start
    }

    var loopHelp: String {
        if loopStart == nil {
            return L10n.string("A–B: задать точку A")
        }
        if loopEnd == nil {
            return L10n.string("A–B: задать точку B")
        }
        return L10n.string("A–B: сбросить")
    }

    func cyclePlaybackLoop() {
        guard currentStation == nil, currentTrack != nil, duration > 0 else { return }
        let now = min(max(0, position), duration)

        if loopStart == nil {
            loopStart = now
            loopEnd = nil
            return
        }

        if let start = loopStart, loopEnd == nil {
            let end = min(duration, max(now, start + 0.5))
            if end > start + 0.1 {
                loopEnd = end
            } else {
                loopStart = now
                loopEnd = nil
            }
            return
        }

        clearPlaybackLoop()
    }

    func setPlaybackLoop(start: TimeInterval, end: TimeInterval?) {
        guard currentStation == nil, currentTrack != nil, duration > 0 else { return }
        let lower = min(max(0, start), duration)
        loopStart = lower
        if let end {
            let upper = min(max(0, end), duration)
            loopEnd = upper > lower + 0.05 ? upper : nil
        } else {
            loopEnd = nil
        }
    }

    func clearPlaybackLoop() {
        loopStart = nil
        loopEnd = nil
    }

    private func enforcePlaybackLoop() {
        guard isPlaying,
              let start = loopStart,
              let end = loopEnd,
              end > start,
              position >= end - 0.02 else { return }
        seek(to: start)
    }

    @Published var errorMessage: String?
    @Published private(set) var usesDSPEqualizer = false
    @Published private(set) var isDSD = false

    @Published private(set) var spectrum = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
    @Published private(set) var spectrumPeaks = [Float](repeating: 0, count: SpectrumAnalyzer.bandCount)
    let spectrumAnalyzer = SpectrumAnalyzer()
    let levelMeter = LevelMeter()
    @Published private(set) var levelL: Float = 0
    @Published private(set) var rawLevelL: Float = 0
    @Published private(set) var rawLevelR: Float = 0
    @Published private(set) var levelR: Float = 0
    @Published private(set) var peakL: Float = 0
    @Published private(set) var peakR: Float = 0

    let frequencies: [Double] = [60, 120, 300, 500, 1000, 2000, 5000, 8000, 10000, 12000, 14000, 16000]

    // MARK: Queue

    private(set) var queue: [Track] = []
    private(set) var queueIndex: Int = -1
    @Published private(set) var upNext: [Track] = [] {
        didSet { persistUpNext() }
    }
    private var playingFromQueue = false

    // MARK: Audio graph

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let fadePlayer = AVAudioPlayerNode()
    private let blendMixer = AVAudioMixerNode()
    private var activeNode: AVAudioPlayerNode!
    private var idleNode: AVAudioPlayerNode { activeNode === player ? fadePlayer : player }
    private var equalizer: AVAudioUnit!
    private var biquad: BiquadEQAudioUnit?
    private let reverbNode = AVAudioUnitReverb()
    private var appliedDSPConfiguration: BiquadDSPConfiguration?
    private var appliedReverbPresetRaw: Int?
    private let replayGainNode: AVAudioUnitEQ = {
        // AVAudioUnitEQ with zero bands does not apply globalGain, so one disabled
        // band keeps the node active and amplifies the signal.
        let node = AVAudioUnitEQ(numberOfBands: 1)
        node.bands[0].filterType = .parametric
        node.bands[0].frequency = 1000
        node.bands[0].bandwidth = 2
        node.bands[0].gain = 0
        node.bands[0].bypass = false
        return node
    }()
    private let timePitch = AVAudioUnitTimePitch()
    private var hostedAUNode: AVAudioUnit?
    private var hostedAULoadToken = 0

    private var dsd: DSDPlayer?
    private var file: AVAudioFile?
    private var sampleRate: Double = 44100
    private var totalFrames: AVAudioFramePosition = 0
    private var startFrame: AVAudioFramePosition = 0
    private var endFrame: AVAudioFramePosition = 0
    private var seekFrame: AVAudioFramePosition = 0
    private var generation = 0
    private var timer: Timer?

    init() {
        activeNode = player
        isReplayGainEnabled = UserDefaults.standard.bool(forKey: "replayGainEnabled")
        if let raw = UserDefaults.standard.string(forKey: "replayGainMode"),
           let mode = ReplayGainMode(rawValue: raw) {
            replayGainMode = mode
        }
        if let data = UserDefaults.standard.data(forKey: "replayGainSettings"),
           let settings = try? JSONDecoder().decode(ReplayGainPlaybackSettings.self, from: data) {
            replayGainSettings = settings.sanitized()
        }
        if let savedPitch = UserDefaults.standard.object(forKey: "pitchCents") as? Double {
            let clamped = savedPitch.isFinite ? min(max(savedPitch, -2400), 2400) : 0
            pitchCents = clamped
            timePitch.pitch = Float(clamped)
        }
        crossfadeSeconds = UserDefaults.standard.object(forKey: "crossfadeSeconds") as? Double ?? 0
        transitionFadeSeconds = UserDefaults.standard.object(forKey: "transitionFadeSeconds") as? Double ?? 1.0
        loadEQSettings()
        loadDSP()
        configureGraph()
        restoreHostedAudioUnit()
        restoreOutputDevice()
        startTimer()
        loadUpNext()
        levelMeter.onUpdate = { [weak self] reading in
            guard let self else { return }
            Task { @MainActor in
                self.levelL = reading.rms[0]
                self.levelR = reading.rms[1]
                self.peakL = reading.peaks[0]
                self.peakR = reading.peaks[1]
                self.rawLevelL = reading.raw[0]
                self.rawLevelR = reading.raw[1]
            }
        }

        spectrumAnalyzer.onUpdate = { [weak self] bands, peaks in
            guard let self else { return }
            Task { @MainActor in
                self.spectrum = bands
                self.spectrumPeaks = peaks
            }
        }
    }

    private func configureGraph() {
        if let node = BiquadEQAudioUnit.makeNode(),
           let unit = node.auAudioUnit as? BiquadEQAudioUnit {
            equalizer = node
            biquad = unit
            usesDSPEqualizer = true
        } else {
            let fallback = AVAudioUnitEQ(numberOfBands: 12)
            for (index, frequency) in frequencies.enumerated() {
                let band = fallback.bands[index]
                band.filterType = .parametric
                band.frequency = Float(frequency)
                band.bandwidth = 1.0
                band.gain = 0
                band.bypass = false
            }
            fallback.globalGain = 0
            equalizer = fallback
        }

        engine.attach(player)
        engine.attach(fadePlayer)
        engine.attach(blendMixer)
        engine.attach(timePitch)
        engine.attach(equalizer)
        engine.attach(reverbNode)
        engine.attach(replayGainNode)
        applyEQState()
        applyBands()
        applyDSP()

        // Both players feed a shared mixer; one processing chain follows.
        engine.connect(player, to: blendMixer, format: nil)
        engine.connect(fadePlayer, to: blendMixer, format: nil)
        engine.connect(blendMixer, to: timePitch, format: nil)
        engine.connect(timePitch, to: equalizer, format: nil)
        engine.connect(equalizer, to: reverbNode, format: nil)
        engine.connect(reverbNode, to: replayGainNode, format: nil)
        engine.connect(replayGainNode, to: engine.mainMixerNode, format: nil)
        engine.mainMixerNode.outputVolume = Float(volume)

        do {
            try engine.start()
        } catch {
            errorMessage = L10n.format("Звуковое устройство недоступно: %@", error.localizedDescription)
        }

        let analyzer = spectrumAnalyzer
        let tapFormat = engine.mainMixerNode.outputFormat(forBus: 0)
        let meter = levelMeter
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 512, format: tapFormat) { buffer, _ in
            analyzer.process(buffer)
            meter.process(buffer)
        }
    }

    private var isRestoringEQ = false

    private func loadEQSettings() {
        isRestoringEQ = true
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "eqEnabled") != nil {
            isEQEnabled = defaults.bool(forKey: "eqEnabled")
        }
        if defaults.object(forKey: "eqPreamp") != nil {
            preamp = defaults.double(forKey: "eqPreamp")
        }
        if defaults.object(forKey: "eqQ") != nil {
            eqQ = min(max(defaults.double(forKey: "eqQ"), 0.5), 7)
        }
        if let raw = defaults.array(forKey: "eqBands") {
            let saved = raw.map { element -> Double in
                if let value = element as? Double { return value }
                if let value = element as? Int { return Double(value) }
                if let value = element as? NSNumber { return value.doubleValue }
                if let value = element as? String, let parsed = Double(value) { return parsed }
                return 0
            }
            if saved.count == bands.count {
                bands = saved
            } else if saved.count == 10 {
                bands = Self.migrateLegacyBands(saved)
            }
        }
        isRestoringEQ = false
    }

    private func persistEQ() {
        guard !isRestoringEQ else { return }
        let defaults = UserDefaults.standard
        defaults.set(isEQEnabled, forKey: "eqEnabled")
        defaults.set(preamp, forKey: "eqPreamp")
        defaults.set(eqQ, forKey: "eqQ")
        defaults.set(bands, forKey: "eqBands")
    }

    private var isRestoringDSP = false

    private func loadDSP() {
        guard let data = UserDefaults.standard.data(forKey: "dspState"),
              let decoded = try? JSONDecoder().decode(DSPState.self, from: data) else { return }
        isRestoringDSP = true
        dsp = decoded.sanitized()
        isRestoringDSP = false
    }

    private func persistDSP() {
        guard !isRestoringDSP else { return }
        guard let data = try? JSONEncoder().encode(dsp) else { return }
        UserDefaults.standard.set(data, forKey: "dspState")
    }

    private func applyDSP() {
        let state = dsp.bypass ? DSPState() : dsp
        let configuration = BiquadDSPConfiguration(
            lowPass: BiquadFilterSettings(enabled: state.lowPassEnabled,
                                          frequency: state.lowPassFrequency,
                                          q: state.lowPassQ),
            highPass: BiquadFilterSettings(enabled: state.highPassEnabled,
                                           frequency: state.highPassFrequency,
                                           q: state.highPassQ),
            notch: BiquadFilterSettings(enabled: state.notchEnabled,
                                        frequency: state.notchFrequency,
                                        q: state.notchQ),
            trebleEnhance: state.trebleEnhance,
            dynamicBass: state.dynamicBass,
            stereoWidth: state.stereoEnhance ? state.stereoWidth : 1,
            stereoToMono: state.stereoToMono
        )

        if let biquad, appliedDSPConfiguration != configuration {
            biquad.setDSP(configuration)
            appliedDSPConfiguration = configuration
        }

        guard !state.bypass, state.reverbEnabled else {
            reverbNode.wetDryMix = 0
            return
        }
        let preset = Self.reverbPreset(for: state.reverbRoom)
        if appliedReverbPresetRaw != preset.rawValue {
            reverbNode.loadFactoryPreset(preset)
            appliedReverbPresetRaw = preset.rawValue
        }
        reverbNode.wetDryMix = Float(state.reverbWet * 100)
    }

    private static func reverbPreset(for room: Double) -> AVAudioUnitReverbPreset {
        switch room {
        case ..<0.2: return .smallRoom
        case ..<0.4: return .mediumRoom
        case ..<0.6: return .largeRoom
        case ..<0.8: return .largeHall
        default: return .cathedral
        }
    }

    private func applyEQState() {
        guard let equalizer else { return }
        if let biquad {
            biquad.setEnabled(isEQEnabled)
            biquad.setPreamp(preamp)
        } else if let legacy = equalizer as? AVAudioUnitEQ {
            legacy.bypass = !isEQEnabled
            legacy.globalGain = isEQEnabled ? Float(preamp) : 0
        }
    }

    private func applyBands() {
        guard let equalizer else { return }
        if let biquad {
            biquad.setBands(bands, frequencies: frequencies, q: eqQ)
        } else if let legacy = equalizer as? AVAudioUnitEQ {
            for (index, gain) in bands.enumerated() where index < legacy.bands.count {
                legacy.bands[index].gain = Float(gain)
                legacy.bands[index].bandwidth = Float(1 / max(eqQ, 0.1))
            }
        }
    }

    // MARK: Hosted Audio Unit

    /// Inserts a third-party effect between the equalizer and the reverb.
    func loadHostedAudioUnit(_ info: HostedAudioUnitInfo) {
        guard info.isEffect else { return }
        beginHostedAULoad(info, fullState: nil, restoring: false)
    }

    func removeHostedAudioUnit() {
        hostedAULoadToken += 1
        hostedAULoading = false
        hostedAUError = nil
        guard let old = hostedAUNode else {
            hostedAUInfo = nil
            hostedAUParameters = []
            UserDefaults.standard.removeObject(forKey: Self.hostedAUStateKey)
            return
        }

        let usesEngine = !isDSD
        let wasPlaying = usesEngine && isPlaying && currentStation == nil
        if wasPlaying { pause() }
        if usesEngine { engine.stop() }

        engine.disconnectNodeOutput(equalizer)
        engine.disconnectNodeOutput(old)
        engine.detach(old)
        hostedAUNode = nil
        hostedAUInfo = nil
        hostedAUParameters = []
        engine.connect(equalizer, to: reverbNode, format: nil)
        isHostedAUEnabled = true
        UserDefaults.standard.removeObject(forKey: Self.hostedAUStateKey)

        if usesEngine {
            try? engine.start()
            if wasPlaying { play() }
        }
    }

    func clearHostedAUError() {
        hostedAUError = nil
    }

    func setHostedAUParameter(id: String, value: Double) {
        guard let parameter = hostedAUParameters.first(where: { $0.id == id })?.parameter else { return }
        let clamped = min(max(Float(value), parameter.minValue), parameter.maxValue)
        parameter.value = clamped
    }

    func persistHostedAudioUnitState() {
        guard !isRestoringHostedAU,
              let info = hostedAUInfo,
              hostedAUNode != nil else { return }
        guard let data = try? JSONEncoder().encode(HostedAudioUnitState(info: info,
                                                                       enabled: isHostedAUEnabled,
                                                                       fullState: hostedAUFullStateData()))
        else { return }
        UserDefaults.standard.set(data, forKey: Self.hostedAUStateKey)
    }

    private func restoreHostedAudioUnit() {
        guard let data = UserDefaults.standard.data(forKey: Self.hostedAUStateKey) else { return }
        guard let state = try? JSONDecoder().decode(HostedAudioUnitState.self, from: data),
              state.info.isEffect else {
            UserDefaults.standard.removeObject(forKey: Self.hostedAUStateKey)
            return
        }

        isRestoringHostedAU = true
        isHostedAUEnabled = state.enabled
        isRestoringHostedAU = false
        beginHostedAULoad(state.info, fullState: state.fullState, restoring: true)
    }

    private func beginHostedAULoad(_ info: HostedAudioUnitInfo,
                                   fullState: Data?,
                                   restoring: Bool) {
        hostedAULoadToken += 1
        let token = hostedAULoadToken
        hostedAULoading = true
        hostedAUError = nil

        AVAudioUnit.instantiate(with: info.componentDescription, options: []) { [weak self] unit, error in
            Task { @MainActor in
                guard let self, self.hostedAULoadToken == token else { return }
                self.hostedAULoading = false
                if let error {
                    self.hostedAUError = L10n.format("Не удалось загрузить Audio Unit: %@",
                                                     error.localizedDescription)
                    if restoring {
                        UserDefaults.standard.removeObject(forKey: Self.hostedAUStateKey)
                    }
                    return
                }
                guard let unit else {
                    self.hostedAUError = L10n.string("Не удалось загрузить Audio Unit.")
                    if restoring {
                        UserDefaults.standard.removeObject(forKey: Self.hostedAUStateKey)
                    }
                    return
                }
                self.installHostedAudioUnit(unit, info: info, fullState: fullState)
            }
        }
    }

    private func installHostedAudioUnit(_ unit: AVAudioUnit,
                                       info: HostedAudioUnitInfo,
                                       fullState: Data?) {
        let usesEngine = !isDSD
        let wasPlaying = usesEngine && isPlaying && currentStation == nil
        if wasPlaying { pause() }
        if usesEngine { engine.stop() }

        if let old = hostedAUNode {
            engine.disconnectNodeOutput(equalizer)
            engine.disconnectNodeOutput(old)
            engine.detach(old)
        } else {
            engine.disconnectNodeOutput(equalizer)
        }

        engine.attach(unit)
        engine.connect(equalizer, to: unit, format: nil)
        engine.connect(unit, to: reverbNode, format: nil)
        unit.auAudioUnit.shouldBypassEffect = !isHostedAUEnabled
        if let fullState,
           let object = try? PropertyListSerialization.propertyList(from: fullState,
                                                                    options: [],
                                                                    format: nil),
           let plist = object as? [String: Any] {
            unit.auAudioUnit.fullState = plist
        }

        hostedAUNode = unit
        hostedAUInfo = info
        hostedAUParameters = (unit.auAudioUnit.parameterTree?.allParameters ?? [])
            .compactMap { HostedAudioUnitParameter($0) }

        if usesEngine {
            do {
                try engine.start()
                if wasPlaying { play() }
            } catch {
                engine.disconnectNodeOutput(equalizer)
                engine.disconnectNodeOutput(unit)
                engine.detach(unit)
                hostedAUNode = nil
                hostedAUInfo = nil
                hostedAUParameters = []
                engine.connect(equalizer, to: reverbNode, format: nil)
                try? engine.start()
                if wasPlaying { play() }
                hostedAUError = L10n.format("Audio Unit не запустился: %@",
                                             error.localizedDescription)
                UserDefaults.standard.removeObject(forKey: Self.hostedAUStateKey)
                return
            }
        }

        hostedAUError = nil
        persistHostedAudioUnitState()
    }

    private func hostedAUFullStateData() -> Data? {
        guard let fullState = hostedAUNode?.auAudioUnit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: fullState,
                                                   format: .binary,
                                                   options: 0)
    }

    // MARK: Loading

    func setQueue(_ tracks: [Track], startAt index: Int, autoplay: Bool = true, clearUpNext: Bool = true) {
        if clearUpNext { upNext.removeAll() }
        playingFromQueue = false
        var checked = tracks
        // A restored file stops being missing without a full library scan.
        for position in checked.indices where checked[position].isMissing {
            if FileManager.default.fileExists(atPath: checked[position].url.path) {
                checked[position].isMissing = false
            }
        }
        let requested = checked.indices.contains(index) ? checked[index] : nil
        let playable = checked.enumerated().filter { !$0.element.isMissing }
        guard !playable.isEmpty else {
            // Leave current playback untouched: report the reason and return.
            errorMessage = L10n.string("Файлы не найдены")
            return
        }
        queue = playable.map(\.element)
        let chosen = playable.first { $0.offset >= index } ?? playable[0]
        queueIndex = playable.firstIndex { $0.offset == chosen.offset } ?? 0
        load(chosen.element, autoplay: autoplay)
        if let requested, requested.isMissing {
            errorMessage = L10n.format("Файл не найден: %@", requested.url.lastPathComponent)
        }
    }

    func load(_ track: Track, autoplay: Bool) {
        clearPlaybackLoop()
        if ["dsf", "dff"].contains(track.url.pathExtension.lowercased()) {
            loadDSD(track, autoplay: autoplay)
            return
        }
        dsd?.stop()
        dsd = nil
        isDSD = false
        stopRadioPlayback()
        do {
            let newFile = try AVAudioFile(forReading: AudioTranscoder.playbackURL(for: track))
            let format = newFile.processingFormat

            generation += 1
            cancelCrossfade()
            player.stop()
            fadePlayer.stop()
            activeNode = player
            activeNode.volume = 1

            if !engine.isRunning {
                try engine.start()
            }

            file = newFile
            sampleRate = format.sampleRate
            totalFrames = newFile.length
            let fileDuration = sampleRate > 0 ? Double(totalFrames) / sampleRate : track.duration
            let segmentStart = max(0, min(track.cueStart ?? 0, fileDuration))
            let segmentEnd = max(segmentStart, min(track.cueEnd ?? fileDuration, fileDuration))
            startFrame = AVAudioFramePosition((segmentStart * sampleRate).rounded())
            endFrame = min(totalFrames,
                           max(startFrame + 1, AVAudioFramePosition((segmentEnd * sampleRate).rounded())))
            seekFrame = startFrame
            duration = sampleRate > 0 ? Double(endFrame - startFrame) / sampleRate : track.duration
            spectrumAnalyzer.configure(sampleRate: sampleRate)
            spectrumAnalyzer.reset()
            levelMeter.reset()
            position = 0
            currentTrack = track
            applyReplayGain()
            errorMessage = nil

            if autoplay { play() }
            if let started = transitionStartedAt {
                lastTransitionGap = Date().timeIntervalSince(started)
                transitionStartedAt = nil
            }
        } catch {
            activeNode.stop()
            isPlaying = false
            currentTrack = track
            duration = track.duration
            errorMessage = L10n.format("Файл не поддерживается или повреждён: %@", track.url.lastPathComponent)
        }
    }

    // MARK: Output device

    /// Reloads the device list; the selection is kept if still available.
    func refreshOutputDevices() {
        outputDevices = AudioDevices.outputs()
        if let uid = selectedOutputUID, outputDevices.contains(where: { $0.id == uid }) {
            updateOutputFormat()
        } else {
            selectedOutputUID = AudioDevices.defaultOutputUID ?? outputDevices.first?.id
            updateOutputFormat()
        }
    }

    func selectOutput(uid: String) {
        guard uid != selectedOutputUID else { return }
        applyOutput(uid: uid, persist: true)
    }

    private func restoreOutputDevice() {
        outputDevices = AudioDevices.outputs()
        let saved = UserDefaults.standard.string(forKey: "outputDeviceUID")
        if let saved, outputDevices.contains(where: { $0.id == saved }) {
            selectedOutputUID = saved
        } else {
            selectedOutputUID = AudioDevices.defaultOutputUID ?? outputDevices.first?.id
        }
        updateOutputFormat()
    }

    private func applyOutput(uid: String, persist: Bool) {
        if dsd != nil {
            let wasPlaying = isPlaying
            selectedOutputUID = uid
            if persist { UserDefaults.standard.set(uid, forKey: "outputDeviceUID") }
            if let track = currentTrack { load(track, autoplay: wasPlaying) }
            return
        }
        guard let deviceID = AudioDevices.deviceID(forUID: uid),
              let audioUnit = engine.outputNode.audioUnit else { return }

        let wasPlaying = isPlaying
        if wasPlaying { pause() }

        engine.stop()
        var identifier = deviceID
        let status = AudioUnitSetProperty(audioUnit,
                                          kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global,
                                          0,
                                          &identifier,
                                          UInt32(MemoryLayout<AudioDeviceID>.size))
        if status != noErr {
            errorMessage = L10n.string("Не удалось переключить устройство вывода")
        }
        try? engine.start()

        selectedOutputUID = uid
        if persist { UserDefaults.standard.set(uid, forKey: "outputDeviceUID") }
        updateOutputFormat()
        if wasPlaying { play() }
    }

    private func updateOutputFormat() {
        if let uid = selectedOutputUID,
           let format = AudioDevices.streamFormat(uid: uid),
           format.rate > 0 {
            outputFormatDescription = AudioDevices.describe(rate: format.rate,
                                                            bits: format.bits,
                                                            channels: format.channels)
        } else {
            let format = engine.outputNode.outputFormat(forBus: 0)
            outputFormatDescription = AudioDevices.describe(rate: format.sampleRate,
                                                            bits: 0,
                                                            channels: Int(format.channelCount))
        }
    }

    // MARK: Radio

    /// Starts an internet station through AVPlayer; the local queue stops.
    func playRadio(_ station: RadioStation) {
        guard let url = station.url, url.scheme != nil else {
            errorMessage = L10n.string("Некорректный адрес станции")
            return
        }
        player.stop()
        file = nil
        isPlaying = false
        position = 0
        duration = 0
        currentTrack = nil
        errorMessage = nil
        currentStation = station
        radioNowPlaying = nil
        radioArtist = nil
        radioTrack = nil
        radioRetryAttempts = 0
        radioRetryWork?.cancel()
        startRadioStream(url: url)

        if url.scheme == "http" || url.scheme == "https" {
            let reader = IcyMetadataReader()
            icyReader = reader
            reader.start(url: url) { [weak self] title in
                let parts = IcyMetadataReader.splitTitle(title)
                Task { @MainActor [weak self] in
                    self?.radioNowPlaying = title
                    self?.radioArtist = parts.artist
                    self?.radioTrack = parts.title
                }
            }
        }
    }

    private func startRadioStream(url: URL) {
        radioPlayer?.pause()
        radioItemObservation?.invalidate()
        radioTimeObservation?.invalidate()
        radioBuffering = true

        let item = AVPlayerItem(url: url)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.volume = Float(isMuted ? 0 : volume)
        radioPlayer = avPlayer

        radioItemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentStation != nil else { return }
                switch item.status {
                case .readyToPlay:
                    self.errorMessage = nil
                    self.radioRetryAttempts = 0
                    self.radioBuffering = false
                case .failed:
                    self.scheduleRadioReconnect(reason: item.error?.localizedDescription ?? L10n.string("поток недоступен"))
                default:
                    break
                }
            }
        }

        radioTimeObservation = avPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentStation != nil else { return }
                self.radioBuffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }

        avPlayer.play()
        isPlaying = true
    }

    private func scheduleRadioReconnect(reason: String) {
        guard currentStation != nil else { return }
        radioPlayer?.pause()
        isPlaying = false
        radioBuffering = true
        radioRetryWork?.cancel()

        guard radioRetryAttempts < 3 else {
            errorMessage = L10n.format("Радио недоступно: %@", reason)
            radioBuffering = false
            return
        }
        radioRetryAttempts += 1
        errorMessage = L10n.format("Переподключаюсь к станции (%ld/3)…", radioRetryAttempts)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let url = self.currentStation?.url else { return }
                self.startRadioStream(url: url)
            }
        }
        radioRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func stopRadioPlayback() {
        radioRetryWork?.cancel()
        radioRetryWork = nil
        radioRetryAttempts = 0
        radioTimeObservation?.invalidate()
        radioTimeObservation = nil
        radioBuffering = false
        icyReader?.cancel()
        icyReader = nil
        radioItemObservation?.invalidate()
        radioItemObservation = nil
        radioPlayer?.pause()
        radioPlayer = nil
        currentStation = nil
        radioNowPlaying = nil
        radioArtist = nil
        radioTrack = nil
    }

    // MARK: Controls

    func play() {
        if let radioPlayer {
            radioPlayer.play()
            isPlaying = true
            return
        }
        if let dsd {
            do {
                try dsd.play()
                isPlaying = true
                errorMessage = nil
            } catch {
                errorMessage = L10n.format("Не удалось воспроизвести DSD: %@", error.localizedDescription)
            }
            return
        }
        guard file != nil else { return }
        if activeNode.isPlaying { return }
        if !engine.isRunning {
            try? engine.start()
        }
        scheduleFromCurrentFrame()
        activeNode.volume = 1
        activeNode.play()
        isPlaying = true
        applyFade()
    }

    func pause() {
        transitionStartedAt = nil
        if let radioPlayer {
            radioPlayer.pause()
            isPlaying = false
            radioBuffering = false
            return
        }
        if let dsd {
            dsd.pause()
            isPlaying = false
            return
        }
        cancelCrossfade()
        guard activeNode.isPlaying else { return }
        seekFrame = currentFrame()
        activeNode.pause()
        isPlaying = false
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func stop() {
        if radioPlayer != nil {
            stopRadioPlayback()
            isPlaying = false
            return
        }
        if let dsd {
            dsd.pause()
            dsd.seek(to: 0)
            isPlaying = false
            position = 0
            return
        }
        cancelCrossfade()
        activeNode.stop()
        isPlaying = false
        seekFrame = startFrame
        position = 0
    }

    func seek(to seconds: TimeInterval) {
        transitionStartedAt = nil
        if let dsd {
            let clamped = max(0, min(seconds, duration))
            dsd.seek(to: clamped)
            position = clamped
            return
        }
        guard currentStation == nil, file != nil, sampleRate > 0 else { return }
        let clamped = max(0, min(seconds, duration))
        let frame = min(endFrame, startFrame + AVAudioFramePosition((clamped * sampleRate).rounded()))
        cancelCrossfade()
        seekFrame = frame
        position = clamped
        if activeNode.isPlaying { activeNode.volume = 1 }

        if activeNode.isPlaying {
            let wasPlaying = isPlaying
            activeNode.stop()
            isPlaying = false
            if wasPlaying { play() }
        }
    }

    func next(manual: Bool = false) {
        cancelCrossfade()
        if currentStation != nil {
            stop()
            if queue.indices.contains(queueIndex) { play(at: queueIndex) }
            return
        }
        if repeatMode == .one && !manual {
            seek(to: 0)
            play()
            return
        }
        if !upNext.isEmpty {
            let track = upNext.removeFirst()
            playingFromQueue = true
            load(track, autoplay: true)
            return
        }
        playingFromQueue = false
        guard !queue.isEmpty else { return }
        var nextIndex = queueIndex + 1
        if isShuffle {
            if queue.count > 1 {
                var candidate = queueIndex
                while candidate == queueIndex { candidate = Int.random(in: 0..<queue.count) }
                nextIndex = candidate
            }
        } else if nextIndex >= queue.count {
            if repeatMode == .all {
                nextIndex = 0
            } else {
                stop()
                return
            }
        }
        queueIndex = nextIndex
        load(queue[nextIndex], autoplay: true)
    }

    func previous() {
        if position > 3.0 {
            seek(to: 0)
            return
        }
        if playingFromQueue {
            playingFromQueue = false
            if queue.indices.contains(queueIndex) {
                load(queue[queueIndex], autoplay: true)
            }
            return
        }
        guard !queue.isEmpty else { return }
        var previousIndex = queueIndex - 1
        if previousIndex < 0 { previousIndex = repeatMode == .all ? queue.count - 1 : 0 }
        queueIndex = previousIndex
        load(queue[previousIndex], autoplay: true)
    }

    func play(at index: Int) {
        guard queue.indices.contains(index) else { return }
        playingFromQueue = false
        queueIndex = index
        load(queue[index], autoplay: true)
    }

    // MARK: Up next

    func playNext(_ track: Track) {
        upNext.removeAll { $0.id == track.id }
        upNext.insert(track, at: 0)
    }

    func addToQueue(_ tracks: [Track]) {
        let existing = Set(upNext.map(\.id))
        upNext.append(contentsOf: tracks.filter { !existing.contains($0.id) && $0.id != currentTrack?.id })
    }

    func removeFromQueue(_ id: UUID) {
        upNext.removeAll { $0.id == id }
    }

    func clearQueue() {
        upNext.removeAll()
    }

    private func persistUpNext() {
        let defaults = UserDefaults.standard
        if upNext.isEmpty {
            defaults.removeObject(forKey: "upNextTracks")
        } else if let data = try? JSONEncoder().encode(upNext) {
            defaults.set(data, forKey: "upNextTracks")
        }
    }

    private func loadUpNext() {
        guard let data = UserDefaults.standard.data(forKey: "upNextTracks"),
              let tracks = try? JSONDecoder().decode([Track].self, from: data) else { return }
        upNext = tracks.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    // MARK: Crossfade

    private struct CrossfadeState {
        let node: AVAudioPlayerNode
        let file: AVAudioFile
        let track: Track
        let index: Int
        let startFrame: AVAudioFramePosition
        let endFrame: AVAudioFramePosition
        let sampleRate: Double
        let duration: TimeInterval
        let fade: TimeInterval
        let startedAt: Date
        let incomingToken: Int
    }

    private var crossfadeState: CrossfadeState?
    private var crossfadeTimer: Timer?

    /// Next queue index taking shuffle and repeat into account.
    private func upcomingIndex() -> Int? {
        guard !queue.isEmpty, repeatMode != .one else { return nil }
        var next = queueIndex + 1
        if isShuffle {
            guard queue.count > 1 else { return nil }
            var candidate = queueIndex
            while candidate == queueIndex { candidate = Int.random(in: 0..<queue.count) }
            next = candidate
        } else if next >= queue.count {
            guard repeatMode == .all else { return nil }
            next = 0
        }
        return queue.indices.contains(next) ? next : nil
    }

    private func startCrossfadeIfNeeded() {
        guard crossfadeSeconds > 0,
              crossfadeState == nil,
              currentStation == nil,
              isPlaying,
              activeNode.isPlaying,
              file != nil,
              duration > 0,
              position > 0.5 else { return }

        let remaining = duration - position
        guard remaining > 0.3, remaining <= crossfadeSeconds,
              let index = upcomingIndex(),
              queue.indices.contains(index) else { return }
        let track = queue[index]
        guard let nextFile = try? AVAudioFile(forReading: AudioTranscoder.playbackURL(for: track)) else { return }

        let nextRate = nextFile.processingFormat.sampleRate
        guard nextRate > 0 else { return }
        let fileDuration = Double(nextFile.length) / nextRate
        let segmentStart = max(0, min(track.cueStart ?? 0, fileDuration))
        let segmentEnd = max(segmentStart, min(track.cueEnd ?? fileDuration, fileDuration))
        let startFrame = AVAudioFramePosition((segmentStart * nextRate).rounded())
        let endFrame = min(nextFile.length,
                           max(startFrame + 1, AVAudioFramePosition((segmentEnd * nextRate).rounded())))
        let segmentDuration = nextRate > 0 ? Double(endFrame - startFrame) / nextRate : track.duration
        let fade = min(crossfadeSeconds, remaining, max(0.3, segmentDuration - 0.2))
        guard fade > 0.2 else { return }

        let incoming = idleNode
        incoming.stop()
        incoming.volume = 0

        let incomingToken = generation + 1
        incoming.scheduleSegment(nextFile,
                                 startingFrame: startFrame,
                                 frameCount: AVAudioFrameCount(endFrame - startFrame),
                                 at: nil,
                                 completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == incomingToken else { return }
                self.handleTrackEnd()
            }
        }
        incoming.play()

        crossfadeState = CrossfadeState(node: incoming,
                                        file: nextFile,
                                        track: track,
                                        index: index,
                                        startFrame: startFrame,
                                        endFrame: endFrame,
                                        sampleRate: nextRate,
                                        duration: segmentDuration,
                                        fade: fade,
                                        startedAt: Date(),
                                        incomingToken: incomingToken)
        startCrossfadeTimer()
    }

    private func startCrossfadeTimer() {
        crossfadeTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateCrossfade() }
        }
        crossfadeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateCrossfade() {
        guard let state = crossfadeState,
              let active = activeNode else { return }
        let elapsed = Date().timeIntervalSince(state.startedAt)
        let progress = min(1, max(0, elapsed / max(0.05, state.fade)))
        active.volume = Crossfade.outgoing(progress)
        state.node.volume = Crossfade.incoming(progress)
        if progress >= 1 { finishCrossfade() }
    }

    private func finishCrossfade() {
        guard let state = crossfadeState else { return }
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        crossfadeState = nil

        // Bump the token so the outgoing track's completion callback — which may
        // already be queued on the main actor — no longer matches and cannot
        // trigger a second handleTrackEnd/next transition.
        generation += 1
        let settledToken = generation

        let old = activeNode
        old?.stop()
        old?.volume = 0

        activeNode = state.node
        file = state.file
        sampleRate = state.sampleRate
        startFrame = state.startFrame
        endFrame = state.endFrame
        seekFrame = state.startFrame
        totalFrames = state.file.length
        duration = state.duration
        clearPlaybackLoop()
        currentTrack = state.track
        queueIndex = state.index
        generation = settledToken
        activeNode.volume = 1
        position = 0
        applyReplayGain()
    }

    private func cancelCrossfade() {
        crossfadeTimer?.invalidate()
        crossfadeTimer = nil
        if let state = crossfadeState {
            state.node.stop()
            state.node.volume = 0
        }
        crossfadeState = nil
        activeNode?.volume = 1
        generation += 1
    }

    // MARK: Segment scheduling

    private func scheduleFromCurrentFrame() {
        guard let file else { return }
        let remaining = endFrame - seekFrame
        guard remaining > 0 else { return }

        generation += 1
        let token = generation

        activeNode.scheduleSegment(
            file,
            startingFrame: seekFrame,
            frameCount: AVAudioFrameCount(remaining),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.generation == token else { return }
                self.handleTrackEnd()
            }
        }
    }

    private func handleTrackEnd() {
        guard crossfadeState == nil else { return }
        guard isPlaying || position >= duration - 0.5 else { return }
        transitionStartedAt = Date()
        if repeatMode == .one {
            seekFrame = startFrame
            position = 0
            scheduleFromCurrentFrame()
            activeNode.play()
            isPlaying = true
        } else {
            next()
        }
    }

    /// Recomputes volume from position: soft fade-in and fade-out without clicks.
    private func applyFade() {
        guard file != nil, isPlaying, activeNode.isPlaying, crossfadeState == nil else { return }
        let fade = max(0, transitionFadeSeconds)
        activeNode.volume = TransitionFade.factor(position: position,
                                              duration: duration,
                                              fadeIn: min(0.4, fade),
                                              fadeOut: fade)
    }

    private func currentFrame() -> AVAudioFramePosition {
        guard let nodeTime = activeNode.lastRenderTime,
              let playerTime = activeNode.playerTime(forNodeTime: nodeTime) else { return seekFrame }
        return min(endFrame, seekFrame + playerTime.sampleTime)
    }

    // MARK: Position timer

    private var tick = 0

    private func persistPlaybackState() {
        guard let track = currentTrack else { return }
        let defaults = UserDefaults.standard
        defaults.set(track.id.uuidString, forKey: "lastTrackID")
        defaults.set(position, forKey: "lastPosition")
    }

    private func startTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying, self.currentStation == nil, self.sampleRate > 0 else { return }
                if let dsd = self.dsd {
                    self.position = min(self.duration, dsd.position)
                    self.enforcePlaybackLoop()
                    if dsd.finished {
                        if self.repeatMode == .one {
                            dsd.seek(to: 0)
                            try? dsd.play()
                            self.position = 0
                        } else {
                            self.isPlaying = false
                            self.next()
                        }
                    }
                    self.tick += 1
                    if self.tick % 10 == 0 { self.persistPlaybackState() }
                    return
                }
                let played = Double(self.currentFrame() - self.startFrame) / self.sampleRate
                self.position = min(self.duration, max(0, played))
                self.enforcePlaybackLoop()
                self.applyFade()
                self.startCrossfadeIfNeeded()
                self.tick += 1
                if self.tick % 10 == 0 { self.persistPlaybackState() }
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    // MARK: Equalizer

    struct EQPreset: Identifiable, Hashable {
        let name: String
        let gains: [Double]
        let preamp: Double
        var id: String { name }
    }

    static let presets: [EQPreset] = [
        .init(name: "Flat", gains: Array(repeating: 0, count: 12), preamp: 0),
        .init(name: "Rock", gains: [5, 4, 3, 1, -1, -2, -1, 1, 3, 4, 5, 5], preamp: -3),
        .init(name: "Pop", gains: [-1, 0, 2, 3, 3, 1, -1, -1, 1, 2, 2, 2], preamp: -2),
        .init(name: "Jazz", gains: [3, 2, 2, 1, 0, -1, 0, 1, 2, 2, 2, 2], preamp: -2),
        .init(name: "Classical", gains: [4, 3, 2, 1, 0, 0, 1, 2, 3, 3, 3, 3], preamp: -3),
        .init(name: "Vocal", gains: [-3, -2, 0, 2, 4, 4, 3, 1, 0, 0, -1, -1], preamp: -2),
        .init(name: "Bass Boost", gains: [8, 7, 6, 4, 2, 0, 0, 0, 0, 0, 0, 0], preamp: -5),
        .init(name: "Treble", gains: [0, 0, 0, 0, 0, 0, 1, 3, 5, 6, 7, 7], preamp: -4),
        .init(name: "Loudness", gains: [6, 5, 2, 0, -2, -2, 0, 2, 4, 5, 6, 6], preamp: -5),
        .init(name: "Acoustic", gains: [3, 3, 2, 1, 0, 1, 1, 2, 2, 2, 2, 2], preamp: -2),
        .init(name: "Dance", gains: [5, 4, 1, 0, -1, 1, 2, 3, 4, 4, 4, 4], preamp: -4),
        .init(name: "Hip-Hop", gains: [6, 5, 3, 1, 0, -1, 1, 2, 2, 3, 3, 3], preamp: -4),
        .init(name: "Piano", gains: [2, 2, 1, 0, -1, -1, 0, 1, 2, 3, 3, 3], preamp: -2),
        .init(name: "Lounge", gains: [2, 1, 0, -1, -2, -1, 0, 1, 2, 2, 2, 2], preamp: -2)
    ]

    func apply(preset: EQPreset) {
        preamp = preset.preamp
        bands = preset.gains
        if !isEQEnabled { isEQEnabled = true }
    }

    func resetEQ() {
        preamp = 0
        eqQ = 3
        bands = Array(repeating: 0, count: 12)
    }

    private static func migrateLegacyBands(_ old: [Double]) -> [Double] {
        let legacy = [32.0, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
        let current = [60.0, 120, 300, 500, 1000, 2000, 5000, 8000, 10000, 12000, 14000, 16000]
        var sums = [Double](repeating: 0, count: current.count)
        var counts = [Int](repeating: 0, count: current.count)
        for (index, value) in old.enumerated() where index < legacy.count {
            guard let target = current.enumerated().min(by: {
                abs($0.element - legacy[index]) < abs($1.element - legacy[index])
            })?.offset else { continue }
            sums[target] += value
            counts[target] += 1
        }
        return zip(sums, counts).map { pair in
            pair.1 > 0 ? pair.0 / Double(pair.1) : 0
        }
    }
}
