import XCTest
@testable import CedarPlayer

final class MusicBrainzTests: XCTestCase {
    func testQueryUsesAlbumAndArtistFields() {
        XCTAssertEqual(MusicBrainzService.query(artist: "Miles Davis", album: "Kind of Blue"),
                       "release:\"Kind of Blue\" AND artist:\"Miles Davis\"")
        XCTAssertEqual(MusicBrainzService.query(artist: "", album: "Kind of Blue"),
                       "release:\"Kind of Blue\"")
        XCTAssertEqual(MusicBrainzService.query(artist: "A\"B", album: "X\\Y"),
                       "release:\"X\\\\Y\" AND artist:\"A\\\"B\"")
    }

    func testQueryFallsBackToTrackTitle() {
        XCTAssertEqual(MusicBrainzService.query(artist: "", album: "", fallbackTitle: "So What"),
                       "release:\"So What\"")
        XCTAssertEqual(MusicBrainzService.query(artist: "", album: ""), "")
    }

    func testMatcherPairsByTrackNumberWhenOrderDiffers() {
        let first = makeTrack(title: "So What", track: 1, duration: 545)
        let second = makeTrack(title: "Freddie Freeloader", track: 2, duration: 586)
        let remote = [
            makeRemote(title: "Freddie Freeloader", number: 2, length: 586),
            makeRemote(title: "So What", number: 1, length: 545)
        ]

        let matches = MusicBrainzMatcher.matches(localTracks: [first, second], remoteTracks: remote)
        XCTAssertEqual(matches[0].remote?.title, "So What")
        XCTAssertEqual(matches[1].remote?.title, "Freddie Freeloader")
    }

    func testMatcherFallsBackToNormalizedTitle() {
        let local = makeTrack(title: "Bésame Mucho", track: 0, duration: 200)
        let remote = [makeRemote(title: "Besame Mucho", number: 7, length: 201)]

        let matches = MusicBrainzMatcher.matches(localTracks: [local], remoteTracks: remote)
        XCTAssertEqual(matches.first?.remote?.title, "Besame Mucho")
    }

    func testMatcherFallsBackToDuration() {
        let local = makeTrack(title: "Untitled", track: 0, duration: 180.2)
        let remote = [makeRemote(title: "Different Title", number: 4, length: 180.6)]

        let matches = MusicBrainzMatcher.matches(localTracks: [local], remoteTracks: remote)
        XCTAssertEqual(matches.first?.remote?.title, "Different Title")
    }

    func testMatcherLeavesUnmatchedTrackEmpty() {
        let local = makeTrack(title: "Unknown", track: 9, duration: 30)
        let matches = MusicBrainzMatcher.matches(localTracks: [local], remoteTracks: [])
        XCTAssertNil(matches.first?.remote)
    }

    func testReleaseYearAndDetails() {
        let release = MusicBrainzRelease(id: "id", title: "Album", artist: "Artist",
                                         date: "2013-05-17", country: "US",
                                         status: "Official", trackCount: 13, score: 100)
        XCTAssertEqual(release.year, "2013")
        XCTAssertTrue(release.detailsText.contains("2013"))
        XCTAssertTrue(release.detailsText.contains("13"))
    }

    func testDecodesSearchResponse() throws {
        let json = """
        {"releases":[{"id":"abc","title":"Kind of Blue","date":"1959-08-17",
          "country":"US","status":"Official","score":100,"track-count":5,
          "artist-credit":[{"name":"Miles Davis","joinphrase":""}]}]}
        """
        let releases = try MusicBrainzService.decodeSearch(Data(json.utf8))
        XCTAssertEqual(releases.count, 1)
        XCTAssertEqual(releases[0].id, "abc")
        XCTAssertEqual(releases[0].title, "Kind of Blue")
        XCTAssertEqual(releases[0].artist, "Miles Davis")
        XCTAssertEqual(releases[0].trackCount, 5)
        XCTAssertEqual(releases[0].year, "1959")
    }

    func testDecodesReleaseDetailAndTrackNumbers() throws {
        let json = """
        {"id":"abc","title":"Kind of Blue","date":"1959-08-17","country":"US",
         "status":"Official","artist-credit":[{"name":"Miles Davis","joinphrase":""}],
         "media":[{"position":1,"tracks":[
           {"id":"t1","number":"1","title":"So What","length":545000,
            "artist-credit":[{"name":"Miles Davis","joinphrase":""}]},
           {"id":"t2","number":"2","title":"Freddie Freeloader","length":586000}
         ]}]}
        """
        let detail = try MusicBrainzService.decodeRelease(Data(json.utf8), fallbackID: "abc")
        XCTAssertEqual(detail.title, "Kind of Blue")
        XCTAssertEqual(detail.artist, "Miles Davis")
        XCTAssertEqual(detail.tracks.count, 2)
        XCTAssertEqual(detail.tracks[0].number, 1)
        XCTAssertEqual(detail.tracks[0].disc, 1)
        XCTAssertEqual(detail.tracks[0].length ?? 0, 545, accuracy: 0.001)
        XCTAssertEqual(detail.tracks[1].artist, "Miles Davis")
    }

    private func makeTrack(title: String, track: Int, duration: TimeInterval) -> Track {
        var value = Track(url: URL(fileURLWithPath: "/tmp/\(UUID().uuidString).flac"))
        value.title = title
        value.trackNumber = track
        value.duration = duration
        return value
    }

    private func makeRemote(title: String, number: Int, length: TimeInterval) -> MusicBrainzTrack {
        MusicBrainzTrack(id: UUID().uuidString,
                         title: title,
                         artist: "Artist",
                         number: number,
                         disc: 1,
                         length: length)
    }
}

@MainActor
final class MusicBrainzLibraryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testApplyWritesTagsAndUpdatesLibrary() throws {
        let url = try makeFLAC()
        var track = Track(url: url)
        track.title = "Old Title"
        track.genre = "Jazz"
        track.composer = "Miles Davis"
        let library = Library(testTracks: [track])

        let metadata = MusicBrainzMetadata(title: "So What",
                                           artist: "Miles Davis",
                                           album: "Kind of Blue",
                                           albumArtist: "Miles Davis",
                                           year: "1959",
                                           trackNumber: 1,
                                           discNumber: 1)
        let result = library.applyMusicBrainz([track.id: metadata], cover: nil, writeTags: true)

        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(result.tagFailures, 0)
        let updated = try XCTUnwrap(library.track(with: track.id))
        XCTAssertEqual(updated.title, "So What")
        XCTAssertEqual(updated.album, "Kind of Blue")
        XCTAssertEqual(updated.year, "1959")
        XCTAssertEqual(updated.discNumber, 1)
        XCTAssertEqual(updated.genre, "Jazz")
        XCTAssertEqual(updated.composer, "Miles Davis")

        let tags = TagReader.read(url: url)
        XCTAssertEqual(tags.title, "So What")
        XCTAssertEqual(tags.artist, "Miles Davis")
        XCTAssertEqual(tags.album, "Kind of Blue")
        XCTAssertEqual(tags.trackNumber, 1)
        XCTAssertEqual(tags.genre, "Jazz")
        XCTAssertEqual(tags.composer, "Miles Davis")
    }

    func testApplyToMissingFileStillUpdatesLibrary() throws {
        let track = Track(url: directory.appendingPathComponent("missing.flac"))
        let library = Library(testTracks: [track])
        let metadata = MusicBrainzMetadata(title: "Title", artist: "Artist", album: "Album",
                                           albumArtist: "Artist", year: "2000",
                                           trackNumber: 1, discNumber: 1)
        let result = library.applyMusicBrainz([track.id: metadata], cover: nil, writeTags: true)
        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(library.track(with: track.id)?.title, "Title")
    }

    private func makeFLAC() throws -> URL {
        var file = Data("fLaC".utf8)
        file.append(contentsOf: [0x00, 0x00, 0x00, 0x22])
        file.append(Data(count: 34))

        let vendor = Data("test".utf8)
        var comment = Data()
        comment.append(littleEndian(UInt32(vendor.count)))
        comment.append(vendor)
        comment.append(littleEndian(0))
        file.append(0x84)
        file.append(contentsOf: [0x00, 0x00, UInt8(comment.count)])
        file.append(comment)
        file.append(contentsOf: [0x11, 0x22, 0x33])

        let url = directory.appendingPathComponent("musicbrainz.flac")
        try file.write(to: url)
        return url
    }

    private func littleEndian(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF),
              UInt8((value >> 8) & 0xFF),
              UInt8((value >> 16) & 0xFF),
              UInt8((value >> 24) & 0xFF)])
    }
}
