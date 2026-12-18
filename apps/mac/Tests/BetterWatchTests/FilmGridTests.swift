import XCTest
import SwiftUI
import AppKit
@testable import BetterWatch

@MainActor final class FilmGridTests: XCTestCase {
    private func pump() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    private func find(_ view: NSView) -> FilmCollectionView? {
        if let collection = view as? FilmCollectionView { return collection }
        return view.subviews.lazy.compactMap(find).first
    }
    private func click(_ collection: FilmCollectionView, item: Int, type: NSEvent.EventType = .leftMouseDown) -> NSEvent {
        let frame = collection.layoutAttributesForItem(at: IndexPath(item: item, section: 0))!.frame
        let point = collection.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)
        return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: collection.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    private func key(_ characters: String, _ code: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }
    private func selected(_ collection: FilmCollectionView) -> [Int] { collection.selectionIndexPaths.map(\.item).sorted() }

    func testCardsOpenMoveFocusAndRestoreAfterQuickLook() throws {
        let movies = (0..<40).map { Movie(id: "film-\($0)", title: "Fixture \($0)", folder: "Fixture", topFolder: "Fixture", relativePath: "Fixture/\($0).mkv", size: 100, duration: 600) }
        var opened: [String] = [], toggled: [String] = []
        let grid = FilmGrid(movies: movies, marks: [:], positions: [:], continuing: false, open: { opened.append($0.id) }, play: { _ in }, toggle: { movie, _ in toggled.append(movie.id) }, delete: { _ in })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: grid)
        window.contentView?.layoutSubtreeIfNeeded()
        pump()
        let collection = try XCTUnwrap(find(window.contentView!))
        let columns = Int((1100.0 - 48 + 18) / (GridDensity.cinema.minWidth + 18))
        XCTAssertEqual(columns, 3)

        collection.mouseDown(with: click(collection, item: 5))
        collection.mouseUp(with: click(collection, item: 6, type: .leftMouseUp))
        XCTAssertEqual(opened, [], "Releasing over another card cancels the click")
        collection.mouseDown(with: click(collection, item: 0))
        XCTAssertEqual(opened, [], "A card opens on release, not on press")
        collection.mouseUp(with: click(collection, item: 0, type: .leftMouseUp))
        XCTAssertEqual(opened, ["film-0"], "Clicking a card opens Quick Look for that film")
        XCTAssertEqual(selected(collection), [0])
        XCTAssertTrue(window.firstResponder === collection)

        collection.keyDown(with: key(String(UnicodeScalar(NSRightArrowFunctionKey)!), 124))
        XCTAssertEqual(selected(collection), [1], "Right arrow moves focus to the next card")
        collection.keyDown(with: key(String(UnicodeScalar(NSDownArrowFunctionKey)!), 125))
        XCTAssertEqual(selected(collection), [1 + columns], "Down arrow moves focus one row")
        collection.keyDown(with: key(" ", 49))
        XCTAssertEqual(opened.last, "film-\(1 + columns)", "Space opens the focused card")
        collection.keyDown(with: key(String(UnicodeScalar(NSRightArrowFunctionKey)!), 124))
        collection.keyDown(with: key("\r", 36))
        XCTAssertEqual(opened.last, "film-\(2 + columns)", "Return opens the focused card")

        let menu = try XCTUnwrap(collection.menu(for: click(collection, item: 0, type: .rightMouseDown)))
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), ["Quick Look", "Play", "Add to Favorites", "Add to Watch Later", "Mark as Watched", "Delete from Drive…"])
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Add to Favorites"))
        XCTAssertEqual(toggled, ["film-0"], "Context menu actions apply to the card under the pointer")

        window.makeFirstResponder(nil)
        NotificationCenter.default.post(name: .init("BetterWatchRestoreFocus"), object: "film-30")
        XCTAssertEqual(selected(collection), [30], "Closing Quick Look returns focus to its film")
        XCTAssertTrue(window.firstResponder === collection)
    }
}
