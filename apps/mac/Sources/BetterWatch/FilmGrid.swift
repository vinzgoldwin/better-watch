import SwiftUI
import AppKit

private let accentColor = NSColor(accent)

struct FilmGrid: View {
    let movies: [Movie]
    var resetKey = ""
    let marks: [String: Mark]
    let positions: [String: ResumePosition]
    let continuing: Bool
    var density: GridDensity = .cinema
    var artistPhotos: [String: String] = [:]
    var playlists: [Playlist] = []
    var togglePlaylist: (Movie, String) -> Void = { _, _ in }
    let open: (Movie) -> Void
    let play: (Movie) -> Void
    let toggle: (Movie, WritableKeyPath<Mark,Bool>) -> Void
    let delete: (Movie) -> Void
    var clear: (String, () -> Void)? = nil
    var empty: (String, String) = ("No matching films", "magnifyingglass")
    var artist = ""
    var select: (Movie) -> Void = { _ in }
    var body: some View {
        if movies.isEmpty {
            ContentUnavailableView {
                Label(empty.0, systemImage: empty.1)
            } actions: {
                if let clear { Button(action: clear.1) { FilterLabel(title: clear.0) }.buttonStyle(QuietButtonStyle()) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 60)
        } else {
            FilmCollection(grid: self)
        }
    }
}

private struct FilmCollection: NSViewRepresentable {
    let grid: FilmGrid
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = FadingScrollView()
        scroll.wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller?.refusesFirstResponder = true
        let view = FilmCollectionView()
        view.collectionViewLayout = context.coordinator.layout
        view.backgroundColors = [.clear]
        view.isSelectable = true
        view.allowsEmptySelection = true
        view.register(FilmCard.self, forItemWithIdentifier: FilmCard.identifier)
        view.dataSource = context.coordinator
        view.delegate = context.coordinator
        view.coordinator = context.coordinator
        scroll.documentView = view
        context.coordinator.view = view
        context.coordinator.observe(scroll)
        context.coordinator.update(grid)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) { context.coordinator.update(grid) }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) { coordinator.stopObserving() }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
        let layout = NSCollectionViewFlowLayout()
        weak var view: FilmCollectionView?
        private(set) var grid: FilmGrid?
        private var ids: [String] = []
        private var columns = 1
        private var cardWidth: CGFloat = 0
        private var lastDensity: GridDensity = .cinema
        private var twoLineRows: [Int: Bool] = [:]
        private var observers: [NSObjectProtocol] = []
        private var prefetchTask: Task<Void, Never>?
        private var prefetched: [String] = []
        private var scrollOffset: CGFloat = 0
        private var scrollingUp = false
        override init() {
            layout.minimumInteritemSpacing = 18
            layout.minimumLineSpacing = 20
            layout.sectionInset = NSEdgeInsets(top: 14, left: 24, bottom: 24, right: 24)
        }
        func update(_ grid: FilmGrid) {
            let previous = self.grid
            self.grid = grid
            guard let view else { return }
            if grid.density != lastDensity {
                lastDensity = grid.density
                resize(view.enclosingScrollView?.contentView.bounds.width ?? view.bounds.width)
            }
            let next = grid.movies.map(\.id)
            if next != ids || previous?.artist != grid.artist {
                ids = next
                twoLineRows = [:]
                view.reloadData()
                if previous?.resetKey != grid.resetKey { view.scroll(.zero) }
                cancelPrefetch()
                schedulePrefetch()
            } else if previous?.marks.count != grid.marks.count || previous?.positions != grid.positions || marksChanged(previous, grid) {
                for case let card as FilmCard in view.visibleItems() {
                    if let index = view.indexPath(for: card)?.item { configure(card, at: index) }
                }
            }
        }
        private func marksChanged(_ previous: FilmGrid?, _ grid: FilmGrid) -> Bool {
            guard let previous, let view else { return true }
            return view.indexPathsForVisibleItems().contains { path in
                let id = grid.movies[path.item].id
                let old = previous.marks[id], new = grid.marks[id]
                return old?.watched != new?.watched || old?.favorite != new?.favorite || old?.watchLater != new?.watchLater
            }
        }
        func observe(_ scroll: NSScrollView) {
            scroll.contentView.postsFrameChangedNotifications = true
            scroll.contentView.postsBoundsChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled(to: scroll.contentView.bounds.origin.y) }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resize(scroll.contentView.bounds.width) }
            })
            observers.append(NotificationCenter.default.addObserver(forName: .init("BetterWatchSelectFilm"), object: nil, queue: .main) { [weak self] note in
                let id = note.object as? String
                MainActor.assumeIsolated { if let id { self?.focus(id, takeFocus: false) } }
            })
            observers.append(NotificationCenter.default.addObserver(forName: .init("BetterWatchRestoreFocus"), object: nil, queue: .main) { [weak self] note in
                let id = note.object as? String
                MainActor.assumeIsolated { if let id { self?.focus(id) } }
            })
            resize(scroll.contentView.bounds.width)
        }
        func stopObserving() { observers.forEach(NotificationCenter.default.removeObserver); observers = []; cancelPrefetch() }
        private func scrolled(to offset: CGFloat) {
            guard offset != scrollOffset else { return }
            scrollingUp = offset < scrollOffset
            scrollOffset = offset
            schedulePrefetch()
        }
        private func schedulePrefetch() {
            guard prefetchTask == nil else { return }
            prefetchTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                self.prefetchTask = nil
                self.prefetchAhead()
            }
        }
        private func prefetchAhead() {
            guard let grid, let view else { return }
            let visible = view.indexPathsForVisibleItems().map(\.item)
            guard let first = visible.min(), let last = visible.max() else { return }
            let count = min(16, columns * 2)
            let range = (scrollingUp && first > 0 ? (first - count)..<first : (last + 1)..<(last + 1 + count)).clamped(to: 0..<grid.movies.count)
            let paths = grid.movies[range].compactMap(\.thumbnail)
            guard paths != prefetched else { return }
            prefetched = paths
            Task { await Covers.shared.prefetch(paths) }
        }
        private func cancelPrefetch() {
            prefetchTask?.cancel(); prefetchTask = nil
            guard !prefetched.isEmpty else { return }
            let paths = prefetched
            prefetched = []
            Task { await Covers.shared.cancelPrefetch(paths) }
        }
        private func resize(_ width: CGFloat) {
            guard width > 0 else { return }
            let minWidth = grid?.density.minWidth ?? GridDensity.cinema.minWidth
            let spacing: CGFloat = minWidth >= 400 ? 20 : 18
            layout.minimumInteritemSpacing = spacing
            layout.minimumLineSpacing = minWidth >= 300 ? 22 : 16
            let columns = max(2, Int((width - 48 + spacing) / (minWidth + spacing)))
            let cardWidth = ((width - 48 - spacing * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
            guard columns != self.columns || cardWidth != self.cardWidth else { return }
            self.columns = columns; self.cardWidth = cardWidth; twoLineRows = [:]
            layout.invalidateLayout()
        }
        func collectionView(_ collectionView: NSCollectionView, layout collectionViewLayout: NSCollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> NSSize {
            guard let grid, cardWidth > 0 else { return NSSize(width: 300, height: FilmCard.height(forWidth: 300, lines: 2)) }
            let row = indexPath.item / columns
            let twoLines = twoLineRows[row] ?? {
                let range = (row * columns)..<min(grid.movies.count, (row + 1) * columns)
                let value = grid.movies[range].contains { FilmCard.wraps($0.displayTitle, width: cardWidth) }
                twoLineRows[row] = value
                return value
            }()
            return NSSize(width: cardWidth, height: FilmCard.height(forWidth: cardWidth, lines: twoLines ? 2 : 1))
        }
        private func focus(_ id: String, takeFocus: Bool = true) {
            guard let view, let index = ids.firstIndex(of: id) else { return }
            select(index, in: view, takeFocus: takeFocus)
        }
        func select(_ index: Int, in view: NSCollectionView, takeFocus: Bool = true) {
            if let movie = movie(at: index) { grid?.select(movie) }
            let path = IndexPath(item: index, section: 0)
            if takeFocus { view.window?.makeFirstResponder(view) }
            view.selectionIndexPaths = [path]
            view.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            refreshFocus()
        }
        func movie(at index: Int) -> Movie? { grid.flatMap { index < $0.movies.count ? $0.movies[index] : nil } }
        func configure(_ card: FilmCard, at index: Int) {
            guard let grid, let movie = movie(at: index) else { return }
            let mark = grid.marks[movie.id]
            let lead = (movie.artists ?? []).first(where: { $0 != grid.artist })
            let portrait = lead.flatMap { grid.artistPhotos[$0] }
            card.show(movie, position: grid.positions[movie.id], continuing: grid.continuing, byline: movie.byline(excluding: grid.artist), portraitPath: portrait, watched: mark?.watched == true, favorite: mark?.favorite == true, later: mark?.watchLater == true)
            card.focused = view?.selectionIndexPaths.contains(IndexPath(item: index, section: 0)) == true && view?.showsFocus == true
        }
        func refreshFocus() {
            guard let view else { return }
            for case let card as FilmCard in view.visibleItems() {
                card.focused = view.showsFocus && view.indexPath(for: card).map { view.selectionIndexPaths.contains($0) } == true
            }
        }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { ids.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let card = collectionView.makeItem(withIdentifier: FilmCard.identifier, for: indexPath) as! FilmCard
            configure(card, at: indexPath.item)
            return card
        }
        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            if let index = indexPaths.first?.item, let movie = movie(at: index) { grid?.select(movie) }
            collectionView.scrollToItems(at: indexPaths, scrollPosition: .nearestHorizontalEdge)
            refreshFocus()
        }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { refreshFocus() }
        func menu(for index: Int) -> NSMenu? {
            guard let grid, let movie = movie(at: index) else { return nil }
            let mark = grid.marks[movie.id] ?? Mark()
            let menu = NSMenu()
            menu.addItem(MenuAction("Quick Look", key: " ", modifiers: []) { grid.open(movie) })
            let start = ResumePosition.validStart(grid.positions[movie.id])
            menu.addItem(MenuAction(start > 0 ? "Resume from " + timestamp(Int(start)) : "Play") { grid.play(movie) })
            menu.addItem(.separator())
            menu.addItem(MenuAction(Mark.actionTitle(\.favorite, active: mark.favorite), key: "d") { grid.toggle(movie, \.favorite) })
            menu.addItem(MenuAction(Mark.actionTitle(\.watchLater, active: mark.watchLater), key: "l") { grid.toggle(movie, \.watchLater) })
            menu.addItem(MenuAction(Mark.actionTitle(\.watched, active: mark.watched), key: "u", modifiers: [.command, .shift]) { grid.toggle(movie, \.watched) })
            if !grid.playlists.isEmpty {
                let subItem = NSMenuItem(title: "Playlists", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for playlist in grid.playlists {
                    let item = MenuAction(playlist.name) { grid.togglePlaylist(movie, playlist.id) }
                    item.state = playlist.items.contains(movie.id) ? .on : .off
                    sub.addItem(item)
                }
                subItem.submenu = sub
                menu.addItem(subItem)
            }
            menu.addItem(.separator())
            menu.addItem(MenuAction("Delete from Drive…") { grid.delete(movie) })
            return menu
        }
    }
}

final class FadingScrollView: NSScrollView {
    private let fade = CAGradientLayer()
    override func layout() {
        super.layout()
        guard let layer, bounds.height > 0 else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fade.frame = layer.bounds
        fade.colors = [NSColor.black.withAlphaComponent(0).cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
        fade.locations = [0, NSNumber(value: Double(12 / bounds.height)), 1]
        fade.startPoint = CGPoint(x: 0.5, y: layer.isGeometryFlipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: layer.isGeometryFlipped ? 1 : 0)
        layer.mask = fade
        CATransaction.commit()
    }
}

final class FilmCollectionView: NSCollectionView {
    fileprivate weak var coordinator: FilmCollection.Coordinator?
    private(set) var isFocused = false
    var showsFocus: Bool { isFocused && window?.isKeyWindow == true && window?.attachedSheet == nil }
    private var sheetObservers: [NSObjectProtocol] = []
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sheetObservers.forEach(NotificationCenter.default.removeObserver)
        sheetObservers = [NSWindow.willBeginSheetNotification, NSWindow.didEndSheetNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in DispatchQueue.main.async { MainActor.assumeIsolated { self?.clearHover(); self?.coordinator?.refreshFocus() } } }
        } + [NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.clearHover(); self?.coordinator?.refreshFocus() } },
             NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.coordinator?.refreshFocus() } }]
    }
    func clearHover() { for case let card as FilmCard in visibleItems() { card.hovered = false } }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        guard accepted else { return false }
        isFocused = true
        if selectionIndexPaths.isEmpty, NSApp.currentEvent?.type == .keyDown, let first = indexPathsForVisibleItems().map(\.item).min() { coordinator?.select(first, in: self, takeFocus: false) }
        coordinator?.refreshFocus()
        return true
    }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isFocused = false; coordinator?.refreshFocus() }
        return resigned
    }
    private var pressed: IndexPath?
    override func mouseDown(with event: NSEvent) {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let coordinator, let movie = coordinator.movie(at: path.item) else { return super.mouseDown(with: event) }
        if let card = item(at: path) as? FilmCard, let key = card.toggle(at: card.view.convert(event.locationInWindow, from: nil)) { coordinator.grid?.toggle(movie, key); return }
        coordinator.select(path.item, in: self)
        pressed = path
        (item(at: path) as? FilmCard)?.pressed = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard let pressed else { return }
        (item(at: pressed) as? FilmCard)?.pressed = indexPathForItem(at: convert(event.locationInWindow, from: nil)) == pressed
    }
    override func mouseUp(with event: NSEvent) {
        guard let path = pressed else { return super.mouseUp(with: event) }
        pressed = nil
        (item(at: path) as? FilmCard)?.pressed = false
        if indexPathForItem(at: convert(event.locationInWindow, from: nil)) == path, let movie = coordinator?.movie(at: path.item) { coordinator?.grid?.open(movie) }
    }
    override func keyDown(with event: NSEvent) {
        if [49, 36, 76].contains(event.keyCode), let path = selectionIndexPaths.first, let coordinator, let movie = coordinator.movie(at: path.item) {
            coordinator.grid?.open(movie)
        } else {
            super.keyDown(with: event)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let coordinator else { return nil }
        coordinator.select(path.item, in: self)
        return coordinator.menu(for: path.item)
    }
}

final class MenuAction: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: key)
        keyEquivalentModifierMask = modifiers
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func runAction() { run() }
}

final class FilmCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FilmCard")
    private static let captionFont = NSFont.systemFont(ofSize: 12)
    private static let rightFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    private static let ccFont = NSFont.systemFont(ofSize: 10.5, weight: .bold)
    private static let titleFont = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
    private static let metaHeight = max(16, ceil(captionFont.ascender - captionFont.descender + captionFont.leading))
    private static let avatarSize: CGFloat = 16
    private static let symbolSize = NSFont.preferredFont(forTextStyle: .title2).pointSize
    private static let filmSymbol = symbol("film", size: symbolSize, color: NSColor.white.withAlphaComponent(0.28))
    private static let failedSymbol = symbol("photo.badge.exclamationmark", size: symbolSize, color: NSColor.white.withAlphaComponent(0.28))
    private static let watchedSymbol = symbol("checkmark", size: 11, color: .white, weight: .bold)
    private static let favoriteSymbol = symbol("heart.fill", size: 11, color: .white)
    private static let laterSymbol = symbol("clock.fill", size: 11, color: .white)
    private static let plateColor = NSColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 0.78).cgColor
    private static let toggleKeys: [WritableKeyPath<Mark, Bool>] = [\.favorite, \.watchLater, \.watched]
    private static let toggleSymbols = ["heart", "clock", "checkmark.circle"].map { name in
        (symbol(name, size: 12, color: .white, weight: .medium), symbol(name + ".fill", size: 12, color: accentColor, weight: .medium))
    }
    private static let titleLine = ceil(titleFont.ascender - titleFont.descender + titleFont.leading)
    static func height(forWidth width: CGFloat, lines: Int) -> CGFloat { (width * 9 / 16).rounded() + 8 + titleLine * CGFloat(lines) + 4 + metaHeight }
    static func wraps(_ title: String, width: CGFloat) -> Bool { titleHeight(title, width: width) > titleLine }
    private static func fitted(_ text: String, width: CGFloat, prefix: String) -> String {
        func size(_ string: String) -> CGFloat { (string as NSString).size(withAttributes: [.font: captionFont]).width }
        if !prefix.isEmpty { return text.isEmpty ? prefix : prefix + ", " + fitted(text, width: width - size(prefix + ", "), prefix: "") }
        guard width > 0, size(text) > width, let range = text.range(of: ", ", options: .backwards), text[range.upperBound...].count == 4, Int(text[range.upperBound...]) != nil else { return text }
        let year = text[range.lowerBound...]
        var names = text[..<range.lowerBound].components(separatedBy: ", ")
        let total = names.count
        func line(_ shown: [String]) -> String { shown.joined(separator: ", ") + (shown.count < total ? " +\(total - shown.count)" : "") + year }
        while names.count > 1, size(line(names)) > width { names.removeLast() }
        if size(line(names)) <= width { return line(names) }
        var people = names[0]
        while !people.isEmpty, size(people + "…" + year) > width { people.removeLast() }
        return people.trimmingCharacters(in: .whitespaces) + "…" + year
    }
    private static func symbol(_ name: String, size: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return nil }
        return NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    private let lift = CALayer()
    private let cover = CALayer()
    private let artwork = CALayer()
    private let scrubArtwork = CALayer()
    private let scrubTrack = CALayer()
    private let scrubFill = CALayer()
    private let placeholder = CALayer()
    private let track = CALayer()
    private let progress = CALayer()
    private let titleText = CALayer()
    private let avatar = CALayer()
    private let watchedIcon = CALayer()
    private let favoriteIcon = CALayer()
    private let laterIcon = CALayer()
    private let meta = CALayer()
    private let rightMeta = CALayer()
    private let ring = CALayer()
    private let toggles = (0..<3).map { _ in CALayer() }
    private var mark = Mark()
    var hovered = false {
        didSet {
            if hovered != oldValue {
                if !hovered { endScrub() }
                updateLift()
            }
        }
    }
    var pressed = false { didSet { if pressed != oldValue { updateLift() } } }
    private var movieId: String?
    private var spriteImage: CGImage?
    private var spriteTask: Task<Void, Never>?
    private var scrubFraction: CGFloat?
    private var coverTask: Task<Void, Never>?
    private var coverPath: String?
    private var portraitTask: Task<Void, Never>?
    private var portraitPath: String?
    private var hasPortrait = false
    private var fraction = 0.0
    private var titleString = ""
    private var metaText = ""
    private var durationText = ""
    private var hasCC = false
    private var textTask: Task<Void, Never>?
    private var textKey = ""

    var focused = false { didSet { if focused != oldValue { updateRing(); renderText() } } }
    private func updateRing() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.isHidden = !focused
        CATransaction.commit()
    }
    private func updateLift() {
        CATransaction.begin(); CATransaction.setAnimationDuration(0.14); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        let scale: CGFloat = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : pressed ? 0.985 : hovered ? 1.025 : 1
        lift.transform = CATransform3DMakeScale(scale, scale, 1)
        lift.shadowOpacity = hovered && !pressed ? 0.55 : 0
        cover.opacity = pressed ? 0.85 : 1
        cover.borderColor = NSColor.white.withAlphaComponent(hovered ? 0.28 : 0.06).cgColor
        for toggle in toggles { toggle.opacity = hovered ? 1 : 0 }
        for icon in [favoriteIcon, laterIcon, watchedIcon] { icon.opacity = hovered ? 0 : 1 }
        CATransaction.commit()
    }

    override func loadView() {
        let root = CardView()
        root.wantsLayer = true
        root.layerContentsRedrawPolicy = .never
        root.card = self
        let layer = root.layer!
        layer.masksToBounds = false
        cover.masksToBounds = true
        cover.cornerRadius = 8
        cover.cornerCurve = .continuous
        cover.borderWidth = 1
        cover.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
        lift.shadowColor = NSColor.black.cgColor
        lift.shadowOffset = CGSize(width: 0, height: -12)
        lift.shadowRadius = 14
        lift.shadowOpacity = 0
        lift.addSublayer(cover)
        artwork.contentsGravity = .resizeAspectFill
        scrubArtwork.contentsGravity = .resizeAspectFill
        scrubArtwork.isHidden = true
        scrubTrack.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        scrubFill.backgroundColor = accentColor.cgColor
        scrubTrack.addSublayer(scrubFill)
        scrubTrack.isHidden = true
        placeholder.contentsGravity = .center
        track.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        progress.backgroundColor = accentColor.cgColor
        track.addSublayer(progress)
        watchedIcon.contents = Self.watchedSymbol
        favoriteIcon.contents = Self.favoriteSymbol
        laterIcon.contents = Self.laterSymbol
        for icon in [watchedIcon, favoriteIcon, laterIcon] { icon.contentsGravity = .center; icon.backgroundColor = Self.plateColor; icon.cornerRadius = 5; icon.cornerCurve = .continuous }
        for toggle in toggles { toggle.contentsGravity = .center; toggle.backgroundColor = Self.plateColor; toggle.cornerRadius = 6; toggle.cornerCurve = .continuous; toggle.opacity = 0 }
        for sublayer in [artwork, scrubArtwork, placeholder, favoriteIcon, laterIcon, watchedIcon, track, scrubTrack] + toggles { cover.addSublayer(sublayer) }
        avatar.contentsGravity = .resizeAspectFill
        avatar.masksToBounds = true
        avatar.cornerRadius = Self.avatarSize / 2
        avatar.isHidden = true
        ring.borderColor = accentColor.cgColor
        ring.borderWidth = 2
        ring.cornerRadius = 13
        ring.cornerCurve = .continuous
        ring.isHidden = true
        for sublayer in [lift, titleText, avatar, meta, rightMeta, ring] { layer.addSublayer(sublayer) }
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.button)
        view = root
        applyAppearance()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        endScrub()
        movieId = nil; spriteImage = nil
        coverTask?.cancel(); coverTask = nil; coverPath = nil
        portraitTask?.cancel(); portraitTask = nil; portraitPath = nil; hasPortrait = false
        textTask?.cancel(); textTask = nil; textKey = ""
        artwork.contents = nil; avatar.contents = nil; avatar.isHidden = true
        titleText.contents = nil; meta.contents = nil; rightMeta.contents = nil
        focused = false
        hovered = false
        pressed = false
    }

    func show(_ movie: Movie, position: ResumePosition?, continuing: Bool, byline: String, portraitPath: String?, watched: Bool, favorite: Bool, later: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if movieId != movie.id {
            endScrub()
            movieId = movie.id
            spriteImage = nil
        }
        titleString = movie.displayTitle
        let resumes = position.map { ResumePosition.validStart($0) > 0 } == true
        let remaining = continuing && resumes ? position?.remaining : nil
        durationText = remaining ?? movie.minutes
        hasCC = movie.hasEnglishSub == true
        fraction = position?.fraction ?? 0
        track.isHidden = fraction <= 0
        metaText = byline
        watchedIcon.isHidden = !watched
        favoriteIcon.isHidden = !favorite
        laterIcon.isHidden = !later || (continuing && resumes)
        mark = Mark(); mark.favorite = favorite; mark.watchLater = later; mark.watched = watched
        for (index, toggle) in toggles.enumerated() { toggle.contents = mark[keyPath: Self.toggleKeys[index]] ? Self.toggleSymbols[index].1 : Self.toggleSymbols[index].0 }
        loadCover(movie.thumbnail)
        loadPortrait(portraitPath)
        CATransaction.commit()
        let marks = [favorite ? "Favorite" : "", later && laterIcon.isHidden == false ? "Watch Later" : "", watched ? "Watched" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
        view.toolTip = [movie.displayTitle, byline, durationText, marks].filter { !$0.isEmpty }.joined(separator: "\n")
        view.setAccessibilityLabel("\(movie.displayTitle), \(movie.facts)\(movie.hasEnglishSub == true ? ", English subtitles" : "")")
        view.needsLayout = true
    }

    fileprivate func applyAppearance() {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            cover.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        }
        for text in [titleText, meta, rightMeta] { text.contentsScale = scale }
        view.needsLayout = true
        for sublayer in [placeholder, watchedIcon, favoriteIcon, laterIcon] + toggles { sublayer.contentsScale = scale }
    }

    private func loadCover(_ path: String?) {
        guard path != coverPath else { return }
        coverTask?.cancel()
        coverPath = path
        artwork.contents = nil
        placeholder.contents = Self.filmSymbol
        placeholder.isHidden = false
        guard let path else { return }
        coverTask = Task { [weak self] in
            do {
                let started = Date()
                let image = try await Covers.shared.image(path)
                guard !Task.isCancelled, let self, self.coverPath == path else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.artwork.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                self.placeholder.isHidden = true
                CATransaction.commit()
                if Date().timeIntervalSince(started) > 0.05 {
                    let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.15
                    self.artwork.add(fade, forKey: "fade")
                }
            } catch {
                guard !Task.isCancelled, let self, self.coverPath == path else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.placeholder.contents = Self.failedSymbol
                CATransaction.commit()
            }
        }
    }

    private func loadPortrait(_ path: String?) {
        guard path != portraitPath else { return }
        portraitTask?.cancel()
        portraitPath = path
        avatar.contents = nil
        hasPortrait = false
        avatar.isHidden = true
        guard let path else { return }
        portraitTask = Task { [weak self] in
            guard let image = try? await Portraits.shared.image(path) else { return }
            guard !Task.isCancelled, let self, self.portraitPath == path else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.avatar.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            self.hasPortrait = true
            self.avatar.isHidden = false
            CATransaction.commit()
            self.view.needsLayout = true
        }
    }

    private func rightMetaWidth() -> CGFloat {
        var total: CGFloat = 0
        if hasCC { total += ceil(("CC" as NSString).size(withAttributes: [.font: Self.ccFont]).width) }
        if !durationText.isEmpty {
            if total > 0 { total += 6 }
            total += ceil((durationText as NSString).size(withAttributes: [.font: Self.rightFont]).width)
        }
        return total
    }

    fileprivate func layout(in bounds: NSRect) {
        let width = bounds.width
        let coverHeight = (width * 9 / 16).rounded()
        let top = bounds.height
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let coverFrame = NSRect(x: 0, y: top - coverHeight, width: width, height: coverHeight)
        lift.transform = CATransform3DIdentity
        lift.frame = coverFrame
        lift.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: coverFrame.size), cornerWidth: 8, cornerHeight: 8, transform: nil)
        cover.frame = lift.bounds
        artwork.frame = cover.bounds
        scrubArtwork.frame = cover.bounds
        scrubTrack.frame = NSRect(x: 0, y: 0, width: width, height: 3)
        placeholder.frame = cover.bounds
        var x: CGFloat = 8
        for icon in [favoriteIcon, laterIcon, watchedIcon] where !icon.isHidden {
            icon.frame = NSRect(x: x, y: coverHeight - 8 - 22, width: 22, height: 22)
            x += 22 + 4
        }
        for (index, toggle) in toggles.enumerated() { toggle.frame = NSRect(x: width - 32 - CGFloat(2 - index) * 28, y: coverHeight - 8 - 24, width: 24, height: 24) }
        track.frame = NSRect(x: 0, y: 0, width: width, height: 3)
        progress.frame = NSRect(x: 0, y: 0, width: fraction > 0 ? max(14, width * fraction) : 0, height: 3)
        let titleHeight = Self.titleHeight(titleString, width: width)
        titleText.frame = NSRect(x: 0, y: top - coverHeight - 8 - titleHeight, width: width, height: titleHeight)
        let metaY = titleText.frame.minY - 4 - Self.metaHeight
        let rightW = rightMetaWidth()
        let rightSpace = rightW > 0 ? rightW + 8 : 0
        let leftX: CGFloat = hasPortrait ? Self.avatarSize + 6 : 0
        avatar.frame = NSRect(x: 0, y: metaY + (Self.metaHeight - Self.avatarSize) / 2, width: Self.avatarSize, height: Self.avatarSize)
        meta.frame = NSRect(x: leftX, y: metaY, width: max(0, width - leftX - rightSpace), height: Self.metaHeight)
        rightMeta.frame = NSRect(x: width - rightW, y: metaY, width: rightW, height: Self.metaHeight)
        ring.frame = coverFrame.insetBy(dx: -5, dy: -5)
        updateLift()
        CATransaction.commit()
        renderText()
    }

    func toggle(at point: NSPoint) -> WritableKeyPath<Mark, Bool>? {
        guard hovered, let root = view.layer else { return nil }
        return toggles.firstIndex { $0.contains($0.convert(point, from: root)) }.map { Self.toggleKeys[$0] }
    }

    fileprivate func hoverMoved(to point: NSPoint) {
        guard hovered, let id = movieId, let root = view.layer else { return }
        let local = cover.convert(point, from: root)
        guard cover.bounds.contains(local), cover.bounds.width > 0 else { endScrub(); return }
        if toggles.contains(where: { $0.contains($0.convert(point, from: root)) }) { return }
        let frac = max(0, min(0.999, local.x / cover.bounds.width))
        scrubFraction = frac
        if let sprite = spriteImage {
            applyScrub(sprite, fraction: frac)
            return
        }
        guard spriteTask == nil else { return }
        spriteTask = Task { [weak self] in
            if let cached = await Sprites.shared.cached(id) {
                guard !Task.isCancelled, let self, self.hovered, self.movieId == id else { return }
                self.spriteImage = cached
                if let f = self.scrubFraction { self.applyScrub(cached, fraction: f) }
                return
            }
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self, self.hovered, self.movieId == id else { return }
            guard let loaded = try? await Sprites.shared.image(id) else { return }
            guard !Task.isCancelled, self.hovered, self.movieId == id else { return }
            self.spriteImage = loaded
            if let f = self.scrubFraction { self.applyScrub(loaded, fraction: f) }
        }
    }

    private func applyScrub(_ sprite: CGImage, fraction: CGFloat) {
        let index = max(0, min(SpriteSheet.count - 1, Int(fraction * CGFloat(SpriteSheet.count))))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        scrubArtwork.contents = sprite
        scrubArtwork.contentsRect = SpriteSheet.normalizedRect(for: index, flipped: false)
        scrubArtwork.isHidden = false
        scrubTrack.isHidden = false
        scrubFill.frame = NSRect(x: 0, y: 0, width: max(8, cover.bounds.width * fraction), height: 3)
        CATransaction.commit()
    }

    private func endScrub() {
        spriteTask?.cancel(); spriteTask = nil
        scrubFraction = nil
        CATransaction.begin(); CATransaction.setDisableActions(true)
        scrubArtwork.isHidden = true
        scrubTrack.isHidden = true
        CATransaction.commit()
    }

    private static func titleHeight(_ title: String, width: CGFloat) -> CGFloat {
        guard width > 0, !title.isEmpty else { return titleLine }
        return titleWidth(title) > width ? titleLine * 2 : titleLine
    }
    private static var titleWidths: [String: CGFloat] = [:]
    private static func titleWidth(_ title: String) -> CGFloat {
        if let width = titleWidths[title] { return width }
        let width = (title as NSString).size(withAttributes: [.font: titleFont]).width
        titleWidths[title] = width
        return width
    }

    private func renderText() {
        let scale = titleText.contentsScale, titleSize = titleText.bounds.size, metaSize = meta.bounds.size, rightSize = rightMeta.bounds.size
        let key = "\(focused)\u{1}\(titleString)\u{1}\(metaText)\u{1}\(hasCC)\u{1}\(durationText)\u{1}\(titleSize)\u{1}\(metaSize)\u{1}\(rightSize)\u{1}\(scale)\u{1}\(view.effectiveAppearance.name.rawValue)"
        guard key != textKey else { return }
        textKey = key
        var colors = (NSColor.labelColor.cgColor, NSColor.secondaryLabelColor.cgColor)
        view.effectiveAppearance.performAsCurrentDrawingAppearance { colors = (focused ? accentColor.cgColor : NSColor.labelColor.cgColor, NSColor.secondaryLabelColor.cgColor) }
        let title = titleString, metaString = Self.fitted(metaText, width: metaSize.width, prefix: "")
        let cc = hasCC, dur = durationText
        nonisolated(unsafe) let inputs = (Self.titleFont, Self.captionFont, Self.ccFont, Self.rightFont, colors.0, colors.1, accentColor.cgColor)
        textTask?.cancel()
        textTask = Task { [weak self] in
            let images = await Task.detached(priority: .userInitiated) {
                (TextImage.render(title, font: inputs.0, color: inputs.4, size: titleSize, lines: 2, scale: scale),
                 TextImage.render(metaString, font: inputs.1, color: inputs.5, size: metaSize, lines: 1, scale: scale),
                 TextImage.renderRight(cc: cc, duration: dur, ccFont: inputs.2, durFont: inputs.3, ccColor: inputs.6, durColor: inputs.5, size: rightSize, scale: scale))
            }.value
            guard !Task.isCancelled, let self, self.textKey == key else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.titleText.contents = images.0; self.meta.contents = images.1; self.rightMeta.contents = images.2
            CATransaction.commit()
        }
    }
}

private final class CardView: NSView {
    weak var card: FilmCard?
    override var wantsUpdateLayer: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { card?.hovered = true }
    override func mouseMoved(with event: NSEvent) { card?.hoverMoved(to: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { card?.hovered = false }
    override func layout() { super.layout(); card?.layout(in: bounds) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); card?.applyAppearance() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); card?.applyAppearance() }
    override func accessibilityPerformPress() -> Bool {
        guard let collection = superview as? FilmCollectionView, let card, let path = collection.indexPath(for: card), let coordinator = collection.coordinator, let movie = coordinator.movie(at: path.item) else { return false }
        coordinator.grid?.open(movie)
        return true
    }
}

private enum TextImage {
    static func render(_ string: String, font: NSFont, color: CGColor, size: NSSize, lines: Int, scale: CGFloat) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard !string.isEmpty, width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let drawY: CGFloat = lines == 1 ? max(0, (size.height - ceil(font.ascender - font.descender)) / 2) : 0
        (string as NSString).draw(with: NSRect(x: 0, y: drawY, width: size.width, height: size.height - drawY), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .labelColor, .paragraphStyle: style])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
    static func renderRight(cc: Bool, duration: String, ccFont: NSFont, durFont: NSFont, ccColor: CGColor, durColor: CGColor, size: NSSize, scale: CGFloat) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard (cc || !duration.isEmpty), width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        var x: CGFloat = 0
        if cc {
            let s = "CC" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: ccFont, .foregroundColor: NSColor(cgColor: ccColor) ?? .labelColor]
            let measured = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: x, y: max(0, (size.height - measured.height) / 2)), withAttributes: attrs)
            x += ceil(measured.width) + 6
        }
        if !duration.isEmpty {
            let s = duration as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: durFont, .foregroundColor: NSColor(cgColor: durColor) ?? .secondaryLabelColor]
            let measured = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: x, y: max(0, (size.height - measured.height) / 2)), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
