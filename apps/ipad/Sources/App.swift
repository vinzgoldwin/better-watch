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
    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List {
                Section {
                    ForEach(SavedList.allCases) { list in
                        Button { store.choose(list) } label: { Label(list.rawValue, systemImage: list.symbol).foregroundStyle(store.query.list == list && store.query.folder.isEmpty && !store.artistsVisible ? coral : .primary) }
                            .accessibilityIdentifier("nav-\(list.id)")
                    }
                    Button { store.artistsVisible = true } label: { Label("Artists", systemImage: "person.2").foregroundStyle(store.artistsVisible ? coral : .primary) }
                }
                Section("Folders") {
                    ForEach(store.folders, id: \.self) { folder in
                        Button { store.choose(folder: folder) } label: {
                            HStack { Label(folder, systemImage: "folder"); Spacer(); Text("\(store.movies.filter { $0.topFolder == folder }.count)").font(.caption).foregroundStyle(.secondary) }
                        }.foregroundStyle(store.query.folder == folder && !store.artistsVisible ? coral : .primary)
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
                .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
        } detail: {
            Group {
                if store.loading && store.movies.isEmpty { Text("Connecting to your library…").foregroundStyle(.secondary) }
                else if store.artistsVisible {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 180), spacing: 18)], alignment: .leading, spacing: 20) {
                                ForEach(store.artistIndex.visible(artistSearch), id: \.self) { artist in
                                    Button { store.chooseArtist(artist) } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            MobileArtistPortrait(name: artist, path: store.artistPhotos[artist]).aspectRatio(1, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 8))
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(artist).font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                                let films = store.artistIndex.counts[artist, default: 0]
                                                Text(films == 1 ? "1 film" : "\(films) films").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                            }
                                        }.contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityIdentifier("artist-\(artist)")
                                }
                            }.padding(20)
                        }.onAppear { proxy.scrollTo(store.lastArtist, anchor: .center) }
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
                ToolbarItem(placement: .topBarTrailing) { Text(store.artistsVisible ? "\(store.artistIndex.visible(artistSearch).count) artists" : "\(store.filtered.count) films").font(.caption).foregroundStyle(.secondary) } }
        }
        .sheet(item: $store.selected, onDismiss: { store.previewDismissed() }) { MobileQuickLook(movie: $0).environmentObject(store).id($0.id) }
        .fullScreenCover(item: $store.playing) { MobilePlayer(playback: $0, close: store.closePlayback, next: store.movies.nextPart(of: $0.movie), playNext: store.playNextPart) }
        .sheet(isPresented: $settings) { ServerSettings().environmentObject(store) }
        .alert("Better Watch", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("Reconnect") { Task { await store.connect() } }; Button("OK", role: .cancel) { }
        } message: { Text(store.error ?? "") }
    }
    private var library: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    TextField("Search films, cast, categories", text: $store.query.search).textFieldStyle(.roundedBorder).accessibilityIdentifier("film-search")
                    Button { store.pick() } label: { Label("Pick for me", systemImage: "shuffle").fixedSize().frame(minHeight: 44) }
                        .disabled(!store.canPick).accessibilityIdentifier("pick-film")
                }
                HStack(spacing: 18) {
                    if !store.query.artist.isEmpty {
                        Button { store.query.artist = "" } label: {
                            HStack(spacing: 8) {
                                if let photo = store.artistPhotos[store.query.artist] { MobileArtistPortrait(name: store.query.artist, path: photo).frame(width: 30, height: 30).clipShape(Circle()) }
                                Label(store.query.artist, systemImage: "xmark.circle.fill").lineLimit(1)
                            }
                        }
                            .accessibilityLabel("Clear \(store.query.artist)").accessibilityIdentifier("clear-artist")
                    }
                    if !store.query.folder.isEmpty {
                        Button { subfolderOpen = true } label: { Label(store.query.subfolder.isEmpty ? "All Subfolders" : FolderBrowser.leaf(store.query.subfolder, titles: store.folderTitles), systemImage: "folder").lineLimit(1) }
                            .accessibilityIdentifier("subfolder-picker")
                            .popover(isPresented: $subfolderOpen) { MobileFolderPicker(open: $subfolderOpen).environmentObject(store).frame(minWidth: 340, minHeight: 460) }
                    }
                    Button { categoriesOpen = true } label: { Label(FilmQuery.categoryLabel(store.query.categories, options: store.categoryOptions), systemImage: "line.3.horizontal.decrease").lineLimit(1) }
                        .accessibilityIdentifier("category-picker")
                        .popover(isPresented: $categoriesOpen) { MobileCategoryPicker(open: $categoriesOpen).environmentObject(store).frame(minWidth: 340, minHeight: 460) }
                    Spacer(minLength: 0)
                    Menu { Picker("Sort", selection: $store.query.sort) { ForEach(Sort.available(for: store.filtered, keeping: store.query.sort)) { Text($0.rawValue).tag($0) } } } label: { Label(store.query.sort.rawValue, systemImage: "arrow.up.arrow.down") }
                }.font(.subheadline).buttonStyle(.plain)
            }.padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            GeometryReader { geometry in
                let columns = max(2, Int((geometry.size.width - 40) / 240))
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: columns), alignment: .leading, spacing: 24) {
                        ForEach(store.filtered) { movie in
                            Button { store.open(movie) } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    MobileCover(path: movie.thumbnail)
                                        .overlay(alignment: .bottomTrailing) { Text(movie.minutes).font(.caption2).padding(4).background(.black.opacity(0.85)).padding(5) }
                                        .overlay(alignment: .topLeading) { if movie.hasEnglishSub == true { Text("English Sub").font(.caption2).padding(4).background(.black.opacity(0.85)).padding(5) } }
                                        .overlay(alignment: .bottom) {
                                            if store.query.list == .continuing, let position = store.positions[movie.id], position.fraction > 0 {
                                                GeometryReader { bar in Rectangle().fill(coral).frame(width: bar.size.width * position.fraction) }.frame(height: 3).background(.gray)
                                            }
                                        }
                                    Text(movie.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(2).frame(height: 34, alignment: .topLeading)
                                    HStack(spacing: 5) {
                                        if store.marks[movie.id]?.favorite == true { Image(systemName: "heart.fill").foregroundStyle(coral) }
                                        if store.marks[movie.id]?.watched == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(coral) }
                                        Text(store.query.list == .continuing ? (store.positions[movie.id]?.remaining ?? "") : movie.byline()).lineLimit(1)
                                    }.font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle()).foregroundStyle(.primary)
                            }.buttonStyle(.plain).accessibilityIdentifier("movie-\(movie.id)")
                        }
                    }.padding(20)
                    if store.filtered.isEmpty { ContentUnavailableView(store.query.list == .continuing ? "No films to continue" : "No films found", systemImage: "film") }
                }.accessibilityIdentifier("film-grid")
                    .id("\(store.query.folder)|\(store.query.subfolder)|\(store.query.list.rawValue)|\(store.query.search)|\(store.query.sort.rawValue)|\(store.query.categories.sorted())|\(store.query.artist)")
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
            List(store.categoryOptions.filter { search.isEmpty || $0.name.localizedStandardContains(search) }, id: \.key) { option in
                Button {
                    if store.query.categories.contains(option.key) { store.query.categories.remove(option.key) } else { store.query.categories.insert(option.key) }
                } label: {
                    HStack {
                        Image(systemName: "checkmark").foregroundStyle(coral).opacity(store.query.categories.contains(option.key) ? 1 : 0)
                        Text(option.name); Spacer(); Text("\(option.count)").foregroundStyle(.secondary).monospacedDigit()
                    }.contentShape(Rectangle())
                }.foregroundStyle(.primary)
            }.listStyle(.plain).searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find a category")
                .navigationTitle("Categories").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { Button("Done") { open = false } }
                    ToolbarItem(placement: .topBarLeading) { Button("Clear") { store.query.categories = [] }.disabled(store.query.categories.isEmpty) }
                }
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
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Group { if let preview { VideoPlayer(player: preview) } else { MobileCover(path: movie.thumbnail) } }.aspectRatio(16/9, contentMode: .fit)
                    HStack {
                        ForEach(0..<3) { index in
                            Button { moment = index; previewRequest = UUID() } label: { Text(timestamp(momentSeconds(movie.duration, index))).frame(maxWidth: .infinity, minHeight: 44).overlay(alignment: .top) { Rectangle().fill(moment == index ? coral : .secondary).frame(height: 2) } }
                                .foregroundStyle(moment == index ? coral : .secondary).accessibilityIdentifier("preview-moment-\(index)")
                        }
                    }.buttonStyle(.plain)
                    Text(movie.displayTitle).font(.title2.bold())
                    Text(movie.facts).font(.subheadline).foregroundStyle(.secondary)
                    if let studio = movie.studio {
                        Button(studio) { store.chooseStudio(studio) }.font(.subheadline).foregroundStyle(coral).frame(minHeight: 44).accessibilityIdentifier("film-studio")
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
                    }.font(.caption)
                    if let description = movie.description, !description.isEmpty { Text(description).font(.body).textSelection(.enabled) }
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
    @State private var showDescription = false
    @State private var showTracks = false
    @FocusState private var playerFocused: Bool
    private func revealControls() { visible = true; reveal = UUID() }
    private var descriptionText: String {
        let text = playback.movie.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? "No description available." : text
    }
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            NativeVideoSurface(player: playback.player).ignoresSafeArea().allowsHitTesting(false)
            // A dedicated layer handles touches across the video and letterboxing.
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
            if visible || playback.error != nil {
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
                    VStack(spacing: 4) {
                        Slider(value: Binding(get: { scrub ?? playback.position }, set: { scrub = $0; reveal = UUID() }), in: 0...max(1, playback.duration), onEditingChanged: { editing in
                            if !editing, let target = scrub { playback.seek(target); scrub = nil }
                        }).accessibilityLabel("Playback position").accessibilityIdentifier("playback-position")
                        HStack(spacing: 18) {
                            Button { playback.toggle(); reveal = UUID() } label: { Image(systemName: playback.paused ? "play.fill" : "pause.fill").frame(width: 44, height: 44) }.accessibilityLabel(playback.paused ? "Play" : "Pause").accessibilityIdentifier("player-toggle")
                            Button { playback.seek(playback.position - 5); reveal = UUID() } label: { Image(systemName: "gobackward.5").frame(width: 44, height: 44) }.accessibilityLabel("Back 5 seconds")
                            Button { playback.seek(playback.position + 5); reveal = UUID() } label: { Image(systemName: "goforward.5").frame(width: 44, height: 44) }.accessibilityLabel("Forward 5 seconds")
                            Text("\(timestamp(Int(playback.position))) / \(timestamp(Int(playback.duration)))").font(.caption.monospacedDigit()).accessibilityIdentifier("playback-time")
                            Spacer()
                            Button { showTracks = true; revealControls() } label: { Image(systemName: "captions.bubble").frame(width: 44, height: 44) }
                                .accessibilityLabel("Audio and subtitles")
                                .popover(isPresented: $showTracks) {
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
                        }.font(.title2).buttonStyle(.plain).frame(minHeight: 44)
                    }.padding(.horizontal, 20).padding(.bottom, 12).background(.black.opacity(0.8))
                }.foregroundStyle(.white)
            }
            if playback.completed, playback.error == nil, let next {
                VStack(spacing: 16) {
                    Text(next.displayTitle).font(.title3.weight(.semibold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2)
                    Button(action: playNext) { Label("Next Part", systemImage: "forward.end.fill").font(.headline).padding(.horizontal, 12).frame(minHeight: 44) }
                        .buttonStyle(.borderedProminent).tint(coral).accessibilityIdentifier("player-next-part")
                }.frame(maxWidth: 420).padding(24).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
            }
        }.statusBarHidden()
            .focusable().focusEffectDisabled().focused($playerFocused)
            .onAppear { playerFocused = true }
            .onContinuousHover { if case .active = $0 { revealControls() } }
            .onChange(of: playback.paused) { _, _ in revealControls() }
            .onChange(of: playback.error) { _, _ in revealControls() }
            .onChange(of: scrub != nil) { _, _ in revealControls() }
            .onChange(of: showDescription) { _, shown in revealControls(); if !shown { playerFocused = true } }
            .onChange(of: showTracks) { _, shown in revealControls(); if !shown { playerFocused = true } }
            .onKeyPress(.leftArrow) {
                guard !showDescription, !showTracks else { return .ignored }
                playback.seek(playback.position - 5); return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !showDescription, !showTracks else { return .ignored }
                playback.seek(playback.position + 5); return .handled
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
