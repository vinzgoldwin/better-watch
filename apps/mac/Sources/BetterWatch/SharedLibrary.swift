import Foundation

struct SharedSnapshot: Decodable {
    let marks: [String: Mark]
    let positions: [String: ResumePosition]
    let artistMarks: [String: Bool]?
    let playlists: [String: PlaylistRecord]?
}

// The server owns shared lists and resume positions. Local files are retained as
// a recovery copy and imported once, without replacing existing server values.
@MainActor final class SharedLibrary {
    static let shared = SharedLibrary()
    private(set) var positions: [String: ResumePosition] = [:]
    private(set) var isLive = false
    var onMarks: (([String: Mark]) -> Void)?
    var onPositions: (([String: ResumePosition]) -> Void)?
    var onArtistMarks: (([String: Bool]) -> Void)?
    var onPlaylists: (([String: PlaylistRecord]) -> Void)?
    var onError: ((String) -> Void)?
    var onConnected: (() -> Void)?
    private var marks: [String: Mark] = [:]
    private var artistMarks: [String: Bool] = [:]
    private var playlists: [String: PlaylistRecord] = [:]
    private var stream: Task<Void, Never>?
    private var writes: Task<Void, Never>?

    func connect(localMarks: [String: Mark]) async throws {
        if !UserDefaults.standard.bool(forKey: "sharedLibraryMigrated") {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Better Watch/resume.json")
            let localPositions = (try? JSONDecoder().decode([String: ResumePosition].self, from: Data(contentsOf: url))) ?? [:]
            let marksObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(localMarks))
            let positionsObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(localPositions))
            _ = try await API.data("/api/profile/import", body: ["data": ["marks": marksObject, "positions": positionsObject]])
            UserDefaults.standard.set(true, forKey: "sharedLibraryMigrated")
        }
        try await refresh()
        if stream == nil { subscribe() }
    }
    func refresh() async throws {
        await flush()
        let data = try await API.data("/api/profile")
        let snapshot = try JSONDecoder().decode(SharedSnapshot.self, from: data)
        apply(snapshot)
    }
    func setMark(_ id: String, field: String, value: Bool) {
        enqueue("/api/profile/marks/" + id, body: [field: value])
    }
    func setArtistFavorite(_ name: String, value: Bool) {
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(of: "/", with: "%2F") ?? name
        artistMarks[name] = value
        enqueueRaw("/api/profile/artistMarks/" + encoded, json: Data((value ? "true" : "false").utf8))
    }
    func savePlaylist(_ id: String, record: PlaylistRecord) {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(of: "/", with: "%2F") ?? id
        playlists[id] = record
        onPlaylists?(playlists)
        enqueue("/api/profile/playlists/" + encoded, body: ["name": record.name, "items": record.items])
    }
    func deletePlaylist(_ id: String) {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)?.replacingOccurrences(of: "/", with: "%2F") ?? id
        playlists.removeValue(forKey: id)
        onPlaylists?(playlists)
        enqueueDelete("/api/profile/playlists/" + encoded)
    }
    func savePosition(_ id: String, position: ResumePosition) {
        updatePosition(id, position)
        enqueue("/api/profile/positions/" + id, body: ["seconds": position.seconds, "duration": position.duration])
    }
    func importMarks(_ values: [String: Mark]) async throws {
        await flush()
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(values))
        _ = try await API.data("/api/profile/import", body: ["data": ["marks": object], "overwrite": true])
        try await refresh()
    }
    private func enqueue(_ path: String, body: [String: Any]) {
        let previous = writes
        let endpoint = API.url(path).absoluteString
        writes = Task {
            await previous?.value
            do { _ = try await API.data(endpoint, body: body) }
            catch { onError?("Couldn’t sync with your other devices. \(error.localizedDescription)") }
        }
    }
    private func enqueueRaw(_ path: String, json: Data) {
        let previous = writes
        let endpoint = API.url(path).absoluteString
        writes = Task {
            await previous?.value
            do { _ = try await API.raw(endpoint, json: json) }
            catch { onError?("Couldn’t sync with your other devices. \(error.localizedDescription)") }
        }
    }
    private func enqueueDelete(_ path: String) {
        let previous = writes
        let endpoint = API.url(path).absoluteString
        writes = Task {
            await previous?.value
            do { _ = try await API.data(endpoint, method: "DELETE") }
            catch { onError?("Couldn’t sync with your other devices. \(error.localizedDescription)") }
        }
    }
    func flush() async { await writes?.value }
    func disconnect() { isLive = false; stream?.cancel(); stream = nil }
    private func apply(_ snapshot: SharedSnapshot) {
        marks = snapshot.marks; positions = snapshot.positions; artistMarks = snapshot.artistMarks ?? [:]; playlists = snapshot.playlists ?? [:]
        onMarks?(marks); onPositions?(positions); onArtistMarks?(artistMarks); onPlaylists?(playlists); onConnected?()
    }
    private func updatePosition(_ id: String, _ position: ResumePosition) {
        guard positions[id] != position else { return }
        positions[id] = position; onPositions?(positions)
    }
    private func subscribe() {
        stream = Task {
            while !Task.isCancelled {
                do {
                    let (bytes, response) = try await API.session.bytes(from: API.url("/api/profile/events"))
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ServiceError(message: "Couldn’t connect to shared lists.") }
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        guard line.hasPrefix("data: "), let data = String(line.dropFirst(6)).data(using: .utf8) else { continue }
                        let event = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                        if event?["type"] as? String == "snapshot" {
                            let snapshot = try JSONDecoder().decode(SharedSnapshot.self, from: data)
                            isLive = true
                            apply(snapshot)
                        } else if let type = event?["type"] as? String, let id = event?["id"] as? String, let value = event?["value"], type == "marks" || type == "positions" || type == "artistMarks" || type == "playlists" {
                            if type == "artistMarks", let flag = value as? Bool {
                                artistMarks[id] = flag; onArtistMarks?(artistMarks)
                            } else if type == "playlists" {
                                if value is NSNull {
                                    playlists.removeValue(forKey: id); onPlaylists?(playlists)
                                } else {
                                    let payload = try JSONSerialization.data(withJSONObject: value)
                                    playlists[id] = try JSONDecoder().decode(PlaylistRecord.self, from: payload)
                                    onPlaylists?(playlists)
                                }
                            } else {
                                let payload = try JSONSerialization.data(withJSONObject: value)
                                if type == "marks" { marks[id] = try JSONDecoder().decode(Mark.self, from: payload); onMarks?(marks) }
                                if type == "positions" { updatePosition(id, try JSONDecoder().decode(ResumePosition.self, from: payload)) }
                            }
                        }
                    }
                    isLive = false
                } catch {
                    isLive = false
                    if Task.isCancelled { return }
                    onError?("Shared library connection interrupted. Reconnecting.")
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }
}
