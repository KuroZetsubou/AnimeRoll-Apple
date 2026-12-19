import AnimeRollKit
import SwiftUI

/// Title page: banner backdrop, info on the left, Guarda / Trova episodi / Lista, then Episodi or Simili (AniList).
struct TVTitleView: View {
    let ref: TitleRef
    @Environment(AppSession.self) private var session
    @Environment(OfflineDownloads.self) private var offline
    @State private var media: AniListMedia?
    @State private var series: SeriesDTO?
    @State private var episodes: [EpisodeDTO] = []
    @State private var entry: AniListEntry?
    @State private var showListSheet = false
    @State private var similar: [TitleRef]?
    @State private var related: [(relation: String, ref: TitleRef)] = []
    @State private var playing: PlaybackItem?
    @State private var showSources = false
    @State private var section = 0
    @State private var loaded = false
    @State private var deleting: EpisodeDTO?
    @State private var editing: EpisodeDTO?
    @State private var editNumber = ""
    @State private var renaming: EpisodeDTO?
    @State private var newName = ""
    @State private var naming: SeriesDTO?
    @State private var deletingSeries = false
    @State private var relinking = false
    @State private var relinkText = ""
    @State private var deleteError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                HStack(alignment: .top, spacing: 60) {
                    AsyncImage(url: (media?.coverUrl).flatMap(URL.init(string:)) ?? ref.posterURL) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { DS.surface }
                        .frame(width: 340, height: 510).clipShape(.rect(cornerRadius: DS.rCard))

                    VStack(alignment: .leading, spacing: 18) {
                        Text(media?.title ?? series?.title ?? ref.title).font(DS.display(64, 800)).lineLimit(2)
                        if let r = media?.titleRomaji, r != (media?.title ?? "") { Text(r).font(DS.body(24)).foregroundStyle(DS.textTertiary) }
                        HStack(spacing: 14) {
                            Text(meta).font(DS.body(26)).foregroundStyle(DS.textSecondary)
                            if !episodes.isEmpty { TVBadge(text: "On server") }
                        }
                        if let t = media?.nextAiringText {
                            Label(t, systemImage: "calendar").font(DS.body(26)).foregroundStyle(DS.teal)
                        }
                        if let e = entry {
                            Label(String(localized: "Watched \(e.progress)/\(media?.episodes.map(String.init) ?? "?") · \(AniListStatusLabel.text(e.status))") + (e.score.flatMap { $0 > 0 ? " · ★ \(Int($0.rounded()))" : nil } ?? ""), systemImage: "link")
                                .font(DS.body(26)).foregroundStyle(DS.teal)
                        }
                        Text(media?.plainDescription ?? series?.description ?? "").font(DS.body(26)).foregroundStyle(DS.textSecondary).lineLimit(4)
                        HStack(spacing: 24) {
                            if let next = nextEpisode {
                                Button { play(next) } label: {
                                    Label((next.positionSeconds ?? 0) > 5 && !next.completed ? "Resume E\(next.numberLabel)" : "Watch E\(next.numberLabel)", systemImage: "play.fill")
                                }
                            } else if loaded {
                                Text("Not on the server yet").font(DS.body(26)).foregroundStyle(DS.textSecondary)
                            }
                            Button { showSources = true } label: { Label("Find episodes", systemImage: "magnifyingglass") }
                            if ref.aniListId != nil, session.user?.hasTracker == true {
                                Button { showListSheet = true } label: { Label(entry == nil ? "List" : "✓ List", systemImage: entry == nil ? "plus" : "checkmark") }
                            }
                        }
                        .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 80)
                .focusSection()

                Picker("", selection: $section) { Text("Episodes").tag(0); Text("Similar").tag(1) }
                    .pickerStyle(.segmented).frame(maxWidth: 600).padding(.horizontal, 80)

                if section == 0 { episodesRow } else { similarRow }
            }
            .padding(.vertical, 60)
        }
        .background {
            AsyncImage(url: (media?.bannerUrl).flatMap(URL.init(string:)) ?? ref.bannerURL) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { DS.background }
                .overlay(DS.background.opacity(0.82)).blur(radius: 30).ignoresSafeArea()
        }
        .fullScreenCover(item: $playing, onDismiss: { Task { await load() } }) { TVPlayerView(item: $0) }
        .alert("ID AniList", isPresented: $relinking) {
            TextField("ID AniList", text: $relinkText)
            Button("Save and refresh") {
                guard let series, let id = Int(relinkText.trimmingCharacters(in: .whitespaces)), id > 0 else { return }
                Task { await saveSeries(series, SeriesEdit(aniListId: id, refreshFromAniList: true)) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Link the series to the right AniList entry: title, images and episodes are re-read from there.") }
        .alert("Edit number", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Number", text: $editNumber)
            Button("Save") { saveEdit(extra: editing?.extra ?? false) }
            Button(editing?.extra == true ? "Save as regular episode" : "Save as extra (EX)") { saveEdit(extra: editing?.extra != true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Extras are not counted in AniList progress.") }
        .alert("Episode name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name (empty = automatic)", text: $newName)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $naming) { s in TVEpisodeNamesView(series: s, title: media?.title ?? s.title) { Task { await load() } } }
        .sheet(isPresented: $showListSheet) {
            TVListStatusSheet(entry: entry, total: media?.episodes) { update in
                guard let id = ref.aniListId else { return entry }
                try await session.api.saveTrackerEntry(id, update)
                entry = (try? await session.api.trackerEntry(id)) ?? nil
                return entry
            }
        }
        .sheet(isPresented: $showSources, onDismiss: { Task { await load() } }) { TVSourcesView(title: media?.title ?? ref.title, aniListId: ref.aniListId, seriesId: series?.id) }
        .confirmationDialog("Delete the episode from the server?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete episode \(deleting?.numberLabel ?? "")", role: .destructive) {
                guard let ep = deleting else { return }
                Task {
                    do { try await session.api.deleteEpisode(ep.id); episodes.removeAll { $0.id == ep.id }; if episodes.isEmpty { series = nil } }
                    catch { deleteError = error.localizedDescription }
                }
            }
        } message: { Text("The file and subtitles are deleted from the server, freeing space.") }
        .confirmationDialog("Delete the whole series from the server?", isPresented: $deletingSeries, titleVisibility: .visible) {
            Button("Delete the series and all its episodes", role: .destructive) {
                guard let s = series else { return }
                Task {
                    do { try await session.api.deleteSeries(s.id); episodes = []; series = nil }
                    catch { deleteError = error.localizedDescription }
                }
            }
        }
        .alert("Delete failed", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(deleteError ?? "") }
        .task { await load() }
        .task(id: section) { if section == 1 { await loadSimilar() } }
    }

    @ViewBuilder private var episodesRow: some View {
        if episodes.isEmpty {
            Text(loaded ? "No episodes on the server" : "").font(DS.body(26)).foregroundStyle(DS.textTertiary).padding(.horizontal, 80)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 40) {
                    ForEach(episodes) { ep in episodeCard(ep) }
                }
                .padding(.horizontal, 80).padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
    }

    private func saveSeries(_ series: SeriesDTO, _ edit: SeriesEdit) async {
        do { self.series = try await session.api.editSeries(series.id, edit); await load() }
        catch { deleteError = error.localizedDescription }
    }

    private func rename() {
        let title = newName.trimmingCharacters(in: .whitespaces)
        guard let ep = renaming, title != (ep.title ?? "") else { return }
        Task {
            do { try await session.api.editEpisode(ep.id, number: nil, isExtra: nil, title: title); await load() }
            catch { deleteError = error.localizedDescription }
        }
    }

    private func saveEdit(extra: Bool) {
        guard let ep = editing, let n = Double(editNumber.replacingOccurrences(of: ",", with: ".")) else { return }
        Task {
            do { try await session.api.editEpisode(ep.id, number: n, isExtra: extra); await load() }
            catch { deleteError = error.localizedDescription }
        }
    }

    private func episodeBadge(_ ep: EpisodeDTO) -> String? {
        if ep.completed || (!ep.extra && Double(entry?.progress ?? 0) >= ep.number) { return "Watched" }
        return offline.isDownloaded(ep.id) ? String(localized: "Offline") : nil
    }

    private func episodeMeta(_ ep: EpisodeDTO) -> String {
        var text = "E\(ep.numberLabel)"
        if let d = ep.durationSeconds { text += " · \(d.durationLabel)" }
        return text
    }

    private func episodeCard(_ ep: EpisodeDTO) -> some View {
        let image: URL? = (series?.bannerUrl ?? series?.posterUrl).flatMap { URL(string: $0) }
        return Button { play(ep) } label: {
            TVPoster(title: ep.title ?? String(localized: "Episode \(ep.numberLabel)"), url: image, badge: episodeBadge(ep),
                     meta: episodeMeta(ep), progress: ep.progressFraction, wide: true)
        }
        .buttonStyle(.borderless)
        .contextMenu {
            if let series, !offline.isDownloaded(ep.id) {
                Button("Download to Apple TV") { Task { await offline.download(ep, of: series, api: session.api) } }
            }
            Button("Repair on server") { Task { try? await session.api.repairEpisode(ep.id) } }
            if offline.isDownloaded(ep.id) { Button("Remove from Apple TV", role: .destructive) { offline.delete(ep.id) } }
            Button("Edit number…") { editNumber = ep.numberLabel.replacingOccurrences(of: "X", with: ""); editing = ep }
            Button("Rename…") { newName = ep.title ?? ""; renaming = ep }
            Button("Delete from server…", role: .destructive) { deleting = ep }
            if let series {
                Button("Refresh info and images from AniList") { Task { await saveSeries(series, SeriesEdit(refreshFromAniList: true)) } }
                Button("Episode names…") { naming = series }
                Button("Change AniList ID…") { relinkText = series.aniListId.map(String.init) ?? ""; relinking = true }
                Button("Delete the whole series from the server…", role: .destructive) { deletingSeries = true }
            }
        }
    }

    @ViewBuilder private var similarRow: some View {
        if similar == nil { ProgressView().frame(maxWidth: .infinity) }
        else if similar?.isEmpty == true && related.isEmpty { Text("No similar titles").font(DS.body(26)).foregroundStyle(DS.textTertiary).padding(.horizontal, 80) }
        else {
            // Rows of posters; the page itself scrolls down.
            VStack(alignment: .leading, spacing: 20) {
                if !related.isEmpty {
                    Text("Seasons and related").font(DS.display(34, 700)).padding(.horizontal, 80)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 40, alignment: .top), count: 5), alignment: .leading, spacing: 50) {
                        ForEach(Array(related.enumerated()), id: \.offset) { _, item in
                            NavigationLink(value: item.ref) { TVPoster(title: item.ref.title, url: item.ref.posterURL, meta: item.relation) }.buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 80).padding(.bottom, 30)
                    Text("Similar").font(DS.display(34, 700)).padding(.horizontal, 80)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 40, alignment: .top), count: 5), alignment: .leading, spacing: 50) {
                    ForEach(similar ?? [], id: \.self) { r in
                        NavigationLink(value: r) { TVPoster(title: r.title, url: r.posterURL) }.buttonStyle(.borderless)
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 30)
            }
        }
    }

    private var meta: String {
        var parts: [String] = []
        if let y = media?.year ?? series?.year { parts.append(String(y)) }
        let genres = media?.genres ?? series?.genreList ?? []
        if !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: " · ")) }
        if let n = media?.episodes ?? series?.totalEpisodes { parts.append(String(localized: "\(n) episodes")) }
        if let s = media?.averageScore { parts.append("★ \(s)%") }
        return parts.joined(separator: " · ")
    }

    private var nextEpisode: EpisodeDTO? {
        let watched = Double(entry?.progress ?? 0)
        let regular = episodes.filter { !$0.extra }
        return regular.first { ($0.positionSeconds ?? 0) > 5 && !$0.completed } ?? regular.first { !$0.completed && $0.number > watched } ?? episodes.first
    }

    private func load() async {
        if case .series(let s) = ref { series = s }
        if case .aniList(let m) = ref { media = m }
        if let id = ref.aniListId {
            media = (try? await session.api.aniListMedia(id)) ?? media
            entry = (try? await session.api.trackerEntry(id)) ?? nil
            series = (try? await session.api.series(aniListId: id)) ?? series
        }
        if let series { episodes = (try? await session.api.episodes(seriesId: series.id)) ?? [] }
        loaded = true
    }

    /// "Similar": AniList's recommendations; titles already on the server open their server page.
    private func loadSimilar() async {
        guard similar == nil else { return }
        guard let id = ref.aniListId ?? media?.id else { similar = []; return }
        async let rec = try? session.api.aniListRecommendations(id)
        async let lib = try? session.api.library()
        async let rel = try? session.api.aniListRelations(id)
        let (r, l, rl) = await (rec, lib, rel)
        // Two server series can share one AniList id: keep the first instead of crashing.
        let onNAS = Dictionary((l ?? []).compactMap { s in s.aniListId.map { ($0, s) } }, uniquingKeysWith: { first, _ in first })
        var seen = Set<Int>()
        related = (rl ?? []).map { ($0.relation, onNAS[$0.media.id].map(TitleRef.series) ?? .aniList($0.media)) }
        similar = (r ?? []).filter { $0.id != id && seen.insert($0.id).inserted }.map { m in onNAS[m.id].map(TitleRef.series) ?? .aniList(m) }
    }

    private func play(_ ep: EpisodeDTO) {
        guard let series else { return }
        playing = .episode(ep, series: series, playlist: episodes)
    }
}

/// "Find episodes" for the remote: 1 Fonte, 2 Risultati, then pick episodes and send them to the server.
struct TVSourcesView: View {
    let title: String
    let aniListId: Int?
    var seriesId: Int? = nil
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var subtitleNote: String?
    @State private var subSeason: String?
    @State private var subTarget: Int?
    @State private var libEpisodes: [EpisodeDTO] = []
    @State private var providers: [ProviderInfo] = []
    @State private var provider: ProviderInfo?
    @State private var results: [SourceSearchResult] = []
    @State private var picked: SourceSearchResult?
    @State private var episodes: [SourceEpisode] = []
    @State private var selection = Set<String>()
    @State private var loading = false
    @State private var sent = 0
    @State private var error: String?
    /// "source|ref" already waiting or downloading on the server.
    @State private var queued = Set<String>()
    /// Words used last time for this series, by source (no typing with the remote: they replace the title).
    @State private var keywords: [String: String] = [:]

    private var multiResults: Bool { provider.map { !$0.canListEpisodes } ?? false }
    private func isQueued(_ ref: String) -> Bool { queued.contains("\(provider?.id ?? "")|\(ref)") }

    private func pickRow(_ ref: String, title: String, detail: String? = nil) -> some View {
        let done = isQueued(ref), on = !done && selection.contains(ref)
        return Button { if on { selection.remove(ref) } else { selection.insert(ref) } } label: {
            HStack {
                Image(systemName: on || done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? DS.accent : DS.textTertiary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(DS.body(28))
                    if let detail { Text(detail).font(DS.body(22)).foregroundStyle(DS.textTertiary) }
                }
                Spacer()
                if done { Text("Queued").font(DS.body(22)).foregroundStyle(DS.textTertiary) }
            }
        }
        .disabled(done)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                    Text("Find episodes").font(DS.display(52, 800))
                    Text(title).font(DS.body(26)).foregroundStyle(DS.textTertiary)
                    Text("1 · Source").font(DS.display(30, 700))
                    ScrollView(.horizontal) {
                        HStack(spacing: 16) {
                            ForEach(providers.filter { $0.enabled && $0.canSearch }) { p in
                                TVChip(title: LocalizedStringKey(p.name), selected: p.id == provider?.id) { provider = p }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .scrollClipDisabled()
                    if loading { ProgressView() }
                    if let picked {
                        HStack {
                            Text("3 · \(picked.title)").font(DS.display(30, 700)).lineLimit(1)
                            Spacer()
                            Button("All") { selection = Set(episodes.map(\.ref).filter { !isQueued($0) }) }
                            Button("None") { selection = [] }
                        }
                        if provider?.canSubtitles == true, seriesId != nil {
                            if sourceSeasons.count > 1 {
                                Picker("Season of the source", selection: $subSeason) {
                                    Text("All seasons").tag(String?.none)
                                    ForEach(sourceSeasons, id: \.self) { Text($0).tag(String?.some($0)) }
                                }
                            }
                            Picker("Single episode: apply subtitles to", selection: $subTarget) {
                                Text("— none —").tag(Int?.none)
                                ForEach(libEpisodes) { Text("Episode \(String(format: "%g", $0.number))").tag(Int?.some($0.id)) }
                            }
                        }
                        ForEach(visibleEpisodes) { ep in
                            HStack {
                                pickRow(ep.ref, title: ep.title)
                                if provider?.canSubtitles == true, subTarget != nil {
                                    Button { Task { await refreshOne(ep) } } label: { Image(systemName: "captions.bubble") }
                                }
                            }
                        }
                        Button { Task { await send() } } label: { Label("Download to server (\(selection.count))", systemImage: "externaldrive.badge.plus") }
                            .disabled(selection.isEmpty)
                        if provider?.canSubtitles == true, seriesId != nil {
                            Button { Task { await refreshSubtitles() } } label: { Label("Update subtitles only (ASS)", systemImage: "captions.bubble") }
                            if let subtitleNote { Text(subtitleNote).font(DS.body(22)).foregroundStyle(DS.textSecondary) }
                        }
                        Button("← Results") { self.picked = nil; episodes = []; selection = [] }
                    } else {
                        Text("2 · Results").font(DS.display(30, 700))
                        if results.isEmpty && !loading { Text("No results.").font(DS.body(26)).foregroundStyle(DS.textTertiary) }
                        ForEach(results) { r in
                            if multiResults {
                                pickRow(r.ref, title: r.title, detail: r.subtitle)
                            } else {
                                Button { Task { await open(r) } } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(r.title).font(DS.body(28, 600))
                                        if let s = r.subtitle { Text(s).font(DS.body(22)).foregroundStyle(DS.textTertiary) }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        if multiResults, !results.isEmpty {
                            Button { Task { await send() } } label: { Label("Download to server (\(selection.count))", systemImage: "externaldrive.badge.plus") }
                                .disabled(selection.isEmpty)
                        }
                    }
                    if sent > 0 {
                        Label("Sent \(sent) downloads to the server", systemImage: "checkmark.circle.fill")
                            .font(DS.body(26)).foregroundStyle(DS.accent)
                    }
                    if let error { Text(error).font(DS.body(24)).foregroundStyle(DS.pink) }
            }
            .padding(80)
        }
        .background(DS.background)
        .task {
            keywords = (try? await session.api.searchKeywords(title: title, aniListId: aniListId)) ?? [:]
            queued = ((try? await session.api.nasDownloads()) ?? []).pendingSourceKeys
            providers = (try? await session.api.providers()) ?? []
            provider = providers.first { $0.enabled && $0.canSearch }
        }
        .task(id: provider?.id) { selection = []; await search() }
    }

    private func search() async {
        picked = nil; episodes = []
        guard let provider else { results = []; return }
        loading = true; error = nil
        results = ((try? await session.api.search(source: provider.id, query: keywords[provider.id] ?? title)) ?? []).prefix(30).map { $0 }
        loading = false
    }

    private func open(_ r: SourceSearchResult) async {
        guard let provider else { return }
        picked = r; loading = true
        subSeason = nil; subTarget = nil; subtitleNote = nil
        await loadLibraryEpisodes()
        episodes = (try? await session.api.sourceEpisodes(source: provider.id, ref: r.ref)) ?? []
        selection = Set(episodes.map(\.ref).filter { !isQueued($0) }); loading = false
    }

    /// Seasons of the source's series (Crunchyroll lists them all together): the subtitles must come from the matching one.
    private var sourceSeasons: [String] {
        var seen = Set<String>()
        return episodes.compactMap { $0.extra?["season"] }.filter { seen.insert($0).inserted }
    }
    private var visibleEpisodes: [SourceEpisode] {
        guard provider?.canSubtitles == true, seriesId != nil, let subSeason else { return episodes }
        return episodes.filter { $0.extra?["season"] == subSeason }
    }

    private func refreshOne(_ ep: SourceEpisode) async {
        guard let provider, let picked, let seriesId, let subTarget else { return }
        subtitleNote = String(localized: "Sending…")
        do {
            _ = try await session.api.refreshSubtitles(seriesId: seriesId, source: provider.id, seriesRef: picked.ref, episodeId: subTarget, episodeRef: ep.ref)
            subtitleNote = String(localized: "Subtitles queued for the chosen episode. Follow the progress in Downloads.")
        } catch { subtitleNote = error.localizedDescription }
    }

    private func loadLibraryEpisodes() async {
        guard let seriesId, libEpisodes.isEmpty else { return }
        libEpisodes = ((try? await session.api.episodes(seriesId: seriesId)) ?? []).filter { $0.isExtra != true }
    }

    private func refreshSubtitles() async {
        guard let provider, let picked, let seriesId else { return }
        if sourceSeasons.count > 1, subSeason == nil {
            subtitleNote = String(localized: "This source has several seasons: pick the one that matches this series.")
            return
        }
        subtitleNote = String(localized: "Sending…")
        do {
            let r = try await session.api.refreshSubtitles(seriesId: seriesId, source: provider.id, seriesRef: picked.ref, season: subSeason)
            subtitleNote = String(localized: "\(r.queued) episodes queued for subtitles. Follow the progress in Downloads.")
        } catch { subtitleNote = error.localizedDescription }
    }

    private func send() async {
        guard picked != nil else {
            await send(items: selection.map { DownloadItem(sourceRef: $0, episodeNumber: nil) }, aniList: nil)
            return
        }
        let items = episodes.filter { selection.contains($0.ref) }.map { DownloadItem(sourceRef: $0.ref, episodeNumber: $0.number) }
        await send(items: items, aniList: picked?.aniListId ?? episodes.first?.extra?["anilistId"].flatMap(Int.init))
    }

    private func send(items: [DownloadItem], aniList: Int?) async {
        guard let provider, !items.isEmpty else { return }
        do {
            _ = try await session.api.requestNASDownload(DownloadRequest(source: provider.id, seriesTitle: title, aniListId: aniListId ?? aniList,
                                                                         items: items, query: keywords[provider.id]))
            queued.formUnion(items.map { "\(provider.id)|\($0.sourceRef)" })
            sent += items.count; selection = []
        } catch { self.error = error.localizedDescription }
    }
}

/// Takes the names of the episodes from AniList, MyAnimeList or Crunchyroll; names typed by hand are kept.
struct TVEpisodeNamesView: View {
    let series: SeriesDTO
    let title: String
    let changed: () -> Void

    @Environment(AppSession.self) private var session
    @State private var crunchyroll = false
    @State private var results: [SourceSearchResult]?
    @State private var seriesRef = ""
    @State private var seasons: [String]?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text("Episode names").font(DS.display(48, 800))
                Text("Takes the names of the episodes from an online source. Names you typed yourself are kept.")
                    .font(DS.body(24)).foregroundStyle(DS.textSecondary)
                if let seasons {
                    Text("Which season?").font(DS.body(26))
                    ForEach(seasons, id: \.self) { season in Button(season) { fetch("crunchyroll", ref: seriesRef, season: season) } }
                } else if let results {
                    if results.isEmpty { Text("No results").font(DS.body(24)).foregroundStyle(DS.textTertiary) }
                    ForEach(results) { r in Button(r.title) { fetch("crunchyroll", ref: r.ref) } }
                } else {
                    if series.aniListId != nil {
                        Button("From AniList") { fetch("anilist") }
                        Button("From MyAnimeList") { fetch("mal") }
                    }
                    if crunchyroll { Button("From Crunchyroll") { search() } }
                }
                if busy { ProgressView() }
                if let message { Text(message).font(DS.body(24)) }
            }
            .disabled(busy)
            .frame(maxWidth: .infinity)
            .padding(60)
        }
        .background(DS.background)
        .task { crunchyroll = (try? await session.api.providers())?.contains { $0.id == "crunchyroll" && $0.enabled } ?? false }
    }

    private func search() {
        busy = true; message = nil
        Task {
            do { results = try await session.api.search(source: "crunchyroll", query: title) }
            catch { message = error.localizedDescription }
            busy = false
        }
    }

    private func fetch(_ source: String, ref: String? = nil, season: String? = nil) {
        busy = true; message = nil
        Task {
            do {
                let r = try await session.api.episodeNames(seriesId: series.id, source: source, ref: ref, season: season)
                if let options = r.seasons {
                    seriesRef = ref ?? ""; seasons = options
                } else {
                    seasons = nil; results = nil
                    var text = String(localized: "Names updated: \(r.updated).")
                    if !r.missing.isEmpty { text += " " + String(localized: "No name found for: \(r.missing.map { String(format: "%g", $0) }.joined(separator: ", ")).") }
                    message = text
                    changed()
                }
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
}
