import AnimeRollKit
import SwiftUI

extension Notification.Name {
    /// Asks MainView to switch to the Download tab (after sending downloads to the server).
    static let showDownloads = Notification.Name("AnimeRoll.showDownloads")
}

/// "Find episodes", guided: 1 Fonte, 2 Cerca (or a link for download-only sources),
/// 3 Risultati → pick the episodes → "Scarica sul server (n)". Streaming stays available per episode.
/// The sheet stays open after sending, so more can be queued without starting over.
struct SourcesSheet: View {
    let title: String
    let aniListId: Int?
    /// Series already in the library: enables "Aggiorna solo i sottotitoli".
    var seriesId: Int? = nil
    /// Direct streaming without downloading.
    var onStream: ((URL, String) -> Void)? = nil

    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var providers: [ProviderInfo] = []
    @State private var provider: ProviderInfo?
    @State private var query = ""
    @State private var results: [SourceSearchResult] = []
    @State private var picked: SourceSearchResult?
    @State private var episodes: [SourceEpisode] = []
    @State private var selection = Set<String>()
    @State private var loading = false
    @State private var error: String?
    @State private var manualRef = ""
    @State private var manualEpisode = ""
    @State private var sent = 0
    @State private var sending = false
    /// "source|ref" already waiting or downloading on the server.
    @State private var queued = Set<String>()
    /// Words used last time for this series, by source.
    @State private var keywords: [String: String] = [:]
    /// Words typed in this sheet, and the ones behind the results on screen.
    @State private var typed: String?
    @State private var searched: String?
    @State private var subtitleNote: String?
    @State private var subSeason: String?
    @State private var subTarget: Int?
    @State private var libEpisodes: [EpisodeDTO] = []
    /// iPhone Duo: the system keeps a vertical strip at the trailing edge and Close belongs at its top.
    @State private var sideStrip = false

    private var manual: Bool { provider.map { !$0.canSearch } ?? false }
    /// Sources without episode lists: results are picked directly, also across several searches.
    private var multiResults: Bool { provider.map { $0.canSearch && !$0.canListEpisodes } ?? false }
    private var count: Int { manual ? (refIsValid ? 1 : 0) : selection.count }

    var body: some View {
        // The stack is there for the iPhone Duo: its bar item is how Close gets into the side strip.
        NavigationStack {
            ScrollView { form }
            .scrollDismissesKeyboard(.interactively)
            .background(DS.background)
            .safeAreaInset(edge: .bottom) { bottomBar }
            .onGeometryChange(for: Bool.self, of: { $0.safeAreaInsets.trailing >= 48 && $0.safeAreaInsets.trailing > $0.safeAreaInsets.leading }) { sideStrip = $0 }
            .toolbar(sideStrip ? .visible : .hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if sideStrip {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { dismiss() }.tint(.white)
                    }
                }
            }
        }
        .presentationBackground(DS.background)
        .presentationCornerRadius(DS.rSheet)
        .presentationDragIndicator(.visible)
        .task {
            query = title
            async let words = try? session.api.searchKeywords(title: title, aniListId: aniListId)
            async let jobs = try? session.api.nasDownloads()
            async let list = try? session.api.providers()
            keywords = await words ?? [:]
            queued = (await jobs ?? []).pendingSourceKeys
            providers = (await list ?? []).filter(\.enabled)
            provider = providers.first
            if providers.isEmpty { error = String(localized: "No active source on the server.") }
        }
        .task(id: provider?.id) {
            guard let provider else { return }
            query = keywords[provider.id] ?? typed ?? title
            selection = []; subtitleNote = nil
            await search()
        }
    }

    // MARK: Steps

    private var form: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find episodes").font(DS.display(24, 800))
                    Text(title).font(DS.body(13)).foregroundStyle(DS.textTertiary).lineLimit(1)
                }
                Spacer()
                if !sideStrip {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.body.bold()).frame(width: 40, height: 40).background(DS.surface, in: .circle)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Close")
                }
            }
            .padding(.top, 20)

            step(1, "Source")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(providers) { p in Chip(title: LocalizedStringKey(p.name), selected: p.id == provider?.id) { provider = p } }
                }
            }
            if let hint = provider?.hint { Text(hint).font(DS.body(12)).foregroundStyle(DS.textSecondary).padding(.top, 8) }

            if manual {
                step(2, "Link or reference")
                field("https://… or magnet", text: $manualRef, icon: "link").keyboardType(.URL)
                field("Episode number (optional)", text: $manualEpisode, icon: "number").keyboardType(.decimalPad).padding(.top, 10)
            } else {
                step(2, "Search")
                field("Title to search", text: Binding(get: { query }, set: { query = $0; typed = $0 }), icon: "magnifyingglass", pill: true)
                    .submitLabel(.search).onSubmit { Task { await search() } }
                if query != title {
                    Button("Search the series title") { query = title; typed = title; Task { await search() } }
                        .font(DS.body(13, 600)).tint(DS.accent).padding(.top, 8)
                }
                if let picked { episodesStep(picked) } else { resultsStep }
            }
            if let error { Text(error).font(DS.body(13)).foregroundStyle(DS.pink).padding(.top, 12) }
        }
        .padding(.horizontal, 20).padding(.bottom, 24)
    }

    @ViewBuilder private var resultsStep: some View {
        HStack {
            step(3, "Results")
            Spacer()
            if multiResults, !selection.isEmpty {
                Button("None") { selection = [] }.font(DS.body(14, 600)).tint(DS.accent).padding(.top, 8)
            }
        }
        if loading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20) }
        else if results.isEmpty { Text("No results.").font(DS.body(14)).foregroundStyle(DS.textSecondary) }
        ForEach(results) { r in
            if multiResults {
                pickRow(r.ref, title: r.title, detail: r.subtitle)
            } else {
                Button { open(r) } label: {
                    HStack(spacing: 12) {
                        if let p = r.posterUrl {
                            RemoteImage(url: URL(string: p)).frame(width: 40, height: 58).clipShape(.rect(cornerRadius: 6))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.title).font(DS.body(15, 600)).lineLimit(2)
                            if let s = r.subtitle { Text(s).font(DS.body(12)).foregroundStyle(DS.textTertiary).lineLimit(1) }
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(DS.textTertiary)
                    }
                    .frame(minHeight: 52).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Divider().overlay(DS.hairline)
        }
    }

    /// A row with a checkbox; what the server already has in its queue is shown and can't be picked again.
    private func pickRow(_ ref: String, title: String, detail: String? = nil) -> some View {
        let done = isQueued(ref)
        let on = !done && selection.contains(ref)
        return Button {
            Haptics.tick()
            if on { selection.remove(ref) } else { selection.insert(ref) }
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 6).fill(on || done ? DS.accent : .clear)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on || done ? DS.accent : DS.borderStrong, lineWidth: 1.5))
                    .overlay { if on || done { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(DS.onAccent) } }
                    .frame(width: 22, height: 22)
                    .opacity(done ? 0.4 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DS.body(15, 600)).lineLimit(detail == nil ? 1 : 3).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(DS.body(12)).foregroundStyle(DS.textTertiary).lineLimit(1) }
                }
                Spacer()
                if done { Text("Queued").font(DS.body(12)).foregroundStyle(DS.textTertiary) }
            }
            .frame(minHeight: 50).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(done)
    }

    @ViewBuilder private func episodesStep(_ r: SourceSearchResult) -> some View {
        HStack {
            stepBadge(3)
            Text(r.title).font(DS.body(15, 700)).lineLimit(1)
            Spacer()
            Button("All") { selection = Set(episodes.map(\.ref).filter { !isQueued($0) }) }
            Button("None") { selection = [] }.padding(.leading, 10)
        }
        .font(DS.body(14, 600)).tint(DS.accent).padding(.top, 18).padding(.bottom, 4)
        if loading { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20) }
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
            HStack(spacing: 12) {
                pickRow(ep.ref, title: ep.title)
                if provider?.canSubtitles == true, subTarget != nil {
                    Button { Task { await refreshOne(ep) } } label: { Image(systemName: "captions.bubble").font(.title3) }
                        .buttonStyle(.plain).foregroundStyle(DS.accent).accessibilityLabel("Use these subtitles")
                }
                if provider?.canStream == true, onStream != nil {
                    Button { Task { await stream(ep) } } label: { Image(systemName: "play.circle").font(.title3) }
                        .buttonStyle(.plain).foregroundStyle(DS.textSecondary).accessibilityLabel("Watch now")
                }
            }
            Divider().overlay(DS.hairline)
        }
        Button { withAnimation(DS.base) { picked = nil; episodes = []; selection = [] } } label: {
            Label("Results", systemImage: "chevron.left").font(DS.body(14, 600))
        }
        .tint(DS.textSecondary).padding(.top, 12)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if sent > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.accent)
                    Text("Sent \(sent) downloads to the server").font(DS.body(13))
                    Spacer()
                    Button("Go to Downloads") {
                        dismiss()
                        NotificationCenter.default.post(name: .showDownloads, object: nil)
                    }
                    .font(DS.body(13, 600)).tint(DS.accent)
                }
            }
            Button { Task { await send() } } label: {
                Label("Download to server (\(count))", systemImage: "externaldrive.badge.plus")
            }
            .buttonStyle(PrimaryButtonStyle()).disabled(count == 0 || sending).opacity(count == 0 || sending ? 0.4 : 1)
            if !manual, provider?.canSubtitles == true, picked != nil, seriesId != nil {
                Button { Task { await refreshSubtitles() } } label: { Label("Update subtitles only (ASS)", systemImage: "captions.bubble") }
                    .buttonStyle(PrimaryButtonStyle(prominent: false))
                if let subtitleNote { Text(subtitleNote).font(DS.body(12)).foregroundStyle(DS.textSecondary).multilineTextAlignment(.center) }
            }
            if !manual, provider?.canStream == true, onStream != nil, let first = selectedEpisodes.first ?? episodes.first {
                Button { Task { await stream(first) } } label: { Label("Watch now by streaming", systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle(prominent: false))
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
        .background(DS.background.opacity(0.96))
    }

    // MARK: Pieces

    private func step(_ n: Int, _ label: String) -> some View {
        HStack(spacing: 10) { stepBadge(n); Text(label).font(DS.body(15, 700)) }.padding(.top, 18).padding(.bottom, 10)
    }

    private func stepBadge(_ n: Int) -> some View {
        Text("\(n)").font(DS.display(12, 800)).foregroundStyle(DS.onAccent).frame(width: 22, height: 22).background(DS.accent, in: .circle)
    }

    private func field(_ placeholder: String, text: Binding<String>, icon: String, pill: Bool = false) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(DS.textTertiary)
            TextField(placeholder, text: text).font(DS.body(16)).textInputAutocapitalization(.never).autocorrectionDisabled()
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(DS.textTertiary) }
            }
        }
        .padding(.horizontal, 16).frame(height: 52)
        .background(DS.surface, in: .rect(cornerRadius: pill ? 26 : DS.rCard))
        .overlay(RoundedRectangle(cornerRadius: pill ? 26 : DS.rCard).strokeBorder(DS.hairline))
    }

    private var selectedEpisodes: [SourceEpisode] { episodes.filter { selection.contains($0.ref) } }

    private var refIsValid: Bool {
        let ref = manualRef.trimmingCharacters(in: .whitespaces)
        guard !ref.isEmpty else { return false }
        guard let pattern = provider?.refPattern else { return true }
        return ref.range(of: pattern, options: .regularExpression) != nil
    }

    // MARK: Actions

    private func isQueued(_ ref: String) -> Bool { queued.contains("\(provider?.id ?? "")|\(ref)") }

    private func search() async {
        picked = nil; episodes = []
        guard let provider, provider.canSearch, !query.isEmpty else { results = []; return }
        let words = query
        searched = words
        if provider.canListEpisodes { selection = [] }
        loading = true; error = nil; results = []
        do {
            let found = try await session.api.search(source: provider.id, query: words)
            guard self.provider?.id == provider.id, searched == words else { return }
            results = found
        } catch {
            guard self.provider?.id == provider.id, searched == words else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func open(_ r: SourceSearchResult) {
        guard let provider else { return }
        Haptics.tick()
        withAnimation(DS.base) { picked = r }
        loading = true
        subSeason = nil; subTarget = nil; subtitleNote = nil
        Task {
            await loadLibraryEpisodes()
            episodes = (try? await session.api.sourceEpisodes(source: provider.id, ref: r.ref)) ?? []
            selection = Set(episodes.map(\.ref).filter { !isQueued($0) })
            loading = false
        }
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
            let missing = r.notFound.isEmpty ? "" : String(localized: " · not found on \(provider.name): ") + r.notFound.map { String(format: "%g", $0) }.joined(separator: ", ")
            subtitleNote = String(localized: "\(r.queued) episodes queued for subtitles") + missing + String(localized: ". Follow the progress in Downloads.")
        } catch { subtitleNote = error.localizedDescription }
    }

    private func send() async {
        if manual {
            let ep = Double(manualEpisode.replacingOccurrences(of: ",", with: "."))
            await send(items: [DownloadItem(sourceRef: manualRef.trimmingCharacters(in: .whitespaces), episodeNumber: ep)], aniList: nil)
        } else if picked != nil {
            let items = selectedEpisodes.map { DownloadItem(sourceRef: $0.ref, episodeNumber: $0.number) }
            await send(items: items, aniList: picked?.aniListId ?? episodes.first?.extra?["anilistId"].flatMap(Int.init))
        } else {
            await send(items: selection.map { DownloadItem(sourceRef: $0, episodeNumber: nil) }, aniList: nil)
        }
    }

    private func send(items: [DownloadItem], aniList: Int?) async {
        guard let provider, !items.isEmpty, !sending else { return }
        let words = provider.canSearch ? searched : nil
        sending = true; error = nil
        defer { sending = false }
        do {
            _ = try await session.api.requestNASDownload(DownloadRequest(source: provider.id, seriesTitle: title,
                                                                         aniListId: aniListId ?? aniList, items: items, query: words))
            Haptics.tick()
            if let words { keywords[provider.id] = words }
            queued.formUnion(items.map { "\(provider.id)|\($0.sourceRef)" })
            withAnimation(DS.base) { sent += items.count; selection = [] }
            manualRef = ""; manualEpisode = ""
        } catch { self.error = error.localizedDescription }
    }

    private func stream(_ ep: SourceEpisode) async {
        guard let provider, let url = try? await session.api.sourceStreamURL(source: provider.id, ref: ep.ref) else { return }
        dismiss()
        onStream?(url, "\(title) · \(ep.title)")
    }
}
