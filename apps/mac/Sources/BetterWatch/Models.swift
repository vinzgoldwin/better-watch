import Foundation
import SwiftUI

struct Movie: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var folder: String
    var topFolder: String
    var relativePath: String
    var size: Double
    var modified: Double?
    var duration: Double?
    var height: Int?
    var description: String?
    var releaseDate: String?
    var studio: String?
    var categories: [String]?
    var artists: [String]?
    var thumbnail: String?
    var hasEnglishSub: Bool?
    var prevPart: String?
    var nextPart: String?
    var seriesParts: [String]?
    var displayTitle: String { !title.contains("[HD]") ? title : title.replacingOccurrences(of: #"\s*\[HD\]\s*$"#, with: "", options: .regularExpression) }
    var minutes: String { guard let duration else { return "" }; return "\(max(1, Int(duration / 60)))m" }
    var year: String { String((releaseDate ?? "").prefix(4)) }
    var resolution: String { height.map { "\($0)p" } ?? "" }
    var facts: String { [year, minutes, resolution].filter { !$0.isEmpty }.joined(separator: ", ") }
    func byline(excluding artist: String = "") -> String {
        [(artists ?? []).filter { $0 != artist }.joined(separator: ", "), year].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    func location(in collection: String) -> String {
        guard !collection.isEmpty else { return folder }
        return folder == collection ? "" : String(folder.dropFirst(collection.count + 1))
    }
}
struct Library: Decodable { var movies: [Movie]; var directories: [String]; var scanning: Bool; var folderTitles: [String: String]?; var artistPhotos: [String: String]? }
struct FolderPreview: Hashable {
    let monogram: String
    let hue: Double
    let muted: Bool
    let solo: Bool
    static let palette: [Double] = [0.92, 0.59, 0.74, 0.04, 0.97, 0.11, 0.53, 0.81, 0.45, 0.49]
    static func monogram(for name: String) -> String {
        let words = name.split { $0.isWhitespace || $0 == "-" || $0 == "_" }
        if words.count >= 2 {
            let a = words[0].first.map(String.init) ?? ""
            let b = words[1].first.map(String.init) ?? ""
            return (a + b).uppercased()
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2 {
            let chars = Array(trimmed)
            if let secondUpper = chars.dropFirst().first(where: { $0.isUppercase }) {
                return (String(chars[0]) + String(secondUpper)).uppercased()
            }
            return String(chars.prefix(2)).uppercased()
        }
        return trimmed.uppercased()
    }
    static func build(movies: [Movie], artistPhotos: [String: String]) -> [String: FolderPreview] {
        var grouped: [String: [Movie]] = [:]
        for movie in movies { grouped[movie.topFolder, default: []].append(movie) }
        var result: [String: FolderPreview] = [:]
        for (folder, items) in grouped {
            var artists: Set<String> = []
            for m in items { for a in (m.artists ?? []) { artists.insert(a) } }
            let key = folder.lowercased()
            let hash = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
            let muted = key == "other" || key == "misc" || key == "uncategorized"
            result[folder] = FolderPreview(
                monogram: monogram(for: folder),
                hue: palette[hash % palette.count],
                muted: muted,
                solo: artists.count == 1
            )
        }
        return result
    }
}
enum FolderSort: String, CaseIterable { case name, count }
struct DriveStorage: Decodable, Equatable {
    let free: Int64; let total: Int64
    var used: Double { total > 0 ? min(1, max(0, Double(total - free) / Double(total))) : 0 }
    var freeText: String { "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free" }
    var totalText: String { ByteCountFormatter.string(fromByteCount: total, countStyle: .file) }
    var label: String { "\(freeText) of \(totalText)" }
}
struct StorageMeter: View {
    let storage: DriveStorage
    private var warning: Bool { storage.used >= 0.85 }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "externaldrive").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Text(storage.freeText).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.primary.opacity(0.82)).monospacedDigit().lineLimit(1)
                Spacer(minLength: 4)
                Text("\(Int((storage.used * 100).rounded()))%").font(.system(size: 11)).foregroundStyle(warning ? Color(red: 0.941, green: 0.745, blue: 0.416) : .secondary).monospacedDigit()
            }
            GeometryReader { proxy in
                Capsule().fill(Color.white.opacity(0.08)).overlay(alignment: .leading) {
                    Capsule().fill(warning ? Color(red: 0.941, green: 0.745, blue: 0.416) : Color.white.opacity(0.5)).frame(width: max(4, proxy.size.width * storage.used))
                }
            }.frame(height: 4)
        }.accessibilityElement(children: .combine).help(storage.label)
    }
}
struct PlaylistRecord: Codable, Equatable, Hashable {
    var name: String
    var items: [String]
}
struct Playlist: Identifiable, Equatable, Hashable {
    let id: String
    var name: String
    var items: [String]
}
struct Mark: Codable {
    var favorite = false; var watchLater = false; var watched = false
    init(favorite: Bool = false, watchLater: Bool = false, watched: Bool = false) { self.favorite = favorite; self.watchLater = watchLater; self.watched = watched }
    enum CodingKeys: String, CodingKey { case favorite, watchLater, watched }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        watchLater = try c.decodeIfPresent(Bool.self, forKey: .watchLater) ?? false
        watched = try c.decodeIfPresent(Bool.self, forKey: .watched) ?? false
    }
}
enum SavedList: String, CaseIterable, Identifiable {
    case all = "All Films", continuing = "Continue Watching", favorite = "Favorites", watchLater = "Watch Later", unwatched = "Unwatched", watched = "Watched"
    var id: String { rawValue }
    var symbol: String { switch self { case .all: "square.grid.2x2"; case .continuing: "play.circle"; case .favorite: "heart"; case .watchLater: "clock"; case .unwatched: "circle"; case .watched: "checkmark.circle" } }
    func matches(_ mark: Mark, position: ResumePosition? = nil) -> Bool { switch self { case .all: true; case .continuing: !mark.watched && ResumePosition.validStart(position) > 0; case .favorite: mark.favorite; case .watchLater: mark.watchLater; case .unwatched: !mark.watched; case .watched: mark.watched } }
}
enum GridDensity: String, CaseIterable, Identifiable {
    case large = "Large", cinema = "Cinema", compact = "Compact"
    var id: String { rawValue }
    var minWidth: CGFloat {
        switch self {
        case .large: 430
        case .cinema: 300
        case .compact: 190
        }
    }
    var symbol: String {
        switch self {
        case .large: "rectangle.grid.1x2"
        case .cinema: "square.grid.2x2"
        case .compact: "square.grid.3x3"
        }
    }
    func stepped(_ delta: Int) -> GridDensity {
        let all = Self.allCases
        let index = all.firstIndex(of: self) ?? 1
        return all[max(0, min(all.count - 1, index + delta))]
    }
}
enum DurationFilter: String, CaseIterable, Identifiable {
    case any = "Any Length", short = "Under 15m", medium = "15–60m", feature = "60m+"
    var id: String { rawValue }
    func matches(_ duration: Double?) -> Bool {
        guard self != .any else { return true }
        guard let seconds = duration, seconds > 0 else { return false }
        switch self {
        case .any: return true
        case .short: return seconds < 900
        case .medium: return seconds >= 900 && seconds < 3600
        case .feature: return seconds >= 3600
        }
    }
}
enum ArtistFilter: String, CaseIterable, Identifiable {
    case lead = "Lead", favorites = "Favorites", all = "All Cast"
    var id: String { rawValue }
}
enum ArtistSort: String, CaseIterable, Identifiable {
    case films = "Most Films", favorites = "Favorites First", recent = "Latest Release", name = "A–Z"
    var id: String { rawValue }
}
enum Sort: String, CaseIterable, Identifiable {
    case name = "Name", folder = "Folder", duration = "Duration", size = "Size", modified = "Newest", releaseNewest = "Newest release", releaseOldest = "Oldest release", shuffle = "Shuffle"
    var id: String { rawValue }
    var reversible: Bool { self != .shuffle }
    func ordered(_ a: Movie, _ b: Movie) -> Bool { ordered(a, b, reversed: false) }
    func ordered(_ a: Movie, _ b: Movie, reversed: Bool) -> Bool {
        switch self {
        case .duration:
            let ad = a.duration ?? 0, bd = b.duration ?? 0
            if ad != bd {
                if reversed {
                    if ad <= 0 { return false }
                    if bd <= 0 { return true }
                    return ad < bd
                }
                return ad > bd
            }
        case .size: if a.size != b.size { return reversed ? a.size < b.size : a.size > b.size }
        case .modified:
            let am = a.modified ?? 0, bm = b.modified ?? 0
            if am != bm { return reversed ? am < bm : am > bm }
        case .folder:
            if a.folder != b.folder {
                let cmp = a.folder.localizedStandardCompare(b.folder)
                return reversed ? cmp == .orderedDescending : cmp == .orderedAscending
            }
        case .releaseNewest, .releaseOldest:
            if a.releaseDate != b.releaseDate {
                guard let ad = a.releaseDate, !ad.isEmpty else { return false }
                guard let bd = b.releaseDate, !bd.isEmpty else { return true }
                let newestFirst = (self == .releaseNewest) != reversed
                return newestFirst ? ad > bd : ad < bd
            }
        case .name:
            let order = a.title.localizedStandardCompare(b.title)
            if order != .orderedSame { return reversed ? order == .orderedDescending : order == .orderedAscending }
            return a.id < b.id
        case .shuffle: break
        }
        let order = a.title.localizedStandardCompare(b.title)
        return order == .orderedSame ? a.id < b.id : order == .orderedAscending
    }
}
extension Sort {
    var usesRelease: Bool { self == .releaseNewest || self == .releaseOldest }
    static func available(for movies: [Movie], keeping current: Sort) -> [Sort] {
        let dated = movies.contains { !($0.releaseDate ?? "").isEmpty }
        return allCases.filter { dated || !$0.usesRelease || $0 == current }
    }
}
struct FilmQuery {
    var folder = "", subfolder = "", search = "", artist = "", studio = "", playlistID = ""
    var categories: Set<String> = []
    var matchAllCategories = false
    var duration: DurationFilter = .any
    var onlySubtitled = false
    var onlySeries = false
    var list: SavedList = .all
    var sort: Sort = .name
    var sortReversed = false
    var shuffleSeed: UInt64 = 0
    var hasSecondaryFilters: Bool { !studio.isEmpty || duration != .any || onlySubtitled || onlySeries }
    var activeFilterCount: Int {
        (studio.isEmpty ? 0 : 1) + (duration == .any ? 0 : 1) + (onlySubtitled ? 1 : 0) + (onlySeries ? 1 : 0)
    }
    func matchesCategories(_ movie: Movie) -> Bool {
        if categories.isEmpty { return true }
        let values = movie.categories ?? []
        if !matchAllCategories {
            return values.isEmpty ? categories.contains("__uncategorized") : values.contains { categories.contains($0.lowercased()) }
        }
        if values.isEmpty { return categories == ["__uncategorized"] }
        if categories.contains("__uncategorized") { return false }
        let lower = Set(values.map { $0.lowercased() })
        return categories.isSubset(of: lower)
    }
    static func seriesIDs(in movies: [Movie]) -> Set<String> {
        var ids: Set<String> = []
        for movie in movies {
            if let parts = movie.seriesParts, parts.count > 1 { ids.formUnion(parts) }
            if let next = movie.nextPart, !next.isEmpty { ids.insert(movie.id); ids.insert(next) }
            if let prev = movie.prevPart, !prev.isEmpty { ids.insert(movie.id); ids.insert(prev) }
        }
        return ids
    }
    static func shuffleKey(seed: UInt64, id: String) -> UInt64 {
        var h: UInt64 = seed &+ 0x9E3779B97F4A7C15
        for byte in id.utf8 { h = (h ^ UInt64(byte)) &* 0x100000001B3 }
        h = (h ^ (h >> 30)) &* 0xBF58476D1CE4E5B9
        h = (h ^ (h >> 27)) &* 0x94D049BB133111EB
        return h ^ (h >> 31)
    }
    static func studioOptions(in movies: [Movie]) -> [(name: String, count: Int)] {
        var counts: [String: (String, Int)] = [:]
        for movie in movies {
            guard let studio = movie.studio?.trimmingCharacters(in: .whitespacesAndNewlines), !studio.isEmpty else { continue }
            let key = studio.lowercased()
            let old = counts[key]
            counts[key] = (old?.0 ?? studio, (old?.1 ?? 0) + 1)
        }
        return counts.values.map { ($0.0, $0.1) }.sorted { a, b in
            a.1 != b.1 ? a.1 > b.1 : a.0.localizedStandardCompare(b.0) == .orderedAscending
        }
    }
    static func artistOptions(in movies: [Movie]) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for movie in movies {
            for name in Set(movie.artists ?? []) { counts[name, default: 0] += 1 }
        }
        return counts.map { ($0.key, $0.value) }.sorted { a, b in
            a.1 != b.1 ? a.1 > b.1 : a.0.localizedStandardCompare(b.0) == .orderedAscending
        }
    }
    static func categoryOptions(in movies: [Movie]) -> [(name: String, key: String, count: Int)] {
        var counts: [String: (String, Int)] = [:]
        for movie in movies {
            let values = movie.categories ?? []
            var seen: Set<String> = []
            for value in values.isEmpty ? ["__uncategorized"] : values {
                let key = value.lowercased()
                guard seen.insert(key).inserted else { continue }
                let old = counts[key]
                counts[key] = (old?.0 ?? (value == "__uncategorized" ? "Uncategorized" : value), (old?.1 ?? 0) + 1)
            }
        }
        return counts.map { ($0.value.0, $0.key, $0.value.1) }.sorted { a, b in
            if (a.1 == "__uncategorized") != (b.1 == "__uncategorized") { return b.1 == "__uncategorized" }
            return a.2 != b.2 ? a.2 > b.2 : a.0.localizedStandardCompare(b.0) == .orderedAscending
        }
    }
    static func categoryLabel(_ selected: Set<String>, options: [(name: String, key: String, count: Int)]) -> String {
        guard let first = selected.first else { return "All Categories" }
        return selected.count == 1 ? options.first { $0.key == first }?.name ?? first.capitalized : "\(selected.count) Categories"
    }
    func folderScope(_ movies: [Movie], marks: [String: Mark], positions: [String: ResumePosition], seriesIDs: Set<String>? = nil, playlists: [String: PlaylistRecord] = [:]) -> [Movie] {
        var wide = self; wide.subfolder = ""
        return wide.apply(movies, marks: marks, positions: positions, seriesIDs: seriesIDs, playlists: playlists)
    }
    func apply(_ movies: [Movie], marks: [String: Mark], positions: [String: ResumePosition] = [:], includeCategories: Bool = true, includeStudio: Bool = true, includeArtist: Bool = true, seriesIDs: Set<String>? = nil, playlists: [String: PlaylistRecord] = [:]) -> [Movie] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let studioKey = studio.lowercased()
        let series = onlySeries ? (seriesIDs ?? Self.seriesIDs(in: movies)) : []
        let playlistSet: Set<String>? = playlistID.isEmpty ? nil : Set(playlists[playlistID]?.items ?? [])
        let filtered = movies.filter { m in
            (playlistSet == nil || playlistSet!.contains(m.id)) &&
            (folder.isEmpty || m.topFolder == folder) &&
            (subfolder.isEmpty || m.folder == subfolder || m.folder.hasPrefix(subfolder + "/")) &&
            (!includeArtist || artist.isEmpty || (m.artists ?? []).contains(artist)) &&
            (!includeStudio || studioKey.isEmpty || (m.studio ?? "").lowercased() == studioKey) &&
            duration.matches(m.duration) &&
            (!onlySubtitled || m.hasEnglishSub == true) &&
            (!onlySeries || series.contains(m.id)) &&
            (text.isEmpty || m.title.localizedStandardContains(text) || m.relativePath.localizedStandardContains(text) ||
                (m.studio ?? "").localizedStandardContains(text) || (m.artists ?? []).contains { $0.localizedStandardContains(text) } || (m.categories ?? []).contains { $0.localizedStandardContains(text) }) &&
            list.matches(marks[m.id] ?? Mark(), position: positions[m.id]) &&
            (!includeCategories || matchesCategories(m))
        }
        if sort == .shuffle {
            let seed = shuffleSeed
            return filtered.sorted { a, b in
                let ka = Self.shuffleKey(seed: seed, id: a.id), kb = Self.shuffleKey(seed: seed, id: b.id)
                return ka != kb ? ka < kb : a.id < b.id
            }
        }
        let rev = sortReversed
        return filtered.sorted { sort.ordered($0, $1, reversed: rev) }
    }
}
struct FolderOption: Identifiable, Hashable {
    let path: String, name: String, count: Int, nested: Bool
    var id: String { path }
}
enum FolderBrowser {
    static func leaf(_ path: String, titles: [String: String]) -> String {
        titles[path] ?? String(path.split(separator: "/").last ?? "")
    }
    static func backLabel(_ level: String, root: String, titles: [String: String]) -> String {
        let parent = parent(of: level, root: root)
        return parent.isEmpty ? root : display(parent, from: root, titles: titles)
    }
    static func count(in path: String, movies: [Movie]) -> Int {
        movies.lazy.filter { $0.folder == path || $0.folder.hasPrefix(path + "/") }.count
    }
    static func display(_ path: String, from root: String, titles: [String: String]) -> String {
        let parts = path.split(separator: "/").map(String.init)
        let skip = root.isEmpty ? 0 : root.split(separator: "/").count
        return parts.indices.dropFirst(skip).map { leaf(parts[...$0].joined(separator: "/"), titles: titles) }.joined(separator: " / ")
    }
    static func parent(of path: String, root: String) -> String {
        let parent = String(path[..<(path.lastIndex(of: "/") ?? path.startIndex)])
        return parent == root ? "" : parent
    }
    static func level(_ current: String, root: String, in movies: [Movie]) -> String {
        var level = current
        while !level.isEmpty, level != root, !tally(under: level, in: movies).counts.contains(where: { !$0.key.contains("/") && $0.value > 1 }) { level = parent(of: level, root: root) }
        return level.isEmpty ? root : level
    }
    static func home(of folder: String, root: String, in movies: [Movie]) -> String {
        var path = folder
        while path != root, !parent(of: path, root: root).isEmpty, count(in: path, movies: movies) < 2 { path = parent(of: path, root: root) }
        return path
    }
    private static func order(_ a: FolderOption, _ b: FolderOption) -> Bool {
        a.count != b.count ? a.count > b.count : a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
    private static func tally(under parent: String, in movies: [Movie]) -> (counts: [String: Int], nested: Set<String>) {
        let prefix = parent + "/"
        var counts: [String: Int] = [:]
        for movie in movies where movie.folder.hasPrefix(prefix) {
            let parts = movie.folder.dropFirst(prefix.count).split(separator: "/")
            for depth in parts.indices { counts[parts[...depth].joined(separator: "/"), default: 0] += 1 }
        }
        let nested = Set(counts.compactMap { path, count in count > 1 ? path.lastIndex(of: "/").map { String(path[..<$0]) } : nil })
        return (counts, nested)
    }
    static func children(of parent: String, root: String, in movies: [Movie], titles: [String: String] = [:]) -> [FolderOption] {
        let (counts, nested) = tally(under: parent, in: movies)
        let prefix = parent + "/"
        return counts.filter { !$0.key.contains("/") && (parent == root || $0.value > 1) }
            .map { FolderOption(path: prefix + $0.key, name: titles[prefix + $0.key] ?? $0.key, count: $0.value, nested: nested.contains($0.key)) }.sorted(by: order)
    }
    static func matching(_ text: String, under root: String, in movies: [Movie], titles: [String: String] = [:]) -> [FolderOption] {
        let (counts, nested) = tally(under: root, in: movies)
        let prefix = root + "/"
        return counts.filter { path, count in
            (count > 1 || !path.contains("/")) && (path.split(separator: "/").last.map { $0.localizedStandardContains(text) } == true || leaf(prefix + path, titles: titles).localizedStandardContains(text))
        }.map { FolderOption(path: prefix + $0.key, name: display(prefix + $0.key, from: root, titles: titles), count: $0.value, nested: nested.contains($0.key)) }.sorted(by: order)
    }
}
struct ArtistIndex {
    let counts: [String: Int]
    let firstBilled: [String: Int]
    let latestRelease: [String: String]
    let totalDuration: [String: Double]
    let topCategories: [String: [String]]
    let topStudios: [String: [String]]
    let names: [String]
    private let folders: Set<String>
    init(_ movies: [Movie] = []) {
        var counts: [String: Int] = [:]
        var firstBilled: [String: Int] = [:]
        var latestRelease: [String: String] = [:]
        var totalDuration: [String: Double] = [:]
        var catTally: [String: [String: Int]] = [:]
        var studioTally: [String: [String: Int]] = [:]
        var folders: Set<String> = []
        for movie in movies {
            let cast = movie.artists ?? []
            if let lead = cast.first { firstBilled[lead, default: 0] += 1 }
            let release = movie.releaseDate ?? ""
            let dur = movie.duration ?? 0
            let studio = movie.studio ?? ""
            let cats = movie.categories ?? []
            for artist in Set(cast) {
                counts[artist, default: 0] += 1
                if !release.isEmpty, release > (latestRelease[artist] ?? "") { latestRelease[artist] = release }
                totalDuration[artist, default: 0] += dur
                if !studio.isEmpty { studioTally[artist, default: [:]][studio, default: 0] += 1 }
                for cat in Set(cats) { catTally[artist, default: [:]][cat, default: 0] += 1 }
            }
            for part in movie.folder.split(separator: "/") { folders.insert(String(part)) }
        }
        self.counts = counts
        self.firstBilled = firstBilled
        self.latestRelease = latestRelease
        self.totalDuration = totalDuration
        self.topCategories = catTally.mapValues { map in
            map.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending }.prefix(6).map(\.key)
        }
        self.topStudios = studioTally.mapValues { map in
            map.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending }.prefix(3).map(\.key)
        }
        self.folders = folders
        names = counts.keys.sorted { a, b in
            if folders.contains(a) != folders.contains(b) { return folders.contains(a) }
            return counts[a]! != counts[b]! ? counts[a]! > counts[b]! : a.localizedStandardCompare(b) == .orderedAscending
        }
    }
    func isLead(_ name: String) -> Bool {
        if folders.contains(name) { return true }
        let total = counts[name, default: 0]
        guard total > 0 else { return false }
        return Double(firstBilled[name, default: 0]) / Double(total) >= 0.3
    }
    func visible(_ search: String) -> [String] {
        search.isEmpty ? names.filter { counts[$0, default: 0] > 1 || folders.contains($0) } : names.filter { $0.localizedStandardContains(search) }
    }
    func visible(_ search: String, filter: ArtistFilter, sort: ArtistSort, favorites: [String: Bool]) -> [String] {
        let base: [String]
        if !search.isEmpty {
            base = names.filter { name in
                name.localizedStandardContains(search) && (filter != .favorites || favorites[name] == true)
            }
        } else {
            switch filter {
            case .favorites:
                base = names.filter { favorites[$0] == true }
            case .lead:
                base = names.filter { (counts[$0, default: 0] > 1 || folders.contains($0)) && isLead($0) }
            case .all:
                base = names.filter { counts[$0, default: 0] > 1 || folders.contains($0) }
            }
        }
        switch sort {
        case .films:
            return base.sorted { a, b in
                let ca = counts[a, default: 0], cb = counts[b, default: 0]
                return ca != cb ? ca > cb : a.localizedStandardCompare(b) == .orderedAscending
            }
        case .favorites:
            return base.sorted { a, b in
                let fa = favorites[a] == true, fb = favorites[b] == true
                if fa != fb { return fa }
                let ca = counts[a, default: 0], cb = counts[b, default: 0]
                return ca != cb ? ca > cb : a.localizedStandardCompare(b) == .orderedAscending
            }
        case .recent:
            return base.sorted { a, b in
                let ra = latestRelease[a] ?? "", rb = latestRelease[b] ?? ""
                if ra != rb {
                    if ra.isEmpty { return false }
                    if rb.isEmpty { return true }
                    return ra > rb
                }
                let ca = counts[a, default: 0], cb = counts[b, default: 0]
                return ca != cb ? ca > cb : a.localizedStandardCompare(b) == .orderedAscending
            }
        case .name:
            return base.sorted { a, b in a.localizedStandardCompare(b) == .orderedAscending }
        }
    }
}
func momentSeconds(_ duration: Double?, _ index: Int) -> Int {
    Int(min(max(0, (duration ?? 0) - 6), max(0, (duration ?? 0) * [0.12, 0.5, 0.78][max(0, min(2,index))])))
}
func timestamp(_ seconds: Int) -> String {
    let value = max(0, seconds)
    return value >= 3600 ? String(format: "%d:%02d:%02d", value / 3600, (value / 60) % 60, value % 60) : String(format: "%d:%02d", value / 60, value % 60)
}

struct ResumePosition: Codable, Equatable {
    let seconds: Double
    let duration: Double
    var fraction: Double { Self.validStart(self) > 0 ? seconds / duration : 0 }
    var remaining: String { "\(Int(ceil(max(0, duration - seconds) / 60)))m left" }
    static func validStart(_ position: ResumePosition?) -> Double {
        guard let p = position, p.seconds.isFinite, p.duration.isFinite, p.seconds >= 5, p.seconds < p.duration - 10 else { return 0 }
        return p.seconds
    }
}

// Input is the current filtered view. A reroll repeats only when it is the sole match.
extension Array where Element == Movie {
    func prevPart(of movie: Movie) -> Movie? { movie.prevPart.flatMap { id in first { $0.id == id } } }
    func nextPart(of movie: Movie) -> Movie? { movie.nextPart.flatMap { id in first { $0.id == id } } }
    func seriesList(of movie: Movie) -> [Movie] {
        guard let ids = movie.seriesParts, ids.count > 1 else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }
    func related(to movie: Movie, limit: Int = 8) -> [Movie] {
        let excluded = Set((movie.seriesParts ?? []) + [movie.id])
        let artists = Set((movie.artists ?? []).map { $0.lowercased() })
        let lead = movie.artists?.first?.lowercased()
        let studio = movie.studio?.lowercased() ?? ""
        let categories = Set((movie.categories ?? []).map { $0.lowercased() })
        var scored: [(movie: Movie, score: Double)] = []
        for item in self where !excluded.contains(item.id) {
            var score = 0.0
            if !artists.isEmpty, let itemArtists = item.artists, !itemArtists.isEmpty {
                let lower = Set(itemArtists.map { $0.lowercased() })
                let shared = artists.intersection(lower).count
                if shared > 0 {
                    score += Double(shared) * 4.0
                    if let lead, itemArtists.first?.lowercased() == lead { score += 2.0 }
                }
            }
            if !studio.isEmpty, item.studio?.lowercased() == studio { score += 3.0 }
            if !categories.isEmpty, let itemCats = item.categories, !itemCats.isEmpty {
                let shared = categories.intersection(itemCats.map { $0.lowercased() }).count
                if shared > 0 { score += Double(shared) * 1.5 }
            }
            if item.folder == movie.folder { score += 1.0 }
            if score >= 3.0 { scored.append((item, score)) }
        }
        return scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            let ar = a.movie.releaseDate ?? "", br = b.movie.releaseDate ?? ""
            if ar != br { return ar > br }
            return a.movie.title.localizedStandardCompare(b.movie.title) == .orderedAscending
        }.prefix(limit).map(\.movie)
    }
}
enum SpriteSheet {
    static let cols = 4
    static let rows = 4
    static let count = cols * rows
    static func index(for seconds: Double, duration: Double) -> Int {
        guard duration > 0 else { return 0 }
        let fraction = max(0, min(0.9999, seconds / duration))
        return max(0, min(count - 1, Int(fraction * Double(count))))
    }
    static func seconds(for duration: Double?, index: Int) -> Int {
        guard let duration, duration > 0 else { return 0 }
        let maxTime = max(0, duration - 1)
        guard maxTime > 0 else { return 0 }
        return Int(min(maxTime, max(0, floor((duration * (Double(index) + 0.5)) / Double(count)))))
    }
    static func normalizedRect(for index: Int, flipped: Bool = false) -> CGRect {
        let clamped = max(0, min(count - 1, index))
        let col = clamped % cols
        let row = clamped / cols
        let w = 1.0 / Double(cols)
        let h = 1.0 / Double(rows)
        let y = flipped ? Double(row) * h : Double(rows - 1 - row) * h
        return CGRect(x: Double(col) * w, y: y, width: w, height: h)
    }
}
func pickMovie(_ movies: [Movie], marks: [String: Mark], excluding id: String? = nil) -> Movie? {
    let candidates = movies.filter { marks[$0.id]?.watched != true }
    let alternatives = candidates.filter { $0.id != id }
    return (alternatives.isEmpty ? candidates : alternatives).randomElement()
}
