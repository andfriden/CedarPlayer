import Foundation

/// Chapters in MP4/M4B files stored in the `moov > udta > chpl` atom
/// (Nero/Mp4v2 chapter metadata). The parser reads only that atom; audio
/// and movie data are never touched.
enum ChapterParser {

    struct ParsedChapter {
        var name: String
        var start: TimeInterval
    }

    /// Returns chapters sorted by start time, or nil when the file has
    /// no `chpl` atom.
    static func readChapters(url: URL) -> [TrackChapter]? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let body = findCHPL(in: data, start: 0, end: data.count),
              let entries = parseCHPL(body) else { return nil }
        guard !entries.isEmpty else { return nil }

        var chapters: [TrackChapter] = []
        for entry in entries {
            chapters.append(TrackChapter(name: entry.name, start: max(0, entry.start)))
        }
        for index in chapters.indices where index + 1 < chapters.count {
            chapters[index].end = chapters[index + 1].start
        }
        return chapters
    }

    // MARK: MP4 atoms

    /// Walks top-level and `moov`/`udta` containers looking for `chpl`.
    private static func findCHPL(in data: Data, start: Int, end: Int) -> Data? {
        var offset = start
        while offset + 8 <= end {
            guard let rawSize = be32(data, at: offset) else { return nil }
            let headerSize: Int
            let size: Int

            if rawSize == 1 {
                guard offset + 16 <= end, let large = be64(data, at: offset + 8) else { return nil }
                size = large > Int.max ? Int.max : Int(large)
                headerSize = 16
            } else if rawSize == 0 {
                size = end - offset
                headerSize = 8
            } else {
                size = Int(rawSize)
                headerSize = 8
            }

            guard size >= headerSize, offset + size <= end else { return nil }
            let type = String(bytes: data[offset + 4..<offset + 8], encoding: .ascii) ?? ""
            let bodyStart = offset + headerSize
            let bodyEnd = offset + size

            if type == "chpl" {
                return Data(data[bodyStart..<bodyEnd])
            }
            if type == "moov" || type == "udta" {
                if let found = findCHPL(in: data, start: bodyStart, end: bodyEnd) {
                    return found
                }
            }
            offset += size
        }
        return nil
    }

    private static func parseCHPL(_ body: Data) -> [ParsedChapter]? {
        var reader = CHPLReader(data: body)
        let versionFlags = reader.readUInt32BE() ?? 0
        guard versionFlags & 0x00FF_FFFF == 0 else { return nil }
        guard let count = reader.readByte(), count > 0, count <= 200 else { return nil }

        var entries: [ParsedChapter] = []
        for _ in 0..<count {
            guard let length = reader.readByte(),
                  length > 0,
                  let name = reader.readString(Int(length)) else { return nil }
            guard let start = reader.readUInt64BE() else { return nil }
            entries.append(ParsedChapter(name: name.isEmpty ? "Chapter" : name,
                                         start: TimeInterval(start) / 10_000_000))
        }
        guard !entries.isEmpty else { return nil }
        return entries.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func be32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        return data.subdata(in: offset..<offset + 4)
            .withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
    }

    private static func be64(_ data: Data, at offset: Int) -> UInt64? {
        guard offset + 8 <= data.count else { return nil }
        return data.subdata(in: offset..<offset + 8)
            .withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
    }
}

private struct CHPLReader {
    let data: Data
    var offset = 0

    var remaining: Int { data.count - offset }

    mutating func readByte() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return data[data.startIndex + offset]
    }

    mutating func readUInt32BE() -> UInt32? {
        guard remaining >= 4 else { return nil }
        defer { offset += 4 }
        return data[data.startIndex + offset..<data.startIndex + offset + 4]
            .withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
    }

    mutating func readUInt64BE() -> UInt64? {
        guard remaining >= 8 else { return nil }
        defer { offset += 8 }
        return data[data.startIndex + offset..<data.startIndex + offset + 8]
            .withUnsafeBytes { $0.loadUnaligned(as: UInt64.self).bigEndian }
    }

    mutating func readString(_ length: Int) -> String? {
        guard length >= 0, remaining >= length else { return nil }
        defer { offset += length }
        return String(data: data[data.startIndex + offset..<data.startIndex + offset + length],
                      encoding: .utf8)
    }
}