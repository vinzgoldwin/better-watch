import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor final class Store: ObservableObject {
    enum Phase { case stopped, starting, running, stopping }
    @Published var phase: Phase = .stopped
    @Published var movies: [Movie] = []
    @Published var filtered: [Movie] = []
    @Published private(set) var positions: [String: ResumePosition] = [:]
    @Published private(set) var filtering = false
    @Published private(set) var picking = false
    @Published var folders: [String] = []
    @Published private(set) var folderCounts: [String: Int] = [:]
    @Published private(set) var folderPreviews: [String: FolderPreview] = [:]
    @Published var folderSort: FolderSort = .count
    @Published var directories: [String] = []
    @Published private(set) var artistIndex = ArtistIndex()
    private var allArtistIndex = ArtistIndex()
    @Published private(set) var folderScope: [Movie] = []
    @Published private(set) var folderTitles: [String: String] = [:]
    @Published private(set) var artistPhotos: [String: String] = [:]
    @Published private(set) var storage: DriveStorage?
    @Published private(set) var lastArtist = ""
    private var artistScope: String?
    private var allSeriesIDs: Set<String> = []
    @Published var categoryOptions: [(name: String, key: String, count: Int)] = []
    @Published var studioOptions: [(name: String, count: Int)] = []
    @Published var scopeArtists: [(name: String, count: Int)] = []
    @Published private(set) var subtitledCount = 0
    @Published private(set) var seriesCount = 0
    @Published var marks: [String: Mark] = [:]
    @Published var artistMarks: [String: Bool] = [:]
    @Published var playlists: [String: PlaylistRecord] = [:]
    @Published var artistFilter: ArtistFilter = .lead
    @Published var artistSort: ArtistSort = .favorites
    @Published private var densityStore: [String: String] = [:]
    @Published var query = FilmQuery(matchAllCategories: true, sort: .releaseNewest) { didSet { updateResults() } }
    @Published var selected: Movie? { didSet { if let selected { lastSelectedID = selected.id; NotificationCenter.default.post(name: .init("BetterWatchSelectFilm"), object: selected.id) } } }
    @Published var lastSelectedID: String?
    private var lastSearch = ""
    var markTarget: Movie? {
        if let playback { return playback.movie }
        if let selected { return selected }
        if showArtists || phase != .running { return nil }
        return lastSelectedID.flatMap { id in filtered.first { $0.id == id } }
    }
    @Published var error: String?
    @Published private(set) var playbacks: [Playback] = []
    @Published private(set) var playback: Playback?
    @Published var scanning = false
    @Published var refreshing = false
    @Published var showArtists = false
    @Published var artistSearch = ""
    @Published var confirmStop = false
    @Published var confirmReconnect = false
    @Published var confirmCleanup = false
    @Published var deleteCandidate: Movie?
    @Published var notice: String?
    @Published private(set) var syncPaused = false
    private var filterTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var storageTask: Task<Void, Never>?
    private var requestTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    private var generation = 0
    private var stopWhenStarted = false
    private let marksURL: URL
    init() {
        marksURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Better Watch/marks.json")
        if let data = try? Data(contentsOf: marksURL), let stored = try? JSONDecoder().decode([String: Mark].self, from: data) { marks = stored }
        densityStore = UserDefaults.standard.dictionary(forKey: "gridDensityByFolder") as? [String: String] ?? [:]
        if let savedSort = UserDefaults.standard.string(forKey: "sidebarFolderSort"), let parsed = FolderSort(rawValue: savedSort) { folderSort = parsed }
        SharedLibrary.shared.onMarks = { [weak self] values in self?.marks = values; self?.persistMarks(); self?.updateResults() }
        SharedLibrary.shared.onArtistMarks = { [weak self] values in self?.artistMarks = values }
        SharedLibrary.shared.onPlaylists = { [weak self] values in
            guard let self else { return }
            self.playlists = values
            if !self.query.playlistID.isEmpty, values[self.query.playlistID] == nil { self.query.playlistID = "" }
            else if !self.query.playlistID.isEmpty { self.updateResults() }
        }
        SharedLibrary.shared.onPositions = { [weak self] values in
            guard let self, self.playback == nil else { return }
            self.positions = values
            if self.query.list == .continuing { self.updateResults() }
        }
        SharedLibrary.shared.onError = { [weak self] _ in self?.syncPaused = true }
        SharedLibrary.shared.onConnected = { [weak self] in self?.syncPaused = false }
    }
    var sortedFolders: [String] {
        switch folderSort {
        case .name: return folders
        case .count:
            return folders.sorted { a, b in
                let ca = folderCounts[a, default: 0], cb = folderCounts[b, default: 0]
                return ca != cb ? ca > cb : a.localizedStandardCompare(b) == .orderedAscending
            }
        }
    }
    var sortedPlaylists: [Playlist] {
        playlists.map { Playlist(id: $0.key, name: $0.value.name, items: $0.value.items) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func playlistCount(_ id: String) -> Int {
        guard let items = playlists[id]?.items, !items.isEmpty else { return 0 }
        let valid = Set(movies.map(\.id))
        return items.filter { valid.contains($0) }.count
    }
    var favoriteArtists: [String] {
        allArtistIndex.names.filter { artistMarks[$0] == true }
    }
    var leadArtistCount: Int {
        allArtistIndex.visible("", filter: .lead, sort: .films, favorites: artistMarks).count
    }
    func listCount(_ list: SavedList) -> Int {
        switch list {
        case .all: return movies.count
        case .continuing: return movies.reduce(0) { $0 + ((marks[$1.id]?.watched != true && ResumePosition.validStart(positions[$1.id]) > 0) ? 1 : 0) }
        case .favorite: return movies.reduce(0) { $0 + (marks[$1.id]?.favorite == true ? 1 : 0) }
        case .watchLater: return movies.reduce(0) { $0 + (marks[$1.id]?.watchLater == true ? 1 : 0) }
        case .watched: return movies.reduce(0) { $0 + (marks[$1.id]?.watched == true ? 1 : 0) }
        case .unwatched: return movies.reduce(0) { $0 + (marks[$1.id]?.watched != true ? 1 : 0) }
        }
    }
    func toggleFolderSort() {
        folderSort = folderSort == .count ? .name : .count
        UserDefaults.standard.set(folderSort.rawValue, forKey: "sidebarFolderSort")
    }
    var heading: String {
        if !query.playlistID.isEmpty { return playlists[query.playlistID]?.name ?? "Playlist" }
        return !query.artist.isEmpty ? query.artist : !query.folder.isEmpty ? query.folder : query.list.rawValue
    }
    var scope: String { query.subfolder.isEmpty ? query.folder : query.subfolder }
    private var densityKey: String { query.folder.isEmpty ? "__all" : query.folder }
    var density: GridDensity {
        densityStore[densityKey].flatMap(GridDensity.init(rawValue:)) ?? .cinema
    }
    func setDensity(_ next: GridDensity) {
        densityStore[densityKey] = next.rawValue
        UserDefaults.standard.set(densityStore, forKey: "gridDensityByFolder")
    }
    func stepDensity(_ delta: Int) { setDensity(density.stepped(delta)) }
    func shuffleGrid() {
        query.shuffleSeed = UInt64.random(in: 1...UInt64.max)
        query.sort = .shuffle
        query.sortReversed = false
    }
    func toggleSortDirection() {
        guard query.sort.reversible else { return }
        if query.sort == .releaseNewest { query.sort = .releaseOldest; query.sortReversed = false }
        else if query.sort == .releaseOldest { query.sort = .releaseNewest; query.sortReversed = false }
        else { query.sortReversed.toggle() }
    }
    func toggleArtistFavorite(_ name: String) {
        let next = !(artistMarks[name] == true)
        artistMarks[name] = next
        SharedLibrary.shared.setArtistFavorite(name, value: next)
    }
    func reconnect() {
        guard phase == .running else { return }
        closeAllPlayback(); selected = nil; scanTask?.cancel(); requestTask?.cancel(); phase = .stopped; start()
    }
    func start() {
        guard phase == .stopped else { return }
        phase = .starting; error = nil; stopWhenStarted = false
        requestTask = Task {
            do {
                try await Remote.start()
                async let libraryData = API.data("/api/library?artists=1")
                try await SharedLibrary.shared.connect(localMarks: marks)
                if !stopWhenStarted { try await applyLibraryData(try await libraryData) }
                if stopWhenStarted { SharedLibrary.shared.disconnect(); try await Remote.stop(); movies = []; filtered = []; phase = .stopped }
                else { phase = .running }
            } catch {
                let failure = error.localizedDescription
                SharedLibrary.shared.disconnect()
                do { try await Remote.stop(); phase = .stopped; self.error = failure }
                catch { phase = .running; self.error = failure + "\nCouldn’t disconnect. Try reconnecting." }
            }
        }
    }
    func stop() async -> Bool {
        if phase == .starting {
            stopWhenStarted = true
            await requestTask?.value
            return phase == .stopped
        }
        if phase == .stopping {
            while phase == .stopping { try? await Task.sleep(for: .milliseconds(100)) }
            return phase == .stopped
        }
        guard phase == .running || phase == .stopped else { return false }
        closeAllPlayback(); phase = .stopping; selected = nil; scanTask?.cancel(); storageTask?.cancel(); filterTask?.cancel(); requestTask?.cancel()
        do {
            await SharedLibrary.shared.flush()
            SharedLibrary.shared.disconnect()
            try await Remote.stop()
            await Covers.shared.clear()
            await Sprites.shared.clear()
            movies = []; filtered = []; folders = []; folderCounts = [:]; folderPreviews = [:]; directories = []; storage = nil; artistIndex = ArtistIndex(); allArtistIndex = ArtistIndex(); artistScope = nil; categoryOptions = []; studioOptions = []; scopeArtists = []; allSeriesIDs = []; playlists = [:]
            scanning = false; phase = .stopped; return true
        } catch { phase = .running; self.error = "Couldn’t disconnect. \(error.localizedDescription)"; return false }
    }
    func refresh() async throws {
        let data = try await API.data("/api/library?artists=1")
        try await applyLibraryData(data)
    }
    private func applyLibraryData(_ data: Data) async throws {
        storageTask?.cancel()
        storageTask = Task {
            let storage = try? JSONDecoder().decode(DriveStorage.self, from: await API.data("/api/storage"))
            if !Task.isCancelled { self.storage = storage }
        }
        let library = try await Task.detached { try JSONDecoder().decode(Library.self, from: data) }.value
        try Task.checkCancellation()
        movies = library.movies; directories = library.directories; folderTitles = library.folderTitles ?? [:]; artistPhotos = library.artistPhotos ?? [:]
        allSeriesIDs = FilmQuery.seriesIDs(in: movies)
        folders = Array(Set(movies.map(\.topFolder))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        folderCounts = Dictionary(movies.map { ($0.topFolder, 1) }, uniquingKeysWith: +)
        folderPreviews = FolderPreview.build(movies: movies, artistPhotos: artistPhotos)
        allArtistIndex = ArtistIndex(movies)
        artistScope = nil
        scanning = library.scanning; updateResults()
        await filterTask?.value
        if scanning { pollScan() }
    }
    func updateResults() {
        if artistScope != query.folder {
            artistScope = query.folder
            artistIndex = ArtistIndex(query.folder.isEmpty ? movies : movies.filter { $0.topFolder == query.folder })
        }
        filtering = true
        let debounce = query.search != lastSearch
        lastSearch = query.search
        let positions = SharedLibrary.shared.positions
        self.positions = positions
        filterTask?.cancel(); generation += 1
        let token = generation, query = query, movies = movies, marks = marks, seriesIDs = allSeriesIDs, playlists = playlists
        filterTask = Task {
            do {
                if debounce { try await Task.sleep(for: .milliseconds(120)) }
                let result = await Task.detached(priority: .userInitiated) { () -> ([Movie], [(String, String, Int)], [(String, Int)], [(String, Int)], [Movie], Int, Int) in
                    let catScope = query.apply(movies, marks: marks, positions: positions, includeCategories: false, seriesIDs: seriesIDs, playlists: playlists)
                    let films = catScope.filter(query.matchesCategories)
                    let studioScope = query.studio.isEmpty ? films : query.apply(movies, marks: marks, positions: positions, includeStudio: false, seriesIDs: seriesIDs, playlists: playlists)
                    let artistScope = query.artist.isEmpty ? films : query.apply(movies, marks: marks, positions: positions, includeArtist: false, seriesIDs: seriesIDs, playlists: playlists)
                    let folders = query.subfolder.isEmpty ? films : query.folderScope(movies, marks: marks, positions: positions, seriesIDs: seriesIDs, playlists: playlists)
                    let subBase = query.onlySubtitled ? query.apply(movies, marks: marks, positions: positions, seriesIDs: seriesIDs, playlists: playlists) : films
                    let subCount = (query.onlySubtitled ? movies.filter { (query.folder.isEmpty || $0.topFolder == query.folder) && $0.hasEnglishSub == true } : subBase.filter { $0.hasEnglishSub == true }).count
                    let serCount = (query.onlySeries ? movies.filter { (query.folder.isEmpty || $0.topFolder == query.folder) && seriesIDs.contains($0.id) } : films.filter { seriesIDs.contains($0.id) }).count
                    return (films, FilmQuery.categoryOptions(in: catScope), FilmQuery.studioOptions(in: studioScope), FilmQuery.artistOptions(in: artistScope), folders, subCount, serCount)
                }.value
                guard !Task.isCancelled, generation == token else { return }
                filtered = result.0; categoryOptions = result.1; studioOptions = result.2; scopeArtists = result.3; folderScope = result.4; subtitledCount = result.5; seriesCount = result.6; filtering = false
            } catch { }
        }
    }
    func chooseFolder(_ folder: String) {
        showArtists = false
        query.playlistID = ""
        query.folder = folder; query.subfolder = ""; query.artist = ""; query.studio = ""; query.categories = []; query.duration = .any; query.onlySubtitled = false; query.onlySeries = false
    }
    func chooseList(_ list: SavedList) {
        showArtists = false
        query = FilmQuery(matchAllCategories: true, list: list, sort: .releaseNewest)
    }
    func choosePlaylist(_ id: String) {
        showArtists = false
        query = FilmQuery(playlistID: id, matchAllCategories: true, list: .all, sort: .releaseNewest)
    }
    func createPlaylist(name: String, initialMovieID: String? = nil) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let id = "pl-\(UUID().uuidString.prefix(8).lowercased())"
        let record = PlaylistRecord(name: trimmed, items: initialMovieID.map { [$0] } ?? [])
        playlists[id] = record
        SharedLibrary.shared.savePlaylist(id, record: record)
    }
    func renamePlaylist(_ id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var record = playlists[id] else { return }
        record.name = trimmed
        playlists[id] = record
        SharedLibrary.shared.savePlaylist(id, record: record)
    }
    func deletePlaylist(_ id: String) {
        playlists.removeValue(forKey: id)
        if query.playlistID == id { query.playlistID = "" }
        SharedLibrary.shared.deletePlaylist(id)
    }
    func toggleMovie(_ movieID: String, inPlaylist id: String) {
        guard var record = playlists[id] else { return }
        if let index = record.items.firstIndex(of: movieID) { record.items.remove(at: index) }
        else { record.items.append(movieID) }
        playlists[id] = record
        SharedLibrary.shared.savePlaylist(id, record: record)
        if query.playlistID == id { updateResults() }
    }
    func saveMetadata(for movie: Movie, payload: [String: Any]) async throws {
        _ = try await API.data("/api/metadata/" + movie.id, body: payload)
        try await refresh()
        if let updated = movies.first(where: { $0.id == movie.id }), selected?.id == movie.id {
            selected = updated
        }
    }
    func savePoster(for movie: Movie, seconds: Double) async throws {
        _ = try await API.data("/api/posters/" + movie.id, body: ["seconds": seconds])
        await Covers.shared.invalidate(movie.thumbnail)
        await Covers.shared.invalidate("/posters/\(movie.id).jpg")
        try await refresh()
        if let updated = movies.first(where: { $0.id == movie.id }), selected?.id == movie.id {
            selected = updated
        }
    }
    func resetPoster(for movie: Movie) async throws {
        _ = try await API.data("/api/posters/" + movie.id, method: "DELETE")
        await Covers.shared.invalidate(movie.thumbnail)
        await Covers.shared.invalidate("/posters/\(movie.id).jpg")
        try await refresh()
        if let updated = movies.first(where: { $0.id == movie.id }), selected?.id == movie.id {
            selected = updated
        }
    }
    func chooseCategory(_ category: String) {
        selected = nil; picking = false
        query.categories = [category.lowercased()]; query.search = ""; query.subfolder = ""; query.artist = ""
    }
    func toggleCategory(_ key: String) {
        if query.categories.contains(key) { query.categories.remove(key) }
        else {
            if key == "__uncategorized" && !query.categories.isEmpty { query.matchAllCategories = false }
            query.categories.insert(key)
        }
    }
    func chooseArtist(_ artist: String) {
        showArtists = false; picking = false; lastArtist = artist
        if query.folder.isEmpty { query = FilmQuery(artist: artist, matchAllCategories: true, sort: .releaseNewest) }
        else { query.artist = artist; query.subfolder = ""; query.search = ""; query.categories = []; query.studio = "" }
    }
    func setInlineArtist(_ artist: String) {
        query.artist = query.artist == artist ? "" : artist
        if !query.artist.isEmpty { lastArtist = query.artist }
    }
    func showFolder(of movie: Movie) {
        selected = nil; picking = false; showArtists = false
        let home = folderHome(of: movie)
        query.folder = movie.topFolder; query.subfolder = home == movie.topFolder ? "" : home
        query.artist = ""; query.search = ""; query.categories = []; query.studio = ""
    }
    func folderHome(of movie: Movie) -> String { FolderBrowser.home(of: movie.folder, root: movie.topFolder, in: movies) }
    func chooseCast(_ artist: String) { selected = nil; chooseArtist(artist) }
    func chooseStudio(_ studio: String) {
        selected = nil; picking = false; showArtists = false
        query.studio = studio; query.search = ""; query.categories = []; query.subfolder = ""; query.artist = ""
    }
    func backToArtists() { picking = false; query.artist = ""; showArtists = true }
    var canPick: Bool { !filtering && filtered.contains { marks[$0.id]?.watched != true } }
    func open(_ movie: Movie) { picking = false; selected = movie }
    func pick() {
        guard !filtering, let movie = pickMovie(filtered, marks: marks, excluding: picking ? selected?.id : nil) else { return }
        picking = true; selected = movie
    }
    func toggle(_ movie: Movie, _ field: WritableKeyPath<Mark, Bool>) {
        var mark = marks[movie.id] ?? Mark(); mark[keyPath: field].toggle(); marks[movie.id] = mark
        persistMarks(); updateResults()
        let key = field == \Mark.favorite ? "favorite" : field == \Mark.watchLater ? "watchLater" : "watched"
        SharedLibrary.shared.setMark(movie.id, field: key, value: mark[keyPath: field])
    }
    private func persistMarks() {
        do {
            try FileManager.default.createDirectory(at: marksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(marks).write(to: marksURL, options: .atomic)
        } catch { self.error = "Couldn’t save film lists. \(error.localizedDescription)" }
    }
    func importMarks() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.canChooseDirectories = false; panel.prompt = "Import"
        panel.begin { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let data = try? Data(contentsOf: url), let imported = try? JSONDecoder().decode([String: Mark].self, from: data) else {
                    self?.error = "Couldn’t import film lists. This file isn’t a Better Watch list."; return
                }
                do { try await SharedLibrary.shared.importMarks(imported); self?.notice = "Imported film lists." }
                catch { self?.error = "Couldn’t import film lists. \(error.localizedDescription)" }
            }
        }
    }
    func play(_ movie: Movie) {
        guard phase == .running else { return }
        playbackTask?.cancel(); selected = nil
        if let existing = playbacks.first(where: { $0.movie.id == movie.id }) { selectPlayback(existing); return }
        guard playbacks.count < 3 else { error = "Close a film tab first. Up to 3 films can be open at once."; return }
        if SharedLibrary.shared.isLive {
            openPlayback(movie, sharedPosition: SharedLibrary.shared.positions[movie.id])
            return
        }
        playbackTask = Task {
            do {
                try await SharedLibrary.shared.refresh()
                try Task.checkCancellation()
                openPlayback(movie, sharedPosition: SharedLibrary.shared.positions[movie.id])
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    func openPlayback(_ movie: Movie, sharedPosition: ResumePosition?) {
        guard phase == .running else { return }
        if let existing = playbacks.first(where: { $0.movie.id == movie.id }) { selectPlayback(existing); return }
        guard playbacks.count < 3 else { error = "Close a film tab first. Up to 3 films can be open at once."; return }
        let next = Playback(movie: movie, sharedPosition: sharedPosition)
        playbacks.append(next)
        selectPlayback(next)
    }
    func selectPlayback(_ next: Playback?) {
        guard next == nil || playbacks.contains(where: { $0 === next }) else { return }
        playbackTask?.cancel(); playbackTask = nil
        selected = nil
        guard playback !== next else { return }
        playback?.setActive(false)
        playback = next
        next?.setActive(true)
        if let next { lastSelectedID = next.movie.id }
        else {
            if query.list == .continuing { updateResults() }
            NotificationCenter.default.post(name:.init("BetterWatchRestoreFocus"),object:picking ? nil : lastSelectedID)
        }
    }
    func showLibrary() { selectPlayback(nil) }
    func selectPlayback(at index: Int) {
        guard playbacks.indices.contains(index) else { return }
        selectPlayback(playbacks[index])
    }
    func closePlayback(_ item: Playback) {
        guard let index = playbacks.firstIndex(where: { $0 === item }) else { return }
        item.close()
        playbacks.remove(at: index)
        if playback === item { selectPlayback(playbacks.isEmpty ? nil : playbacks[min(index, playbacks.count - 1)]) }
    }
    func playNextPart(after item: Playback) {
        guard let next = movies.nextPart(of: item.movie) else { return }
        closePlayback(item); play(next)
    }
    func closeCurrentPlayback() { if let playback { closePlayback(playback) } }
    func closeOtherPlaybacks() { guard playback != nil else { return }; for item in playbacks where item !== playback { closePlayback(item) } }
    func closeAllPlayback() {
        playbackTask?.cancel(); playbackTask = nil
        playbacks.forEach { $0.close() }
        playbacks = []; playback = nil
    }
    func rescan() {
        guard !scanning, phase == .running else { return }
        scanning = true
        let scope = scope
        requestTask = Task {
            do { _ = try await API.data("/api/rescan", body: ["folder":scope]); pollScan() }
            catch { scanning = false; self.error = error.localizedDescription }
        }
    }
    private func pollScan() {
        scanTask?.cancel()
        scanTask = Task {
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(3))
                    let data = try await API.data("/api/library/status")
                    let status = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    if status?["scanning"] as? Bool == false { try await refresh(); return }
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription; scanning = false } }
        }
    }
    func cleanup() {
        requestTask = Task {
            do { _ = try await API.data("/api/sidecars/cleanup", body:["confirm":"remove-appledouble-sidecars"]); notice = "Removed macOS metadata files." }
            catch { self.error = error.localizedDescription }
        }
    }
    func delete(_ movie: Movie) {
        requestTask = Task {
            do {
                _ = try await API.data("/api/movie", body:["id":movie.id,"confirm":"delete-from-disk"], method:"DELETE")
                if let tab = playbacks.first(where: { $0.movie.id == movie.id }) { closePlayback(tab) }
                selected = nil; try await refresh()
            } catch { self.error = error.localizedDescription }
        }
    }
}
