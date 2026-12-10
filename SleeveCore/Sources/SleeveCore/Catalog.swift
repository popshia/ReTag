import Foundation

/// iTunes Search API client: disk-cached, paced to the public ~20 requests/minute limit.
public actor Catalog {
    let cacheDir: URL
    let delay: TimeInterval
    var last = Date.distantPast

    public init(cacheDir: URL, delay: TimeInterval = 3.1) {
        self.cacheDir = cacheDir
        self.delay = delay
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    struct Response: Decodable { var results: [CatalogTrack] }

    func get(_ endpoint: String, _ params: [String: String]) async throws -> [CatalogTrack] {
        var comps = URLComponents(string: "https://itunes.apple.com/\(endpoint)")!
        comps.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let url = comps.url!
        let file = cacheDir.appendingPathComponent(Self.cacheName(endpoint, params))
        if let data = Self.fresh(file), let r = try? JSONDecoder().decode(Response.self, from: data) {
            return r.results
        }
        // shortcut: fixed pacing for the free API; an Apple Music API developer token would allow far more
        var attempt = 0
        while true {
            let wait = last.addingTimeInterval(delay).timeIntervalSinceNow
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            last = Date()
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.setValue("sleeve/1.0", forHTTPHeaderField: "User-Agent")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw URLError(.badServerResponse) }  // 403/429 = throttled
                let r = try JSONDecoder().decode(Response.self, from: data)
                // an empty search isn't kept: the song may reach that store later
                if endpoint != "search" || !r.results.isEmpty { try? data.write(to: file, options: .atomic) }
                return r.results
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                attempt += 1
                if attempt >= 4 { throw error }
                try await Task.sleep(for: .seconds(15 * attempt))
            }
        }
    }

    /// Cache file name: FNV-1a of the raw, sorted parameters. Simple on purpose, so other tools
    /// (import_cache.py) can compute the same name.
    public static func cacheName(_ endpoint: String, _ params: [String: String]) -> String {
        let raw = endpoint + "?" + params.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let h = raw.unicodeScalars.reduce(into: UInt64(1469598103934665603)) { h, c in h = (h ^ UInt64(c.value)) &* 1099511628211 }
        return "\(endpoint)-\(String(h, radix: 16)).json"
    }

    public func searchSong(_ term: String, store: String) async throws -> [CatalogTrack] {
        try await get("search", ["term": term, "entity": "song", "country": store, "limit": "25"])
    }

    /// Tracks of many albums, up to 10 per request (the lookup endpoint takes comma-separated IDs).
    /// Each album is cached on its own, so later batches reuse it whatever albums they group.
    public func albumTracks(_ ids: [Int], store: String) async throws -> [Int: [CatalogTrack]] {
        var out: [Int: [CatalogTrack]] = [:], missing: [Int] = []
        for id in Set(ids) {
            if let data = Self.fresh(albumFile(id, store)), let rows = try? JSONDecoder().decode([CatalogTrack].self, from: data) {
                out[id] = rows
            } else {
                missing.append(id)
            }
        }
        for chunk in stride(from: 0, to: missing.count, by: 10).map({ Array(missing[$0..<min($0 + 10, missing.count)]) }) {
            var rows = try await get("lookup", ["id": chunk.map(String.init).joined(separator: ","), "entity": "song",
                                                "country": store, "limit": "200"])
            if rows.count >= 200 {  // result cap hit: some album may be cut short, fetch them one by one
                rows = []
                for id in chunk {
                    rows += try await get("lookup", ["id": String(id), "entity": "song", "country": store, "limit": "200"])
                }
            }
            let tracks = Dictionary(grouping: rows.filter { $0.wrapperType == "track" }, by: { $0.collectionId ?? 0 })
            for id in chunk {
                out[id] = tracks[id] ?? []  // empty = not sold in this store, which is itself a signal
                if let data = try? JSONEncoder().encode(out[id]) { try? data.write(to: albumFile(id, store), options: .atomic) }
            }
        }
        return out
    }

    /// Answers are kept for 30 days: stores add albums and fix names, and "not sold here" isn't forever.
    static let maxAge: TimeInterval = 30 * 24 * 3600

    static func fresh(_ file: URL) -> Data? {
        guard let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
              Date().timeIntervalSince(date) < maxAge else { return nil }
        return try? Data(contentsOf: file)
    }

    nonisolated func albumFile(_ id: Int, _ store: String) -> URL { cacheDir.appendingPathComponent("album-\(store)-\(id).json") }

    /// Album IDs from Apple Music's own web search, for songs the search API doesn't list yet: new releases reach
    /// it days after they reach the store. Only answers that found something are kept.
    /// shortcut: reads album links out of the search page; the Apple Music API with a developer token searches directly.
    public func webAlbums(_ term: String, store: String) async -> [Int] {
        let file = cacheDir.appendingPathComponent(Self.cacheName("web", ["term": term, "country": store]))
        if let data = Self.fresh(file), let ids = try? JSONDecoder().decode([Int].self, from: data) { return ids }
        var comps = URLComponents(string: "https://music.apple.com/\(store)/search")!
        comps.queryItems = [URLQueryItem(name: "term", value: term)]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("sleeve/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req), let html = String(data: data, encoding: .utf8) else { return [] }
        var ids: [Int] = []
        for m in html.matches(of: #/\/album\/[^\/"?\\]+\/(\d+)/#) { if let id = Int(m.1), !ids.contains(id) { ids.append(id) } }
        ids = Array(ids.prefix(5))
        if !ids.isEmpty, let data = try? JSONEncoder().encode(ids) { try? data.write(to: file, options: .atomic) }
        return ids
    }

    /// The artist's picture on Apple Music, read from the artist page's preview image (the free search API has none).
    /// shortcut: depends on the page's og:image tag; the Apple Music API with a developer token has artwork directly.
    public func artistPhoto(id: Int, store: String) async -> URL? {
        let file = cacheDir.appendingPathComponent("artist-\(id).txt")
        if let s = try? String(contentsOf: file, encoding: .utf8) { return URL(string: s) }
        guard let page = URL(string: "https://music.apple.com/\(store)/artist/\(id)") else { return nil }
        var req = URLRequest(url: page, timeoutInterval: 20)
        req.setValue("sleeve/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req), let html = String(data: data, encoding: .utf8),
              let m = html.firstMatch(of: #/<meta property="og:image" content="([^"]+)"/#) else { return nil }
        // the preview is a 1200x630 banner: ask the image server for a square instead
        let square = String(m.1).replacing(#/\/\d+x\d+\w*\.(png|jpg)$/#, with: "/200x200cc.jpg")
        try? square.write(to: file, atomically: true, encoding: .utf8)
        return URL(string: square)
    }

    public func clearCache() {
        try? FileManager.default.removeItem(at: cacheDir)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }
}
