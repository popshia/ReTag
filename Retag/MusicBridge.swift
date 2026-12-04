import Foundation
import RetagCore

/// Talks to Music.app through JavaScript for Automation, run by /usr/bin/osascript off the main thread.
/// macOS asks the user once to allow Retag to control Music.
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
        case notAuthorized  // macOS Privacy & Security → Automation has Music turned off for Retag
        var errorDescription: String? {
            switch self {
            case .script(let s): "Music.app: \(s)"
            case .notAuthorized: String(localized: "Retag isn't allowed to control Music. Turn on Music under Retag in System Settings → Privacy & Security → Automation.")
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
      // positions of every ID, read once per scope: far faster than a whose() query per song and scope
      const index = scopes.map(s => {
        const at = new Map();
        s.tracks.persistentID().forEach((id, i) => at.set(id, (at.get(id) || []).concat(i)));
        return at;
      });
      const res = {};
      for (const pid in plan.writes) {
        let hits = [];
        scopes.forEach((s, k) => {
          for (const i of index[k].get(pid) || []) {
            const tr = s.tracks[i];
            // the playlist may have changed since it was read: never write a song by a stale position
            if (tr.persistentID() === pid) hits.push(tr); else hits = hits.concat(s.tracks.whose({persistentID: pid})());
          }
        });
        if (!hits.length) { res[pid] = "not found"; continue; }
        try {
          for (const tr of hits) for (const f in plan.writes[pid]) tr[f] = plan.writes[pid][f];
          res[pid] = "ok";
        } catch (e) { res[pid] = "error: " + e.message; }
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

    // what you drag out of Music is selected there, so a drop reads the selection (the drag itself only carries Music's own IDs)
    /// Removes songs from the library (and so from every playlist). Deletes from the last position back,
    /// so positions read at the start stay right, and checks each ID before deleting.
    static let deleteJS = """
    function run(argv){
      const M = Application("Music");
      const want = new Set(JSON.parse(argv[0]));
      const t = M.libraryPlaylists[0].tracks, ids = t.persistentID(), res = {};
      for (let i = ids.length - 1; i >= 0; i--) {
        if (!want.has(ids[i])) continue;
        try {
          const tr = t[i];
          if (tr.persistentID() !== ids[i]) { res[ids[i]] = "moved"; continue; }
          M.delete(tr);
          res[ids[i]] = "ok";
        } catch (e) { res[ids[i]] = "error: " + e.message; }
      }
      want.forEach(id => { if (!res[id]) res[id] = "not found"; });
      return JSON.stringify(res);
    }
    """

    /// Deletes songs from the library. Returns the IDs that are gone.
    static func delete(_ ids: [String]) async throws -> Set<String> {
        let arg = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        let res = try JSONDecoder().decode([String: String].self, from: try await osa(deleteJS, [arg]))
        return Set(res.filter { $0.value == "ok" }.keys)
    }

    static let selectionJS = """
    function run(){
      return JSON.stringify(Application("Music").selection().map(t => { try { return t.persistentID() } catch (e) { return null } }).filter(x => x));
    }
    """

    static func osa(_ script: String, _ args: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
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

    /// Persistent IDs of the songs selected in Music (an album selects all of its songs).
    static func selection() async throws -> [String] {
        try JSONDecoder().decode([String].self, from: try await osa(selectionJS, []))
    }

    static func playlists() async throws -> [PlaylistInfo] {
        try JSONDecoder().decode([PlaylistInfo].self, from: try await osa(listJS, []))
    }

    /// persistentID -> "ok" or an error. Every copy with that ID in the library or the playlists is written.
    static func write(_ writes: [String: [Field: String]], playlists: [String]) async throws -> [String: String] {
        struct Plan: Encodable { var playlists: [String]; var writes: [String: [String: String]] }
        let plan = Plan(playlists: playlists, writes: writes.mapValues { w in
            Dictionary(uniqueKeysWithValues: w.map { ($0.key.rawValue, $0.value) })
        })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("retag-\(UUID().uuidString).json")
        try JSONEncoder().encode(plan).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try JSONDecoder().decode([String: String].self, from: try await osa(writeJS, [file.path]))
    }
}
