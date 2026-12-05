import Foundation
import AVFoundation
import CryptoKit

enum ReplayGainScanMode: String, CaseIterable, Identifiable {
    case track
    case album
    case albumsFromTags

    var id: String { rawValue }

    var title: String {
        switch self {
        case .track: return L10n.string("Каждый трек")
        case .album: return L10n.string("Один альбом")
        case .albumsFromTags: return L10n.string("Альбомы по тегам")
        }
    }
}

struct ReplayGainScanOutput {
    var values: [UUID: ReplayGainTags] = [:]
    var errors: [String] = []
    var cancelled = false
}

private struct ReplayGainCacheEntry: Codable {
    var values: ReplayGainTags
    var albumKey: String?
    var updatedAt: Date
}

private struct ReplayGainCacheFile: Codable {
    var version: Int = 1
    var tracks: [String: ReplayGainCacheEntry] = [:]
}

/// Pure-Swift ReplayGain scanner. Audio decoding is done with AVFoundation,
/// loudness with `EBU128Meter`; album gain is computed from the block
/// energies of all tracks in the group.
@MainActor
final class ReplayGainScanner: ObservableObject {
    @Published private(set) var isScanning = false
    @Published private(set) var completed = 0
    @Published private(set) var total = 0
    @Published private(set) var currentTitle = ""
    @Published private(set) var errors: [String] = []
    @Published private(set) var cancelled = false

    private var runTask: Task<ReplayGainScanOutput, Never>?
    private let maxConcurrent = 4
    private let cacheURL: URL
    private var cache: ReplayGainCacheFile

    init(cacheURL: URL? = nil) {
        let url = cacheURL
            ?? Library.dataDirectory.appendingPathComponent("replaygain-cache.json")
        self.cacheURL = url
        self.cache = Self.loadCache(from: url)
    }

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(completed) / Double(total))
    }

    func cancel() {
        runTask?.cancel()
    }

    func scan(tracks: [Track],
              mode: ReplayGainScanMode,
              writeTags: Bool) async -> ReplayGainScanOutput {
        guard !isScanning else { return ReplayGainScanOutput() }
        isScanning = true
        completed = 0
        total = 0
        currentTitle = ""
        errors = []
        cancelled = false

        let task = Task { [weak self] in
            guard let self else { return ReplayGainScanOutput() }
            return await self.perform(tracks: tracks, mode: mode, writeTags: writeTags)
        }
        runTask = task
        let result = await task.value
        runTask = nil
        isScanning = false
        return result
    }

    private func perform(tracks: [Track],
                         mode: ReplayGainScanMode,
                         writeTags: Bool) async -> ReplayGainScanOutput {
        var output = ReplayGainScanOutput()

        var eligible: [Track] = []
        for track in tracks {
            if track.isMissing {
                output.errors.append("\(track.displayTitle): файл не найден")
            } else if track.cueStart != nil {
                output.errors.append("\(track.displayTitle): CUE-сегменты пока не сканируются")
            } else {
                eligible.append(track)
            }
        }
        total = eligible.count
        guard !eligible.isEmpty else {
            if output.errors.isEmpty {
                output.errors.append(L10n.string("Нет треков для сканирования"))
            }
            return output
        }

        for group in groups(from: eligible, mode: mode) {
            if Task.isCancelled {
                output.cancelled = true
                cancelled = true
                break
            }
            currentTitle = group.title

            if let cached = cachedValues(for: group, mode: mode) {
                output.values.merge(cached) { _, new in new }
                completed += group.tracks.count
                continue
            }

            let (measurements, groupErrors) = await measureGroup(group.tracks)
            output.errors.append(contentsOf: groupErrors)
            if Task.isCancelled {
                output.cancelled = true
                cancelled = true
                break
            }

            let albumLoudness: Double?
            let albumPeak: Double?
            if mode == .track {
                albumLoudness = nil
                albumPeak = nil
            } else {
                let combined = group.tracks.flatMap { measurements[$0.id]?.blockEnergies ?? [] }
                albumLoudness = EBU128Meter.integratedLoudness(from: combined)
                albumPeak = group.tracks.compactMap { measurements[$0.id]?.samplePeak }.max()
            }
            let albumTags = ReplayGainTags(
                trackGainDB: nil,
                trackPeak: nil,
                albumGainDB: albumLoudness.map(ReplayGain.gainDB(forLoudness:)),
                albumPeak: albumPeak
            )

            for track in group.tracks {
                guard let measurement = measurements[track.id] else { continue }
                let values = ReplayGainTags(
                    trackGainDB: measurement.integratedLoudness.map(ReplayGain.gainDB(forLoudness:)),
                    trackPeak: measurement.samplePeak,
                    albumGainDB: albumTags.albumGainDB,
                    albumPeak: albumTags.albumPeak
                )
                if values.trackGainDB == nil {
                    output.errors.append("\(track.displayTitle): не удалось измерить громкость")
                }
                output.values[track.id] = values

                if writeTags {
                    do {
                        try TagWriter.writeReplayGain(values, to: track.url)
                    } catch {
                        output.errors.append("\(track.displayTitle): \(error.localizedDescription)")
                    }
                }
            }

            storeInCache(output.values, for: group, mode: mode)
        }

        saveCache()

        if output.cancelled {
            output.errors.append(L10n.string("Сканирование отменено"))
        }
        errors = output.errors
        return output
    }

    // MARK: - Cache

    private static func loadCache(from url: URL) -> ReplayGainCacheFile {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(ReplayGainCacheFile.self, from: data),
              file.version == 1 else {
            return ReplayGainCacheFile()
        }
        return file
    }

    private func saveCache() {
        let cutoff = Date().addingTimeInterval(-90 * 24 * 60 * 60)
        cache.tracks = cache.tracks.filter { $0.value.updatedAt >= cutoff }

        if cache.tracks.count > 10_000 {
            let newest = cache.tracks
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(10_000)
            cache.tracks = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    private func trackKey(for track: Track) -> String? {
        guard let values = try? track.url.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey]
        ), let modified = values.contentModificationDate else {
            return nil
        }
        let mtimeMilliseconds = Int64((modified.timeIntervalSince1970 * 1000).rounded())
        return "\(track.url.standardizedFileURL.path)|\(mtimeMilliseconds)|\(values.fileSize ?? 0)"
    }

    private func cachedValues(for group: Group,
                              mode: ReplayGainScanMode) -> [UUID: ReplayGainTags]? {
        var result: [UUID: ReplayGainTags] = [:]

        for track in group.tracks {
            guard let key = trackKey(for: track),
                  let entry = cache.tracks[key] else { return nil }

            switch mode {
            case .track:
                guard let gain = entry.values.trackGainDB else { return nil }
                result[track.id] = ReplayGainTags(trackGainDB: gain,
                                                  trackPeak: entry.values.trackPeak)
            case .album, .albumsFromTags:
                guard let albumKey = group.cacheKey,
                      entry.albumKey == albumKey,
                      entry.values.trackGainDB != nil,
                      entry.values.albumGainDB != nil else { return nil }
                result[track.id] = entry.values
            }
        }
        return result
    }

    private func storeInCache(_ values: [UUID: ReplayGainTags],
                              for group: Group,
                              mode: ReplayGainScanMode) {
        for track in group.tracks {
            guard let value = values[track.id],
                  let key = trackKey(for: track) else { continue }

            var entry = cache.tracks[key] ?? ReplayGainCacheEntry(
                values: value,
                albumKey: group.cacheKey,
                updatedAt: Date()
            )

            if mode == .track {
                entry.values = entry.values.merging(value)
            } else {
                entry.values = value
                entry.albumKey = group.cacheKey
            }
            entry.updatedAt = Date()
            cache.tracks[key] = entry
        }
    }

    private func groupCacheKey(signature: String, tracks: [Track]) -> String {
        let paths = tracks
            .map { $0.url.standardizedFileURL.path }
            .sorted()
            .joined(separator: "\n")
        let digest = SHA256.hash(data: Data("\(signature)\n\(paths)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Groups

    private struct Group {
        let title: String
        let tracks: [Track]
        let cacheKey: String?
    }

    private func groups(from tracks: [Track], mode: ReplayGainScanMode) -> [Group] {
        switch mode {
        case .track:
            return tracks.map { Group(title: $0.displayTitle, tracks: [$0], cacheKey: nil) }
        case .album:
            return [Group(title: L10n.string("Выбранные треки"),
                          tracks: tracks,
                          cacheKey: groupCacheKey(signature: "selected", tracks: tracks))]
        case .albumsFromTags:
            var order: [String] = []
            var buckets: [String: [Track]] = [:]
            for track in tracks {
                let key = albumKey(for: track)
                if buckets[key] == nil { order.append(key) }
                buckets[key, default: []].append(track)
            }
            return order.map { key in
                let sorted = (buckets[key] ?? []).sorted {
                    if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
                    if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
                    return $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
                }
                let album = sorted.first?.album ?? ""
                let title = album.isEmpty
                    ? sorted.first?.url.deletingLastPathComponent().lastPathComponent ?? key
                    : album
                return Group(title: title,
                             tracks: sorted,
                             cacheKey: groupCacheKey(signature: key, tracks: sorted))
            }
        }
    }

    private func albumKey(for track: Track) -> String {
        if !track.album.isEmpty {
            let artist = track.albumArtist.isEmpty ? track.artist : track.albumArtist
            return "\(artist)|\(track.album)"
        }
        return track.url.deletingLastPathComponent().standardizedFileURL.path
    }

    // MARK: - Measurement

    private func measureGroup(_ tracks: [Track])
        async -> ([UUID: EBU128Measurement], [String]) {
        var measurements: [UUID: EBU128Measurement] = [:]
        var groupErrors: [String] = []
        guard !tracks.isEmpty else { return (measurements, groupErrors) }

        await withTaskGroup(of: (UUID, Result<EBU128Measurement, Error>).self) { group in
            var next = 0
            let initial = min(maxConcurrent, tracks.count)
            while next < initial {
                let track = tracks[next]
                next += 1
                group.addTask {
                    (track.id, Result { try Self.measureFile(track) })
                }
            }

            while let (id, result) = await group.next() {
                switch result {
                case .success(let measurement):
                    measurements[id] = measurement
                case .failure(let error):
                    if !(error is CancellationError) {
                        groupErrors.append("\(tracks.first(where: { $0.id == id })?.displayTitle ?? "?"): \(error.localizedDescription)")
                    }
                }
                completed += 1
                if let track = tracks.first(where: { $0.id == id }) {
                    currentTitle = track.displayTitle
                }
                if next < tracks.count {
                    let track = tracks[next]
                    next += 1
                    group.addTask {
                        (track.id, Result { try Self.measureFile(track) })
                    }
                }
            }
        }
        return (measurements, groupErrors)
    }

    private nonisolated static func measureFile(_ track: Track) throws -> EBU128Measurement {
        guard FileManager.default.fileExists(atPath: track.url.path) else {
            throw ReplayGainScanError.fileMissing
        }
        try Task.checkCancellation()

        let scanURL = AudioTranscoder.playbackURL(for: track)
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: scanURL,
                                   commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        } catch {
            throw ReplayGainScanError.cannotDecode(track.url.lastPathComponent)
        }

        let format = file.processingFormat
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw ReplayGainScanError.cannotDecode(track.url.lastPathComponent)
        }
        let meter = EBU128Meter(sampleRate: format.sampleRate,
                                channelCount: Int(format.channelCount),
                                weights: EBU128Meter.weights(for: format))

        let capacity: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw ReplayGainScanError.cannotDecode(track.url.lastPathComponent)
        }

        while true {
            try Task.checkCancellation()
            let remaining = file.length - file.framePosition
            if file.length > 0, remaining <= 0 { break }
            let frameCount = remaining > 0
                ? AVAudioFrameCount(min(Int64(capacity), remaining))
                : capacity
            try file.read(into: buffer, frameCount: frameCount)
            if buffer.frameLength == 0 { break }
            meter.process(buffer)
        }

        let measurement = meter.measurement()
        guard !measurement.blockEnergies.isEmpty else {
            throw ReplayGainScanError.tooShort
        }
        return measurement
    }
}

enum ReplayGainScanError: LocalizedError {
    case fileMissing
    case cannotDecode(String)
    case tooShort

    var errorDescription: String? {
        switch self {
        case .fileMissing:
            return L10n.string("файл не найден")
        case .cannotDecode(let name):
            return L10n.format("формат не поддерживается: %@", name)
        case .tooShort:
            return L10n.string("файл слишком короткий для измерения")
        }
    }
}
