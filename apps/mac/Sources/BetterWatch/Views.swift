import SwiftUI
import AVKit

let accent = Color(red: 0.941, green: 0.745, blue: 0.416)
let ink = Color(red: 0.051, green: 0.051, blue: 0.059)
let sidebarInk = Color(red: 0.078, green: 0.078, blue: 0.086)
let raised = Color(red: 0.094, green: 0.094, blue: 0.106)

struct RootView: View {
    @EnvironmentObject var store: Store
    @State private var categoriesOpen = false
    @State private var categorySearch = ""
    @State private var subfolderOpen = false
    @State private var folderSearch = ""
    @State private var sortOpen = false
    @FocusState private var searchFocused: Bool
    @FocusState private var pickFocused: Bool
    @State private var isFullscreen = false
    @State private var tabsRevealed = false
    @State private var tabsHideTask: Task<Void, Never>?
    @State private var tabEventMonitor: Any?
    @State private var windowSize: CGSize = .zero
    @State private var artistCursor: Int?
    @State private var artistColumns = 1
    @FocusState private var artistsFocused: Bool
    @FocusState private var sidebarFocus: SidebarItem?
    @State private var toolsFrame = CGRect.zero
    @State private var filterSpace: CGFloat = .infinity
    @State private var headerWidth: CGFloat = 0
    @State private var titleWidth: CGFloat = 0
    @State private var filterWidths: [FilterWidth: CGFloat] = [:]
    private var showsTabRow: Bool { !store.playbacks.isEmpty && !(isFullscreen && store.playback != nil) }
    private var content: some View {
        VStack(spacing: 0) {
            if showsTabRow { PlaybackTabBar(store: store, leading: isFullscreen ? 8 : 78).zIndex(2) }
            ZStack {
                NavigationSplitView {
                    sidebar.navigationSplitViewColumnWidth(min: 214, ideal: 224, max: 280)
                        .toolbar(removing: .sidebarToggle)
                        .ignoresSafeArea(.container, edges: .top)
                } detail: {
                    Group {
                        switch store.phase {
                        case .running: library
                        case .starting: sessionState("Connecting…", busy: true)
                        case .stopping: sessionState("Disconnecting…", busy: true)
                        case .stopped: sessionState("Disconnected", busy: false)
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(ink)
                    .ignoresSafeArea(.container, edges: .top)
                }
                .opacity(store.playback == nil ? 1 : 0)
                .disabled(store.playback != nil)
                .accessibilityHidden(store.playback != nil)
                // Keep the surfaces mounted: changing a tab must not destroy its engine or buffers.
                ForEach(store.playbacks) { playback in
                    FilmPlayer(playback:playback,close:store.showLibrary,closeTab:{ store.closePlayback(playback) },retry:{ store.closePlayback(playback); store.play(playback.movie) },next:store.movies.nextPart(of:playback.movie),playNext:{ store.playNextPart(after:playback) })
                        .opacity(store.playback === playback ? 1 : 0)
                        .allowsHitTesting(store.playback === playback)
                        .accessibilityHidden(store.playback !== playback)
                        .zIndex(store.playback === playback ? 1 : 0)
                }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .overlay(alignment: .top) {
            if isFullscreen && store.playback != nil && tabsRevealed {
                PlaybackTabBar(store: store, leading: 8)
                    .onContinuousHover { phase in if case .active = phase { revealTabs() } }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: tabsRevealed)
        .tint(accent)
        .toolbar(.hidden, for: .windowToolbar)
    }
    private var presentedContent: some View {
        content
        .background(GeometryReader { geometry in Color.clear.onAppear { windowSize = geometry.size }.onChange(of: geometry.size) { _, size in windowSize = size } })
        .sheet(item: $store.selected, onDismiss: { NotificationCenter.default.post(name: .init("BetterWatchRestoreFocus"), object: store.picking ? nil : store.lastSelectedID) }) { movie in QuickLook(movie: movie, bounds: windowSize).environmentObject(store).id(movie.id) }
        .alert("Disconnect this Mac?", isPresented: $store.confirmStop) {
            Button("Cancel", role: .cancel) {}
            Button("Disconnect") { Task { _ = await store.stop() } }
        } message: { Text(store.playbacks.isEmpty ? "Other devices stay connected." : "Playback on this Mac will stop. Other devices stay connected.") }
        .alert(alertParts(store.error).0, isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) { Button("OK") { store.error = nil } } message: { Text(alertParts(store.error).1) }
        .alert("Reconnect to the library?", isPresented: $store.confirmReconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Reconnect") { store.reconnect() }
        } message: { Text(store.playbacks.count == 1 ? "The open film tab will close." : "Open film tabs will close.") }
        .alert("Remove macOS metadata files?", isPresented: $store.confirmCleanup) {
            Button("Cancel", role: .cancel) {}
            Button("Remove Metadata Files", role: .destructive) { store.cleanup() }
        } message: { Text("This removes the hidden ._ files macOS leaves on the drive. Your films stay untouched.") }
        .alert("Delete “\(store.deleteCandidate?.displayTitle ?? "film")”?", isPresented: Binding(get: { store.deleteCandidate != nil }, set: { if !$0 { store.deleteCandidate = nil } })) {
            Button("Cancel", role: .cancel) { store.deleteCandidate = nil }
            Button("Delete from Drive", role: .destructive) { if let m = store.deleteCandidate { store.delete(m) }; store.deleteCandidate = nil }
        } message: { Text("This removes the film from the drive. You can’t undo this.") }
        .alert(alertParts(store.notice).0, isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) { Button("OK") { store.notice = nil } } message: { Text(alertParts(store.notice).1) }
    }
    private func alertParts(_ text: String?) -> (String, String) {
        let text = text ?? ""
        guard let range = text.range(of: ". ") ?? text.range(of: "\n") else { return (text.hasSuffix(".") ? String(text.dropLast()) : text, "") }
        return (String(text[..<range.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: ".")), String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines))
    }
    var body: some View {
        presentedContent
        .onReceive(NotificationCenter.default.publisher(for: .init("BetterWatchRestoreFocus"))) { _ in
            if store.picking { if store.canPick { pickFocused = true } else { searchFocused = true } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("BetterWatchSearch"))) { _ in store.showLibrary(); searchFocused = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
            if notification.object as? NSWindow === NSApp.mainWindow { isFullscreen = true; revealTabs() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
            if notification.object as? NSWindow === NSApp.mainWindow { isFullscreen = false; tabsHideTask?.cancel(); tabsRevealed = false }
        }
        .onChange(of: store.playback?.id) { _, _ in if isFullscreen { revealTabs() } }
        .onAppear { installTabEvents() }
        .onDisappear {
            tabsHideTask?.cancel()
            if let tabEventMonitor { NSEvent.removeMonitor(tabEventMonitor); self.tabEventMonitor = nil }
        }
        .task { store.start() }
    }
    private func revealTabs() {
        tabsRevealed = true; tabsHideTask?.cancel()
        tabsHideTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            tabsRevealed = false
        }
    }
    private func installTabEvents() {
        guard tabEventMonitor == nil else { return }
        isFullscreen = NSApp.mainWindow?.styleMask.contains(.fullScreen) == true
        tabEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .mouseMoved, .leftMouseDown]) { event in
            if event.type == .keyDown, store.playback == nil, !store.playbacks.isEmpty, store.selected == nil,
               event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "w" {
                NSSound.beep(); return nil
            }
            guard let window = store.playback?.surface?.window, event.window === window, store.selected == nil else { return event }
            if event.type == .keyDown {
                if event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
                   event.charactersIgnoringModifiers?.lowercased() == "w" {
                    store.closeCurrentPlayback(); return nil
                }
            } else if isFullscreen && event.locationInWindow.y >= window.contentLayoutRect.maxY - 44 {
                revealTabs()
            }
            return event
        }
    }
    private var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SavedList.allCases) { list in
                        SidebarRow(title: list.rawValue, symbol: list.symbol, selected: running && sidebarSelection == .list(list)) { store.chooseList(list) }
                            .focused($sidebarFocus, equals: .list(list))
                    }
                    SidebarRow(title: "Artists", symbol: "person.2", selected: running && sidebarSelection == .artists) { store.showArtists = true }
                        .focused($sidebarFocus, equals: .artists)
                    if !store.folders.isEmpty {
                        Text("Folders").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 8).padding(.top, 16).padding(.bottom, 4)
                        ForEach(store.folders, id: \.self) { folder in
                            SidebarRow(title: folder, symbol: "folder", count: store.folderCounts[folder], selected: running && sidebarSelection == .folder(folder)) { store.chooseFolder(folder) }
                                .focused($sidebarFocus, equals: .folder(folder))
                        }
                    }
                }.padding(.horizontal, 10).padding(.top, isFullscreen ? 10 : showsTabRow ? 14 : 44).padding(.bottom, 8)
                .onKeyPress(.downArrow) { moveSidebar(1); return .handled }
                .onKeyPress(.rightArrow) {
                    guard store.showArtists else { return focusGrid() }
                    sidebarFocus = nil; artistsFocused = true; return .handled
                }
                .onKeyPress(.upArrow) { moveSidebar(-1); return .handled }
            }.scrollBounceBehavior(.basedOnSize).disabled(store.phase != .running).opacity(store.phase == .running ? 1 : 0.6)
            if let storage = store.storage, running { StorageMeter(storage: storage).padding(.horizontal, 18).padding(.top, 12) }
            if store.syncPaused && store.phase == .running {
                Label("Sync paused", systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary).help("Reconnecting to sync lists and progress")
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 8)
            }
            Button { showTools() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                    Text("Tools")
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }.font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(QuietButtonStyle()).fixedSize()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { toolsFrame = $0 }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 14)
        }
        .background(sidebarInk.ignoresSafeArea())
    }
    private func showTools() {
        guard let view = NSApp.keyWindow?.contentView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, group) in store.tools.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for tool in group {
                let item = MenuAction(tool.title, run: tool.run)
                item.isEnabled = tool.enabled
                menu.addItem(item)
            }
        }
        let origin = NSPoint(x: toolsFrame.minX, y: toolsFrame.minY - 4)
        menu.popUp(positioning: nil, at: view.isFlipped ? origin : NSPoint(x: origin.x, y: view.bounds.height - origin.y), in: view)
    }
    private enum SidebarItem: Hashable { case list(SavedList), artists, folder(String) }
    private var running: Bool { store.phase == .running }
    private func focusGrid() -> KeyPress.Result {
        guard let id = store.filtered.first(where: { $0.id == store.lastSelectedID })?.id ?? store.filtered.first?.id else { return .ignored }
        searchFocused = false; sidebarFocus = nil
        NotificationCenter.default.post(name: .init("BetterWatchRestoreFocus"), object: id)
        return .handled
    }
    private var sidebarItems: [SidebarItem] { SavedList.allCases.map(SidebarItem.list) + [.artists] + store.folders.map(SidebarItem.folder) }
    private var sidebarSelection: SidebarItem {
        if store.showArtists || !store.query.artist.isEmpty { return .artists }
        if !store.query.folder.isEmpty { return .folder(store.query.folder) }
        return .list(store.query.list)
    }
    private func moveSidebar(_ step: Int) {
        let items = sidebarItems
        guard let index = items.firstIndex(of: sidebarSelection), items.indices.contains(index + step) else { return }
        let focused = sidebarFocus != nil
        switch items[index + step] {
        case .list(let list): store.chooseList(list)
        case .artists: store.showArtists = true
        case .folder(let folder): store.chooseFolder(folder)
        }
        if focused { sidebarFocus = items[index + step] }
    }
    private var library: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 24).padding(.top, showsTabRow || isFullscreen ? 14 : 18).padding(.bottom, 8)
            if store.showArtists { artistBrowser } else if store.filtering && store.filtered.isEmpty { placeholderGrid } else {
                FilmGrid(movies: store.filtered, resetKey: store.query.search, marks: store.marks, positions: store.positions, continuing: store.query.list == .continuing, open: store.open, play: store.play, toggle: store.toggle, delete: { store.deleteCandidate = $0 }, clear: clearLabel.map { label in (label, clearFilters) }, empty: emptyState, artist: store.query.artist, select: { store.lastSelectedID = $0.id })
                    .id("\(store.query.folder)|\(store.query.subfolder)|\(store.query.list.rawValue)|\(store.query.sort.rawValue)|\(store.query.categories.sorted())|\(store.query.artist)")
            }
        }
    }
    private var listFiltered: Bool { !store.query.folder.isEmpty && store.query.list != .all }
    private var placeholderGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), spacing: 18)], alignment: .leading, spacing: 16) {
            ForEach(0..<15, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 10) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.06)).aspectRatio(16/9, contentMode: .fit)
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.white.opacity(0.06)).frame(width: 120, height: 10)
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(Color.white.opacity(0.04)).frame(width: 84, height: 8)
                }
            }
        }.padding(.horizontal, 24).padding(.top, 18).frame(maxHeight: .infinity, alignment: .top).clipped().accessibilityHidden(true)
    }
    private var clearLabel: String? {
        let filtered = !store.query.categories.isEmpty || !store.query.subfolder.isEmpty || listFiltered
        if !store.query.search.isEmpty { return filtered ? "Clear Filters" : "Clear Search" }
        return filtered ? "Clear Filters" : nil
    }
    private var emptyState: (String, String) {
        if clearLabel != nil { return store.query.search.isEmpty || clearLabel == "Clear Filters" ? ("No matching films", "line.3.horizontal.decrease.circle") : ("No matching films", "magnifyingglass") }
        if !store.query.artist.isEmpty && store.query.list == .all { return ("No films by \(store.query.artist)", "person.2") }
        switch store.query.list {
        case .all: return store.query.folder.isEmpty ? ("No films yet", "film") : ("No films in \(store.query.folder)", "folder")
        case .continuing: return ("No films in progress", "play.circle")
        case .favorite: return ("No favorites yet", "heart")
        case .watchLater: return ("No films in Watch Later", "clock")
        case .unwatched: return ("No unwatched films", "circle")
        case .watched: return ("No watched films yet", "checkmark.circle")
        }
    }
    private func clearFilters() { store.query.search = ""; store.query.categories = []; store.query.subfolder = ""; if listFiltered { store.query.list = .all } }
    private var artistView: Bool { !store.showArtists && !store.query.artist.isEmpty }
    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                if artistView {
                    Button { store.backToArtists() } label: { Image(systemName: "chevron.left").font(.system(size: 15, weight: .semibold)).frame(width: 28, height: 28).contentShape(Rectangle()) }
                        .buttonStyle(QuietButtonStyle()).keyboardShortcut("[", modifiers: .command).help("Back to Artists (⌘[)").padding(.leading, -9)
                    ArtistPortrait(name: store.query.artist, path: store.artistPhotos[store.query.artist], initialsSize: 13).frame(width: 34, height: 34).clipShape(Circle())
                }
                titleRow
                    .background(alignment: .leading) { titleRow.fixedSize().hidden().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 } }
                Spacer(minLength: 12)
                if oneRow { filterRow(.full, spacer: false) }
                if store.showArtists { artistSearch }
                if !store.showArtists {
                    Button { store.pick() } label: { FilterLabel(title: "Pick for Me", symbol: "shuffle") }
                        .buttonStyle(QuietButtonStyle()).fixedSize().disabled(!store.canPick).focused($pickFocused).help(store.canPick ? "Preview a random unwatched film" : "No unwatched films here")
                }
            }.frame(height: 36)
            if !store.showArtists && !oneRow {
                filters
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { headerWidth = $0 }
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(FilterWidth.allCases, id: \.self) { tier in
                    filterRow(tier, measuring: true).fixedSize()
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { filterWidths[tier] = $0 }
                }
            }.hidden().disabled(true).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
    private var titleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(store.showArtists ? "Artists" : store.heading).font(.system(size: 26, weight: .bold)).lineLimit(1).truncationMode(.tail)
            if showsCount { Text(countText).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize() }
            if store.scanning { Label("Scanning library…", systemImage: "folder.badge.gearshape").font(.callout).foregroundStyle(.secondary).lineLimit(1).fixedSize() }
        }
    }
    private var artistSearch: some View {
                HStack(spacing: 8) {
                    SearchField(prompt: "Search artists", text: $store.artistSearch, focus: $searchFocused).frame(width: 280)
                        .onKeyPress(.downArrow) {
                            let visible = store.artistIndex.visible(store.artistSearch)
                            guard !visible.isEmpty else { return .ignored }
                            artistCursor = artistCursor ?? visible.firstIndex(of: store.lastArtist) ?? 0
                            searchFocused = false; artistsFocused = true; return .handled
                        }
                    if !store.query.folder.isEmpty {
                        Button { store.query.folder = ""; store.query.subfolder = "" } label: { FilterLabel(title: store.query.folder, symbol: "folder.fill", active: true, clear: true) }
                            .buttonStyle(QuietButtonStyle()).help("Show artists from all folders")
                    }
                }
    }
    private var oneRow: Bool { !store.showArtists && headerWidth - titleWidth - (artistView ? 90 : 0) - 150 >= (filterWidths[.full] ?? .infinity) + 110 }
    private var showsCount: Bool { store.showArtists ? !store.artistIndex.visible(store.artistSearch).isEmpty : !store.filtered.isEmpty }
    private var countText: String {
        let count = store.showArtists ? store.artistIndex.visible(store.artistSearch).count : store.filtered.count
        return "\(count) \(store.showArtists ? (count == 1 ? "artist" : "artists") : (count == 1 ? "film" : "films"))"
    }
    private enum FilterWidth: CaseIterable { case full, short, active, icons }
    private var filterTier: FilterWidth { FilterWidth.allCases.first { (filterWidths[$0] ?? .infinity) <= filterSpace } ?? .icons }
    private var filters: some View {
        filterRow(filterTier)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { filterSpace = $0 }
    }
    private func filterRow(_ width: FilterWidth, measuring: Bool = false, spacer: Bool = true) -> some View {
        let prompt = width != .full ? "Search" : artistView ? "Search films by \(store.query.artist)" : "Search films, artists, categories"
        let subfolder = store.query.subfolder.isEmpty ? "" : FolderBrowser.leaf(store.query.subfolder, titles: store.folderTitles)
        let categories = store.query.categories.isEmpty ? "" : FilmQuery.categoryLabel(store.query.categories, options: store.categoryOptions)
        func title(_ value: String, all: String, short: String) -> String {
            switch width {
            case .full: value.isEmpty ? all : value
            case .short: value.isEmpty ? short : value
            case .active: value
            case .icons: ""
            }
        }
        let labeled = width == .full || width == .short
        return HStack(spacing: 8) {
            let searchWidth: CGFloat = width == .full ? 250 : width == .icons ? 130 : 160
            if measuring { Color.clear.frame(width: searchWidth, height: 28) } else {
            SearchField(prompt: prompt, text: $store.query.search, focus: $searchFocused).frame(minWidth: spacer ? searchWidth : 280, idealWidth: spacer ? 130 : 280, maxWidth: spacer ? 360 : 280)
                .onKeyPress(.downArrow) { focusGrid() }
                .onKeyPress(.escape) { focusGrid() }
            }
            if !store.query.folder.isEmpty {
                Button { subfolderOpen.toggle() } label: {
                    FilterLabel(title: title(subfolder, all: "All Subfolders", short: "Subfolders"), symbol: labeled ? nil : subfolder.isEmpty ? "folder" : "folder.fill", active: !subfolder.isEmpty, menu: true, maxWidth: 200)
                }.buttonStyle(QuietButtonStyle()).help(subfolder.isEmpty ? "Filter by subfolder" : "Subfolder: \(subfolder)").popover(isPresented: measuring ? .constant(false) : $subfolderOpen, arrowEdge: .bottom) { subfolderPicker.presentationBackground(raised) }.onChange(of: subfolderOpen) { _, open in if !open { folderSearch = "" } }
            }
            Button { categoriesOpen.toggle() } label: {
                FilterLabel(title: title(categories, all: "All Categories", short: "Categories"), symbol: labeled ? nil : categories.isEmpty ? "tag" : "tag.fill", active: !categories.isEmpty, menu: true, maxWidth: 200)
            }.buttonStyle(QuietButtonStyle()).help(categories.isEmpty ? "Filter by category" : store.query.categories.count == 1 ? "Category: \(categories)" : "Categories: \(categories)").popover(isPresented: measuring ? .constant(false) : $categoriesOpen, arrowEdge: .bottom) { categoryPicker.presentationBackground(raised) }.onChange(of: categoriesOpen) { _, open in if !open { categorySearch = "" } }
            Button { sortOpen.toggle() } label: { FilterLabel(title: width == .icons ? "" : store.query.sort.rawValue, symbol: "arrow.up.arrow.down", menu: true) }
                .buttonStyle(QuietButtonStyle()).help("Sort: \(store.query.sort.rawValue)").popover(isPresented: measuring ? .constant(false) : $sortOpen, arrowEdge: .bottom) { sortPicker.presentationBackground(raised) }
            if listFiltered {
                Button { store.query.list = .all } label: { FilterLabel(title: width == .icons ? "" : store.query.list.rawValue, symbol: store.query.list.symbol + ".fill", active: true, clear: true) }
                    .buttonStyle(QuietButtonStyle()).help("Clear \(store.query.list.rawValue) filter")
            }
            if artistView && !store.query.folder.isEmpty {
                Button { store.query.folder = ""; store.query.subfolder = "" } label: { FilterLabel(title: width == .icons ? "" : store.query.folder, symbol: "folder.fill", active: true, clear: true) }
                    .buttonStyle(QuietButtonStyle()).help("Show films from all folders")
            }
            if spacer { Spacer(minLength: 0) }
        }
    }
    private var sortPicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Sort.available(for: store.filtered, keeping: store.query.sort)) { sort in
                Button { store.query.sort = sort; sortOpen = false } label: {
                    HStack(spacing: 8) { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).frame(width: 14).opacity(store.query.sort == sort ? 1 : 0); Text(sort.rawValue); Spacer() }
                        .foregroundStyle(store.query.sort == sort ? accent : .primary)
                        .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
                }.buttonStyle(QuietButtonStyle())
            }
        }.padding(8).frame(width: 220)
    }
    private var categoryPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            SearchField(prompt: "Search categories", text: $categorySearch)
            HStack { Text("Categories").font(.headline); Spacer(); Button { store.query.categories = [] } label: { FilterLabel(title: "Clear") }.buttonStyle(QuietButtonStyle()).disabled(store.query.categories.isEmpty) }
            FittedScrollView(maxHeight: 300) {
                VStack(alignment: .leading, spacing: 2) {
                    let options = store.categoryOptions.filter { categorySearch.isEmpty || $0.name.localizedStandardContains(categorySearch) }
                    if options.isEmpty { Text(categorySearch.isEmpty ? "No categories" : "No matching categories").foregroundStyle(.secondary).padding(8) }
                    ForEach(options, id: \.key) { option in
                        let on = store.query.categories.contains(option.key)
                        Button { if on { store.query.categories.remove(option.key) } else { store.query.categories.insert(option.key) } } label: {
                            PickerRow(title: option.name, count: option.count, selected: on, multiple: true)
                        }.buttonStyle(QuietButtonStyle()).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }.padding(14).frame(width: 300)
    }
    private var subfolderPicker: some View {
        let root = store.query.folder, current = store.query.subfolder
        let level = FolderBrowser.level(current, root: root, in: store.folderScope)
        let options = folderSearch.isEmpty ? FolderBrowser.children(of: level, root: root, in: store.folderScope, titles: store.folderTitles) : FolderBrowser.matching(folderSearch, under: root, in: store.folderScope, titles: store.folderTitles)
        let showsAll = folderSearch.isEmpty && level != root
        let check = showsAll && level == current || options.contains { $0.path == current }
        return VStack(alignment: .leading, spacing: 10) {
            SearchField(prompt: "Search subfolders", text: $folderSearch)
            HStack {
                if folderSearch.isEmpty && level != root {
                    Button { store.query.subfolder = FolderBrowser.parent(of: level, root: root) } label: {
                        Label(FolderBrowser.backLabel(level, root: root, titles: store.folderTitles), systemImage: "chevron.left").font(.headline).lineLimit(1).padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(QuietButtonStyle())
                } else { Text("Subfolders").font(.headline) }
                Spacer()
                Button { store.query.subfolder = ""; folderSearch = ""; subfolderOpen = false } label: { FilterLabel(title: "Clear") }.buttonStyle(QuietButtonStyle()).disabled(current.isEmpty)
            }
            FittedScrollView(maxHeight: 340) {
                VStack(alignment: .leading, spacing: 2) {
                    if showsAll {
                        Button { store.query.subfolder = level; subfolderOpen = false } label: {
                            PickerRow(title: "All in \(FolderBrowser.leaf(level, titles: store.folderTitles))", count: FolderBrowser.count(in: level, movies: store.folderScope), selected: level == current, check: check)
                        }.buttonStyle(QuietButtonStyle())
                    }
                    ForEach(options) { option in
                        Button {
                            store.query.subfolder = option.path; folderSearch = ""
                            if !option.nested { subfolderOpen = false }
                        } label: {
                            PickerRow(title: option.name, count: option.count, selected: option.path == current, nested: option.nested, check: check)
                        }.buttonStyle(QuietButtonStyle())
                    }
                    if options.isEmpty { Text(folderSearch.isEmpty ? "No subfolders" : "No matching subfolders").foregroundStyle(.secondary).padding(8) }
                }
            }
        }.padding(14).frame(width: 330)
    }
    private var artistBrowser: some View {
        let visible = store.artistIndex.visible(store.artistSearch)
        return Group {
            if visible.isEmpty {
                ContentUnavailableView {
                    Label(store.artistSearch.isEmpty ? "No artists yet" : "No matching artists", systemImage: store.artistSearch.isEmpty ? "person.2" : "magnifyingglass")
                } actions: {
                    if !store.artistSearch.isEmpty { Button { store.artistSearch = "" } label: { FilterLabel(title: "Clear Search") }.buttonStyle(QuietButtonStyle()) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 60)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 168), spacing: 18)], alignment: .leading, spacing: 20) {
                            ForEach(Array(visible.enumerated()), id: \.element) { index, artist in
                                ArtistTile(name: artist, path: store.artistPhotos[artist], films: store.artistIndex.counts[artist, default: 0], highlighted: artistsFocused && artistCursor == index) { store.chooseArtist(artist) }.id(artist)
                            }
                        }.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 24)
                    }
                    .mask(VStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8); Color.black })
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { artistColumns = max(1, Int(($0 - 48 + 18) / (128 + 18))) }
                    .keyFocus($artistsFocused)
                    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .space]) { press in
                        let current = artistCursor ?? visible.firstIndex(of: store.lastArtist) ?? 0
                        if press.key == .return || press.key == .space { if visible.indices.contains(current) { store.chooseArtist(visible[current]) }; return .handled }
                        let step = press.key == .leftArrow ? -1 : press.key == .rightArrow ? 1 : press.key == .upArrow ? -artistColumns : artistColumns
                        let lastRow = (visible.count - 1) / artistColumns
                        let target = press.key == .downArrow && current / artistColumns < lastRow ? min(current + step, visible.count - 1) : current + step
                        if artistCursor == nil { artistCursor = current } else if visible.indices.contains(target) { artistCursor = target }
                        if let cursor = artistCursor { proxy.scrollTo(visible[cursor]) }
                        return .handled
                    }
                    .onChange(of: store.artistSearch) { _, _ in artistCursor = nil }
                    .onAppear { artistCursor = visible.firstIndex(of: store.lastArtist); proxy.scrollTo(store.lastArtist, anchor: .center); if artistCursor != nil { artistsFocused = true } }
                }
            }
        }
    }
    private func sessionState(_ title: String, busy: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "externaldrive").font(.system(size: 40, weight: .light)).foregroundStyle(.secondary).frame(height: 48)
            Text(title).font(.title2.bold())
            ZStack {
                if busy { ProgressView().controlSize(.small) }
                else { Button("Connect to Library") { store.start() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction) }
            }.frame(height: 36).padding(.top, 6)
        }.padding(32)
    }
}

struct PlaybackTabBar: View {
    @MainActor static var focusedControls = 0
    @ObservedObject var store: Store
    var leading: CGFloat = 0
    var body: some View {
        bar.environment(\.controlFocus) { Self.focusedControls = max(0, Self.focusedControls + ($0 ? 1 : -1)) }
    }
    private var bar: some View {
        HStack(spacing: 0) {
            TabCell(selected: store.playback == nil) {
                Button(action: store.showLibrary) {
                    Label("Library", systemImage: "books.vertical").padding(.horizontal, 12).frame(height: 30).contentShape(Rectangle())
                }.buttonStyle(QuietButtonStyle(radius: 0)).help("Library (⌘0)")
            }
            ForEach(Array(store.playbacks.enumerated()), id: \.element.id) { index, playback in
                Color.clear.frame(width: 4)
                PlaybackTab(playback: playback, selected: store.playback === playback, number: index + 1,
                            select: { store.selectPlayback(playback) }, close: { store.closePlayback(playback) })
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, leading)
        .buttonStyle(.plain).font(.system(size: 12)).frame(height: 30)
        .background(Color(red: 0.035, green: 0.035, blue: 0.039))
        .overlay(alignment: .bottom) { Color.white.opacity(0.06).frame(height: 1) }
    }
}

private struct TabCell<Content: View>: View {
    let selected: Bool
    @ViewBuilder let content: Content
    @State private var hovering = false
    var body: some View {
        content
            .foregroundStyle(selected ? .primary : .secondary)
            .background(selected ? sidebarInk : hovering ? Color.white.opacity(0.04) : .clear)
            .overlay(alignment: .bottom) { if selected { accent.frame(height: 2) } }
            .onHover { hovering = $0 }
    }
}

private struct PlaybackTab: View {
    @ObservedObject var playback: Playback
    let selected: Bool
    let number: Int
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false
    private var status: some View {
        Image(systemName: playback.error != nil ? "exclamationmark.triangle.fill" : playback.muted || playback.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: 10)).foregroundStyle(playback.error != nil ? Color.orange : selected ? accent : .secondary).opacity(playback.error != nil || (playback.loaded && !playback.paused && !playback.ended) ? 1 : 0)
    }
    var body: some View {
        TabCell(selected: selected) {
            HStack(spacing: 0) {
                Button(action: select) {
                    HStack(spacing: 7) {
                        Cover(path: playback.movie.thumbnail).frame(width: 28, height: 16).clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous)).opacity(selected ? 1 : 0.7)
                        Text(playback.movie.displayTitle).fontWeight(selected ? .semibold : .regular).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 0)
                        status.frame(width: 12)
                    }.padding(.leading, 10).frame(minHeight: 30).contentShape(Rectangle())
                }
                .buttonStyle(QuietButtonStyle(radius: 0)).help("\(playback.movie.displayTitle) (⌘\(number))")
                .accessibilityLabel("Select \(playback.movie.displayTitle)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 24, height: 24).contentShape(Rectangle())
                }.buttonStyle(QuietButtonStyle(circle: true)).frame(width: 30, height: 30).opacity(selected || hovering ? 1 : 0.7).help(selected ? "Close \(playback.movie.displayTitle) (⌘W)" : "Close \(playback.movie.displayTitle)").accessibilityLabel("Close \(playback.movie.displayTitle)")
            }
        }.frame(minWidth: 130, idealWidth: 210, maxWidth: 236).onHover { hovering = $0 }
        .contextMenu { Button("Close Tab", action: close) }
    }
}

struct Cover: View {
    let path: String?
    @State private var image: NSImage?
    @State private var failed = false
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.white.opacity(0.045)
                if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: geometry.size.width, height: geometry.size.height).clipped() }
                else { Image(systemName: failed ? "photo.badge.exclamationmark" : "film").foregroundStyle(.tertiary).font(.title2) }
            }
        }.aspectRatio(16/9, contentMode: .fit)
        .task(id: path) {
            guard let path else { return }
            do { let result = try await Covers.shared.image(path); try Task.checkCancellation(); image = result }
            catch { if !Task.isCancelled { failed = true } }
        }
        .onDisappear { image = nil }
    }
}
struct QuickLook: View {
    let movie: Movie
    let bounds: CGSize
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) var dismiss
    @StateObject private var preview = Preview()
    @AppStorage("previewVolume") private var volume: Double = 0.4
    @AppStorage("previewUnmutedVolume") private var unmutedVolume: Double = 0.4
    @FocusState private var previewFocused: Bool
    @State private var detailsHeight: CGFloat = 0
    private var width: CGFloat { max(640, min(1080, (bounds.width > 0 ? bounds.width : 1200) - 64)) }
    private var previewWidth: CGFloat { ((width - 48 - 24) * 0.57).rounded() }
    private var maxHeight: CGFloat { max(400, (bounds.height > 0 ? bounds.height : 800) - 56) }
    private var resumeAt: Double { ResumePosition.validStart(store.positions[movie.id]) }
    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            previewColumn
            ScrollView {
                details.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
            }.scrollBounceBehavior(.basedOnSize)
        }
        .padding(24)
        .frame(width: width, height: min(maxHeight, max(previewWidth * 9 / 16 + 48, detailsHeight) + 48))
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).frame(width: 28, height: 28).background(Circle().fill(Color.white.opacity(0.08))).contentShape(Circle()) }
                .buttonStyle(QuietButtonStyle(circle: true)).keyboardShortcut(.cancelAction).help("Close (Esc)").padding(.top, 20).padding(.trailing, 18)
        }
        .background { ZStack { raised; Backdrop(path: movie.thumbnail) } }.preferredColorScheme(.dark).tint(accent)
        .keyFocus($previewFocused)
        .task { previewFocused = true; preview.volume = Float(volume); preview.load(movie, moment: 0) }
        .onDisappear { preview.stop() }
        .onChange(of: volume) { _, v in preview.volume = Float(v); preview.player?.volume = Float(v) }
        .onKeyPress("m") { if volume == 0 { volume = unmutedVolume } else { unmutedVolume = volume; volume = 0 }; return .handled }
        .onKeyPress(.leftArrow) { preview.load(movie, moment: preview.moment - 1); return .handled }
        .onKeyPress(.rightArrow) { preview.load(movie, moment: preview.moment + 1); return .handled }
        .onKeyPress(.space) { preview.toggle(); return .handled }
        .onKeyPress("r") { guard store.picking, store.canPick else { return .ignored }; store.pick(); return .handled }
    }
    private var previewColumn: some View {
            VStack(spacing: 10) {
                ZStack {
                    Cover(path: movie.thumbnail)
                    if let player = preview.player { NativePlayer(player: player).opacity(preview.loading ? 0 : 1) }
                    if preview.loading { ProgressView().controlSize(.regular).padding(12).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous)) }
                    if let error = preview.error {
                        VStack(spacing: 10) { Text(error).multilineTextAlignment(.center); Button("Try Again") { preview.load(movie, moment: preview.moment) }.buttonStyle(PrimaryButtonStyle()) }
                            .padding(16).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                .aspectRatio(16/9, contentMode: .fit).background(Color.black).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .animation(.easeOut(duration: 0.2), value: preview.loading)
                HStack(spacing: 12) {
                    Button { preview.toggle() } label: {
                        Image(systemName: preview.ended ? "arrow.counterclockwise" : preview.playing && !preview.loading ? "pause.fill" : "play.fill").font(.system(size: 14, weight: .semibold)).frame(width: 32, height: 32).contentShape(Rectangle())
                    }.buttonStyle(QuietButtonStyle()).disabled(preview.player == nil || preview.loading).padding(.leading, -7).help(preview.ended ? "Replay (Space)" : preview.playing ? "Pause (Space)" : "Play (Space)")
                    if let duration = movie.duration, duration > 0 {
                        MomentLine(duration: duration, active: preview.moment) { preview.load(movie, moment: $0) }
                    } else { Spacer(minLength: 0) }
                    HStack(spacing: 6) {
                        Button { if volume == 0 { volume = unmutedVolume } else { unmutedVolume = volume; volume = 0 } } label: { Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 12)).frame(width: 32, height: 32).contentShape(Rectangle()) }
                            .buttonStyle(QuietButtonStyle()).foregroundStyle(.secondary).help(volume == 0 ? "Unmute (M)" : "Mute (M)")
                        Slider(value: $volume, in: 0...1).frame(width: 80).controlSize(.small)
                    }
                }
            }.frame(width: previewWidth)
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(movie.displayTitle).font(.system(size: 26, weight: .bold)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.trailing, 30)
                Text([movie.facts, movie.hasEnglishSub == true ? "English subtitles" : ""].filter { !$0.isEmpty }.joined(separator: ", ")).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                Button { preview.stop(); store.play(movie) } label: { Label(resumeAt > 0 ? "Resume from " + timestamp(Int(resumeAt)) : "Play", systemImage: "play.fill") }
                    .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                if store.picking {
                    Button { store.pick() } label: { FilterLabel(title: "Pick Again", symbol: "shuffle", height: 36) }
                        .buttonStyle(QuietButtonStyle(radius: 8)).disabled(!store.canPick).help("Preview another random unwatched film (R)")
                } else if resumeAt > 0, let position = store.positions[movie.id] {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(position.remaining).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                        Capsule().fill(Color.white.opacity(0.18)).frame(width: 96, height: 3)
                            .overlay(alignment: .leading) { Capsule().fill(accent).frame(width: max(4, 96 * position.fraction), height: 3) }
                    }.accessibilityElement(children: .combine)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { marks(compact: false) }
                HStack(spacing: 4) { marks(compact: true) }
            }.padding(.leading, -8)
            if let description = movie.description, !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(description).font(.system(size: 13)).lineSpacing(4).foregroundStyle(.primary.opacity(0.88)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 8) {
                if let next = store.movies.nextPart(of: movie) {
                    GridRow { label("Next part"); LinkButton(title: next.displayTitle, help: "Show \(next.displayTitle)") { store.open(next) } }
                }
                if let cast = movie.artists, !cast.isEmpty {
                    GridRow {
                        label("Artists")
                        TagLayout(spacing: 0, lineSpacing: 4) {
                            ForEach(Array(cast.enumerated()), id: \.offset) { index, name in
                                HStack(spacing: 6) {
                                    ArtistPortrait(name: name, path: store.artistPhotos[name], initialsSize: 8).frame(width: 20, height: 20).clipShape(Circle()).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                                    HStack(spacing: 0) {
                                        LinkButton(title: name, help: "Show films by \(name)") { store.chooseCast(name) }
                                        if index < cast.count - 1 { Text(", ").foregroundStyle(.secondary) }
                                    }
                                }.padding(.trailing, index < cast.count - 1 ? 6 : 0)
                            }
                        }
                    }
                }
                if !movie.location(in: store.query.folder).isEmpty {
                    GridRow {
                        label("Folder")
                        LinkButton(title: FolderBrowser.display(store.folderHome(of: movie), from: store.query.folder, titles: store.folderTitles), help: "Show films in \(FolderBrowser.leaf(store.folderHome(of: movie), titles: store.folderTitles))") { store.showFolder(of: movie) }
                    }
                }
                if let studio = movie.studio {
                    GridRow { label("Studio"); LinkButton(title: studio, help: "Show films from \(studio)") { store.chooseStudio(studio) } }
                }
                if let tags = movie.categories, !tags.isEmpty {
                    GridRow { label("Categories"); links(tags, help: { "Filter by \($0)" }) { store.chooseCategory($0) } }
                }
                if let date = movie.releaseDate {
                    GridRow { label("Released"); Text((try? Date(date, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()))?.formatted(date: .long, time: .omitted) ?? date) }
                }
            }.font(.system(size: 13))
            DisclosureGroup("File Info") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(movie.relativePath).textSelection(.enabled)
                    Text(ByteCountFormatter.string(fromByteCount: Int64(movie.size), countStyle: .file))
                }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }.font(.callout).foregroundStyle(.secondary)
        }
    }
    private func label(_ text: String) -> some View { Text(text).foregroundStyle(.secondary).gridColumnAlignment(.leading) }
    private func metaRow<Content: View>(_ symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
            content()
        }
    }
    private func links(_ names: [String], help: @escaping (String) -> String, action: @escaping (String) -> Void) -> some View {
        TagLayout(spacing: 0, lineSpacing: 2) {
            ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                HStack(spacing: 0) {
                    LinkButton(title: name, help: help(name)) { action(name) }
                    if index < names.count - 1 { Text(", ").foregroundStyle(.secondary) }
                }
            }
        }
    }
    @ViewBuilder private func marks(compact: Bool) -> some View {
        markButton("Favorite", "heart", \.favorite, compact: compact)
        markButton("Watch Later", "clock", \.watchLater, compact: compact)
        markButton("Watched", "checkmark.circle", \.watched, compact: compact)
    }
    private func markButton(_ label: String, _ symbol: String, _ key: WritableKeyPath<Mark, Bool>, compact: Bool) -> some View {
        let active = (store.marks[movie.id] ?? Mark())[keyPath: key]
        return Button { store.toggle(movie, key) } label: {
            HStack(spacing: 6) { Image(systemName: active ? symbol + ".fill" : symbol).font(.system(size: 13, weight: .medium)); if !compact { Text(label) } }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(active ? accent : .primary)
                .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
        }
            .buttonStyle(QuietButtonStyle()).help(Mark.actionTitle(key, active: active) + " (\(Mark.shortcutHint(key)))").accessibilityAddTraits(active ? .isSelected : [])
    }
}
struct NativePlayer: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context:Context) -> AVPlayerView { let v = AVPlayerView(); v.controlsStyle = .none; v.allowsVideoFrameAnalysis = false; v.videoGravity = .resizeAspect; v.player = player; return v }
    func updateNSView(_ v:AVPlayerView,context:Context) { v.player = player }
    static func dismantleNSView(_ v:AVPlayerView,coordinator:()) { v.player = nil }
}
struct TagLayout: Layout {
    let spacing:CGFloat
    var lineSpacing:CGFloat = 0
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) -> CGSize { arrange(proposal.width ?? 300,subviews).0 }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()) { let points = arrange(bounds.width,subviews).1; for (i,s) in subviews.enumerated() { s.place(at:CGPoint(x:bounds.minX+points[i].x,y:bounds.minY+points[i].y),proposal:.unspecified) } }
    private func arrange(_ width:CGFloat,_ subviews:Subviews) -> (CGSize,[CGPoint]) {
        var x:CGFloat=0,y:CGFloat=0,row:CGFloat=0;var points:[CGPoint]=[]
        for view in subviews { let s=view.sizeThatFits(.unspecified);if x>0 && x+s.width>width { x=0;y+=row+lineSpacing;row=0 }; points.append(CGPoint(x:x,y:y));x+=s.width+spacing;row=max(row,s.height) }
        return (CGSize(width:width,height:y+row),points)
    }
}

struct ArtistPortrait: View {
    let name: String
    let path: String?
    var initialsSize: CGFloat = 30
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            Color(hue: Double(name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360, saturation: 0.28, brightness: 0.36)
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            else { Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()).font(.system(size: initialsSize, weight: .semibold)).foregroundStyle(.white.opacity(0.8)) }
        }
        .task(id: path) {
            image = nil
            guard let path else { return }
            image = try? await Portraits.shared.image(path)
        }
    }
}
struct ArtistTile: View {
    let name: String
    let path: String?
    let films: Int
    var highlighted = false
    let open: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                ArtistPortrait(name: name, path: path).aspectRatio(1, contentMode: .fit).clipShape(Circle()).drawingGroup()
                    .overlay { Circle().strokeBorder(Color.white.opacity(hovering ? 0.3 : 0.06), lineWidth: 1) }
                    .overlay { if highlighted { Circle().strokeBorder(accent, lineWidth: 2).padding(-5) } }
                    .shadow(color: .black.opacity(hovering ? 0.55 : 0), radius: 14, y: 12)
                    .scaleEffect(hovering && !reduceMotion ? 1.03 : 1).animation(.easeOut(duration: 0.14), value: hovering)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(highlighted ? accent : .primary).lineLimit(1)
                    Text(films == 1 ? "1 film" : "\(films) films").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                }
            }.contentShape(Rectangle())
        }.buttonStyle(ArtistTileStyle()).focusable(false).onHover { hovering = $0 }.help("Show films by \(name)")
    }
}

private struct ArtistTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.8 : 1) }
}

struct PickerRow: View {
    let title: String
    let count: Int
    let selected: Bool
    var multiple = false
    var nested = false
    var check = true
    var body: some View {
        HStack(spacing: 8) {
            if check {
                Image(systemName: multiple ? (selected ? "checkmark.square.fill" : "square") : "checkmark").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(selected ? accent : .secondary).opacity(multiple || selected ? 1 : 0).frame(width: 14)
            }
            Text(title).lineLimit(1).foregroundStyle(selected ? accent : .primary)
            Spacer(minLength: 8)
            Text("\(count)").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).opacity(nested ? 1 : 0)
        }.padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    var count: Int? = nil
    let selected: Bool
    let action: () -> Void
    var body: some View {
        if selected { row } else { row.focusable(false) }
    }
    private var row: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: selected ? symbol + ".fill" : symbol).frame(width: 18).foregroundStyle(selected ? accent : .secondary)
                Text(title).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                Spacer(minLength: 4)
                if let count { Text("\(count)").font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit() }
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(selected ? accent.opacity(0.15) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(radius: 6))
        .foregroundStyle(selected ? accent : .primary)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct FilterLabel: View {
    let title: String
    var symbol: String? = nil
    var active = false
    var menu = false
    var clear = false
    var maxWidth: CGFloat? = nil
    var height: CGFloat = 28
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)) }
            if !title.isEmpty { CappedWidth(cap: maxWidth ?? .infinity) { Text(title).lineLimit(1).truncationMode(.tail) } }
            if clear { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
            if menu { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(active ? accent : .secondary) }
        }
        .font(.system(size: 13))
        .foregroundStyle(active ? accent : .primary)
        .padding(.horizontal, 10).frame(height: height)
        .background(RoundedRectangle(cornerRadius: height > 30 ? 8 : 7, style: .continuous).fill(active ? accent.opacity(0.15) : menu ? Color.clear : Color.white.opacity(0.08)))
        .contentShape(Rectangle())
    }
}

struct QuietButtonStyle: PrimitiveButtonStyle {
    let radius: CGFloat
    init(circle: Bool = false, radius: CGFloat = 7) { self.radius = circle ? 100 : radius }
    func makeBody(configuration: Configuration) -> some View { FocusTracked(configuration: configuration) { Style(radius: radius, focused: $0) } }
    private struct Style: ButtonStyle {
        let radius: CGFloat
        let focused: Bool
        func makeBody(configuration: Configuration) -> some View { QuietButton(configuration: configuration, radius: radius, focused: focused) }
    }
    private struct QuietButton: View {
        let configuration: ButtonStyleConfiguration
        let radius: CGFloat
        let focused: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            configuration.label
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(configuration.isPressed ? 0.16 : hovering && enabled ? 0.1 : 0)).allowsHitTesting(false))
                .overlay { if focused { RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(accent, lineWidth: 1.5).allowsHitTesting(false) } }
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovering = $0 }
        }
    }
}

struct PrimaryButtonStyle: PrimitiveButtonStyle {
    init() {}
    func makeBody(configuration: Configuration) -> some View { FocusTracked(configuration: configuration) { Style(focused: $0) } }
    private struct Style: ButtonStyle {
        let focused: Bool
        func makeBody(configuration: Configuration) -> some View { PrimaryButton(configuration: configuration, focused: focused) }
    }
    private struct PrimaryButton: View {
        let configuration: ButtonStyleConfiguration
        let focused: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false
        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.black)
                .padding(.horizontal, 18).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(configuration.isPressed ? 0.75 : hovering && enabled ? 0.88 : 1)))
                .overlay { if focused { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(accent, lineWidth: 1.5).padding(-3).allowsHitTesting(false) } }
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

struct SearchField: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding? = nil
    @FocusState private var ownFocus: Bool
    @Environment(\.controlActiveState) private var activeState
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            field
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 28, height: 28).contentShape(Rectangle()) }.buttonStyle(QuietButtonStyle(circle: true)).help("Clear search").padding(.trailing, -8)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.07)))
        .overlay { if isFocused && activeState != .inactive { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(accent, lineWidth: 1.5) } }
        .contentShape(Rectangle())
        .onTapGesture { if let focus { focus.wrappedValue = true } else { ownFocus = true } }
    }
    private var isFocused: Bool { focus?.wrappedValue ?? ownFocus }
    @ViewBuilder private var field: some View {
        let base = TextField("", text: $text).textFieldStyle(.plain).focusEffectDisabled()
            .onKeyPress(.escape) { guard !text.isEmpty else { return .ignored }; text = ""; return .handled }
            .overlay(alignment: .leading) { if text.isEmpty { Text(prompt).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1).truncationMode(.tail).allowsHitTesting(false) } }
        if let focus { base.focused(focus) } else { base.focused($ownFocus) }
    }
}

struct LinkButton: View {
    let title: String
    var help: String? = nil
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) { Text(title).underline(true, color: hovering ? accent : Color.white.opacity(0.28)).foregroundStyle(hovering ? accent : .primary).frame(minHeight: 22).contentShape(Rectangle()) }
            .buttonStyle(LinkStyle()).onHover { hovering = $0 }.help(help ?? "")
    }
    private struct LinkStyle: PrimitiveButtonStyle {
        func makeBody(configuration: Configuration) -> some View { FocusTracked(configuration: configuration) { Style(focused: $0) } }
        private struct Style: ButtonStyle {
            let focused: Bool
            func makeBody(configuration: Configuration) -> some View { Link(configuration: configuration, focused: focused) }
        }
        private struct Link: View {
            let configuration: ButtonStyleConfiguration
            let focused: Bool
            var body: some View {
                configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
                    .overlay { if focused { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(accent, lineWidth: 1.5).padding(-2).allowsHitTesting(false) } }
            }
        }
    }
}

struct CappedWidth: Layout {
    let cap: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = min(child.sizeThatFits(.unspecified).width, cap, proposal.width ?? .infinity)
        return CGSize(width: width, height: child.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)).height)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct Tool {
    let title: String
    let enabled: Bool
    let run: () -> Void
}

extension Store {
    var tools: [[Tool]] {
        let running = phase == .running
        let connect = phase == .stopped ? Tool(title: "Connect to Library", enabled: true) { self.start() }
            : Tool(title: playbacks.isEmpty ? "Reconnect" : "Reconnect…", enabled: running) { if self.playbacks.isEmpty { self.reconnect() } else { self.confirmReconnect = true } }
        return [
            [connect,
             Tool(title: scope.isEmpty ? "Rescan All Folders" : "Rescan \(FolderBrowser.leaf(scope, titles: folderTitles))", enabled: !scanning && running) { self.rescan() },
             Tool(title: "Remove macOS Metadata Files…", enabled: running) { self.confirmCleanup = true }],
            [Tool(title: "Import Film Lists…", enabled: running) { self.importMarks() }],
            [Tool(title: "Disconnect…", enabled: running) { self.confirmStop = true }],
        ]
    }
}

struct LibraryCommands: View {
    @ObservedObject var store: Store
    var body: some View {
        ForEach(Array(store.tools.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.title) { tool in Button(tool.title, action: tool.run).disabled(!tool.enabled) }
        }
    }
}
extension Mark {
    static func actionTitle(_ key: WritableKeyPath<Mark, Bool>, active: Bool) -> String {
        switch key {
        case \.favorite: active ? "Remove from Favorites" : "Add to Favorites"
        case \.watchLater: active ? "Remove from Watch Later" : "Add to Watch Later"
        default: active ? "Mark as Unwatched" : "Mark as Watched"
        }
    }
    static func shortcutHint(_ key: WritableKeyPath<Mark, Bool>) -> String {
        switch key {
        case \.favorite: "⌘D"
        case \.watchLater: "⌘L"
        default: "⇧⌘U"
        }
    }
}

extension View {
    func keyFocus(_ binding: FocusState<Bool>.Binding) -> some View {
        background { Color.clear.focusable().focusEffectDisabled().focused(binding) }
    }
}

struct FittedScrollView<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0
    var body: some View {
        ScrollView { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
            .frame(height: min(height, maxHeight)).scrollBounceBehavior(.basedOnSize)
    }
}

struct FocusTracked<Style: ButtonStyle>: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let style: (Bool) -> Style
    @FocusState private var focused: Bool
    @Environment(\.controlFocus) private var report
    var body: some View {
        Button(configuration).buttonStyle(style(focused && NSApp.isFullKeyboardAccessEnabled)).focusEffectDisabled().focused($focused)
            .onChange(of: focused) { _, value in report?(value) }
            .onDisappear { if focused { report?(false) } }
    }
}

extension EnvironmentValues {
    @Entry var controlFocus: ((Bool) -> Void)? = nil
}

struct Backdrop: View {
    let path: String?
    @State private var image: NSImage?
    var body: some View {
        GeometryReader { geometry in
            if let image {
                Image(nsImage: image).resizable().scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    .blur(radius: 60).opacity(0.38)
                    .mask(LinearGradient(colors: [.black, .black.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing))
                    .drawingGroup()
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
        .task(id: path) { guard let path else { return }; image = try? await Covers.shared.image(path) }
    }
}

struct MomentLine: View {
    let duration: Double
    let active: Int
    let choose: (Int) -> Void
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.white.opacity(0.14)).frame(width: width, height: 2).offset(y: 17)
                ForEach(0..<3, id: \.self) { i in
                    let seconds = momentSeconds(duration, i)
                    let x = min(max(width * Double(seconds) / duration, 24), width - 24)
                    Button { choose(i) } label: {
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 1).fill(active == i ? accent : Color.white.opacity(0.55)).frame(width: 2, height: 13)
                            Text(timestamp(seconds)).font(.system(size: 11, weight: active == i ? .semibold : .medium).monospacedDigit()).foregroundStyle(active == i ? accent : .secondary)
                        }.padding(.top, 6).frame(height: 36, alignment: .top).padding(.horizontal, 6).contentShape(Rectangle())
                    }.buttonStyle(QuietButtonStyle(radius: 5)).help("Preview from \(timestamp(seconds)) (← →)").accessibilityAddTraits(active == i ? .isSelected : [])
                    .position(x: x, y: 18)
                }
            }
        }.frame(height: 36).padding(.horizontal, 4)
    }
}
