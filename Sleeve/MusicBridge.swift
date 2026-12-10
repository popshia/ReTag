import Foundation
import iTunesLibrary
import SleeveCore

/// Talks to Music.app through JavaScript for Automation, run by /usr/bin/osascript off the main thread.
/// macOS asks the user once to allow Sleeve to control Music.
enum MusicBridge {
    struct PlaylistInfo: Codable, Hashable, Identifiable {
        var name: String
        var kind: String     // userPlaylist, subscriptionPlaylist, folderPlaylist
        var parent: String
        var count: Int
        var id: String { name }
    }

    enum BridgeError: LocalizedError {
        case script(String)
        case notAuthorized  // macOS Privacy & Security → Automation has Music turned off for Sleeve
        var errorDescription: String? {
            switch self {
            case .script(let s): "Music.app: \(s)"
            case .notAuthorized: String(localized: "Sleeve isn't allowed to control Music. Turn on Music under Sleeve in System Settings → Privacy & Security → Automation.")
            }
        }
    }

    // names match ignoring surrounding spaces ("中 ") and either spelling of Favo(u)rite Songs
    static let find = """
      const key = n => n.trim().toLowerCase().replace(/^favorite songs$/, "favourite songs");
      const listNames = M.playlists.name().map(key), listIDs = M.playlists.id();  // one call each: asking every playlist took seconds
      const find = n => { const i = listNames.indexOf(key(n)); return i < 0 ? null : M.playlists.byId(listIDs[i]); };
    """

    static let readJS = """
    function run(argv){
      const M = Application("Music");
      \(find)
      const names = JSON.parse(argv[0]);
      const F = ["persistentID","name","artist","album","albumArtist","trackNumber","discNumber","duration","genre"];
      const srcs = names === null ? [M.libraryPlaylists[0]] : names.map(find).filter(p => p);
      const missing = names === null ? [] : names.filter(n => !find(n));  // renamed or deleted in Music
      const out = [], seen = new Set();
      for (const src of srcs) {
        const t = src.tracks, cols = {};
        F.forEach(f => cols[f] = t[f]());
        let cloud = []; try { cloud = t.cloudStatus(); } catch (e) {}  // fails without iCloud Music Library
        for (let i = 0; i < cols.persistentID.length; i++) {
          if (seen.has(cols.persistentID[i])) continue;
          seen.add(cols.persistentID[i]);
          const r = {}; F.forEach(f => r[f] = cols[f][i] ?? (f === "duration" || f.endsWith("Number") ? 0 : ""));
          if (cloud[i]) r.cloud = cloud[i];
          out.push(r);
        }
      }
      return JSON.stringify({tracks: out, missing});
    }
    """

    static let listJS = """
    function run(){
      const M = Application("Music");
      const out = [];
      for (const p of M.playlists()) {
        // Music can drop or reorder playlists while this runs (iCloud sync): skip any that vanish (-1728).
        try {
          if (!["none", "folder"].includes(p.specialKind())) continue;
          let parent = ""; try { parent = p.parent.name() } catch (e) {}
          let count = 0; try { count = p.tracks.length } catch (e) {}
          out.push({ name: p.name(), kind: p.class(), parent, count });
        } catch (e) {}
      }
      return JSON.stringify(out);
    }
    """

    static let writeJS = """
    ObjC.import("Foundation");
    function run(argv){
      const M = Application("Music");
      \(find)
      const plan = JSON.parse($.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null).js);
      const scopes = [M.libraryPlaylists[0]].concat(plan.playlists.map(find).filter(p => p));
      // Music's database ID for every persistent ID, read once per scope: far faster than a whose() query
      // per song and scope. Not positions: the bulk lists don't come back in the playlist's order.
      const index = scopes.map(s => {
        const at = new Map(), db = s.tracks.id();
        s.tracks.persistentID().forEach((id, i) => at.set(id, (at.get(id) || []).concat(db[i])));
        return at;
      });
      // a song that's in neither (dragged from another playlist, outside the library) is looked for in the other
      // playlists, only when needed: one query per playlist
      let others = null;
      const foundIn = {};  // playlist names for songs found outside the scopes, so Sleeve can read them back there
      const elsewhere = pid => {
        if (!others) others = M.playlists().filter(p => { try { return p.class() !== "subscriptionPlaylist" && !scopes.some(s => s.id() === p.id()) } catch (e) { return false } });
        for (const p of others) { try { const f = p.tracks.whose({persistentID: pid})(); if (f.length) { foundIn[pid] = p.name(); return f; } } catch (e) {} }
        return [];
      };
      const res = {};
      const progress = argv[1];  // "<songs done> <current ID>", read by Sleeve to show where the write is
      let n = 0;
      for (const pid in plan.writes) {
        if (progress) $(n + " " + pid).writeToFileAtomicallyEncodingError(progress, true, $.NSUTF8StringEncoding, null);
        n++;
        let hits = [];
        scopes.forEach((s, k) => {
          for (const db of index[k].get(pid) || []) {
            const tr = s.tracks.byId(db);
            // check before writing, in case the library changed since it was read
            if (tr.persistentID() === pid) hits.push(tr); else hits = hits.concat(s.tracks.whose({persistentID: pid})());
          }
        });
        if (!hits.length) hits = elsewhere(pid);
        if (!hits.length) { res[pid] = "not found"; continue; }
        try {
          const w = plan.writes[pid];
          for (const tr of hits) for (const f in w) tr[f] = w[f];
          // read back here, song by song, instead of reading the whole library again afterwards
          const stuck = hits.every(tr => Object.keys(w).every(f => tr[f]() === w[f]));
          res[pid] = !stuck ? "unchanged" : foundIn[pid] ? "ok@" + foundIn[pid] : "ok";
        } catch (e) { res[pid] = "error: " + e.message; }
        if (n % 20 === 0) delay(0.05);  // a breath every 20 songs, so Music can answer clicks and sync between writes
      }
      return JSON.stringify(res);
    }
    """

    // only the IDs: a fraction of a full read, enough to tell whether there's anything new
    static let idsJS = """
    function run(argv){
      const M = Application("Music");
      \(find)
      const names = JSON.parse(argv[0]);
      const srcs = names === null ? [M.libraryPlaylists[0]] : names.map(find).filter(p => p);
      return JSON.stringify([].concat(...srcs.map(s => s.tracks.persistentID())));
    }
    """

    /// Which of these songs Sleeve can still change: those in the library or in a playlist of your own.
    /// Songs only in playlists you follow can't be renamed, so they're left out.
    static let writableJS = """
    function run(argv){
      const M = Application("Music"), want = new Set(JSON.parse(argv[0])), ok = new Set();
      const take = ids => ids.forEach(x => { if (want.has(x)) ok.add(x) });
      take(M.libraryPlaylists[0].tracks.persistentID());
      M.userPlaylists().forEach(p => { try { if (p.class() === "userPlaylist") take(p.tracks.persistentID()) } catch (e) {} });
      return JSON.stringify([...ok]);
    }
    """

    // what you drag out of Music is selected there, so a drop reads the selection (the drag itself only carries Music's own IDs)
    /// Removes songs from the library (and so from every playlist). Music only deletes a song asked for by its
    /// own kind (file track, shared track, URL track): a plain "track" gets an answer but stays. Each song is
    /// looked up again afterwards, so "ok" means it is really gone.
    static let deleteJS = """
    function run(argv){
      const M = Application("Music"), lib = M.libraryPlaylists[0], res = {};
      const kinds = {fileTrack: "fileTracks", sharedTrack: "sharedTracks", urlTrack: "urlTracks"};
      for (const pid of JSON.parse(argv[0])) {
        try {
          const found = lib.tracks.whose({persistentID: pid})();
          if (!found.length) { res[pid] = "not in the library any more"; continue; }
          const t = found[0], kind = kinds[t.class()];
          if (!kind) { res[pid] = "Music can't delete a " + t.class(); continue; }
          M.delete(lib[kind].byId(t.id()));
          res[pid] = lib.tracks.whose({persistentID: pid})().length ? "Music kept it" : "ok";
        } catch (e) { res[pid] = e.message; }
      }
      return JSON.stringify(res);
    }
    """

    /// Deletes songs from the library. Returns the IDs that are gone and, for the rest, what Music said.
    /// Song ID -> the album Music files it under, from Music's own library database (read-only, Music isn't asked).
    /// Songs with the same names can sit under two of these, and Music then shows the album twice.
    static func albumIDs() async throws -> [String: String] {
        if Demo.on { return [:] }
        return try await Task.detached(priority: .userInitiated) {
            let lib = try ITLibrary(apiVersion: "1.1")
            var out: [String: String] = [:]
            for item in lib.allMediaItems where item.mediaKind == .kindSong {
                out[String(format: "%016llX", item.persistentID.uint64Value)] = String(item.album.persistentID.uint64Value, radix: 16)
            }
            return out
        }.value
    }

    /// Each album's own cover from Music's library database, saved as a file the Deck can show. Albums whose songs
    /// have no artwork are left out.
    static func covers(_ tracks: [LocalTrack]) async -> [AlbumKey: String] {
        if Demo.on { return [:] }
        let albumOf = Dictionary(tracks.map { ($0.persistentID, $0.albumKey) }, uniquingKeysWith: { a, _ in a })
        return await Task.detached(priority: .userInitiated) {
            guard let lib = try? ITLibrary(apiVersion: "1.1") else { return [:] }
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Covers")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var out: [AlbumKey: String] = [:]
            for item in lib.allMediaItems where item.hasArtworkAvailable {
                let id = String(format: "%016llX", item.persistentID.uint64Value)
                guard let key = albumOf[id], out[key] == nil, let data = item.artwork?.imageData else { continue }
                let file = dir.appendingPathComponent("\(id).art")
                if (try? data.write(to: file, options: .atomic)) != nil { out[key] = file.absoluteString }
            }
            return out
        }.value
    }

    /// Renames the album of these songs for a moment and back, so Music files them again by their names. Returns how
    /// many have their own album name again: the others still end in " (Sleeve)".
    static func rejoin(_ ids: [String]) async throws -> Int {
        let arg = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try JSONDecoder().decode(Int.self, from: try await osa(rejoinJS, [arg]))
    }

    static let rejoinJS = """
    function run(argv){
      const lib = Application("Music").libraryPlaylists[0];
      const want = new Set(JSON.parse(argv[0]));
      const db = lib.tracks.id(), ts = [];
      lib.tracks.persistentID().forEach((p, i) => { if (want.has(p)) ts.push(lib.tracks.byId(db[i])); });
      const names = ts.map(t => t.album());
      try { ts.forEach((t, i) => t.album = names[i] + " (Sleeve)"); delay(1); }
      finally { ts.forEach((t, i) => { try { t.album = names[i]; } catch (e) {} }); }  // always put the names back
      return JSON.stringify(ts.filter((t, i) => t.album() === names[i]).length);
    }
    """

    static func delete(_ ids: [String]) async throws -> (gone: Set<String>, failed: [String: String]) {
        let arg = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let res = try JSONDecoder().decode([String: String].self, from: try await osa(deleteJS, [arg]))
        return (Set(res.filter { $0.value == "ok" }.keys), res.filter { $0.value != "ok" })
    }

    // the selected songs in full, wherever they were selected: songs in a playlist like Favourite Songs needn't be in the library
    static let selectionJS = """
    function run(){
      const F = ["persistentID","name","artist","album","albumArtist","trackNumber","discNumber","duration","genre"];
      const tracks = [], playlists = [];
      for (const t of Application("Music").selection()) {
        try {
          const r = {};
          F.forEach(f => { let v; try { v = t[f]() } catch (e) {} r[f] = v ?? (f === "duration" || f.endsWith("Number") ? 0 : ""); });
          try { const c = t.cloudStatus(); if (c) r.cloud = c; } catch (e) {}
          if (r.persistentID) tracks.push(r);
          try { const c = t.container; if (c.class() !== "libraryPlaylist" && !playlists.includes(c.name())) playlists.push(c.name()); } catch (e) {}
        } catch (e) {}
      }
      return JSON.stringify({tracks, playlists});
    }
    """

    static func osa(_ script: String, _ args: [String]) async throws -> Data {
        // every read and write of Music comes through here
        if Demo.on { throw BridgeError.script(String(localized: "This is the demo copy: it doesn't read or change Music.")) }
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-l", "JavaScript", "-e", script] + args
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                do {
                    try p.run()
                    let data = out.fileHandleForReading.readDataToEndOfFile()
                    let errData = err.fileHandleForReading.readDataToEndOfFile()
                    p.waitUntilExit()
                    if p.terminationStatus != 0 {
                        let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        cont.resume(throwing: message.contains("-1743") ? BridgeError.notAuthorized : BridgeError.script(message))
                    } else {
                        cont.resume(returning: data)
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// Tracks of these playlists/folders (deduplicated), or of the whole library when nil,
    /// and the names Music no longer has.
    static func read(_ playlists: [String]?) async throws -> (tracks: [LocalTrack], missing: [String]) {
        struct Read: Decodable { var tracks: [LocalTrack]; var missing: [String] }
        let arg = String(decoding: try JSONEncoder().encode(playlists), as: UTF8.self)
        let r = try JSONDecoder().decode(Read.self, from: try await osa(readJS, [arg]))
        return (r.tracks, r.missing)
    }

    static func tracks(_ playlists: [String]?) async throws -> [LocalTrack] { try await read(playlists).tracks }

    /// Persistent IDs only, of these playlists/folders or of the whole library when nil.
    static func ids(_ playlists: [String]?) async throws -> [String] {
        let arg = String(decoding: try JSONEncoder().encode(playlists), as: UTF8.self)
        return try JSONDecoder().decode([String].self, from: try await osa(idsJS, [arg]))
    }

    static func writable(_ ids: [String]) async throws -> Set<String> {
        let arg = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return Set(try JSONDecoder().decode([String].self, from: try await osa(writableJS, [arg])))
    }

    /// The songs selected in Music (an album selects all of its songs) and the playlists they were selected in.
    static func selection() async throws -> (tracks: [LocalTrack], playlists: [String]) {
        struct Picked: Decodable { var tracks: [LocalTrack]; var playlists: [String] }
        let p = try JSONDecoder().decode(Picked.self, from: try await osa(selectionJS, []))
        return (p.tracks, p.playlists)
    }

    static func playlists() async throws -> [PlaylistInfo] {
        try JSONDecoder().decode([PlaylistInfo].self, from: try await osa(listJS, []))
    }

    static func musicVersion() async throws -> String {
        String(decoding: try await osa("function run(){ return Application(\"Music\").version(); }", []), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// persistentID -> "ok" ("ok@<playlist>" when it was found outside the library and these playlists), "unchanged"
    /// when Music still shows the old names, "not found" or an error. Every copy with that ID in the library or the
    /// playlists is written and read back.
    static func write(_ writes: [String: [Field: String]], playlists: [String],
                      progress: (@Sendable (Int, String) async -> Void)? = nil) async throws -> [String: String] {
        struct Plan: Encodable { var playlists: [String]; var writes: [String: [String: String]] }
        let plan = Plan(playlists: playlists, writes: writes.mapValues { w in
            Dictionary(uniqueKeysWithValues: w.map { ($0.key.rawValue, $0.value) })
        })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sleeve-\(UUID().uuidString).json")
        try JSONEncoder().encode(plan).write(to: file)
        let progressFile = file.deletingPathExtension().appendingPathExtension("progress")
        // the script writes its place to a file; reading it a few times a second costs nothing next to the write
        let poll = Task.detached {
            while !Task.isCancelled {
                if let progress, let line = try? String(contentsOf: progressFile, encoding: .utf8),
                   case let parts = line.split(separator: " "), parts.count == 2, let n = Int(parts[0]) {
                    await progress(n, String(parts[1]))
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer {
            poll.cancel()
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: progressFile)
        }
        return try JSONDecoder().decode([String: String].self, from: try await osa(writeJS, [file.path, progressFile.path]))
    }
}
