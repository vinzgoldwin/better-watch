import SwiftUI
import AVKit

private let coral = Color(red: 1, green: 0.64, blue: 0.59)

@main struct BetterWatchMobileApp: App {
    @StateObject private var store = MobileStore()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            MobileRoot().environmentObject(store).preferredColorScheme(.dark).tint(coral)
                .task { await store.connect() }
                .onChange(of: phase) { _, next in
                    if next == .background { store.background() }
                    if next == .active { Task { await store.connect() } }
                }
        }
    }
}

struct MobileRoot: View {
    @EnvironmentObject var store: MobileStore
    @State private var visibility: NavigationSplitViewVisibility = .automatic
    @State private var settings = false
    @State private var artistSearch = ""
    @State private var subfolderOpen = false
    @State private var categoriesOpen = false
    @State private var studioOpen = false
    @State private var artistPickerOpen = false
    @State private var moreFiltersOpen = false
    @State private var newPlaylistOpen = false
    @State private var newPlaylistName = ""
    @State private var renamePlaylistTarget: Playlist?
    @State private var renamePlaylistName = ""
    private var visibleArtists: [String] { store.artistIndex.visible(artistSearch, filter: store.artistFilter, sort: store.artistSort, favorites: store.artistMarks) }
    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List {
                Section {
                    ForEach([SavedList.all, .continuing]) { list in
                        let c = store.listCount(list)
                        let selected = store.query.list == list && store.query.folder.isEmpty && store.query.playlistID.isEmpty && !store.artistsVisible && store.query.artist.isEmpty
                        Button { store.choose(list) } label: {
                            HStack {
                                Label(list.rawValue, systemImage: selected ? list.symbol + ".fill" : list.symbol)
                                Spacer()
                                if c > 0 { Text("\(c)").font(.caption).foregroundStyle(list == .continuing || selected ? coral : .secondary).monospacedDigit() }
                            }
                        }.foregroundStyle(selected ? coral : .primary).accessibilityIdentifier("nav-\(list.id)")
                    }
                    Button { store.artistsVisible = true } label: {
                        HStack {
                            Label("Artists", systemImage: store.artistsVisible ? "person.2.fill" : "person.2")
                            Spacer()
                            if store.leadArtistCount > 0 { Text("\(store.leadArtistCount)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }.foregroundStyle(store.artistsVisible ? coral : .primary)
                }
                Section("Lists") {
                    ForEach([SavedList.favorite, .watchLater, .unwatched, .watched]) { list in
                        let c = store.listCount(list)
                        let selected = store.query.list == list && store.query.folder.isEmpty && store.query.playlistID.isEmpty && !store.artistsVisible && store.query.artist.isEmpty
                        Button { store.choose(list) } label: {
                            HStack {
                                Label(list.rawValue, systemImage: selected ? list.symbol + ".fill" : list.symbol)
                                Spacer()
                                if c > 0 { Text("\(c)").font(.caption).foregroundStyle(selected ? coral : .secondary).monospacedDigit() }
                            }
                        }.foregroundStyle(selected ? coral : .primary).accessibilityIdentifier("nav-\(list.id)")
                    }
                }
                Section {
                    ForEach(store.sortedPlaylists) { playlist in
                        let c = store.playlistCount(playlist.id)
                        let selected = store.query.playlistID == playlist.id && !store.artistsVisible
                        Button { store.choosePlaylist(playlist.id) } label: {
                            HStack {
                                Label(playlist.name, systemImage: "music.note.list")
                                Spacer()
                                if c > 0 { Text("\(c)").font(.caption).foregroundStyle(selected ? coral : .secondary).monospacedDigit() }
                            }
                        }.foregroundStyle(selected ? coral : .primary)
                            .contextMenu {
                                Button("Rename") { renamePlaylistTarget = playlist; renamePlaylistName = playlist.name }
                                Button("Delete", role: .destructive) { store.deletePlaylist(playlist.id) }
                            }
                    }
                } header: {
                    HStack {
                        Text("Playlists")
                        Spacer()
                        Button { newPlaylistName = ""; newPlaylistOpen = true } label: { Image(systemName: "plus") }
                    }
                }
                if !store.favoriteArtists.isEmpty {
                    Section("Favorite Artists") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(store.favoriteArtists, id: \.self) { name in
                                    Button { store.chooseArtist(name) } label: {
                                        MobileArtistPortrait(name: name, path: store.artistPhotos[name])
                                            .frame(width: 36, height: 36).clipShape(Circle())
                                            .overlay { Circle().strokeBorder(store.query.artist == name ? coral : Color.white.opacity(0.15), lineWidth: store.query.artist == name ? 2 : 1) }
                                    }.buttonStyle(.plain)
                                }
                            }.padding(.vertical, 2)
                        }.listRowBackground(Color.clear)
                    }
                }
                Section {
                    ForEach(store.sortedFolders, id: \.self) { folder in
                        let selected = store.query.folder == folder && !store.artistsVisible && store.query.artist.isEmpty
                        let badge = store.folderPreviews[folder] ?? FolderPreview(monogram: FolderPreview.monogram(for: folder), hue: 0.6, muted: true, solo: false)
                        let bg: Color = selected ? coral.opacity(0.24) : badge.muted ? Color.white.opacity(0.08) : Color(hue: badge.hue, saturation: 0.55, brightness: 0.72).opacity(0.2)
                        let fg: Color = selected ? coral : badge.muted ? Color.white.opacity(0.65) : Color(hue: badge.hue, saturation: 0.42, brightness: 0.9)
                        Button { store.choose(folder: folder) } label: {
                            HStack(spacing: 10) {
                                Text(badge.monogram)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(fg)
                                    .frame(width: 22, height: 22)
                                    .background {
                                        if badge.solo { Circle().fill(bg) }
                                        else { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(bg) }
                                    }
                                Text(folder).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                                Spacer()
                                Text("\(store.folderCounts[folder] ?? 0)").font(.caption).foregroundStyle(selected ? coral : .secondary).monospacedDigit()
                            }
                        }.foregroundStyle(selected ? coral : .primary)
                    }
                } header: {
                    HStack {
                        Text("Collections")
                        Spacer()
                        Button(store.folderSort == .count ? "Count" : "A–Z") { store.toggleFolderSort() }.font(.caption2).textCase(nil)
                    }
                }
                if let storage = store.storage {
                    Section { StorageMeter(storage: storage).listRowBackground(Color.clear) }
                }
                Section {
                    Button { Task { await store.connect() } } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
                    Button { settings = true } label: { Label("Server", systemImage: "network") }
                }
            }.listStyle(.sidebar).navigationTitle("Better Watch")
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 280)
        } detail: {
            Group {
                if store.loading && store.movies.isEmpty { Text("Connecting to your library…").foregroundStyle(.secondary) }
                else if store.artistsVisible {
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Picker("Filter", selection: $store.artistFilter) {
                                ForEach(ArtistFilter.allCases) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented).frame(maxWidth: 280)
                            Spacer(minLength: 8)
                            Menu {
                                Picker("Sort", selection: $store.artistSort) {
                                    ForEach(ArtistSort.allCases) { Text($0.rawValue).tag($0) }
                                }
                            } label: { Label(store.artistSort.rawValue, systemImage: "arrow.up.arrow.down").font(.subheadline) }
                        }.padding(.horizontal, 20).padding(.vertical, 10)
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 180), spacing: 18)], alignment: .leading, spacing: 20) {
                                    ForEach(visibleArtists, id: \.self) { artist in
                                        let fav = store.artistMarks[artist] == true
                                        ZStack(alignment: .topTrailing) {
                                            Button { store.chooseArtist(artist) } label: {
                                                VStack(alignment: .leading, spacing: 6) {
                                                    MobileArtistPortrait(name: artist, path: store.artistPhotos[artist]).aspectRatio(1, contentMode: .fit).clipShape(Circle())
                                                    VStack(alignment: .leading, spacing: 1) {
                                                        Text(artist).font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                                        let films = store.artistIndex.counts[artist, default: 0]
                                                        Text(films == 1 ? "1 film" : "\(films) films").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                                    }
                                                }.contentShape(Rectangle())
                                            }.buttonStyle(.plain).accessibilityIdentifier("artist-\(artist)")
                                            Button { store.toggleArtistFavorite(artist) } label: {
                                                Image(systemName: fav ? "heart.fill" : "heart").font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(fav ? coral : .white.opacity(0.85))
                                                    .frame(width: 30, height: 30).background(Circle().fill(.black.opacity(0.68)))
                                            }.buttonStyle(.plain).padding(4)
                                        }
                                    }
                                }.padding(20)
                            }.onAppear { proxy.scrollTo(store.lastArtist, anchor: .center) }
                        }
                    }.searchable(text: $artistSearch, prompt: "Search artists")
                } else { library }
            }
            .navigationTitle(store.heading).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !store.artistsVisible && !store.query.artist.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { store.backToArtists() } label: { Label("Artists", systemImage: "chevron.left").labelStyle(.titleAndIcon) }
                            .keyboardShortcut("[", modifiers: .command).accessibilityIdentifier("back-to-artists")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) { Text(store.artistsVisible ? "\(visibleArtists.count) artists" : "\(store.filtered.count) films").font(.caption).foregroundStyle(.secondary) } }
        }
        .sheet(item: $store.selected, onDismiss: { store.previewDismissed() }) { MobileQuickLook(movie: $0).environmentObject(store).id($0.id) }
        .fullScreenCover(item: $store.playing) { MobilePlayer(playback: $0, close: store.closePlayback, next: store.movies.nextPart(of: $0.movie), playNext: store.playNextPart) }
        .sheet(isPresented: $settings) { ServerSettings().environmentObject(store) }
        .alert("Better Watch", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("Reconnect") { Task { await store.connect() } }; Button("OK", role: .cancel) { }
        } message: { Text(store.error ?? "") }
        .alert("New Playlist", isPresented: $newPlaylistOpen) {
            TextField("Playlist name", text: $newPlaylistName)
            Button("Cancel", role: .cancel) { newPlaylistName = "" }
            Button("Create") { store.createPlaylist(name: newPlaylistName); newPlaylistName = "" }
        }
        .alert("Rename Playlist", isPresented: Binding(get: { renamePlaylistTarget != nil }, set: { if !$0 { renamePlaylistTarget = nil } })) {
            TextField("Playlist name", text: $renamePlaylistName)
            Button("Cancel", role: .cancel) { renamePlaylistTarget = nil }
            Button("Save") { if let target = renamePlaylistTarget { store.renamePlaylist(target.id, name: renamePlaylistName) }; renamePlaylistTarget = nil }
        }
    }
    private var library: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if !store.query.artist.isEmpty {
                    let name = store.query.artist
                    let fav = store.artistMarks[name] == true
                    let totalMin = Int((store.artistIndex.totalDuration[name] ?? 0) / 60)
                    let runtime = totalMin >= 60 ? "\(totalMin / 60)h \(totalMin % 60)m" : totalMin > 0 ? "\(totalMin)m" : ""
                    let studios = (store.artistIndex.topStudios[name] ?? []).joined(separator: ", ")
                    let meta = [runtime, studios].filter { !$0.isEmpty }.joined(separator: ", ")
                    HStack(spacing: 12) {
                        MobileArtistPortrait(name: name, path: store.artistPhotos[name]).frame(width: 48, height: 48).clipShape(Circle())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name).font(.headline)
                            if !meta.isEmpty { Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        Button { store.toggleArtistFavorite(name) } label: {
                            Label(fav ? "Favorited" : "Favorite", systemImage: fav ? "heart.fill" : "heart").font(.subheadline)
                                .foregroundStyle(fav ? coral : .primary)
                        }.buttonStyle(.plain)
                        Button { store.query.artist = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("Clear \(name)").accessibilityIdentifier("clear-artist")
                    }.padding(10).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                HStack(spacing: 10) {
                    TextField("Search films, cast, studios", text: $store.query.search).textFieldStyle(.roundedBorder).accessibilityIdentifier("film-search")
                    Picker("Size", selection: Binding(get: { store.density }, set: { store.setDensity($0) })) {
                        ForEach(GridDensity.allCases) { Image(systemName: $0.symbol).tag($0) }
                    }.pickerStyle(.segmented).frame(width: 118)
                    Button { store.shuffleGrid() } label: { Image(systemName: "die.face.5").frame(width: 34, height: 34) }
                        .foregroundStyle(store.query.sort == .shuffle ? coral : .primary)
                    Button { store.pick() } label: { Label("Pick for me", systemImage: "shuffle").fixedSize().frame(minHeight: 36) }
                        .disabled(!store.canPick).accessibilityIdentifier("pick-film")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        if !store.query.folder.isEmpty {
                            Button { subfolderOpen = true } label: { Label(store.query.subfolder.isEmpty ? "All Subfolders" : FolderBrowser.leaf(store.query.subfolder, titles: store.folderTitles), systemImage: "folder").lineLimit(1) }
                                .accessibilityIdentifier("subfolder-picker")
                                .popover(isPresented: $subfolderOpen) { MobileFolderPicker(open: $subfolderOpen).environmentObject(store).frame(minWidth: 340, minHeight: 460) }
                        }
                        if store.query.artist.isEmpty && store.scopeArtists.count > 1 {
                            Button { artistPickerOpen = true } label: { Label("Actress", systemImage: "person.2").lineLimit(1) }
                                .popover(isPresented: $artistPickerOpen) { MobileArtistPicker(open: $artistPickerOpen).environmentObject(store).frame(minWidth: 320, minHeight: 440) }
                        }
                        if store.studioOptions.count > 1 || !store.query.studio.isEmpty {
                            Button { studioOpen = true } label: { Label(store.query.studio.isEmpty ? "Studio" : store.query.studio, systemImage: "film.stack").lineLimit(1).foregroundStyle(store.query.studio.isEmpty ? .primary : coral) }
                                .popover(isPresented: $studioOpen) { MobileStudioPicker(open: $studioOpen).environmentObject(store).frame(minWidth: 320, minHeight: 420) }
                        }
                        Button { categoriesOpen = true } label: { Label(FilmQuery.categoryLabel(store.query.categories, options: store.categoryOptions), systemImage: "line.3.horizontal.decrease").lineLimit(1).foregroundStyle(store.query.categories.isEmpty ? .primary : coral) }
                            .accessibilityIdentifier("category-picker")
                            .popover(isPresented: $categoriesOpen) { MobileCategoryPicker(open: $categoriesOpen).environmentObject(store).frame(minWidth: 340, minHeight: 460) }
                        Button { moreFiltersOpen = true } label: {
                            let active = store.query.duration != .any || store.query.onlySubtitled || store.query.onlySeries
                            Label("Filters", systemImage: "slider.horizontal.3").foregroundStyle(active ? coral : .primary)
                        }.popover(isPresented: $moreFiltersOpen) { MobileMoreFilters().environmentObject(store).frame(minWidth: 280, minHeight: 320) }
                        Menu {
                            ForEach(Sort.available(for: store.filtered, keeping: store.query.sort)) { sort in
                                Button {
                                    if sort == .shuffle { store.shuffleGrid() }
                                    else { store.query.sort = sort; store.query.sortReversed = false }
                                } label: {
                                    if store.query.sort == sort { Label(sort.rawValue, systemImage: "checkmark") } else { Text(sort.rawValue) }
                                }
                            }
                        } label: { Label(store.query.sort.rawValue, systemImage: "arrow.up.arrow.down") }
                        if store.query.sort.reversible {
                            Button { store.toggleSortDirection() } label: {
                                Image(systemName: store.query.sortReversed ? "arrow.up" : "arrow.down").foregroundStyle(store.query.sortReversed ? coral : .secondary)
                            }
                        }
                    }.font(.subheadline).buttonStyle(.plain)
                }
                let quickCats = Array(store.categoryOptions.filter { $0.key != "__uncategorized" || store.query.categories.contains("__uncategorized") }.prefix(10))
                if !quickCats.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if store.query.categories.count >= 2 {
                                Button { store.query.matchAllCategories.toggle() } label: {
                                    Text(store.query.matchAllCategories ? "Match All" : "Match Any").font(.caption.weight(.semibold)).foregroundStyle(coral)
                                        .padding(.horizontal, 9).padding(.vertical, 5).background(coral.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain)
                            }
                            ForEach(quickCats, id: \.key) { option in
                                let on = store.query.categories.contains(option.key)
                                Button { store.toggleCategory(option.key) } label: {
                                    Text("\(option.name) \(option.count)").font(.caption.weight(on ? .semibold : .regular))
                                        .foregroundStyle(on ? coral : .primary)
                                        .padding(.horizontal, 9).padding(.vertical, 5)
                                        .background(on ? coral.opacity(0.18) : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
            GeometryReader { geometry in
                let minW: CGFloat = store.density == .large ? 380 : store.density == .cinema ? 280 : 190
                let columns = max(2, Int((geometry.size.width - 40) / minW))
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: columns), alignment: .leading, spacing: 22) {
                        ForEach(store.filtered) { movie in
                            Button { store.open(movie) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    MobileCover(path: movie.thumbnail)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(alignment: .bottom) {
                                            if store.query.list == .continuing, let position = store.positions[movie.id], position.fraction > 0 {
                                                GeometryReader { bar in Rectangle().fill(coral).frame(width: bar.size.width * position.fraction) }.frame(height: 3).background(.gray)
                                            }
                                        }
                                    Text(movie.displayTitle).font(.system(size: 13.5, weight: .semibold)).lineLimit(2).frame(minHeight: 18, alignment: .topLeading)
                                    HStack(spacing: 6) {
                                        if let lead = (movie.artists ?? []).first(where: { $0 != store.query.artist }), let photo = store.artistPhotos[lead] {
                                            MobileArtistPortrait(name: lead, path: photo).frame(width: 16, height: 16).clipShape(Circle())
                                        }
                                        if store.marks[movie.id]?.favorite == true { Image(systemName: "heart.fill").foregroundStyle(coral) }
                                        if store.marks[movie.id]?.watched == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(coral) }
                                        Text(store.query.list == .continuing ? (store.positions[movie.id]?.remaining ?? "") : movie.byline(excluding: store.query.artist)).lineLimit(1)
                                        Spacer(minLength: 4)
                                        if movie.hasEnglishSub == true { Text("CC").font(.caption2.bold()).foregroundStyle(coral) }
                                        if !movie.minutes.isEmpty { Text(movie.minutes).monospacedDigit() }
                                    }.font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle()).foregroundStyle(.primary)
                            }.buttonStyle(.plain).accessibilityIdentifier("movie-\(movie.id)")
                        }
                    }.padding(20)
                    if store.filtered.isEmpty { ContentUnavailableView(store.query.list == .continuing ? "No films to continue" : "No films found", systemImage: "film") }
                }.accessibilityIdentifier("film-grid")
                    .id("\(store.query.folder)|\(store.query.subfolder)|\(store.query.playlistID)|\(store.query.list.rawValue)|\(store.query.search)|\(store.query.sort.rawValue)|\(store.query.sortReversed)|\(store.query.shuffleSeed)|\(store.query.categories.sorted())|\(store.query.matchAllCategories)|\(store.query.artist)|\(store.query.studio)|\(store.query.duration.rawValue)|\(store.query.onlySubtitled)|\(store.query.onlySeries)")
            }
        }.background(Color(uiColor: .systemBackground))
    }
}

struct MobileFolderPicker: View {
    @EnvironmentObject var store: MobileStore
    @Binding var open: Bool
    @State private var search = ""
    var body: some View {
        let root = store.query.folder, current = store.query.subfolder
        let level = FolderBrowser.level(current, root: root, in: store.folderScope)
        let options = search.isEmpty ? FolderBrowser.children(of: level, root: root, in: store.folderScope, titles: store.folderTitles) : FolderBrowser.matching(search, under: root, in: store.folderScope, titles: store.folderTitles)
        NavigationStack {
            List {
                if search.isEmpty && level != root {
                    Button { store.query.subfolder = FolderBrowser.parent(of: level, root: root) } label: {
                        Label(FolderBrowser.backLabel(level, root: root, titles: store.folderTitles), systemImage: "chevron.left").lineLimit(1)
                    }.accessibilityIdentifier("subfolder-up")
                    Button { store.query.subfolder = level; open = false } label: {
                        HStack { Text("Show all in \(FolderBrowser.leaf(level, titles: store.folderTitles))").lineLimit(1).foregroundStyle(level == current ? coral : .primary); Spacer(); Text("\(FolderBrowser.count(in: level, movies: store.folderScope))").foregroundStyle(.secondary).monospacedDigit() }.contentShape(Rectangle())
                    }.foregroundStyle(.primary).accessibilityIdentifier("subfolder-show-all")
                }
                ForEach(options) { option in
                    Button {
                        store.query.subfolder = option.path; search = ""
                        if !option.nested { open = false }
                    } label: {
                        HStack { Text(option.name).lineLimit(1).foregroundStyle(option.path == current ? coral : .primary); Spacer(); Text("\(option.count)").foregroundStyle(.secondary).monospacedDigit(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).opacity(option.nested ? 1 : 0) }.contentShape(Rectangle())
                    }.foregroundStyle(.primary)
                }
                if options.isEmpty { Text(search.isEmpty ? "No subfolders" : "No matching folders").foregroundStyle(.secondary) }
            }.listStyle(.plain).searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a folder")
                .navigationTitle("Subfolders").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { open = false } }
                    ToolbarItem(placement: .topBarLeading) { Button("All Subfolders") { store.query.subfolder = ""; open = false }.disabled(current.isEmpty) }
                }
        }
    }
}

struct MobileCategoryPicker: View {
    @EnvironmentObject var store: MobileStore
    @Binding var open: Bool
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List {
                Toggle("Match all selected", isOn: $store.query.matchAllCategories)
                ForEach(store.categoryOptions.filter { search.isEmpty || $0.name.localizedStandardContains(search) }, id: \.key) { option in
                    Button { store.toggleCategory(option.key) } label: {
                        HStack {
                            Image(systemName: "checkmark").foregroundStyle(coral).opacity(store.query.categories.contains(option.key) ? 1 : 0)
                            Text(option.name); Spacer(); Text("\(option.count)").foregroundStyle(.secondary).monospacedDigit()
                        }.contentShape(Rectangle())
                    }.foregroundStyle(.primary)
                }
            }.listStyle(.plain).searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a category")
                .navigationTitle("Categories").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { open = false } }
                    ToolbarItem(placement: .topBarLeading) { Button("Clear") { store.query.categories = [] }.disabled(store.query.categories.isEmpty) }
                }
        }
    }
}

struct MobileArtistPicker: View {
    @EnvironmentObject var store: MobileStore
    @Binding var open: Bool
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List(store.scopeArtists.filter { search.isEmpty || $0.name.localizedStandardContains(search) }, id: \.name) { item in
                Button { store.setInlineArtist(item.name); open = false } label: {
                    HStack(spacing: 10) {
                        MobileArtistPortrait(name: item.name, path: store.artistPhotos[item.name]).frame(width: 28, height: 28).clipShape(Circle())
                        Text(item.name).foregroundStyle(store.query.artist == item.name ? coral : .primary)
                        Spacer()
                        Text("\(item.count)").foregroundStyle(.secondary).monospacedDigit()
                    }.contentShape(Rectangle())
                }.foregroundStyle(.primary)
            }.listStyle(.plain).searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an actress")
                .navigationTitle("Actresses").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { open = false } }
                    ToolbarItem(placement: .topBarLeading) { Button("Clear") { store.query.artist = ""; open = false }.disabled(store.query.artist.isEmpty) }
                }
        }
    }
}

struct MobileStudioPicker: View {
    @EnvironmentObject var store: MobileStore
    @Binding var open: Bool
    @State private var search = ""
    var body: some View {
        NavigationStack {
            List(store.studioOptions.filter { search.isEmpty || $0.name.localizedStandardContains(search) }, id: \.name) { item in
                let on = store.query.studio.caseInsensitiveCompare(item.name) == .orderedSame
                Button { store.query.studio = on ? "" : item.name; open = false } label: {
                    HStack {
                        Image(systemName: "checkmark").foregroundStyle(coral).opacity(on ? 1 : 0)
                        Text(item.name); Spacer(); Text("\(item.count)").foregroundStyle(.secondary).monospacedDigit()
                    }.contentShape(Rectangle())
                }.foregroundStyle(.primary)
            }.listStyle(.plain).searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a studio")
                .navigationTitle("Studios").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { open = false } }
                    ToolbarItem(placement: .topBarLeading) { Button("Clear") { store.query.studio = ""; open = false }.disabled(store.query.studio.isEmpty) }
                }
        }
    }
}

struct MobileMoreFilters: View {
    @EnvironmentObject var store: MobileStore
    var body: some View {
        NavigationStack {
            Form {
                Section("Duration") {
                    Picker("Duration", selection: $store.query.duration) {
                        ForEach(DurationFilter.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline).labelsHidden()
                }
                Section("Attributes") {
                    Toggle("English Subtitles (\(store.subtitledCount))", isOn: $store.query.onlySubtitled)
                    Toggle("Part of a Series (\(store.seriesCount))", isOn: $store.query.onlySeries)
                }
            }.navigationTitle("Filters").navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct MobileCover: View {
    let path: String?
    @State private var image: UIImage?
    var body: some View {
        Color.white.opacity(0.05).aspectRatio(16/9, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } else { Image(systemName: "film").foregroundStyle(.tertiary) } }
            .clipped().task(id: path) {
                guard let path else { return }
                do { let result = try await MobileCovers.shared.image(path); try Task.checkCancellation(); image = result } catch { }
            }.onDisappear { image = nil }
    }
}

struct MobileQuickLook: View {
    let movie: Movie
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var preview: AVPlayer?
    @State private var previewRequest = UUID()
    @State private var moment = 0
    @State private var previewError: String?
    @State private var inspectedFrame: CGImage?
    @State private var playlistsOpen = false
    @State private var newPlaylistName = ""
    private var seriesParts: [Movie] { store.movies.seriesList(of: movie) }
    private var relatedMovies: [Movie] { store.movies.related(to: movie) }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Group {
                        if let inspectedFrame {
                            Image(decorative: inspectedFrame, scale: 1).resizable().scaledToFill().clipped()
                        } else if let preview {
                            VideoPlayer(player: preview)
                        } else {
                            MobileCover(path: movie.thumbnail)
                        }
                    }.aspectRatio(16/9, contentMode: .fit)
                    HStack {
                        ForEach(0..<3) { index in
                            Button { inspectedFrame = nil; moment = index; previewRequest = UUID() } label: { Text(timestamp(momentSeconds(movie.duration, index))).frame(maxWidth: .infinity, minHeight: 44).overlay(alignment: .top) { Rectangle().fill(moment == index && inspectedFrame == nil ? coral : .secondary).frame(height: 2) } }
                                .foregroundStyle(moment == index && inspectedFrame == nil ? coral : .secondary).accessibilityIdentifier("preview-moment-\(index)")
                        }
                    }.buttonStyle(.plain)
                    MobileStoryboardStrip(movieID: movie.id, duration: movie.duration) { frame in
                        if frame != nil { preview?.pause() }
                        inspectedFrame = frame
                    }
                    Text(movie.displayTitle).font(.title2.bold())
                    Text(movie.facts).font(.subheadline).foregroundStyle(.secondary)
                    if let studio = movie.studio {
                        Button(studio) { store.chooseStudio(studio) }.font(.subheadline).foregroundStyle(coral).frame(minHeight: 44).accessibilityIdentifier("film-studio")
                    }
                    if let prev = store.movies.prevPart(of: movie) {
                        Button { store.open(prev) } label: { Label("Previous: \(prev.displayTitle)", systemImage: "backward.end").lineLimit(1) }
                            .font(.subheadline).foregroundStyle(coral).frame(minHeight: 44)
                    }
                    if let next = store.movies.nextPart(of: movie) {
                        Button { store.open(next) } label: { Label("Next part: \(next.displayTitle)", systemImage: "forward.end").lineLimit(1) }
                            .font(.subheadline).foregroundStyle(coral).frame(minHeight: 44).accessibilityIdentifier("film-next-part")
                    }
                    let location = movie.location(in: store.query.folder)
                    if !location.isEmpty {
                        Button { store.showFolder(of: movie) } label: { Label(FolderBrowser.display(store.folderHome(of: movie), from: store.query.folder, titles: store.folderTitles), systemImage: "folder").lineLimit(1) }
                            .font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44).accessibilityIdentifier("film-folder")
                    }
                    if let cast = movie.artists, !cast.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(Array(cast.enumerated()), id: \.offset) { index, name in
                                    Button(name) { store.chooseCast(name) }.foregroundStyle(coral).frame(minHeight: 44).accessibilityIdentifier("cast-\(index)")
                                    if index < cast.count - 1 { Text(", ").foregroundStyle(.secondary) }
                                }
                            }
                        }.font(.subheadline)
                    }
                    if let tags = movie.categories, !tags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(Array(tags.enumerated()), id: \.offset) { index, tag in
                                    Button(tag) { store.chooseCategory(tag) }.foregroundStyle(.secondary).frame(minHeight: 44).accessibilityIdentifier("category-\(index)")
                                    if index < tags.count - 1 { Text(", ").foregroundStyle(.secondary) }
                                }
                            }
                        }.font(.subheadline)
                    }
                    Button { preview?.pause(); store.play(movie) } label: { Label(ResumePosition.validStart(store.positions[movie.id]) > 0 ? "Resume " + timestamp(Int(ResumePosition.validStart(store.positions[movie.id]))) : "Play", systemImage: "play.fill").frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.borderedProminent).foregroundStyle(.black).accessibilityIdentifier("play-film")
                    if store.picking {
                        Button { store.pick() } label: { Label("Pick again", systemImage: "shuffle").frame(minHeight: 44) }
                            .disabled(!store.canPick).accessibilityIdentifier("pick-again")
                    }
                    HStack {
                        mark("Favorite", icon: "heart", field: \Mark.favorite)
                        Spacer(); mark("Watch Later", icon: "clock", field: \Mark.watchLater)
                        Spacer(); mark("Watched", icon: "checkmark.circle", field: \Mark.watched)
                        Spacer()
                        let inCount = store.sortedPlaylists.filter { $0.items.contains(movie.id) }.count
                        Button { playlistsOpen = true } label: {
                            Label(inCount > 0 ? "Playlists (\(inCount))" : "Playlist", systemImage: "music.note.list").frame(minHeight: 44)
                        }.buttonStyle(.plain).foregroundStyle(inCount > 0 ? coral : .secondary)
                            .popover(isPresented: $playlistsOpen) {
                                NavigationStack {
                                    List {
                                        ForEach(store.sortedPlaylists) { playlist in
                                            let on = playlist.items.contains(movie.id)
                                            Button { store.toggleMovie(movie.id, inPlaylist: playlist.id) } label: {
                                                HStack {
                                                    Image(systemName: "checkmark").foregroundStyle(coral).opacity(on ? 1 : 0)
                                                    Text(playlist.name); Spacer(); Text("\(store.playlistCount(playlist.id))").foregroundStyle(.secondary)
                                                }
                                            }.foregroundStyle(.primary)
                                        }
                                        HStack {
                                            TextField("New playlist", text: $newPlaylistName)
                                            Button("Add") {
                                                store.createPlaylist(name: newPlaylistName, initialMovieID: movie.id)
                                                newPlaylistName = ""
                                            }.disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                        }
                                    }.navigationTitle("Playlists").navigationBarTitleDisplayMode(.inline)
                                        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { playlistsOpen = false } } }
                                }.frame(minWidth: 300, minHeight: 340)
                            }
                    }.font(.caption)
                    if let description = movie.description, !description.isEmpty { Text(description).font(.body).textSelection(.enabled) }
                    if seriesParts.count > 1 {
                        VStack(alignment: .leading, spacing: 8) {
                            let idx = (seriesParts.firstIndex(where: { $0.id == movie.id }) ?? 0) + 1
                            Text("Series, Part \(idx) of \(seriesParts.count)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(Array(seriesParts.enumerated()), id: \.element.id) { index, part in
                                let current = part.id == movie.id
                                let watched = store.marks[part.id]?.watched == true
                                Button { if !current { store.open(part) } } label: {
                                    HStack(spacing: 10) {
                                        Text("\(index + 1)").font(.caption.bold().monospacedDigit()).foregroundStyle(current ? coral : .secondary).frame(width: 20)
                                        Text(part.displayTitle).font(.subheadline.weight(current ? .semibold : .regular)).foregroundStyle(current ? coral : .primary).lineLimit(1)
                                        Spacer()
                                        if watched { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(coral) }
                                        if !part.minutes.isEmpty { Text(part.minutes).font(.caption).foregroundStyle(.secondary) }
                                    }.padding(.vertical, 8).padding(.horizontal, 10)
                                        .background(current ? coral.opacity(0.16) : Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                }.buttonStyle(.plain).disabled(current)
                            }
                        }
                    }
                    if !relatedMovies.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("More Like This").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(relatedMovies) { related in
                                        Button { store.open(related) } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                MobileCover(path: related.thumbnail).frame(width: 148, height: 83).clipShape(RoundedRectangle(cornerRadius: 7))
                                                Text(related.displayTitle).font(.caption.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                            }.frame(width: 148, alignment: .leading)
                                        }.buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                    if let previewError { Text(previewError).foregroundStyle(.secondary).font(.caption) }
                }.padding(20)
            }.toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }.task(id: previewRequest) {
            preview?.pause(); preview = nil; previewError = nil
            do {
                let data = try await API.data("/api/preview", body: ["id": movie.id, "moment": moment])
                let value = try JSONSerialization.jsonObject(with: data) as? [String: String]
                try Task.checkCancellation()
                if let path = value?["preview"] { let player = AVPlayer(url: API.url(path)); player.volume = 0.4; player.actionAtItemEnd = .pause; preview = player; player.play() }
            } catch { if !Task.isCancelled { previewError = "Preview unavailable. You can still play the film." } }
        }.onChange(of: scenePhase) { _, phase in if phase != .active { preview?.pause() } }
        .onDisappear { preview?.pause(); preview?.replaceCurrentItem(with: nil); preview = nil }
    }
    private func mark(_ label: String, icon: String, field: WritableKeyPath<Mark, Bool>) -> some View {
        let selected = (store.marks[movie.id] ?? Mark())[keyPath: field]
        return Button { store.toggle(movie, field) } label: { Label(label, systemImage: selected ? icon + ".fill" : icon).frame(minHeight: 44) }.buttonStyle(.plain).foregroundStyle(selected ? coral : .secondary).accessibilityValue(selected ? "On" : "Off")
    }
}

struct MobilePlayer: View {
    @ObservedObject var playback: NativePlayback
    let close: () -> Void
    let next: Movie?
    let playNext: () -> Void
    @State private var visible = true
    @State private var reveal = UUID()
    @State private var scrub: Double?
    @State private var spriteTiles: [CGImage] = []
    @State private var showDescription = false
    @State private var showTracks = false
    @FocusState private var playerFocused: Bool
    private func revealControls() { visible = true; reveal = UUID() }
    private var descriptionText: String {
        let text = playback.movie.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "No description available." : text
    }
    var body: some View {
        playerCanvas
            .statusBarHidden()
            .focusable().focusEffectDisabled().focused($playerFocused)
            .onAppear { playerFocused = true }
            .onContinuousHover { if case .active = $0 { revealControls() } }
            .onChange(of: playback.paused) { _, _ in revealControls() }
            .onChange(of: playback.error) { _, _ in revealControls() }
            .onChange(of: scrub != nil) { _, _ in revealControls() }
            .onChange(of: showDescription) { _, shown in revealControls(); if !shown { playerFocused = true } }
            .onChange(of: showTracks) { _, shown in revealControls(); if !shown { playerFocused = true } }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard !showDescription, !showTracks else { return .ignored }
                let step: Double = press.modifiers.contains(.shift) ? 30 : 5
                playback.seek(playback.position + (press.key == .leftArrow ? -step : step)); return .handled
            }
            .onKeyPress("l") {
                guard !showDescription, !showTracks else { return .ignored }
                playback.cycleLoop(); revealControls(); return .handled
            }
            .onKeyPress(.space) {
                guard !showDescription, !showTracks else { return .ignored }
                playback.toggle(); revealControls(); return .handled
            }
            .onKeyPress(.escape) {
                guard !showDescription, !showTracks else { return .ignored }
                close(); return .handled
            }
            .task(id: reveal) {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if !showDescription && !showTracks && scrub == nil && playback.error == nil { visible = false; playerFocused = true }
            }
            .task(id: playback.movie.id) {
                spriteTiles = []
                guard let sprite = try? await MobileSprites.shared.image(playback.movie.id) else { return }
                let tileW = sprite.width / SpriteSheet.cols
                let tileH = sprite.height / SpriteSheet.rows
                guard tileW > 0, tileH > 0 else { return }
                let sliced = (0..<SpriteSheet.count).compactMap { i in
                    sprite.cropping(to: CGRect(x: (i % SpriteSheet.cols) * tileW, y: (i / SpriteSheet.cols) * tileH, width: tileW, height: tileH))
                }
                guard !Task.isCancelled else { return }
                spriteTiles = sliced
            }
    }
    private var playerCanvas: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            NativeVideoSurface(player: playback.player).ignoresSafeArea().allowsHitTesting(false)
            GeometryReader { geometry in
                Color.clear.contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).exclusively(before: SpatialTapGesture()).onEnded { event in
                        switch event {
                        case .first(let tap):
                            playback.seek(playback.position + (tap.location.x < geometry.size.width / 2 ? -5 : 5))
                        case .second:
                            visible.toggle(); reveal = UUID()
                        }
                    })
            }
            if !playback.subtitleText.isEmpty {
                VStack { Spacer(); Text(playback.subtitleText).font(.title3.weight(.medium)).multilineTextAlignment(.center).padding(8).background(.black.opacity(0.75)).padding(.horizontal, 30).padding(.bottom, visible || playback.error != nil ? 130 : 35) }
                    .allowsHitTesting(false).accessibilityIdentifier("subtitle-text")
            }
            if playback.loading { Text("Preparing playback…").foregroundStyle(.white).allowsHitTesting(false) }
            if visible || playback.error != nil { controlsOverlay }
            if playback.completed, playback.error == nil, let next { nextOverlay(next) }
        }
    }
    private var controlsOverlay: some View {
        VStack {
            HStack {
                Button(action: close) { Image(systemName: "arrow.left").frame(width: 44, height: 44) }.accessibilityLabel("Back to library")
                Text(playback.movie.displayTitle).lineLimit(1); Spacer()
                Button { showDescription = true; visible = true; reveal = UUID() } label: { Image(systemName: "info.circle").frame(width: 44, height: 44) }
                    .accessibilityLabel("Movie Description")
                    .popover(isPresented: $showDescription) {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack(alignment: .top) {
                                Text(playback.movie.displayTitle).font(.title2.bold())
                                Spacer()
                                Button { showDescription = false } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }.accessibilityLabel("Close description")
                            }
                            ScrollView { Text(descriptionText).textSelection(.enabled).lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("movie-description-text") }
                        }.padding(24).frame(idealWidth: 420, maxHeight: 480)
                            .presentationCompactAdaptation(.sheet).presentationDetents([.medium, .large])
                    }
            }.padding(.horizontal, 12).background(.black.opacity(0.8))
            Spacer()
            if let error = playback.error { Text(error).padding().background(.black.opacity(0.8)) }
            Spacer()
            bottomControls
        }.foregroundStyle(.white)
    }
    private func nextOverlay(_ next: Movie) -> some View {
        VStack(spacing: 16) {
            Text(next.displayTitle).font(.title3.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2)
            Button(action: playNext) { Label("Next Part", systemImage: "forward.end.fill").font(.headline).padding(.horizontal, 12).frame(minHeight: 44) }
                .buttonStyle(.borderedProminent).tint(coral).accessibilityIdentifier("player-next-part")
        }.frame(maxWidth: 420).padding(24).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
    }
    private var bottomControls: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .leading) {
                Slider(value: Binding(get: { scrub ?? playback.position }, set: { scrub = $0; reveal = UUID() }), in: 0...max(1, playback.duration), onEditingChanged: { editing in
                    if !editing, let target = scrub { playback.seek(target); scrub = nil }
                }).accessibilityLabel("Playback position").accessibilityIdentifier("playback-position")
                if let a = playback.loopA, playback.duration > 0 {
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        let ax = w * CGFloat(max(0, min(1, a / playback.duration)))
                        if let b = playback.loopB {
                            let bx = w * CGFloat(max(0, min(1, b / playback.duration)))
                            Capsule().fill(coral.opacity(0.65)).frame(width: max(4, bx - ax), height: 4).offset(x: ax, y: proxy.size.height / 2 - 2)
                            Circle().fill(coral).frame(width: 8, height: 8).offset(x: bx - 4, y: proxy.size.height / 2 - 4)
                        }
                        Circle().fill(coral).frame(width: 8, height: 8).offset(x: ax - 4, y: proxy.size.height / 2 - 4)
                    }.allowsHitTesting(false)
                }
                if let sec = scrub, playback.duration > 0, !spriteTiles.isEmpty {
                    GeometryReader { proxy in
                        let w = proxy.size.width
                        let idx = SpriteSheet.index(for: sec, duration: playback.duration)
                        let frac = CGFloat(max(0, min(1, sec / playback.duration)))
                        let cardW: CGFloat = 176
                        let x = max(0, min(max(0, w - cardW), frac * w - cardW / 2))
                        VStack(spacing: 4) {
                            Image(decorative: spriteTiles[idx], scale: 1)
                                .resizable().scaledToFill()
                                .frame(width: cardW, height: 99)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(timestamp(Int(sec)))
                                .font(.caption.bold().monospacedDigit())
                                .foregroundStyle(.white)
                        }
                        .padding(4)
                        .background(Color.black.opacity(0.88), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                        .offset(x: x, y: -134)
                    }.allowsHitTesting(false)
                }
            }
            HStack(spacing: 12) {
                Button { playback.toggle(); reveal = UUID() } label: { Image(systemName: playback.paused ? "play.fill" : "pause.fill").frame(width: 44, height: 44) }.accessibilityLabel(playback.paused ? "Play" : "Pause").accessibilityIdentifier("player-toggle")
                Button { playback.seek(playback.position - 30); reveal = UUID() } label: { Image(systemName: "gobackward.30").frame(width: 44, height: 44) }.accessibilityLabel("Back 30 seconds")
                Button { playback.seek(playback.position - 5); reveal = UUID() } label: { Image(systemName: "gobackward.5").frame(width: 44, height: 44) }.accessibilityLabel("Back 5 seconds")
                Button { playback.seek(playback.position + 5); reveal = UUID() } label: { Image(systemName: "goforward.5").frame(width: 44, height: 44) }.accessibilityLabel("Forward 5 seconds")
                Button { playback.seek(playback.position + 30); reveal = UUID() } label: { Image(systemName: "goforward.30").frame(width: 44, height: 44) }.accessibilityLabel("Forward 30 seconds")
                Text("\(timestamp(Int(playback.position))) / \(timestamp(Int(playback.duration)))").font(.caption.monospacedDigit()).accessibilityIdentifier("playback-time")
                Spacer()
                Button { playback.cycleLoop(); reveal = UUID() } label: {
                    Text(playback.loopA == nil ? "A-B" : playback.loopB == nil ? "A…" : "A-B")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(playback.loopB != nil ? .black : playback.loopA != nil ? coral : .white)
                        .frame(width: 44, height: 30)
                        .background(RoundedRectangle(cornerRadius: 6).fill(playback.loopB != nil ? coral : playback.loopA != nil ? coral.opacity(0.24) : Color.white.opacity(0.12)))
                }.accessibilityLabel("A-B Loop")
                Button { showTracks = true; revealControls() } label: { Image(systemName: "captions.bubble").frame(width: 44, height: 44) }
                    .accessibilityLabel("Audio and subtitles")
                    .popover(isPresented: $showTracks) { trackMenu }
            }.font(.title2).buttonStyle(.plain).frame(minHeight: 44)
        }.padding(.horizontal, 20).padding(.bottom, 12).background(.black.opacity(0.8))
    }
    private var trackMenu: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Audio").font(.headline)
                ForEach(playback.media?.audioTracks ?? []) { track in
                    Button { playback.selectAudio(track.id) } label: { Label(track.title, systemImage: playback.media?.audio == track.id ? "checkmark.circle.fill" : "circle") }
                }
                Divider(); Text("Subtitles").font(.headline)
                Button { playback.selectSubtitle("off") } label: { Label("Off", systemImage: playback.subtitle == "off" ? "checkmark.circle.fill" : "circle") }
                ForEach(playback.media?.subtitles ?? []) { track in
                    Button { playback.selectSubtitle(track.id) } label: { Label(track.title, systemImage: playback.subtitle == track.id ? "checkmark.circle.fill" : "circle") }
                }
                if let note = playback.media?.subtitleNotice { Text(note).font(.caption) }
            }.buttonStyle(.plain).padding(20)
        }.frame(idealWidth: 350, maxHeight: 430).presentationCompactAdaptation(.sheet)
    }
}

struct ServerSettings: View {
    @EnvironmentObject var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var address = API.base.absoluteString
    var body: some View {
        NavigationStack {
            Form { TextField("Server address", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL) }
                .navigationTitle("Server").toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Connect") {
                        let normalized = address.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        guard let url = URL(string: normalized), ["http", "https"].contains(url.scheme), url.host != nil else { return }
                        dismiss(); Task { await store.configure(normalized) }
                    }.disabled(store.loading) }
                }
        }
    }
}

struct MobileArtistPortrait: View {
    let name: String
    let path: String?
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color.secondary.opacity(0.18)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()).font(.system(size: 30, weight: .semibold)).foregroundStyle(.secondary) }
        }
        .task(id: path) {
            image = nil
            guard let path else { return }
            image = try? await MobilePortraits.shared.image(path)
        }
    }
}

struct MobileStoryboardStrip: View {
    let movieID: String
    let duration: Double?
    let onInspect: (CGImage?) -> Void
    @State private var tiles: [CGImage] = []
    @State private var selectedIndex: Int?
    var body: some View {
        Group {
            if !tiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(tiles.enumerated()), id: \.offset) { index, tile in
                            let on = selectedIndex == index
                            Button {
                                if on { selectedIndex = nil; onInspect(nil) }
                                else { selectedIndex = index; onInspect(tile) }
                            } label: {
                                VStack(spacing: 3) {
                                    Image(decorative: tile, scale: 1).resizable().scaledToFill()
                                        .frame(width: 112, height: 63).clipShape(RoundedRectangle(cornerRadius: 6))
                                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(on ? coral : Color.white.opacity(0.1), lineWidth: on ? 2 : 1) }
                                    Text(timestamp(SpriteSheet.seconds(for: duration, index: index))).font(.caption2.monospacedDigit()).foregroundStyle(on ? coral : .secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .task(id: movieID) {
            tiles = []; selectedIndex = nil
            guard let sprite = try? await MobileSprites.shared.image(movieID) else { return }
            let tileW = sprite.width / SpriteSheet.cols
            let tileH = sprite.height / SpriteSheet.rows
            guard tileW > 0, tileH > 0 else { return }
            let sliced = (0..<SpriteSheet.count).compactMap { i in
                sprite.cropping(to: CGRect(x: (i % SpriteSheet.cols) * tileW, y: (i / SpriteSheet.cols) * tileH, width: tileW, height: tileH))
            }
            guard !Task.isCancelled else { return }
            tiles = sliced
        }
    }
}
