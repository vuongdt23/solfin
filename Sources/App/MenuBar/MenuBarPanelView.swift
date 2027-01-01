import SwiftUI
import JellyfinKit

private struct PanelHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The control-center panel shown from the menu bar icon.
struct MenuBarPanelView: View {
    @ObservedObject var store: MenuBarPanelStore
    @ObservedObject var nowPlaying: NowPlaying
    @ObservedObject var appState: AppState
    let onClose: () -> Void
    let onHeightChange: (CGFloat) -> Void

    @State private var term = ""
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static let width: CGFloat = 360
    static let maxHeight: CGFloat = 560

    /// Lists take whatever height is left under the 560 pt cap so the footer is never clipped.
    private var listMaxHeight: CGFloat {
        var fixed: CGFloat = 20 + 32 + 24 + 10 * 4   // padding, search, footer, spacing
        if store.search.isSearching {
            if store.drilldownSeries != nil { fixed += 30 }
        } else {
            fixed += 34 + 8                          // tab bar
            if store.layout.showsNowPlaying { fixed += 140 + 10 }
        }
        if store.errorMessage != nil { fixed += 64 + 10 }
        return max(96, Self.maxHeight - fixed)
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .background(GeometryReader { Color.clear.preference(key: PanelHeightKey.self, value: $0.size.height) })
            Spacer(minLength: 0)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(PanelHeightKey.self) { onHeightChange($0) }
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
    }

    private var content: some View {
        let layout = store.layout
        return VStack(spacing: 10) {
            if layout.showsSignIn {
                signIn
            } else {
                searchField
                if let error = store.errorMessage { errorBanner(error) }
                if store.search.isSearching {
                    if store.drilldownSeries != nil { drilldown } else { searchResults }
                } else {
                    if layout.showsNowPlaying { MenuBarNowPlayingStrip(nowPlaying: nowPlaying) }
                    tabs(layout)
                }
                footer
            }
        }
        .padding(10)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: SolfinDesign.panelRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: SolfinDesign.panelRadius, style: .continuous)
            .strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .onAppear { searchFocused = true }
        .onChange(of: store.openCount) { _, _ in searchFocused = true }
        .onChange(of: store.search.term) { _, newValue in if newValue != term { term = newValue } }
    }

    @ViewBuilder private var panelBackground: some View {
        if reduceTransparency {
            Color(nsColor: .windowBackgroundColor)
        } else {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(colors: [SolfinDesign.spaceBlack.opacity(0.55), SolfinDesign.nebulaPurple.opacity(0.10)],
                               startPoint: .top, endPoint: .bottom)
            }
        }
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(SolfinDesign.Control.textMuted)
            TextField("Search movies & shows", text: $term)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
                .onChange(of: term) { _, newValue in
                    if newValue != store.search.term { store.updateSearch(newValue) }
                }
                .onSubmit { Task { await store.activateSelection() } }
                .onKeyPress(.downArrow) { store.moveSelection(by: 1); return .handled }
                .onKeyPress(.upArrow) { store.moveSelection(by: -1); return .handled }
                .onKeyPress(.escape) {
                    if store.escape() { onClose() }
                    return .handled
                }
            if store.isSearchLoading {
                ProgressView().controlSize(.small)
            } else if !term.isEmpty {
                Button { term = ""; store.updateSearch("") } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(SolfinDesign.Control.textMuted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: SolfinDesign.controlRadius, style: .continuous)
            .fill(SolfinDesign.Control.fill))
        .overlay(RoundedRectangle(cornerRadius: SolfinDesign.controlRadius, style: .continuous)
            .strokeBorder(searchFocused ? SolfinDesign.solarGold.opacity(0.6) : .clear, lineWidth: 1))
    }

    private var searchResults: some View {
        Group {
            if store.search.results.isEmpty {
                emptyState(store.isSearchLoading ? "Searching…" : "No matches for “\(term)”")
            } else {
                list(store.search.results, selection: store.search.selection, showsSeriesChevron: true)
            }
        }
    }

    private var drilldown: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button { store.leaveDrilldown() } label: {
                    Label(store.drilldownSeries?.name ?? "", systemImage: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                Spacer()
                if store.drilldownSeasons.count > 1 {
                    Picker("Season", selection: Binding(get: { store.drilldownSeasonID ?? "" },
                                                        set: { id in Task { await store.selectSeason(id) } })) {
                        ForEach(store.drilldownSeasons) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 4)
            if store.search.isDrilldownLoading {
                emptyState("Loading episodes…")
            } else if store.drilldownEpisodes.isEmpty {
                emptyState("No playable episodes in this season.")
            } else {
                list(store.drilldownEpisodes, selection: nil, showsSeriesChevron: false, inSeason: true)
            }
        }
    }

    // MARK: Tabs

    private func tabs(_ layout: MenuBarPanelLayout) -> some View {
        let current = layout.resolvedTab(store.tab)
        return VStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(layout.tabs) { tab in
                    Button { store.tab = tab } label: {
                        Text(tab.title)
                            .font(.system(size: 11, weight: tab == current ? .semibold : .regular))
                            .foregroundStyle(tab == current ? SolfinDesign.Control.text : SolfinDesign.Control.textMuted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 24)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(tab == current ? Color.white.opacity(0.16) : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.07)))
            .animation(.easeOut(duration: 0.15), value: current)

            switch current {
            case .upNext:
                itemsOrEmpty(store.upNext, empty: nowPlaying.isActive ? "Nothing queued after this." : "You're all caught up.")
            case .episodes:
                itemsOrEmpty(store.seasonEpisodes, empty: "No episodes found.", inSeason: true)
            case .continueWatching:
                itemsOrEmpty(store.continueWatching, empty: "Nothing in progress.")
            }
        }
    }

    @ViewBuilder private func itemsOrEmpty(_ items: [BaseItem], empty: String, inSeason: Bool = false) -> some View {
        if items.isEmpty { emptyState(empty) } else { list(items, selection: nil, showsSeriesChevron: false, inSeason: inSeason) }
    }

    private func list(_ items: [BaseItem], selection: Int?, showsSeriesChevron: Bool,
                      inSeason: Bool = false) -> some View {
        let rowHeight: CGFloat = 48
        return ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    MenuBarItemRow(item: item, api: store.api,
                                   isCurrent: item.id == nowPlaying.currentItemID && nowPlaying.isActive,
                                   isSelected: index == selection,
                                   showsChevron: showsSeriesChevron && item.type == "Series",
                                   inSeason: inSeason,
                                   onActivate: { Task { await store.activate(item) } },
                                   onSetPlayed: { played in Task { await store.setPlayed(item, played) } })
                }
            }
        }
        .scrollIndicators(.automatic)
        .frame(height: min(CGFloat(items.count) * (rowHeight + 2), listMaxHeight))
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(SolfinDesign.Control.textMuted)
            .frame(maxWidth: .infinity)
            .frame(height: 56)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SolfinDesign.solarGold)
            Text(message).font(.system(size: 11)).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            Button { store.errorMessage = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss error")
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(SolfinDesign.solarRed.opacity(0.18)))
    }

    // MARK: Footer / sign-in

    private var footer: some View {
        HStack {
            Toggle("Autoplay next", isOn: $nowPlaying.autoplayNext)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11))
            Spacer()
            Button { onClose(); AppLifecycle.shared?.openMainWindow() } label: {
                Label("Open Solfin", systemImage: "arrow.up.forward.app").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(SolfinDesign.Control.textMuted)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    private var signIn: some View {
        VStack(spacing: 10) {
            Image(nsImage: MenuBarIconRenderer.image(.idle))
                .renderingMode(.template)
                .resizable()
                .frame(width: 36, height: 36)
                .foregroundStyle(SolfinDesign.solarGold)
            Text("Sign in to start watching").font(.system(size: 13, weight: .semibold))
            Button("Sign in…") { onClose(); AppLifecycle.shared?.openMainWindow() }
                .buttonStyle(.borderedProminent)
                .tint(SolfinDesign.solarOrange)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }
}

/// One item row: thumbnail, title and meta. Click plays, right-click marks watched.
struct MenuBarItemRow: View {
    let item: BaseItem
    let api: APIClient
    let isCurrent: Bool
    let isSelected: Bool
    let showsChevron: Bool
    /// Rows listed under their own series (Episodes tab, series drilldown) show the episode title.
    var inSeason = false
    let onActivate: () -> Void
    let onSetPlayed: (Bool) -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onActivate) {
            HStack(spacing: 10) {
                PosterImage(url: thumbnailURL)
                    .frame(width: 64, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(alignment: .bottom) {
                        if let progress = HomePresentation.progress(item), progress < 1 {
                            GeometryReader { geo in
                                Capsule().fill(SolfinDesign.solarOrange)
                                    .frame(width: geo.size.width * progress, height: 2)
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                            }
                            .padding(.horizontal, 3).padding(.bottom, 2)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    if let meta {
                        Text(meta).font(.system(size: 10)).foregroundStyle(SolfinDesign.Control.textMuted).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isCurrent {
                    Image(systemName: "waveform").foregroundStyle(SolfinDesign.solarOrange)
                        .accessibilityLabel("Now playing")
                } else if item.userData?.played == true {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(SolfinDesign.Control.textDisabled)
                        .accessibilityLabel("Watched")
                }
                if showsChevron {
                    Image(systemName: "chevron.right").foregroundStyle(SolfinDesign.Control.textMuted)
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 48)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hovering || isSelected ? SolfinDesign.Control.fillHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            Button(item.type == "Series" ? "Show Episodes" : "Play") { onActivate() }
            if item.type != "Series" {
                if item.userData?.played == true {
                    Button("Mark as Unwatched") { onSetPlayed(false) }
                } else {
                    Button("Mark as Watched") { onSetPlayed(true) }
                }
            }
        }
        .accessibilityLabel([title, meta].compactMap { $0 }.joined(separator: ", "))
    }

    private var thumbnailURL: URL? {
        if item.type == "Episode" { return api.episodeArtworkURL(for: item, maxWidth: 256) }
        return api.thumbnailImageURL(for: item, maxWidth: 256) ?? api.primaryImageURL(for: item, maxHeight: 120)
    }

    private var title: String {
        if item.type == "Episode", let series = item.seriesName, !inSeason { return series }
        return item.name
    }

    private var meta: String? {
        var parts: [String] = []
        if item.type == "Episode" {
            let code = [item.parentIndexNumber.map { "S\($0)" }, item.indexNumber.map { "E\($0)" }]
                .compactMap { $0 }.joined(separator: " · ")
            if !code.isEmpty { parts.append(code) }
            if item.seriesName != nil, !inSeason { parts.append(item.name) }
        } else if item.type == "Series" {
            parts.append("Series")
            if let year = item.productionYear { parts.append(String(year)) }
        } else if let year = item.productionYear {
            parts.append(String(year))
        }
        if let remaining = HomePresentation.remaining(item) {
            parts.append(remaining)
        } else if item.type != "Series", item.runTimeTicks != nil {
            let minutes = Int((Ticks.toSeconds(item.runTimeTicks) / 60).rounded())
            if minutes > 0 { parts.append("\(minutes) min") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
