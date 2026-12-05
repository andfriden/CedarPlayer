import Foundation

/// ReplayGain tag values, independent of the file format.
struct ReplayGainTags: Equatable {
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

/// ReplayGain: the tag value and a safe gain factor.
enum ReplayGain {
    /// ReplayGain 2.0 reference: 89 dB SPL, equivalent to -18 LUFS.
    static let targetLoudnessDB: Double = -18

    /// Upper boost limit to keep quiet recordings from clipping.
    static let maxBoostDB: Double = 6
    static let minGainDB: Double = -24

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

    /// Final gain in dB for the selected ReplayGain mode. Album mode falls
    /// back to track values when the file has no album tags.
    static func effectiveDB(trackGainDB: Double?,
                            trackPeak: Double?,
                            albumGainDB: Double?,
                            albumPeak: Double?,
                            mode: ReplayGainMode) -> Double {
        switch mode {
        case .track:
            return effectiveDB(trackGainDB: trackGainDB, peak: trackPeak)
        case .album:
            return effectiveDB(trackGainDB: albumGainDB ?? trackGainDB,
                               peak: albumPeak ?? trackPeak)
        }
    }

    /// Final gain in dB taking the peak into account.
    static func effectiveDB(trackGainDB: Double?, peak: Double?) -> Double {
        guard let gain = trackGainDB, gain.isFinite else { return 0 }
        var db = min(max(gain, minGainDB), maxBoostDB)
        if let peak, peak > 0.0001 {
            db = min(db, 20 * log10(1 / peak))
        }
        return db
    }

    /// Gain factor (for checks and display).
    static func factor(trackGainDB: Double?, peak: Double?) -> Float {
        Float(pow(10, effectiveDB(trackGainDB: trackGainDB, peak: peak) / 20))
    }

    static func text(_ gain: Double) -> String {
        L10n.format("%+.1f дБ", gain)
    }
}
