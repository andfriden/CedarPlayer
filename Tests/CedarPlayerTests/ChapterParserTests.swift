import XCTest
@testable import CedarPlayer

final class ChapterParserTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testReadsNeroCHPLChapters() throws {
        var body = Data()
        body.append(be32(0))                                  // version + flags
        body.append(2)                                        // chapter count
        body.append(chapter("Intro", start100ns: 0))
        body.append(chapter("Main", start100ns: 60 * 10_000_000))
        let chpl = box("chpl", body)
        let udta = box("udta", chpl)
        let moov = box("moov", udta)
        let ftyp = box("ftyp", Data("isom".utf8))

        let url = directory.appendingPathComponent("book.m4b")
        try (ftyp + moov).write(to: url)

        let chapters = try XCTUnwrap(ChapterParser.readChapters(url: url))
        XCTAssertEqual(chapters.map(\.name), ["Intro", "Main"])
        XCTAssertEqual(chapters[0].start, 0, accuracy: 0.001)
        XCTAssertEqual(chapters[1].start, 60, accuracy: 0.001)
        XCTAssertEqual(chapters[0].end ?? -1, chapters[1].start, accuracy: 0.001)
        XCTAssertNil(chapters[1].end)
    }

    func testMissingCHPLReturnsNil() throws {
        let udta = box("udta", Data())
        let moov = box("moov", udta)
        let url = directory.appendingPathComponent("plain.m4a")
        try moov.write(to: url)

        XCTAssertNil(ChapterParser.readChapters(url: url))
    }

    func testTrackChaptersRoundTripThroughJSON() throws {
        var track = Track(url: URL(fileURLWithPath: "/tmp/chapters.m4b"))
        track.chapters = [TrackChapter(name: "Intro", start: 0),
                          TrackChapter(name: "Main", start: 60)]
        let data = try JSONEncoder().encode(track)
        let decoded = try JSONDecoder().decode(Track.self, from: data)
        XCTAssertEqual(decoded.chapters.map(\.name), ["Intro", "Main"])
        XCTAssertEqual(decoded.chapters[1].start, 60, accuracy: 0.001)
    }

    private func box(_ type: String, _ body: Data) -> Data {
        var data = Data()
        data.append(be32(UInt32(8 + body.count)))
        data.append(Data(type.utf8))
        data.append(body)
        return data
    }

    private func chapter(_ name: String, start100ns: UInt64) -> Data {
        var data = Data()
        data.append(UInt8(name.utf8.count))
        data.append(Data(name.utf8))
        data.append(be64(start100ns))
        return data
    }

    private func be32(_ value: UInt32) -> Data {
        Data([UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
              UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    private func be64(_ value: UInt64) -> Data {
        Data([UInt8((value >> 56) & 0xFF), UInt8((value >> 48) & 0xFF),
              UInt8((value >> 40) & 0xFF), UInt8((value >> 32) & 0xFF),
              UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF),
              UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }
}