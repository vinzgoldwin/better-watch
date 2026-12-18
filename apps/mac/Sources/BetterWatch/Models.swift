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
    var nextPart: String?
    var displayTitle: String { title.replacingOccurrences(of: #"\s*\[HD\]\s*$"#, with: "", options: .regularExpression) }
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
struct DriveStorage: Decodable, Equatable {
    let free: Int64; let total: Int64
    var used: Double { total > 0 ? min(1, max(0, Double(total - free) / Double(total))) : 0 }
    var label: String { "\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))" }
}
struct StorageMeter: View {
    let storage: DriveStorage
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(storage.label, systemImage: "externaldrive").font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            GeometryReader { proxy in
                Capsule().fill(Color.white.opacity(0.1)).overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.45)).frame(width: proxy.size.width * storage.used) }
            }.frame(height: 4)
        }.accessibilityElement(children: .combine)
    }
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
enum Sort: String, CaseIterable, Identifiable {
    case name = "Name", folder = "Folder", duration = "Duration", size = "Size", modified = "Newest", releaseNewest = "Newest release", releaseOldest = "Oldest release"
    var id: String { rawValue }
    func ordered(_ a: Movie, _ b: Movie) -> Bool {
        switch self {
        case .duration: if a.duration != b.duration { return (a.duration ?? 0) > (b.duration ?? 0) }
        case .size: if a.size != b.size { return a.size > b.size }
        case .modified: if a.modified != b.modified { return (a.modified ?? 0) > (b.modified ?? 0) }
        case .folder: if a.folder != b.folder { return a.folder.localizedStandardCompare(b.folder) == .orderedAscending }
        case .releaseNewest, .releaseOldest:
            if a.releaseDate != b.releaseDate {
                guard let ad = a.releaseDate, !ad.isEmpty else { return false }
                guard let bd = b.releaseDate, !bd.isEmpty else { return true }
                return self == .releaseNewest ? ad > bd : ad < bd
            }
        case .name: break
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
    var folder = "", subfolder = "", search = "", artist = ""
    var categories: Set<String> = []
    var list: SavedList = .all
    var sort: Sort = .name
    func matchesCategories(_ movie: Movie) -> Bool {
        let values = movie.categories ?? []
        return categories.isEmpty || (values.isEmpty ? categories.contains("__uncategorized") : values.contains { categories.contains($0.lowercased()) })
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
    func folderScope(_ movies: [Movie], marks: [String: Mark], positions: [String: ResumePosition]) -> [Movie] {
        var wide = self; wide.subfolder = ""
        return wide.apply(movies, marks: marks, positions: positions)
    }
    func apply(_ movies: [Movie], marks: [String: Mark], positions: [String: ResumePosition] = [:], includeCategories: Bool = true) -> [Movie] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return movies.filter { m in
            (folder.isEmpty || m.topFolder == folder) &&
            (subfolder.isEmpty || m.folder == subfolder || m.folder.hasPrefix(subfolder + "/")) &&
            (artist.isEmpty || (m.artists ?? []).contains(artist)) &&
            (text.isEmpty || m.title.localizedStandardContains(text) || m.relativePath.localizedStandardContains(text) ||
                (m.studio ?? "").localizedStandardContains(text) || (m.artists ?? []).contains { $0.localizedStandardContains(text) } || (m.categories ?? []).contains { $0.localizedStandardContains(text) }) &&
            list.matches(marks[m.id] ?? Mark(), position: positions[m.id]) &&
            (!includeCategories || matchesCategories(m))
        }.sorted(by: sort.ordered)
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
    let names: [String]
    private let folders: Set<String>
    init(_ movies: [Movie] = []) {
        var counts: [String: Int] = [:]
        var folders: Set<String> = []
        for movie in movies {
            for artist in Set(movie.artists ?? []) { counts[artist, default: 0] += 1 }
            for part in movie.folder.split(separator: "/") { folders.insert(String(part)) }
        }
        self.counts = counts
        self.folders = folders
        names = counts.keys.sorted { a, b in
            if folders.contains(a) != folders.contains(b) { return folders.contains(a) }
            return counts[a]! != counts[b]! ? counts[a]! > counts[b]! : a.localizedStandardCompare(b) == .orderedAscending
        }
    }
    func visible(_ search: String) -> [String] {
        search.isEmpty ? names.filter { counts[$0, default: 0] > 1 || folders.contains($0) } : names.filter { $0.localizedStandardContains(search) }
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
    func nextPart(of movie: Movie) -> Movie? { movie.nextPart.flatMap { id in first { $0.id == id } } }
}
func pickMovie(_ movies: [Movie], marks: [String: Mark], excluding id: String? = nil) -> Movie? {
    let candidates = movies.filter { marks[$0.id]?.watched != true }
    let alternatives = candidates.filter { $0.id != id }
    return (alternatives.isEmpty ? candidates : alternatives).randomElement()
}
