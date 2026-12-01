import XCTest
@testable import BetterWatch

final class LibraryContractTests: XCTestCase {
    func testSharedNativeLibraryContract() throws {
        let ancestors = sequence(first: URL(fileURLWithPath: #filePath).deletingLastPathComponent()) { url in
            url.path == "/" ? nil : url.deletingLastPathComponent()
        }
        let fixtureURL = try XCTUnwrap(ancestors.map { $0.appendingPathComponent("tests/fixtures/native-library-contract.json") }
            .first { FileManager.default.fileExists(atPath: $0.path) })
        let data = try Data(contentsOf: fixtureURL)
        let fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let movies = try JSONDecoder().decode([Movie].self, from: JSONSerialization.data(withJSONObject: fixture["movies"]!))
        let marks = try JSONDecoder().decode([String: Mark].self, from: JSONSerialization.data(withJSONObject: fixture["marks"]!))
        let lists: [String: SavedList] = ["continuing": .continuing, "favorite": .favorite, "watchLater": .watchLater, "unwatched": .unwatched, "watched": .watched]
        let sorts: [String: Sort] = ["folder": .folder, "duration": .duration, "size": .size, "modified": .modified, "releaseNewest": .releaseNewest, "releaseOldest": .releaseOldest]
        for row in fixture["cases"] as! [[String: Any]] {
            let q = row["query"] as! [String: Any]
            let query = FilmQuery(folder: q["folder"] as? String ?? "", subfolder: q["subfolder"] as? String ?? "",
                search: q["search"] as? String ?? "", artist: q["artist"] as? String ?? "",
                categories: Set(q["categories"] as? [String] ?? []), list: lists[q["list"] as? String ?? ""] ?? .all,
                sort: sorts[q["sort"] as? String ?? ""] ?? .name)
            let positions = try JSONDecoder().decode([String: ResumePosition].self, from: JSONSerialization.data(withJSONObject: row["positions"] ?? fixture["positions"]!))
            let results = query.apply(movies, marks: marks, positions: positions)
            XCTAssertEqual(results.map(\.id), row["expected"] as! [String], row["name"] as! String)
            if let allowed = row["expectedPick"] as? [String] {
                let picked = pickMovie(results, marks: marks, excluding: row["pickExcluding"] as? String)
                if allowed.isEmpty { XCTAssertNil(picked) }
                else { XCTAssertTrue(allowed.contains(try XCTUnwrap(picked).id), row["name"] as! String) }
            }
        }
        for row in fixture["folderBrowser"] as! [[String: Any]] {
            let titles = row["titles"] as? [String: String] ?? [:]
            let scope = try row["movies"].map { try JSONDecoder().decode([Movie].self, from: JSONSerialization.data(withJSONObject: $0)) } ?? movies
            let options = (row["search"] as? String).map { FolderBrowser.matching($0, under: row["root"] as! String, in: scope, titles: titles) } ?? FolderBrowser.children(of: row["parent"] as! String, root: row["root"] as! String, in: scope, titles: titles)
            if let current = row["current"] as? String { XCTAssertEqual(FolderBrowser.level(current, root: row["root"] as! String, in: scope), row["expectedLevel"] as? String, row["name"] as! String) }
            for (folder, home) in row["homes"] as? [String: String] ?? [:] { XCTAssertEqual(FolderBrowser.home(of: folder, root: row["root"] as! String, in: scope), home, row["name"] as! String) }
            if let names = row["expectedNames"] as? [String] { XCTAssertEqual(options.map(\.name), names, row["name"] as! String) }
            let expected = (row["expected"] as! [[Any]]).map { "\($0[0])|\($0[1])|\($0[2] as! Bool)" }
            XCTAssertEqual(options.map { "\($0.path)|\($0.count)|\($0.nested)" }, expected, row["name"] as! String)
        }
        let artists = ArtistIndex(movies)
        for row in fixture["artistIndex"] as! [[String: Any]] {
            XCTAssertEqual(artists.visible(row["search"] as! String), row["expected"] as! [String])
        }
    }
}
