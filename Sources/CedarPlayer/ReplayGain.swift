import Foundation

/// ReplayGain tag values, independent of the file format.
struct ReplayGainTags: Codable, Equatable {
    var trackGainDB: Double?
    var trackPeak: Double?
    var albumGainDB: Double?
    var albumPeak: Double?

    var isEmpty: Bool {
        trackGainDB == nil && trackPeak == nil && albumGainDB == nil && albumPeak == nil
    }

    /// Returns a copy where every non-nil value from `newer` wins.
    func merging(_ newer: ReplayGainTags) -> ReplayGainTags {
        ReplayGainTags(
            trackGainDB: newer.trackGainDB ?? trackGainDB,
            trackPeak: newer.trackPeak ?? trackPeak,
            albumGainDB: newer.albumGainDB ?? albumGainDB,
            albumPeak: newer.albumPeak ?? albumPeak
        )
    }

    init(trackGainDB: Double? = nil,
         trackPeak: Double? = nil,
         albumGainDB: Double? = nil,
         albumPeak: Double? = nil) {
        self.trackGainDB = trackGainDB
        self.trackPeak = trackPeak
        self.albumGainDB = albumGainDB
        self.albumPeak = albumPeak
    }

    init(entries: [(String, String)]) {
        self.init()
        for (key, value) in entries {
            switch key.uppercased() {
            case "REPLAYGAIN_TRACK_GAIN":
                trackGainDB = ReplayGain.parseGain(value)
            case "REPLAYGAIN_TRACK_PEAK":
                trackPeak = ReplayGain.parsePeak(value)
            case "REPLAYGAIN_ALBUM_GAIN":
                albumGainDB = ReplayGain.parseGain(value)
            case "REPLAYGAIN_ALBUM_PEAK":
                albumPeak = ReplayGain.parsePeak(value)
            default:
                break
            }
        }
    }

    /// Canonical ReplayGain 2.0 comment names and values.
    var entries: [(String, String)] {
        var result: [(String, String)] = []
        if let trackGainDB {
            result.append(("REPLAYGAIN_TRACK_GAIN", ReplayGain.gainTagText(trackGainDB)))
        }
        if let trackPeak {
            result.append(("REPLAYGAIN_TRACK_PEAK", ReplayGain.peakTagText(trackPeak)))
        }
        if let albumGainDB {
            result.append(("REPLAYGAIN_ALBUM_GAIN", ReplayGain.gainTagText(albumGainDB)))
        }
        if let albumPeak {
            result.append(("REPLAYGAIN_ALBUM_PEAK", ReplayGain.peakTagText(albumPeak)))
        }
        return result
    }
}

enum ReplayGainMode: String, CaseIterable, Identifiable {
    case track
    case album

    var id: String { rawValue }

    var title: String {
        switch self {
        case .track: return L10n.string("По трекам")
        case .album: return L10n.string("По альбому")
        }
    }
}

/// Playback-side ReplayGain controls. These values are applied when audio
/// is rendered and are never written into ReplayGain tags.
struct ReplayGainPlaybackSettings: Codable, Equatable {
    /// Manual correction added after the automatic track/album gain.
    var preampDB: Double = 0

    /// Limits the final gain so the selected peak cannot exceed `maxPeakDBFS`.
    var preventClipping: Bool = true

    /// Ceiling for clipping protection, in dBFS.
    var maxPeakDBFS: Double = 0

    static let preampRange = -12.0...12.0
    static let maxPeakRange = -6.0...0.0

    /// Returns a copy with finite, in-range values.
    func sanitized() -> Self {
        var copy = self
        copy.preampDB = Self.clamped(preampDB, to: Self.preampRange, fallback: 0)
        copy.maxPeakDBFS = Self.clamped(maxPeakDBFS, to: Self.maxPeakRange, fallback: 0)
        return copy
    }

    private static func clamped(_ value: Double,
                                to range: ClosedRange<Double>,
                                fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// ReplayGain: the tag value and a safe gain factor.
enum ReplayGain {
    /// ReplayGain 2.0 reference: 89 dB SPL, equivalent to -18 LUFS.
    static let targetLoudnessDB: Double = -18

    /// Upper boost limit to keep quiet recordings from clipping.
    static let maxBoostDB: Double = 6
    static let minGainDB: Double = -24
    static let maxTotalGainDB: Double = 12

    /// Gain in dB for an EBU R128 integrated loudness.
    static func gainDB(forLoudness loudness: Double) -> Double {
        targetLoudnessDB - loudness
    }

    static func gainTagText(_ value: Double) -> String {
        String(format: "%+.2f dB", value)
    }

    static func peakTagText(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    /// "-7.23 dB" → -7.23. Accepts a comma and a plus sign.
    static func parseGain(_ value: String) -> Double? {
        let trimmed = value
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "dB", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
        return Double(trimmed)
    }

    static func parsePeak(_ value: String) -> Double? {
        Double(value.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespaces))
    }

    /// Final gain in dB for the selected ReplayGain mode, including the
    /// manual preamp and optional peak limiting. Album mode falls back to
    /// track values when the file has no album tags.
    static func effectiveDB(trackGainDB: Double?,
                            trackPeak: Double?,
                            albumGainDB: Double?,
                            albumPeak: Double?,
                            mode: ReplayGainMode,
                            settings: ReplayGainPlaybackSettings) -> Double {
        let settings = settings.sanitized()
        let selected = selectedValues(trackGainDB: trackGainDB,
                                      trackPeak: trackPeak,
                                      albumGainDB: albumGainDB,
                                      albumPeak: albumPeak,
                                      mode: mode)
        guard let gain = selected.gainDB, gain.isFinite else { return 0 }

        var db = min(max(gain, minGainDB), maxBoostDB)
        db += settings.preampDB

        if settings.preventClipping,
           let peak = selected.peak,
           peak.isFinite,
           peak > 0.0001 {
            let peakDBFS = 20 * log10(peak)
            db = min(db, settings.maxPeakDBFS - peakDBFS)
        }

        return min(db, maxTotalGainDB)
    }

    /// Playback overload used by callers that do not customize preamp/clipping.
    static func effectiveDB(trackGainDB: Double?,
                            trackPeak: Double?,
                            albumGainDB: Double?,
                            albumPeak: Double?,
                            mode: ReplayGainMode) -> Double {
        effectiveDB(trackGainDB: trackGainDB,
                    trackPeak: trackPeak,
                    albumGainDB: albumGainDB,
                    albumPeak: albumPeak,
                    mode: mode,
                    settings: ReplayGainPlaybackSettings())
    }

    /// Backward-compatible track-only overload.
    static func effectiveDB(trackGainDB: Double?, peak: Double?) -> Double {
        effectiveDB(trackGainDB: trackGainDB,
                    trackPeak: peak,
                    albumGainDB: nil,
                    albumPeak: nil,
                    mode: .track,
                    settings: ReplayGainPlaybackSettings())
    }

    private static func selectedValues(trackGainDB: Double?,
                                       trackPeak: Double?,
                                       albumGainDB: Double?,
                                       albumPeak: Double?,
                                       mode: ReplayGainMode) -> (gainDB: Double?, peak: Double?) {
        switch mode {
        case .track:
            return (trackGainDB, trackPeak)
        case .album:
            return (albumGainDB ?? trackGainDB,
                    albumPeak ?? trackPeak)
        }
    }

    /// Gain factor (for checks and display).
    static func factor(trackGainDB: Double?, peak: Double?) -> Float {
        Float(pow(10, effectiveDB(trackGainDB: trackGainDB, peak: peak) / 20))
    }

    static func text(_ gain: Double) -> String {
        L10n.format("%+.1f дБ", gain)
    }
}
