import Foundation

/// CUE parsing: one audio file is split into tracks by INDEX 01.
struct CueSheet {
    var title: String = ""
    var performer: String = ""
    var album: String = ""
    var genre: String = ""
    var date: String = ""
    var fileURL: URL
    var tracks: [CueTrackEntry] = []

    struct CueTrackEntry {
        var number: Int
        var title: String
        var performer: String
        var start: TimeInterval
        var end: TimeInterval?
        /// Audio file this TRACK block points to (multi-FILE CUEs).
        var fileURL: URL
    }

    /// Unique audio files referenced by the sheet, in order.
    var audioFiles: [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for track in tracks {
            let url = track.fileURL != fileURL ? track.fileURL : fileURL
            let path = url.standardizedFileURL.path
            if seen.insert(path).inserted { result.append(url) }
        }
        return result
    }
}

enum CueParser {

    static func parse(url: URL) -> CueSheet? {
        guard let text = (try? String(contentsOf: url, encoding: .utf8))
                ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return nil }

        var sheet: CueSheet?
        var globalTitle = ""
        var globalPerformer = ""
        var multiFile = false
        var current: CueSheet.CueTrackEntry?
        var currentFileURL: URL?

        func finishTrack() {
            guard var track = current else { return }
            track.end = nil
            sheet?.tracks.append(track)
            current = nil
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = tokenize(line)
            guard let command = parts.first?.uppercased() else { continue }
            let arguments = Array(parts.dropFirst())

            switch command {
            case "REM":
                if arguments.count >= 2 {
                    let key = arguments[0].uppercased()
                    let value = arguments[1]
                    if key == "DATE" { sheet?.date = value }
                    if key == "GENRE" { sheet?.genre = value }
                }
            case "FILE":
                finishTrack()
                guard let name = arguments.first else { break }
                let audioURL = url.deletingLastPathComponent().appendingPathComponent(name)
                if let existing = sheet, existing.tracks.isEmpty == false, existing.fileURL != audioURL {
                    multiFile = true
                }
                if sheet == nil {
                    sheet = CueSheet(fileURL: audioURL)
                } else if multiFile {
                    // Multiple FILE blocks: keep the first sheet, but switch
                    // the pending file so later FILE blocks are not lost.
                    currentFileURL = audioURL
                } else {
                    sheet?.fileURL = audioURL
                }
            case "TRACK":
                finishTrack()
                let number = Int(arguments.first ?? "") ?? 0
                let fileURL = currentFileURL ?? sheet?.fileURL ?? url.deletingLastPathComponent()
                current = CueSheet.CueTrackEntry(number: number, title: "", performer: "",
                                                 start: 0, end: nil, fileURL: fileURL)
            case "TITLE":
                let value = arguments.joined(separator: " ")
                if current != nil { current?.title = value } else { globalTitle = value }
            case "PERFORMER":
                let value = arguments.joined(separator: " ")
                if current != nil { current?.performer = value } else { globalPerformer = value }
            case "INDEX":
                guard arguments.count >= 2 else { break }
                let indexNumber = Int(arguments[0]) ?? 0
                if indexNumber == 1, let time = parseTime(arguments[1]) {
                    current?.start = time
                }
            default:
                break
            }
        }
        finishTrack()

        guard var result = sheet, !result.tracks.isEmpty else { return nil }

        // Restore the global TITLE / PERFORMER from the first FILE block's sheet.
        if result.title.isEmpty {
            result.title = globalTitle
        }
        if result.album.isEmpty { result.album = globalTitle }
        if result.performer.isEmpty { result.performer = globalPerformer }

        // Each track lasts until the next track of the same file starts.
        // The last track of a file keeps end == nil (library fills the file duration).
        for index in result.tracks.indices {
            let currentFile = result.tracks[index].fileURL.standardizedFileURL.path
            if let next = result.tracks[index...].dropFirst()
                .first(where: { $0.fileURL.standardizedFileURL.path == currentFile }) {
                result.tracks[index].end = next.start
            }
        }
        return result
    }

    /// mm:ss:ff, where ff is frames at 1/75 second.
    static func parseTime(_ value: String) -> TimeInterval? {
        let parts = value.split(separator: ":").map(String.init)
        guard parts.count >= 2,
              let minutes = Int(parts[0]),
              let seconds = Int(parts[1]) else { return nil }
        var frames = 0
        if parts.count >= 3 { frames = Int(parts[2]) ?? 0 }
        return TimeInterval(minutes * 60 + seconds) + TimeInterval(frames) / 75.0
    }

    private static func tokenize(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var insideQuotes = false
        for character in line {
            if character == "\"" {
                insideQuotes.toggle()
                continue
            }
            if character == " ", !insideQuotes {
                if !current.isEmpty { result.append(current); current = "" }
                continue
            }
            current.append(character)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
