import SwiftUI

@MainActor final class MobileStore: ObservableObject {
    @Published var movies: [Movie] = []
    @Published var filtered: [Movie] = []
    @Published private(set) var positions: [String: ResumePosition] = [:]
    @Published private(set) var filtering = false
    @Published private(set) var picking = false
    @Published var directories: [String] = []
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
    @Published var query = FilmQuery(matchAllCategories: true, sort: .releaseNewest) { didSet { filter() } }
    @Published var selected: Movie? { didSet { if selected != nil { positions = SharedLibrary.shared.positions } } }
    @Published var playing: NativePlayback?
    @Published var error: String?
    @Published var loading = false
    @Published var artistsVisible = false
    private var filterTask: Task<Void, Never>?
    private var storageTask: Task<Void, Never>?
    private var requestedPlayback: Movie?
    private var allSeriesIDs: Set<String> = []
    private var allArtistIndex = ArtistIndex()
    var folders: [String] { Array(Set(movies.map(\.topFolder))).sorted() }
    @Published private(set) var folderCounts: [String: Int] = [:]
    @Published private(set) var folderPreviews: [String: FolderPreview] = [:]
    @Published var folderSort: FolderSort = .count
    @Published private(set) var artistIndex = ArtistIndex()
    @Published private(set) var folderScope: [Movie] = []
    @Published private(set) var folderTitles: [String: String] = [:]
    @Published private(set) var artistPhotos: [String: String] = [:]
    @Published private(set) var storage: DriveStorage?
    @Published private(set) var lastArtist = ""
    private var artistScope: String?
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
    var favoriteArtists: [String] { allArtistIndex.names.filter { artistMarks[$0] == true } }
    var leadArtistCount: Int { allArtistIndex.visible("", filter: .lead, sort: .films, favorites: artistMarks).count }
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
        return artistsVisible ? (query.folder.isEmpty ? "Artists" : "Artists in \(query.folder)") : !query.artist.isEmpty ? (query.folder.isEmpty ? query.artist : "\(query.artist) in \(query.folder)") : !query.folder.isEmpty ? query.folder : query.list.rawValue
    }
    private var densityKey: String { query.folder.isEmpty ? "__all" : query.folder }
    var density: GridDensity { densityStore[densityKey].flatMap(GridDensity.init(rawValue:)) ?? .cinema }
    func setDensity(_ next: GridDensity) {
        densityStore[densityKey] = next.rawValue
        UserDefaults.standard.set(densityStore, forKey: "gridDensityByFolder")
    }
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
    init() {
        densityStore = UserDefaults.standard.dictionary(forKey: "gridDensityByFolder") as? [String: String] ?? [:]
        if let savedSort = UserDefaults.standard.string(forKey: "sidebarFolderSort"), let parsed = FolderSort(rawValue: savedSort) { folderSort = parsed }
        SharedLibrary.shared.onMarks = { [weak self] values in self?.marks = values; self?.filter() }
        SharedLibrary.shared.onArtistMarks = { [weak self] values in self?.artistMarks = values }
        SharedLibrary.shared.onPlaylists = { [weak self] values in
            guard let self else { return }
            self.playlists = values
            if !self.query.playlistID.isEmpty, values[self.query.playlistID] == nil { self.query.playlistID = "" }
            else if !self.query.playlistID.isEmpty { self.filter() }
        }
        SharedLibrary.shared.onPositions = { [weak self] values in
            guard let self, self.playing == nil else { return }
            if self.query.list == .continuing { self.positions = values; self.filter() }
            else if self.selected != nil { self.positions = values }
        }
        SharedLibrary.shared.onError = { [weak self] message in self?.error = message }
    }
    func connect() async {
        guard !loading else { return }
        loading = true; error = nil
        do {
            storageTask?.cancel()
            storageTask = Task {
                let storage = try? JSONDecoder().decode(DriveStorage.self, from: await API.data("/api/storage"))
                if !Task.isCancelled { self.storage = storage }
            }
            let data = try await API.data("/api/library")
            let library = try await Task.detached { try JSONDecoder().decode(Library.self, from: data) }.value
            movies = library.movies; directories = library.directories; folderTitles = library.folderTitles ?? [:]; artistPhotos = library.artistPhotos ?? [:]; artistScope = nil
            allSeriesIDs = FilmQuery.seriesIDs(in: movies)
            folderCounts = Dictionary(movies.map { ($0.topFolder, 1) }, uniquingKeysWith: +)
            folderPreviews = FolderPreview.build(movies: movies, artistPhotos: artistPhotos)
            allArtistIndex = ArtistIndex(movies)
            try await SharedLibrary.shared.connect(localMarks: [:]); filter()
        } catch { self.error = error.localizedDescription }
        loading = false
    }
    func filter() {
        if artistScope != query.folder {
            artistScope = query.folder
            artistIndex = ArtistIndex(query.folder.isEmpty ? movies : movies.filter { $0.topFolder == query.folder })
        }
        filtering = true
        let positions = SharedLibrary.shared.positions
        if query.list == .continuing { self.positions = positions }
        filterTask?.cancel()
        let query = query, movies = movies, marks = marks, seriesIDs = allSeriesIDs, playlists = playlists
        filterTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(120))
                let result = await Task.detached { () -> ([Movie], [(String, String, Int)], [(String, Int)], [(String, Int)], [Movie], Int, Int) in
                    let catScope = query.apply(movies, marks: marks, positions: positions, includeCategories: false, seriesIDs: seriesIDs, playlists: playlists)
                    let films = catScope.filter(query.matchesCategories)
                    let studioScope = query.studio.isEmpty ? films : query.apply(movies, marks: marks, positions: positions, includeStudio: false, seriesIDs: seriesIDs, playlists: playlists)
                    let artistScope = query.artist.isEmpty ? films : query.apply(movies, marks: marks, positions: positions, includeArtist: false, seriesIDs: seriesIDs, playlists: playlists)
                    let folders = query.subfolder.isEmpty ? films : query.folderScope(movies, marks: marks, positions: positions, seriesIDs: seriesIDs, playlists: playlists)
                    let subCount = (query.onlySubtitled ? movies.filter { (query.folder.isEmpty || $0.topFolder == query.folder) && $0.hasEnglishSub == true } : films.filter { $0.hasEnglishSub == true }).count
                    let serCount = (query.onlySeries ? movies.filter { (query.folder.isEmpty || $0.topFolder == query.folder) && seriesIDs.contains($0.id) } : films.filter { seriesIDs.contains($0.id) }).count
                    return (films, FilmQuery.categoryOptions(in: catScope), FilmQuery.studioOptions(in: studioScope), FilmQuery.artistOptions(in: artistScope), folders, subCount, serCount)
                }.value
                try Task.checkCancellation(); filtered = result.0; categoryOptions = result.1; studioOptions = result.2; scopeArtists = result.3; folderScope = result.4; subtitledCount = result.5; seriesCount = result.6; filtering = false
            } catch { }
        }
    }
    func choose(_ list: SavedList) { artistsVisible = false; query = FilmQuery(matchAllCategories: true, list: list, sort: .releaseNewest) }
    func choosePlaylist(_ id: String) { artistsVisible = false; query = FilmQuery(playlistID: id, matchAllCategories: true, list: .all, sort: .releaseNewest) }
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
        if query.playlistID == id { filter() }
    }
    func configure(_ address: String) async {
        guard !loading else { return }
        closePlayback(); selected = nil; requestedPlayback = nil
        await SharedLibrary.shared.flush()
        SharedLibrary.shared.disconnect()
        filterTask?.cancel()
        UserDefaults.standard.set(address, forKey: "serverURL")
        movies = []; filtered = []; marks = [:]; artistMarks = [:]; playlists = [:]; directories = []; folderCounts = [:]; folderPreviews = [:]; storage = nil; artistIndex = ArtistIndex(); allArtistIndex = ArtistIndex(); artistScope = nil; categoryOptions = []; studioOptions = []; scopeArtists = []; allSeriesIDs = []
        await connect()
    }
    func chooseCategory(_ category: String) { selected = nil; picking = false; query.categories = [category.lowercased()]; query.search = ""; query.subfolder = ""; query.artist = "" }
    func toggleCategory(_ key: String) {
        if query.categories.contains(key) { query.categories.remove(key) }
        else {
            if key == "__uncategorized" && !query.categories.isEmpty { query.matchAllCategories = false }
            query.categories.insert(key)
        }
    }
    func chooseArtist(_ artist: String) {
        artistsVisible = false; picking = false; lastArtist = artist
        if query.folder.isEmpty { query = FilmQuery(artist: artist, matchAllCategories: true, sort: .releaseNewest) }
        else { query.artist = artist; query.subfolder = ""; query.search = ""; query.categories = []; query.studio = "" }
    }
    func setInlineArtist(_ artist: String) {
        query.artist = query.artist == artist ? "" : artist
        if !query.artist.isEmpty { lastArtist = query.artist }
    }
    func showFolder(of movie: Movie) {
        selected = nil; picking = false; artistsVisible = false
        let home = folderHome(of: movie)
        query.folder = movie.topFolder; query.subfolder = home == movie.topFolder ? "" : home
        query.artist = ""; query.search = ""; query.categories = []; query.studio = ""
    }
    func folderHome(of movie: Movie) -> String { FolderBrowser.home(of: movie.folder, root: movie.topFolder, in: movies) }
    func chooseCast(_ artist: String) { selected = nil; chooseArtist(artist) }
    func chooseStudio(_ studio: String) { selected = nil; picking = false; query.studio = studio; query.search = ""; query.categories = []; query.subfolder = ""; query.artist = "" }
    func backToArtists() { picking = false; query.artist = ""; artistsVisible = true }
    func choose(folder: String) { artistsVisible = false; query.playlistID = ""; query.folder = folder; query.subfolder = ""; query.artist = ""; query.studio = ""; query.categories = []; query.duration = .any; query.onlySubtitled = false; query.onlySeries = false }
    var canPick: Bool { !filtering && filtered.contains { marks[$0.id]?.watched != true } }
    func open(_ movie: Movie) { picking = false; selected = movie }
    func pick() {
        guard !filtering, let movie = pickMovie(filtered, marks: marks, excluding: picking ? selected?.id : nil) else { return }
        picking = true; selected = movie
    }
    func toggle(_ movie: Movie, _ field: WritableKeyPath<Mark, Bool>) {
        var mark = marks[movie.id] ?? Mark(); mark[keyPath: field].toggle(); marks[movie.id] = mark; filter()
        let key = field == \Mark.favorite ? "favorite" : field == \Mark.watchLater ? "watchLater" : "watched"
        SharedLibrary.shared.setMark(movie.id, field: key, value: mark[keyPath: field])
    }
    func play(_ movie: Movie) {
        if selected != nil { requestedPlayback = movie; selected = nil }
        else { playing = NativePlayback(movie: movie) }
    }
    func previewDismissed() { if let movie = requestedPlayback { requestedPlayback = nil; playing = NativePlayback(movie: movie) } }
    func playNextPart() {
        guard let current = playing, let next = movies.nextPart(of: current.movie) else { return }
        current.close(); playing = NativePlayback(movie: next)
    }
    func closePlayback() { playing?.close(); playing = nil; if query.list == .continuing { filter() } }
    func background() { playing?.pause(); Task { await SharedLibrary.shared.flush() }; SharedLibrary.shared.disconnect() }
}
