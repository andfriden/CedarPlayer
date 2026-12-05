import XCTest
import AVFoundation
@testable import CedarPlayer

final class ReplayGainTagWriterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testFLACPreservesUnknownCommentsAndRoundTripsAlbumGain() throws {
        let url = directory.appendingPathComponent("album.flac")
        try makeFLAC(comments: [
            "TITLE=Original",
            "CUSTOM_FIELD=keep-me",
            "REPLAYGAIN_TRACK_GAIN=-1.00 dB"
        ]).write(to: url)

        try TagWriter.writeReplayGain(
            ReplayGainTags(trackGainDB: -7.5, trackPeak: 0.9,
                           albumGainDB: -6.25, albumPeak: 0.95),
            to: url
        )

        let tags = TagReader.read(url: url)
        XCTAssertEqual(tags.title, "Original")
        XCTAssertEqual(tags.replayGainDB, -7.5)
        XCTAssertEqual(tags.replayGainPeak, 0.9)
        XCTAssertEqual(tags.replayGainAlbumDB, -6.25)
        XCTAssertEqual(tags.replayGainAlbumPeak, 0.95)

        let raw = try Data(contentsOf: url)
        XCTAssertTrue(String(data: raw, encoding: .isoLatin1)?.contains("CUSTOM_FIELD=keep-me") == true)
        XCTAssertFalse(String(data: raw, encoding: .isoLatin1)?.contains("REPLAYGAIN_TRACK_GAIN=-1.00 dB") == true)
    }

    func testNormalTagWriteKeepsExistingReplayGain() throws {
        let url = directory.appendingPathComponent("keep.flac")
        try makeFLAC(comments: [
            "TITLE=Before",
            "REPLAYGAIN_TRACK_GAIN=-4.00 dB",
            "REPLAYGAIN_TRACK_PEAK=0.800000"
        ]).write(to: url)

        try TagWriter.write(TagEdit(title: "After", artist: "", album: "",
                                    albumArtist: "", trackNumber: 0), to: url)

        let tags = TagReader.read(url: url)
        XCTAssertEqual(tags.title, "After")
        XCTAssertEqual(tags.replayGainDB, -4)
        XCTAssertEqual(tags.replayGainPeak, 0.8)
    }

    func testID3PreservesUnknownFramesAndReplacesReplayGain() throws {
        let url = directory.appendingPathComponent("track.mp3")
        try makeMP3().write(to: url)

        try TagWriter.writeReplayGain(
            ReplayGainTags(trackGainDB: -3.25, trackPeak: 0.8,
                           albumGainDB: -2.5, albumPeak: 0.85),
            to: url
        )

        let tags = TagReader.read(url: url)
        XCTAssertEqual(tags.title, "Original")
        XCTAssertEqual(tags.replayGainDB, -3.25)
        XCTAssertEqual(tags.replayGainPeak, 0.8)
        XCTAssertEqual(tags.replayGainAlbumDB, -2.5)
        XCTAssertEqual(tags.replayGainAlbumPeak, 0.85)

        let raw = try Data(contentsOf: url)
        XCTAssertTrue(String(data: raw, encoding: .isoLatin1)?.contains("CUSTOM") == true)
    }

    private func makeFLAC(comments: [String]) -> Data {
        var commentBody = Data()
        let vendor = Data("test".utf8)
        commentBody.append(le32(UInt32(vendor.count)))
        commentBody.append(vendor)
        commentBody.append(le32(UInt32(comments.count)))
        for comment in comments {
            let bytes = Data(comment.utf8)
            commentBody.append(le32(UInt32(bytes.count)))
            commentBody.append(bytes)
        }

        var file = Data("fLaC".utf8)
        file.append(contentsOf: [0x00, 0x00, 0x00, 0x22])
        file.append(Data(count: 34))
        file.append(0x84)
        file.append(contentsOf: [UInt8((commentBody.count >> 16) & 0xFF),
                                 UInt8((commentBody.count >> 8) & 0xFF),
                                 UInt8(commentBody.count & 0xFF)])
        file.append(commentBody)
        file.append(Data(repeating: 0x55, count: 256))
        return file
    }

    private func makeMP3() -> Data {
        func frame(_ id: String, _ body: Data) -> Data {
            var data = Data(id.utf8)
            data.append(contentsOf: [UInt8((body.count >> 24) & 0xFF),
                                     UInt8((body.count >> 16) & 0xFF),
                                     UInt8((body.count >> 8) & 0xFF),
                                     UInt8(body.count & 0xFF)])
            data.append(contentsOf: [0, 0])
            data.append(body)
            return data
        }
        func text(_ value: String) -> Data {
            Data([0x03]) + Data(value.utf8)
        }
        func txxx(_ description: String, _ value: String) -> Data {
            Data([0x03]) + Data(description.utf8) + Data([0]) + Data(value.utf8)
        }

        var frames = Data()
        frames.append(frame("TIT2", text("Original")))
        frames.append(frame("TXXX", txxx("CUSTOM", "keep-me")))
        frames.append(frame("TXXX", txxx("REPLAYGAIN_TRACK_GAIN", "-1.00 dB")))

        var file = Data("ID3".utf8)
        file.append(contentsOf: [3, 0, 0])
        file.append(syncSafe(frames.count))
        file.append(frames)
        file.append(Data(repeating: 0x33, count: 128))
        return file
    }

    private func le32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
              UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }

    private func syncSafe(_ value: Int) -> Data {
        Data([UInt8((value >> 21) & 0x7F), UInt8((value >> 14) & 0x7F),
              UInt8((value >> 7) & 0x7F), UInt8(value & 0x7F)])
    }
}

final class ReplayGainScannerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    func testScansTrackAndWritesValuesToLibraryModel() async throws {
        let url = try makeWave(named: "one.wav", amplitude: 0.1)
        var track = Track(url: url)
        track.title = "One"
        track.album = "Album"
        track.albumArtist = "Artist"

        let scanner = makeScanner()
        let output = await scanner.scan(tracks: [track], mode: .track, writeTags: false)

        let values = try XCTUnwrap(output.values[track.id],
                                   "errors=\(output.errors) completed=\(scanner.completed)")
        XCTAssertEqual(try XCTUnwrap(values.trackGainDB), 2.7, accuracy: 1.0)
        XCTAssertEqual(try XCTUnwrap(values.trackPeak), 0.1, accuracy: 0.001)
        XCTAssertNil(values.albumGainDB)
        XCTAssertTrue(output.errors.isEmpty)
        XCTAssertFalse(scanner.isScanning)
        XCTAssertEqual(scanner.completed, 1)
    }

    @MainActor
    func testWriteTagsReportsUnsupportedFormatsWithoutLosingValues() async throws {
        let url = try makeWave(named: "unsupported.wav", amplitude: 0.1)
        var track = Track(url: url)
        track.title = "Unsupported"

        let scanner = makeScanner()
        let output = await scanner.scan(tracks: [track], mode: .track, writeTags: true)

        XCTAssertNotNil(output.values[track.id]?.trackGainDB)
        XCTAssertTrue(output.errors.contains { $0.contains("формат") })
        XCTAssertEqual(scanner.errors, output.errors)
    }

    @MainActor
    func testAlbumModeUsesOneGainForAllTracks() async throws {
        let loudURL = try makeWave(named: "loud.wav", amplitude: 0.2)
        let quietURL = try makeWave(named: "quiet.wav", amplitude: 0.1)
        var loud = Track(url: loudURL)
        loud.title = "Loud"
        loud.album = "Same"
        var quiet = Track(url: quietURL)
        quiet.title = "Quiet"
        quiet.album = "Same"

        let scanner = makeScanner()
        let output = await scanner.scan(tracks: [loud, quiet], mode: .album, writeTags: false)

        let loudValues = try XCTUnwrap(output.values[loud.id], "errors=\(output.errors)")
        let quietValues = try XCTUnwrap(output.values[quiet.id], "errors=\(output.errors)")
        XCTAssertNotNil(loudValues.albumGainDB)
        XCTAssertEqual(loudValues.albumGainDB, quietValues.albumGainDB)
        XCTAssertNotEqual(loudValues.trackGainDB, quietValues.trackGainDB)
        XCTAssertEqual(try XCTUnwrap(loudValues.albumPeak), 0.2, accuracy: 0.001)
    }

    @MainActor
    func testCacheHitSurvivesContentChangeWithSameKey() async throws {
        let url = try makeWave(named: "cached.wav", amplitude: 0.1)
        var track = Track(url: url)
        track.title = "Cached"

        let first = await makeScanner().scan(tracks: [track], mode: .track, writeTags: false)
        let expected = try XCTUnwrap(first.values[track.id])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let modified = try XCTUnwrap(attributes[.modificationDate] as? Date)
        let bytes = try Data(contentsOf: url)

        // Same size and mtime, but no longer valid audio: a cache miss would
        // fail to decode or measure it.
        try Data(count: bytes.count).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified],
                                              ofItemAtPath: url.path)

        let second = await makeScanner().scan(tracks: [track], mode: .track, writeTags: false)
        let actual = try XCTUnwrap(second.values[track.id], "errors=\(second.errors)")
        XCTAssertEqual(actual.trackGainDB, expected.trackGainDB)
        XCTAssertEqual(actual.trackPeak, expected.trackPeak)
        XCTAssertTrue(second.errors.isEmpty)
    }

    @MainActor
    func testAlbumCacheHitSurvivesContentChange() async throws {
        let loudURL = try makeWave(named: "cache-loud.wav", amplitude: 0.2)
        let quietURL = try makeWave(named: "cache-quiet.wav", amplitude: 0.1)
        var loud = Track(url: loudURL)
        loud.title = "Loud"
        loud.album = "Cached Album"
        var quiet = Track(url: quietURL)
        quiet.title = "Quiet"
        quiet.album = "Cached Album"

        let first = await makeScanner().scan(tracks: [loud, quiet], mode: .album, writeTags: false)
        let expectedLoud = try XCTUnwrap(first.values[loud.id])
        let expectedQuiet = try XCTUnwrap(first.values[quiet.id])

        for url in [loudURL, quietURL] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let modified = try XCTUnwrap(attributes[.modificationDate] as? Date)
            let bytes = try Data(contentsOf: url)
            try Data(count: bytes.count).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified],
                                                  ofItemAtPath: url.path)
        }

        let second = await makeScanner().scan(tracks: [loud, quiet], mode: .album, writeTags: false)
        XCTAssertEqual(second.values[loud.id]?.albumGainDB, expectedLoud.albumGainDB)
        XCTAssertEqual(second.values[quiet.id]?.albumGainDB, expectedQuiet.albumGainDB)
        XCTAssertEqual(second.values[loud.id]?.trackGainDB, expectedLoud.trackGainDB)
        XCTAssertTrue(second.errors.isEmpty)
    }

    @MainActor
    func testCacheInvalidatedWhenModificationDateChanges() async throws {
        let url = try makeWave(named: "changed.wav", amplitude: 0.1)
        var track = Track(url: url)
        track.title = "Changed"

        let first = await makeScanner().scan(tracks: [track], mode: .track, writeTags: false)
        XCTAssertNotNil(first.values[track.id])

        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(10)],
            ofItemAtPath: url.path
        )
        try FileManager.default.removeItem(at: url)

        let second = await makeScanner().scan(tracks: [track], mode: .track, writeTags: false)
        XCTAssertNil(second.values[track.id])
        XCTAssertTrue(second.errors.contains { $0.contains("не найден") })
    }

    @MainActor
    func testCorruptCacheIsIgnored() async throws {
        let url = try makeWave(named: "corrupt-cache.wav", amplitude: 0.1)
        var track = Track(url: url)
        track.title = "Corrupt Cache"
        try Data("not json".utf8).write(to: directory.appendingPathComponent("replaygain-cache.json"))

        let output = await makeScanner().scan(tracks: [track], mode: .track, writeTags: false)
        XCTAssertNotNil(output.values[track.id]?.trackGainDB)
    }

    @MainActor
    private func makeScanner() -> ReplayGainScanner {
        ReplayGainScanner(cacheURL: directory.appendingPathComponent("replaygain-cache.json"))
    }

    private func makeWave(named name: String, amplitude: Float) throws -> URL {
        let url = directory.appendingPathComponent(name)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(48_000 * 4)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let data = try XCTUnwrap(buffer.floatChannelData)
        let omega = 2 * Double.pi * 1_000 / 48_000
        for frame in 0..<Int(frames) {
            let value = Float(sin(omega * Double(frame))) * amplitude
            data[0][frame] = value
            data[1][frame] = value
        }
        try file.write(from: buffer)
        return url
    }
}
