import XCTest
import AVFoundation
@testable import CedarPlayer

final class ReplayGainMathTests: XCTestCase {
    func testParsesGainStrings() {
        XCTAssertEqual(ReplayGain.parseGain("-7.23 dB"), -7.23)
        XCTAssertEqual(ReplayGain.parseGain("+3.0 dB"), 3.0)
        XCTAssertEqual(ReplayGain.parseGain(" -1,5 dB "), -1.5)
        XCTAssertNil(ReplayGain.parseGain("громко"))
    }

    func testEffectiveGainIsClampedAndPeakLimited() {
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: -7.5, peak: nil), -7.5, accuracy: 0.001)
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: 20, peak: nil), ReplayGain.maxBoostDB, accuracy: 0.001)
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: -100, peak: nil), ReplayGain.minGainDB, accuracy: 0.001)
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: nil, peak: 0.9), 0, accuracy: 0.001)
        // A peak of 0.5 allows at most +6 dB; a peak of 0.9 at most +0.9 dB.
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: 6, peak: 0.9), 20 * log10(1 / 0.9), accuracy: 0.001)
    }

    func testAlbumModeUsesAlbumValuesAndFallsBackToTrack() {
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: -1, trackPeak: 0.9,
                                              albumGainDB: -3, albumPeak: 0.9,
                                              mode: .track),
                       -1, accuracy: 0.001)
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: -1, trackPeak: 0.9,
                                              albumGainDB: -3, albumPeak: 0.9,
                                              mode: .album),
                       -3, accuracy: 0.001)
        // Album peak limits the album boost.
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: -1, trackPeak: 0.9,
                                              albumGainDB: 3, albumPeak: 0.8,
                                              mode: .album),
                       20 * log10(1 / 0.8), accuracy: 0.001)
        // No album tags: fall back to the track values.
        XCTAssertEqual(ReplayGain.effectiveDB(trackGainDB: -1, trackPeak: 0.9,
                                              albumGainDB: nil, albumPeak: nil,
                                              mode: .album),
                       -1, accuracy: 0.001)
    }

    func testFactor() {
        XCTAssertEqual(Double(ReplayGain.factor(trackGainDB: nil, peak: nil)), 1, accuracy: 0.0001)
        XCTAssertEqual(Double(ReplayGain.factor(trackGainDB: -6.02, peak: nil)), 0.5, accuracy: 0.005)
    }
}

final class ReplayGainEffectiveGainTests: XCTestCase {
    private let noPreamp = ReplayGainPlaybackSettings()

    func testPeakLimitAtZeroDBFS() {
        let peak = 0.8
        let allowed = -20 * log10(peak) // 0 dBFS ceiling minus peak level.
        let gain = ReplayGain.effectiveDB(trackGainDB: 6,
                                          trackPeak: peak,
                                          albumGainDB: nil,
                                          albumPeak: nil,
                                          mode: .track,
                                          settings: noPreamp)
        XCTAssertEqual(gain, allowed, accuracy: 0.0001)
    }

    func testPeakLimitAtMinusOneDBFS() {
        let peak = 0.8
        let allowed = -1 - 20 * log10(peak)
        let settings = ReplayGainPlaybackSettings(maxPeakDBFS: -1)
        let gain = ReplayGain.effectiveDB(trackGainDB: 6,
                                          trackPeak: peak,
                                          albumGainDB: nil,
                                          albumPeak: nil,
                                          mode: .track,
                                          settings: settings)
        XCTAssertEqual(gain, allowed, accuracy: 0.0001)
    }

    func testPreampIsAppliedBeforePeakLimit() {
        let settings = ReplayGainPlaybackSettings(preampDB: 3)
        let gain = ReplayGain.effectiveDB(trackGainDB: -6,
                                          trackPeak: 0.8,
                                          albumGainDB: nil,
                                          albumPeak: nil,
                                          mode: .track,
                                          settings: settings)
        XCTAssertEqual(gain, -3, accuracy: 0.0001)
    }

    func testPeakLimitWinsOverPreamp() {
        let settings = ReplayGainPlaybackSettings(preampDB: 3)
        let gain = ReplayGain.effectiveDB(trackGainDB: 6,
                                          trackPeak: 0.8,
                                          albumGainDB: nil,
                                          albumPeak: nil,
                                          mode: .track,
                                          settings: settings)
        XCTAssertEqual(gain, -20 * log10(0.8), accuracy: 0.0001)
    }

    func testAlbumPeakIsUsedInAlbumMode() {
        let gain = ReplayGain.effectiveDB(trackGainDB: 0,
                                          trackPeak: 0.95,
                                          albumGainDB: 6,
                                          albumPeak: 0.8,
                                          mode: .album,
                                          settings: noPreamp)
        XCTAssertEqual(gain, -20 * log10(0.8), accuracy: 0.0001)
    }

    func testClippingProtectionCanBeDisabled() {
        let settings = ReplayGainPlaybackSettings(preampDB: 3,
                                                  preventClipping: false)
        let gain = ReplayGain.effectiveDB(trackGainDB: 6,
                                          trackPeak: 0.8,
                                          albumGainDB: nil,
                                          albumPeak: nil,
                                          mode: .track,
                                          settings: settings)
        XCTAssertEqual(gain, 9, accuracy: 0.0001)
    }

    func testFinalGainIsCapped() {
        let settings = ReplayGainPlaybackSettings(preampDB: 12,
                                                  preventClipping: false)
        let gain = ReplayGain.effectiveDB(trackGainDB: 6,
                                          trackPeak: nil,
                                          albumGainDB: nil,
                                          albumPeak: nil,
                                          mode: .track,
                                          settings: settings)
        XCTAssertEqual(gain, ReplayGain.maxTotalGainDB, accuracy: 0.0001)
    }

    func testNonFinitePeakDoesNotProduceInfinity() {
        let gain = ReplayGain.effectiveDB(trackGainDB: 6,
                                          trackPeak: .infinity,
                                          albumGainDB: nil,
                                          albumPeak: nil,
                                          mode: .track,
                                          settings: noPreamp)
        XCTAssertEqual(gain, 6, accuracy: 0.0001)
    }
}

final class ReplayGainPlaybackSettingsTests: XCTestCase {
    func testDefaults() {
        let settings = ReplayGainPlaybackSettings()
        XCTAssertEqual(settings.preampDB, 0)
        XCTAssertTrue(settings.preventClipping)
        XCTAssertEqual(settings.maxPeakDBFS, 0)
    }

    func testPreampBoundsAreInclusiveAndClamped() {
        let cases: [(Double, Double)] = [
            (-100, -12),
            (-12, -12),
            (-0.1, -0.1),
            (0, 0),
            (12, 12),
            (100, 12)
        ]
        for (input, expected) in cases {
            let settings = ReplayGainPlaybackSettings(preampDB: input)
            XCTAssertEqual(settings.sanitized().preampDB, expected, accuracy: 0.0001,
                           "preamp \(input)")
        }
    }

    func testNonFiniteValuesFallBackToDefaults() {
        for value in [Double.nan, .infinity, -.infinity] {
            let settings = ReplayGainPlaybackSettings(preampDB: value,
                                                      maxPeakDBFS: value)
            let sanitized = settings.sanitized()
            XCTAssertEqual(sanitized.preampDB, 0, accuracy: 0.0001)
            XCTAssertEqual(sanitized.maxPeakDBFS, 0, accuracy: 0.0001)
        }
    }

    func testMaxPeakBoundsAndClippingFlag() {
        XCTAssertEqual(ReplayGainPlaybackSettings(maxPeakDBFS: -100).sanitized().maxPeakDBFS,
                       -6, accuracy: 0.0001)
        XCTAssertEqual(ReplayGainPlaybackSettings(maxPeakDBFS: 100).sanitized().maxPeakDBFS,
                       0, accuracy: 0.0001)
        XCTAssertFalse(ReplayGainPlaybackSettings(preventClipping: false)
            .sanitized().preventClipping)
    }

    func testSanitizedDoesNotMutateOriginal() {
        let original = ReplayGainPlaybackSettings(preampDB: 40, maxPeakDBFS: 8)
        let sanitized = original.sanitized()
        XCTAssertEqual(original.preampDB, 40)
        XCTAssertEqual(original.maxPeakDBFS, 8)
        XCTAssertEqual(sanitized.preampDB, 12)
        XCTAssertEqual(sanitized.maxPeakDBFS, 0)
    }

    func testSettingsAndTagsRoundTripThroughJSON() throws {
        let settings = ReplayGainPlaybackSettings(preampDB: -3.5,
                                                  preventClipping: false,
                                                  maxPeakDBFS: -1)
        let decodedSettings = try JSONDecoder().decode(
            ReplayGainPlaybackSettings.self,
            from: JSONEncoder().encode(settings)
        )
        XCTAssertEqual(decodedSettings, settings)

        let tags = ReplayGainTags(trackGainDB: -7.25,
                                  trackPeak: 0.91,
                                  albumGainDB: -6.5,
                                  albumPeak: 0.95)
        let decodedTags = try JSONDecoder().decode(
            ReplayGainTags.self,
            from: JSONEncoder().encode(tags)
        )
        XCTAssertEqual(decodedTags, tags)
    }
}

@MainActor
final class PlayerEngineReplayGainSettingsTests: XCTestCase {
    func testSettersClampAndPersistSettings() throws {
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: "replayGainSettings")
        defaults.removeObject(forKey: "replayGainSettings")
        defer {
            if let previous {
                defaults.set(previous, forKey: "replayGainSettings")
            } else {
                defaults.removeObject(forKey: "replayGainSettings")
            }
        }

        let engine = PlayerEngine()
        engine.setReplayGainPreamp(100)
        engine.setReplayGainClippingProtection(false)
        engine.setReplayGainMaxPeak(-100)

        XCTAssertEqual(engine.replayGainSettings.preampDB, 12, accuracy: 0.0001)
        XCTAssertFalse(engine.replayGainSettings.preventClipping)
        XCTAssertEqual(engine.replayGainSettings.maxPeakDBFS, -6, accuracy: 0.0001)

        let data = try XCTUnwrap(defaults.data(forKey: "replayGainSettings"))
        let persisted = try JSONDecoder().decode(ReplayGainPlaybackSettings.self, from: data)
        XCTAssertEqual(persisted, engine.replayGainSettings)
    }
}

final class ReplayGainTagTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testReadsFLACReplayGainComments() throws {
        let comments = ["REPLAYGAIN_TRACK_GAIN=-7.50 dB", "REPLAYGAIN_TRACK_PEAK=0.987"]
        var body = Data()
        let vendor = Data("test".utf8)
        body.append(le32(UInt32(vendor.count)))
        body.append(vendor)
        body.append(le32(UInt32(comments.count)))
        for comment in comments {
            let bytes = Data(comment.utf8)
            body.append(le32(UInt32(bytes.count)))
            body.append(bytes)
        }

        var file = Data("fLaC".utf8)
        file.append(contentsOf: [0x00, 0x00, 0x00, 0x22])
        file.append(Data(count: 34))
        file.append(0x84)
        file.append(contentsOf: [UInt8((body.count >> 16) & 0xFF), UInt8((body.count >> 8) & 0xFF), UInt8(body.count & 0xFF)])
        file.append(body)

        let url = directory.appendingPathComponent("rg.flac")
        try file.write(to: url)

        let tags = TagReader.read(url: url)
        XCTAssertEqual(tags.replayGainDB, -7.5)
        XCTAssertEqual(tags.replayGainPeak, 0.987)
    }

    func testReadsID3ReplayGainTXXX() throws {
        var frames = Data()
        func txxx(_ description: String, _ value: String) {
            var payload = Data([0x00])
            payload.append(Data(description.utf8))
            payload.append(0)
            payload.append(Data(value.utf8))
            frames.append(Data("TXXX".utf8))
            frames.append(bigEndian(UInt32(payload.count)))
            frames.append(contentsOf: [0, 0])
            frames.append(payload)
        }
        txxx("REPLAYGAIN_TRACK_GAIN", "-3.25 dB")
        txxx("REPLAYGAIN_TRACK_PEAK", "0.8")

        var file = Data("ID3".utf8)
        file.append(contentsOf: [3, 0, 0])
        file.append(syncSafe(frames.count))
        file.append(frames)
        file.append(contentsOf: [0xFF, 0xFB, 0x90, 0x00])
        file.append(Data(count: 32))

        let url = directory.appendingPathComponent("rg.mp3")
        try file.write(to: url)

        let tags = TagReader.read(url: url)
        XCTAssertEqual(tags.replayGainDB, -3.25)
        XCTAssertEqual(tags.replayGainPeak, 0.8)
    }

    private func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private func bigEndian(_ value: UInt32) -> Data {
        Data([UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    private func syncSafe(_ value: Int) -> Data {
        Data([UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F), UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)])
    }
}

final class ArtworkCacheTests: XCTestCase {
    func testDeduplicatesAndPrunes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ArtworkCache(directory: directory)

        let image = Data([1, 2, 3, 4, 5])
        let first = try XCTUnwrap(cache.store(image))
        let second = try XCTUnwrap(cache.store(image))
        XCTAssertEqual(first, second)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)

        let other = try XCTUnwrap(cache.store(Data([9, 9, 9])))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 2)

        cache.prune(keeping: [other])
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(remaining, [other])
        XCTAssertNil(cache.data(for: first))
        XCTAssertEqual(cache.data(for: other), Data([9, 9, 9]))
    }
}

final class LibraryPlaylistTests: XCTestCase {
    @MainActor
    func testImportGoesIntoSelectedPlaylistAndAddIgnoresSearch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("CEDAR_LIBRARY_DIR", directory.path, 1)
        defer {
            unsetenv("CEDAR_LIBRARY_DIR")
            try? FileManager.default.removeItem(at: directory)
        }

        let wavURL = directory.appendingPathComponent("tone.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        do {
            let file = try AVAudioFile(forWriting: wavURL, settings: format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4410))
            buffer.frameLength = 4410
            try file.write(from: buffer)
        }

        let library = Library()
        let playlist = library.createPlaylist(named: "Избранное")
        let imported = await library.importFiles([wavURL], into: playlist.id)
        XCTAssertEqual(imported.count, 1)
        XCTAssertEqual(library.playlists.first { $0.id == playlist.id }?.trackIDs.count, 1)

        // Adding a selection must not depend on the search field.
        library.searchText = "ничего-не-найдётся"
        let second = library.createPlaylist(named: "Второй")
        library.add(Set(library.tracks.map(\.id)), to: second.id)
        XCTAssertEqual(library.playlists.first { $0.id == second.id }?.trackIDs.count, 1)

        // Removal can be undone in one action.
        library.searchText = ""
        let removedID = try XCTUnwrap(library.tracks.first?.id)
        library.remove([removedID])
        XCTAssertEqual(library.tracks.count, 0)
        XCTAssertTrue(library.canUndoRemove)
        library.undoRemove()
        XCTAssertEqual(library.tracks.count, 1)
        XCTAssertFalse(library.canUndoRemove)
    }
}
