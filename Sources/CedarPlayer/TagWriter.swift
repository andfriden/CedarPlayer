import Foundation
import ImageIO

/// Fields the player can write back to a file.
struct TagEdit {
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var trackNumber: Int
    var discNumber: Int = 0
    var genre: String = ""
    var year: String = ""
    var composer: String = ""
    var replayGain: ReplayGainTags? = nil
}

enum TagWriteError: LocalizedError {
    case unsupportedFormat
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return L10n.string("Этот формат не поддерживает запись тегов. Доступны FLAC и MP3 с ID3v2.")
        case .corrupt(let reason):
            return L10n.format("Файл повреждён: %@", reason)
        }
    }
}

/// Rewrites FLAC (Vorbis comments) and MP3 (ID3v2.4) tags without touching audio data.
enum TagWriter {

    /// FLAC Vorbis comments and MP3 ID3v2 are the formats the player can
    /// safely rewrite in place.
    static func supportsWriting(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ext == "flac" || ext == "mp3",
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 4)
        if ext == "flac" { return head.count == 4 && head.prefix(4) == Data("fLaC".utf8) }
        return head.count >= 3 && head.prefix(3) == Data("ID3".utf8)
    }

    /// Updates only ReplayGain fields, preserving every other tag.
    static func writeReplayGain(_ values: ReplayGainTags, to url: URL) throws {
        let tags = TagReader.read(url: url)
        var edit = TagEdit(title: tags.title ?? "",
                           artist: tags.artist ?? "",
                           album: tags.album ?? "",
                           albumArtist: tags.albumArtist ?? "",
                           trackNumber: tags.trackNumber ?? 0,
                           discNumber: tags.discNumber ?? 0,
                           genre: tags.genre ?? "",
                           year: tags.year ?? "",
                           composer: tags.composer ?? "")
        edit.replayGain = tags.replayGainTags.merging(values)
        try write(edit, to: url)
    }

    /// Embeds artwork into the file while preserving existing tags and audio data.
    static func embedArtwork(_ image: Data, in url: URL) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw TagWriteError.corrupt(L10n.string("не удалось открыть файл"))
        }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 12)
        let tags = TagReader.read(url: url)
        let edit = TagEdit(title: tags.title ?? "",
                           artist: tags.artist ?? "",
                           album: tags.album ?? "",
                           albumArtist: tags.albumArtist ?? "",
                           trackNumber: tags.trackNumber ?? 0,
                           discNumber: tags.discNumber ?? 0,
                           genre: tags.genre ?? "",
                           year: tags.year ?? "",
                           composer: tags.composer ?? "")

        if head.count >= 4, head.prefix(4) == Data("fLaC".utf8) {
            try rewriteFLAC(edit, url: url, handle: handle, artwork: image)
        } else if head.count >= 3, head.prefix(3) == Data("ID3".utf8) {
            try rewriteID3(edit, url: url, handle: handle, head: head, overrideArtwork: image)
        } else {
            throw TagWriteError.unsupportedFormat
        }
    }

    static func write(_ edit: TagEdit, to url: URL) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            throw TagWriteError.corrupt(L10n.string("не удалось открыть файл"))
        }
        defer { try? handle.close() }
        let head = handle.readData(ofLength: 12)
        if head.count >= 4, head.prefix(4) == Data("fLaC".utf8) {
            try rewriteFLAC(edit, url: url, handle: handle)
        } else if head.count >= 3, head.prefix(3) == Data("ID3".utf8) {
            try rewriteID3(edit, url: url, handle: handle, head: head)
        } else {
            throw TagWriteError.unsupportedFormat
        }
    }

    // MARK: - FLAC

    private static func rewriteFLAC(_ edit: TagEdit, url: URL, handle: FileHandle,
                                    artwork: Data? = nil) throws {
        var blocks: [(type: UInt8, data: Data)] = []
        var audioOffset: UInt64 = 4

        while true {
            handle.seek(toFileOffset: audioOffset)
            let header = handle.readData(ofLength: 4)
            guard header.count == 4 else { throw TagWriteError.corrupt(L10n.string("обрыв метаданных")) }
            let isLast = (header[0] & 0x80) != 0
            let type = header[0] & 0x7F
            let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
            let body = handle.readData(ofLength: length)
            guard body.count == length else { throw TagWriteError.corrupt(L10n.string("короткий блок метаданных")) }
            audioOffset += UInt64(4 + length)

            switch type {
            case 1:
                break                                   // drop old padding
            case 4:
                let comments = parseVorbisComment(body)
                blocks.append((4, buildVorbisComment(update(comments, with: edit))))
            case 6:
                if artwork == nil { blocks.append((type, body)) }
            default:
                blocks.append((type, body))
            }
            if isLast { break }
        }

        if !blocks.contains(where: { $0.type == 4 }) {
            let block = buildVorbisComment(update([], with: edit))
            let index = blocks.firstIndex(where: { $0.type == 0 }).map { $0 + 1 } ?? 0
            blocks.insert((4, block), at: min(index, blocks.count))
        }
        if let artwork {
            blocks.append((6, buildPictureBlock(artwork)))
        }
        blocks.append((1, Data(count: 8192)))

        var output = Data("fLaC".utf8)
        for (index, block) in blocks.enumerated() {
            let isLast = index == blocks.count - 1
            output.append((isLast ? 0x80 : 0) | block.type)
            let length = block.data.count
            output.append(UInt8((length >> 16) & 0xFF))
            output.append(UInt8((length >> 8) & 0xFF))
            output.append(UInt8(length & 0xFF))
            output.append(block.data)
        }

        try replaceFile(at: url) { out in
            out.write(output)
            handle.seek(toFileOffset: audioOffset)
            try copyRemainder(from: handle, to: out)
        }
    }

    private static func parseVorbisComment(_ body: Data) -> [(String, String)] {
        var reader = ByteReader(data: body)
        let vendorLength = Int(reader.readUInt32LE())
        _ = reader.readBytes(vendorLength)
        let count = Int(reader.readUInt32LE())
        var entries: [(String, String)] = []
        var index = 0
        while index < count && reader.remaining >= 4 {
            index += 1
            let length = Int(reader.readUInt32LE())
            guard length > 0, length <= reader.remaining, let entry = reader.readString(length) else { break }
            guard let separator = entry.firstIndex(of: "=") else { continue }
            entries.append((entry[..<separator].uppercased(), String(entry[entry.index(after: separator)...])))
        }
        return entries
    }

    private static let replayGainKeys: Set<String> = [
        "REPLAYGAIN_TRACK_GAIN", "REPLAYGAIN_TRACK_PEAK",
        "REPLAYGAIN_ALBUM_GAIN", "REPLAYGAIN_ALBUM_PEAK"
    ]

    private static func update(_ entries: [(String, String)], with edit: TagEdit) -> [(String, String)] {
        let managed: Set<String> = ["TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "ALBUM ARTIST",
                                    "TRACKNUMBER", "DISCNUMBER", "GENRE", "DATE", "YEAR", "COMPOSER"]
        var result = entries.filter { !managed.contains($0.0) }
        let additions: [(String, String)] = [
            ("TITLE", edit.title),
            ("ARTIST", edit.artist),
            ("ALBUM", edit.album),
            ("ALBUMARTIST", edit.albumArtist),
            ("TRACKNUMBER", edit.trackNumber > 0 ? String(edit.trackNumber) : ""),
            ("DISCNUMBER", edit.discNumber > 0 ? String(edit.discNumber) : ""),
            ("GENRE", edit.genre),
            ("DATE", edit.year),
            ("COMPOSER", edit.composer)
        ]
        result.append(contentsOf: additions.filter { !$0.1.isEmpty })

        if let replayGain = edit.replayGain {
            let merged = ReplayGainTags(entries: entries).merging(replayGain)
            result.removeAll { replayGainKeys.contains($0.0) }
            result.append(contentsOf: merged.entries)
        }
        return result
    }

    private static func buildVorbisComment(_ entries: [(String, String)]) -> Data {
        var output = Data()
        let vendor = Data("Cedar Player".utf8)
        output.append(littleEndian(UInt32(vendor.count)))
        output.append(vendor)
        output.append(littleEndian(UInt32(entries.count)))
        for (key, value) in entries {
            let bytes = Data("\(key)=\(value)".utf8)
            output.append(littleEndian(UInt32(bytes.count)))
            output.append(bytes)
        }
        return output
    }

    // MARK: - ID3v2

    private static func rewriteID3(_ edit: TagEdit, url: URL, handle: FileHandle, head: Data,
                                   overrideArtwork: Data? = nil) throws {
        guard head.count >= 10 else { throw TagWriteError.corrupt(L10n.string("короткий заголовок ID3")) }
        let major = Int(head[3])
        let flags = head[5]
        let size = syncSafe(head.subdata(in: 6..<10))
        var audioStart = 10 + size
        if major == 4, flags & 0x10 != 0 { audioStart += 10 }

        handle.seek(toFileOffset: 10)
        let payload = handle.readData(ofLength: size)
        let existingArtwork = findAPIC(in: payload, major: major, flags: flags)

        var frames = Data()
        frames.append(preservedFrames(from: payload, major: major, flags: flags,
                                      droppingReplayGain: edit.replayGain != nil))

        func appendText(_ id: String, _ value: String) {
            guard !value.isEmpty else { return }
            var body = Data([0x03])                    // UTF-8
            body.append(value.data(using: .utf8) ?? Data())
            appendFrame(id, body: body, to: &frames)
        }
        appendText("TIT2", edit.title)
        appendText("TPE1", edit.artist)
        appendText("TALB", edit.album)
        appendText("TPE2", edit.albumArtist)
        if edit.trackNumber > 0 { appendText("TRCK", String(edit.trackNumber)) }
        if edit.discNumber > 0 { appendText("TPOS", String(edit.discNumber)) }
        appendText("TCON", edit.genre)
        appendText("TDRC", edit.year)
        appendText("TCOM", edit.composer)
        if let overrideArtwork {
            appendFrame("APIC", body: buildAPIC(overrideArtwork), to: &frames)
        } else if let existingArtwork {
            appendFrame("APIC", body: existingArtwork, to: &frames)
        }
        if let replayGain = edit.replayGain {
            for (description, value) in replayGain.entries {
                var body = Data([0x03])                // UTF-8
                body.append(description.data(using: .utf8) ?? Data())
                body.append(0)
                body.append(value.data(using: .utf8) ?? Data())
                appendFrame("TXXX", body: body, to: &frames)
            }
        }
        frames.append(Data(count: 2048))                // reserve for future edits

        var tag = Data("ID3".utf8)
        tag.append(contentsOf: [4, 0, 0])
        tag.append(syncSafeBytes(frames.count))
        tag.append(frames)

        try replaceFile(at: url) { out in
            out.write(tag)
            handle.seek(toFileOffset: UInt64(audioStart))
            try copyRemainder(from: handle, to: out)
        }
    }

    private static func appendFrame(_ id: String, body: Data, to output: inout Data) {
        output.append(Data(id.utf8))
        output.append(syncSafeBytes(body.count))
        output.append(contentsOf: [0, 0])
        output.append(body)
    }

    /// Offset of the first frame, skipping an extended header.
    private static func framesOffset(in payload: Data, major: Int, flags: UInt8) -> Int {
        guard flags & 0x40 != 0, payload.count >= 4 else { return 0 }
        if major == 4 {
            let extended = syncSafe(payload.subdata(in: 0..<4))
            return extended >= 6 && extended <= payload.count ? extended : 0
        }
        if major == 3 {
            let extended = Int(payload[0]) << 24 | Int(payload[1]) << 16
                | Int(payload[2]) << 8 | Int(payload[3])
            let total = 4 + extended
            return extended >= 6 && total <= payload.count ? total : 0
        }
        return 0
    }

    /// Copies frames the player does not manage, so unrelated tags survive.
    private static func preservedFrames(from payload: Data, major: Int, flags: UInt8,
                                        droppingReplayGain: Bool) -> Data {
        guard major >= 3 else { return Data() }
        let managed: Set<String> = ["TIT2", "TPE1", "TALB", "TPE2", "TRCK", "TPOS",
                                    "TCON", "TDRC", "TYER", "TCOM", "APIC"]
        var output = Data()
        var offset = framesOffset(in: payload, major: major, flags: flags)
        while offset + 10 <= payload.count {
            let idData = payload.subdata(in: offset..<offset + 4)
            guard let id = String(data: idData, encoding: .isoLatin1), id.first != "\0" else { break }
            let sizeField = payload.subdata(in: offset + 4..<offset + 8)
            let size = major >= 4 ? syncSafe(sizeField)
                                  : Int(sizeField[0]) << 24 | Int(sizeField[1]) << 16
                                    | Int(sizeField[2]) << 8 | Int(sizeField[3])
            guard size > 0, offset + 10 + size <= payload.count else { break }
            let body = payload.subdata(in: offset + 10..<offset + 10 + size)
            let frameFlags = payload.subdata(in: offset + 8..<offset + 10)
            let isManaged = managed.contains(id)
            let isReplayGain = id == "TXXX" && isReplayGainFrame(body)
            // Compressed, encrypted or grouped frames cannot be copied
            // without their format flags; skip them instead of corrupting.
            let hasFormatFlags = frameFlags.count == 2 && frameFlags[1] != 0
            if !isManaged && !hasFormatFlags && !(droppingReplayGain && isReplayGain) {
                appendFrame(id, body: body, to: &output)
            }
            offset += 10 + size
        }
        return output
    }

    private static func isReplayGainFrame(_ body: Data) -> Bool {
        guard let (description, _) = TagReader.decodeUserTextFrame(body) else { return false }
        return description.uppercased().hasPrefix("REPLAYGAIN_")
    }

    /// Returns the APIC frame body as is, so artwork is not lost on save.
    private static func findAPIC(in payload: Data, major: Int, flags: UInt8) -> Data? {
        guard major != 2 else { return nil }
        var offset = framesOffset(in: payload, major: major, flags: flags)
        while offset + 10 <= payload.count {
            let idData = payload.subdata(in: offset..<offset + 4)
            guard let id = String(data: idData, encoding: .isoLatin1), id.first != "\0" else { break }
            let sizeField = payload.subdata(in: offset + 4..<offset + 8)
            let size = major >= 4 ? syncSafe(sizeField)
                                  : Int(sizeField[0]) << 24 | Int(sizeField[1]) << 16 | Int(sizeField[2]) << 8 | Int(sizeField[3])
            guard size > 0, offset + 10 + size <= payload.count else { break }
            if id == "APIC" {
                return payload.subdata(in: offset + 10..<offset + 10 + size)
            }
            offset += 10 + size
        }
        return nil
    }

    // MARK: - General

    /// Writes a new file to a temporary path and atomically replaces the original.
    private static func replaceFile(at url: URL, build: (FileHandle) throws -> Void) throws {
        let directory = url.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".cedar-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        guard let output = try? FileHandle(forWritingTo: temp) else {
            throw TagWriteError.corrupt(L10n.string("не удалось создать временный файл"))
        }
        do {
            try build(output)
            try output.close()
            // Flush to disk before the atomic swap so a crash right after the
            // rename cannot leave a file with stale audio data and new tags.
            try openTempAndSync(temp)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp,
                                                       backupItemName: nil,
                                                       options: [])
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    /// Opens the temp file read-write and fsyncs it so the data reaches disk
    /// before the atomic rename.
    private static func openTempAndSync(_ url: URL) throws {
        let descriptor = open(url.path, O_RDWR)
        guard descriptor >= 0 else { throw TagWriteError.corrupt(L10n.string("не удалось синхронизировать файл")) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else {
            throw TagWriteError.corrupt(L10n.string("не удалось синхронизировать файл"))
        }
    }

    private static func copyRemainder(from input: FileHandle, to output: FileHandle) throws {
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            output.write(chunk)
        }
    }

    // MARK: Artwork

    private static func buildAPIC(_ image: Data) -> Data {
        var body = Data([0x00])                         // latin1 description
        body.append(Data(mime(for: image).utf8))
        body.append(0)
        body.append(3)                                  // front cover
        body.append(0)                                  // empty description
        body.append(image)
        return body
    }

    private static func buildPictureBlock(_ image: Data) -> Data {
        let size = imageSize(image)
        let mime = Data(mime(for: image).utf8)
        var body = Data()
        body.append(bigEndian(UInt32(3)))               // front cover
        body.append(bigEndian(UInt32(mime.count)))
        body.append(mime)
        body.append(bigEndian(0))                       // empty description
        body.append(bigEndian(UInt32(size.width)))
        body.append(bigEndian(UInt32(size.height)))
        body.append(bigEndian(24))
        body.append(bigEndian(0))
        body.append(bigEndian(UInt32(image.count)))
        body.append(image)
        return body
    }

    private static func mime(for image: Data) -> String {
        image.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg"
    }

    private static func imageSize(_ data: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (0, 0)
        }
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
                properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }

    private static func bigEndian(_ value: UInt32) -> Data {
        Data([UInt8((value >> 24) & 0xFF),
              UInt8((value >> 16) & 0xFF),
              UInt8((value >> 8) & 0xFF),
              UInt8(value & 0xFF)])
    }

    private static func littleEndian(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF),
              UInt8((value >> 8) & 0xFF),
              UInt8((value >> 16) & 0xFF),
              UInt8((value >> 24) & 0xFF)])
    }

    private static func syncSafe(_ bytes: Data) -> Int {
        bytes.prefix(4).reduce(0) { ($0 << 7) | Int($1 & 0x7F) }
    }

    private static func syncSafeBytes(_ value: Int) -> Data {
        Data([UInt8((value >> 21) & 0x7F),
              UInt8((value >> 14) & 0x7F),
              UInt8((value >> 7) & 0x7F),
              UInt8(value & 0x7F)])
    }
}

/// Runs tag file I/O on a background queue so the main actor is not blocked
/// while FLAC/MP3 files are rewritten and fsynced.
enum TagIO {

    private static let queue = DispatchQueue(label: "cedar.tag.io", qos: .userInitiated)

    /// Embeds artwork into the given files off the main actor.
    /// Returns the URLs whose writes failed.
    @discardableResult
    static func embedArtwork(_ imageData: Data, to urls: [URL], embed: Bool) async -> [URL] {
        guard embed else { return [] }
        return await failingURLs(on: urls) { url in
            try TagWriter.embedArtwork(imageData, in: url)
        }
    }

    /// Writes tags into the given files off the main actor.
    /// Returns the URLs whose writes failed.
    @discardableResult
    static func writeTags(_ edits: [(TagEdit, URL)]) async -> [URL] {
        await failingURLs(on: edits.map(\.1)) { url in
            guard let edit = edits.first(where: { $0.1 == url })?.0 else { return }
            try TagWriter.write(edit, to: url)
        }
    }

    /// Collects failures from concurrent writes behind a lock. The compiler
    /// cannot see that the captured array is lock-protected, so the collector
    /// is an unchecked Sendable class instead of a captured `var`.
    private final class FailureCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []

        func append(_ url: URL) {
            lock.lock()
            urls.append(url)
            lock.unlock()
        }

        var values: [URL] {
            lock.lock()
            defer { lock.unlock() }
            return urls
        }
    }

    private static func failingURLs(on urls: [URL],
                                    _ write: @escaping @Sendable (URL) throws -> Void) async -> [URL] {
        await withCheckedContinuation { continuation in
            let failed = FailureCollector()
            let writeGroup = DispatchGroup()

            for url in urls {
                writeGroup.enter()
                queue.async {
                    defer { writeGroup.leave() }
                    do {
                        try write(url)
                    } catch {
                        failed.append(url)
                    }
                }
            }

            writeGroup.notify(queue: .main) {
                continuation.resume(returning: failed.values)
            }
        }
    }
}
