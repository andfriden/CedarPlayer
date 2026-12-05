import XCTest
import AVFoundation
@testable import CedarPlayer

final class BookmarkModelTests: XCTestCase {
    func testTrackBookmarkRoundTripsThroughTrackJSON() throws {
        var track = Track(url: URL(fileURLWithPath: "/tmp/bookmark-test.flac"))
        track.duration = 180
        track.bookmarks = [
            TrackBookmark(name: "Intro", position: 12, endPosition: 24),
            TrackBookmark(name: "Solo", position: 95)
        ]

        let data = try JSONEncoder().encode(track)
        let decoded = try JSONDecoder().decode(Track.self, from: data)

        XCTAssertEqual(decoded.bookmarks.count, 2)
        XCTAssertEqual(decoded.bookmarks[0].name, "Intro")
        XCTAssertEqual(decoded.bookmarks[0].position, 12, accuracy: 0.0001)
        XCTAssertEqual(decoded.bookmarks[0].endPosition, 24)
        XCTAssertNil(decoded.bookmarks[1].endPosition)
    }
}

@MainActor
final class BookmarkLibraryTests: XCTestCase {
    func testAddRemoveRenameAndSortBookmarks() {
        var track = Track(url: URL(fileURLWithPath: "/tmp/bookmark-library.flac"))
        track.duration = 120
        let library = Library(testTracks: [track])

        library.addBookmark(to: track.id, name: "Later", position: 60)
        library.addBookmark(to: track.id, name: "Intro", position: 10, endPosition: 20)
        let withBoth = try? XCTUnwrap(library.tracks.first)
        XCTAssertEqual(withBoth?.bookmarks.map(\.name), ["Intro", "Later"])
        XCTAssertEqual(withBoth?.bookmarks.first?.endPosition, 20)

        let laterID = try! XCTUnwrap(withBoth?.bookmarks.last?.id)
        let renamed = library.renameBookmark(laterID, in: track.id, to: "Chorus")
        XCTAssertEqual(renamed?.bookmarks.last?.name, "Chorus")

        let introID = try! XCTUnwrap(renamed?.bookmarks.first?.id)
        let removed = library.removeBookmark(introID, from: track.id)
        XCTAssertEqual(removed?.bookmarks.map(\.name), ["Chorus"])
    }

    func testInvalidEndPositionIsDiscarded() {
        var track = Track(url: URL(fileURLWithPath: "/tmp/bookmark-end.flac"))
        track.duration = 60
        let library = Library(testTracks: [track])

        let updated = library.addBookmark(to: track.id,
                                          name: "Too short",
                                          position: 30,
                                          endPosition: 30.01)
        XCTAssertNil(updated?.bookmarks.first?.endPosition)
    }
}

@MainActor
final class PitchShiftTests: XCTestCase {
    func testPitchIsClampedAndPersisted() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "pitchCents")
        defaults.removeObject(forKey: "pitchCents")
        defer {
            if let previous {
                defaults.set(previous, forKey: "pitchCents")
            } else {
                defaults.removeObject(forKey: "pitchCents")
            }
        }

        let engine = PlayerEngine()
        engine.setPitchCents(3000)
        XCTAssertEqual(engine.pitchCents, 2400, accuracy: 0.001)

        engine.setPitchCents(-3000)
        XCTAssertEqual(engine.pitchCents, -2400, accuracy: 0.001)
        XCTAssertEqual(defaults.double(forKey: "pitchCents"), -2400, accuracy: 0.001)

        engine.setPitchCents(.nan)
        XCTAssertEqual(engine.pitchCents, 0, accuracy: 0.001)
    }
}

@MainActor
final class PlaybackLoopTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testCycleLoopMarkers() throws {
        let engine = PlayerEngine()
        let track = Track(url: try makeWave())
        engine.setQueue([track], startAt: 0, autoplay: false)

        engine.seek(to: 1.0)
        engine.cyclePlaybackLoop()
        XCTAssertEqual(engine.loopStart ?? -1, 1.0, accuracy: 0.001)
        XCTAssertNil(engine.loopEnd)

        engine.seek(to: 1.6)
        engine.cyclePlaybackLoop()
        XCTAssertEqual(engine.loopEnd ?? -1, 1.6, accuracy: 0.001)
        XCTAssertTrue(engine.hasPlaybackLoop)

        engine.cyclePlaybackLoop()
        XCTAssertNil(engine.loopStart)
        XCTAssertNil(engine.loopEnd)
        XCTAssertFalse(engine.hasPlaybackLoop)
    }

    func testRestoreBookmarkLoopAndClearOnTrackLoad() throws {
        let engine = PlayerEngine()
        let first = Track(url: try makeWave(named: "first.wav"))
        let second = Track(url: try makeWave(named: "second.wav"))
        engine.setQueue([first], startAt: 0, autoplay: false)

        engine.setPlaybackLoop(start: 0.5, end: 1.5)
        XCTAssertTrue(engine.hasPlaybackLoop)

        engine.load(second, autoplay: false)
        XCTAssertNil(engine.loopStart)
        XCTAssertNil(engine.loopEnd)
    }

    private func makeWave(named name: String = "loop.wav") throws -> URL {
        let url = directory.appendingPathComponent(name)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(44_100 * 3)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try file.write(from: buffer)
        return url
    }
}
