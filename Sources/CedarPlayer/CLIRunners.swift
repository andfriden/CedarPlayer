import Foundation
import SwiftUI
import AppKit
import AVFoundation
import MediaPlayer

/// Bodies of the headless CLI commands. Every function prints a report with a
/// stable prefix (SELFTEST, IMPORT, BENCH, …) and exits; `Never` return types
/// make that contract visible to the compiler. All commands run once on the
/// main actor because PlayerEngine and Library are MainActor-isolated.
@MainActor
enum CLIRunners {

    /// --import: how long to wait for async artwork downloads when the caller
    /// has explicitly asked for it (CEDAR_WAIT_IMPORT=1).
    private static let importArtworkWait: TimeInterval = 8
    /// --import: idle settle time after import to let the library persist.
    private static let importSettleDelay: TimeInterval = 1.0

    /// Headless tests that start playback wait this long before sampling the
    /// engine state; long enough for the audio queue to actually start.
    private static let playbackSettleDelay: TimeInterval = 1.2
    /// --playlist-import: settle time for the library to persist the playlist.
    private static let playlistSettleDelay: TimeInterval = 1.0
    /// --nowplaying: bounded wait for asynchronous playback start.
    private static let nowPlayingStartTimeout: TimeInterval = 3.0

    // MARK: Selftest / EQ

    @MainActor
    static func runSelfTest(path: String) -> Never {
        let engine = PlayerEngine()
        let url = URL(fileURLWithPath: path)
        var report: [String] = []
        guard FileManager.default.fileExists(atPath: path) else {
            print("SELFTEST error: file not found")
            exit(2)
        }
        var track = Track(url: url)
        let tags = TagReader.read(url: url)
        track.title = tags.title ?? track.title
        track.replayGainDB = tags.replayGainDB
        track.replayGainPeak = tags.replayGainPeak
        engine.setQueue([track], startAt: 0)
        report.append("loaded=\(engine.currentTrack != nil)")
        report.append("duration=\(String(format: "%.2f", engine.duration))")
        report.append("error=\(engine.errorMessage ?? "none")")
        engine.play()
        RunLoop.main.run(until: Date().addingTimeInterval(Self.playbackSettleDelay))
        report.append("playing=\(engine.isPlaying)")
        report.append("position=\(String(format: "%.2f", engine.position))")
        report.append("spectrumMax=\(String(format: "%.3f", engine.spectrum.max() ?? 0))")
        report.append("spectrumBands=\(engine.spectrum.count)")
        report.append("levelL=\(String(format: "%.2f", engine.levelL))")
        report.append("levelR=\(String(format: "%.2f", engine.levelR))")
        report.append("peak=\(String(format: "%.2f", engine.peakL))")
        engine.apply(preset: PlayerEngine.presets[1])
        report.append("eq=\(engine.isEQEnabled) bands=\(engine.bands.count) dsp=\(engine.usesDSPEqualizer)")
        engine.seek(to: engine.duration / 2)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        report.append("seek=\(String(format: "%.2f", engine.position))")
        engine.pause()
        report.append("paused=\(!engine.isPlaying)")
        print("SELFTEST " + report.joined(separator: " "))
        exit(engine.errorMessage == nil && engine.duration > 0 ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    static func runEQDump() -> Never {
        // Read persisted settings directly: creating PlayerEngine would start
        // AVAudioEngine just to print three values.
        let settings = EQSettings.load()
        let replayGain = UserDefaults.standard.bool(forKey: "replayGainEnabled")
        print("EQ enabled=\(settings.isEnabled) preamp=\(settings.preamp) replayGain=\(replayGain)")
        print("EQ bands=\(settings.bands.map { String(format: "%.1f", $0) }.joined(separator: ","))")
        exit(EXIT_SUCCESS)
    }

    // MARK: Import / tags / CUE

    @MainActor
    static func runImportTest(paths: [String]) -> Never {
        let library = Library()
        let urls = paths.map { URL(fileURLWithPath: $0) }
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            defer { semaphore.signal() }
            let imported = await library.importFiles(urls)
            print("IMPORT count=\(imported.count) status=\(library.statusMessage ?? "-")")
            for track in imported {
                print(String(format: "  %@ | %@ | %@ | cue=%@..%@ | dur=%.2f | art=%d | %@",
                             track.title, track.artist, track.album,
                             track.cueStart.map { String(format: "%.2f", $0) } ?? "-",
                             track.cueEnd.map { String(format: "%.2f", $0) } ?? "-",
                             track.duration, track.artwork?.count ?? 0, track.qualityText))
            }
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        // Let the library persist state and wait for automatic artwork search.
        let wait: TimeInterval = ProcessInfo.processInfo.environment["CEDAR_WAIT_IMPORT"] != nil
            ? Self.importArtworkWait
            : Self.importSettleDelay
        RunLoop.main.run(until: Date().addingTimeInterval(wait))
        exit(EXIT_SUCCESS)
    }

    static func runCueSheet(path: String) -> Never {
        guard let sheet = CueParser.parse(url: URL(fileURLWithPath: path)) else {
            print("CUE parse failed"); exit(EXIT_FAILURE)
        }
        print("CUE file=\(sheet.fileURL.lastPathComponent) album=\(sheet.title) performer=\(sheet.performer) tracks=\(sheet.tracks.count)")
        for track in sheet.tracks {
            print(String(format: "  %02d %@ %@ start=%.2f end=%@", track.number, track.title,
                         track.performer, track.start,
                         track.end.map { String(format: "%.2f", $0) } ?? "-"))
        }
        exit(EXIT_SUCCESS)
    }

    @MainActor
    static func runSegmentTest(cuePath: String, index: Int) -> Never {
        guard let sheet = CueParser.parse(url: URL(fileURLWithPath: cuePath)),
              sheet.tracks.indices.contains(index) else {
            print("SEGMENT error: cue or track not found"); exit(2)
        }
        let entry = sheet.tracks[index]
        var track = Track(url: sheet.fileURL)
        track.title = entry.title
        track.artist = entry.performer
        track.album = sheet.title
        track.cueStart = entry.start
        track.cueEnd = entry.end

        let engine = PlayerEngine()
        engine.setQueue([track], startAt: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(Self.playbackSettleDelay))
        print(String(format: "SEGMENT %02d title=%@ duration=%.2f position=%.2f playing=%@ error=%@",
                     entry.number, entry.title, engine.duration, engine.position,
                     engine.isPlaying ? "yes" : "no", engine.errorMessage ?? "none"))
        exit(engine.errorMessage == nil ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    static func runWriteTags(path: String, tags: [String: String]) -> Never {
        let url = URL(fileURLWithPath: path)
        var edit = TagEdit(title: "", artist: "", album: "", albumArtist: "", trackNumber: 0)
        for (key, value) in tags {
            switch key {
            case "title": edit.title = value
            case "artist": edit.artist = value
            case "album": edit.album = value
            case "albumartist": edit.albumArtist = value
            case "track": edit.trackNumber = Int(value) ?? 0
            case "disc": edit.discNumber = Int(value) ?? 0
            case "genre": edit.genre = value
            case "year": edit.year = value
            case "composer": edit.composer = value
            default: break
            }
        }
        do {
            try TagWriter.write(edit, to: url)
            let read = TagReader.read(url: url)
            print("WRITE ok title=\(read.title ?? "-") artist=\(read.artist ?? "-") album=\(read.album ?? "-") albumArtist=\(read.albumArtist ?? "-") track=\(read.trackNumber.map(String.init) ?? "-") disc=\(read.discNumber.map(String.init) ?? "-") artwork=\(read.artwork?.count ?? 0)")
            exit(EXIT_SUCCESS)
        } catch {
            print("WRITE failed: \(error.localizedDescription)")
            exit(EXIT_FAILURE)
        }
    }

    static func runEmbedCover(audio: String, image: String) -> Never {
        guard !audio.isEmpty, !image.isEmpty else {
            print("EMBED error: need file and image"); exit(EXIT_FAILURE)
        }
        do {
            let imageData = try Data(contentsOf: URL(fileURLWithPath: image))
            try TagWriter.embedArtwork(imageData, in: URL(fileURLWithPath: audio))
            let tags = TagReader.read(url: URL(fileURLWithPath: audio))
            print("EMBED ok artwork=\(tags.artwork?.count ?? 0) title=\(tags.title ?? "-")")
            exit(EXIT_SUCCESS)
        } catch {
            print("EMBED failed: \(error.localizedDescription)")
            exit(EXIT_FAILURE)
        }
    }

    static func runAudioDevices(selectUID: String?) -> Never {
        let engine = PlayerEngine()
        print("AUDIO default=\(AudioDevices.defaultOutputUID ?? "-")")
        for device in engine.outputDevices {
            print("AUDIO device=\(device.name) uid=\(device.id) channels=\(device.channels)")
        }
        if let selectUID {
            engine.selectOutput(uid: selectUID)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        }
        print("AUDIO selected=\(engine.selectedOutputUID ?? "-") format=\(engine.outputFormatDescription) error=\(engine.errorMessage ?? "-")")
        exit(EXIT_SUCCESS)
    }

    static func runTags(path: String) -> Never {
        let tags = TagReader.read(url: URL(fileURLWithPath: path))
        print("TAGS title=\(tags.title ?? "-") artist=\(tags.artist ?? "-") album=\(tags.album ?? "-") albumArtist=\(tags.albumArtist ?? "-") track=\(tags.trackNumber.map(String.init) ?? "-") genre=\(tags.genre ?? "-") year=\(tags.year ?? "-") composer=\(tags.composer ?? "-") disc=\(tags.discNumber.map(String.init) ?? "-")")
        print("TAGS artworkBytes=\(tags.artwork?.count ?? 0) sampleRate=\(tags.sampleRate ?? 0) bitDepth=\(tags.bitDepth ?? 0) channels=\(tags.channels ?? 0) duration=\(String(format: "%.2f", tags.duration ?? 0)) replayGain=\(tags.replayGainDB.map { String(format: "%.2f", $0) } ?? "-") peak=\(tags.replayGainPeak.map { String(format: "%.3f", $0) } ?? "-")")
        exit(EXIT_SUCCESS)
    }

    // MARK: Playback checks

    static func runGapless(first: String, second: String) -> Never {
        guard !first.isEmpty, !second.isEmpty else {
            print("GAPLESS error: need two files"); exit(EXIT_FAILURE)
        }
        let engine = PlayerEngine()
        var firstTrack = Track(url: URL(fileURLWithPath: first)); firstTrack.title = "A"
        var secondTrack = Track(url: URL(fileURLWithPath: second)); secondTrack.title = "B"
        engine.setQueue([firstTrack, secondTrack], startAt: 0, autoplay: false)
        engine.crossfadeSeconds = 0
        engine.transitionFadeSeconds = 1.0
        engine.play()
        RunLoop.main.run(until: Date().addingTimeInterval(4.5))
        let gap = engine.lastTransitionGap.map { String(format: "%.1f", $0 * 1000) } ?? "-"
        print("GAPLESS current=\(engine.currentTrack?.title ?? "-") playing=\(engine.isPlaying) gapMs=\(gap)")
        exit(EXIT_SUCCESS)
    }

    static func runCrossfadeTest(first: String, second: String) -> Never {
        guard !first.isEmpty, !second.isEmpty else {
            print("CROSSFADE error: need two files"); exit(EXIT_FAILURE)
        }
        let engine = PlayerEngine()
        var firstTrack = Track(url: URL(fileURLWithPath: first))
        firstTrack.title = "A"
        var secondTrack = Track(url: URL(fileURLWithPath: second))
        secondTrack.title = "B"
        engine.setQueue([firstTrack, secondTrack], startAt: 0, autoplay: false)
        engine.crossfadeSeconds = 1.5
        engine.play()
        RunLoop.main.run(until: Date().addingTimeInterval(3.2))
        print(String(format: "CROSSFADE current=%@ playing=%@ pos=%.2f", engine.currentTrack?.title ?? "-", engine.isPlaying ? "true" : "false", engine.position))
        exit(EXIT_SUCCESS)
    }

    static func runLogoTests(url: String) -> Never {
        let station = RadioStation(name: "Тест", urlString: url)
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            defer { semaphore.signal() }
            let data = await RadioLogoLoader.load(station)
            print("LOGO bytes=\(data?.count ?? 0) image=\(data != nil)")
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        exit(EXIT_SUCCESS)
    }

    static func runRadioTest(url: String) -> Never {
        let engine = PlayerEngine()
        let urlString = url.hasPrefix("http://") || url.hasPrefix("https://")
            ? url
            : URL(fileURLWithPath: url).absoluteString
        let station = RadioStation(name: "Проверка", urlString: urlString)
        engine.playRadio(station)
        RunLoop.main.run(until: Date().addingTimeInterval(6))
        print("RADIO station=\(engine.currentStation?.name ?? "-") playing=\(engine.isPlaying) trackEmpty=\(engine.currentTrack == nil) artist=\(engine.radioArtist ?? "-") track=\(engine.radioTrack ?? "-") error=\(engine.errorMessage ?? "-")")
        engine.pause()
        print("RADIO paused=\(!engine.isPlaying)")
        exit(EXIT_SUCCESS)
    }

    @MainActor
    static func runPlaylistImportTest(path: String, name: String) -> Never {
        guard !path.isEmpty else {
            print("PLAYLIST error: need folder path"); exit(EXIT_FAILURE)
        }
        guard ProcessInfo.processInfo.environment["CEDAR_LIBRARY_DIR"] != nil else {
            print("PLAYLIST error: set CEDAR_LIBRARY_DIR")
            exit(EXIT_FAILURE)
        }
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            defer { semaphore.signal() }
            let library = Library()
            let playlist = library.createPlaylist(named: name)
            let imported = await library.importFiles([URL(fileURLWithPath: path)], into: playlist.id)
            let inPlaylist = library.playlists.first { $0.id == playlist.id }?.trackIDs.count ?? -1

            // Adding a selection must not depend on search.
            library.searchText = "zzz"
            let second = library.createPlaylist(named: "Второй")
            library.add(Set(library.tracks.map(\.id)), to: second.id)
            let inSecond = library.playlists.first { $0.id == second.id }?.trackIDs.count ?? -1
            library.searchText = ""

            print("PLAYLIST name=\(name) imported=\(imported.count) inPlaylist=\(inPlaylist) all=\(library.tracks.count) secondUnderSearch=\(inSecond)")
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(Self.playlistSettleDelay))
        exit(EXIT_SUCCESS)
    }

    static func runCoverTest(artist: String, album: String) -> Never {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            defer { semaphore.signal() }
            do {
                let candidates = try await CoverArtService.shared.search(artist: artist, album: album)
                print("COVER count=\(candidates.count)")
                for candidate in candidates.prefix(6) {
                    print("  \(candidate.source) | \(candidate.artist) | \(candidate.album) | bytes=\(candidate.imageData.count)")
                }
            } catch {
                print("COVER failed: \(error.localizedDescription)")
            }
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        exit(EXIT_SUCCESS)
    }

    @MainActor
    static func runAlbumsTest(path: String) -> Never {
        let library = Library()
        let url = URL(fileURLWithPath: path)
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            defer { semaphore.signal() }
            await library.importFiles([url])
            for album in AlbumGroup.group(library.tracks) {
                print("ALBUM \(album.title) | \(album.artist) | tracks=\(album.tracks.count) | dur=\(Int(album.duration)) | art=\(album.artwork?.count ?? 0)")
                for track in album.tracks {
                    print("   \(track.trackNumber). \(track.displayTitle) — \(track.displayArtist)")
                }
            }
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        exit(EXIT_SUCCESS)
    }

    @MainActor
    static func runNowPlayingTest(path: String) -> Never {
        let url = URL(fileURLWithPath: path)
        let engine = PlayerEngine()
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            defer { semaphore.signal() }
            let track = await MetadataReader.read(url: url)
            engine.setQueue([track], startAt: 0, autoplay: false)
            NowPlayingService.shared.attach(engine)
            NowPlayingService.shared.refreshNow()

            let info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            print("NP title=\(info[MPMediaItemPropertyTitle] ?? "-")")
            print("NP artist=\(info[MPMediaItemPropertyArtist] ?? "-") album=\(info[MPMediaItemPropertyAlbumTitle] ?? "-")")
            print(String(format: "NP elapsed=%.2f duration=%.2f rate=%.1f artwork=%@",
                         (info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double) ?? -1,
                         (info[MPMediaItemPropertyPlaybackDuration] as? Double) ?? -1,
                         (info[MPNowPlayingInfoPropertyPlaybackRate] as? Double) ?? -1,
                         info[MPMediaItemPropertyArtwork] == nil ? "no" : "yes"))
            let remote = MPRemoteCommandCenter.shared()
            print("NP state=\(MPNowPlayingInfoCenter.default().playbackState.rawValue) next=\(remote.nextTrackCommand.isEnabled) seek=\(remote.changePlaybackPositionCommand.isEnabled) toggle=\(remote.togglePlayPauseCommand.isEnabled)")

            engine.play()
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        // `play()` starts asynchronously and Now Playing refreshes on a
        // separate main-actor hop; wait for both instead of a fixed sleep.
        let started = Self.waitUntil(timeout: Self.nowPlayingStartTimeout) {
            let rate = MPNowPlayingInfoCenter.default()
                .nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0
            return engine.isPlaying && rate > 0
        }
        if !started {
            print("NP warning: playback did not start within "
                  + String(format: "%.1f", Self.nowPlayingStartTimeout) + "s")
        }
        let updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        print(String(format: "NP playing elapsed=%.2f rate=%.1f state=%d",
                     (updated[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double) ?? -1,
                     (updated[MPNowPlayingInfoPropertyPlaybackRate] as? Double) ?? -1,
                     MPNowPlayingInfoCenter.default().playbackState.rawValue))
        exit(EXIT_SUCCESS)
    }

    /// Polls `condition` on the main run loop until it is true or the deadline
    /// passes. Returns true when the condition was met.
    @discardableResult
    private static func waitUntil(timeout: TimeInterval,
                                  pollInterval: TimeInterval = 0.05,
                                  _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(pollInterval))
        } while Date() < deadline
        return condition()
    }

    // MARK: Bench

    static func runBench(tracks: Int?, playlist: Int?) -> Never {
        let count = tracks ?? 10000
        let playlistSize = min(count, playlist ?? 5000)
        var tracks: [Track] = []
        tracks.reserveCapacity(count)
        for index in 0..<count {
            var track = Track(url: URL(fileURLWithPath: "/tmp/bench/\(index).flac"))
            track.title = "Track \(index)"
            track.artist = "Artist \(index % 100)"
            track.album = "Album \(index % 250)"
            track.duration = 120 + Double(index % 240)
            track.addedAt = Date(timeIntervalSince1970: Double(index))
            tracks.append(track)
        }
        let library = Library(testTracks: tracks)
        var playlist = Playlist(name: "Bench")
        playlist.trackIDs = tracks.prefix(playlistSize).map(\.id)
        library.playlists = [playlist]

        func measure(_ name: String, iterations: Int, _ body: () -> Int) -> Double {
            _ = body()
            let start = Date()
            var sink = 0
            for _ in 0..<iterations { sink &+= body() }
            let ms = Date().timeIntervalSince(start) / Double(iterations) * 1000
            print(String(format: "BENCH %@ avg=%.2f ms sink=%d", name, ms, sink))
            return ms
        }

        print("BENCH tracks=\(count) playlist=\(playlistSize)")
        // Regression gates: a jump above these averages means the library hot
        // path regressed, and CI fails loudly instead of printing a number.
        struct Gate {
            let name: String
            let limitMs: Double
        }
        let gates: [Gate] = [
            Gate(name: "visibleTracks", limitMs: 0.5),
            Gate(name: "playlistTracks", limitMs: 1.0),
            Gate(name: "sortedPlaylistQuery", limitMs: 5.0),
            Gate(name: "querySearchCold", limitMs: 5.0)
        ]
        var failedGates: [String] = []
        var results: [String: Double] = [:]
        results["visibleTracks"] = measure("visibleTracks", iterations: 20) { library.visibleTracks.count }
        results["playlistTracks"] = measure("playlistTracks", iterations: 20) { library.tracks(in: playlist).count }
        results["sortedPlaylistQuery"] = measure("sortedPlaylistQuery", iterations: 20) {
            let list = library.tracks(in: playlist).sorted {
                $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
            }
            return list.count
        }
        var searchCounter = 0
        results["querySearchCold"] = measure("querySearchCold", iterations: 20) {
            searchCounter += 1
            return library.query(filterID: "all",
                                 search: "Track \(searchCounter)",
                                 sortKey: .title,
                                 ascending: true).tracks.count
        }
        for gate in gates {
            if let value = results[gate.name], value > gate.limitMs {
                failedGates.append("\(gate.name)=\(String(format: "%.2f", value))ms (limit \(gate.limitMs)ms)")
            }
        }
        if !failedGates.isEmpty {
            print("BENCH FAILED: \(failedGates.joined(separator: ", "))")
            exit(EXIT_FAILURE)
        }
        exit(EXIT_SUCCESS)
    }

    // MARK: UI snapshots

    private static func snapshotView(_ name: String, scheme: ColorScheme) -> AnyView {
        let engine = PlayerEngine()
        engine.isEQEnabled = true
        engine.apply(preset: PlayerEngine.presets[0])
        var tracks: [Track] = []
        for index in 0..<6 {
            var track = Track(url: URL(fileURLWithPath: "/tmp/snapshot-track-\(index).flac"))
            track.title = "Трек \(index + 1)"
            track.artist = "Исполнитель"
            track.album = "Альбом"
            track.duration = 180 + Double(index) * 12
            track.rating = index % 6
            tracks.append(track)
        }
        let library = Library(testTracks: tracks)

        let base: AnyView
        switch name {
        case "player":
            base = AnyView(PlayerPane().environmentObject(engine).environmentObject(library))
        case "playlist":
            base = AnyView(PlaylistPane(scrolling: false)
                .environmentObject(engine)
                .environmentObject(engine.status)
                .environmentObject(library)
                .environment(\.player, engine))
        case "equalizer":
            base = AnyView(EqualizerView().environmentObject(engine))
        case "vu":
            base = AnyView(AnalogVUMeterView(preview: VULevels(left: 0.70, right: 0.52,
                                                              peakLeft: 0.98, peakRight: 0.60))
                .environmentObject(engine))
        case "mini":
            base = AnyView(MiniPlayerView().environmentObject(engine).environmentObject(library))
        case "menubar":
            base = AnyView(MenuBarPlayerView().environmentObject(engine).environmentObject(library))
        default:
            base = AnyView(EmptyView())
        }
        return AnyView(base.preferredColorScheme(scheme))
    }

    private struct SnapshotSize {
        let name: String
        let width: CGFloat
        let height: CGFloat
    }

    private static let snapshotSizes: [SnapshotSize] = [
        SnapshotSize(name: "player", width: Theme.Layout.width, height: Theme.Layout.playerHeight),
        SnapshotSize(name: "playlist", width: Theme.Layout.width, height: Theme.Layout.playlistHeight),
        SnapshotSize(name: "equalizer", width: 760, height: 640),
        SnapshotSize(name: "vu", width: 520, height: 300),
        SnapshotSize(name: "mini", width: 320, height: 96),
        SnapshotSize(name: "menubar", width: 300, height: 170)
    ]

    static func runSnapshots(path: String) -> Never {
        let directory = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // Snapshot preferences are temporary: restore the previous values after
        // rendering so the real user settings are untouched.
        let defaults = UserDefaults.standard
        let snapshotKeys = ["meterStyle", "appLanguage", "playlistFilter", "sortKey", "playlistSortAscending"]
        let previous = snapshotKeys.reduce(into: [String: Any]()) { result, key in
            if let value = defaults.object(forKey: key) { result[key] = value }
        }
        let keysToRemove = snapshotKeys.filter { previous[$0] == nil }
        defer {
            for (key, value) in previous { defaults.set(value, forKey: key) }
            for key in keysToRemove { defaults.removeObject(forKey: key) }
            Theme.forcedDark = nil
        }
        defaults.set("segments", forKey: "meterStyle")
        defaults.set("ru", forKey: "appLanguage")
        defaults.set("all", forKey: "playlistFilter")
        defaults.set(SortKey.added.rawValue, forKey: "sortKey")
        defaults.set(true, forKey: "playlistSortAscending")

        var written = 0
        for size in snapshotSizes {
            for scheme in [ColorScheme.dark, .light] {
                let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                Theme.forcedDark = scheme == .dark
                let view = snapshotView(size.name, scheme: scheme)
                let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
                renderer.scale = 2
                let rendered: CGImage?
                if let appearance {
                    var image: CGImage?
                    appearance.performAsCurrentDrawingAppearance {
                        image = renderer.cgImage
                    }
                    rendered = image
                } else {
                    rendered = renderer.cgImage
                }
                guard let cgImage = rendered,
                      let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else {
                    print("SNAPSHOTS failed=\(size.name)-\(scheme)")
                    continue
                }
                let file = directory.appendingPathComponent("\(size.name)-\(scheme == .dark ? "dark" : "light").png")
                try? png.write(to: file)
                written += 1
            }
        }
        Theme.forcedDark = nil
        print("SNAPSHOTS dir=\(directory.path) files=\(written)")
        exit(EXIT_SUCCESS)
    }

    static func runSnapshotCompare(output: String, baseline: String) -> Never {
        guard !output.isEmpty, !baseline.isEmpty else {
            print("SNAPSHOT error: need output and baseline directories"); exit(EXIT_FAILURE)
        }
        let fm = FileManager.default
        let outputDir = URL(fileURLWithPath: output)
        let baselineDir = URL(fileURLWithPath: baseline)
        guard let files = try? fm.contentsOfDirectory(at: baselineDir, includingPropertiesForKeys: nil) else {
            print("SNAPSHOT COMPARE error: baseline directory not found")
            exit(EXIT_FAILURE)
        }
        var failures = 0
        var compared = 0
        for expected in files.filter({ $0.pathExtension == "png" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let actual = outputDir.appendingPathComponent(expected.lastPathComponent)
            guard fm.fileExists(atPath: actual.path) else {
                print("SNAPSHOT missing=\(expected.lastPathComponent)")
                failures += 1
                continue
            }
            guard let diff = imageDifference(expected, actual) else {
                print("SNAPSHOT unreadable=\(expected.lastPathComponent)")
                failures += 1
                continue
            }
            compared += 1
            let percent = diff * 100
            print(String(format: "SNAPSHOT %@ diff=%.2f%%", expected.lastPathComponent, percent))
            if percent > Self.snapshotDiffThreshold * 100 { failures += 1 }
        }
        print("SNAPSHOT COMPARE files=\(compared) failures=\(failures)")
        exit(failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    /// Images differing by more than this fraction fail the compare.
    private static let snapshotDiffThreshold = 0.10

    /// Mean brightness difference after scaling to 64×64; tolerates font smoothing.
    private static func imageDifference(_ lhs: URL, _ rhs: URL) -> Double? {
        guard let left = graySamples(lhs), let right = graySamples(rhs) else { return nil }
        var sum = 0
        for index in 0..<min(left.count, right.count) {
            sum += abs(Int(left[index]) - Int(right[index]))
        }
        return Double(sum) / Double(min(left.count, right.count)) / 255
    }

    private static func graySamples(_ url: URL) -> [UInt8]? {
        guard let image = NSImage(contentsOf: url),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = 64
        var samples = [UInt8](repeating: 0, count: side * side)
        let succeeded: Bool = samples.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress,
                  let context = CGContext(data: baseAddress,
                                          width: side,
                                          height: side,
                                          bitsPerComponent: 8,
                                          bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return succeeded ? samples : nil
    }

    // MARK: Doctor

    static func runDoctor() -> Never {
        let fm = FileManager.default
        let support = ProcessInfo.processInfo.environment["CEDAR_LIBRARY_DIR"].map { URL(fileURLWithPath: $0) }
            ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CedarPlayer")
        print("DOCTOR data=\(support.path)")

        var problems = 0
        let probe = support.appendingPathComponent(".write-test")
        do {
            try Data("ok".utf8).write(to: probe)
            try fm.removeItem(at: probe)
            print("DOCTOR writable=true")
        } catch {
            print("DOCTOR writable=false error=\(error.localizedDescription)")
            problems += 1
        }

        let libraryURL = support.appendingPathComponent("library.json")
        var artworkIDs = Set<String>()
        // Reuse the real Codable schema instead of hand-rolled JSONSerialization,
        // so a schema change cannot silently break the diagnostic.
        if let data = try? Data(contentsOf: libraryURL) {
            if let libraryFile = try? JSONDecoder().decode(Library.LibraryFile.self, from: data) {
                let tracks = libraryFile.tracks
                let playlists = libraryFile.playlists ?? []
                let stations = libraryFile.stations ?? []
                let folders = libraryFile.watchFolders ?? []
                let urls: [URL] = tracks.map(\.url)
                let missingURLs = urls.filter { !fm.fileExists(atPath: $0.path) }
                let offlineVolumes = Set(missingURLs.compactMap { url -> String? in
                    let parts = url.pathComponents
                    guard parts.count > 2, parts[1] == "Volumes" else { return nil }
                    let root = "/Volumes/\(parts[2])"
                    return fm.fileExists(atPath: root) ? nil : root
                })
                let missingOnMounted = missingURLs.filter { url in
                    !offlineVolumes.contains { url.path.hasPrefix($0 + "/") }
                }
                let missing = missingURLs
                for track in tracks {
                    if let key = track.artworkID { artworkIDs.insert(key) }
                }
                print("DOCTOR library bytes=\(data.count) tracks=\(tracks.count) playlists=\(playlists.count) stations=\(stations.count) watch=\(folders.count)")
                print("DOCTOR missingFiles=\(missing.count) offlineVolumes=\(offlineVolumes.sorted().joined(separator: ","))")
                let missingWatch = folders.filter { !fm.fileExists(atPath: $0) }
                if !missingWatch.isEmpty { print("DOCTOR missingWatchFolders=\(missingWatch.count)") }
                if !missingOnMounted.isEmpty {
                    print("DOCTOR missingOnMounted=\(missingOnMounted.count)")
                    problems += 1
                }
            } else {
                print("DOCTOR library corrupt")
                problems += 1
            }
        } else {
            print("DOCTOR library absent (пустая библиотека)")
        }

        let artworkDir = support.appendingPathComponent("Artwork")
        let files = (try? fm.contentsOfDirectory(at: artworkDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let size = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        let orphan = files.map(\.lastPathComponent).filter { !artworkIDs.contains($0) }
        if !orphan.isEmpty {
            print("DOCTOR hint: \(orphan.count) orphaned artwork file(s); run --clean-artwork")
        }
        print("DOCTOR artwork files=\(files.count) bytes=\(size) orphan=\(orphan.count)")

        let defaults = UserDefaults.standard
        print("DOCTOR eq=\(defaults.bool(forKey: "eqEnabled")) replayGain=\(defaults.bool(forKey: "replayGainEnabled")) crossfade=\(defaults.object(forKey: "crossfadeSeconds") as? Double ?? 0) fade=\(defaults.object(forKey: "transitionFadeSeconds") as? Double ?? 1)")
        print(problems == 0 ? "DOCTOR result=ok" : "DOCTOR result=issues=\(problems)")
        exit(problems == 0 ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    // MARK: Watch / render

    static func runWatchTest(folder: String, file: String) -> Never {
        guard ProcessInfo.processInfo.environment["CEDAR_LIBRARY_DIR"] != nil else {
            print("WATCH error: set CEDAR_LIBRARY_DIR")
            exit(EXIT_FAILURE)
        }
        guard !folder.isEmpty, !file.isEmpty else {
            print("WATCH error: need folder and file"); exit(EXIT_FAILURE)
        }
        let library = Library()
        let folderURL = URL(fileURLWithPath: folder)
        library.addWatchFolder(folderURL)
        let source = URL(fileURLWithPath: file)
        let target = folderURL.appendingPathComponent("watch-added-" + source.lastPathComponent)
        try? FileManager.default.copyItem(at: source, to: target)
        RunLoop.main.run(until: Date().addingTimeInterval(4.0))
        print("WATCH tracks=\(library.tracks.count) status=\(library.statusMessage ?? "-")")
        exit(EXIT_SUCCESS)
    }

    /// Renders a single UI variant to PNG offscreen (for layout checks).
    /// Requires CEDAR_LIBRARY_DIR to avoid touching the working library.
    /// Selects the variant with CEDAR_RENDER_VU / CEDAR_RENDER_EQ /
    /// CEDAR_RENDER_MINI / CEDAR_RENDER_SPECTROGRAM; without any of these the
    /// combined player + playlist window is rendered.
    static func runRenderUITest(path: String) -> Never {
        guard ProcessInfo.processInfo.environment["CEDAR_LIBRARY_DIR"] != nil else {
            print("RENDER error: set CEDAR_LIBRARY_DIR")
            exit(EXIT_FAILURE)
        }
        let semaphore = DispatchSemaphore(value: 0)
        let scheme: ColorScheme? = {
            switch ProcessInfo.processInfo.environment["CEDAR_APPEARANCE"] {
            case "light": return .light
            case "dark": return .dark
            default: return nil
            }
        }()
        Task { @MainActor in
            defer { semaphore.signal() }
            let ok = await renderUIImage(path: path, scheme: scheme)
            if !ok {
                print("render-ui: не удалось отрисовать")
            }
        }
        while semaphore.wait(timeout: .now()) == .timedOut {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        exit(EXIT_SUCCESS)
    }

    /// Shared demo state for the offscreen renders: an engine with one playing
    /// track and a small sample library (M83 demo tracks, artwork optional).
    @MainActor
    private static func renderUIDemoState() async -> (PlayerEngine, Library) {
        let engine = PlayerEngine()
        let library = Library()

        let art = try? Data(contentsOf: URL(fileURLWithPath: "/tmp/cover-test.png"))
        var sample: [Track] = []
        let names = ["Midnight City", "Reunion", "Wait", "Outro"]
        for (index, name) in names.enumerated() {
            var track = Track(url: URL(fileURLWithPath: "/tmp/cedar-ui-demo-\(index).flac"))
            track.title = name
            track.artist = "M83"
            track.album = "Hurry Up, We're Dreaming"
            track.duration = 243
            track.artwork = art
            sample.append(track)
        }
        if ProcessInfo.processInfo.environment["CEDAR_RENDER_MISSING"] != nil, sample.count > 1 {
            sample[1].isMissing = true
        }
        let demoURL = URL(fileURLWithPath: "/tmp/cedar-render-demo.wav")
        if !FileManager.default.fileExists(atPath: demoURL.path),
           let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2),
           let demoFile = try? AVAudioFile(forWriting: demoURL, settings: format.settings),
           let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100 * 2) {
            buffer.frameLength = 44100 * 2
            try? demoFile.write(from: buffer)
        }
        var current = Track(url: demoURL)
        current.title = "Midnight City"
        current.artist = "M83"
        current.album = "Hurry Up, We're Dreaming"
        current.sampleRate = 44100
        current.bitDepth = 16
        current.channels = 2
        current.duration = 243
        if ProcessInfo.processInfo.environment["CEDAR_RENDER_NO_ART"] == nil {
            current.artwork = art
        }
        library.tracks = [current] + sample.dropFirst()
        engine.setQueue([current], startAt: 0, autoplay: true)
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        if let style = ProcessInfo.processInfo.environment["CEDAR_RENDER_STYLE"] {
            UserDefaults.standard.set(style, forKey: "meterStyle")
        }

        // Render-scoped defaults: restore the developer's previous settings
        // after the process exits so CEDAR_RENDER_STYLE does not leak into
        // the real preferences.
        let defaults = UserDefaults.standard
        let styleKey = "meterStyle"
        let previousStyle = defaults.string(forKey: styleKey)
        defer {
            if let previousStyle {
                defaults.set(previousStyle, forKey: styleKey)
            } else {
                defaults.removeObject(forKey: styleKey)
            }
        }
        return (engine, library)
    }

    /// Renders with the given drawing appearance scoped to the synchronous
    /// render call. Replaces the deprecated global `NSAppearance.current`.
    private static func renderImage(_ view: some View,
                                    appearance: NSAppearance? = nil) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let appearance else { return renderer.cgImage }
        var image: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            image = renderer.cgImage
        }
        return image
    }

    private static func writePNG(_ image: CGImage, to path: String) {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
    }

    @MainActor
    private static func renderUIImage(path: String, scheme: ColorScheme?) async -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let renderAppearance: NSAppearance? = {
            switch scheme {
            case .dark: return NSAppearance(named: .darkAqua)
            case .light: return NSAppearance(named: .aqua)
            default: return nil
            }
        }()

        // VU and EQ render their own preview/preset state; only Mini, the
        // spectrogram and the main layout need renderUIDemoState().
        if environment["CEDAR_RENDER_VU"] != nil {
            let vuEngine = PlayerEngine()
            let vuView = AnalogVUMeterView(preview: VULevels(left: 0.88, right: 0.55,
                                                             peakLeft: 0.98, peakRight: 0.60))
                .environmentObject(vuEngine)
                .preferredColorScheme(scheme)
                .frame(width: 520, height: 300)
            guard let cg = renderImage(vuView, appearance: renderAppearance) else { return false }
            writePNG(cg, to: path)
            print("render-ui vu: \(path)")
            return true
        }

        if environment["CEDAR_RENDER_EQ"] != nil {
            let eqEngine = PlayerEngine()
            eqEngine.apply(preset: PlayerEngine.presets[1])
            let eqView = EqualizerView()
                .environmentObject(eqEngine)
                .preferredColorScheme(scheme)
                .frame(width: 760, height: 540)
            guard let cg = renderImage(eqView, appearance: renderAppearance) else { return false }
            writePNG(cg, to: path)
            print("render-ui eq: \(path)")
            return true
        }

        if environment["CEDAR_RENDER_MINI"] != nil {
            let (engine, library) = await renderUIDemoState()
            let mini = MiniPlayerView()
                .environmentObject(library)
                .environmentObject(engine)
                .preferredColorScheme(scheme)
                .frame(width: 372, height: 96)
            guard let cg = renderImage(mini, appearance: renderAppearance) else { return false }
            writePNG(cg, to: path)
            print("render-ui mini: \(path)")
            return true
        }

        if environment["CEDAR_RENDER_SPECTROGRAM"] != nil {
            let engine = PlayerEngine()
            let store = SpectrogramStore()
            for _ in 0..<64 {
                store.append(Array(repeating: Float.random(in: 0...1), count: SpectrumAnalyzer.bandCount))
            }
            let spectrogram = SpectrogramView(store: store)
                .environmentObject(engine)
                .preferredColorScheme(scheme)
                .frame(width: 680, height: 420)
            guard let cg = renderImage(spectrogram, appearance: renderAppearance) else { return false }
            writePNG(cg, to: path)
            print("render-ui spectrogram: \(path)")
            return true
        }

        let (engine, library) = await renderUIDemoState()
        let view = VStack(spacing: 0) {
            PlayerPane()
            Divider().overlay(Theme.separator)
            PlaylistPane(scrolling: false)
                .frame(height: 299)
        }
        .environmentObject(library)
        .environmentObject(engine)
        .environmentObject(engine.status)
        .environment(\.player, engine)
        .preferredColorScheme(scheme)
        .frame(width: Theme.Layout.width, height: Theme.Layout.defaultHeight)
        .background(Theme.background)
        guard let cgImage = renderImage(view, appearance: renderAppearance) else { return false }
        writePNG(cgImage, to: path)
        print("render-ui: \(path) \(cgImage.width)x\(cgImage.height)")
        return true
    }
}