import Foundation

/// Persisted equalizer state read straight from UserDefaults.
///
/// Kept separate from `PlayerEngine` so diagnostics such as `--eqdump` can read
/// the saved settings without instantiating the engine — `PlayerEngine.init`
/// starts AVAudioEngine, which is wasteful for a command that only prints.
struct EQSettings {
    static let bandCount = 12
    static let defaultPreamp: Double = 0
    static let defaultQ: Double = 3.0

    var isEnabled: Bool
    var preamp: Double
    var q: Double
    var bands: [Double]

    static func load(defaults: UserDefaults = .standard) -> EQSettings {
        var settings = EQSettings(isEnabled: false,
                                  preamp: defaultPreamp,
                                  q: defaultQ,
                                  bands: Array(repeating: 0, count: bandCount))
        if defaults.object(forKey: "eqEnabled") != nil {
            settings.isEnabled = defaults.bool(forKey: "eqEnabled")
        }
        if defaults.object(forKey: "eqPreamp") != nil {
            settings.preamp = defaults.double(forKey: "eqPreamp")
        }
        if defaults.object(forKey: "eqQ") != nil {
            settings.q = min(max(defaults.double(forKey: "eqQ"), 0.5), 7)
        }
        if let raw = defaults.array(forKey: "eqBands") {
            let saved = raw.map { element -> Double in
                if let value = element as? Double { return value }
                if let value = element as? Int { return Double(value) }
                if let value = element as? NSNumber { return value.doubleValue }
                if let value = element as? String, let parsed = Double(value) { return parsed }
                return 0
            }
            if saved.count == bandCount {
                settings.bands = saved
            } else if saved.count == 10 {
                settings.bands = migrateLegacyBands(saved)
            }
        }
        return settings
    }

    /// Maps the old 10-band (32 Hz…16 kHz) layout onto the current 12 bands.
    static func migrateLegacyBands(_ old: [Double]) -> [Double] {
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