import Foundation
import AppKit
import UniformTypeIdentifiers
import Combine
import AVFoundation
import ImageIO

/// Library: tracks, playlists, search, sorting and state persistence.
@MainActor
final class Library: ObservableObject {

    @Published var tracks: [Track] = [] {
        didSet {
            revision &+= 1
            scheduleSave()
        }
    }
    @Published var playlists: [Playlist] = [] {
        didSet {
            revision &+= 1
            scheduleSave()
        }
    }
    @Published var smartCollections: [SmartCollection] = [] {
        didSet {
            revision &+= 1
            scheduleSave()
        }
    }
    @Published var stations: [RadioStation] = [] {
        didSet { scheduleSave() }
    }
    @Published var watchFolders: [URL] = [] {
        didSet {
            scheduleSave()
            watcher.watch(watchFolders)
        }
    }
    @Published var searchText: String = ""
    @Published var sortKey: SortKey = .added {
        didSet { UserDefaults.standard.set(sortKey.rawValue, forKey: "sortKey") }
    }
    @Published var sortAscending: Bool = true
    @Published var isImporting = false
    @Published var statusMessage: String?
    @Published private(set) var canUndoRemove = false
    private var lastRemoval: (tracks: [Track], playlists: [Playlist])?

    /// Grows on any track or playlist change; key for the query cache.
    private var revision = 0

    /// List query result: tracks, artwork state and cached totals.
    struct TrackListResult {
        let tracks: [Track]
        let mixedArtwork: Bool
        let totalDuration: TimeInterval
        let totalSize: Double
    }

    private struct QueryKey: Hashable {
        var filterID: String
        var search: String
        var sortKey: SortKey
        var ascending: Bool
        var revision: Int
    }

    private var queryCache: [QueryKey: TrackListResult] = [:]
    private var queryOrder: [QueryKey] = []
    private var indexRevision = -1
    private var tracksByID: [UUID: Track] = [:]
    private var searchIndex: [UUID: String] = [:]

    private var saveWorkItem: DispatchWorkItem?
    /// Set on the main actor whenever state changes; cleared when a snapshot is
    /// encoded. `flush()` uses it to skip redundant work and to stay idempotent
    /// when called from both `applicationShouldTerminate` and
    /// `applicationWillTerminate`.
    private var needsSave = false
    private let watcher = FolderWatcher()
    private var importTask: Task<Void, Never>?
    /// Background artwork lookup started after an import; cancelled with it.
    private var artworkTask: Task<Void, Never>?
    /// Number of overlapping importFiles calls; isImporting is true while > 0.
    private var importDepth = 0
    private var isRepairingArtwork = false

    private static let supportDirectory: URL = {
        if let custom = ProcessInfo.processInfo.environment["CEDAR_LIBRARY_DIR"], !custom.isEmpty {
            let base = URL(fileURLWithPath: custom, isDirectory: true)
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            return base
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CedarPlayer", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    static var dataDirectory: URL { supportDirectory }
    private static var storeURL: URL { supportDirectory.appendingPathComponent("library.json") }
    /// Serial writer: debounced saves and the synchronous quit flush go through
    /// one queue, so a late async write can never overwrite a newer flush.
    private static let storeQueue = DispatchQueue(label: "cedar.library.store", qos: .utility)

    /// On-disk snapshot used for writing. Internal so the schema round-trip
    /// test can compare it with `LibraryFile`; keep the two in sync.
    struct Store: Codable {
        var tracks: [Track]
        var playlists: [Playlist]
        var stations: [RadioStation]?
        var watchFolders: [String]?
        var smartCollections: [SmartCollection]?
    }

    /// Public Codable mirror of the on-disk library used by `--doctor`.
    /// Kept in sync with `Store`; the diagnostic decodes through the real
    /// schema instead of parsing JSON by hand.
    struct LibraryFile: Codable {
        var tracks: [Track]
        var playlists: [Playlist]?
        var stations: [RadioStation]?
        var watchFolders: [String]?
        var smartCollections: [SmartCollection]?
    }

    private var isTestInstance = false

    /// Test instance: does not read or write the working library.
    init(testTracks: [Track] = []) {
        isTestInstance = true
        tracks = testTracks
    }

    init() {
        if let raw = UserDefaults.standard.string(forKey: "sortKey"), let key = SortKey(rawValue: raw) {
            sortKey = key
        }
        load()
        watcher.onChange = { [weak self] folder in
            guard let self else { return }
            Task { @MainActor in
                let previous = self.statusMessage
                let imported = await self.importFiles([folder])
                if imported.isEmpty { self.statusMessage = previous }
            }
        }
        watcher.watch(watchFolders)
        repairArtwork()
    }

    // MARK: Storage

    private func load() {
        guard let data = try? Data(contentsOf: Self.storeURL) else { return }
        guard let store = try? JSONDecoder().decode(Store.self, from: data) else { return }
        var loaded = store.tracks
        for index in loaded.indices where !FileManager.default.fileExists(atPath: loaded[index].url.path) {
            loaded[index].isMissing = true
        }
        tracks = loaded
        playlists = store.playlists
        smartCollections = store.smartCollections ?? []
        stations = store.stations ?? []
        watchFolders = (store.watchFolders ?? []).map { URL(fileURLWithPath: $0) }
    }

    private func scheduleSave() {
        guard !isTestInstance else { return }
        needsSave = true
        saveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Snapshot on the main actor so the JSON never mixes state from
            // two different moments; serialization happens off the main thread.
            Task { @MainActor in
                // A flush may have persisted everything while this item was queued.
                guard self.needsSave else { return }
                let store = Store(tracks: self.tracks,
                                  playlists: self.playlists,
                                  stations: self.stations,
                                  watchFolders: self.watchFolders.map(\.path),
                                  smartCollections: self.smartCollections)
                let payload = try? JSONEncoder().encode(store)
                let artworkKeys = self.artworkKeysToKeep(store: store)
                // Artwork without a cache ID is written by the writer queue:
                // ArtworkCache.store performs synchronous disk I/O.
                let pendingArtwork = store.tracks
                    .filter { $0.artworkID == nil }
                    .compactMap(\.artwork)
                let writeURL = Self.storeURL
                if payload != nil { self.needsSave = false }
                Self.storeQueue.async {
                    guard let payload else { return }
                    try? payload.write(to: writeURL, options: .atomic)
                    var keys = artworkKeys
                    for data in pendingArtwork {
                        if let key = ArtworkCache.shared.store(data) { keys.insert(key) }
                    }
                    ArtworkCache.shared.prune(keeping: keys)
                }
            }
        }
        saveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Synchronously persists the current state to disk on the caller's actor.
    /// Used before termination so a pending debounced save cannot lose the
    /// last changes; never called from the hot path. Idempotent: repeated calls
    /// (applicationShouldTerminate → applicationWillTerminate) write only while
    /// state is unsaved, so the safety net costs nothing after a successful flush.
    ///
    /// `storeQueue.sync` blocks the caller — the main actor on quit — for the
    /// duration of the write. A short freeze at exit (tens of ms for a large
    /// library) is deliberate: it is better than losing the last edits.
    func flush() {
        guard !isTestInstance, needsSave else { return }
        saveWorkItem?.cancel()
        saveWorkItem = nil
        let store = Store(tracks: tracks,
                          playlists: playlists,
                          stations: stations,
                          watchFolders: watchFolders.map(\.path),
                          smartCollections: smartCollections)
        guard let payload = try? JSONEncoder().encode(store) else { return }
        // Wait for any already enqueued write so this snapshot lands last.
        var written = false
        Self.storeQueue.sync {
            do {
                try payload.write(to: Self.storeURL, options: .atomic)
                written = true
            } catch {
                // Best effort on quit; willTerminate retries while still dirty.
            }
        }
        if written { needsSave = false }
    }

    /// Cache keys referenced by the snapshot. Artwork without an ID is cached
    /// on the writer queue (see `scheduleSave`), never on the main actor.
    private func artworkKeysToKeep(store: Store) -> Set<String> {
        var keys = Set(store.tracks.compactMap { $0.artworkID })
        keys.formUnion((store.stations ?? []).compactMap { $0.logoID })
        return keys
    }

    // MARK: List

    var visibleTracks: [Track] {
        query(filterID: "all", search: searchText, sortKey: sortKey, ascending: sortAscending).tracks
    }

    private func ensureIndex() {
        guard indexRevision != revision else { return }
        tracksByID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        searchIndex = Dictionary(uniqueKeysWithValues: tracks.map { track in
            (track.id, "\(track.displayTitle)\n\(track.artist)\n\(track.album)\n\(track.url.lastPathComponent)".lowercased())
        })
        indexRevision = revision
    }

    private func trackMap() -> [UUID: Track] {
        ensureIndex()
        return tracksByID
    }

    /// Shared query for the playlist pane and library window.
    /// The cache is valid until the library, search, sorting or filter changes.
    func query(filterID: String, search: String, sortKey: SortKey, ascending: Bool) -> TrackListResult {
        let key = QueryKey(filterID: filterID,
                           search: search,
                           sortKey: sortKey,
                           ascending: ascending,
                           revision: revision)
        if let cached = queryCache[key] {
            return cached
        }

        var list: [Track]
        if filterID == "all" {
            list = tracks
        } else if filterID.hasPrefix("smart:"),
                  let rule = SmartRule(rawValue: String(filterID.dropFirst(6))) {
            list = rule.filter(tracks)
        } else if filterID.hasPrefix("smartset:"),
                  let id = UUID(uuidString: String(filterID.dropFirst(9))),
                  let collection = smartCollections.first(where: { $0.id == id }) {
            list = collection.filter(tracks)
        } else if let playlist = playlists.first(where: { $0.id.uuidString == filterID }) {
            let byID = trackMap()
            list = playlist.trackIDs.compactMap { byID[$0] }
        } else {
            list = tracks
        }

        let needle = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            ensureIndex()
            list = list.filter { (searchIndex[$0.id] ?? "").contains(needle) }
        }

        switch sortKey {
        case .manual:
            break
        case .added: list.sort { $0.addedAt < $1.addedAt }
        case .title: list.sort { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        case .artist: list.sort { $0.displayArtist.localizedStandardCompare($1.displayArtist) == .orderedAscending }
        case .album: list.sort { $0.displayAlbum.localizedStandardCompare($1.displayAlbum) == .orderedAscending }
        case .rating:
            list.sort {
                if $0.rating != $1.rating { return $0.rating < $1.rating }
                return $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
            }
        case .duration: list.sort { $0.duration < $1.duration }
        }
        if !ascending { list.reverse() }

        var signatures = Set<String>()
        var withArtwork = 0
        for track in list where track.artwork != nil {
            withArtwork += 1
            signatures.insert(track.artworkID ?? "\(track.album)|\(track.albumArtist)|\(track.artist)")
            if signatures.count > 1 { break }
        }
        var totalDuration: TimeInterval = 0
        var totalSize: Double = 0
        for track in list {
            totalDuration += max(0, track.duration)
            if track.bitrate > 0, track.duration > 0 {
                totalSize += Double(track.bitrate) * track.duration / 8
            }
        }
        let result = TrackListResult(tracks: list,
                                     mixedArtwork: withArtwork > 1 && signatures.count > 1,
                                     totalDuration: totalDuration,
                                     totalSize: totalSize)

        queryCache[key] = result
        // Re-requesting a key must not leave duplicates behind: they would
        // evict a live entry while the same key stays in the order list.
        if let existing = queryOrder.firstIndex(of: key) {
            queryOrder.remove(at: existing)
        }
        queryOrder.append(key)
        if queryOrder.count > 4, let oldest = queryOrder.first {
            queryOrder.removeFirst()
            queryCache.removeValue(forKey: oldest)
        }
        return result
    }

    /// Rechecks file availability and shows the count in the status line.
    func refreshAvailability() {
        var updated = tracks
        var changed = false
        var missing = 0
        for index in updated.indices {
            let isMissing = !FileManager.default.fileExists(atPath: updated[index].url.path)
            if isMissing { missing += 1 }
            if updated[index].isMissing != isMissing {
                updated[index].isMissing = isMissing
                changed = true
            }
        }
        if changed { tracks = updated }
        statusMessage = missing == 0 ? L10n.string("Все файлы на месте") : L10n.format("Недоступно файлов: %ld", missing)
    }

    /// Dialog for choosing a new path for a missing file.
    func presentReplacePanel(for track: Track) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.format("Укажите файл для «%@»", track.displayTitle)
        panel.prompt = L10n.string("Привязать")
        let folder = track.url.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: folder.path) {
            panel.directoryURL = folder
        }
        if panel.runModal() == .OK, let url = panel.url {
            replaceFile(for: track.id, with: url)
        }
    }

    /// Links an existing file to the entry while keeping ratings and artwork.
    func replaceFile(for id: UUID, with url: URL) {
        guard let index = tracks.firstIndex(where: { $0.id == id }) else { return }
        let target = url.standardizedFileURL
        guard FileManager.default.fileExists(atPath: target.path) else { return }
        tracks[index].url = target
        tracks[index].isMissing = false
        statusMessage = L10n.format("Файл привязан: %@", target.lastPathComponent)
    }

    var missingCount: Int {
        tracks.reduce(0) { $0 + ($1.isMissing ? 1 : 0) }
    }

    func track(with id: UUID) -> Track? {
        trackMap()[id]
    }

    func tracks(in playlist: Playlist) -> [Track] {
        let byID = trackMap()
        return playlist.trackIDs.compactMap { byID[$0] }
    }

    // MARK: Import

    /// Repairs artwork cached by older versions (for example, a stray null byte
    /// before the JPEG/PNG payload) by reading the picture again from the file.
    func repairArtwork() {
        guard !isTestInstance, !isRepairingArtwork else { return }
        let candidates = tracks.filter { track in
            guard track.artworkID != nil else { return false }
            guard let data = track.artwork else { return true }
            return !Self.isValidImage(data)
        }
        guard !candidates.isEmpty else { return }

        isRepairingArtwork = true
        Task { @MainActor in
            defer { isRepairingArtwork = false }
            var updated = tracks
            var repaired = 0
            for candidate in candidates {
                guard let index = updated.firstIndex(where: { $0.id == candidate.id }) else { continue }
                let url = updated[index].url
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let tags = await Task.detached(priority: .utility) { TagReader.read(url: url) }.value
                guard let art = tags.artwork,
                      Self.isValidImage(art),
                      let key = ArtworkCache.shared.store(art) else { continue }
                updated[index].artwork = art
                updated[index].artworkID = key
                repaired += 1
            }
            if repaired > 0 {
                tracks = updated
                statusMessage = L10n.format("Исправлено обложек: %ld", repaired)
            }
        }
    }

    private static func isValidImage(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetType(source) != nil
    }

    func presentImportPanel(into playlistID: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff]
        for ext in Track.audioExtensions.union(PlaylistFile.extensions) {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        panel.allowedContentTypes = types
        panel.message = L10n.string("Выберите аудиофайлы или папку с музыкой")
        panel.prompt = L10n.string("Добавить")

        guard panel.runModal() == .OK else { return }
        importURLs(panel.urls, into: playlistID)
    }

    func importURLs(_ urls: [URL], into playlistID: UUID? = nil) {
        importTask?.cancel()
        artworkTask?.cancel()
        importTask = Task { await importFiles(urls, into: playlistID) }
    }

    /// Cancels the current import: tracks already read stay in the library.
    /// A pending artwork lookup for those tracks is cancelled as well.
    func cancelImport() {
        importTask?.cancel()
        artworkTask?.cancel()
    }

    /// Adds files and folders and returns only the newly added tracks.
    /// Broken, empty and duplicate files are skipped and reported.
    @discardableResult
    func importFiles(_ urls: [URL], into playlistID: UUID? = nil) async -> [Track] {
        let fm = FileManager.default
        var files: [URL] = []
        var cueFiles: [URL] = []
        var playlistFailures = 0
        var duplicates = 0
        var ignored = 0
        var unreadableDirectories = 0
        var unreadableNames: [String] = []
        var cueFailures = 0
        var cancelled = false

        var seenPaths = Set<String>()
        func register(_ url: URL) {
            let path = url.standardizedFileURL.path
            guard seenPaths.insert(path).inserted else {
                duplicates += 1
                return
            }
            if url.lastPathComponent.hasPrefix(".") {
                ignored += 1
                return
            }
            if url.pathExtension.lowercased() == "cue" {
                cueFiles.append(url)
            } else {
                files.append(url)
            }
        }

        // Expand M3U/PLS playlists before walking folders.
        var inputs: [URL] = []
        for url in urls {
            if PlaylistFile.isPlaylist(url) {
                let entries = PlaylistFile.parse(url)
                if entries.isEmpty { playlistFailures += 1 }
                inputs.append(contentsOf: entries)
            } else {
                inputs.append(url)
            }
        }

        for url in inputs {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                ignored += 1
                continue
            }
            if isDirectory.boolValue {
                var failed = false
                let enumerator = fm.enumerator(at: url,
                                               includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                               errorHandler: { _, _ in
                                                   failed = true
                                                   return true
                                               })
                if enumerator == nil { unreadableDirectories += 1 }
                while let child = enumerator?.nextObject() as? URL {
                    if PlaylistFile.isPlaylist(child) {
                        let entries = PlaylistFile.parse(child)
                        if entries.isEmpty { playlistFailures += 1 }
                        entries.forEach(register)
                        continue
                    }
                    guard Track.isSupported(child) else { continue }
                    register(child)
                }
                if failed { unreadableDirectories += 1 }
            } else if PlaylistFile.isPlaylist(url) {
                let entries = PlaylistFile.parse(url)
                if entries.isEmpty { playlistFailures += 1 }
                entries.forEach(register)
            } else if Track.isSupported(url) {
                register(url)
            } else {
                ignored += 1
            }
        }

        importDepth += 1
        isImporting = true
        defer {
            importDepth -= 1
            if importDepth == 0 { isImporting = false }
        }
        statusMessage = L10n.string("Читаю метаданные…")

        var imported: [Track] = []
        var referencedAudio: Set<String> = []

        // CUE sheets: one audio file becomes several segment tracks.
        for cueURL in cueFiles {
            if Task.isCancelled { cancelled = true; break }
            guard let sheet = CueParser.parse(url: cueURL) else {
                cueFailures += 1
                continue
            }
            guard let firstFile = sheet.tracks.first?.fileURL,
                  !firstFile.path.isEmpty else {
                cueFailures += 1
                continue
            }
            // Multi-FILE CUEs: every referenced audio file is imported as
            // segment tracks and removed from the regular-file walk.
            var metadataByFile: [String: Track] = [:]
            for audioFile in sheet.audioFiles {
                guard fm.fileExists(atPath: audioFile.path) else {
                    cueFailures += 1
                    continue
                }
                referencedAudio.insert(audioFile.standardizedFileURL.path)
                metadataByFile[audioFile.standardizedFileURL.path] = await MetadataReader.read(url: audioFile)
            }

            for entry in sheet.tracks {
                guard let metadata = metadataByFile[entry.fileURL.standardizedFileURL.path] else {
                    cueFailures += 1
                    continue
                }
                var track = Track(url: entry.fileURL)
                track.title = entry.title.isEmpty ? L10n.format("Трек %ld", entry.number) : entry.title
                track.artist = entry.performer.isEmpty ? sheet.performer : entry.performer
                track.album = sheet.title
                track.albumArtist = sheet.performer
                track.trackNumber = entry.number
                track.cueStart = entry.start
                let end = entry.end ?? metadata.duration
                track.cueEnd = end > entry.start ? end : metadata.duration
                track.duration = max(0, (track.cueEnd ?? metadata.duration) - entry.start)
                track.artwork = metadata.artwork
                track.sampleRate = metadata.sampleRate
                track.bitDepth = metadata.bitDepth
                track.channels = metadata.channels
                imported.append(track)
            }
        }

        // Regular files: skip those already covered by a CUE sheet.
        files = files.filter { !referencedAudio.contains($0.standardizedFileURL.path) }

        let existingKeys = Set(tracks.map { Self.key(for: $0) })
        var knownKeys = existingKeys
        imported = imported.filter { track in
            let key = Self.key(for: track)
            if knownKeys.contains(key) {
                duplicates += 1
                return false
            }
            knownKeys.insert(key)
            return true
        }
        files = files.filter { url in
            if existingKeys.contains(Self.key(for: Track(url: url))) {
                duplicates += 1
                return false
            }
            return true
        }

        for (index, url) in files.enumerated() {
            if Task.isCancelled { cancelled = true; break }

            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size == 0 {
                unreadableNames.append(url.lastPathComponent)
                continue
            }

            guard await Self.canDecode(url: url) else {
                unreadableNames.append(url.lastPathComponent)
                continue
            }
            imported.append(await MetadataReader.read(url: url))
            if index % 8 == 0 || index == files.count - 1 {
                statusMessage = L10n.format("Читаю метаданные: %ld из %ld", index + 1, files.count)
            }
        }

        // Another import may have appended tracks while this one awaited
        // metadata; re-check synchronously on the main actor before merging.
        var mergeKeys = Set(tracks.map { Self.key(for: $0) })
        imported = imported.filter { track in
            let key = Self.key(for: track)
            if mergeKeys.contains(key) {
                duplicates += 1
                return false
            }
            mergeKeys.insert(key)
            return true
        }
        tracks.append(contentsOf: imported)

        // New tracks go straight into the selected playlist, not only into "All Tracks".
        if let playlistID,
           !imported.isEmpty,
           let index = playlists.firstIndex(where: { $0.id == playlistID }) {
            let ids = imported.map(\.id).filter { !playlists[index].trackIDs.contains($0) }
            playlists[index].trackIDs.append(contentsOf: ids)
        }

        var parts: [String] = []
        if cancelled {
            parts.append(L10n.string("Импорт отменён"))
            if !imported.isEmpty {
                parts.append(imported.count == 1 ? L10n.string("Добавлен 1 трек") : L10n.format("Добавлено: %ld", imported.count))
            }
        } else if imported.isEmpty {
            parts.append(L10n.string("Новых треков не найдено"))
        } else {
            parts.append(imported.count == 1 ? L10n.string("Добавлен 1 трек") : L10n.format("Добавлено: %ld", imported.count))
        }
        if duplicates > 0 { parts.append(L10n.format("дубликатов: %ld", duplicates)) }
        if !unreadableNames.isEmpty {
            let preview = unreadableNames.prefix(3).joined(separator: ", ")
            parts.append(L10n.format("не читается: %ld (%@)", unreadableNames.count, preview))
        }
        if cueFailures > 0 { parts.append(L10n.format("CUE с ошибками: %ld", cueFailures)) }
        if playlistFailures > 0 { parts.append(L10n.format("плейлистов с ошибками: %ld", playlistFailures)) }
        if ignored > 0 { parts.append(L10n.format("пропущено: %ld", ignored)) }
        if unreadableDirectories > 0 { parts.append(L10n.format("папок с ошибкой чтения: %ld", unreadableDirectories)) }
        statusMessage = parts.joined(separator: " · ")
        if !cancelled {
            autoFetchArtwork(for: imported)
        }
        return imported
    }

    /// Background artwork search for imported tracks without an image.
    private func autoFetchArtwork(for imported: [Track]) {
        guard !imported.isEmpty else { return }
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: "autoCoverSearch") == nil
            ? true
            : defaults.bool(forKey: "autoCoverSearch")
        guard enabled else { return }

        let missing = imported.filter { $0.artwork == nil && !$0.album.isEmpty }
        guard !missing.isEmpty else { return }
        let groups = Dictionary(grouping: missing) { track in
            "\(track.album)|\(track.albumArtist.isEmpty ? track.artist : track.albumArtist)"
        }
        guard !groups.isEmpty else { return }

        artworkTask?.cancel()
        artworkTask = Task { @MainActor [weak self] in
            var found = 0
            var checked = 0
            for group in groups.values.prefix(20) {
                guard !Task.isCancelled else { return }
                guard let first = group.first else { continue }
                checked += 1
                let artist = first.albumArtist.isEmpty ? first.artist : first.albumArtist
                guard !Task.isCancelled else { return }
                guard let candidate = try? await CoverArtService.shared
                    .search(artist: artist, album: first.album).first else { continue }
                // The lookup outlived the import; do not apply late results.
                guard !Task.isCancelled, let self else { return }
                let ids = Set(group.map(\.id))
                self.setArtwork(candidate.imageData, for: ids)
                // Tracks may have been removed while the request was running;
                // do not report a cover for a group that no longer exists.
                guard ids.contains(where: { self.track(with: $0) != nil }) else { continue }
                found += 1
                if found == 1 { self.statusMessage = L10n.format("Нашёл обложку: %@", first.album) }
            }
            guard let self, !Task.isCancelled else { return }
            if found > 0 {
                self.statusMessage = L10n.format("Обложки найдены для %ld из %ld альбомов", found, checked)
            } else if checked > 0 {
                self.statusMessage = L10n.format("Обложки не найдены (%ld альбомов)", checked)
            }
        }
    }

    /// Checks that the file really opens with the Core Audio decoder.
    /// `AVAudioFile(forReading:)` is synchronous and can be slow for large
    /// files, so it runs off the main actor.
    private static func canDecode(url: URL) async -> Bool {
        let opens = await Task.detached(priority: .utility) {
            (try? AVAudioFile(forReading: url)) != nil
        }.value
        if opens { return true }
        let asset = AVURLAsset(url: url)
        return (try? await asset.load(.isPlayable)) ?? false
    }

    /// Identity key: file + offset inside the CUE.
    nonisolated static func key(for track: Track) -> String {
        "\(track.url.standardizedFileURL.path)#\(track.cueStart.map { String(format: "%.3f", $0) } ?? "file")"
    }

    /// Sets artwork on the selected tracks (stored in the cache; JSON holds only the key).
    func setArtwork(_ data: Data?, for trackIDs: Set<UUID>) {
        let key = data.flatMap { ArtworkCache.shared.store($0) }
        for index in tracks.indices where trackIDs.contains(tracks[index].id) {
            tracks[index].artwork = data
            tracks[index].artworkID = key
        }
    }

    /// Tracks with the same album and album artist.
    func albumTrackIDs(for track: Track) -> Set<UUID> {
        guard !track.album.isEmpty else { return [] }
        let albumArtist = track.albumArtist.isEmpty ? track.artist : track.albumArtist
        return Set(tracks.filter {
            $0.album == track.album
            && ($0.albumArtist.isEmpty ? $0.artist : $0.albumArtist) == albumArtist
        }.map(\.id))
    }

    /// Updates the library entry after tags were written to the file elsewhere
    /// (e.g. on a background queue). Performs no file I/O itself.
    ///
    /// Artwork is owned by `setArtwork`/`embedArtwork`, and ReplayGain by
    /// `applyReplayGain`; a tag edit carries neither, so both stay untouched.
    @discardableResult
    func applyMetadata(_ edit: TagEdit, to trackID: UUID) -> Track? {
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        tracks[index].title = edit.title
        tracks[index].artist = edit.artist
        tracks[index].album = edit.album
        tracks[index].albumArtist = edit.albumArtist
        tracks[index].trackNumber = edit.trackNumber
        tracks[index].discNumber = edit.discNumber
        tracks[index].genre = edit.genre
        tracks[index].year = edit.year
        tracks[index].composer = edit.composer
        return tracks[index]
    }

    struct MusicBrainzApplyResult {
        var updated = 0
        var tagFailures = 0
        var artworkFailures = 0
    }

    /// Applies MusicBrainz metadata to library entries. Files in formats
    /// without tag writing support are still updated in the library.
    @discardableResult
    func applyMusicBrainz(_ metadata: [UUID: MusicBrainzMetadata],
                          cover: Data?,
                          writeTags: Bool) -> MusicBrainzApplyResult {
        var result = MusicBrainzApplyResult()
        var changed = tracks

        for index in changed.indices {
            guard let value = metadata[changed[index].id] else { continue }
            let track = changed[index]

            if writeTags, TagWriter.supportsWriting(track.url) {
                let edit = TagEdit(title: value.title,
                                   artist: value.artist,
                                   album: value.album,
                                   albumArtist: value.albumArtist,
                                   trackNumber: value.trackNumber,
                                   discNumber: value.discNumber,
                                   genre: track.genre,
                                   year: value.year,
                                   composer: track.composer)
                do {
                    try TagWriter.write(edit, to: track.url)
                } catch {
                    result.tagFailures += 1
                }
            }

            changed[index].title = value.title
            changed[index].artist = value.artist
            changed[index].album = value.album
            changed[index].albumArtist = value.albumArtist
            changed[index].year = value.year
            changed[index].trackNumber = value.trackNumber
            changed[index].discNumber = value.discNumber
            result.updated += 1
        }

        guard result.updated > 0 else { return result }
        tracks = changed

        if let cover {
            let ids = Set(metadata.keys)
            setArtwork(cover, for: ids)
            if writeTags {
                for id in ids {
                    guard let track = track(with: id),
                          TagWriter.supportsWriting(track.url) else { continue }
                    do {
                        try TagWriter.embedArtwork(cover, in: track.url)
                    } catch {
                        result.artworkFailures += 1
                    }
                }
            }
        }

        var status = L10n.format("MusicBrainz: обновлено %ld треков", result.updated)
        if result.tagFailures > 0 {
            status += L10n.format(" · ошибок записи тегов: %ld", result.tagFailures)
        }
        if result.artworkFailures > 0 {
            status += L10n.format(" · ошибок записи обложки: %ld", result.artworkFailures)
        }
        statusMessage = status
        return result
    }

    /// Updates ReplayGain values after a scan. Nil album fields keep the
    /// values already stored in the library.
    @discardableResult
    func applyReplayGain(_ values: [UUID: ReplayGainTags]) -> Int {
        var updated = 0
        var changed = tracks
        for index in changed.indices {
            guard let value = values[changed[index].id] else { continue }
            if let gain = value.trackGainDB {
                changed[index].replayGainDB = gain
            }
            if let peak = value.trackPeak {
                changed[index].replayGainPeak = peak
            }
            if let gain = value.albumGainDB {
                changed[index].replayGainAlbumDB = gain
            }
            if let peak = value.albumPeak {
                changed[index].replayGainAlbumPeak = peak
            }
            updated += 1
        }
        if updated > 0 {
            tracks = changed
            statusMessage = L10n.format("ReplayGain обновлён: %ld треков", updated)
        }
        return updated
    }

    @discardableResult
    func addBookmark(to trackID: UUID,
                     name: String,
                     position: TimeInterval,
                     endPosition: TimeInterval? = nil) -> Track? {
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        let duration = max(0, tracks[index].duration)
        let start = min(max(0, position), duration)
        var end = endPosition.map { min(max($0, start), duration) }
        if let value = end, value <= start + 0.05 { end = nil }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = TrackBookmark(name: trimmed.isEmpty ? L10n.string("Закладка") : trimmed,
                                     position: start,
                                     endPosition: end)
        var changed = tracks
        changed[index].bookmarks.append(bookmark)
        changed[index].bookmarks.sort {
            if $0.position != $1.position { return $0.position < $1.position }
            return $0.createdAt < $1.createdAt
        }
        tracks = changed
        return tracks[index]
    }

    @discardableResult
    func removeBookmark(_ bookmarkID: UUID, from trackID: UUID) -> Track? {
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return nil }
        var changed = tracks
        changed[index].bookmarks.removeAll { $0.id == bookmarkID }
        tracks = changed
        return tracks[index]
    }

    @discardableResult
    func renameBookmark(_ bookmarkID: UUID,
                        in trackID: UUID,
                        to name: String) -> Track? {
        guard let trackIndex = tracks.firstIndex(where: { $0.id == trackID }),
              let bookmarkIndex = tracks[trackIndex].bookmarks.firstIndex(where: { $0.id == bookmarkID })
        else { return nil }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var changed = tracks
        changed[trackIndex].bookmarks[bookmarkIndex].name = trimmed
        tracks = changed
        return tracks[trackIndex]
    }

    /// Track rating 0…5.
    ///
    /// Mutates a copy and assigns once: writing `tracks[index]` in a loop
    /// bumps `revision` and reschedules the debounced save for every track.
    func setRating(_ rating: Int, for ids: Set<UUID>) {
        let clamped = min(max(rating, 0), 5)
        var changed = tracks
        var didChange = false
        for index in changed.indices where ids.contains(changed[index].id) {
            guard changed[index].rating != clamped else { continue }
            changed[index].rating = clamped
            didChange = true
        }
        guard didChange else { return }
        tracks = changed
    }

    func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty, tracks.contains(where: { ids.contains($0.id) }) else { return }
        lastRemoval = (tracks, playlists)
        canUndoRemove = true
        tracks.removeAll { ids.contains($0.id) }
        // Assign once: per-playlist writes would bump revision and reschedule
        // the save for every playlist.
        var changedPlaylists = playlists
        for index in changedPlaylists.indices {
            changedPlaylists[index].trackIDs.removeAll { ids.contains($0) }
        }
        playlists = changedPlaylists
        statusMessage = L10n.format("Удалено треков: %ld · ⌥⌘Z вернёт", ids.count)
    }

    /// Returns the last removal (one action until overwritten).
    func undoRemove() {
        guard let snapshot = lastRemoval else { return }
        tracks = snapshot.tracks
        playlists = snapshot.playlists
        lastRemoval = nil
        canUndoRemove = false
        statusMessage = L10n.string("Удаление отменено")
    }

    // MARK: Watched folders

    func presentWatchFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = L10n.string("Выберите папки, за которыми следить")
        panel.prompt = L10n.string("Следить")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            addWatchFolder(url)
        }
    }

    func addWatchFolder(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard !watchFolders.contains(where: { $0.standardizedFileURL == standardized }) else { return }
        watchFolders.append(standardized)
    }

    func removeWatchFolder(_ url: URL) {
        watchFolders.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
    }

    @discardableResult
    func addStation(name: String, urlString: String, logoURLString: String? = nil) -> RadioStation? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlString.isEmpty, URL(string: urlString) != nil else { return nil }
        let logo = logoURLString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let station = RadioStation(name: name.isEmpty ? URL(string: urlString)?.host ?? L10n.string("Радио") : name,
                                   urlString: urlString,
                                   logoURLString: (logo?.isEmpty ?? true) ? nil : logo)
        stations.append(station)
        fetchStationLogo(station)
        return station
    }

    func stationLogo(_ station: RadioStation) -> Data? {
        guard let id = station.logoID else { return nil }
        return ArtworkCache.shared.data(for: id)
    }

    /// Loads the logo if it is not available yet.
    func ensureStationLogo(_ station: RadioStation) {
        guard station.logoID == nil else { return }
        fetchStationLogo(station)
    }

    private func fetchStationLogo(_ station: RadioStation) {
        Task { @MainActor in
            guard let data = await RadioLogoLoader.load(station),
                  let key = ArtworkCache.shared.store(data),
                  let index = stations.firstIndex(where: { $0.id == station.id }) else { return }
            stations[index].logoID = key
        }
    }

    func removeStation(_ id: UUID) {
        stations.removeAll { $0.id == id }
    }

    // MARK: Playlists

    func createPlaylist(named name: String, unique: Bool = false) -> Playlist {
        let finalName = unique ? uniquePlaylistName(name) : name
        let playlist = Playlist(name: finalName)
        playlists.append(playlist)
        return playlist
    }

    func delete(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
    }

    /// Name assigned to a playlist before it has content.
    static func isPlaceholderName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || [L10n.string("Новый плейлист"), L10n.string("Без названия"), "New Playlist"].contains(trimmed)
    }

    /// "Folder", "Folder 2", "Folder 3" — without collisions with other playlists.
    func uniquePlaylistName(_ base: String, excluding id: UUID? = nil) -> String {
        let trimmed = base.trimmingCharacters(in: .whitespaces)
        let candidate = trimmed.isEmpty ? L10n.string("Плейлист") : trimmed
        var name = candidate
        var index = 2
        while playlists.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            name = "\(candidate) \(index)"
            index += 1
        }
        return name
    }

    func renamePlaylist(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].name = trimmed
    }

    /// Removes tracks from a playlist; files and library entries remain.
    func clearPlaylist(_ id: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[index].trackIDs.removeAll()
    }

    private func tracksUnder(_ folder: URL) -> [Track] {
        let base = folder.standardizedFileURL.path
        return tracks.filter { track in
            let path = track.url.standardizedFileURL.path
            return path == base || path.hasPrefix(base + "/")
        }
    }

    private func playlistIDs(imported: [Track], folder: URL) -> [UUID] {
        var seen = Set<UUID>()
        return (imported + tracksUnder(folder)).map(\.id).filter { seen.insert($0).inserted }
    }

    /// Imports a folder and creates a playlist named after it. Returns nil if there is no audio.
    @discardableResult
    func importFolderAsPlaylist(_ folder: URL) async -> Playlist? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        let imported = await importFiles([folder])
        let ids = playlistIDs(imported: imported, folder: folder)
        guard !ids.isEmpty else {
            statusMessage = L10n.format("В папке «%@» нет аудиофайлов", folder.lastPathComponent)
            return nil
        }
        let created = createPlaylist(named: uniquePlaylistName(folder.lastPathComponent))
        add(Set(ids), to: created.id)
        statusMessage = L10n.format("Плейлист «%@»: %ld трек(ов)", created.name, ids.count)
        return playlist(with: created.id)
    }

    /// Adds a folder to an existing playlist; an empty playlist with a placeholder name
    /// is renamed after the folder. Returns false if no audio was found.
    @discardableResult
    func importFolder(_ folder: URL, into playlistID: UUID, renamePlaceholder: Bool = true) async -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let existing = playlist(with: playlistID) else { return false }
        let shouldRename = renamePlaceholder
            && existing.trackIDs.isEmpty
            && Self.isPlaceholderName(existing.name)

        let imported = await importFiles([folder])
        let ids = playlistIDs(imported: imported, folder: folder)
        guard !ids.isEmpty else {
            statusMessage = L10n.format("В папке «%@» нет аудиофайлов", folder.lastPathComponent)
            return false
        }
        add(Set(ids), to: playlistID)
        if shouldRename {
            renamePlaylist(playlistID, to: uniquePlaylistName(folder.lastPathComponent, excluding: playlistID))
        }
        let count = playlist(with: playlistID)?.trackIDs.count ?? ids.count
        let name = playlist(with: playlistID)?.name ?? existing.name
        statusMessage = L10n.format("Добавлено в «%@»: %ld · всего %ld", name, ids.count, count)
        return true
    }

    func add(_ ids: Set<UUID>, to playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        // Order follows the library: search and sorting must not affect adding.
        let ordered = tracks.map(\.id).filter { ids.contains($0) }
        playlists[index].trackIDs.append(contentsOf: ordered.filter { !playlists[index].trackIDs.contains($0) })
    }

    func smartCollection(with id: UUID) -> SmartCollection? {
        smartCollections.first { $0.id == id }
    }

    func upsertSmartCollection(_ collection: SmartCollection) {
        if let index = smartCollections.firstIndex(where: { $0.id == collection.id }) {
            smartCollections[index] = collection
        } else {
            smartCollections.append(collection)
        }
    }

    func removeSmartCollection(_ id: UUID) {
        smartCollections.removeAll { $0.id == id }
    }

    func playlist(with id: UUID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    /// Removes tracks from a playlist without touching the library entries.
    func remove(_ ids: Set<UUID>, from playlistID: UUID) {
        guard !ids.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].trackIDs.removeAll { ids.contains($0) }
        statusMessage = L10n.format("Удалено из плейлиста: %ld", ids.count)
    }

    /// Moves a track inside a playlist's manual order.
    func moveTrack(in playlistID: UUID, _ trackID: UUID, before targetID: UUID) {
        guard trackID != targetID,
              let index = playlists.firstIndex(where: { $0.id == playlistID }),
              let from = playlists[index].trackIDs.firstIndex(of: trackID) else { return }
        var ids = playlists[index].trackIDs
        let moved = ids.remove(at: from)
        guard let to = ids.firstIndex(of: targetID) else { return }
        ids.insert(moved, at: to)
        playlists[index].trackIDs = ids
        statusMessage = L10n.string("Порядок плейлиста изменён")
    }
}
