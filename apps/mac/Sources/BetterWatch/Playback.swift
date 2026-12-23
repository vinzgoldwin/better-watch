import SwiftUI
import AppKit
import MPVKit

struct PlaybackTrack: Identifiable, Equatable {
    let id: Int
    let type: String
    let title: String
    let selected: Bool
    init?(_ value: [String: Any]) {
        guard let id = value["id"] as? Int, let type = value["type"] as? String, type == "audio" || type == "sub" else { return nil }
        self.id = id; self.type = type; selected = value["selected"] as? Bool ?? false
        let code = value["lang"] as? String ?? ""
        let language = code.isEmpty ? "" : Locale.current.localizedString(forLanguageCode: code) ?? code
        let name = value["title"] as? String ?? ""
        let parts = name.localizedCaseInsensitiveContains(language) ? [name] : [name, language]
        let joined = parts.filter { !$0.isEmpty }.joined(separator: ", ")
        title = joined.isEmpty ? "Track \(id)" : joined
    }
}

// All Mac players share one recovery file, so one tab cannot overwrite another's progress.
@MainActor final class PlaybackPositions {
    static let shared = PlaybackPositions(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Better Watch/resume.json"))
    private let url: URL
    private var positions: [String: ResumePosition]
    init(url: URL) {
        self.url = url
        positions = (try? JSONDecoder().decode([String: ResumePosition].self, from: Data(contentsOf: url))) ?? [:]
    }
    func save(_ id: String, position: ResumePosition) throws {
        var updated = positions
        updated[id] = position
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(updated).write(to: url, options: .atomic)
        positions = updated
    }
}

@MainActor final class Playback: ObservableObject, Identifiable {
    let id = UUID()
    let movie: Movie
    let start: Double
    @Published var position = 0.0
    @Published var duration = 0.0
    @Published private(set) var active = false
    @Published var paused = true
    @Published var loaded = false
    @Published var buffering = false
    @Published var ended = false
    @Published var volume: Double
    @Published var muted = false
    @Published private(set) var saveFailed = false
    @Published var tracks: [PlaybackTrack] = []
    @Published var error: String?
    @Published var subtitleNotice: String?
    @Published var loopA: Double?
    @Published var loopB: Double?
    weak var surface: MPVVideoView?
    private var subtitleTask: Task<Void, Never>?
    private var closed = false
    private var wantsToPlay = true
    private var seekTarget: Double?
    private var seekOrigin: Double?
    private var seekGeneration = 0
    private var lastRelativeSeek = Date.distantPast
    private var coalescedSeekTask: Task<Void, Never>?
    private var lastSaved = Date.distantPast
    private var lastSavedPosition: ResumePosition?
    private var diagnosticFile: FileHandle?
    private var viewingActivity: NSObjectProtocol?

    init(movie: Movie, sharedPosition: ResumePosition? = nil) {
        self.movie = movie
        start = ResumePosition.validStart(sharedPosition)
        volume = UserDefaults.standard.object(forKey: "playbackVolume") as? Double ?? 70
        if let path = ProcessInfo.processInfo.environment["BW_PLAYBACK_DIAGNOSTICS"] {
            if !FileManager.default.fileExists(atPath:path) { FileManager.default.createFile(atPath:path, contents:nil) }
            diagnosticFile = FileHandle(forWritingAtPath:path); _ = try? diagnosticFile?.seekToEnd()
        }
    }
    func receive(_ state: [AnyHashable: Any]) {
        guard !closed else { return }
        let wasLoaded = loaded, wasPaused = paused, wasEnded = ended
        loaded = state["loaded"] as? Bool ?? loaded
        duration = state["duration"] as? Double ?? duration
        paused = !active || (state["pause"] as? Bool ?? paused)
        buffering = state["paused-for-cache"] as? Bool ?? false
        ended = state["eof-reached"] as? Bool ?? false
        error = state["error"] as? String
        let reported = state["time-pos"] as? Double ?? position
        if let seekTarget, error == nil {
            if let sequence = state["seek-seq"] as? Int {
                let engineSeeking = state["seeking"] as? Bool ?? false
                if coalescedSeekTask != nil || sequence < seekGeneration || engineSeeking { position = seekTarget }
                else { self.seekTarget = nil; seekOrigin = nil; position = reported }
            } else if abs(reported - seekTarget) > 0.5 {
                position = seekTarget
            } else {
                coalescedSeekTask?.cancel(); coalescedSeekTask = nil
                self.seekTarget = nil; seekOrigin = nil; position = reported
            }
        } else {
            seekTarget = nil; seekOrigin = nil; position = reported
        }
        updateViewingActivity()
        volume = state["volume"] as? Double ?? volume
        muted = state["mute"] as? Bool ?? muted
        let updatedTracks = (state["track-list"] as? [[String: Any]] ?? []).compactMap(PlaybackTrack.init)
        if tracks != updatedTracks { tracks = updatedTracks }
        if loaded && !wasLoaded { loadSubtitles() }
        if loaded && (!active || wasPaused != paused || wasEnded != ended || Date().timeIntervalSince(lastSaved) >= 15) { save() }
        record(state)
    }
    private func updateViewingActivity() {
        if active && loaded && !paused && !ended && viewingActivity == nil {
            viewingActivity = ProcessInfo.processInfo.beginActivity(options:[.idleDisplaySleepDisabled,.idleSystemSleepDisabled],reason:"Watching a film")
        } else if (!active || paused || ended), let viewingActivity {
            ProcessInfo.processInfo.endActivity(viewingActivity); self.viewingActivity=nil
        }
    }
    func setActive(_ value: Bool) {
        guard !closed, active != value else { return }
        active = value
        paused = !value || !wantsToPlay || ended
        command(["set", "pause", paused ? "yes" : "no"])
        surface?.setActive(value)
        updateViewingActivity()
        if !value { save() }
    }
    func command(_ args: [String]) { surface?.command(args) }
    func togglePause() {
        guard active, !closed else { return }
        if ended { seek(to:0); wantsToPlay = true; ended = false }
        else { wantsToPlay.toggle() }
        paused = !wantsToPlay
        command(["set", "pause", paused ? "yes" : "no"])
        updateViewingActivity()
        save()
        record(["action":"toggle-pause","position":position,"paused":paused])
    }
    func seek(by seconds: Double) {
        guard duration > 0 else { return }
        if ended { wantsToPlay = false }
        let now = Date()
        let rapid = now.timeIntervalSince(lastRelativeSeek) < 0.18 || coalescedSeekTask != nil
        if seekOrigin == nil { seekOrigin = position }
        let target = max(0, min((seekTarget ?? position) + seconds, duration))
        lastRelativeSeek = now
        seekTarget = target; position = target
        coalescedSeekTask?.cancel(); coalescedSeekTask = nil
        if !rapid {
            dispatchSeek(to: target, exact: true)
            return
        }
        seekGeneration += 1
        coalescedSeekTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard let self, !self.closed, let target = self.seekTarget else { return }
            let exact = abs(target - (self.seekOrigin ?? target)) <= 10
            self.coalescedSeekTask = nil
            self.seekOrigin = nil
            self.dispatchSeek(to: target, exact: exact)
        }
    }
    func seek(to seconds: Double) {
        guard duration > 0 else { return }
        coalescedSeekTask?.cancel(); coalescedSeekTask = nil
        seekOrigin = nil
        // Seeking away from EOF leaves mpv paused until the user presses Play.
        if ended { wantsToPlay = false }
        let target=max(0,min(seconds,duration))
        seekTarget = target; position = target
        dispatchSeek(to: target, exact: target == 0)
    }
    private func dispatchSeek(to target: Double, exact: Bool) {
        seekGeneration += 1
        surface?.seek(to: target, exact: exact, sequence: seekGeneration)
        record(["action":"seek-to","seconds":target,"exact":exact])
    }
    func setVolume(_ value: Double) {
        volume = min(100,max(0,value)); command(["set","volume",String(volume)])
        if muted && volume > 0 { command(["set","mute","no"]) }
        UserDefaults.standard.set(volume,forKey:"playbackVolume")
    }
    func toggleMute() { command(["cycle","mute"]) }
    func toggleSound() { if volume == 0 { setVolume(40) } else { toggleMute() } }
    func select(_ track: PlaybackTrack) { command(["set",track.type == "audio" ? "aid" : "sid",String(track.id)]) }
    func subtitlesOff() { command(["set","sid","no"]) }
    func cycleLoop() {
        guard loaded, duration > 0 else { return }
        if loopA == nil {
            let a = max(0, min(position, duration))
            loopA = a
            loopB = nil
            command(["set", "ab-loop-a", String(a)])
            command(["set", "ab-loop-b", "no"])
        } else if loopB == nil {
            let first = loopA ?? 0
            let second = max(0, min(position, duration))
            let a = min(first, second)
            var b = max(first, second)
            if b - a < 1 { b = min(duration, a + 5) }
            guard b - a >= 1 else { clearLoop(); return }
            loopA = a
            loopB = b
            command(["set", "ab-loop-a", String(a)])
            command(["set", "ab-loop-b", String(b)])
            if position >= b || position < a { seek(to: a) }
        } else {
            clearLoop()
        }
    }
    func clearLoop() {
        loopA = nil
        loopB = nil
        command(["set", "ab-loop-a", "no"])
        command(["set", "ab-loop-b", "no"])
    }
    private func loadSubtitles() {
        subtitleTask = Task {
            do {
                let data = try await API.data("/api/subtitles/" + movie.id)
                try Task.checkCancellation()
                guard !closed else { return }
                let object = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                let external = object?["tracks"] as? [[String:String]] ?? []
                for (index,track) in external.enumerated() {
                    if let path = track["url"] { command(["sub-add",API.url(path).absoluteString,index == 0 ? "select" : "auto",track["title"] ?? "English","eng"]) }
                }
            } catch {
                if !Task.isCancelled && !closed { subtitleNotice = "Couldn’t load subtitles" }
            }
        }
    }
    func retrySubtitles() { subtitleNotice = nil; subtitleTask?.cancel(); loadSubtitles() }
    private func save() {
        guard loaded, duration.isFinite, position.isFinite, duration > 0 else { return }
        let position = ResumePosition(seconds: ended ? 0 : min(duration, max(0, position)), duration:duration)
        lastSaved = Date()
        // Hidden tabs must not keep resending stale positions over another device's progress.
        guard position != lastSavedPosition else { return }
        SharedLibrary.shared.savePosition(movie.id, position: position)
        do {
            try PlaybackPositions.shared.save(movie.id, position: position)
            lastSavedPosition = position
            saveFailed = false
        } catch { saveFailed = true }
    }
    func close() {
        guard !closed else { return }
        save(); closed = true; active = false; paused = true; coalescedSeekTask?.cancel(); coalescedSeekTask = nil; subtitleTask?.cancel(); surface?.shutdown(); surface = nil
        if let viewingActivity { ProcessInfo.processInfo.endActivity(viewingActivity); self.viewingActivity=nil }
        record(["action":"closed"]); try? diagnosticFile?.close(); diagnosticFile=nil
    }
    private func record(_ state: [AnyHashable:Any]) {
        guard let diagnosticFile else { return }
        var values = state.reduce(into:[String:Any]()) { result,pair in if let key = pair.key as? String { result[key]=pair.value } }
        values["uptime"] = ProcessInfo.processInfo.systemUptime; values["session"] = id.uuidString
        if let data = try? JSONSerialization.data(withJSONObject:values,options:.sortedKeys) { _ = try? diagnosticFile.seekToEnd(); try? diagnosticFile.write(contentsOf:data + Data([10])) }
    }
}

struct MPVSurface: NSViewRepresentable {
    let playback: Playback
    func makeNSView(context: Context) -> MPVVideoView {
        let view = MPVVideoView(url:API.url("/api/stream/" + playback.movie.id + "?index=compact").absoluteString,start:playback.start,volume:playback.volume,paused:playback.paused) { [weak playback] state in
            // MPVKit delivers snapshots only on the main queue.
            MainActor.assumeIsolated { playback?.receive(state) }
        }
        playback.surface = view
        view.setActive(playback.active)
        return view
    }
    func updateNSView(_ view: MPVVideoView, context: Context) {}
    static func dismantleNSView(_ view: MPVVideoView, coordinator: ()) { view.shutdown() }
}

struct FilmPlayer: View {
    @ObservedObject var playback: Playback
    let close: () -> Void
    let closeTab: () -> Void
    let retry: () -> Void
    let next: Movie?
    let playNext: () -> Void
    @State private var controls = true
    @State private var showDescription = false
    @State private var showTracks = false
    @State private var hideTask: Task<Void,Never>?
    @State private var eventMonitor: Any?
    @State private var cursorHidden = false
    @State private var seeking = false
    @State private var seekPosition = 0.0
    @State private var hoverTime: Double?
    @State private var spriteTiles: [CGImage] = []
    @State private var isFullscreen = false
    @State private var overControls = false
    @State private var focusedControls = 0
    @FocusState private var focusedSlider: Int?
    var body: some View {
        ZStack {
            Color.black
            // Extend only the picture; playback controls stay clear of the window controls.
            MPVSurface(playback:playback).ignoresSafeArea()
            if playback.error != nil { GeometryReader { geometry in Cover(path: playback.movie.thumbnail).scaledToFill().frame(width: geometry.size.width, height: geometry.size.height).scaleEffect(1.2).blur(radius: 40).opacity(0.35).clipped() }.ignoresSafeArea() }
            ClickCatcher(single: { playback.togglePause(); reveal() }, double: { fullscreen() })
            if playback.error == nil && (!playback.loaded || playback.buffering) {
                HStack(spacing:10) { ProgressView().controlSize(.small).tint(.white); Text(playback.loaded ? "Buffering…" : "Opening film…") }
                    .padding(.horizontal,14).padding(.vertical,10).background(.black.opacity(0.75),in:RoundedRectangle(cornerRadius:8,style:.continuous))
            }
            if playback.error != nil {
                VStack(spacing:16) {
                    VStack(spacing:6) { Text(playback.movie.displayTitle).font(.title3.weight(.semibold)); Text(playback.error == "loading failed" ? "Couldn’t open this film" : "Couldn’t play this film").foregroundStyle(.secondary) }.multilineTextAlignment(.center)
                    HStack(spacing:10) {
                        Button { showCursor(); closeTab() } label: { FilterLabel(title:"Close Tab", height:36) }.buttonStyle(QuietButtonStyle(radius:8))
                        Button("Try Again") { showCursor(); retry() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    }
                }
                    .padding(24).background(raised,in:RoundedRectangle(cornerRadius:12,style:.continuous)).overlay(RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(Color.white.opacity(0.08),lineWidth:1))
            }
            if playback.ended, playback.error == nil, let next {
                VStack(spacing:16) {
                    Text(next.displayTitle).font(.title3.weight(.semibold)).multilineTextAlignment(.center).lineLimit(2)
                    Button { showCursor(); playNext() } label: { Label("Next Part", systemImage:"forward.end.fill") }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                }
                    .frame(maxWidth:420).padding(24).background(raised,in:RoundedRectangle(cornerRadius:12,style:.continuous)).overlay(RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(Color.white.opacity(0.08),lineWidth:1))
            }
            if controls && playback.error == nil {
                VStack {
                    HStack {
                        if isFullscreen { icon("arrow.left", "Back to Library (⌘0)", action:exit) }
                        if let notice = playback.subtitleNotice {
                            HStack(spacing:10) {
                                Label(notice, systemImage:"captions.bubble")
                                Button { playback.retrySubtitles(); reveal() } label: { Text("Try Again").fontWeight(.semibold).foregroundStyle(accent).padding(.horizontal,6).frame(height:24).contentShape(Rectangle()) }.buttonStyle(QuietButtonStyle(radius:5))
                            }.font(.caption).padding(.leading,10).padding(.trailing,4).padding(.vertical,3).background(.black.opacity(0.6),in:RoundedRectangle(cornerRadius:7,style:.continuous))
                        }
                        if playback.saveFailed { Label("Couldn’t save your progress", systemImage:"exclamationmark.triangle").font(.caption).padding(.horizontal,10).padding(.vertical,6).background(.black.opacity(0.6),in:RoundedRectangle(cornerRadius:7,style:.continuous)) }
                        Spacer()
                    }.padding(24).padding(.top,isFullscreen ? 24 : 0).padding(.bottom,24).background(LinearGradient(colors:[.black.opacity(0.75),.clear],startPoint:.top,endPoint:.bottom)).onHover { overControls = $0; reveal() }
                    .opacity(showsTopBar ? 1 : 0).allowsHitTesting(showsTopBar)
                    Spacer()
                    VStack(spacing:10) {
                        HStack(spacing:12) {
                            Text(playbackTime(shownPosition)).font(.system(size:12,weight:.medium).monospacedDigit()).frame(minWidth:playback.duration >= 3600 ? 54 : 38,alignment:.leading).accessibilityLabel("Time elapsed")
                            ZStack(alignment: .leading) {
                                GeometryReader { proxy in
                                    let w = proxy.size.width
                                    ZStack(alignment: .leading) {
                                        Slider(value:Binding(get:{ seeking ? seekPosition : playback.position },set:{ seekPosition=$0; if !seeking { playback.seek(to:$0) } }),in:0...max(1,playback.duration),onEditingChanged:{ editing in
                                            if editing { seekPosition=playback.position }
                                            seeking=editing; reveal()
                                            if !editing { playback.seek(to:seekPosition) }
                                        }).tint(accent).focused($focusedSlider, equals: 0).accessibilityLabel("Playback position")
                                        if let a = playback.loopA, playback.duration > 0 {
                                            let ax = w * CGFloat(max(0, min(1, a / playback.duration)))
                                            if let b = playback.loopB {
                                                let bx = w * CGFloat(max(0, min(1, b / playback.duration)))
                                                Capsule().fill(accent.opacity(0.65)).frame(width: max(4, bx - ax), height: 4).offset(x: ax).allowsHitTesting(false)
                                                Circle().fill(accent).frame(width: 7, height: 7).offset(x: bx - 3.5).allowsHitTesting(false)
                                            }
                                            Circle().fill(accent).frame(width: 7, height: 7).offset(x: ax - 3.5).allowsHitTesting(false)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active(let point):
                                            guard w > 0, playback.duration > 0 else { hoverTime = nil; return }
                                            let frac = max(0, min(1, Double(point.x / w)))
                                            hoverTime = frac * playback.duration
                                        case .ended:
                                            hoverTime = nil
                                        }
                                    }
                                    .overlay(alignment: .topLeading) {
                                        let previewSec = seeking ? seekPosition : hoverTime
                                        if let sec = previewSec, playback.duration > 0, !spriteTiles.isEmpty {
                                            let idx = SpriteSheet.index(for: sec, duration: playback.duration)
                                            let frac = CGFloat(max(0, min(1, sec / playback.duration)))
                                            let cardW: CGFloat = 176
                                            let x = max(0, min(max(0, w - cardW), frac * w - cardW / 2))
                                            VStack(spacing: 4) {
                                                Image(decorative: spriteTiles[idx], scale: 1)
                                                    .resizable().aspectRatio(contentMode: .fill)
                                                    .frame(width: cardW, height: 99)
                                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                                Text(playbackTime(sec))
                                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                                    .foregroundStyle(.white)
                                            }
                                            .padding(4)
                                            .background(Color.black.opacity(0.86), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                                            .offset(x: x, y: -132)
                                            .allowsHitTesting(false)
                                        }
                                    }
                                }.frame(height: 22)
                            }
                            Text("\u{2212}" + playbackTime(max(0,playback.duration-shownPosition))).font(.system(size:12,weight:.medium).monospacedDigit()).frame(minWidth:playback.duration >= 3600 ? 60 : 44,alignment:.trailing).accessibilityLabel("Time remaining")
                        }
                        HStack(spacing:16) {
                          HStack(spacing:6) {
                            icon(playback.ended ? "arrow.counterclockwise" : playback.paused ? "play.fill" : "pause.fill",playback.ended ? "Replay (Space)" : playback.paused ? "Play (Space)" : "Pause (Space)") { playback.togglePause(); reveal() }
                            icon("gobackward.30","Back 30 seconds (⇧←)") { playback.seek(by:-30); reveal() }
                            icon("gobackward.5","Back 5 seconds (←)") { playback.seek(by:-5); reveal() }
                            icon("goforward.5","Forward 5 seconds (→)") { playback.seek(by:5); reveal() }
                            icon("goforward.30","Forward 30 seconds (⇧→)") { playback.seek(by:30); reveal() }
                            HStack(spacing:8) {
                                icon(playback.muted || playback.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill",playback.muted || playback.volume == 0 ? "Unmute (M)" : "Mute (M)") { playback.toggleSound(); reveal() }
                                Slider(value:Binding(get:{playback.muted ? 0 : playback.volume},set:{playback.setVolume($0);reveal()}),in:0...100).frame(width:90).tint(accent).focused($focusedSlider, equals: 1).accessibilityLabel("Volume")
                            }.padding(.leading,8)
                          }.frame(maxWidth:.infinity,alignment:.leading)
                            HStack(alignment:.firstTextBaseline,spacing:8) {
                                Text(playback.movie.displayTitle).font(.system(size:15,weight:.semibold)).lineLimit(1).truncationMode(.tail)
                                if !playback.movie.year.isEmpty { Text(playback.movie.year).font(.system(size:13)).foregroundStyle(.white.opacity(0.6)).monospacedDigit().fixedSize() }
                            }
                          HStack(spacing:8) {
                            Button { playback.cycleLoop(); reveal() } label: {
                                Text(playback.loopA == nil ? "A-B" : playback.loopB == nil ? "A…" : "A-B")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(playback.loopB != nil ? .black : playback.loopA != nil ? accent : .white)
                                    .frame(width: 40, height: 26)
                                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(playback.loopB != nil ? accent : playback.loopA != nil ? accent.opacity(0.22) : Color.white.opacity(0.08)))
                                    .contentShape(Rectangle())
                            }.buttonStyle(QuietButtonStyle(radius: 6)).help(loopHelp).accessibilityLabel(loopHelp)
                            if let description = playback.movie.description, !description.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                                icon("info.circle","Description (I)") { showDescription.toggle(); reveal() }
                                    .popover(isPresented:$showDescription, attachmentAnchor:aboveTimeline, arrowEdge:.bottom) {
                                        ScrollView { VStack(alignment:.leading,spacing:12) { Text(playback.movie.displayTitle).font(.title2.bold()); Text(playback.movie.facts).foregroundStyle(.secondary); Text(description).textSelection(.enabled).lineSpacing(5).padding(.top,4) }.padding(24).frame(width:400,alignment:.leading) }.frame(maxHeight:480).presentationBackground(raised)
                                    }
                            }
                            icon(playback.tracks.contains { $0.type == "sub" && $0.selected } ? "captions.bubble.fill" : "captions.bubble","Audio and subtitles (C)") { showTracks.toggle(); reveal() }
                                .popover(isPresented:$showTracks, attachmentAnchor:aboveTimeline, arrowEdge:.bottom) { trackPicker }
                            icon(isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",isFullscreen ? "Exit full screen (F)" : "Enter full screen (F)") { fullscreen(); reveal() }
                          }.frame(maxWidth:.infinity,alignment:.trailing)
                        }.padding(.horizontal,-9)
                    }.environment(\.controlFocus) { focusedControls = max(0, focusedControls + ($0 ? 1 : -1)) }.shadow(color:.black.opacity(0.5),radius:3,y:1).padding(.horizontal,24).padding(.bottom,20).padding(.top,56).background(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.black.opacity(0.55),location:0.45),.init(color:.black.opacity(0.9),location:1)],startPoint:.top,endPoint:.bottom)).onHover { overControls = $0; reveal() }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                // The hidden fullscreen title bar must not push the top controls down.
                // In a normal window, keep them below the native window buttons.
                .ignoresSafeArea(.container,edges:isFullscreen ? .top : [])
                .transition(.opacity)
            }
        }
        .foregroundStyle(.white).background(.black)
        .animation(.easeOut(duration:0.18), value:controls)
        .onContinuousHover { phase in if case .active = phase { reveal() } }
        .onAppear {
            isFullscreen = (playback.surface?.window ?? NSApp.keyWindow)?.styleMask.contains(.fullScreen) == true
            if playback.active { installKeys(); reveal() }
        }
        .onDisappear { deactivateControls() }
        .onChange(of:playback.active) { _, active in
            if active { installKeys(); reveal() } else { deactivateControls() }
        }
        .onChange(of:showDescription) { _,_ in reveal() }
        .onChange(of:showTracks) { _,_ in reveal() }
        .onChange(of:focusedControls) { _,_ in reveal() }
        .onChange(of:focusedSlider) { _,_ in reveal() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didResignActiveNotification)) { _ in showCursor() }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didEnterFullScreenNotification)) { notification in
            if notification.object as? NSWindow === playback.surface?.window { isFullscreen = true }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didExitFullScreenNotification)) { notification in
            if notification.object as? NSWindow === playback.surface?.window { isFullscreen = false }
        }
        .task(id: playback.movie.id) {
            spriteTiles = []
            guard let sprite = try? await Sprites.shared.image(playback.movie.id) else { return }
            let tileW = sprite.width / SpriteSheet.cols
            let tileH = sprite.height / SpriteSheet.rows
            guard tileW > 0, tileH > 0 else { return }
            let sliced = (0..<SpriteSheet.count).compactMap { i in
                sprite.cropping(to: CGRect(x: (i % SpriteSheet.cols) * tileW, y: (i / SpriteSheet.cols) * tileH, width: tileW, height: tileH))
            }
            guard !Task.isCancelled else { return }
            spriteTiles = sliced
        }
    }
    private var trackPicker: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:8) {
                let audio = playback.tracks.filter{$0.type == "audio"}, subs = playback.tracks.filter{$0.type == "sub"}
                if !audio.isEmpty {
                    Text("Audio").font(.headline)
                    ForEach(audio) { track in trackButton(track.title, selected:track.selected) { playback.select(track) } }
                }
                Text("Subtitles").font(.headline).padding(.top,audio.isEmpty ? 0 : 10)
                trackButton("Off", selected:!subs.contains{$0.selected}) { playback.subtitlesOff() }
                ForEach(subs) { track in trackButton(track.title, selected:track.selected) { playback.select(track) } }
                if let notice = playback.subtitleNotice { Text(notice).font(.caption).foregroundStyle(.secondary); Button { playback.retrySubtitles() } label: { FilterLabel(title: "Try Again") }.buttonStyle(QuietButtonStyle()) }
            }.padding(18).frame(width:320,alignment:.leading)
        }.frame(maxHeight:430).presentationBackground(raised)
    }
    private func trackButton(_ title:String, selected:Bool, action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack(spacing:8) {
                Image(systemName:"checkmark").font(.system(size:12,weight:.semibold)).frame(width:14).opacity(selected ? 1 : 0)
                Text(title).lineLimit(1)
            }.foregroundStyle(selected ? accent : .primary).padding(.horizontal,8)
                .frame(maxWidth:.infinity,minHeight:28,alignment:.leading).contentShape(Rectangle())
        }.buttonStyle(QuietButtonStyle()).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private func icon(_ symbol:String,_ label:String,action:@escaping ()->Void) -> some View {
        Button(action:action) { Image(systemName:symbol).font(.system(size:20,weight:.medium)).frame(width:36,height:36).contentShape(Rectangle()) }.buttonStyle(QuietButtonStyle()).help(label).accessibilityLabel(label)
    }
    private var aboveTimeline: PopoverAttachmentAnchor { .rect(.rect(CGRect(x:0,y:-38,width:36,height:74))) }
    private var loopHelp: String {
        guard let a = playback.loopA else { return "Set A-B loop start (L)" }
        guard let b = playback.loopB else { return "Set A-B loop end from \(playbackTime(a)) (L)" }
        return "Clear loop \(playbackTime(a))–\(playbackTime(b)) (L)"
    }
    private var showsTopBar: Bool { isFullscreen || playback.subtitleNotice != nil || playback.saveFailed }
    private var shownPosition: Double { seeking ? seekPosition : playback.position }
    private func reveal() {
        guard playback.active else { return }
        controls=true; showCursor(); hideTask?.cancel()
        hideTask=Task { @MainActor in
            do { try await Task.sleep(for:.seconds(3)) } catch { return }
            guard !showDescription, !showTracks, !seeking, !overControls, focusedControls == 0, focusedSlider == nil, playback.error == nil else { return }
            controls=false
            if playback.surface?.window?.isKeyWindow == true { NSCursor.hide(); cursorHidden=true }
        }
    }
    private var hasDescription: Bool { !(playback.movie.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private func showCursor() { if cursorHidden { NSCursor.unhide(); cursorHidden=false } }
    private func deactivateControls() {
        hideTask?.cancel(); hideTask = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor); self.eventMonitor = nil }
        showDescription = false; showTracks = false; seeking = false; controls = false
        showCursor()
    }
    private func fullscreen() { playback.surface?.window?.toggleFullScreen(nil) }
    private func exit() {
        showCursor()
        // Returning to the library preserves the user's window/fullscreen choice.
        close()
    }
    private func installKeys() {
        guard eventMonitor == nil else { return }
        eventMonitor=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.mouseMoved,.leftMouseDown]) { event in
            guard playback.active, event.window == playback.surface?.window else { return event }
            if event.type != .keyDown { reveal(); return event }
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            let arrowSeek = (event.keyCode == 123 || event.keyCode == 124) && mods.intersection([.command, .control]).isEmpty
            if !arrowSeek && !mods.intersection([.command, .control, .option]).isEmpty { return event }
            if playback.error != nil {
                if event.keyCode == 53 { showCursor(); closeTab(); return nil }
                return event
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": showDescription = false; showTracks.toggle(); reveal(); return nil
            case "i" where hasDescription: showTracks = false; showDescription.toggle(); reveal(); return nil
            default: break
            }
            if showDescription || showTracks { return event }
            let sliderKeys: Set<UInt16> = [123, 124, 125, 126]
            if event.keyCode == 48 || focusedSlider != nil && sliderKeys.contains(event.keyCode) || (focusedControls > 0 || PlaybackTabBar.focusedControls > 0) && event.keyCode == 49 { reveal(); return event }
            switch event.keyCode {
            case 123:
                let step: Double = mods.contains(.option) ? 60 : mods.contains(.shift) ? 30 : 5
                playback.seek(by: -step); return nil
            case 124:
                let step: Double = mods.contains(.option) ? 60 : mods.contains(.shift) ? 30 : 5
                playback.seek(by: step); return nil
            case 125: playback.setVolume(playback.volume-5)
            case 126: playback.setVolume(playback.volume+5)
            case 49: playback.togglePause()
            case 53:
                if playback.surface?.window?.styleMask.contains(.fullScreen) == true { fullscreen() } else { exit() }
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "f": fullscreen()
                case "m": playback.toggleSound()
                case "l": playback.cycleLoop()
                default: return event
                }
            }
            reveal(); return nil
        }
    }
}
func playbackTime(_ seconds:Double) -> String {
    let value=Int(max(0,seconds.isFinite ? seconds : 0))
    return value >= 3600 ? String(format:"%d:%02d:%02d",value/3600,(value/60)%60,value%60) : String(format:"%d:%02d",value/60,value%60)
}

struct ClickCatcher: NSViewRepresentable {
    let single: () -> Void
    let double: () -> Void
    final class Catcher: NSView {
        var single: () -> Void = {}
        var double: () -> Void = {}
        private var pending: DispatchWorkItem?
        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(nil)
            pending?.cancel(); pending = nil
            if event.clickCount == 2 { double() }
            else if event.clickCount == 1 {
                let work = DispatchWorkItem { [weak self] in self?.pending = nil; self?.single() }
                pending = work
                DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
            }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> Catcher { let view = Catcher(); view.single = single; view.double = double; return view }
    func updateNSView(_ view: Catcher, context: Context) { view.single = single; view.double = double }
}
