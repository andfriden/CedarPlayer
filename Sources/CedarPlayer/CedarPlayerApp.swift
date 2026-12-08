import SwiftUI
import AppKit
import AVFoundation
import MediaPlayer
import Dispatch

@main
struct CedarPlayerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var library = Library()
    @StateObject private var services = PlayerServices()
    @StateObject private var menu = PlayerMenuState()

    private var engine: PlayerEngine { services.engine }
    @AppStorage("showPlaylist") private var showPlaylist = true
    @AppStorage("meterStyle") private var meterStyleRaw = MeterStyle.spectrum.rawValue
    @AppStorage("appearanceMode") private var appearanceMode = AppearanceMode.system.rawValue
    @AppStorage("accentChoice") private var accentChoice = AccentChoice.theme.rawValue
    @AppStorage("appLanguage") private var appLanguage = AppLanguage.system.rawValue
    @Environment(\.openWindow) private var openWindow

    init() {
        CLI.runIfNeeded()
    }

    private var colorScheme: ColorScheme? {
        AppearanceMode(rawValue: appearanceMode)?.colorScheme
    }

    private var interfaceLocale: Locale {
        _ = appLanguage
        return L10n.locale
    }

    var body: some Scene {
        // Do not remove: reading the accent choice invalidates the App scene
        // when it changes, so already open windows repaint with the new accent.
        // Without this line the compiler stays silent and open windows keep the
        // old accent until something else triggers a redraw.
        let _ = accentChoice
        WindowGroup("Cedar Player", id: "main") {
            MainWindowView()
                .environmentObject(library)
                .environmentObject(engine)
                .environmentObject(engine.status)
                .environment(\.player, engine)
                .environment(\.locale, interfaceLocale)
                .onAppear {
                    appDelegate.configure(library: library, engine: engine)
                    menu.bind(engine: engine, library: library)
                }
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: Theme.Layout.width, height: Theme.Layout.defaultHeight)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(L10n.string("Добавить файлы…")) { library.presentImportPanel() }
                    .keyboardShortcut("o", modifiers: .command)
                Button(L10n.string("Проверить файлы библиотеки")) { library.refreshAvailability() }
                Button(L10n.string("Обновить обложки")) { library.repairArtwork() }
                Button(L10n.string("Окно обложки")) { openWindow(id: "albumart") }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }

            CommandMenu(L10n.string("Управление")) {
                Button(menu.isPlaying ? L10n.string("Пауза") : L10n.string("Воспроизвести")) { engine.toggle() }
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(!menu.hasCurrentTrack)
                Button(L10n.string("Следующий трек")) { engine.next(manual: true) }
                    .keyboardShortcut(.rightArrow, modifiers: .command)
                Button(L10n.string("Предыдущий трек")) { engine.previous() }
                    .keyboardShortcut(.leftArrow, modifiers: .command)
                Divider()
                Button(L10n.string("Отменить импорт")) { library.cancelImport() }
                    .disabled(!menu.isImporting)
                Menu(L10n.string("Оценка текущего трека")) {
                    ForEach(1...5, id: \.self) { value in
                        Button(String(repeating: "★", count: value)) {
                            if let track = engine.currentTrack {
                                library.setRating(value, for: [track.id])
                            }
                        }
                        .keyboardShortcut(KeyEquivalent(Character("\(value)")), modifiers: [.option])
                    }
                    Divider()
                    Button(L10n.string("Без оценки")) {
                        if let track = engine.currentTrack {
                            library.setRating(0, for: [track.id])
                        }
                    }
                    .keyboardShortcut("0", modifiers: [.option])
                }
                .disabled(!menu.hasCurrentTrack)

                Menu(L10n.string("Добавить в плейлист")) {
                    if library.playlists.isEmpty {
                        Text(L10n.string("Нет плейлистов"))
                    }
                    ForEach(library.playlists) { playlist in
                        Button(playlist.name) {
                            if let track = engine.currentTrack {
                                library.add([track.id], to: playlist.id)
                                library.statusMessage = L10n.format("Добавлено в «%@»", playlist.name)
                            }
                        }
                    }
                }
                .disabled(!menu.hasCurrentTrack)

                Button(L10n.string("Отменить удаление")) { library.undoRemove() }
                    .keyboardShortcut("z", modifiers: [.option, .command])
                    .disabled(!menu.canUndoRemove)
                Button(L10n.string("Выбрать все треки")) {
                    if let textView = NSApp.keyWindow?.firstResponder as? NSTextView {
                        textView.selectAll(nil)
                    } else {
                        NotificationCenter.default.post(name: .selectAllTracks, object: nil)
                    }
                }
                .keyboardShortcut("a", modifiers: .command)
                Button(L10n.string("Удалить выбранные")) {
                    NotificationCenter.default.post(name: .deleteSelectedTracks, object: nil)
                }
                Button(L10n.string("Изменить теги…")) {
                    NotificationCenter.default.post(name: .editTags, object: nil)
                }
                .keyboardShortcut("t", modifiers: .command)
                .disabled(!menu.hasCurrentTrack)
                Button(L10n.string("Сканировать ReplayGain…")) {
                    NotificationCenter.default.post(name: .scanReplayGain, object: nil)
                }
                Button(L10n.string("Найти в MusicBrainz…")) {
                    NotificationCenter.default.post(name: .lookupMusicBrainz,
                                                    object: engine.currentTrack)
                }
                .disabled(!menu.hasCurrentTrack)
                Divider()
                Button(L10n.string("Перемотка назад")) {
                    engine.seek(to: max(0, engine.position - 5))
                }
                .keyboardShortcut(.leftArrow, modifiers: [])
                Button(L10n.string("Перемотка вперёд")) {
                    engine.seek(to: min(engine.duration, engine.position + 5))
                }
                .keyboardShortcut(.rightArrow, modifiers: [])
                Divider()
                Button(L10n.string("Громче")) { engine.volume = min(1, engine.volume + 0.05) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button(L10n.string("Тише")) { engine.volume = max(0, engine.volume - 0.05) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                Button(menu.isMuted ? L10n.string("Включить звук") : L10n.string("Заглушить")) { engine.isMuted.toggle() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Divider()
                Toggle(L10n.string("Перемешивание"), isOn: Binding(
                    get: { menu.isShuffle },
                    set: { value in engine.isShuffle = value }
                ))
                .keyboardShortcut("s", modifiers: [.command, .shift])
                Picker(L10n.string("Повтор"), selection: Binding(
                    get: { menu.repeatMode },
                    set: { value in engine.repeatMode = value }
                )) {
                    Text(L10n.string("Выключен")).tag(RepeatMode.off)
                    Text(L10n.string("Список")).tag(RepeatMode.all)
                    Text(L10n.string("Один трек")).tag(RepeatMode.one)
                }
                Divider()
                Button(L10n.string("Эквалайзер и DSP")) { openWindow(id: "equalizer") }
                    .keyboardShortcut("e", modifiers: .command)
                Button(L10n.string("Спектрограмма")) { openWindow(id: "spectrogram") }
                Button(L10n.string("Текст песни")) { openWindow(id: "lyrics") }
                    .keyboardShortcut("l", modifiers: .command)
                Button(L10n.string("Мини-плеер")) { openWindow(id: "mini") }
                    .keyboardShortcut("m", modifiers: [.command, .option])
                Divider()
                Menu(L10n.string("Индикатор")) {
                    ForEach(MeterStyle.allCases) { style in
                        Button(style.title) { meterStyleRaw = style.rawValue }
                    }
                    Divider()
                    Button(L10n.string("Аналоговый VU-метр")) { openWindow(id: "vu") }
                        .keyboardShortcut("u", modifiers: .command)
                }

                Toggle(L10n.string("Плейлист"), isOn: $showPlaylist)
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button(L10n.string("Библиотека")) { openWindow(id: "library") }
                    .keyboardShortcut("b", modifiers: .command)
                Button(L10n.string("Очередь")) { openWindow(id: "queue") }
                    .keyboardShortcut("q", modifiers: [.command, .option])
            }
        }

        Window(L10n.string("Очередь"), id: "queue") {
            QueueView()
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 360, height: 420)

        Window(L10n.string("Библиотека"), id: "library") {
            ContentView()
                .environmentObject(library)
                .environmentObject(engine)
                .environment(\.player, engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 900, height: 560)

        Window(L10n.string("VU-метр"), id: "vu") {
            AnalogVUMeterView()
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 520, height: 300)

        Window(L10n.string("Обложка"), id: "albumart") {
            ArtworkWindowView()
                .environmentObject(library)
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 430, height: 560)
        .keyboardShortcut("1", modifiers: [.command])

        Window(L10n.string("Эквалайзер и DSP"), id: "equalizer") {
            EqualizerView()
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 760, height: 640)
        .windowResizability(.contentSize)

        Window(L10n.string("Спектрограмма"), id: "spectrogram") {
            SpectrogramView()
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 680, height: 420)
        .windowResizability(.contentMinSize)

        Window(L10n.string("Текст песни"), id: "lyrics") {
            LyricsView()
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .defaultSize(width: 480, height: 460)

        Window(L10n.string("Мини-плеер"), id: "mini") {
            MiniPlayerView()
                .environmentObject(library)
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 320, height: 96)

        MenuBarExtra {
            MenuBarPlayerView()
                .environmentObject(library)
                .environmentObject(engine)
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
        } label: {
            Image(systemName: "music.note")
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(\.locale, interfaceLocale)
                .preferredColorScheme(colorScheme)
                .environmentObject(library)
                .environmentObject(engine)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Strong references: the App scene's @StateObjects outlive any window, so
    // weak refs would still be valid after the last window closed — but at cold
    // launch application(_:open:) can arrive before configure() runs, and weak
    // refs would drop the event right after. Strong refs + a pending URL queue
    // make file-open work even when no window has appeared yet.
    private var engine: PlayerEngine?
    private var library: Library?
    private var pendingOpenURLs: [URL] = []
    /// Keeps the SIGTERM dispatch source alive; see `installSIGTERMHandler`.
    private var sigtermSource: DispatchSourceSignal?

    /// Carries a main-actor-owned value across an isolation hop when the caller
    /// guarantees the value is only touched on that actor. Used for `Library`,
    /// which is `@MainActor` and therefore not `Sendable`.
    private struct UncheckedSendableBox<Value>: @unchecked Sendable {
        let value: Value
    }

    func configure(library: Library, engine: PlayerEngine) {
        self.library = library
        self.engine = engine
        if !pendingOpenURLs.isEmpty {
            let urls = pendingOpenURLs
            pendingOpenURLs = []
            open(urls)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard library != nil, engine != nil else {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        open(urls)
    }

    private func open(_ urls: [URL]) {
        guard let library, let engine else { return }
        Task { @MainActor in
            let imported = await library.importFiles(urls)
            guard let first = imported.first else { return }
            let queue = library.visibleTracks
            if let index = queue.firstIndex(where: { $0.id == first.id }) {
                engine.setQueue(queue, startAt: index)
            }
        }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard let engine else { return nil }
        let menu = NSMenu()
        menu.addItem(dockItem(engine.isPlaying ? L10n.string("Пауза") : L10n.string("Воспроизвести"), action: #selector(dockToggle)))
        menu.addItem(dockItem(L10n.string("Следующий трек"), action: #selector(dockNext)))
        menu.addItem(dockItem(L10n.string("Предыдущий трек"), action: #selector(dockPrevious)))
        menu.addItem(.separator())
        menu.addItem(dockItem(L10n.string("Показать плеер"), action: #selector(dockShowPlayer)))
        return menu
    }

    private func dockItem(_ title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @MainActor @objc private func dockToggle() { engine?.toggle() }
    @MainActor @objc private func dockNext() { engine?.next(manual: true) }
    @MainActor @objc private func dockPrevious() { engine?.previous() }

    @MainActor @objc private func dockShowPlayer() {
        NSApp.activate(ignoringOtherApps: true)
        // The title is user-facing and stable; the internal SwiftUI identifier
        // is only a fallback. Never fall back to "any window": that could raise
        // Settings or Queue instead of the player.
        let main = NSApp.windows.first { $0.title == "Cedar Player" }
            ?? NSApp.windows.first { $0.identifier?.rawValue.contains("main-AppWindow") == true }
        main?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // The normal save path is debounced and asynchronous, but flush()
        // writes synchronously (atomic write on storeQueue) before returning,
        // so .terminateNow cannot lose the last edits. A short block at quit
        // is preferable to losing the write.
        guard let library else { return .terminateNow }
        library.flush()
        return .terminateNow
    }

    /// Safety net for termination paths that bypass `applicationShouldTerminate`.
    /// `flush()` is idempotent: after a successful flush in `shouldTerminate`
    /// this call writes nothing.
    func applicationWillTerminate(_ notification: Notification) {
        library?.flush()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        installSIGTERMHandler()
    }

    // MARK: SIGTERM

    /// Catches `kill <pid>` so unsaved library state can be flushed before the
    /// process exits. Force Quit and `kill -9` send SIGKILL, which cannot be
    /// intercepted — nothing in-process can cover those.
    private func installSIGTERMHandler() {
        // The default disposition would terminate the process before the
        // dispatch source runs; ignoring it lets the source deliver the event.
        // This changes the process-wide disposition, which is intended: no
        // framework in this app relies on the default SIGTERM handler.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(
            signal: SIGTERM,
            queue: DispatchQueue(label: "cedar.sigterm", qos: .userInitiated))
        source.setEventHandler { [weak self] in
            self?.handleSIGTERM()
        }
        source.resume()
        sigtermSource = source
    }

    /// How long to wait for the main actor to flush before giving up. A
    /// compromise: the main thread gets a chance to persist, but `kill` does
    /// not hang for long.
    private static let sigtermFlushTimeout: TimeInterval = 1.5

    /// Runs on the signal queue — never inside a POSIX signal handler — so
    /// calling Swift code is safe. The flush itself hops to the main actor with
    /// a bounded wait: if the main thread is blocked, exit anyway.
    private func handleSIGTERM() {
        let deadline = DispatchTime.now()
            + .milliseconds(Int(Self.sigtermFlushTimeout * 1000))
        let semaphore = DispatchSemaphore(value: 0)
        // Capture only the boxed library, not `self`: sending the non-Sendable
        // AppDelegate into the @MainActor task triggered a strict-concurrency
        // warning. The boxed value is touched only inside that task.
        let libraryBox = library.map { UncheckedSendableBox(value: $0) }
        Task { @MainActor in
            defer { semaphore.signal() }
            libraryBox?.value.flush()
        }
        if semaphore.wait(timeout: deadline) == .timedOut {
            FileHandle.standardError.write(Data("cedar: SIGTERM flush timed out\n".utf8))
        }
        // exit() intentionally skips atexit handlers and deinit: the process is
        // being terminated and the library is already on disk. The status is the
        // conventional 128 + signal for a SIGTERM-terminated process.
        exit(128 + SIGTERM)
    }
}
