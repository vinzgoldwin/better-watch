import XCTest
@testable import BetterWatch

final class LibraryTests: XCTestCase {
    private func movie(_ id: String, folder: String = "Collection/Sub", categories: [String]? = nil, release: String? = nil) -> Movie {
        Movie(id: id, title: "Film \(id) [HD]", folder: folder, topFolder: "Collection", relativePath: folder+"/film.mp4", size: 100, duration: 120, height: 1080, releaseDate: release, categories: categories, artists:["Example Artist"])
    }
    func testCombinedFiltersAndNestedFolderBoundary() {
        let movies = [movie("1",folder:"Collection/Sub",categories:["Drama"]),movie("2",folder:"Collection/Sub/Child",categories:["Drama"]),movie("3",folder:"Collection/Submarine",categories:["Drama"]),movie("4",folder:"Collection/Sub",categories:["Comedy"])]
        var q = FilmQuery(folder:"Collection",subfolder:"Collection/Sub",categories:["drama"],list:.unwatched)
        XCTAssertEqual(q.apply(movies, marks:["1":Mark(watched:true)]).map(\.id),["2"])
        q.search = "no match"; XCTAssertTrue(q.apply(movies, marks:[:]).isEmpty)
    }
    func testCategoryORAndUncategorized() {
        let movies = [movie("1",categories:["Drama"]),movie("2",categories:[]),movie("3",categories:["Comedy"])]
        let q = FilmQuery(categories:["drama","__uncategorized"])
        XCTAssertEqual(q.apply(movies, marks:[:]).map(\.id),["1","2"])
    }
    func testUnknownDatesLastInBothDirections() {
        let movies = [movie("1"),movie("2",release:"2020-01-01"),movie("3",release:"2025-01-01")]
        XCTAssertEqual(movies.sorted(by:Sort.releaseNewest.ordered).map(\.id),["3","2","1"])
        XCTAssertEqual(movies.sorted(by:Sort.releaseOldest.ordered).map(\.id),["2","3","1"])
    }
    func testImportPartialBrowserMarks() throws {
        let marks = try JSONDecoder().decode([String:Mark].self, from:Data(#"{"film":{"favorite":true}}"#.utf8))
        XCTAssertTrue(marks["film"]!.favorite); XCTAssertFalse(marks["film"]!.watched)
    }
    func testSubtitleFlagFromServerAndLegacyMissingField() throws {
        let data = try JSONEncoder().encode(movie("subtitles"))
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for flag in [true, false] {
            payload["hasEnglishSub"] = flag
            let decoded = try JSONDecoder().decode(Movie.self, from: JSONSerialization.data(withJSONObject: payload))
            XCTAssertEqual(decoded.hasEnglishSub, flag)
        }
        payload.removeValue(forKey: "hasEnglishSub")
        let legacy = try JSONDecoder().decode(Movie.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertNil(legacy.hasEnglishSub)
    }
    func testNextPartResolvesTheServerLinkWithinTheLibrary() throws {
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(movie("1"))) as? [String: Any])
        payload["nextPart"] = "2"
        let first = try JSONDecoder().decode(Movie.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual([movie("2"), first].nextPart(of: first)?.id, "2")
        XCTAssertNil([first].nextPart(of: first))
        XCTAssertNil([first, movie("2")].nextPart(of: movie("2")))
    }
    func testShortPreviewAndRelativeFolder() {
        XCTAssertEqual(momentSeconds(3,2),0)
        XCTAssertEqual(momentSeconds(600,0),72)
        XCTAssertEqual(movie("1").location(in:"Collection"),"Sub")
        XCTAssertEqual(movie("1").displayTitle,"Film 1")
    }
    func testLargeLibraryFilteringBudget() {
        let movies = (0..<10000).map { movie(String(($0 * 7919) % 10000),categories:["Drama"]) }
        let start = Date()
        let result = FilmQuery(categories:["drama"],list:.unwatched).apply(movies,marks:[:])
        XCTAssertEqual(result.count,10000)
        XCTAssertLessThan(Date().timeIntervalSince(start),1.0)
        print("10,000-film filter/sort: \(Int(Date().timeIntervalSince(start)*1000)) ms")
    }
    func testCinemaStageFacetsSortingAndLeadArtists() {
        let shortClip = Movie(id: "s", title: "Clip", folder: "Solo", topFolder: "Solo", relativePath: "Solo/c.mp4", size: 50, duration: 540, height: 1080, releaseDate: "2024-01-01", studio: "StudioA", categories: ["Drama", "Action"], artists: ["Lead One", "Co Star"], hasEnglishSub: false, nextPart: "m")
        let scene = Movie(id: "m", title: "Scene", folder: "Studio", topFolder: "Studio", relativePath: "Studio/m.mp4", size: 100, duration: 2400, height: 1080, releaseDate: "2025-02-01", studio: "StudioB", categories: ["Drama"], artists: ["Lead One", "Co Star"], hasEnglishSub: true)
        let feature = Movie(id: "f", title: "Feature", folder: "Studio", topFolder: "Studio", relativePath: "Studio/f.mp4", size: 300, duration: 7200, height: 1080, releaseDate: "2023-05-01", studio: "StudioB", categories: ["Drama", "Action"], artists: ["Lead Two", "Co Star"], hasEnglishSub: true)
        let catalog = [shortClip, scene, feature]

        let andQuery = FilmQuery(categories: ["drama", "action"], matchAllCategories: true)
        XCTAssertEqual(andQuery.apply(catalog, marks: [:]).map(\.id), ["s", "f"])

        XCTAssertEqual(FilmQuery(studio: "studiob").apply(catalog, marks: [:]).map(\.id), ["f", "m"])
        XCTAssertEqual(FilmQuery(duration: .short).apply(catalog, marks: [:]).map(\.id), ["s"])
        XCTAssertEqual(FilmQuery(duration: .medium).apply(catalog, marks: [:]).map(\.id), ["m"])
        XCTAssertEqual(FilmQuery(duration: .feature).apply(catalog, marks: [:]).map(\.id), ["f"])
        XCTAssertEqual(FilmQuery(onlySubtitled: true).apply(catalog, marks: [:]).map(\.id), ["f", "m"])
        XCTAssertEqual(FilmQuery(onlySeries: true).apply(catalog, marks: [:]).map(\.id), ["s", "m"])

        XCTAssertEqual(FilmQuery(sort: .duration, sortReversed: true).apply(catalog, marks: [:]).map(\.id), ["s", "m", "f"])
        let shuffled1 = FilmQuery(sort: .shuffle, shuffleSeed: 42).apply(catalog, marks: [:]).map(\.id)
        let shuffled2 = FilmQuery(sort: .shuffle, shuffleSeed: 42).apply(catalog, marks: [:]).map(\.id)
        XCTAssertEqual(shuffled1, shuffled2)
        XCTAssertEqual(Set(shuffled1), Set(["s", "m", "f"]))

        let index = ArtistIndex(catalog)
        XCTAssertTrue(index.isLead("Lead One"))
        XCTAssertFalse(index.isLead("Co Star"))
        XCTAssertEqual(index.visible("", filter: .lead, sort: .films, favorites: [:]), ["Lead One"])
        XCTAssertEqual(index.visible("", filter: .all, sort: .films, favorites: [:]), ["Co Star", "Lead One"])
        XCTAssertEqual(index.visible("", filter: .favorites, sort: .favorites, favorites: ["Lead Two": true]), ["Lead Two"])
    }
    func testSeriesListRelatedAndPlaylists() {
        let p1 = Movie(id: "p1", title: "Saga, Part 1", folder: "F", topFolder: "F", relativePath: "F/p1.mp4", size: 100, releaseDate: "2024-01-01", studio: "Alpha", categories: ["Drama", "Office"], artists: ["Jane Doe"], nextPart: "p2", seriesParts: ["p1", "p2"])
        let p2 = Movie(id: "p2", title: "Saga, Part 2", folder: "F", topFolder: "F", relativePath: "F/p2.mp4", size: 100, releaseDate: "2024-01-02", studio: "Alpha", categories: ["Drama", "Office"], artists: ["Jane Doe"], prevPart: "p1", seriesParts: ["p1", "p2"])
        let rel = Movie(id: "rel", title: "Another Night", folder: "F", topFolder: "F", relativePath: "F/rel.mp4", size: 100, releaseDate: "2024-02-01", studio: "Alpha", categories: ["Drama"], artists: ["Jane Doe"])
        let unrelated = Movie(id: "unr", title: "Other", folder: "G", topFolder: "G", relativePath: "G/u.mp4", size: 100, studio: "Beta", categories: ["SciFi"], artists: ["Someone Else"])
        let catalog = [p2, p1, rel, unrelated]

        XCTAssertEqual(catalog.seriesList(of: p2).map(\.id), ["p1", "p2"])
        XCTAssertEqual(catalog.prevPart(of: p2)?.id, "p1")
        XCTAssertEqual(catalog.related(to: p1).map(\.id), ["rel"])

        let playlists = ["pl-1": PlaylistRecord(name: "Weekend", items: ["p2", "unr"])]
        XCTAssertEqual(FilmQuery(playlistID: "pl-1").apply(catalog, marks: [:], playlists: playlists).map(\.id), ["unr", "p2"])
    }
}
