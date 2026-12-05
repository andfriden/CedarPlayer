import SwiftUI

struct ReplayGainRequest: Identifiable {
    let id = UUID()
    let tracks: [Track]
}

/// ReplayGain scanning sheet: mode, progress, cancellation and the result
/// summary. Tag writing is opt-in and only offered for formats the player
/// can rewrite (FLAC and MP3).
struct ReplayGainSheet: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.dismiss) private var dismiss

    let tracks: [Track]

    @StateObject private var scanner = ReplayGainScanner()
    @State private var mode: ReplayGainScanMode = .track
    @State private var writeTags = true
    @State private var result: ReplayGainScanOutput?

    private var writableCount: Int {
        tracks.filter { TagWriter.supportsWriting($0.url) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.string("ReplayGain"))
                .font(.system(size: 17, weight: .semibold))
            Text(L10n.format("Выбрано треков: %ld", tracks.count))
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker(L10n.string("Режим"), selection: $mode) {
                ForEach(ReplayGainScanMode.allCases) { scanMode in
                    Text(scanMode.title).tag(scanMode)
                }
            }
            .pickerStyle(.segmented)

            Toggle(L10n.string("Записывать теги в файлы"), isOn: $writeTags)
                .disabled(writableCount == 0)
            Text(writableNote)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if mode != .track {
                Text(L10n.string("Для воспроизведения по альбомному гейну выберите «По альбому» в настройках ReplayGain."))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if scanner.isScanning {
                ProgressView(value: scanner.fraction)
                HStack {
                    Text("\(scanner.completed) / \(scanner.total)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(scanner.currentTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button(L10n.string("Отменить")) { scanner.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else if let result {
                resultView(result)
            } else {
                HStack {
                    Spacer()
                    Button(L10n.string("Отмена")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button(L10n.string("Сканировать")) { start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(tracks.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.panel)
        .onAppear {
            if writableCount == 0 { writeTags = false }
        }
    }

    private var writableNote: String {
        if writableCount == 0 {
            return L10n.string("Запись тегов доступна только для FLAC и MP3. Значения всё равно можно применить в библиотеке.")
        }
        if writableCount < tracks.count {
            return L10n.format("Теги будут записаны в %ld из %ld файлов (FLAC/MP3).", writableCount, tracks.count)
        }
        return L10n.string("Будут обновлены REPLAYGAIN_TRACK_GAIN/PEAK и ALBUM_GAIN/PEAK. Остальные теги сохранятся.")
    }

    private func resultView(_ output: ReplayGainScanOutput) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(output.cancelled
                 ? L10n.string("Сканирование отменено")
                 : L10n.format("Готово: %ld треков", output.values.count))
                .font(.system(size: 12, weight: .semibold))
            if !output.errors.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(output.errors.prefix(12).enumerated()), id: \.offset) { _, error in
                            Text(error)
                                .font(.system(size: 11))
                                .foregroundStyle(Color(red: 0.95, green: 0.55, blue: 0.40))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .frame(maxHeight: 120)
            }
            HStack {
                Spacer()
                Button(L10n.string("Закрыть")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func start() {
        Task {
            let output = await scanner.scan(tracks: tracks,
                                           mode: mode,
                                           writeTags: writeTags && writableCount > 0)
            result = output
            library.applyReplayGain(output.values)
            if let id = engine.currentTrack?.id,
               let updated = library.track(with: id) {
                engine.syncCurrentTrack(with: updated)
            }
        }
    }
}
