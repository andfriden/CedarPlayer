import SwiftUI
import AppKit

struct SettingsView: View {
    @AppStorage("keepMiniOnTop") private var keepMiniOnTop = true
    @AppStorage("resumeLastTrack") private var resumeLastTrack = true
    @AppStorage("showFormatColumn") private var showFormatColumn = true
    @AppStorage("autoDownloadLyrics") private var autoDownloadLyrics = true
    @AppStorage("showArtistColumn") private var showArtistColumn = true
    @AppStorage("showRatingColumn") private var showRatingColumn = true
    @AppStorage("autoCoverSearch") private var autoCoverSearch = true
    @AppStorage("musicBrainzEnabled") private var musicBrainzEnabled = true
    @AppStorage("checkForUpdates") private var checkForUpdates = true
    @AppStorage("playerSeekStyle") private var playerSeekStyle = "progress"
    @State private var showDuplicates = false
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("accentChoice") private var accentChoice = AccentChoice.theme.rawValue
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.system.rawValue
    @EnvironmentObject private var engine: PlayerEngine
    @EnvironmentObject private var library: Library

    var body: some View {
        Form {
            Section("Оформление") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.string("Тема"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 8)],
                              alignment: .leading, spacing: 8) {
                        ForEach(AppearanceMode.allCases) { mode in
                            let selected = appearanceMode == mode.rawValue
                            Button {
                                appearanceMode = mode.rawValue
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(spacing: 4) {
                                        Text(mode.title)
                                            .font(.system(size: 11, weight: .medium))
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                        if selected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 9, weight: .bold))
                                        }
                                    }
                                    HStack(spacing: 4) {
                                        Circle().fill(mode.preview.background)
                                            .frame(width: 13, height: 13)
                                        Circle().fill(mode.preview.panel)
                                            .frame(width: 13, height: 13)
                                        Circle().fill(mode.preview.accent)
                                            .frame(width: 13, height: 13)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(mode.preview.background,
                                            in: RoundedRectangle(cornerRadius: 8))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8)
                                        .strokeBorder(selected ? mode.preview.accent : .secondary.opacity(0.25),
                                                      lineWidth: selected ? 2 : 1)
                                }
                                .foregroundStyle(mode.preview.text)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(mode.title)
                        }
                    }
                }
                Picker("Акцент", selection: $accentChoice) {
                    ForEach(AccentChoice.allCases) { choice in
                        Text(choice.title).tag(choice.rawValue)
                    }
                }
                .pickerStyle(.menu)
            }

            Section("Язык") {
                Picker("Язык интерфейса", selection: $appLanguage) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.title).tag(language.rawValue)
                    }
                }
            }

            Section("Воспроизведение") {
                Toggle("Запоминать последний трек при запуске", isOn: $resumeLastTrack)
                Picker("Повтор", selection: $engine.repeatMode) {
                    Text("Выключен").tag(RepeatMode.off)
                    Text("Список").tag(RepeatMode.all)
                    Text("Один трек").tag(RepeatMode.one)
                }
                Toggle("Перемешивание", isOn: $engine.isShuffle)
                Picker("Плавные переходы", selection: $engine.transitionFadeSeconds) {
                    Text("Выключены").tag(0.0)
                    Text("0.5 с").tag(0.5)
                    Text("1 с").tag(1.0)
                    Text("2 с").tag(2.0)
                }
                Picker("Кроссфейд", selection: $engine.crossfadeSeconds) {
                    Text("Выключен").tag(0.0)
                    Text("2 с").tag(2.0)
                    Text("4 с").tag(4.0)
                    Text("6 с").tag(6.0)
                }
                HStack {
                    Text("Тон")
                    Slider(value: Binding(
                        get: { engine.pitchCents / 100 },
                        set: { engine.setPitchCents($0 * 100) }
                    ), in: -24...24, step: 1)
                    Text(String(format: "%+.0f пт", engine.pitchCents / 100))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                }
                Picker(L10n.string("Что показывать в полосе перемотки"), selection: $playerSeekStyle) {
                    Text(L10n.string("Прогресс-бар")).tag("progress")
                    Text(L10n.string("Волна")).tag("waveform")
                }
                Text(L10n.string("При выборе «Волна» волна трека показывает позицию и служит полосой перемотки; прогресс-бар не показывается."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Выравнивать громкость (ReplayGain)", isOn: $engine.isReplayGainEnabled)
                Picker("Режим ReplayGain", selection: $engine.replayGainMode) {
                    ForEach(ReplayGainMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .disabled(!engine.isReplayGainEnabled)
                Group {
                    HStack {
                        Text("Preamp")
                        Slider(value: Binding(
                            get: { engine.replayGainSettings.preampDB },
                            set: { engine.setReplayGainPreamp($0) }
                        ), in: ReplayGainPlaybackSettings.preampRange, step: 0.5)
                        Text(ReplayGain.text(engine.replayGainSettings.preampDB))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                    }
                    Toggle("Защита от клиппинга", isOn: Binding(
                        get: { engine.replayGainSettings.preventClipping },
                        set: { engine.setReplayGainClippingProtection($0) }
                    ))
                    Picker("Потолок пика", selection: Binding(
                        get: { engine.replayGainSettings.maxPeakDBFS },
                        set: { engine.setReplayGainMaxPeak($0) }
                    )) {
                        Text("0 dBFS").tag(0.0)
                        Text("−1 dBFS").tag(-1.0)
                        Text("−2 dBFS").tag(-2.0)
                        Text("−3 dBFS").tag(-3.0)
                        Text("−6 dBFS").tag(-6.0)
                    }
                    .disabled(!engine.replayGainSettings.preventClipping)
                }
                .disabled(!engine.isReplayGainEnabled)
                Text(engine.replayGainMode == .album
                     ? "Используется REPLAYGAIN_ALBUM_GAIN и пик альбома; если альбомных тегов нет — трековые значения."
                     : "Используется REPLAYGAIN_TRACK_GAIN и пик трека; буст автоматического gain ограничен +6 дБ.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Вывод звука") {
                Picker("Устройство", selection: Binding(
                    get: { engine.selectedOutputUID ?? "" },
                    set: { engine.selectOutput(uid: $0) }
                )) {
                    ForEach(engine.outputDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                HStack {
                    Text("Формат вывода")
                    Spacer()
                    Text(engine.outputFormatDescription)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button("Обновить список устройств") {
                    engine.refreshOutputDevices()
                }
            }

            Section("Индикатор") {
                Picker("Стиль", selection: Binding(
                    get: { MeterStyle(rawValue: UserDefaults.standard.string(forKey: "meterStyle") ?? "") ?? .segments },
                    set: { UserDefaults.standard.set($0.rawValue, forKey: "meterStyle") }
                )) {
                    ForEach(MeterStyle.allCases) { style in
                        Text(style.title).tag(style)
                    }
                }
            }

            Section("Папки наблюдения") {
                ForEach(library.watchFolders, id: \.self) { folder in
                    HStack {
                        Text(folder.path)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Убрать", role: .destructive) {
                            library.removeWatchFolder(folder)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                Button("Добавить папку…") {
                    library.presentWatchFolderPanel()
                }
                Text("Новые аудиофайлы в этих папках добавляются в библиотеку автоматически.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Обновления") {
                Toggle("Проверять обновления при запуске", isOn: $checkForUpdates)
            }

            Section("Окна") {
                Toggle("Мини-плеер поверх остальных окон", isOn: $keepMiniOnTop)
            }

            Section("Библиотека") {
                Toggle("Искать обложки при импорте", isOn: $autoCoverSearch)
                Text("Для треков без обложки запрос идёт в iTunes и Deezer; нужен интернет.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("MusicBrainz", isOn: $musicBrainzEnabled)
                Text(L10n.string("Поиск метаданных и обложек в MusicBrainz и Cover Art Archive. Запросы ограничены одним в секунду, результаты кэшируются."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Показывать формат и частоту дискретизации", isOn: $showFormatColumn)
                Toggle("Колонка исполнителя", isOn: $showArtistColumn)
                Toggle("Колонка рейтинга", isOn: $showRatingColumn)
                Toggle("Скачивать текст автоматически", isOn: $autoDownloadLyrics)
                Text("При открытии окна текст ищется на LRCLIB, если рядом нет .lrc.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(L10n.string("Найти дубликаты…")) { showDuplicates = true }
                Button(L10n.string("Перепривязать отсутствующие файлы…")) {
                    library.presentBatchRelinkPanel()
                }
                Button(L10n.string("Создать резервную копию…")) {
                    library.presentBackupExportPanel()
                }
                Button(L10n.string("Восстановить из копии…")) {
                    library.presentBackupRestorePanel()
                }
                HStack {
                    Text(L10n.format("Треков в библиотеке: %ld", library.tracks.count))
                    Spacer()
                    Button("Показать папку данных") {
                        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                            .appendingPathComponent("CedarPlayer")
                        NSWorkspace.shared.open(url)
                    }
                }
            }

            Section("О звуке") {
                Text("Эквалайзер и DSP работают на собственном аудиомодуле в реальном времени: 12 полос, Q 0.5–7, тембр, стерео, фильтры и реверберация. Форматы с нативной поддержкой Core Audio: MP3, AAC/M4A, ALAC, WAV, AIFF, FLAC, CAF.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 480)
        .padding(.vertical, 8)
        .sheet(isPresented: $showDuplicates) {
            DuplicateFinderView()
                .environmentObject(library)
        }
    }
}
