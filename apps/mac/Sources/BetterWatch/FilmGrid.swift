import SwiftUI
import AppKit

private let accentColor = NSColor(red: 1, green: 0.64, blue: 0.59, alpha: 1)

struct FilmGrid: View {
    let movies: [Movie]
    let collection: String
    let marks: [String: Mark]
    let positions: [String: ResumePosition]
    let continuing: Bool
    let open: (Movie) -> Void
    let play: (Movie) -> Void
    let toggle: (Movie, WritableKeyPath<Mark,Bool>) -> Void
    let delete: (Movie) -> Void
    var titles: [String: String] = [:]
    var body: some View {
        if movies.isEmpty {
            ScrollView { ContentUnavailableView(continuing ? "No films to continue" : "No films found", systemImage: continuing ? "play.circle" : "magnifyingglass").padding(.top, 90) }
        } else {
            FilmCollection(grid: self)
        }
    }
}

private struct FilmCollection: NSViewRepresentable {
    let grid: FilmGrid
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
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

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        let layout = NSCollectionViewFlowLayout()
        weak var view: FilmCollectionView?
        private(set) var grid: FilmGrid?
        private var ids: [String] = []
        private var observers: [NSObjectProtocol] = []
        override init() {
            layout.minimumInteritemSpacing = 18
            layout.minimumLineSpacing = 24
            layout.sectionInset = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        }
        func update(_ grid: FilmGrid) {
            let previous = self.grid
            self.grid = grid
            guard let view else { return }
            let next = grid.movies.map(\.id)
            if next != ids || previous?.collection != grid.collection || previous?.titles != grid.titles {
                ids = next
                view.reloadData()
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
                return old?.watched != new?.watched || old?.favorite != new?.favorite
            }
        }
        func observe(_ scroll: NSScrollView) {
            scroll.contentView.postsFrameChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resize(scroll.contentView.bounds.width) }
            })
            observers.append(NotificationCenter.default.addObserver(forName: .init("BetterWatchRestoreFocus"), object: nil, queue: .main) { [weak self] note in
                let id = note.object as? String
                MainActor.assumeIsolated { if let id { self?.focus(id) } }
            })
            resize(scroll.contentView.bounds.width)
        }
        func stopObserving() { observers.forEach(NotificationCenter.default.removeObserver); observers = [] }
        private func resize(_ width: CGFloat) {
            guard width > 0 else { return }
            let columns = max(2, Int((width - 48) / 255))
            let cardWidth = ((width - 48 - 18 * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
            let size = NSSize(width: cardWidth, height: FilmCard.height(forWidth: cardWidth))
            if layout.itemSize != size { layout.itemSize = size; layout.invalidateLayout() }
        }
        private func focus(_ id: String) {
            guard let view, let index = ids.firstIndex(of: id) else { return }
            select(index, in: view)
        }
        func select(_ index: Int, in view: NSCollectionView) {
            let path = IndexPath(item: index, section: 0)
            view.window?.makeFirstResponder(view)
            view.selectionIndexPaths = [path]
            view.scrollToItems(at: [path], scrollPosition: .nearestHorizontalEdge)
            refreshFocus()
        }
        func movie(at index: Int) -> Movie? { grid.flatMap { index < $0.movies.count ? $0.movies[index] : nil } }
        func configure(_ card: FilmCard, at index: Int) {
            guard let grid, let movie = movie(at: index) else { return }
            let mark = grid.marks[movie.id]
            card.show(movie, position: grid.positions[movie.id], byline: movie.byline(in: grid.collection, titles: grid.titles), watched: mark?.watched == true, favorite: mark?.favorite == true)
            card.focused = view?.selectionIndexPaths.contains(IndexPath(item: index, section: 0)) == true && view?.isFocused == true
        }
        func refreshFocus() {
            guard let view else { return }
            for case let card as FilmCard in view.visibleItems() {
                card.focused = view.isFocused && view.indexPath(for: card).map { view.selectionIndexPaths.contains($0) } == true
            }
        }
        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { ids.count }
        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let card = collectionView.makeItem(withIdentifier: FilmCard.identifier, for: indexPath) as! FilmCard
            configure(card, at: indexPath.item)
            return card
        }
        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            collectionView.scrollToItems(at: indexPaths, scrollPosition: .nearestHorizontalEdge)
            refreshFocus()
        }
        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) { refreshFocus() }
        func menu(for index: Int) -> NSMenu? {
            guard let grid, let movie = movie(at: index) else { return nil }
            let mark = grid.marks[movie.id] ?? Mark()
            let menu = NSMenu()
            menu.addItem(MenuAction("Quick Look") { grid.open(movie) })
            menu.addItem(MenuAction("Play Film") { grid.play(movie) })
            menu.addItem(.separator())
            menu.addItem(MenuAction(mark.favorite ? "Remove Favorite" : "Favorite") { grid.toggle(movie, \.favorite) })
            menu.addItem(MenuAction(mark.watchLater ? "Remove from Watch Later" : "Watch Later") { grid.toggle(movie, \.watchLater) })
            menu.addItem(MenuAction(mark.watched ? "Mark Unwatched" : "Mark Watched") { grid.toggle(movie, \.watched) })
            menu.addItem(.separator())
            menu.addItem(MenuAction("Delete from Disk…") { grid.delete(movie) })
            return menu
        }
    }
}

final class FilmCollectionView: NSCollectionView {
    fileprivate weak var coordinator: FilmCollection.Coordinator?
    private(set) var isFocused = false
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { isFocused = true; coordinator?.refreshFocus() }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { isFocused = false; coordinator?.refreshFocus() }
        return resigned
    }
    override func mouseDown(with event: NSEvent) {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)), let coordinator, let movie = coordinator.movie(at: path.item) else { return super.mouseDown(with: event) }
        coordinator.select(path.item, in: self)
        coordinator.grid?.open(movie)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49, let path = selectionIndexPaths.first, let coordinator, let movie = coordinator.movie(at: path.item) {
            coordinator.grid?.open(movie)
        } else {
            super.keyDown(with: event)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return coordinator?.menu(for: path.item)
    }
}

private final class MenuAction: NSMenuItem {
    private let run: () -> Void
    init(_ title: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func runAction() { run() }
}

final class FilmCard: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("FilmCard")
    private static let captionFont = NSFont.preferredFont(forTextStyle: .caption1)
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let metaHeight = ceil(captionFont.ascender - captionFont.descender + captionFont.leading)
    private static let symbolSize = NSFont.preferredFont(forTextStyle: .title2).pointSize
    private static let filmSymbol = symbol("film", size: symbolSize, color: .tertiaryLabelColor)
    private static let failedSymbol = symbol("photo.badge.exclamationmark", size: symbolSize, color: .tertiaryLabelColor)
    private static let watchedSymbol = symbol("checkmark.circle.fill", size: captionFont.pointSize, color: accentColor)
    private static let favoriteSymbol = symbol("heart.fill", size: captionFont.pointSize, color: accentColor)
    static func height(forWidth width: CGFloat) -> CGFloat { (width * 9 / 16).rounded() + 7 + 34 + 7 + metaHeight }
    private static func symbol(_ name: String, size: CGFloat, color: NSColor) -> NSImage? {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular)) else { return nil }
        return NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    private let cover = CALayer()
    private let artwork = CALayer()
    private let placeholder = CALayer()
    private let duration = Badge()
    private let subtitles = Badge()
    private let track = CALayer()
    private let progress = CALayer()
    private let titleText = CALayer()
    private let watchedIcon = CALayer()
    private let favoriteIcon = CALayer()
    private let meta = CALayer()
    private let ring = CALayer()
    private var coverTask: Task<Void, Never>?
    private var coverPath: String?
    private var fraction = 0.0
    private var titleString = ""
    private var metaText = ""
    private var textTask: Task<Void, Never>?
    private var textKey = ""

    var focused = false { didSet { if focused != oldValue { ring.isHidden = !focused } } }

    override func loadView() {
        let root = CardView()
        root.wantsLayer = true
        root.layerContentsRedrawPolicy = .never
        root.card = self
        let layer = root.layer!
        layer.masksToBounds = false
        cover.masksToBounds = true
        artwork.contentsGravity = .resizeAspectFill
        placeholder.contentsGravity = .center
        track.backgroundColor = NSColor.gray.cgColor
        progress.backgroundColor = accentColor.cgColor
        track.addSublayer(progress)
        subtitles.text = "English Sub"
        for sublayer in [artwork, placeholder, duration, subtitles, track] { cover.addSublayer(sublayer) }
        watchedIcon.contents = Self.watchedSymbol
        favoriteIcon.contents = Self.favoriteSymbol
        for icon in [watchedIcon, favoriteIcon] { icon.contentsGravity = .resizeAspect }
        ring.borderColor = accentColor.cgColor
        ring.borderWidth = 2
        ring.isHidden = true
        for sublayer in [cover, titleText, watchedIcon, favoriteIcon, meta, ring] { layer.addSublayer(sublayer) }
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.button)
        view = root
        applyAppearance()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverTask?.cancel(); coverTask = nil; coverPath = nil
        textTask?.cancel(); textTask = nil; textKey = ""
        artwork.contents = nil; titleText.contents = nil; meta.contents = nil
        focused = false
    }

    func show(_ movie: Movie, position: ResumePosition?, byline: String, watched: Bool, favorite: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        titleString = movie.displayTitle
        duration.text = movie.minutes
        duration.isHidden = movie.minutes.isEmpty
        subtitles.isHidden = movie.hasEnglishSub != true
        fraction = position?.fraction ?? 0
        track.isHidden = fraction <= 0
        metaText = position?.remaining ?? byline
        watchedIcon.isHidden = !watched
        favoriteIcon.isHidden = !favorite
        loadCover(movie.thumbnail)
        CATransaction.commit()
        view.setAccessibilityLabel("\(movie.displayTitle), \(movie.facts)\(movie.hasEnglishSub == true ? ", English Sub" : "")")
        view.needsLayout = true
    }

    fileprivate func applyAppearance() {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            cover.backgroundColor = NSColor.white.withAlphaComponent(0.045).cgColor
        }
        for text in [titleText, meta] { text.contentsScale = scale }
        view.needsLayout = true
        for badge in [duration, subtitles] { badge.scale = scale }
        for sublayer in [placeholder, watchedIcon, favoriteIcon] { sublayer.contentsScale = scale }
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
                let image = try await Covers.shared.image(path)
                guard !Task.isCancelled, let self, self.coverPath == path else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.artwork.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                self.placeholder.isHidden = true
                CATransaction.commit()
            } catch {
                guard !Task.isCancelled, let self, self.coverPath == path else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true)
                self.placeholder.contents = Self.failedSymbol
                CATransaction.commit()
            }
        }
    }

    fileprivate func layout(in bounds: NSRect) {
        let width = bounds.width
        let coverHeight = (width * 9 / 16).rounded()
        let top = bounds.height
        CATransaction.begin(); CATransaction.setDisableActions(true)
        cover.frame = NSRect(x: 0, y: top - coverHeight, width: width, height: coverHeight)
        artwork.frame = cover.bounds
        placeholder.frame = cover.bounds
        ring.frame = bounds.insetBy(dx: -4, dy: -4)
        duration.place(at: NSPoint(x: width - 6, y: 6), alignRight: true)
        subtitles.place(at: NSPoint(x: 6, y: coverHeight - 6), alignRight: false, fromTop: true)
        track.frame = NSRect(x: 0, y: 0, width: width, height: 3)
        progress.frame = NSRect(x: 0, y: 0, width: width * fraction, height: 3)
        titleText.frame = NSRect(x: 0, y: top - coverHeight - 7 - 34, width: width, height: 34)
        var x: CGFloat = 0
        for icon in [watchedIcon, favoriteIcon] where !icon.isHidden {
            icon.frame = NSRect(x: x, y: 0, width: Self.metaHeight, height: Self.metaHeight)
            x += Self.metaHeight + 5
        }
        meta.frame = NSRect(x: x, y: 0, width: width - x, height: Self.metaHeight)
        CATransaction.commit()
        renderText()
    }

    private func renderText() {
        let scale = titleText.contentsScale, titleSize = titleText.bounds.size, metaSize = meta.bounds.size
        let key = "\(titleString)\u{1}\(metaText)\u{1}\(titleSize)\u{1}\(metaSize)\u{1}\(scale)\u{1}\(view.effectiveAppearance.name.rawValue)"
        guard key != textKey else { return }
        textKey = key
        var colors = (NSColor.labelColor.cgColor, NSColor.secondaryLabelColor.cgColor)
        view.effectiveAppearance.performAsCurrentDrawingAppearance { colors = (NSColor.labelColor.cgColor, NSColor.secondaryLabelColor.cgColor) }
        let title = titleString, metaString = metaText
        nonisolated(unsafe) let inputs = (Self.titleFont, Self.captionFont, colors.0, colors.1)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        titleText.contents = nil; meta.contents = nil
        CATransaction.commit()
        textTask?.cancel()
        textTask = Task { [weak self] in
            let images = await Task.detached(priority: .userInitiated) {
                (TextImage.render(title, font: inputs.0, color: inputs.2, size: titleSize, lines: 2, scale: scale),
                 TextImage.render(metaString, font: inputs.1, color: inputs.3, size: metaSize, lines: 1, scale: scale))
            }.value
            guard !Task.isCancelled, let self, self.textKey == key else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.titleText.contents = images.0; self.meta.contents = images.1
            CATransaction.commit()
        }
    }
}

private final class CardView: NSView {
    weak var card: FilmCard?
    override var wantsUpdateLayer: Bool { true }
    override func layout() { super.layout(); card?.layout(in: bounds) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); card?.applyAppearance() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); card?.applyAppearance() }
    override func accessibilityPerformPress() -> Bool {
        guard let collection = superview as? FilmCollectionView, let card, let path = collection.indexPath(for: card), let coordinator = collection.coordinator, let movie = coordinator.movie(at: path.item) else { return false }
        coordinator.grid?.open(movie)
        return true
    }
}

private final class Badge: CALayer {
    private static let font = NSFont.preferredFont(forTextStyle: .caption1)
    private let label = CATextLayer()
    var text = "" { didSet { label.string = text } }
    var scale: CGFloat = 2 { didSet { label.contentsScale = scale } }
    override init() {
        super.init()
        backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        label.font = Self.font
        label.fontSize = Self.font.pointSize
        label.foregroundColor = NSColor.white.cgColor
        addSublayer(label)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }
    func place(at point: NSPoint, alignRight: Bool, fromTop: Bool = false) {
        let size = (text as NSString).size(withAttributes: [.font: Self.font])
        let textSize = NSSize(width: ceil(size.width), height: ceil(size.height))
        let badge = NSSize(width: textSize.width + 10, height: textSize.height + 4)
        frame = NSRect(x: alignRight ? point.x - badge.width : point.x, y: fromTop ? point.y - badge.height : point.y, width: badge.width, height: badge.height)
        label.frame = NSRect(x: 5, y: 2, width: textSize.width, height: textSize.height)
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
        (string as NSString).draw(with: NSRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: font, .foregroundColor: NSColor(cgColor: color) ?? .labelColor, .paragraphStyle: style])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}
