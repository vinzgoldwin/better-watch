import AppKit
import AVFoundation
import ImageIO

struct ServiceError: LocalizedError { let message: String; var errorDescription: String? { message } }
enum API {
    static let base = URL(string: ProcessInfo.processInfo.environment["BW_SERVER_URL"] ?? "http://100.84.91.81:3300")!
    // Media stays on the HDD. Native networking uses no on-disk URL cache.
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpMaximumConnectionsPerHost = 6
        c.timeoutIntervalForRequest = 90
        return URLSession(configuration: c)
    }()
    static func url(_ path: String) -> URL { URL(string: path, relativeTo: base)!.absoluteURL }
    static func data(_ path: String, body: [String: Any]? = nil, method: String? = nil) async throws -> Data {
        var r = URLRequest(url: url(path)); r.httpMethod = method ?? (body == nil ? "GET" : "POST")
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: r)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ServiceError(message: message ?? "The library couldn’t complete this request. Check the connection and try again.")
        }
        return data
    }
    static func raw(_ path: String, json: Data, method: String = "POST") async throws -> Data {
        var r = URLRequest(url: url(path)); r.httpMethod = method
        r.httpBody = json; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: r)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw ServiceError(message: message ?? "The library couldn’t complete this request. Check the connection and try again.")
        }
        return data
    }
}
// Process work never blocks the main actor. Commands are fixed, not assembled from library metadata.
enum Remote {
    static func run(_ arguments: [String], executable: String = "/usr/bin/ssh") async throws {
        try await Task.detached(priority: .userInitiated) {
            let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
            let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ServiceError(message: String(data: output, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Couldn’t connect to the library.") }
        }.value
    }
    static func start() async throws {
        if API.base.host == "127.0.0.1" || API.base.host == "localhost" {
            guard let script = Bundle.main.url(forResource: "launch-mac", withExtension: "sh") else { throw ServiceError(message: "The launcher is missing. Reinstall Better Watch.") }
            try await run([script.path, "--check"], executable: "/bin/bash")
            return
        }
        var request = URLRequest(url: API.url("/api/library/status"))
        request.timeoutInterval = 15
        for attempt in 0..<2 {
            do {
                let (_, response) = try await API.session.data(for: request)
                if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) { return }
            } catch {
                if attempt == 0 {
                    try await run(["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "asahi-codex", "if [ ! -e /dev/disk/by-id/usb-Seagate_Ultra_Touch_HDD_00000000NADD00NF-0:0-part2 ]; then printf 'Connect the Ultra Touch HDD to M1-asahi, then try again.\\n' >&2; exit 1; fi; systemctl --user reset-failed better-watch.service; systemctl --user start better-watch.service"])
                    continue
                }
                throw ServiceError(message: "Couldn’t connect to the library. Check Tailscale and that the Ultra Touch HDD is connected to M1-asahi.")
            }
        }
        throw ServiceError(message: "Couldn’t connect to the library. Check Tailscale and that the Ultra Touch HDD is connected to M1-asahi.")
    }
    static func stop() async throws {
        // Disconnect only this Mac. The shared server also serves iPad and Android.
        let socket = NSHomeDirectory() + "/.ssh/better-watch-tunnel"
        if FileManager.default.fileExists(atPath: socket) {
            try? await run(["-S", socket, "-O", "exit", "asahi-codex"])
        }
    }
}
actor Covers {
    static let shared = Covers()
    private struct Fetch { let task: Task<NSImage, Error>; var waiters: Set<UUID> }
    private let cache = NSCache<NSString, NSImage>()
    private var fetches: [String: Fetch] = [:]
    private var prefetching: (paths: [String], task: Task<Void, Never>)?
    init() { cache.totalCostLimit = 200 * 1024 * 1024; cache.countLimit = 600 }
    func image(_ path: String) async throws -> NSImage {
        let image = try await image(path, priority: Task.currentPriority)
        try Task.checkCancellation()
        return image
    }
    func prefetch(_ paths: [String]) {
        prefetching?.task.cancel(); prefetching = nil
        var seen = Set<String>()
        let pending = paths.filter { cache.object(forKey: $0 as NSString) == nil && fetches[$0] == nil && seen.insert($0).inserted }
        guard !pending.isEmpty else { return }
        let task = Task(priority: .utility) {
            await withTaskGroup(of: Void.self) { group in
                var queue = pending.makeIterator()
                for _ in 0..<3 {
                    guard let path = queue.next() else { break }
                    group.addTask { _ = try? await self.image(path, priority: .utility) }
                }
                while await group.next() != nil {
                    guard !Task.isCancelled, let path = queue.next() else { continue }
                    group.addTask { _ = try? await self.image(path, priority: .utility) }
                }
            }
        }
        prefetching = (paths, task)
    }
    func cancelPrefetch(_ paths: [String]) {
        guard let prefetching, prefetching.paths == paths else { return }
        prefetching.task.cancel(); self.prefetching = nil
    }
    func invalidate(_ path: String?) {
        guard let path else { return }
        cache.removeObject(forKey: path as NSString)
    }
    func clear() { prefetching?.task.cancel(); prefetching = nil; cache.removeAllObjects() }
    private func image(_ path: String, priority: TaskPriority) async throws -> NSImage {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        let waiter = UUID()
        let task: Task<NSImage, Error>
        if let fetch = fetches[path] {
            task = fetch.task
            fetches[path]?.waiters.insert(waiter)
        } else {
            task = Task.detached(priority: priority) { [self] in
                let (image, cost) = try await Covers.download(path)
                await self.store(image, path, cost: cost)
                return image
            }
            fetches[path] = Fetch(task: task, waiters: [waiter])
        }
        defer { leave(waiter, from: path) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { await self.leave(waiter, from: path, cancelling: true) }
        }
    }
    private func leave(_ waiter: UUID, from path: String, cancelling: Bool = false) {
        guard var fetch = fetches[path], fetch.waiters.remove(waiter) != nil else { return }
        if !fetch.waiters.isEmpty { fetches[path] = fetch; return }
        fetches[path] = nil
        if cancelling { fetch.task.cancel() }
    }
    private func store(_ image: NSImage, _ path: String, cost: Int) { cache.setObject(image, forKey: path as NSString, cost: cost) }
    private static func download(_ path: String) async throws -> (NSImage, Int) {
        let data: Data
        var strip = false
        do { data = try await API.data(path + "?quality=cover&width=960") }
        catch {
            try Task.checkCancellation()
            // A cached strip still gives an identifiable cover when a source is unavailable.
            data = try await API.data(path); strip = true
        }
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways:true, kCGImageSourceThumbnailMaxPixelSize:strip ? 1440 : 960, kCGImageSourceCreateThumbnailWithTransform:true, kCGImageSourceShouldCacheImmediately:true] as CFDictionary) else { throw ServiceError(message: "Cover unavailable") }
        let frameWidth = min(decoded.width, Int(Double(decoded.height) * 16 / 9))
        let cg = strip ? (decoded.cropping(to: CGRect(x:0,y:0,width:frameWidth,height:decoded.height)) ?? decoded) : decoded
        return (NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), cg.bytesPerRow * cg.height)
    }
}
actor Portraits {
    static let shared = Portraits()
    private let cache = NSCache<NSString, NSImage>()
    init() { cache.countLimit = 400 }
    func image(_ path: String) async throws -> NSImage {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        let data = try await API.data(path)
        guard let image = NSImage(data: data) else { throw ServiceError(message: "Photo unavailable") }
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}
actor Sprites {
    static let shared = Sprites()
    private let cache = NSCache<NSString, CGImage>()
    private var fetches: [String: Task<CGImage, Error>] = [:]
    init() { cache.countLimit = 120 }
    func cached(_ id: String) -> CGImage? { cache.object(forKey: id as NSString) }
    func image(_ id: String) async throws -> CGImage {
        if let hit = cache.object(forKey: id as NSString) { return hit }
        let task: Task<CGImage, Error>
        if let existing = fetches[id] {
            task = existing
        } else {
            task = Task.detached(priority: .utility) {
                let data = try await API.data("/sprites/\(id).jpg")
                try Task.checkCancellation()
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    throw ServiceError(message: "Storyboard unavailable")
                }
                return cg
            }
            fetches[id] = task
        }
        defer { fetches[id] = nil }
        let cg = try await task.value
        cache.setObject(cg, forKey: id as NSString)
        return cg
    }
    func clear() { fetches.values.forEach { $0.cancel() }; fetches = [:]; cache.removeAllObjects() }
}
@MainActor final class Preview: ObservableObject {
    var volume: Float = 0.4
    @Published var player: AVPlayer?
    @Published var loading = false
    @Published var error: String?
    @Published var moment = 0
    @Published var ended = false
    @Published var playing = false
    private var rateObservation: NSKeyValueObservation?
    private var task: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var generation = UUID()
    private var prewarm: Task<Void, Never>?
    func load(_ movie: Movie, moment next: Int) {
        stop(); moment = (next + 3) % 3; loading = true; error = nil; ended = false
        let token = generation, id = movie.id, current = moment
        task = Task {
            do {
                let data = try await API.data("/api/preview", body: ["id":movie.id,"moment":moment])
                try Task.checkCancellation()
                let object = try JSONSerialization.jsonObject(with: data) as? [String: String]
                guard let path = object?["preview"], generation == token else { return }
                let item = AVPlayerItem(url: API.url(path)); item.preferredForwardBufferDuration = 6
                let p = AVPlayer(playerItem: item); p.volume = volume; p.actionAtItemEnd = .pause
                player = p
                rateObservation = p.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                    let active = player.timeControlStatus != .paused
                    Task { @MainActor [weak self] in if self?.generation == token { self?.playing = active } }
                }
                statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                    let status = item.status
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == token else { return }
                        if status == .readyToPlay { self.loading = false; if current == 0 { self.prewarmMoment(1, of: id) } }
                        if status == .failed { self.loading = false; self.error = "Couldn’t load preview" }
                    }
                }
                observer = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in if self?.generation == token { self?.ended = true } }
                }
                p.play()
            } catch { if !Task.isCancelled && generation == token { self.error = "Couldn’t load preview"; loading = false } }
        }
    }
    func stop() {
        generation = UUID(); task?.cancel(); task = nil; prewarm?.cancel(); prewarm = nil
        player?.pause(); player?.replaceCurrentItem(with: nil); player = nil
        statusObservation = nil; rateObservation = nil; playing = false
        if let observer { NotificationCenter.default.removeObserver(observer) }; observer = nil
        loading = false
    }
    private func prewarmMoment(_ next: Int, of id: String) {
        guard prewarm == nil else { return }
        prewarm = Task(priority: .utility) { _ = try? await API.data("/api/preview", body: ["id": id, "moment": next]) }
    }
    func replay() { player?.seek(to: .zero); player?.play(); ended = false }
    func toggle() { if ended { replay() } else if playing { player?.pause() } else { player?.play() } }
}
