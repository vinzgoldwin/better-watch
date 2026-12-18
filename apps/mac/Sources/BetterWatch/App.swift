import SwiftUI
import AppKit

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: Store?
    private var finishing = false
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard !finishing, let store, store.phase != .stopped else { return .terminateNow }

        Task { let stopped = await store.stop(); finishing = stopped; sender.reply(toApplicationShouldTerminate:stopped) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
@main struct BetterWatchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store()
    private func markCommand(_ key: WritableKeyPath<Mark, Bool>, _ letter: KeyEquivalent, modifiers: EventModifiers = .command) -> some View {
        Button(Mark.actionTitle(key, active: store.markTarget.map { (store.marks[$0.id] ?? Mark())[keyPath: key] } ?? false)) { if let movie = store.markTarget { store.toggle(movie, key) } }
            .keyboardShortcut(letter, modifiers: modifiers).disabled(store.markTarget == nil)
    }
    var body: some Scene {
        Window("Better Watch", id:"library") {
            RootView().environmentObject(store).preferredColorScheme(.dark).frame(minWidth:900,minHeight:580)
                .background(WindowCloseGuard().frame(width:0,height:0))
                .onAppear { delegate.store = store }
        }.defaultSize(width:1380,height:860)
            .windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(replacing:.newItem) {}
                CommandGroup(after:.textEditing) { Button(store.showArtists ? "Search Artists" : "Search Films") { NotificationCenter.default.post(name:.init("BetterWatchSearch"),object:nil) }.keyboardShortcut("f").disabled(store.phase != .running) }
                CommandMenu("Film") {
                    markCommand(\.favorite, "d")
                    markCommand(\.watchLater, "l")
                    markCommand(\.watched, "u", modifiers: [.command, .shift])
                }
                CommandGroup(before:.toolbar) {
                    Button("Larger Covers") { store.stepDensity(-1) }.keyboardShortcut("+", modifiers: .command).disabled(store.showArtists || store.phase != .running || store.density == .large)
                    Button("Smaller Covers") { store.stepDensity(1) }.keyboardShortcut("-", modifiers: .command).disabled(store.showArtists || store.phase != .running || store.density == .compact)
                    Button("Shuffle Films") { store.shuffleGrid() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(store.showArtists || store.phase != .running)
                    Divider()
                    Menu("Sort By") {
                        ForEach(Sort.available(for: store.filtered, keeping: store.query.sort)) { sort in
                            Toggle(sort.rawValue, isOn: Binding(get: { store.query.sort == sort }, set: { if $0 { if sort == .shuffle { store.shuffleGrid() } else { store.query.sort = sort; store.query.sortReversed = false } } }))
                        }
                    }.disabled(store.showArtists || store.phase != .running)
                    Menu("Categories") {
                        ForEach(store.categoryOptions, id: \.key) { option in
                            Toggle(option.name, isOn: Binding(get: { store.query.categories.contains(option.key) }, set: { _ in store.toggleCategory(option.key) }))
                        }
                        Divider()
                        Button("All Categories") { store.query.categories = [] }.disabled(store.query.categories.isEmpty)
                    }.disabled(store.showArtists || store.phase != .running || store.categoryOptions.isEmpty)
                    Divider()
                }
                CommandMenu("Go") {
                    Group {
                        ForEach(Array(SavedList.allCases.enumerated()), id: \.element) { index, list in
                            Button(list.rawValue) { store.showLibrary(); store.chooseList(list) }.keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                        }
                        Button("Artists") { store.showLibrary(); store.showArtists = true }.keyboardShortcut("7", modifiers: [.command, .option])
                        if !store.folders.isEmpty {
                            Divider()
                            ForEach(store.folders, id: \.self) { folder in Button(folder) { store.showLibrary(); store.chooseFolder(folder) } }
                        }
                    }.disabled(store.phase != .running)
                }
                CommandMenu("Playback") {
                    if let playback = store.playback { PlaybackCommands(playback: playback) }
                    else {
                        Group { Button("Play") {}; Button("Back 5 Seconds") {}; Button("Forward 5 Seconds") {}; Button("Mute") {} }.disabled(true)
                    }
                    Divider()
                    Button("Library", action: store.showLibrary).keyboardShortcut("0")
                    ForEach(0..<3) { index in
                        Button(index < store.playbacks.count ? store.playbacks[index].movie.displayTitle : "Film Tab \(index + 1)") { store.selectPlayback(at: index) }
                            .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
                            .disabled(index >= store.playbacks.count)
                    }
                    Divider()
                    Button("Close Tab", action: store.closeCurrentPlayback).keyboardShortcut("w")
                        .disabled(store.playback == nil)
                    Button("Close Other Tabs", action: store.closeOtherPlaybacks).keyboardShortcut("w", modifiers: [.command, .option])
                        .disabled(store.playback == nil || store.playbacks.count < 2)
                }
                CommandMenu("Tools") { LibraryCommands(store: store) }
            }
    }
}

struct PlaybackCommands: View {
    @ObservedObject var playback: Playback
    var body: some View {
        Group {
            Button(playback.ended ? "Replay" : playback.paused ? "Play" : "Pause") { playback.togglePause() }
            Button("Back 5 Seconds") { playback.seek(by: -5) }
            Button("Forward 5 Seconds") { playback.seek(by: 5) }
            Button(playback.muted || playback.volume == 0 ? "Unmute" : "Mute") { playback.toggleSound() }
        }.disabled(!playback.loaded || playback.error != nil)
    }
}

// Keep the library window alive when the user cancels Quit or shutdown fails.
// Forward SwiftUI's other window callbacks to its original delegate.
struct WindowCloseGuard: NSViewRepresentable {
    final class Probe: NSView {
        var attach: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if let window { attach?(window) } }
    }
    final class Coordinator: NSObject, NSWindowDelegate {
        weak var original: NSWindowDelegate?
        func windowShouldClose(_ sender: NSWindow) -> Bool { NSApp.terminate(nil); return false }
        func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
            var options = original?.window?(window, willUseFullScreenPresentationOptions: proposedOptions) ?? proposedOptions
            // Let AppKit reveal the title bar and toolbar together on top-edge hover.
            options.remove(.hideMenuBar)
            options.formUnion([.fullScreen, .autoHideMenuBar, .autoHideToolbar])
            return options
        }
        override func responds(to selector: Selector!) -> Bool { super.responds(to: selector) || (original?.responds(to: selector) ?? false) }
        override func forwardingTarget(for selector: Selector!) -> Any? { original }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.attach = { [weak coordinator = context.coordinator] window in
            guard let coordinator, window.delegate !== coordinator else { return }
            coordinator.original = window.delegate; window.delegate = coordinator
        }
        return probe
    }
    func updateNSView(_ view: Probe, context: Context) {}
    static func dismantleNSView(_ view: Probe, coordinator: Coordinator) { if view.window?.delegate === coordinator { view.window?.delegate = coordinator.original } }
}
