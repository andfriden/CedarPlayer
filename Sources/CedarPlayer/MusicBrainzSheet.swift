import SwiftUI
import AppKit

/// Search MusicBrainz releases and apply metadata and cover art to a track
/// or its whole album.
struct MusicBrainzSheet: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var engine: PlayerEngine
    @Environment(\.dismiss) private var dismiss

    let track: Track

    @State private var query: String
    @State private var releases: [MusicBrainzRelease] = []
    @State private var selectedID: String?
    @State private var detail: MusicBrainzReleaseDetail?
    @State private var cover: Data?
    @State private var isSearching = false
    @State private var isLoadingDetail = false
    @State private var isApplying = false
    @State private var detailToken = 0
    @State private var errorMessage: String?
    @State private var applyToAlbum = true
    @State private var includeCover = true
    @State private var writeTags = true

    init(track: Track) {
        self.track = track
        let artist = track.albumArtist.isEmpty ? track.artist : track.albumArtist
        _query = State(initialValue: MusicBrainzService.query(artist: artist,
                                                              album: track.album,
                                                              fallbackTitle: track.title))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.separator)
            HStack(spacing: 0) {
                releaseList
                    .frame(width: 270)
                Divider().overlay(Theme.separator)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider().overlay(Theme.separator)
            footer
        }
        .frame(width: 780, height: 640)
        .background(Theme.panel)
        .task {
            if releases.isEmpty { await search() }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MusicBrainz")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    Text([track.displayArtist, track.album]
                        .filter { !$0.isEmpty }
                        .joined(separator: " · "))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                Spacer()
                if isSearching {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            HStack(spacing: Theme.Space.s) {
                TextField(L10n.string("Запрос к MusicBrainz"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.Fonts.caption)
                    .onSubmit { Task { await search() } }
                Button(L10n.string("Найти")) {
                    Task { await search() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isSearching)
            }
        }
        .padding(Theme.Space.l)
    }

    // MARK: Releases

    private var releaseList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if releases.isEmpty {
                    Text(isSearching
                         ? L10n.string("Ищу релизы…")
                         : L10n.string("Введите запрос и нажмите «Найти»."))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(Theme.Space.l)
                } else {
                    ForEach(releases) { release in
                        Button {
                            select(release)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(release.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(release.artist)
                                    .font(Theme.Fonts.caption)
                                    .foregroundStyle(Theme.secondaryText)
                                    .lineLimit(1)
                                Text(release.detailsText)
                                    .font(.system(size: 10))
                                    .foregroundStyle(Theme.secondaryText.opacity(0.8))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Theme.Space.m)
                            .padding(.vertical, 9)
                            .background(selectedID == release.id
                                        ? Theme.accent.opacity(0.14)
                                        : Color.clear)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(Theme.separator)
                    }
                }
            }
        }
    }

    // MARK: Detail

    @ViewBuilder
    private var detailPane: some View {
        if isLoadingDetail {
            VStack(spacing: Theme.Space.s) {
                ProgressView()
                Text(L10n.string("Загружаю релиз…"))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            VStack(spacing: Theme.Space.s) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.orange)
                Text(errorMessage)
                    .font(Theme.Fonts.artist)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Theme.Space.xl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let detail {
            detailView(detail)
        } else {
            VStack(spacing: Theme.Space.s) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(Theme.secondaryText)
                Text(L10n.string("Выберите релиз слева"))
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailView(_ detail: MusicBrainzReleaseDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(alignment: .top, spacing: Theme.Space.m) {
                    coverView
                        .frame(width: 104, height: 104)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(detail.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text(detail.artist)
                            .font(Theme.Fonts.artist)
                            .foregroundStyle(Theme.secondaryText)
                        Text(detail.detailsText)
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.secondaryText)
                        Text(L10n.format("Треков в релизе: %ld", detail.tracks.count))
                            .font(Theme.Fonts.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                }

                Divider().overlay(Theme.separator)

                if detail.tracks.isEmpty {
                    Text(L10n.string("В этом релизе нет списка треков."))
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.secondaryText)
                } else {
                    Text(L10n.string("Сопоставление с библиотекой"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    ForEach(currentMatches, id: \.local.id) { match in
                        matchRow(match)
                        Divider().overlay(Theme.separator)
                    }
                }
            }
            .padding(Theme.Space.l)
        }
    }

    @ViewBuilder
    private var coverView: some View {
        if let cover, let image = NSImage(data: cover) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Theme.subtle
                Image(systemName: "photo")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    private func matchRow(_ match: MusicBrainzMatch) -> some View {
        HStack(alignment: .top, spacing: Theme.Space.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(match.local.displayTitle)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text([match.local.trackNumber > 0 ? String(match.local.trackNumber) : "",
                      match.local.timeText]
                    .filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(match.remote?.title ?? L10n.string("Не сопоставлено"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(match.remote == nil ? Theme.secondaryText : Theme.text)
                    .lineLimit(2)
                if let remote = match.remote {
                    Text("\(remote.disc)-\(remote.number)"
                         + (remote.length.map { " · \(timeText($0))" } ?? ""))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Theme.Space.m) {
            Toggle(L10n.string("Обложка"), isOn: $includeCover)
            Toggle(L10n.string("Записать теги в файлы"), isOn: $writeTags)
                .disabled(!hasWritableTracks)
            Toggle(L10n.string("Весь альбом"), isOn: $applyToAlbum)
                .disabled(track.album.isEmpty)
            Spacer()
            Button(L10n.string("Закрыть")) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(isApplying ? L10n.string("Применяю…") : L10n.string("Применить")) {
                Task { await apply() }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(detail == nil || isApplying || currentMatches.allSatisfy { $0.remote == nil })
        }
        .font(Theme.Fonts.artist)
        .foregroundStyle(Theme.secondaryText)
        .toggleStyle(.checkbox)
        .padding(Theme.Space.l)
    }

    // MARK: Data

    private var localTracks: [Track] {
        let ids: Set<UUID>
        if applyToAlbum, !track.album.isEmpty {
            ids = library.albumTrackIDs(for: track)
        } else {
            ids = [track.id]
        }
        let tracks = ids.compactMap { library.track(with: $0) }
        guard !tracks.isEmpty else { return [track] }
        return tracks.sorted {
            if $0.discNumber != $1.discNumber { return $0.discNumber < $1.discNumber }
            if $0.trackNumber != $1.trackNumber { return $0.trackNumber < $1.trackNumber }
            return $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending
        }
    }

    private var currentMatches: [MusicBrainzMatch] {
        guard let detail else { return [] }
        return MusicBrainzMatcher.matches(localTracks: localTracks, remoteTracks: detail.tracks)
    }

    private var hasWritableTracks: Bool {
        localTracks.contains { TagWriter.supportsWriting($0.url) }
    }

    private func select(_ release: MusicBrainzRelease) {
        selectedID = release.id
        Task { await loadDetail(release.id) }
    }

    private func search() async {
        guard !isSearching else { return }
        guard MusicBrainzService.isEnabled else {
            errorMessage = L10n.string("MusicBrainz выключен в настройках.")
            return
        }
        isSearching = true
        errorMessage = nil
        detail = nil
        cover = nil
        selectedID = nil
        detailToken += 1
        defer { isSearching = false }

        do {
            releases = try await MusicBrainzService.shared.searchReleases(query: query)
            if let first = releases.first {
                selectedID = first.id
                Task { await loadDetail(first.id) }
            } else {
                errorMessage = L10n.string("Релиз не найден в MusicBrainz")
            }
        } catch {
            releases = []
            errorMessage = error.localizedDescription
        }
    }

    private func loadDetail(_ id: String) async {
        detailToken += 1
        let token = detailToken
        isLoadingDetail = true
        errorMessage = nil
        detail = nil
        cover = nil

        do {
            let value = try await MusicBrainzService.shared.release(id: id)
            guard token == detailToken else { return }
            detail = value
            isLoadingDetail = false

            // Cover art is optional and must not hold the release details
            // behind a slow Cover Art Archive request.
            let image = await MusicBrainzService.shared.frontCover(releaseID: id)
            guard token == detailToken else { return }
            if let image, NSImage(data: image) != nil {
                cover = image
            }
        } catch {
            guard token == detailToken else { return }
            errorMessage = error.localizedDescription
            isLoadingDetail = false
        }
    }

    private func apply() async {
        guard let detail else { return }
        isApplying = true
        defer { isApplying = false }

        var metadata: [UUID: MusicBrainzMetadata] = [:]
        var urls: [UUID: URL] = [:]
        for match in currentMatches {
            guard let remote = match.remote else { continue }
            metadata[match.local.id] = MusicBrainzMetadata(
                title: remote.title,
                artist: remote.artist.isEmpty ? detail.artist : remote.artist,
                album: detail.title,
                albumArtist: detail.artist,
                year: detail.year,
                trackNumber: remote.number,
                discNumber: remote.disc
            )
            urls[match.local.id] = match.local.url
        }
        guard !metadata.isEmpty else {
            errorMessage = L10n.string("Не удалось сопоставить треки с релизом.")
            return
        }

        var coverData = includeCover ? cover : nil
        if includeCover, coverData == nil {
            coverData = await MusicBrainzService.shared.frontCover(releaseID: detail.id)
        }
        if let data = coverData, NSImage(data: data) == nil {
            coverData = nil
        }

        // File writes happen off the main actor; the library update stays on it.
        var tagFailures = 0
        var artworkFailures = 0
        if writeTags {
            var edits: [(TagEdit, URL)] = []
            for (id, value) in metadata {
                guard let url = urls[id], TagWriter.supportsWriting(url) else { continue }
                let local = library.track(with: id)
                edits.append((TagEdit(title: value.title,
                                      artist: value.artist,
                                      album: value.album,
                                      albumArtist: value.albumArtist,
                                      trackNumber: value.trackNumber,
                                      discNumber: value.discNumber,
                                      genre: local?.genre ?? "",
                                      year: value.year,
                                      composer: local?.composer ?? ""),
                              url))
            }
            tagFailures = await TagIO.writeTags(edits).count
            if let data = coverData {
                artworkFailures = await TagIO.embedArtwork(data,
                                                           to: edits.map(\.1),
                                                           embed: true).count
            }
        }

        // Library/metadata update (never performs file writes itself).
        let result = library.applyMusicBrainz(metadata,
                                              cover: coverData,
                                              writeTags: false)
        var status = L10n.format("MusicBrainz: обновлено %ld треков", result.updated)
        if tagFailures > 0 {
            status += L10n.format(" · ошибок записи тегов: %ld", tagFailures)
        }
        if artworkFailures > 0 {
            status += L10n.format(" · ошибок записи обложки: %ld", artworkFailures)
        }
        library.statusMessage = status

        if let updated = library.track(with: track.id) {
            engine.syncCurrentTrack(with: updated)
        }
        NowPlayingService.shared.refreshNow()
        dismiss()
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

extension Notification.Name {
    /// Posted by the Commands menu, PlaylistPane, ContentView and PlayerPane
    /// (with a Track object); observed in MainWindowView.
    static let lookupMusicBrainz = Notification.Name("cedar.lookupMusicBrainz")
}
