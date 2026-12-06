import SwiftUI
import AVFoundation

/// Downsampled waveform peaks, one value per horizontal bucket.
enum WaveformAnalyzer {
    static func peaks(url: URL, bucketCount: Int = 512) -> [Float]? {
        guard bucketCount > 0,
              let file = try? AVAudioFile(forReading: url,
                                         commonFormat: .pcmFormatFloat32,
                                         interleaved: false) else {
            return nil
        }

        let format = file.processingFormat
        guard format.channelCount > 0, format.sampleRate > 0 else { return nil }

        let totalFrames = max(1, Int(file.length))
        let framesPerBucket = max(1, totalFrames / bucketCount)
        var peaks = [Float](repeating: 0, count: bucketCount)
        var bucketIndex = 0
        var bucketPeak: Float = 0
        var bucketFrames = 0

        let capacity: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return nil
        }

        while bucketIndex < bucketCount {
            let remaining = file.length - file.framePosition
            if file.length > 0, remaining <= 0 { break }
            let frameCount = remaining > 0
                ? AVAudioFrameCount(min(Int64(capacity), remaining))
                : capacity
            do {
                try file.read(into: buffer, frameCount: frameCount)
            } catch {
                break
            }
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }

            let frames = Int(buffer.frameLength)
            let channels = Int(format.channelCount)
            for frame in 0..<frames {
                var value: Float = 0
                for channel in 0..<channels {
                    value = max(value, abs(data[channel][frame]))
                }
                bucketPeak = max(bucketPeak, value)
                bucketFrames += 1
                if bucketFrames >= framesPerBucket {
                    peaks[bucketIndex] = min(1, bucketPeak)
                    bucketIndex += 1
                    bucketPeak = 0
                    bucketFrames = 0
                    if bucketIndex >= bucketCount { break }
                }
            }
        }

        if bucketIndex < bucketCount, bucketFrames > 0 {
            peaks[bucketIndex] = min(1, bucketPeak)
        }
        return peaks
    }
}

/// Persistent waveform cache keyed by file URL, modification date and size.
actor WaveformStore {
    static let shared = WaveformStore()

    private struct Entry: Codable {
        var peaks: [Float]
        var updatedAt: Date
    }

    private struct CacheFile: Codable {
        var version: Int = 1
        var entries: [String: Entry] = [:]
    }

    private let cacheURL: URL
    private var cache: CacheFile
    private var inFlight: [String: Task<[Float]?, Never>] = [:]

    init(cacheURL: URL? = nil) {
        let url = cacheURL ?? Self.defaultCacheURL()
        self.cacheURL = url
        self.cache = Self.loadCache(from: url)
    }

    func samples(for track: Track) async -> [Float]? {
        guard let key = Self.trackKey(for: track) else { return nil }
        if let cached = cache.entries[key] {
            return cached.peaks
        }
        if let task = inFlight[key] {
            return await task.value
        }

        let task = Task.detached(priority: .utility) {
            WaveformAnalyzer.peaks(url: AudioTranscoder.playbackURL(for: track))
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil

        if let result {
            cache.entries[key] = Entry(peaks: result, updatedAt: Date())
            saveCache()
        }
        return result
    }

    private func saveCache() {
        let cutoff = Date().addingTimeInterval(-90 * 24 * 60 * 60)
        cache.entries = cache.entries.filter { $0.value.updatedAt >= cutoff }

        if cache.entries.count > 500 {
            let newest = cache.entries
                .sorted { $0.value.updatedAt > $1.value.updatedAt }
                .prefix(500)
            cache.entries = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    private static func loadCache(from url: URL) -> CacheFile {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data),
              file.version == 1 else {
            return CacheFile()
        }
        return file
    }

    private static func trackKey(for track: Track) -> String? {
        guard let values = try? track.url.resourceValues(
            forKeys: [.contentModificationDateKey, .fileSizeKey]
        ), let modified = values.contentModificationDate else {
            return nil
        }
        let mtimeMilliseconds = Int64((modified.timeIntervalSince1970 * 1000).rounded())
        return "\(track.url.standardizedFileURL.path)|\(mtimeMilliseconds)|\(values.fileSize ?? 0)"
    }

    private static func defaultCacheURL() -> URL {
        let base: URL
        if let custom = ProcessInfo.processInfo.environment["CEDAR_LIBRARY_DIR"], !custom.isEmpty {
            base = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("CedarPlayer", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("waveform-cache.json")
    }
}

/// Compact waveform used in the player's meter area. It doubles as a seek
/// surface and shows playback progress over the current track.
struct WaveformStrip: View {
    let track: Track?
    let progress: Double
    let isPlaying: Bool
    let onSeek: (Double) -> Void

    @State private var peaks: [Float] = []

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let centerY = size.height / 2
                guard !peaks.isEmpty else {
                    context.fill(Path(CGRect(x: 0, y: centerY, width: size.width, height: 1)),
                                 with: .color(Theme.Cyber.tertiaryText.opacity(0.35)))
                    return
                }

                let barWidth = size.width / CGFloat(peaks.count)
                for (index, peak) in peaks.enumerated() {
                    let x = CGFloat(index) * barWidth
                    let height = max(1, CGFloat(pow(max(0, min(1, peak)), 0.55)) * size.height * 0.9)
                    let rect = CGRect(x: x, y: centerY - height / 2,
                                      width: max(0.5, barWidth * 0.72), height: height)
                    context.fill(Path(rect), with: .color(Theme.Cyber.accentBright.opacity(0.8)))
                }

                let playedX = size.width * min(1, max(0, progress))
                let x = min(max(0, playedX), max(0, size.width - 1))
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                             with: .color(Theme.Cyber.accent))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        seek(to: value.location, width: geometry.size.width)
                    }
                    .onEnded { value in
                        seek(to: value.location, width: geometry.size.width)
                    }
            )
        }
        .opacity(isPlaying ? 1 : 0.7)
        .task(id: track?.id) {
            guard let track else {
                peaks = []
                return
            }
            peaks = await WaveformStore.shared.samples(for: track) ?? []
        }
        .accessibilityElement()
        .accessibilityLabel(L10n.string("Волна"))
        .accessibilityValue("\(Int(min(1, max(0, progress)) * 100))%")
    }

    private func seek(to location: CGPoint, width: CGFloat) {
        guard width > 0 else { return }
        onSeek(min(1, max(0, location.x / width)))
    }
}
