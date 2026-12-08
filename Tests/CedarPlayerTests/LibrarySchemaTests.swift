import XCTest
@testable import CedarPlayer

/// Guards the on-disk library schema: `Store` is written by the app, while
/// `LibraryFile` is decoded by `--doctor`. They must stay interchangeable.
final class LibrarySchemaTests: XCTestCase {

    private func sampleStore() -> Library.Store {
        var track = Track(url: URL(fileURLWithPath: "/tmp/schema-track.flac"))
        track.title = "Title"
        track.artist = "Artist"
        track.album = "Album"
        track.rating = 4
        track.artworkID = "artwork-key"

        var playlist = Playlist(name: "Playlist")
        playlist.trackIDs = [track.id]

        let station = RadioStation(name: "Station", urlString: "https://example.com/stream")
        let collection = SmartCollection(name: "Favorites", minimumRating: 4)

        return Library.Store(tracks: [track],
                             playlists: [playlist],
                             stations: [station],
                             watchFolders: ["/tmp/music"],
                             smartCollections: [collection])
    }

    func testStoreRoundTripsThroughLibraryFile() throws {
        let store = sampleStore()
        let data = try JSONEncoder().encode(store)
        let file = try JSONDecoder().decode(Library.LibraryFile.self, from: data)

        XCTAssertEqual(file.tracks.map(\.id), store.tracks.map(\.id))
        XCTAssertEqual(file.tracks.first?.title, "Title")
        XCTAssertEqual(file.tracks.first?.artworkID, "artwork-key")
        XCTAssertEqual(file.playlists?.map(\.id), store.playlists.map(\.id))
        XCTAssertEqual(file.playlists?.first?.trackIDs, store.playlists.first?.trackIDs)
        XCTAssertEqual(file.stations?.map(\.id), (store.stations ?? []).map(\.id))
        XCTAssertEqual(file.watchFolders, store.watchFolders)
        XCTAssertEqual(file.smartCollections?.map(\.id), (store.smartCollections ?? []).map(\.id))

        // Reverse direction: LibraryFile -> Store keeps the same data.
        let reencoded = try JSONEncoder().encode(file)
        let decoded = try JSONDecoder().decode(Library.Store.self, from: reencoded)
        XCTAssertEqual(decoded.tracks.map(\.id), store.tracks.map(\.id))
        XCTAssertEqual(decoded.playlists.map(\.id), store.playlists.map(\.id))
        XCTAssertEqual(decoded.watchFolders, store.watchFolders)
    }

    /// A field added to one type but not the other shows up as a key mismatch.
    func testStoreAndLibraryFileUseTheSameKeys() throws {
        let store = sampleStore()
        let storeData = try JSONEncoder().encode(store)
        let file = try JSONDecoder().decode(Library.LibraryFile.self, from: storeData)
        let fileData = try JSONEncoder().encode(file)

        let storeObject = try XCTUnwrap(JSONSerialization.jsonObject(with: storeData) as? [String: Any])
        let fileObject = try XCTUnwrap(JSONSerialization.jsonObject(with: fileData) as? [String: Any])
        XCTAssertEqual(Set(storeObject.keys), Set(fileObject.keys))
    }
}
