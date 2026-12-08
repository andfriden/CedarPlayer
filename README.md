# Cedar Player

[🇬🇧 English](#english) · [🇷🇺 Русский](#russian)

<a id="english"></a>
## 🇬🇧 English

A compact SwiftUI audio player for macOS: a library with tags and artwork,
playlists, CUE sheets, a built-in DSP equalizer, a spectrum visualizer, Now Playing
and media keys. All code and graphics are original; third-party players and their
resources are not used.

![Main window: player and playlist](Docs/main-window.png)

### Features

**Playback**
- MP3, AAC/M4A, ALAC, WAV, AIFF, FLAC, CAF — anything Core Audio can decode.
- Ogg Vorbis, Opus and WavPack via built-in decoders and tag readers; the
  first playback caches the track as ALAC. WavPack with CUE plays as one file
  with cue segments.
- DSF (DSD64–256) through DoP and a separate bit-perfect CoreAudio output:
  hog mode, integer format, no volume, EQ or crossfade. Requires a DAC that
  supports the DoP carrier rate; stereo DSF only. Uncompressed DFF is supported; DST compression is not.
- Speed 0.5×–2× with independent pitch shift ±2400 cents, shuffle,
  repeat (off / list / one track), mute.
- Restores the last track and position on launch.
- Smooth transitions: fade-out at the end and fade-in at the start of a track (0 / 0.5 / 1 / 2 s).
- Gapless: with crossfade off, automatic transitions do not fade the end or the
  beginning — tracks join without a second of silence. The remaining scheduling
  gap is about 15 ms (measured by `--gapless`) and is inaudible.
- True crossfade: two `AVAudioPlayerNode` instances feed a shared mixer, and the
  next track overlaps the current one (2 / 4 / 6 s, off by default). During the
  crossfade levels are recalculated at 30 Hz, the old track leaves linearly and
  the new one enters; seeking, pausing and manual switching cancel the transition.
- A–B repeat and named per-track bookmarks: seek to a bookmark, loop its
  fragment, rename it or delete it.
- Chapters in MP4/M4B: chapter atoms (`chpl` and AVFoundation metadata) become
  a chapter menu next to the time readout; choose a chapter to seek to it.
- ReplayGain leveling with track or album mode: `REPLAYGAIN_TRACK_GAIN`/`PEAK`
  or `REPLAYGAIN_ALBUM_GAIN`/`PEAK` in FLAC and ID3 `TXXX`, with a separate gain
  node before the mixer. Album mode falls back to track tags; automatic boost
  is limited to +6 dB, with a ±12 dB preamp and optional clipping protection
  (0…−6 dBFS peak ceiling). Enable it in Settings or via
  “More → Volume leveling”.

**Tags, artwork, editing**
- Built-in parsers: FLAC (STREAMINFO, Vorbis comments, PICTURE), ID3v2.2/2.3/2.4,
  ID3v1, APE tags (including artwork), RIFF INFO and the `ID3 ` chunk in WAV/AIFF,
  with AVFoundation as a fallback for m4a/aac; folder artwork (`cover`, `folder`, `front`, `album`).
- Tags provide title, artist, album, album artist, track and disc number, genre,
  year, composer and ReplayGain; all of it is shown in the track tooltip and the
  progress bar.
- Tag writing (⌘T): FLAC and MP3 (ID3v2.4), including genre, year and composer;
  APIC artwork is preserved, audio data is not re-encoded, and writes are atomic.
- ReplayGain scanner (pure Swift EBU R128): track, single-album and
  albums-by-tags modes, progress and cancellation; results are cached by file
  URL and modification date. Peak detection uses 4× oversampling (true peak),
  and the scanner writes FLAC/MP3 ReplayGain tags while preserving other
  metadata.
- Automatic artwork search on import (enabled in Settings): tracks without an
  image are looked up in iTunes/Deezer by album and artist, and the result is
  applied to every track in the album.
- Artwork search in external databases: the magnifier on empty artwork, context
  menus, “More → Find artwork…”. Sources are the iTunes Search API and Deezer;
  results can be applied to the whole album and embedded into the file
  (FLAC `PICTURE`, MP3 `APIC`).
- On-disk artwork cache keyed by SHA-256: `library.json` stores only keys, and
  identical images share one file.
- MusicBrainz lookup: search releases by album and artist, preview the track
  list, match tracks by number, title or duration, and apply title, artist,
  album, album artist, year, track/disc numbers and Cover Art Archive artwork
  to one track or the whole album. FLAC/MP3 tags are written, responses are
  cached for 7 days and requests are limited to one per second; the service can
  be disabled in Settings.

**CUE**
- `.cue` parsing (FILE/TRACK/INDEX/PERFORMER/TITLE): one audio file becomes
  segment tracks using `startFrame/endFrame`, without duplicating the file.

**Library**
- File and folder import, drag & drop, search, sorting, playlists.
- Library filters by genre, year, format and quality, plus bulk actions for
  selected tracks.
- Select all (⌘A) and delete selected tracks from a playlist or the library;
  files on disk are never removed.
- “Play Next” and “Add to Queue” with a separate queue window, removal and
  persistence between launches.
- A folder dropped on “New playlist”, or into the window with no playlist
  selected, creates a playlist named after the folder; dropping it on an empty
  playlist with a placeholder name renames that playlist. The playlist menu
  contains “Rename”, “Clear” and “Delete”; clearing and deleting never touch
  files or library entries.
- When a playlist is selected, import and drag & drop add tracks straight into
  it (previously they went only into “All Tracks”).
- Watched folders: selected directories are observed through `DispatchSource`,
  and new audio files are added automatically after a 1.5 s delay so partially
  written files are not picked up.
- Robust import: empty and broken files are skipped, duplicates are not added,
  and a report such as `Added: N · duplicates: M · unreadable: …` is shown;
  import can be cancelled.
- Library window: list and album grid (grouped by album and album artist,
  tracks ordered by number, artwork from the first track that has it).
- Missing files are not dropped from the library: they are marked on load,
  shown in grey with a warning icon, and a double-click opens a new-path picker
  (“Find file…”); ratings and artwork are preserved. The “Check library files”
  menu item refreshes the marks after a disk is connected.

**Equalizer and meters**
- Built-in DSP: a peaking-biquad cascade per channel through `vDSP_biquadm` in
  an `AUAudioUnit`, without resampling; 12 bands from 60 Hz to 16 kHz, Q 0.5–7,
  preamp ±15 dB, treble, stereo width, filters and reverb.
- Hosted Audio Units: the “Audio Units” tab lists installed AUv3 effects,
  inserts one between the equalizer and the reverb, exposes writable
  parameters, and remembers the selection, bypass and plug-in state between
  launches.
- Presets and settings persisted between launches.
- Visualizer with 5 styles: segments, bars, LED dots, FFT spectrum (1024
  points, 48 bands) and a seekable waveform. The first four styles change on
  click; the waveform is a click/drag seek surface with playback progress.
- Seek bar: either the usual progress bar or the waveform (Settings →
  “Seek bar”). In Wave mode the waveform replaces the progress bar and the
  small meter strip falls back to the spectrum.
- Spectrogram window: a live waterfall of the playback FFT spectrum that
  scrolls from right to left (Controls → Spectrogram).
- Separate analog VU meter window: two calibrated L/R meters, 0 VU = −12 dBFS,
  scale −20…+3 VU, 300 ms ballistics (single-pole smoothing of raw RMS), a red
  zone from 0 VU and an LED that lights together with the needle in that zone
  (no peak desync); readings in VU. No volume control here.

**Audio output**
- Output device selection in Settings (CoreAudio, UID persisted). Switching
  restarts the engine and playback continues from the same position.
- Shows the real device format: sample rate, bit depth and channel count
  (`48 kHz · 32 bit · 2 ch.`), both in Settings and in the progress-bar tooltip.

**System integration**
- Now Playing: title, artist, album, number, duration, position, rate and artwork.
- Media keys and remote: play/pause, next/previous, seek, stop.
- Menu bar player: track and artist, back/play/forward, output format,
  “Open player” and “Quit”.
- Dock menu: play/pause, next and previous track, show player.
- Interface language: system, Russian or English (“Settings → Language”).
- Update check on launch through the public GitHub Releases feed; can be
  disabled in Settings.
- Artwork, lyrics (`.lrc`) and Settings windows; opening files from Finder.
- Online radio: stations (name + URL) are stored in the library and played
  through `AVPlayer`; play/pause works from the remote and media keys, and Now
  Playing shows the station name; there is no seeking for a stream (shown as
  “Live” instead).
- Station logos: you can provide an image URL when adding a station; otherwise
  `apple-touch-icon.png`, `favicon.ico` and `logo.png` are looked up on the host.
  The logo is cached by SHA-256 and shown in the sidebar, main player and mini player.
- ICY metadata: a separate connection with `Icy-MetaData: 1` retrieves
  `StreamTitle`; an “artist - track” string is split in two (only a hyphen
  surrounded by spaces is a separator, so `Jay-Z` stays a name), shown on two
  lines and published to Now Playing as track, artist and station-as-album.
- Buffering is shown in the station line; on a drop the player reconnects
  automatically (up to three attempts with a 3 s pause). If the stream never
  starts, the player error line reports it.
- Mini player: a spinning vinyl with artwork at 33 rpm (like a record; it
  stops when paused), title and artist, a thin progress bar with time, and
  back / play / forward. Colors and buttons match the main player; the window is
  320×96 by default, 286×92 minimum, and resizes from the corner. While the mini
  player is open the main window is hidden; a button in the top-right corner
  returns to the normal mode (and closes the mini player).

### Installation

#### Ready-to-use build

Built versions are available in [Releases](https://github.com/andfriden/CedarPlayer/releases).
Download `CedarPlayer-<version>.dmg`, open the image and drag
`Cedar Player.app` onto the “Applications” shortcut — the app will be installed
immediately. If the release was built without a Developer ID certificate, macOS
shows a warning: open the app via right-click → “Open”, or remove the quarantine
flag with `xattr -dr com.apple.quarantine "/Applications/Cedar Player.app"`.

A `.sha256` file is published next to the DMG; verify it with:

```bash
shasum -a 256 -c CedarPlayer-1.5.1.dmg.sha256
```

A zip archive is also included for those who prefer to unpack manually.

#### From source

Requirements: macOS 13+, Xcode 15+ (tested with Swift 6.3.2).

```bash
git clone git@github.com:andfriden/CedarPlayer.git
cd CedarPlayer
./build.sh                     # release build -> build/Cedar Player.app
open "build/Cedar Player.app"
```

The build is a SwiftPM package without external dependencies; `build.sh` builds
the `.app`, copies `Info.plist` and `Resources/AppIcon.icns`, and signs it ad-hoc.
The version comes from `CEDAR_VERSION` and the build number from `CEDAR_BUILD`;
otherwise the commit count is used. Code comments and new commit messages are in English.

The icon is drawn in code (a dark rounded square, a blue crown and a play glyph):

```bash
swift Scripts/make-icon.swift Resources/AppIcon   # PNG + .iconset
iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns
```

### Release

```bash
Scripts/package-release.sh 1.5.1   # build, dist/CedarPlayer-1.5.1.dmg/.zip and .sha256
```

A `v*` tag (for example, `v1.5.1`) triggers `.github/workflows/release.yml`:
build, packaging and GitHub Release publication. If the repository secrets
`MACOS_CERTIFICATE`, `MACOS_CERTIFICATE_PASSWORD`, `KEYCHAIN_PASSWORD`,
`CEDAR_SIGN_IDENTITY`, `APPLE_ID`, `APPLE_TEAM_ID` and `APPLE_APP_PASSWORD` are
set, the app is signed with Developer ID and notarized
(`Scripts/sign-and-notarize.sh`). Without secrets the signing step is skipped and
the archive remains ad-hoc.

### Keyboard shortcuts

| Action | Keys |
|---|---|
| Play/pause | `Space` |
| Next / previous track | `⌘→` / `⌘←` |
| Volume up / down / mute | `⌘↑` / `⌘↓` / `⇧⌘M` |
| Shuffle | `⇧⌘S` |
| Equalizer | `⌘E` |
| Lyrics | `⌘L` |
| Mini player | `⌥⌘M` |
| VU meter | `⌘U` |
| Add files | `⌘O` |
| Artwork window | `⇧⌘P` |
| Playlist | `⌥⌘P` |
| Library | `⌘B` |
| Edit tags | `⌘T` |
| Undo removal | `⌥⌘Z` |
| Rate current track | `⌥1`…`⌥5`, clear with `⌥0` |
| Select track in list / play | `↑` `↓` / `Enter` |
| Cancel import | “Controls” menu |

Repeat, speed, meter style and service windows live in the “More” menu on the pane.

### Tests and CI

```bash
swift test        # XCTest: albums, CUE, ReplayGain (EBU R128 and tags), waveform,
                  # artwork cache, playlist import, tags, radio and UI
```

CI (`.github/workflows/ci.yml`) on `macos-latest`: release build, tests,
`.app` packaging and a CLI check.

UI tests render `PlayerPane`, `PlaylistPane`, `MiniPlayerView`, the equalizer,
VU meter and menu bar through `ImageRenderer` at 2x and verify their sizes and
that the frame is not empty.

CI also generates light and dark snapshots (`--snapshots`), compares them with
the baselines in `Tests/Snapshots` (`--snapshot-compare`, tolerance 10% mean
brightness difference after scaling to 64×64) and uploads the PNGs as an
artifact. Refresh the baselines with:

```bash
.build/debug/CedarPlayer --snapshots Tests/Snapshots
```

### Headless checks

```bash
APP="./build/Cedar Player.app/Contents/MacOS/CedarPlayer"
$APP --selftest /path/track.flac       # engine: duration, seek, EQ, spectrum
$APP --tags /path/track.flac           # tags, genre/year/composer, artwork, ReplayGain
$APP --cuesheet /path/album.cue        # CUE tracks
$APP --segment /path/album.cue 1       # segment playback
$APP --import /path/folder             # import with a report
$APP --albums /path/folder             # album grouping
$APP --playlist-import /path/folder "Name"   # import straight into a new playlist
$APP --writetags /path/track.flac title="Name" artist="Artist" track=3
$APP --cover "M83" "Hurry Up, We're Dreaming"
$APP --embedcover /path/track.flac /path/cover.png
$APP --audiodevices [uid]              # output devices and format, can switch
$APP --doctor                          # library, cache, permissions, settings
$APP --logotest https://host           # station logo lookup
$APP --watchtest /folder /path/track.flac   # auto-add a new file in a folder
$APP --crossfadetest /path/a.flac /path/b.flac   # overlap and track switch
$APP --gapless /path/a.flac /path/b.flac         # seamless join and gap measurement
$APP --radiotest /path/file.mp3        # AVPlayer radio branch
$APP --radiotest https://stream        # ICY metadata and stream errors
$APP --nowplaying /path/track.flac     # Now Playing dictionary and commands
$APP --eqdump                          # saved EQ settings
$APP --bench [--tracks 10000] [--playlist 5000]   # large library query benchmark
```

To experiment without touching the working library, point the app at a separate
directory — both `library.json` and the artwork cache will live there:

```bash
CEDAR_LIBRARY_DIR=/tmp/cedar-test $APP --import /path/folder
```

Window snapshot without screen recording (the window’s own layer is drawn):

```bash
CEDAR_LIBRARY_DIR=/tmp/cedar-test \
CEDAR_WINDOW_SHOT="$PWD/Docs/main-window.png" \
CEDAR_SHOT_TRACK=/path/track.flac \
"$APP" -showPlaylist YES -meterStyle spectrum
```

### Project structure

```
CedarPlayer/
├── Package.swift                 SwiftPM: executable + test target
├── build.sh                      .app build, icon and ad-hoc signing
├── Scripts/make-icon.swift       icon generation (PNG, iconset, icns)
├── Docs/main-window.png          README screenshot
├── Resources/Info.plist          bundle, document types (audio + CUE)
├── Tests/CedarPlayerTests/       XCTest
└── Sources/CedarPlayer/
    ├── CedarPlayerApp.swift      entry point, windows, menus, CLI modes
    ├── Theme.swift               palette, spacing and corner-radius scales
    ├── Track.swift               track model, metadata, quality
    ├── AudioTranscoder.swift     Ogg/Opus/WavPack → ALAC cache
    ├── OggMetadata.swift         Ogg Vorbis tags
    ├── OpusMetadata.swift        Opus tags
    ├── WavPackMetadata.swift     WavPack tags and stream info
    ├── Tags.swift                FLAC/ID3v2, folder artwork
    ├── TagWriter.swift           FLAC and MP3 tag writing
    ├── ReplayGain.swift          value parsing and safe gain
    ├── EBU128Meter.swift         EBU R128 loudness meter
    ├── ReplayGainScanner.swift   track/album scanning and progress
    ├── ReplayGainSheet.swift     ReplayGain scan sheet
    ├── MusicBrainzService.swift  release lookup, cache and rate limit
    ├── MusicBrainzSheet.swift    MusicBrainz search and apply sheet
    ├── ArtworkCache.swift        on-disk SHA-256 artwork cache
    ├── AlbumGroup.swift          album grouping
    ├── SmartPlaylist.swift       smart playlist rules
    ├── PlaylistFile.swift        M3U and PLS import/export
    ├── FolderWatcher.swift       folder observation
    ├── AudioDevices.swift        output devices and their format
    ├── RadioStation.swift        online station model
    ├── RadioLogoLoader.swift     station logo lookup and download
    ├── IcyMetadataReader.swift   StreamTitle from an ICY stream
    ├── CueSheet.swift            CUE parser and segments
    ├── ChapterParser.swift       MP4/M4B `chpl` chapter atoms
    ├── PlayerEngine.swift        AVAudioEngine, queue, segments, EQ, state
    ├── BiquadEQAudioUnit.swift   DSP equalizer on vDSP_biquadm
    ├── DSPState.swift            DSP settings model
    ├── DSPControls.swift         DSP controls
    ├── SpectrumAnalyzer.swift    FFT spectrum
    ├── LevelMeter.swift          RMS/peak per channel
    ├── Library.swift             library, playlists, import, storage
    ├── CoverArtService.swift     artwork search (iTunes, Deezer)
    ├── CoverPickerSheet.swift    found-artwork picker
    ├── TagEditorSheet.swift      tag editor sheet
    ├── NowPlayingService.swift   Now Playing and media commands
    ├── MainWindowView.swift      player + playlist, window sizing
    ├── PlayerPane.swift          player pane 520×240
    ├── PlaylistPane.swift        bottom track list
    ├── MoreMenuButton.swift      AppKit “More” menu
    ├── ContentView.swift         “Library” window
    ├── MeterViews.swift          visualizer styles and VU meter
    ├── SpectrogramView.swift     live spectrum waterfall window
    ├── WaveformView.swift        waveform analyzer, cache and seek strip
    ├── HostedAudioUnits.swift    third-party Audio Unit picker and parameters
    ├── EqualizerView.swift       equalizer
    ├── PlayerWindowView.swift    lyrics, mini player
    ├── ArtworkWindowView.swift   artwork window
    └── SettingsView.swift        settings
```

### Performance

List queries are cached in `Library.query` under “filter + search + sorting +
library revision”. The revision grows whenever tracks or playlists change, so
ratings, tag edits and removals invalidate the cache immediately. Search uses a
lowercased index rebuilt once per revision, playlists use a `UUID → Track`
dictionary, and list artwork is decoded through `NSCache` in
`ArtworkCache.image(for:)`.

The library window no longer subscribes to the whole engine: rows and album
cards observe it themselves (`LiveTrackRow`, `LiveAlbumCard`), while actions go
through `EnvironmentValues.player` without a subscription. Playlist-pane search
is applied with a 180 ms delay so the list is not rebuilt on every keystroke.

Benchmark on 10,000 tracks and a 5,000-track playlist (`--bench`, average on this
machine):

| Operation | Before | After |
|---|---:|---:|
| Repeated `visibleTracks` query | 10.8 ms | < 0.01 ms |
| Playlist tracks (5,000) | 5,418 ms | 3.4 ms |
| Search + sort, cold key | 37 ms | 30 ms |

With 50,000 tracks, a 20,000-track playlist is assembled in 17 ms; a cold search
remains expensive (about 155 ms), which the input delay hides.

### Visual system

- Theme: system, dark, light, Rosé Pine Dawn or Catppuccin
  (“Settings → Appearance”). The palette is adaptive: dark — background
  `#181A1E`, panels `#22252B`, text `#F2F4F7`, secondary `#A2A9B4`, accent
  `#7BA7FF`, separators `#323740`; light — background
  `#F2F3F5`, panels `#FFFFFF`, text `#1B1F27`, secondary `#5C6472`, accent
  `#3567C8`, separators `#D7DBE2`.
- Spacing 4 / 8 / 12 / 16 / 24, corner radii 6 / 8 / 12.
- Accent is used only for enabled state and the selected item.
- Typography: title 18 pt semibold, list 13 pt medium, artist 12 pt, time and
  technical data 11 pt (monospaced).
- Player pane 520×240, the playlist stretches; window 520×760, minimum 460×600. No glass or
  heavy shadows.

### Limitations

- No MPC, TTA, DST compression or bit-perfect WavPack DSD: WavPack DSD is
  decoded to PCM. Ogg Opus needs a macOS version whose Core Audio supports Opus.
- No DLNA/UPnP, AirPlay multi-room, CD ripping, ShazamKit, Last.fm, audio/video
  conversion or Apple Music sync.
- Oversampling and bit-perfect output for the equalizer are not implemented.
- Artwork found in online databases is stored in the library but is not embedded
  into the file.
- Tag writing is supported only for FLAC and MP3.
- Ogg Vorbis/Opus/WavPack are fully decoded into the cache on first playback;
  long WavPack albums mean a noticeable delay and disk usage.
- ReplayGain scanning skips CUE segments and DSD; Ogg/Opus/WavPack are scanned
  through the ALAC cache.

### License

MIT — see [LICENSE](LICENSE). The project is educational and the code is original.

---

<a id="russian"></a>
## 🇷🇺 Русский

Компактный аудиоплеер для macOS на SwiftUI: библиотека с тегами и обложками,
плейлисты, CUE-образы, свой DSP-эквалайзер, спектральный визуализатор, Now Playing
и медиа-клавиши. Весь код и графика — собственные, сторонние плееры и их ресурсы
не используются.

![Главное окно: плеер и плейлист](Docs/main-window.png)

### Возможности

**Воспроизведение**
- MP3, AAC/M4A, ALAC, WAV, AIFF, FLAC, CAF — всё, что декодирует Core Audio.
- Ogg Vorbis, Opus и WavPack: собственные декодеры и теги; при первом
  воспроизведении трек кэшируется в ALAC. WavPack с CUE играется как один
  файл с сегментами.
- DSF (DSD64–256) через DoP и отдельный bit-perfect вывод CoreAudio: hog mode,
  integer format, без громкости, EQ и кроссфейда. Нужен DAC с поддержкой
  нужной частоты DoP; поддерживается стерео DSF. DFF без DST поддерживается; DST-сжатие пока нет.
- Скорость 0.5×–2× с независимым сдвигом тона ±2400 центов, перемешивание,
  повтор (выкл. / список / один трек), mute.
- Запоминание последнего трека и позиции при запуске.
- Плавные переходы: затухание в конце и нарастание в начале трека (0 / 0.5 / 1 / 2 с).
- Gapless: при выключенном кроссфейде автоматический переход не гасит конец и не
  нарастает в начале — треки стыкуются без секундной тишины. Остаточный разрыв
  планирования ~15 мс (замер `--gapless`), на слух неразличим.
- Истинный кроссфейд: два `AVAudioPlayerNode` сведены в общий микшер, следующий
  трек входит с наложением (2 / 4 / 6 с, по умолчанию выключен). Во время
  кроссфейда уровни пересчитываются на 30 Гц, старый трек уходит линейно, новый
  приходит; перемотка, пауза и ручное переключение отменяют переход.
- Повтор A–B и именованные закладки в треках: переход к закладке, повтор её
  фрагмента, переименование и удаление.
- Главы в MP4/M4B: атомы глав (`chpl` и метаданные AVFoundation) превращаются
  в меню глав рядом со временем; выбор главы перематывает к её началу.
- Выравнивание громкости по ReplayGain: режимы «по трекам» и «по альбому»,
  `REPLAYGAIN_TRACK_GAIN`/`PEAK` и `REPLAYGAIN_ALBUM_GAIN`/`PEAK` во FLAC и
  `TXXX` в ID3, отдельный узел усиления перед микшером. В альбомном режиме
  используются альбомные теги, при их отсутствии — трековые; автоматический
  буст ограничен +6 дБ, есть preamp ±12 дБ и защита от клиппинга с потолком
  0…−6 dBFS. Включается в настройках или «Ещё → Выравнивать громкость».

**Теги, обложки, правка**
- Свои парсеры: FLAC (STREAMINFO, Vorbis comments, PICTURE), ID3v2.2/2.3/2.4,
  ID3v1, APE-теги (включая обложку), RIFF INFO и чанк `ID3 ` в WAV/AIFF,
  AVFoundation как фолбэк для m4a/aac; обложки из папки (`cover`, `folder`, `front`, `album`).
- Из тегов читаются название, исполнитель, альбом, исполнитель альбома, номер
  трека и диска, жанр, год, композитор, ReplayGain; всё это видно в подсказке
  к треку и в прогресс-баре.
- Запись тегов в файл (⌘T): FLAC и MP3 (ID3v2.4), включая жанр, год и
  композитора; обложка APIC сохраняется, аудиоданные не перекодируются, запись
  атомарная.
- Сканер ReplayGain на чистом Swift (EBU R128): режимы «каждый трек», «один
  альбом» и «альбомы по тегам», прогресс и отмена; результаты кэшируются по
  URL и дате изменения файла. Пик измеряется с 4-кратным оверсэмплингом
  (true peak), RG-теги пишутся во FLAC/MP3, остальные метаданные сохраняются.
- Автопоиск обложек при импорте (включается в настройках): для треков без
  картинки запрос уходит в iTunes/Deezer по альбому и исполнителю, результат
  применяется ко всем трекам альбома.
- Поиск обложки в базах, если её нет: лупа на пустой обложке, контекстные меню,
  «Ещё → Найти обложку…». Источники — iTunes Search API и Deezer, найденное можно
  применить ко всему альбому и встроить в файл (FLAC `PICTURE`, MP3 `APIC`).
- Кэш обложек на диске по SHA-256: в `library.json` только ключи, одинаковые
  картинки занимают один файл.
- Поиск в MusicBrainz: релизы по альбому и исполнителю, предпросмотр списка
  треков, сопоставление по номеру, названию или длительности; можно применить
  название, исполнителя, альбом, исполнителя альбома, год, номера трека и диска
  и обложку из Cover Art Archive к одному треку или всему альбому. Теги FLAC/MP3
  записываются, ответы кэшируются на 7 дней, запросы ограничены одним в секунду;
  сервис отключается в настройках.

**CUE**
- Разбор `.cue` (FILE/TRACK/INDEX/PERFORMER/TITLE): один аудиофайл превращается
  в треки-сегменты по `startFrame/endFrame`, без дублирования файла.

**Библиотека**
- Импорт файлов и папок, drag & drop, поиск, сортировка, плейлисты.
- Фильтры библиотеки по жанру, году, формату и качеству; массовые действия
  с выделенными треками.
- Выделение всех треков (⌘A) и удаление выбранных из плейлиста или библиотеки;
  файлы на диске не удаляются.
- Очередь «Играть следующим» и «Добавить в очередь»: отдельное окно,
  удаление треков, сохранение между запусками.
- Папка, брошенная на «Новый плейлист» или в окно без выбранного плейлиста,
  создаёт плейлист с именем папки; при броске на пустой плейлист с именем-
  заглушкой он переименовывается. В меню плейлиста — «Переименовать»,
  «Очистить» и «Удалить»; очистка и удаление не трогают файлы и библиотеку.
- Если в плейлисте выбран свой список, импорт и перетаскивание добавляют треки
  сразу в него (раньше они попадали только в «Все треки»).
- Папки наблюдения: выбранные каталоги отслеживаются через `DispatchSource`,
  новые аудиофайлы добавляются в библиотеку автоматически (с задержкой 1.5 с,
  чтобы не ловить недописанные файлы).
- Устойчивый импорт: пустые и битые файлы пропускаются, дубликаты не добавляются,
  отчёт вида `Добавлено: N · дубликатов: M · не читается: …`; импорт можно прервать.
- Окно «Библиотека»: список и сетка альбомов (группировка по альбому и
  исполнителю альбома, треки по номеру, обложка из первого трека с картинкой).
- Пропавшие файлы не выбрасываются из библиотеки: при загрузке они помечаются,
  показываются серыми со значком, двойной клик открывает выбор нового пути
  («Найти файл…»), оценки и обложка сохраняются. Пункт меню «Проверить файлы
  библиотеки» обновляет пометки после подключения диска.

**Эквалайзер и индикаторы**
- Окно эквалайзера и DSP с вкладками: 12 полос 60 Гц – 16 кГц, Q 0.5–7,
  предусилитель ±15 дБ, тембр, стерео, фильтры и реверберация.
- Свой DSP: каскад peaking-biquad на канал через `vDSP_biquadm` в `AUAudioUnit`,
  без ресемплинга.
- Сторонние Audio Units: вкладка «Audio Units» показывает установленные
  AUv3-эффекты, вставляет выбранный между эквалайзером и реверберацией,
  показывает доступные для записи параметры и запоминает выбор, bypass и
  состояние плагина между запусками.
- Пресеты, сохранение настроек между запусками.
- Визуализатор 5 стилей: сегменты, полосы, LED-точки, FFT-спектр (1024 точки,
  48 полос) и волна с перемоткой. Первые четыре стиля переключаются кликом,
  волна работает как поверхность seek с отображением прогресса.
- Полоса перемотки: обычный прогресс-бар или волна (Настройки → «Полоса
  перемотки»). В режиме «Волна» волна заменяет прогресс-бар, а маленький
  индикатор переключается на спектр.
- Окно спектрограммы: живой водопад FFT-спектра воспроизведения, текущий
  кадр справа (Управление → Спектрограмма).
- Отдельное окно аналогового VU-метра: два калиброванных прибора L/R,
  0 VU = −12 dBFS, шкала −20…+3 VU, баллистика 300 мс (одно-полюсное сглаживание
  сырого RMS), красная зона от 0 VU и LED, загорающийся вместе со стрелкой в этой
  зоне (без рассинхрона по пику), показания в VU. Громкости здесь нет.

**Вывод звука**
- Выбор выходного устройства в настройках (CoreAudio, UID сохраняется). При
  переключении движок перезапускается и воспроизведение продолжается с той же
  позиции.
- Показывается реальный формат устройства: частота, битность и число каналов
  (`48 кГц · 32 бит · 2 кан.`), в настройках и в подсказке к прогресс-бару.

**Системная интеграция**
- Now Playing: название, исполнитель, альбом, номер, длительность, позиция,
  скорость, обложка.
- Медиа-клавиши и пульт: play/pause, вперёд/назад, перемотка, stop.
- Плеер в строке меню: трек и исполнитель, назад/play/вперёд, формат вывода,
  «Открыть плеер» и «Выход».
- Dock-меню: воспроизвести/пауза, следующий и предыдущий трек, показать плеер.
- Язык интерфейса: системный, русский или английский («Настройки → Язык»).
- Проверка обновлений при запуске через публичные GitHub Releases; отключается
  в настройках.
- Окна обложки, текста песни (`.lrc`), настроек; открытие файлов из Finder.
- Онлайн-радио: станции (имя + URL) хранятся в библиотеке, запускаются через
  `AVPlayer`; play/pause работают с пульта и медиа-клавиш, Now Playing показывает
  название станции, перемотки для потока нет (вместо неё «Прямой эфир»).
- Логотипы станций: при добавлении можно указать URL картинки, иначе ищутся
  `apple-touch-icon.png`, `favicon.ico` и `logo.png` на хосте. Логотип кэшируется
  по SHA-256 и показывается в сайдбаре, основном и мини-плеере.
- ICY-метаданные: отдельное соединение с `Icy-MetaData: 1` вытаскивает
  `StreamTitle`; строку «исполнитель - трек» плеер делит на две (разделитель —
  только дефис с пробелами, поэтому `Jay-Z` остаётся именем), показывает в двух
  строках и отдаёт в Now Playing: трек, исполнитель, станция как альбом.
- Буферизация показывается в строке станции, при обрыве плеер сам переподключается
  (до трёх попыток с паузой 3 с); если поток так и не поднялся — ошибка в строке
  ошибки плеера.
- Мини-плеер: вращающаяся «пластинка» с обложкой на 33 об/мин (как винил;
  на паузе замирает), название и исполнитель,
  тонкий прогресс с временем, назад / play / вперёд. Цвета и кнопки — как в
  основном плеере; окно 320×96 по умолчанию, минимум 286×92, тянется за угол.
  Пока мини-плеер открыт, главное окно скрыто; кнопка в правом верхнем углу
  возвращает в обычный режим (и закрывает мини-плеер).

### Установка

#### Готовый архив

Собранные версии — в [Releases](https://github.com/andfriden/CedarPlayer/releases).
Скачайте `CedarPlayer-<версия>.dmg`, откройте образ и перетащите
`Cedar Player.app` на ярлык «Applications» — приложение сразу окажется
в «Программах». Если релиз собран без сертификата Developer ID, macOS покажет
предупреждение: откройте приложение через правый клик → «Открыть» либо снимите
карантин командой `xattr -dr com.apple.quarantine "/Applications/Cedar Player.app"`.

Рядом с DMG лежит `.sha256`; проверка:

```bash
shasum -a 256 -c CedarPlayer-1.5.1.dmg.sha256
```

В релизе также остаётся zip-архив для тех, кому удобнее распаковать вручную.

#### Из исходников

Требования: macOS 13+, Xcode 15+ (проверено на Swift 6.3.2).

```bash
git clone git@github.com:andfriden/CedarPlayer.git
cd CedarPlayer
./build.sh                     # релизная сборка -> build/Cedar Player.app
open "build/Cedar Player.app"
```

Сборка — SwiftPM-пакет без внешних зависимостей; `build.sh` собирает `.app`,
кладёт `Info.plist`, иконку `Resources/AppIcon.icns` и подписывает ad-hoc.
Комментарии в коде и новые сообщения коммитов — на английском.
Версия задаётся `CEDAR_VERSION`, номер сборки — `CEDAR_BUILD`, иначе берётся
количество коммитов.

Иконка рисуется кодом (тёмный скруглённый квадрат, голубая крона и значок play):

```bash
swift Scripts/make-icon.swift Resources/AppIcon   # PNG + .iconset
iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns
```

### Релиз

```bash
Scripts/package-release.sh 1.5.1   # сборка, dist/CedarPlayer-1.5.1.dmg/.zip и .sha256
```

Тег `v*` (например, `v1.5.1`) запускает `.github/workflows/release.yml`: сборка, упаковка и
публикация GitHub Release. Если в секретах репозитория заданы
`MACOS_CERTIFICATE`, `MACOS_CERTIFICATE_PASSWORD`, `KEYCHAIN_PASSWORD`,
`CEDAR_SIGN_IDENTITY`, `APPLE_ID`, `APPLE_TEAM_ID` и `APPLE_APP_PASSWORD`,
приложение подписывается Developer ID и нотаризуется (`Scripts/sign-and-notarize.sh`).
Без секретов шаг подписи пропускается, архив остаётся ad-hoc.

### Горячие клавиши

| Действие | Клавиши |
|---|---|
| Воспроизвести/пауза | `Пробел` |
| Следующий / предыдущий трек | `⌘→` / `⌘←` |
| Громче / тише / mute | `⌘↑` / `⌘↓` / `⇧⌘M` |
| Перемешивание | `⇧⌘S` |
| Эквалайзер | `⌘E` |
| Текст песни | `⌘L` |
| Мини-плеер | `⌥⌘M` |
| VU-метр | `⌘U` |
| Добавить файлы | `⌘O` |
| Окно обложки | `⇧⌘P` |
| Плейлист | `⌥⌘P` |
| Библиотека | `⌘B` |
| Правка тегов | `⌘T` |
| Отменить удаление | `⌥⌘Z` |
| Оценка текущего трека | `⌥1`…`⌥5`, снять — `⌥0` |
| Выбор трека в списке / играть | `↑` `↓` / `Enter` |
| Отменить импорт | меню «Управление» |

Повтор, скорость, стиль индикатора и сервисные окна — в меню «Ещё» на панели.

### Тесты и CI

```bash
swift test        # XCTest: альбомы, CUE, ReplayGain (EBU R128 и теги), волна,
                  # кэш обложек, импорт в плейлист, теги, радио и UI
```

CI (`.github/workflows/ci.yml`) на `macos-latest`: release-сборка, тесты,
упаковка `.app` и проверка CLI.

UI-тесты рисуют `PlayerPane`, `PlaylistPane`, `MiniPlayerView`, эквалайзер,
VU-метр и меню-бар через `ImageRenderer` в двойном разрешении и проверяют
размеры и непустоту кадра.

CI дополнительно генерирует набор снимков (`--snapshots`) в светлой и тёмной
темах, сравнивает их с эталонами `Tests/Snapshots` (`--snapshot-compare`,
допуск 10 % средней разницы яркости после приведения к 64×64) и выкладывает
PNG артефактом. Эталоны обновляются командой:

```bash
.build/debug/CedarPlayer --snapshots Tests/Snapshots
```

### Проверка без интерфейса

```bash
APP="./build/Cedar Player.app/Contents/MacOS/CedarPlayer"
$APP --selftest /путь/трек.flac        # движок: длительность, seek, EQ, спектр
$APP --tags /путь/трек.flac            # теги, жанр/год/композитор, обложка, ReplayGain
$APP --cuesheet /путь/album.cue        # треки CUE
$APP --segment /путь/album.cue 1       # воспроизведение сегмента
$APP --import /путь/папка              # импорт с отчётом
$APP --albums /путь/папка              # группировка по альбомам
$APP --playlist-import /путь/папка "Имя"   # импорт сразу в новый плейлист
$APP --writetags /путь/трек.flac title="Имя" artist="Кто" track=3
$APP --cover "M83" "Hurry Up, We're Dreaming"
$APP --embedcover /путь/трек.flac /путь/обложка.png
$APP --audiodevices [uid]              # устройства вывода и формат, можно переключить
$APP --doctor                          # библиотека, кэш, права, настройки
$APP --logotest https://хост           # поиск логотипа станции
$APP --watchtest /папка /путь/трек.flac  # автодобавление нового файла в папке
$APP --crossfadetest /путь/a.flac /путь/b.flac   # наложение и смена трека
$APP --gapless /путь/a.flac /путь/b.flac         # стык без фейдов и замер разрыва
$APP --radiotest /путь/файл.mp3        # радио-ветка AVPlayer
$APP --radiotest https://поток          # ICY-метаданные и ошибки потока
$APP --nowplaying /путь/трек.flac      # словарь Now Playing и команды
$APP --eqdump                          # сохранённые настройки EQ
$APP --bench [--tracks 10000] [--playlist 5000]   # замер выборок большой библиотеки
```

Для экспериментов без риска для рабочей библиотеки задайте отдельный каталог —
туда пойдут и `library.json`, и кэш обложек:

```bash
CEDAR_LIBRARY_DIR=/tmp/cedar-test $APP --import /путь/папка
```

Скриншот окна без записи экрана (рисуется собственный слой окна):

```bash
CEDAR_LIBRARY_DIR=/tmp/cedar-test \
CEDAR_WINDOW_SHOT="$PWD/Docs/main-window.png" \
CEDAR_SHOT_TRACK=/путь/трек.flac \
"$APP" -showPlaylist YES -meterStyle spectrum
```

### Структура

```
CedarPlayer/
├── Package.swift                 SwiftPM: executable + test target
├── build.sh                      сборка .app, иконка и ad-hoc подпись
├── Scripts/make-icon.swift       генерация иконки (PNG, iconset, icns)
├── Docs/main-window.png          скриншот для README
├── Resources/Info.plist          бандл, типы документов (аудио + CUE)
├── Tests/CedarPlayerTests/       XCTest
└── Sources/CedarPlayer/
    ├── CedarPlayerApp.swift      точка входа, окна, меню, CLI-режимы
    ├── Theme.swift               палитра, шкалы отступов и скруглений
    ├── Track.swift               модель трека, метаданные, качество
    ├── AudioTranscoder.swift     Ogg/Opus/WavPack → ALAC-кэш
    ├── OggMetadata.swift         Ogg Vorbis-теги
    ├── OpusMetadata.swift        Opus-теги
    ├── WavPackMetadata.swift     WavPack-теги и параметры
    ├── Tags.swift                FLAC/ID3v2, обложки из папки
    ├── TagWriter.swift           запись тегов FLAC и MP3
    ├── ReplayGain.swift          разбор значений и безопасное усиление
    ├── EBU128Meter.swift         измеритель EBU R128
    ├── ReplayGainScanner.swift   сканирование треков и альбомов
    ├── ReplayGainSheet.swift     окно сканирования ReplayGain
    ├── MusicBrainzService.swift  поиск релизов, кэш и rate limit
    ├── MusicBrainzSheet.swift    окно поиска и применения MusicBrainz
    ├── ArtworkCache.swift        дисковый кэш обложек по SHA-256
    ├── AlbumGroup.swift          группировка по альбомам
    ├── SmartPlaylist.swift       правила умных подборок
    ├── PlaylistFile.swift        импорт/экспорт M3U и PLS
    ├── FolderWatcher.swift       наблюдение за папками
    ├── AudioDevices.swift        устройства вывода и их формат
    ├── RadioStation.swift        модель онлайн-станции
    ├── RadioLogoLoader.swift     поиск и загрузка логотипа станции
    ├── IcyMetadataReader.swift   StreamTitle из ICY-потока
    ├── CueSheet.swift            парсер CUE и сегменты
    ├── ChapterParser.swift       атомы глав `chpl` в MP4/M4B
    ├── PlayerEngine.swift        AVAudioEngine, очередь, сегменты, EQ, состояние
    ├── BiquadEQAudioUnit.swift   DSP-эквалайзер на vDSP_biquadm
    ├── DSPState.swift            модель настроек DSP
    ├── DSPControls.swift         панель управления DSP
    ├── SpectrumAnalyzer.swift    FFT-спектр
    ├── WaveformView.swift        анализ волны, кэш и seek-полоса
    ├── HostedAudioUnits.swift    выбор и параметры сторонних Audio Unit
    ├── LevelMeter.swift          RMS/пик по каналам
    ├── Library.swift             библиотека, плейлисты, импорт, хранение
    ├── CoverArtService.swift     поиск обложек (iTunes, Deezer)
    ├── CoverPickerSheet.swift    выбор найденной обложки
    ├── TagEditorSheet.swift      лист правки тегов
    ├── NowPlayingService.swift   Now Playing и медиа-команды
    ├── MainWindowView.swift      плеер + плейлист, размеры окна
    ├── PlayerPane.swift          панель плеера 520×240
    ├── PlaylistPane.swift        нижний список треков
    ├── MoreMenuButton.swift      меню «Ещё» на AppKit
    ├── ContentView.swift         окно «Библиотека»
    ├── MeterViews.swift          стили визуализатора и VU-метр
    ├── SpectrogramView.swift     окно спектрограммы
    ├── EqualizerView.swift       эквалайзер
    ├── PlayerWindowView.swift    текст песни, мини-плеер
    ├── ArtworkWindowView.swift   окно обложки
    └── SettingsView.swift        настройки
```

### Производительность

Выборка списка кэшируется в `Library.query` по ключу «фильтр + поиск +
сортировка + ревизия библиотеки». Ревизия растёт при изменении треков или
плейлистов, поэтому оценки, правка тегов и удаление сразу сбрасывают кэш.
Для поиска один раз на ревизию строится нижнерегистровый индекс, для
плейлистов — словарь `UUID → Track`, а обложки списков декодируются через
`NSCache` в `ArtworkCache.image(for:)`.

Окно библиотеки больше не подписано на движок целиком: строки и карточки
альбомов наблюдают его сами (`LiveTrackRow`, `LiveAlbumCard`), а действия
идут через `EnvironmentValues.player` без подписки. Поиск в панели плейлиста
применяется с задержкой 180 мс, чтобы не пересобирать список на каждый символ.

Замер на 10 000 треках и плейлисте из 5 000 (`--bench`, среднее на этой машине):

| Операция | До | После |
|---|---:|---:|
| Повторная выборка `visibleTracks` | 10.8 мс | < 0.01 мс |
| Треки плейлиста (5 000) | 5 418 мс | 3.4 мс |
| Поиск + сортировка, холодный ключ | 37 мс | 30 мс |

На 50 000 треках треки плейлиста из 20 000 собираются за 17 мс; холодный
поиск остаётся дорогим (около 155 мс), его скрывает задержка ввода.

### Визуальная система

- Тема: системная, тёмная, светлая, Rosé Pine Dawn или Catppuccin («Настройки → Оформление»).
  Палитра адаптивная: тёмная — фон `#181A1E`, панели `#22252B`, текст `#F2F4F7`,
  вторичный `#A2A9B4`, акцент `#7BA7FF`, разделители `#323740`; светлая — фон
  `#F2F3F5`, панели `#FFFFFF`, текст `#1B1F27`, вторичный `#5C6472`, акцент
  `#3567C8`, разделители `#D7DBE2`.
- Отступы 4 / 8 / 12 / 16 / 24, скругления 6 / 8 / 12.
- Акцент — только включённое состояние и выбранный элемент.
- Типографика: название 18 pt semibold, список 13 pt medium, исполнитель 12 pt,
  время и техданные 11 pt (моноширинно).
- Панель плеера 520×240, плейлист растягивается; окно 520×760, минимум 460×600.
  Стекло и тяжёлые тени не используются.

### Ограничения

- Нет MPC, TTA, DST-сжатия и bit-perfect WavPack DSD: WavPack DSD декодируется
  в PCM. Нет встроенного декодера Ogg Opus для старых macOS, где Core Audio
  не поддерживает Opus.
- Нет DLNA/UPnP, AirPlay-мультирум, CD-рипинга, ShazamKit, Last.fm, конвертации
  аудио и видео, синхронизации с Apple Music.
- Oversampling и bit-perfect вывод для эквалайзера не реализованы.
- Обложки, найденные в базах, сохраняются в библиотеке, но не встраиваются в файл.
- Запись тегов поддерживается только для FLAC и MP3.
- Ogg Vorbis/Opus/WavPack при первом запуске декодируются целиком в кэш;
  для длинных WavPack-альбомов это заметная пауза и место на диске.
- Сканер ReplayGain пропускает CUE-сегменты и DSD; Ogg/Opus/WavPack
  сканируются через ALAC-кэш.

### Лицензия

MIT — см. [LICENSE](LICENSE). Проект учебный, код собственный.
