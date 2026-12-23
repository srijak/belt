import Foundation
import Observation
import Security
import BeltCore

/// A song ready to sing, whichever place it came from.
struct PlayableSong: Identifiable, Equatable {
    enum Source {
        case bundled(BundledSong)
        /// Audio on disk: a Held track, or a song learned on this phone.
        case recorded(vocal: URL?, backing: URL?)
    }

    let id: String
    let title: String
    let credit: String
    let difficulty: Int?
    let track: MelodyTrack
    let source: Source

    static func == (a: PlayableSong, b: PlayableSong) -> Bool { a.id == b.id }

    init(_ s: BundledSong) {
        id = s.id
        title = s.title
        credit = s.credit
        difficulty = s.difficulty
        track = s.track
        source = .bundled(s)
    }

    init(entry: TrackIndexEntry, track: MelodyTrack, vocal: URL?, backing: URL?) {
        id = "held/" + entry.id
        title = entry.title
        credit = entry.artist ?? ""
        difficulty = entry.difficulty
        self.track = track
        source = .recorded(vocal: vocal, backing: backing)
    }

    init(_ s: SavedSong) {
        id = "mine/" + s.id
        title = s.title
        credit = s.artist
        difficulty = nil
        track = s.track
        source = .recorded(vocal: s.vocal, backing: s.backing)
        shaky = s.quality == .shaky
    }

    /// The melody was worked out by machine and may be wrong in places.
    private(set) var shaky = false

    var hasBacking: Bool {
        switch source {
        case .bundled: return true
        case .recorded(_, let backing): return backing != nil
        }
    }

    /// Recorded backing can't change key; synthesized backing can.
    var canTranspose: Bool {
        if case .recorded(_, .some) = source { return false }
        return true
    }

    var rangeLabel: String {
        let m = track.notes.map(\.midi)
        guard let lo = m.min(), let hi = m.max() else { return "" }
        return "\(Music.name(lo))–\(Music.name(hi))"
    }
}

/// Bundled songs plus an optional private library in Held's format,
/// read through the GitHub contents API exactly as Held does.
@MainActor
@Observable
final class Library {
    private(set) var held: [PlayableSong] = []
    /// Songs learned from a file or from the room.
    private(set) var mine: [PlayableSong] = []
    private(set) var entries: [TrackIndexEntry] = []
    private(set) var busy: String?
    var error: String?

    var repo: String { didSet { UserDefaults.standard.set(repo, forKey: "lib.repo") } }
    var branch: String { didSet { UserDefaults.standard.set(branch, forKey: "lib.branch") } }
    var token: String { didSet { Keychain.set(token, key: "lib.token") } }

    let bundled = SongBook.all.map { PlayableSong($0) }

    private static let dir = URL.documentsDirectory.appending(path: "Tracks")

    init() {
        repo = UserDefaults.standard.string(forKey: "lib.repo") ?? ""
        branch = UserDefaults.standard.string(forKey: "lib.branch") ?? "master"
        token = Keychain.get("lib.token") ?? ""
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: Self.dir.appending(path: "_index.json")),
           let index = try? JSONDecoder().decode(TrackIndex.self, from: data) {
            entries = index.tracks
        }
        rescan()
        reloadMine()
    }

    func reloadMine() { mine = SavedSong.all().map { PlayableSong($0) } }

    func deleteMine(_ song: PlayableSong) {
        SavedSong.delete(id: String(song.id.dropFirst("mine/".count)))
        reloadMine()
    }

    private static func file(_ e: TrackIndexEntry, _ suffix: String) -> URL {
        // Ids come from a remote file: keep them inside our folder.
        let safe = e.id.replacingOccurrences(of: "/", with: "_")
        return dir.appending(path: safe + suffix)
    }

    private func rescan() {
        let fm = FileManager.default
        held = entries.compactMap { e in
            guard let data = try? Data(contentsOf: Self.file(e, ".json")),
                  let track = try? JSONDecoder().decode(MelodyTrack.self, from: data),
                  !track.notes.isEmpty else { return nil }
            let v = Self.file(e, ".m4a"), b = Self.file(e, ".backing.m4a")
            return PlayableSong(entry: e, track: track,
                                vocal: fm.fileExists(atPath: v.path) ? v : nil,
                                backing: fm.fileExists(atPath: b.path) ? b : nil)
        }
    }

    func isDownloaded(_ e: TrackIndexEntry) -> Bool { held.contains { $0.id == "held/" + e.id } }

    private func fetch(_ path: String) async throws -> Data {
        let r = repo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.split(separator: "/").count == 2,
              let p = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://api.github.com/repos/\(r)/contents/\(p)?ref=\(branch)")
        else { throw Failure(message: "Set the repo as owner/name.") }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if !token.isEmpty { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        switch status {
        case 200: return data
        case 401: throw Failure(message: "GitHub rejected the token. Make a new one.")
        case 403: throw Failure(message: "The token can't read this repo, or GitHub is rate-limiting.")
        case 404: throw Failure(message: "Not found: \(path) on \(branch). A private repo also says this when the token is missing.")
        default: throw Failure(message: "GitHub answered \(status) for \(path).")
        }
    }

    func refresh() async {
        guard busy == nil else { return }
        busy = "index"
        defer { busy = nil }
        do {
            let data = try await fetch("index.json")
            entries = try JSONDecoder().decode(TrackIndex.self, from: data).tracks
            try data.write(to: Self.dir.appending(path: "_index.json"))
            error = nil
            rescan()
        } catch { self.error = Failure.text(error) }
    }

    func download(_ e: TrackIndexEntry) async {
        guard busy == nil else { return }
        busy = e.id
        defer { busy = nil }
        do {
            let data = try await fetch(e.file)
            _ = try JSONDecoder().decode(MelodyTrack.self, from: data)
            // Audio first, so a failed clip never leaves a silent song behind.
            if let a = e.audio { try await fetch(a).write(to: Self.file(e, ".m4a")) }
            if let b = e.backing { try await fetch(b).write(to: Self.file(e, ".backing.m4a")) }
            try data.write(to: Self.file(e, ".json"))
            error = nil
            rescan()
        } catch { self.error = Failure.text(error) }
    }

    func remove(_ e: TrackIndexEntry) {
        for s in [".json", ".m4a", ".backing.m4a"] {
            try? FileManager.default.removeItem(at: Self.file(e, s))
        }
        rescan()
    }
}

struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    static func text(_ e: Error) -> String { e.localizedDescription }
}

enum Keychain {
    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.srijak.belt",
         kSecAttrAccount as String: key]
    }

    static func set(_ value: String, key: String) {
        SecItemDelete(query(key) as CFDictionary)
        guard !value.isEmpty else { return }
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
