import Foundation

/// A parsed headless CLI command. The process runs in one of two modes:
/// interactive (no matching command) or one-shot (any command), which prints
/// a report and exits. Commands are matched in `CLI.parse` in the same
/// priority order the old `if`-chain used: earlier cases win regardless of
/// their position in the argument list.
enum CLICommand {
    case selftest(String)
    case eqdump
    case importFiles([String])
    case cuesheet(String)
    case segment(cuePath: String, index: Int)
    case writeTags(path: String, tags: [String: String])
    case embedCover(audio: String, image: String)
    case audioDevices(selectUID: String?)
    case bench(tracks: Int?, playlist: Int?)
    case snapshots(path: String)
    case snapshotCompare(output: String, baseline: String)
    case doctor
    case watchTest(folder: String, file: String)
    case gapless(first: String, second: String)
    case crossfadeTest(first: String, second: String)
    case logotest(String)
    case radiotest(String)
    case playlistImport(path: String, name: String)
    case cover(artist: String, album: String)
    case renderUI(path: String)
    case albums(path: String)
    case nowplaying(path: String)
    case tags(path: String)
}

/// Argument parsing and dispatch for the headless CLI commands.
enum CLI {

    /// The value directly following a flag, or nil when absent or followed by
    /// another flag.
    static func argumentValue(_ name: String,
                              arguments: [String] = CommandLine.arguments) -> String? {
        valueAfter(name, arguments: arguments, offset: 1)
    }

    /// The value `offset` positions after a flag, or nil when out of range or
    /// followed by another flag.
    static func valueAfter(_ name: String,
                           arguments: [String] = CommandLine.arguments,
                           offset: Int) -> String? {
        guard let index = arguments.firstIndex(of: name) else { return nil }
        let valueIndex = index + offset
        guard valueIndex < arguments.count, !arguments[valueIndex].hasPrefix("--") else { return nil }
        return arguments[valueIndex]
    }

    /// Every argument after a flag until the next flag (or the end).
    static func values(after name: String,
                       arguments: [String] = CommandLine.arguments) -> [String] {
        guard let index = arguments.firstIndex(of: name) else { return [] }
        var result: [String] = []
        var cursor = index + 1
        while cursor < arguments.count, !arguments[cursor].hasPrefix("--") {
            result.append(arguments[cursor])
            cursor += 1
        }
        return result
    }

    /// Returns the first matching command in fixed priority order.
    static func parse(arguments: [String] = CommandLine.arguments) -> CLICommand? {
        let a = arguments

        if let path = valueAfter("--selftest", arguments: a, offset: 1) {
            return .selftest(path)
        }
        if a.contains("--eqdump") {
            return .eqdump
        }
        if a.contains("--import") {
            return .importFiles(values(after: "--import", arguments: a))
        }
        if let path = valueAfter("--cuesheet", arguments: a, offset: 1) {
            return .cuesheet(path)
        }
        if let path = valueAfter("--segment", arguments: a, offset: 1) {
            let index = Int(valueAfter("--segment", arguments: a, offset: 2) ?? "") ?? 0
            return .segment(cuePath: path, index: index)
        }
        if let path = valueAfter("--writetags", arguments: a, offset: 1) {
            var pairs: [String: String] = [:]
            for pair in values(after: "--writetags", arguments: a).dropFirst()
                where pair.contains("=") {
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                pairs[parts[0].lowercased()] = parts[1]
            }
            return .writeTags(path: path, tags: pairs)
        }
        if a.contains("--embedcover") {
            let rest = values(after: "--embedcover", arguments: a)
            return .embedCover(audio: rest.first ?? "", image: rest.count > 1 ? rest[1] : "")
        }
        if a.contains("--audiodevices") {
            return .audioDevices(selectUID: valueAfter("--audiodevices", arguments: a, offset: 1))
        }
        if a.contains("--bench") {
            return .bench(tracks: Int(argumentValue("--tracks", arguments: a) ?? ""),
                          playlist: Int(argumentValue("--playlist", arguments: a) ?? ""))
        }
        if let path = valueAfter("--snapshots", arguments: a, offset: 1) {
            return .snapshots(path: path)
        }
        if a.contains("--snapshot-compare") {
            let rest = values(after: "--snapshot-compare", arguments: a)
            return .snapshotCompare(output: rest.first ?? "",
                                    baseline: rest.count > 1 ? rest[1] : "")
        }
        if a.contains("--doctor") {
            return .doctor
        }
        if a.contains("--watchtest") {
            let rest = values(after: "--watchtest", arguments: a)
            return .watchTest(folder: rest.first ?? "", file: rest.count > 1 ? rest[1] : "")
        }
        if a.contains("--gapless") {
            let rest = values(after: "--gapless", arguments: a)
            return .gapless(first: rest.first ?? "", second: rest.count > 1 ? rest[1] : "")
        }
        if a.contains("--crossfadetest") {
            let rest = values(after: "--crossfadetest", arguments: a)
            return .crossfadeTest(first: rest.first ?? "", second: rest.count > 1 ? rest[1] : "")
        }
        if let path = valueAfter("--logotest", arguments: a, offset: 1) {
            return .logotest(path)
        }
        if let path = valueAfter("--radiotest", arguments: a, offset: 1) {
            return .radiotest(path)
        }
        if a.contains("--playlist-import") {
            let rest = values(after: "--playlist-import", arguments: a)
            return .playlistImport(path: rest.first ?? "",
                                   name: rest.count > 1 ? rest[1] : "Плейлист")
        }
        if a.contains("--cover") {
            let rest = values(after: "--cover", arguments: a)
            return .cover(artist: rest.first ?? "", album: rest.count > 1 ? rest[1] : "")
        }
        if let path = valueAfter("--render-ui", arguments: a, offset: 1) {
            return .renderUI(path: path)
        }
        if let path = valueAfter("--albums", arguments: a, offset: 1) {
            return .albums(path: path)
        }
        if let path = valueAfter("--nowplaying", arguments: a, offset: 1) {
            return .nowplaying(path: path)
        }
        if let path = valueAfter("--tags", arguments: a, offset: 1) {
            return .tags(path: path)
        }
        return nil
    }

    /// Runs the first matching CLI command and exits. Interactive launches
    /// (no matching command) fall through untouched.
    @MainActor
    static func runIfNeeded() {
        guard let command = parse() else { return }
        switch command {
        case .selftest(let path):
            CLIRunners.runSelfTest(path: path)
        case .eqdump:
            CLIRunners.runEQDump()
        case .importFiles(let paths):
            CLIRunners.runImportTest(paths: paths)
        case .cuesheet(let path):
            CLIRunners.runCueSheet(path: path)
        case .segment(let cuePath, let index):
            CLIRunners.runSegmentTest(cuePath: cuePath, index: index)
        case .writeTags(let path, let tags):
            CLIRunners.runWriteTags(path: path, tags: tags)
        case .embedCover(let audio, let image):
            CLIRunners.runEmbedCover(audio: audio, image: image)
        case .audioDevices(let uid):
            CLIRunners.runAudioDevices(selectUID: uid)
        case .bench(let tracks, let playlist):
            CLIRunners.runBench(tracks: tracks, playlist: playlist)
        case .snapshots(let path):
            CLIRunners.runSnapshots(path: path)
        case .snapshotCompare(let output, let baseline):
            CLIRunners.runSnapshotCompare(output: output, baseline: baseline)
        case .doctor:
            CLIRunners.runDoctor()
        case .watchTest(let folder, let file):
            CLIRunners.runWatchTest(folder: folder, file: file)
        case .gapless(let first, let second):
            CLIRunners.runGapless(first: first, second: second)
        case .crossfadeTest(let first, let second):
            CLIRunners.runCrossfadeTest(first: first, second: second)
        case .logotest(let url):
            CLIRunners.runLogoTests(url: url)
        case .radiotest(let url):
            CLIRunners.runRadioTest(url: url)
        case .playlistImport(let path, let name):
            CLIRunners.runPlaylistImportTest(path: path, name: name)
        case .cover(let artist, let album):
            CLIRunners.runCoverTest(artist: artist, album: album)
        case .renderUI(let path):
            CLIRunners.runRenderUITest(path: path)
        case .albums(let path):
            CLIRunners.runAlbumsTest(path: path)
        case .nowplaying(let path):
            CLIRunners.runNowPlayingTest(path: path)
        case .tags(let path):
            CLIRunners.runTags(path: path)
        }
    }
}