import AppKit
import CoreServices
import Foundation
import SleeveCore
import ServiceManagement
@preconcurrency import UserNotifications

/// Settings keys shared by the engine and @AppStorage in the views.
enum Pref {
    static let sources = "sources"                 // JSON array of playlist/folder names
    static let wholeLibrary = "wholeLibrary"
    static let jp = "regionJP", tw = "regionTW", en = "regionEN"
    static let autoWrite = "autoWrite"
    static let scheduleOn = "scheduleOn", scheduleHours = "scheduleHours"
    static let watchLibrary = "watchLibrary"
    static let backgroundAutoWrite = "backgroundAutoWrite"
    static let hideDock = "hideDock"
    static let keepAwake = "keepAwake"
    static let sourceStore = "sourceStore"         // the store that last found songs by their current names (learned, not chosen)
    static let names = "nameSource"                // NameSource: where new names come from
    static let ignoreCache = "ignoreCache"         // Run looks at every song in the sources, not only new ones
    static let onboarded = "onboarded"             // first-launch setup finished (not registered: unset means "decide at launch")
    static let onboardingStep = "onboardingStep"   // where setup resumes, e.g. after a relaunch for the interface language
    static let checkUpdates = "checkUpdates"
    static let notify = "notifyBackground"
    static let fixOwn = "fixOwnFiles"              // also fix songs you added yourself (uploaded, matched, imported); off by default
    static let recheck = "recheckAll"              // languages or name source changed: the next Run checks every song again
    static let checkedRules = "checkedRules"       // the rules songs were last checked under, to notice changes made while closed
    static let splitsChecked = "splitsChecked"     // when the library was last checked for split albums
    static let artistsChecked = "artistsChecked"   // when the library was last checked for artists with two names
    static let sharedJoined = "sharedJoined"       // this Mac's own decisions joined the ones shared through iCloud Drive

    static let defaultSources = ["Favourite Songs", "中", "日", "書單", "anime"]

    static func register() {
        UserDefaults.standard.register(defaults: [
            sources: (try? String(decoding: JSONEncoder().encode(defaultSources), as: UTF8.self)) ?? "[]",
            jp: true, tw: true, en: true, autoWrite: false, scheduleOn: false, scheduleHours: 6.0,
            watchLibrary: false, backgroundAutoWrite: true, hideDock: false, keepAwake: true,
            names: NameSource.taiwan.rawValue, checkUpdates: true, notify: true,
        ])
    }

    static var sourceList: [String] {
        get { (try? JSONDecoder().decode([String].self, from: Data((UserDefaults.standard.string(forKey: sources) ?? "[]").utf8))) ?? [] }
        set { UserDefaults.standard.set(String(decoding: (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8), as: UTF8.self), forKey: sources) }
    }
}

/// The app was called ReTag, with folders named Retag: moves the old folder to the new name, once.
/// Nothing in these folders stores its own path, so the move breaks nothing.
private func renamed(_ dir: URL) -> URL {
    let fm = FileManager.default, old = dir.deletingLastPathComponent().appendingPathComponent("Retag")
    if !Demo.on, !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: dir) }
    return dir
}

/// A debug build started with -SleeveDemo: its own data folder (filled by scripts/demo.py) and no access to
/// Music, so the interface can be tried on made-up albums next to the real Sleeve.
enum Demo {
    #if DEBUG
    static let on = ProcessInfo.processInfo.arguments.contains("-SleeveDemo")
    #else
    static let on = false
    #endif
}

struct Backup: Codable, Identifiable, Hashable {
    var id: String { file }
    var file: String
    var date: Date
    var playlists: [String]
    var albums: [String]
    var before: [String: [Field: String]]
    var after: [String: [Field: String]]
    var songAlbums: [String: String]? = nil  // song ID -> the album it was written as part of; missing in backups before 2.6.1
    var failed: [String: String]? = nil      // song ID -> why its new names didn't stick; missing in backups before 2.7.1
    var auto: Bool? = nil                    // written by Auto write (complete albums, clear evidence) without a review
    var kind: String? = nil                  // what made it: "merge", "rename" (an artist name), "restore"; nil for a write
}

/// One album's part of a write in History, which can be restored by itself.
struct HistoryAlbum: Identifiable {
    var backup: Backup
    var album: String            // the album's name when it was checked, as in Backup.albums
    var title: String            // the name it was given
    var artist: String
    var artwork: URL?
    var ids: [String]
    var changes: [TrackChange]   // every song's change, titled where Sleeve knows the song
    var members: [Member]?       // where the songs sit on the album, when Sleeve knows the album
    var failed: [String: String]  // this album's songs that didn't stick, and why
    var id: String { backup.file + "|" + album }
    /// Nil for backups from before failures were saved.
    var succeeded: Bool? { backup.failed == nil ? nil : failed.isEmpty }
}

@MainActor
final class Engine: ObservableObject {
    enum Mode: Equatable {
        case newOnly, full
        case songs(Set<String>)  // songs dropped from Music; their whole albums are checked
    }

    // live run
    @Published var running = false
    @Published var stopping = false
    @Published var phase = String(localized: "Ready")
    @Published var current: AlbumRecord?
    @Published var done = 0
    @Published var total = 0
    @Published var startedAt: Date?
    @Published var results: [AlbumRecord] = []  // last run
    @Published var error: String? { didSet { if let error { log("alert: \(error)") } } }
    @Published var accessDenied = false             // the error is missing Music access; the alert offers System Settings
    @Published var writing = false                  // a write, merge or restore is changing Music
    @Published var progress: WriteProgress?         // where that write is, for the progress bar
    /// One thing at a time touches Music: no run during a write, no write during a run or another write.
    var busy: Bool { running || writing || checkingSplits || checkingArtists || planning }
    @Published var planning = false  // reading Music to say what Keep would rename
    @Published var searchingAgain = false  // Search Again, from reading Music until its run ends (not in busy: its run must start)
    /// Albums Music shows more than once, from the last split album check; saved, so the list outlives a relaunch.
    @Published var splits: [[AlbumRecord]] = []
    @Published var splitsChecked: Date?
    @Published var checkingSplits = false
    /// Artists with names in more than one language, from the last artist check, and the names you chose to keep.
    @Published var artistGroups: [ArtistGroup] = []
    @Published var artistPhotos: [Int: URL] = [:]  // artist ID -> picture, filled as Duplicate artists shows them
    @Published var artistChoices: [ArtistChoice] = []
    @Published var artistsChecked: Date?
    @Published var checkingArtists = false
    var keepNames: [String: String] { ArtistNames.map(artistChoices) }
    /// Groups that still need you: no name kept yet, or songs left under another name.
    var openArtistGroups: [ArtistGroup] {
        artistGroups.filter { g in
            guard let keep = artistChoices.first(where: { g.names.contains($0.keep) })?.keep else { return true }
            return g.names.contains { $0 != keep && (g.songs[$0] ?? 0) > 0 }
        }
    }
    // persisted
    @Published var review: [AlbumRecord] = []  // changes waiting for a human
    @Published var history: [Backup] = []
    @Published var lastRun: Date?
    @Published var lastCounts: [Int] = []  // albums checked, with changes, songs written; formatted when shown so it follows the language
    @Published var lastStopped = false             // the last run was stopped before the end
    /// Albums whose last write didn't stick, and why. They wait in Pending review, marked Not written.
    @Published var failures: [AlbumKey: String] = [:]
    /// Set after a write with albums that didn't stick: how many, for the alert that offers to show them.
    @Published var writeIssue: Int?
    private var lastWrite: [String: String] = [:]
    @Published var apart: [[AlbumKey]] = []  // "Keep Separate" on Split albums: not listed together again
    @Published var kept: [AlbumRecord] = []  // "Keep current names": not suggested again, but can still be written
    /// Albums the catalog didn't find, and when: their songs aren't marked seen, so Run looks again once a week.
    @Published var missed: [Missed] = []
    struct Missed: Codable { var record: AlbumRecord; var checked: Date }
    static let retryAfter: TimeInterval = 7 * 24 * 3600
    /// Albums you removed from the not-found list, by name: never listed there again, even after Check every song.
    private var dismissed: Set<AlbumKey> = []

    /// Stops looking for an album the catalog didn't find: its songs count as checked, like any found album's.
    func dismissMissed(_ key: AlbumKey) {
        guard let i = missed.firstIndex(where: { $0.record.key == key }) else { return }
        seen.formUnion(missed.remove(at: i).record.memberIDs)
        dismissed.insert(key)
        save(missed, "missed.json"); save(seen, "seen.json"); save(dismissed, "dismissed.json")
        pushShared()
    }

    // MARK: shared with your other Macs

    /// iCloud Drive's ReTag folder, when iCloud Drive is on (never in the demo). It keeps the app's old name:
    /// Macs still running ReTag share the same file.
    let sharedFile: URL? = {
        let drive = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        return Demo.on || !FileManager.default.fileExists(atPath: drive.path) ? nil : drive.appendingPathComponent("ReTag/memory.json")
    }()
    /// Albums kept on any Mac, by name; `kept` holds this Mac's records of them, with its own song IDs.
    private var sharedKept: Set<AlbumKey> = []
    private var keptKeys: Set<AlbumKey> = []  // kept's albums at the last save, to share only what changed
    private var sharedRead: Date?             // the shared file's date when last read
    private var sharedReady = false           // read once: until then nothing is written over it

    /// Takes what other Macs decided, when the shared file changed since the last read.
    /// shortcut: read on launch, on activation and before runs, so a change on a Mac left open in the background can
    /// overwrite one made elsewhere meanwhile; an NSFilePresenter would see changes as they come.
    func pullShared() {
        guard let file = sharedFile else { return }
        let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if sharedReady && date != nil && date == sharedRead { return }
        let local = SharedMemory(dismissed: dismissed, kept: sharedKept, artists: artistChoices)
        var shared: SharedMemory?
        if date != nil {
            guard let data = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(SharedMemory.self, from: data) else {
                log("iCloud Drive: can't read \(file.path), not sharing until it can be read")
                return  // never written over: it may hold another Mac's decisions
            }
            shared = s
        }
        sharedRead = date
        let first = !defaults.bool(forKey: Pref.sharedJoined)
        let next = first ? (shared ?? SharedMemory()).joined(with: local) : shared ?? local  // a deleted file is made again
        sharedReady = true
        defaults.set(true, forKey: Pref.sharedJoined)
        apply(next)
        if next != shared { pushShared() }
    }

    private func apply(_ s: SharedMemory) {
        let artistsChanged = s.artists != artistChoices
        dismissed = s.dismissed
        sharedKept = s.kept
        artistChoices = s.artists
        // removed on another Mac: off the list here too
        for m in missed where dismissed.contains(m.record.key) { seen.formUnion(m.record.memberIDs) }
        missed.removeAll { dismissed.contains($0.record.key) }
        // kept on another Mac: out of Review here too
        let keep = review.filter { sharedKept.contains($0.key) && !keptKeys.contains($0.key) }
        if !keep.isEmpty {
            review.removeAll { r in keep.contains { $0.key == r.key } }
            kept += keep
            save(review, "review.json"); saveKept()
        }
        save(dismissed, "dismissed.json"); save(missed, "missed.json"); save(seen, "seen.json"); save(artistChoices, "artists.json")
        if artistsChanged { settleKeptNames() }
    }

    /// Writes this Mac's decisions for the others.
    private func pushShared() {
        guard let file = sharedFile, sharedReady else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try enc.encode(SharedMemory(dismissed: dismissed, kept: sharedKept, artists: artistChoices)).write(to: file, options: .atomic)
            sharedRead = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        } catch {
            log("iCloud Drive: can't write \(file.path): \(error.localizedDescription)")
        }
    }

    /// Saves `kept` and shares the albums added to it or taken out.
    private func saveKept() {
        save(kept, "kept.json")
        let now = Set(kept.map(\.key))
        guard now != keptKeys else { return }
        sharedKept.formUnion(now.subtracting(keptKeys))
        sharedKept.subtract(keptKeys.subtracting(now))
        keptKeys = now
        pushShared()
    }

    /// The last write, merge or rename, for the Undo notice it brings up.
    @Published var undoable: Backup?
    @Published var missingSources: [String] = []   // sources Music no longer has, as of the last run
    @Published var recheck = false                 // settings changed since songs were checked: Run looks at every song
    @Published var upToDate: Date?                 // when Run last found no new songs, so the last run's results stay

    var lastSummary: String {
        guard lastCounts.count == 3 else { return "" }
        return String(AttributedString(localized: "^[\(lastCounts[0]) album](inflect: true) checked · \(lastCounts[1]) with changes · ^[\(lastCounts[2]) song](inflect: true) written").characters)
    }
    /// The same counts one per line, for the narrow menu bar menu.
    var lastSummaryLines: [String] {
        guard lastCounts.count == 3 else { return [] }
        return [String(AttributedString(localized: "^[\(lastCounts[0]) album](inflect: true) checked").characters),
                String(localized: "\(lastCounts[1]) with changes"),
                String(AttributedString(localized: "^[\(lastCounts[2]) song](inflect: true) written").characters)]
    }

    private var task: Task<Void, Never>?
    private var tracksByID: [String: LocalTrack] = [:]
    private var seen: Set<String> = []
    private var schedule: Timer?
    private var watcher: FSEventStreamRef?
    private var lastWatchRun = Date.distantPast
    private var rules = ""
    private let defaults = UserDefaults.standard

    let support = renamed(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Demo.on ? "Sleeve Demo" : "Sleeve"))
    lazy var catalog = Catalog(cacheDir: renamed(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sleeve")))
    var historyDir: URL { support.appendingPathComponent("History") }

    init() {
        Pref.register()
        try? FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        seen = load("seen.json") ?? []
        review = load("review.json") ?? []
        trimLog()
        results = load("results.json") ?? []
        kept = load("kept.json") ?? []
        keptKeys = Set(kept.map(\.key)); sharedKept = keptKeys
        splits = load("splits.json") ?? []
        apart = load("apart.json") ?? []
        missed = load("missed.json") ?? []
        dismissed = load("dismissed.json") ?? []
        // albums not found before 3.3 were marked seen and never looked at again: look again on the next Run
        let known = Set(missed.map(\.record.key))
        for r in results where r.status == .notFound && !known.contains(r.key) && !dismissed.contains(r.key) {
            missed.append(Missed(record: r, checked: .distantPast))
            seen.subtract(r.memberIDs)
        }
        if missed.count > known.count { save(missed, "missed.json"); save(seen, "seen.json") }
        splitsChecked = defaults.object(forKey: Pref.splitsChecked) as? Date
        artistGroups = load("artistGroups.json") ?? []
        artistChoices = load("artists.json") ?? []
        artistsChecked = defaults.object(forKey: Pref.artistsChecked) as? Date
        settleKeptNames()
        failures = Dictionary((load("failures.json") as [Failure]? ?? []).map { ($0.key, $0.reason) }, uniquingKeysWith: { a, _ in a })
        lastStopped = defaults.bool(forKey: "lastStopped")
        recheck = defaults.bool(forKey: Pref.recheck)
            || results.contains { $0.members == nil }  // saved by an older version: no iCloud status to spot songs in twice
        lastRun = defaults.object(forKey: "lastRun") as? Date
        lastCounts = defaults.array(forKey: "lastCounts") as? [Int]
            // builds before 2.1 saved an English sentence; keep its numbers
            ?? (defaults.string(forKey: "lastSummary") ?? "").matches(of: #/\d+/#).prefix(3).compactMap { Int($0.output) }
        loadHistory()
        // people updating from before setup existed already chose their settings
        if defaults.object(forKey: Pref.onboarded) == nil, lastRun != nil || !review.isEmpty || !results.isEmpty || !history.isEmpty {
            defaults.set(true, forKey: Pref.onboarded)
        }
        // clean up after earlier versions and drop albums fixed elsewhere, but don't open Music just for that
        if defaults.bool(forKey: Pref.onboarded), !review.isEmpty || !kept.isEmpty,
           NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.apple.Music" }) {
            Task { await pruneUnwritable(); await checkLibrary() }
        }
        rulesMayHaveChanged(since: defaults.string(forKey: Pref.checkedRules) ?? (seen.isEmpty ? currentRules : ""))
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rulesMayHaveChanged() }
        }
        applySettings()
        pullShared()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pullShared() }
        }
    }

    /// What decides an album's new names. Songs already checked under other rules need another look.
    private var currentRules: String {
        "\(defaults.bool(forKey: Pref.jp)) \(defaults.bool(forKey: Pref.tw)) \(defaults.bool(forKey: Pref.en)) \(defaults.string(forKey: Pref.names) ?? "") \(defaults.bool(forKey: Pref.fixOwn))"
    }

    /// Songs checked under other rules get another look. At launch `old` is what was saved, so a change made
    /// while Sleeve was closed counts too, and so does an update that adds a language (nothing saved yet).
    private func rulesMayHaveChanged(since old: String? = nil) {
        let now = currentRules
        let changed = now != (old ?? rules)
        rules = now
        // only on a real change: every write posts didChangeNotification, which calls this again
        if defaults.string(forKey: Pref.checkedRules) != now { defaults.set(now, forKey: Pref.checkedRules) }
        guard changed else { return }
        recheck = true
        defaults.set(true, forKey: Pref.recheck)
    }

    // MARK: persistence

    private func load<T: Decodable>(_ name: String) -> T? {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? Data(contentsOf: support.appendingPathComponent(name))).flatMap { try? dec.decode(T.self, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? enc.encode(value).write(to: support.appendingPathComponent(name), options: .atomic)
    }

    func loadHistory() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: historyDir, includingPropertiesForKeys: nil)) ?? []
        history = files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? dec.decode(Backup.self, from: $0) } }
            .sorted { $0.date > $1.date }
        historyGroups = [:]
    }

    private var historyGroups: [String: [HistoryAlbum]] = [:]

    /// A write split into its albums, worked out once per backup. Older backups don't say which album each
    /// song belonged to: those songs are matched to the albums Sleeve knows now, then by the album name written.
    func historyAlbums(_ b: Backup) -> [HistoryAlbum] {
        if let cached = historyGroups[b.file] { return cached }
        var known: [String: AlbumRecord] = [:]
        for r in albums { for pid in r.memberIDs { known[pid] = r } }
        var byAlbum: [String: [String]] = [:]
        for pid in b.after.keys {
            let name = b.songAlbums?[pid] ?? known[pid]?.key.album ?? b.before[pid]?[.album] ?? b.after[pid]?[.album] ?? ""
            byAlbum[name, default: []].append(pid)
        }
        let groups = byAlbum.map { name, ids -> HistoryAlbum in
            let ids = ids.sorted()
            let record = ids.lazy.compactMap { known[$0] }.first
            let change = { (f: Field) -> (Field, String, String)? in
                ids.lazy.compactMap { pid in b.after[pid]?[f].map { (f, b.before[pid]?[f] ?? "", $0) } }.first
            }
            let changes = ids.map { pid in
                TrackChange(persistentID: pid, before: b.before[pid] ?? [:], after: b.after[pid] ?? [:],
                            title: b.before[pid]?[.name] ?? known[pid]?.changes.first { $0.persistentID == pid }?.title)
            }
            return HistoryAlbum(backup: b, album: name,
                                title: change(.album)?.2 ?? (name.isEmpty ? String(localized: "Other songs") : name),
                                artist: change(.albumArtist)?.2 ?? record?.displayArtist ?? "",
                                artwork: record?.artworkURL(size: 200), ids: ids,
                                changes: changes, members: record?.members,
                                failed: (b.failed ?? [:]).filter { ids.contains($0.key) })
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        historyGroups[b.file] = groups
        return groups
    }

    // MARK: settings side effects

    func applySettings() {
        DockIcon.update()
        schedule?.invalidate()
        schedule = nil
        if defaults.bool(forKey: Pref.scheduleOn) {
            let hours = max(0.25, defaults.double(forKey: Pref.scheduleHours))
            schedule = Timer.scheduledTimer(withTimeInterval: hours * 3600, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.backgroundRun(reason: String(localized: "Scheduled run")) }
            }
        }
        defaults.bool(forKey: Pref.watchLibrary) ? startWatching() : stopWatching()
    }

    var startAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { newValue ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
            catch { self.error = String(localized: "Start at login: \(error.localizedDescription)") }
            objectWillChange.send()
        }
    }

    // MARK: library change detection

    /// Music rewrites its library database whenever songs are added (and on play counts, so runs only
    /// look at songs never seen before, which makes most wake-ups a cheap no-op).
    private func startWatching() {
        guard watcher == nil else { return }
        // Music keeps the library's location in its library agent's settings; the default is ~/Music/Music
        let path = (CFPreferencesCopyAppValue("library-url" as CFString, "com.apple.AMPLibraryAgent" as CFString) as? String)
            .flatMap(URL.init(string:))?.path
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Music/Music Library.musiclibrary").path
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let engine = Unmanaged<Engine>.fromOpaque(info).takeUnretainedValue()
            Task { @MainActor in engine.libraryChanged() }
        }
        guard let stream = FSEventStreamCreate(nil, cb, &ctx, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               60, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        watcher = stream
    }

    private func stopWatching() {
        guard let stream = watcher else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        watcher = nil
    }

    private func libraryChanged() {
        guard Date().timeIntervalSince(lastWatchRun) > 120 else { return }  // debounce bursts of writes
        lastWatchRun = Date()
        backgroundRun(reason: String(localized: "Library changed"))
    }

    func backgroundRun(reason: String) {
        guard !busy else { return }
        // talking to Music opens it: a check you didn't start waits until you open Music yourself
        guard NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == "com.apple.Music" }) else {
            log("\(reason): Music isn't open, not checking")
            return
        }
        Task {
            // Music also saves its library for play counts: read only the IDs first and stop if no song is new
            let wholeLibrary = defaults.bool(forKey: Pref.wholeLibrary)
            let waiting = notDue
            if let ids = try? await MusicBridge.ids(wholeLibrary ? nil : sources), ids.allSatisfy({ seen.contains($0) || waiting.contains($0) }) {
                log("\(reason): no new songs in \(wholeLibrary ? "the library" : "the sources")")
                return
            }
            start(.newOnly, autoWrite: defaults.bool(forKey: Pref.backgroundAutoWrite), background: true, reason: reason)
        }
    }

    /// Songs of albums the catalog didn't find in the last week: Run leaves them until then.
    private var notDue: Set<String> {
        Set(missed.filter { Date().timeIntervalSince($0.checked) < Self.retryAfter }.flatMap(\.record.memberIDs))
    }

    /// Looks for albums the catalog didn't find again now, as if their songs had been dragged in.
    func searchAgain(_ records: [AlbumRecord]) {
        guard !busy, !searchingAgain else { return }
        let ids = Set(records.flatMap(\.memberIDs))
        searchingAgain = true
        Task {
            defer { searchingAgain = false }
            do {
                let read = try await MusicBridge.tracks(nil) + MusicBridge.tracks(sources)
                droppedTracks = read.filter { ids.contains($0.persistentID) }
                dropPlaylists = []
                guard !droppedTracks.isEmpty else {
                    missed.removeAll { m in records.contains { $0.key == m.record.key } }  // gone from Music
                    save(missed, "missed.json")
                    return
                }
                start(.songs(Set(droppedTracks.map(\.persistentID))))
                await task?.value
            } catch {
                report(error)
            }
        }
    }

    // MARK: runs

    var sources: [String] { Pref.sourceList }
    private var droppedTracks: [LocalTrack] = []  // the last drop, read from Music's selection
    private var dropPlaylists: [String] = []      // the playlists those songs were dragged from
    private var dropCovers: [AlbumKey: String] = [:]  // their albums' covers from Music, for albums the catalog has no cover for
    /// Where a write looks for songs: the library, the sources, and the playlists songs were last dragged from.
    private var writePlaces: [String] { sources + dropPlaylists.filter { d in !sources.contains(d) } }

    func start(_ mode: Mode, autoWrite: Bool? = nil, background: Bool = false, reason: String? = nil) {
        guard !busy else { return }
        pullShared()  // albums and artists kept on another Mac since
        let autoWrite = autoWrite ?? defaults.bool(forKey: Pref.autoWrite)
        task = Task { await run(mode, autoWrite: autoWrite, background: background, reason: reason) }
    }

    /// The Run button: songs Sleeve hasn't checked yet, or every song in the sources when Check every song again is on.
    func runNow() { start(defaults.bool(forKey: Pref.ignoreCache) || recheck ? .full : .newOnly) }

    /// Songs or albums dragged from Music onto the window. The drag only carries Music's own IDs, but Music
    /// selects what you drag, so the selection says which songs they are.
    func fixDropped() {
        guard !busy else { return }
        Task {
            do {
                let picked = try await MusicBridge.selection()
                guard !picked.tracks.isEmpty else {
                    error = String(localized: "Sleeve couldn't tell which songs you dragged. Select them in Music, then drag them here again.")
                    return
                }
                droppedTracks = picked.tracks
                dropPlaylists = picked.playlists
                // the Deck shows what was dropped at once, with its cover from Music
                dropCovers = await MusicBridge.covers(picked.tracks)
                if let t = picked.tracks.first {
                    var cur = AlbumRecord(key: t.albumKey, displayArtist: t.albumArtist.isEmpty ? t.artist : t.albumArtist, status: .notFound)
                    cur.artwork = dropCovers[t.albumKey]
                    current = cur
                }
                start(.songs(Set(picked.tracks.map(\.persistentID))))
            } catch {
                report(error)
            }
        }
    }

    /// Shows the error; missing Music access also gets the alert's Open System Settings button.
    /// Appends a line to sleeve.log, which the debug report includes. Trimmed at launch to stay near 1 MB.
    func log(_ line: String) {
        let data = Data("\(Date().formatted(.iso8601)) \(line)\n".utf8)
        if let h = try? FileHandle(forWritingTo: logFile) {
            _ = try? h.seekToEnd(); try? h.write(contentsOf: data); try? h.close()
        } else {
            try? data.write(to: logFile)
        }
    }

    var logFile: URL { support.appendingPathComponent("sleeve.log") }

    private func trimLog() {
        guard let data = try? Data(contentsOf: logFile), data.count > 1_000_000 else { return }
        try? data.suffix(500_000).write(to: logFile, options: .atomic)
    }

    private func report(_ error: Error) {
        self.error = switch (error as? URLError)?.code {
        case nil: error.localizedDescription
        case .notConnectedToInternet?, .networkConnectionLost?: String(localized: "Sleeve can't reach Apple's store. Check the internet connection and try again.")
        default: String(localized: "Apple's store didn't answer. It limits how often apps can search, so try again in a few minutes.")
        }
        accessDenied = (error as? MusicBridge.BridgeError).map { if case .notAuthorized = $0 { true } else { false } } ?? false
        log("error detail: \(error)")
    }

    func stop() {
        stopping = true
        task?.cancel()
    }

    private func run(_ mode: Mode, autoWrite: Bool, background: Bool, reason: String?) async {
        running = true; stopping = false; error = nil; done = 0; total = 0
        if case .songs = mode {} else { current = nil; dropCovers = [:] }  // a drop already put its album on the Deck
        startedAt = Date()
        lastStopped = false
        defaults.set(false, forKey: "lastStopped")
        var toWrite: [AlbumRecord] = []  // confident albums, written at the end; kept for review if the run doesn't get there
        var changed = 0  // albums of this run with new names
        let activity = defaults.bool(forKey: Pref.keepAwake)
            ? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Sleeve run") : nil
        defer {
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            running = false; stopping = false; current = nil
            phase = String(localized: "Ready")
        }
        do {
            phase = String(localized: "Reading Music library…")
            let wholeLibrary = defaults.bool(forKey: Pref.wholeLibrary)
            var library = try await MusicBridge.tracks(nil)
            var source: [LocalTrack]
            var dropped = false
            if case .songs(let ids) = mode {
                dropped = true
                // read when they were dropped: a song in a playlist such as Favourite Songs needn't be in the library
                source = droppedTracks.filter { ids.contains($0.persistentID) }
                let known = Set(library.map(\.persistentID))
                library += source.filter { !known.contains($0.persistentID) }  // checked with the rest of its album
                guard !source.isEmpty else {
                    error = String(localized: "Sleeve couldn't tell which songs you dragged. Select them in Music, then drag them here again.")
                    return  // nothing checked: the last run's results stay
                }
            } else if wholeLibrary {
                source = library
                missingSources = []
            } else {
                let read = try await MusicBridge.read(sources)
                source = read.tracks
                missingSources = read.missing
                if !sources.isEmpty && read.missing.count == sources.count {
                    error = String(localized: "Music has none of your sources any more. They may have been renamed or deleted: choose them again under Sources.")
                    return
                }
            }
            let allSource = source
            if !defaults.bool(forKey: Pref.fixOwn) && !dropped {  // songs you drag in are checked anyway
                library.removeAll(where: \.isOwnFile)
                source.removeAll(where: \.isOwnFile)
                let ownOnly = { (r: AlbumRecord) in r.members.map { !$0.isEmpty && $0.allSatisfy(\.isOwnFile) } ?? false }
                review.removeAll(where: ownOnly); kept.removeAll(where: ownOnly)
            }
            tracksByID = Dictionary((library + source).map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            dropApplied(tracksByID)
            if !dropped { missed.removeAll { !$0.record.memberIDs.contains { tracksByID[$0] != nil } } }  // gone from Music
            let only = mode == .newOnly ? Set(source.map(\.persistentID)).subtracting(seen).subtracting(notDue) : nil
            let groups = Planner.groups(sourceTracks: source, libraryTracks: library, only: only)
            if mode == .newOnly && groups.isEmpty {
                // nothing new: keep the last run's results and say so rather than reporting 0 albums checked
                log("run new songs: none since the last run (\(source.count) songs in \(wholeLibrary ? "the library" : "the sources"))")
                markSeen(allSource)
                save(seen, "seen.json")
                if !background { upToDate = Date() }
                return
            }
            upToDate = nil
            if mode == .full || (mode == .newOnly && !background) { results = [] }  // a drop or background check adds to the list
            total = groups.count
            log("run \(dropped ? "dropped songs" : mode == .full ? "every song" : "new songs")\(background ? " in the background (\(reason ?? ""))" : ""): "
                + "\(library.count) library songs, \(source.count) to check of \(allSource.count), \(groups.count) albums"
                + (missingSources.isEmpty ? "" : ", missing sources: \(missingSources)"))
            var regions = Set<Region>()
            if defaults.bool(forKey: Pref.jp) { regions.insert(.jp) }
            if defaults.bool(forKey: Pref.tw) { regions.insert(.tw) }
            if defaults.bool(forKey: Pref.en) { regions.insert(.en) }
            var planner = Planner(catalog: catalog, lookupStores: Store.lookupCandidates, regions: regions,
                                  names: NameSource(rawValue: defaults.string(forKey: Pref.names) ?? "") ?? .taiwan)
            planner.keepNames = keepNames
            defer { defaults.set(planner.lookupStores.first, forKey: Pref.sourceStore) }  // next run tries it first

            for start in stride(from: 0, to: groups.count, by: 10) {
                try Task.checkCancellation()
                let batch = Array(groups[start..<min(start + 10, groups.count)])
                let recs = try await planner.resolve(batch) { key, artwork in
                    await MainActor.run {
                        self.phase = String(localized: "Checking \(key.album)")
                        // the Deck's record moves on once the album's cover is known, so its label and cover match
                        guard let artwork = artwork ?? self.dropCovers[key] else { return }
                        var cur = AlbumRecord(key: key, displayArtist: key.albumArtist, status: .notFound)
                        cur.artwork = artwork
                        self.current = cur
                    }
                }
                for (g, var rec) in zip(batch, recs) {
                    if rec.artwork == nil { rec.artwork = dropCovers[rec.key] }  // so the Deck stays on a dropped album the catalog doesn't have
                    // a background check revisits an album when it gains a song; a shared song means an entry from
                    // before the album or its artist was renamed
                    let ids = Set(rec.memberIDs)
                    results.removeAll { $0.key == rec.key || !ids.isDisjoint(with: $0.memberIDs) }
                    results.append(rec)
                    missed.removeAll { $0.record.key == rec.key || !ids.isDisjoint(with: $0.record.memberIDs) }
                    if rec.status == .notFound && !dismissed.contains(rec.key) { missed.append(Missed(record: rec, checked: Date())) }
                    if !rec.changes.isEmpty {
                        changed += 1
                        // albums you kept or restored stay as they are: never written behind your back
                        if autoWrite && rec.isConfident && !isKept(rec) { toWrite.append(rec) } else { addToReview(rec) }
                    } else if rec.status != .notFound {  // nothing to change any more: drop old suggestions
                        review.removeAll { $0.key == rec.key }
                        kept.removeAll { $0.key == rec.key }
                    }
                    markSeen(g.members)
                    done += 1
                }
                save(seen, "seen.json")
                save(results, "results.json")
                save(missed, "missed.json")
            }
            markSeen(allSource)  // songs without an album, and skipped songs, are not revisited either
            if mode == .full && recheck { recheck = false; defaults.set(false, forKey: Pref.recheck) }
            finish(toWrite: toWrite, changed: changed, background: background, reason: reason)
        } catch is CancellationError {
            log("stopped after \(done) of \(total) albums")
            lastStopped = true
            defaults.set(true, forKey: "lastStopped")
            toWrite.forEach(addToReview)  // their songs count as checked, so they'd never come back otherwise
            finish(toWrite: [], changed: changed, background: background, reason: reason)
        } catch {
            report(error)
            toWrite.forEach(addToReview)
            finish(toWrite: [], changed: changed, background: background, reason: reason)  // still records the run and saves what was checked
        }
    }

    private func finish(toWrite: [AlbumRecord], changed changes: Int, background: Bool, reason: String?) {
        save(seen, "seen.json")
        save(results, "results.json")
        save(missed, "missed.json")
        let checked = done  // this run's albums, not the whole list a drop or background check adds to
        Task {
            var written = 0
            if !toWrite.isEmpty { written = await write(toWrite, auto: true) }
            lastRun = Date()
            lastCounts = [checked, changes, written]  // Review's count is live on the Deck
            log("finished: \(checked) albums checked, \(changes) with changes, \(written) songs written")
            defaults.set(lastRun, forKey: "lastRun")
            defaults.set(lastCounts, forKey: "lastCounts")
            if background && (written > 0 || changes > 0) { notify(title: reason ?? "Sleeve", body: lastSummary) }
        }
    }

    private func addToReview(_ rec: AlbumRecord) {
        if let i = kept.firstIndex(where: { $0.key == rec.key }) {
            // kept by you: stays kept unless the suggestion itself changed
            if kept[i].changes.map(\.after) == rec.changes.map(\.after) { kept[i] = rec; saveKept(); return }
            kept.remove(at: i)
            saveKept()
        } else if sharedKept.contains(rec.key) {  // kept on another Mac, which knew what it was suggested
            kept.append(rec)
            saveKept()
            return
        }
        review.removeAll { $0.key == rec.key }
        review.append(rec)
        save(review, "review.json")
    }

    /// Marks songs as checked, except those of albums the catalog didn't find, which Run looks at again later.
    private func markSeen(_ tracks: [LocalTrack]) {
        let waiting = Set(missed.flatMap(\.record.memberIDs))
        seen.formUnion(tracks.map(\.persistentID).filter { !waiting.contains($0) })
    }

    // MARK: writing

    /// Writes whole albums, after saving a backup. Returns the number of tracks that kept the new values.
    @discardableResult
    func write(_ records: [AlbumRecord], auto: Bool = false) async -> Int {
        var after: [String: [Field: String]] = [:], before: [String: [Field: String]] = [:]
        for r in records { for c in r.changes { after[c.persistentID] = c.after; before[c.persistentID] = c.before } }
        guard !after.isEmpty, !writing else { return 0 }
        writing = true
        defer { writing = false }
        var labels: [String: AlbumRecord] = [:]
        for r in records { for c in r.changes { labels[c.persistentID] = r } }
        let ok = await apply(after: after, before: before, albums: records.map(\.key.album), labels: labels, kind: .write, auto: auto)
        await rejoinSplit(Set(records.flatMap(\.memberIDs)).union(ok))
        let failed = Set(after.keys).subtracting(ok)
        log("write: \(ok.count) of \(after.count) songs in \(records.count) albums kept the new names")
        for pid in failed.prefix(20) {
            let now = tracksByID[pid].map { t in after[pid]!.keys.map { "\($0.rawValue)=\(t.value($0))" }.joined(separator: ", ") } ?? "not found"
            log("  \(pid) wanted \(after[pid]!.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: ", ")), Music has \(now)")
        }
        var notWritten = 0
        for r in records {
            if let pid = r.changes.first(where: { failed.contains($0.persistentID) })?.persistentID {
                if !review.contains(where: { $0.key == r.key }) { addToReview(r) }  // an auto-write that didn't stick
                failures[r.key] = Self.reason(lastWrite[pid])
                notWritten += 1
                continue
            }
            failures[r.key] = nil
            if let i = results.firstIndex(where: { $0.key == r.key }) { results[i].written = true }
            else { var w = r; w.written = true; results.append(w) }  // from an earlier run: keep it listed under Written
            review.removeAll { $0.key == r.key }
            kept.removeAll { $0.key == r.key }
        }
        save(review, "review.json")
        saveKept()
        save(results, "results.json")
        syncFailures()
        if notWritten > 0 && error == nil { writeIssue = notWritten }
        return ok.count
    }

    /// Deletes one copy of songs that are in the library twice. Can't be undone from History.
    func deleteCopies(_ ids: [String]) async {
        guard !writing, !running else { return }
        writing = true
        defer { writing = false }
        do {
            let (gone, failed) = try await MusicBridge.delete(ids)
            log("delete: \(gone.count) of \(ids.count) songs gone" + failed.map { "\n  \($0.key): \($0.value)" }.joined())
            if let reason = failed.values.first {
                error = plain(AttributedString(localized: "^[\(failed.count) song](inflect: true) couldn't be deleted. Music said: \(reason)"))
            }
            let prune = { (list: inout [AlbumRecord]) in
                for i in list.indices {
                    list[i].memberIDs.removeAll(where: gone.contains)
                    list[i].members?.removeAll { gone.contains($0.id) }
                    list[i].changes.removeAll { gone.contains($0.persistentID) }
                }
                list.removeAll { $0.memberIDs.isEmpty }
            }
            prune(&results); prune(&review); prune(&kept)
            pruneSplits(gone: gone)
            review.removeAll { $0.changes.isEmpty }
            gone.forEach { tracksByID[$0] = nil }
            save(results, "results.json"); save(review, "review.json"); saveKept()
        } catch {
            report(error)
        }
    }

    /// Give every album in a split group the names of `keep`, so Music shows one album again.
    func merge(_ group: [AlbumRecord], keep: AlbumRecord) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        if tracksByID.isEmpty {
            do {
                tracksByID = Dictionary(try await MusicBridge.tracks(nil).map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            } catch {
                report(error)
                return
            }
            for t in (try? await MusicBridge.tracks(sources)) ?? [] { tracksByID[t.persistentID] = t }
        }
        var after: [String: [Field: String]] = [:], before: [String: [Field: String]] = [:]
        for r in group where r.key != keep.key {
            for pid in r.memberIDs {
                guard let t = tracksByID[pid] else { continue }
                after[pid] = [.album: keep.key.album, .albumArtist: keep.key.albumArtist]
                before[pid] = [.album: t.album, .albumArtist: t.albumArtist]
            }
        }
        guard !after.isEmpty else {
            error = String(localized: "Sleeve couldn't find these songs in Music. Run a check, then try again.")
            return
        }
        let ok = await apply(after: after, before: before, albums: group.map(\.key.album), labels: after.mapValues { _ in keep }, kind: .merge)
        log("merge into \(keep.key.album) / \(keep.key.albumArtist): \(ok.count) of \(after.count) songs")
        await rejoinSplit(Set(group.flatMap(\.memberIDs)))
        if ok.count < after.count && error == nil {
            error = plain(AttributedString(localized: "^[\(after.count - ok.count) song](inflect: true) didn't take the new name. Your backup is in History."))
        }
        // a copy leaves the list only once every one of its songs has the new name
        let merged = { (r: AlbumRecord) in r.key != keep.key && group.contains { $0.key == r.key } && r.memberIDs.allSatisfy(ok.contains) }
        results.removeAll(where: merged)
        review.removeAll(where: merged)  // split copies from earlier runs are listed from Review too
        pruneSplits(merged)
        save(results, "results.json")
        save(review, "review.json")
    }

    /// Backup, write, read back. Returns IDs whose values stuck.
    private func apply(after: [String: [Field: String]], before: [String: [Field: String]], albums: [String],
                       labels: [String: AlbumRecord], kind: WriteProgress.Kind, auto: Bool = false, playlists: [String]? = nil) async -> Set<String> {
        let backup = Backup(file: "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).json", date: Date(), playlists: playlists ?? writePlaces,
                            albums: albums, before: before, after: after, songAlbums: labels.mapValues(\.key.album), auto: auto ? true : nil,
                            kind: kind == .write ? nil : kind.rawValue)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
        let file = historyDir.appendingPathComponent(backup.file)
        defer { loadHistory(); phase = String(localized: "Ready"); endProgress() }
        lastWrite = [:]  // so a failed write never shows the reasons of the one before
        undoable = nil
        var saved = false
        do {
            try enc.encode(backup).write(to: file, options: .atomic)  // before any write
            saved = true
            phase = String(localized: "Writing \(after.count) tracks…")
            // the script reads each song back right after writing it: "ok" means Music shows the new names
            let res = try await MusicBridge.write(after, playlists: backup.playlists, progress: progressReporter(kind, total: after.count, labels: labels))
            lastWrite = res
            for (pid, r) in res where !r.hasPrefix("ok") { log("write \(pid): \(r)") }
            let ok = Set(after.keys.filter { res[$0]?.hasPrefix("ok") == true })
            for pid in ok { for (f, v) in after[pid] ?? [:] { tracksByID[pid]?.set(f, v) } }
            var done = backup  // saved again with what didn't stick, for History
            done.failed = Dictionary(uniqueKeysWithValues: after.keys.filter { !ok.contains($0) }.map { ($0, Self.reason(res[$0])) })
            try? enc.encode(done).write(to: file, options: .atomic)
            if kind != .restore && !ok.isEmpty { undoable = done }
            return ok
        } catch {
            report(error)
            if saved {  // the write may have stopped partway: History says so instead of showing it as unknown
                var done = backup
                let why = String(localized: "The write stopped: \(error.localizedDescription)")
                done.failed = Dictionary(uniqueKeysWithValues: after.keys.map { ($0, why) })
                try? enc.encode(done).write(to: file, options: .atomic)
            }
            return []
        }
    }

    /// Puts back the names saved before a write: all of it, or only one album's songs.
    /// Saved in History like any write, so a restore can itself be undone.
    func restore(_ backup: Backup, album: HistoryAlbum? = nil) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        do {
            let only = album.map { Set($0.ids) }
            let before = only.map { ids in backup.before.filter { ids.contains($0.key) } } ?? backup.before
            // the restored albums are remembered by the names they get back, so every song of them is needed
            if tracksByID.isEmpty { for t in try await MusicBridge.tracks(nil) { tracksByID[t.persistentID] = t } }
            var labels: [String: AlbumRecord] = [:]
            for r in albums { for pid in r.memberIDs where before[pid] != nil { labels[pid] = r } }
            let now = before.keys.reduce(into: [String: [Field: String]]()) { $0[$1] = backup.after[$1] ?? [:] }
            let back = await apply(after: before, before: now, albums: album.map { [$0.album] } ?? backup.albums, labels: labels,
                                   kind: .restore, playlists: backup.playlists)
            log("restore \(backup.file): \(back.count) of \(before.count) songs")
            let bad = before.count - back.count
            await rejoinSplit(back)
            rememberRestored(backup, ids: back)
            if bad > 0 { error = String(localized: "\(bad) tracks could not be restored") }
            let restoredAlbums = album.map { Set([$0.album]) } ?? Set(backup.albums)
            for i in results.indices where restoredAlbums.contains(results[i].key.album) { results[i].written = false }
            save(results, "results.json")  // or the albums show as Written again after a relaunch
        } catch {
            report(error)
        }
    }

    /// What the Review page lists: the last run, plus albums from earlier runs still waiting in Review.
    var albums: [AlbumRecord] {
        var listed = Set(results.map(\.key))
        let waiting = review.filter { listed.insert($0.key).inserted }
        return results + waiting + kept.filter { listed.insert($0.key).inserted }
    }

    /// Songs with the same names that Music files as two albums: rename the album for a moment and back.
    func rejoin(_ group: [AlbumRecord]) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        let ids = group.flatMap(\.memberIDs)
        do {
            let back = try await MusicBridge.rejoin(ids)
            log("rejoin \(group[0].key.album) / \(group[0].key.albumArtist): \(back) of \(ids.count) songs")
            if back < ids.count {
                error = plain(AttributedString(localized: "^[\(ids.count - back) song](inflect: true) kept a temporary album name ending in “(Sleeve)”. Rename them in Music."))
                return
            }
            try await Task.sleep(for: .seconds(2))  // Music saves its library a moment after a change
            let filed = try await MusicBridge.albumIDs()
            guard Set(ids.compactMap { filed[$0] }).count <= 1 else {
                error = String(localized: "Music still files these songs as separate albums. Try again in a minute.")
                return
            }
            splits.removeAll { $0.first?.key == group[0].key && Set($0.map(\.key)).count == 1 }
            save(splits, "splits.json")
        } catch {
            report(error)
        }
    }

    /// After a write: written albums that Music now files as more than one album are listed on Split albums, to
    /// rejoin from there. Not rejoined here: renaming many albums back and forth right after a write left Music
    /// showing them without artist or cover until it was restarted.
    private func rejoinSplit(_ ids: Set<String>) async {
        try? await Task.sleep(for: .seconds(2))  // Music saves its library a moment after a write
        guard let filed = try? await MusicBridge.albumIDs(), !filed.isEmpty else { return }
        let keys = Set(ids.compactMap { tracksByID[$0]?.albumKey })
        let raw = Planner.splitAlbums(tracksByID.values.filter { keys.contains($0.albumKey) }, known: albums, filedAs: filed)
            .filter { Set($0.map(\.key)).count == 1 && !isApart($0) }
        guard !raw.isEmpty else { return }
        let foundKeys = Set(raw.map { $0[0].key })
        let found = await withCovers(raw)
        splits = (splits.filter { !$0.contains { foundKeys.contains($0.key) } } + found).sorted { $0[0].key.album < $1[0].key.album }
        save(splits, "splits.json")
        log("after write: \(found.count) albums filed twice by Music, listed on Split albums")
    }

    /// Groups no run has seen get their cover from the catalog: one search for the album's first song.
    private func withCovers(_ groups: [[AlbumRecord]]) async -> [[AlbumRecord]] {
        var out = groups
        for (i, group) in groups.enumerated() where !group.contains(where: { $0.artwork != nil }) {
            guard let seed = group.lazy.flatMap(\.memberIDs).compactMap({ self.tracksByID[$0] }).first else { continue }
            for store in Store.lookupCandidates.prefix(2) {
                guard let found = try? await catalog.searchSong("\(seed.name) \(seed.artist)", store: store),
                      let art = Matcher.findCollection(seed, in: found)?.artworkUrl100 else { continue }
                for j in out[i].indices { out[i][j].artwork = art }
                break
            }
        }
        return out
    }

    /// Reads the whole library and lists the albums Music shows more than once. Runs lend what they know:
    /// albums a run found to be one catalog album are listed too, with their artwork.
    func findSplits() async {
        guard !busy else { return }
        checkingSplits = true
        defer { checkingSplits = false }
        do {
            let tracks = try await MusicBridge.tracks(nil)
            for t in tracks { tracksByID[t.persistentID] = t }
            var filed: [String: String] = [:]
            do { filed = try await MusicBridge.albumIDs() } catch { log("split check: can't read Music's albums: \(error)") }
            splits = await withCovers(Planner.splitAlbums(tracks, known: albums, filedAs: filed).filter { !isApart($0) })
            splitsChecked = Date()
            defaults.set(splitsChecked, forKey: Pref.splitsChecked)
            save(splits, "splits.json")
            log("split check: \(splits.count) split albums among \(tracks.count) songs")
        } catch {
            report(error)
        }
    }

    // MARK: artists

    /// Reads the library and finds artists named in more than one language: from what runs and writes saw (the
    /// names before and after), and from the store each checked album came from next to the US store.
    func findArtists() async {
        guard !busy else { return }
        checkingArtists = true
        defer { checkingArtists = false; phase = String(localized: "Ready") }
        do {
            let tracks = try await MusicBridge.tracks(nil)
            for t in tracks { tracksByID[t.persistentID] = t }
            var pairs: [(String, String)] = []
            var sources: [String: ArtistSource] = [:]
            /// A credit from a store: every name in it comes from that store; a credit of one name also gives its ID.
            func source(_ credit: String, _ store: String, _ id: Int? = nil) {
                let names = ArtistNames.split(credit)
                for n in names {
                    var src = sources[n] ?? ArtistSource(stores: [])
                    if !src.stores.contains(store) { src.stores.append(store) }
                    if names.count == 1, src.artistId == nil { src.artistId = id }
                    sources[n] = src
                }
            }
            for r in albums { if let store = r.region?.store { for c in r.changes { for f in [Field.artist, .albumArtist] { if let a = c.after[f] { source(a, store) } } } } }
            let fields: [Field] = [.artist, .albumArtist]
            for c in albums.flatMap(\.changes) { for f in fields { if let a = c.before[f], let b = c.after[f] { pairs += ArtistNames.pairs(a, b) } } }
            for b in history { for (pid, after) in b.after { for f in fields { if let x = b.before[pid]?[f], let y = after[f] { pairs += ArtistNames.pairs(x, y) } } } }
            let found = albums.filter { $0.collectionId != nil && $0.region != nil }
            let local = { (store: String) in found.filter { ($0.region == .jp ? "jp" : "tw") == store }.compactMap(\.collectionId) }
            phase = String(localized: "Looking up artists in the Apple Music catalog…")
            let us = try await catalog.albumTracks(found.compactMap(\.collectionId), store: "us")
            for r in us.values.joined() { if let a = r.artistName { source(a, "us", r.artistId) } }
            for store in ["tw", "jp"] {
                for (cid, rows) in try await catalog.albumTracks(local(store), store: store) {
                    for r in rows { if let a = r.artistName { source(a, store, r.artistId) } }
                    let names = Dictionary((us[cid] ?? []).compactMap { r in r.trackId.flatMap { id in r.artistName.map { (id, $0) } } },
                                           uniquingKeysWith: { a, _ in a })
                    for r in rows { if let id = r.trackId, let a = r.artistName, let b = names[id] { pairs += ArtistNames.pairs(b, a) } }
                }
            }
            artistGroups = ArtistNames.groups(pairs: pairs, library: tracks).map { g in
                var g = g
                g.sources = sources.filter { g.names.contains($0.key) }
                return g
            }
            artistsChecked = Date()
            defaults.set(artistsChecked, forKey: Pref.artistsChecked)
            save(artistGroups, "artistGroups.json")
            log("artist check: \(artistGroups.count) artists with more than one name among \(tracks.count) songs")
        } catch {
            report(error)
        }
    }

    /// What keeping `keep` would change: every song that uses another of the artist's names, read from Music now.
    struct RenamePlan {
        var keep: String
        var after: [String: [Field: String]] = [:], before: [String: [Field: String]] = [:]
        var titles: Int { after.values.filter { $0[.name] != nil }.count }
        var albums: Int { Set(after.compactMap { $0.value[.album] }).count }
    }

    func renamePlan(_ group: ArtistGroup, keep: String) async -> RenamePlan? {
        guard !busy else { return nil }
        planning = true
        defer { planning = false }
        do {
            let tracks = try await MusicBridge.tracks(nil)
            for t in tracks { tracksByID[t.persistentID] = t }
            let map = Dictionary(group.names.filter { $0 != keep }.map { ($0, keep) }, uniquingKeysWith: { a, _ in a })
            var plan = RenamePlan(keep: keep)
            for t in tracks {
                for f in Field.allCases {
                    let v = t.value(f), n = ArtistNames.rename(v, field: f, map)
                    if n != v { plan.after[t.persistentID, default: [:]][f] = n; plan.before[t.persistentID, default: [:]][f] = v }
                }
            }
            return plan
        } catch {
            report(error)
            return nil
        }
    }

    /// Keeps `keep` for this artist in later runs and, with a plan, gives its songs that name now, after a backup.
    func keepArtist(_ group: ArtistGroup, keep: String, plan: RenamePlan? = nil) async {
        guard !busy else { return }
        let others = group.names.filter { $0 != keep }
        artistChoices.removeAll { c in group.names.contains(c.keep) || c.others.contains(where: group.names.contains) }
        artistChoices.append(ArtistChoice(keep: keep, others: others))
        save(artistChoices, "artists.json")
        pushShared()
        writing = true
        defer { writing = false }
        if let plan, !plan.after.isEmpty {
            var labels: [String: AlbumRecord] = [:]
            for (pid, a) in plan.after {
                guard let t = tracksByID[pid] else { continue }
                let key = AlbumKey(album: a[.album] ?? t.album, albumArtist: a[.albumArtist] ?? t.albumArtist)
                labels[pid] = albums.first { $0.memberIDs.contains(pid) } ?? AlbumRecord(key: key, displayArtist: keep, status: .noChange)
            }
            let ok = await apply(after: plan.after, before: plan.before, albums: Array(Set(labels.values.map(\.key.album))), labels: labels, kind: .rename)
            log("keep artist name \(keep) for \(others): \(ok.count) of \(plan.after.count) songs")
            if ok.count < plan.after.count && error == nil {
                error = plain(AttributedString(localized: "^[\(plan.after.count - ok.count) song](inflect: true) didn't take the new name. Your backup is in History."))
            }
            let keys = Set(ok.compactMap { tracksByID[$0]?.albumKey })
            await rejoinSplit(Set(tracksByID.values.filter { keys.contains($0.albumKey) }.map(\.persistentID)))
        }
        settleKeptNames()
        let now = Array(tracksByID.values)
        guard !now.isEmpty else { return }  // nothing read: the counts stay as the last check found them
        artistGroups = artistGroups.map { g in
            guard g.names.contains(keep) else { return g }
            var g = g
            for n in g.names { g.songs[n] = now.filter { Set(ArtistNames.split($0.artist) + ArtistNames.split($0.albumArtist)).contains(n) }.count }
            return g
        }
        save(artistGroups, "artistGroups.json")
    }

    /// Suggestions waiting for you lose the names you chose not to keep; albums left with nothing to change go.
    private func settleKeptNames() {
        let map = keepNames
        guard !map.isEmpty else { return }
        let settle = { (list: inout [AlbumRecord]) in
            for i in list.indices { list[i].changes = list[i].changes.compactMap { ArtistNames.apply(map, to: $0) } }
        }
        settle(&review); settle(&kept)
        review.removeAll { $0.changes.isEmpty }
        kept.removeAll { $0.changes.isEmpty }
        save(review, "review.json")
        saveKept()
    }

    func isApart(_ group: [AlbumRecord]) -> Bool { apart.contains { Set($0) == Set(group.map(\.key)) } }

    /// "Keep Separate": these are different albums, so Check Library stops listing them together.
    func keepApart(_ group: [AlbumRecord]) {
        apart.append(Array(Set(group.map(\.key))).sorted { $0.album < $1.album })
        splits.removeAll(where: isApart)
        save(apart, "apart.json")
        save(splits, "splits.json")
    }

    /// Lets Check Library list these albums together again.
    func forgetApart(_ keys: [AlbumKey]) {
        apart.removeAll { $0 == keys }
        save(apart, "apart.json")
    }

    /// Drops songs, and then albums and groups, that a merge or delete settled.
    private func pruneSplits(_ settled: (AlbumRecord) -> Bool = { _ in false }, gone: Set<String> = []) {
        splits = splits.compactMap { group in
            let left = group.filter { !settled($0) }.map { r in
                var r = r
                r.memberIDs.removeAll(where: gone.contains)
                r.members?.removeAll { gone.contains($0.id) }
                return r
            }.filter { !$0.memberIDs.isEmpty }
            return left.count > 1 ? left : nil
        }
        save(splits, "splits.json")
    }

    /// "Keep current names": out of Pending review, listed under Kept, where they can still be written.
    func dismissFromReview(_ records: [AlbumRecord]) {
        let keys = Set(records.map(\.key))
        kept.removeAll { keys.contains($0.key) }
        kept += review.filter { keys.contains($0.key) }
        review.removeAll { keys.contains($0.key) }
        save(review, "review.json")
        saveKept()
        syncFailures()
    }

    /// Takes songs Sleeve can't rename (only in playlists you follow) out of Pending review and Kept. They got
    /// there from earlier versions, which also read followed playlists.
    func pruneUnwritable() async {
        // only the songs asked about: songs without changes, and albums added while Music answered, stay
        let asked = Set((review + kept).flatMap { $0.changes.map(\.persistentID) })
        guard !asked.isEmpty, let ok = try? await MusicBridge.writable(Array(asked)) else { return }
        let gone = asked.subtracting(ok)
        var dropped = 0
        let prune = { (list: inout [AlbumRecord]) in
            for i in list.indices {
                let before = list[i].changes.count
                list[i].changes.removeAll { gone.contains($0.persistentID) }
                dropped += before - list[i].changes.count
                list[i].memberIDs.removeAll(where: gone.contains)
                list[i].members?.removeAll { gone.contains($0.id) }
            }
            list.removeAll { $0.changes.isEmpty }
        }
        prune(&review); prune(&kept)
        guard dropped > 0 else { return }
        save(review, "review.json"); saveKept(); syncFailures()
        log("removed \(dropped) songs only in followed playlists from Pending review and Kept")
    }

    /// Takes albums out of Pending review and Kept once Music already shows their new names. They may have been
    /// written on another Mac: Music syncs the names, but each Mac keeps its own lists.
    func checkLibrary() async {
        guard !(review + kept).isEmpty, !running, !writing,
              let now = try? await MusicBridge.tracks(nil) + MusicBridge.tracks(writePlaces) else { return }
        dropApplied(Dictionary(now.map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a }))
    }

    private func dropApplied(_ now: [String: LocalTrack]) {
        var dropped = 0
        let prune = { (list: inout [AlbumRecord]) in
            for i in list.indices {
                let before = list[i].changes.count
                list[i] = list[i].droppingApplied(now)
                dropped += before - list[i].changes.count
            }
            list.removeAll { $0.changes.isEmpty }
        }
        prune(&review); prune(&kept)
        guard dropped > 0 else { return }
        save(review, "review.json"); saveKept(); syncFailures()
        log("\(dropped) songs in Pending review and Kept already have their new names in Music")
    }

    struct Failure: Codable { var key: AlbumKey; var reason: String }

    /// What Music answered for a song whose new names didn't stick, in words.
    static func reason(_ result: String?) -> String {
        guard let r = result else { return String(localized: "Music didn't answer for this song.") }
        if r == "not found" { return String(localized: "Music couldn't find this song in your library or your playlists.") }
        if r.hasPrefix("error: ") { return String(localized: "Music said: \(String(r.dropFirst(7)))") }
        return String(localized: "Music took the new names but shows the old ones. It may still be syncing; try again later.")
    }

    /// Keeps failures only for albums still waiting in Pending review, and saves them.
    private func syncFailures() {
        let waiting = Set(review.map(\.key))
        failures = failures.filter { waiting.contains($0.key) }
        save(failures.map { Failure(key: $0.key, reason: $0.value) }, "failures.json")
    }

    /// You kept this album's names and the suggestion is still the same one.
    private func isKept(_ rec: AlbumRecord) -> Bool {
        guard let mine = kept.first(where: { $0.key == rec.key }) else { return sharedKept.contains(rec.key) }  // kept on another Mac
        return mine.changes.map(\.after) == rec.changes.map(\.after)
    }

    /// Restored albums are remembered like "Keep current names": runs suggest their names again only if the
    /// suggestion changes, and Auto write leaves them alone.
    private func rememberRestored(_ backup: Backup, ids: Set<String>) {
        let byAlbum = Dictionary(grouping: ids.compactMap { tracksByID[$0] }, by: \.albumKey)
        for (key, songs) in byAlbum {
            let changes = songs.compactMap { t in
                backup.after[t.persistentID].map { TrackChange(persistentID: t.persistentID, before: backup.before[t.persistentID] ?? [:], after: $0, title: t.name) }
            }
            guard !changes.isEmpty else { continue }
            var r = albums.first { $0.key == key } ?? AlbumRecord(key: key, displayArtist: key.albumArtist.isEmpty ? songs[0].artist : key.albumArtist, status: .change)
            r.changes = changes
            r.written = false
            if r.memberIDs.isEmpty { r.memberIDs = tracksByID.values.filter { $0.albumKey == key }.map(\.persistentID) }
            kept.removeAll { $0.key == key }
            kept.append(r)
            review.removeAll { $0.key == key }
        }
        saveKept()
        save(review, "review.json")
    }

    /// A song's title as the last read of the library found it.
    func songName(_ id: String) -> String? { tracksByID[id]?.name }

    /// The artist's Apple Music picture for Duplicate artists, looked up once and kept in the catalog cache.
    func loadArtistPhoto(_ src: ArtistSource) async {
        guard let id = src.artistId, artistPhotos[id] == nil, let store = src.stores.first,
              let url = await catalog.artistPhoto(id: id, store: store) else { return }
        artistPhotos[id] = url
    }

    /// Lets runs change this artist's names again.
    func forgetArtist(_ choice: ArtistChoice) {
        artistChoices.removeAll { $0 == choice }
        save(artistChoices, "artists.json")
        pushShared()
    }

    /// Undoes "Keep current names": the albums go back to Pending review with the names they were suggested.
    func forgetKept(_ records: [AlbumRecord]) {
        let keys = Set(records.map(\.key))
        let back = kept.filter { keys.contains($0.key) && !$0.written && !$0.changes.isEmpty }
        kept.removeAll { keys.contains($0.key) }
        review.removeAll { keys.contains($0.key) }
        review += back
        save(review, "review.json")
        saveKept()
    }

    /// A text report for whoever helps debug Sleeve: versions, settings, what's saved, split albums with every
    /// character of their names spelled out, and the recent log.
    func debugReport() async -> String {
        var out = ["Sleeve \(Updater.current) (\(Updater.build))", "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"]
        out.append("Music " + ((try? await MusicBridge.musicVersion()) ?? "unknown"))
        out += ["", "== settings =="]
        for k in [Pref.sources, Pref.wholeLibrary, Pref.jp, Pref.tw, Pref.en, Pref.names, Pref.autoWrite, Pref.ignoreCache, Pref.fixOwn,
                  Pref.watchLibrary, Pref.scheduleOn, Pref.scheduleHours, Pref.backgroundAutoWrite,
                  Pref.sourceStore, Pref.recheck] {
            out.append("\(k) = \(defaults.object(forKey: k).map { "\($0)" } ?? "unset")")
        }
        out += ["", "== saved ==",
                "results \(results.count), to review \(review.count), kept \(kept.count), songs seen \(seen.count), backups \(history.count)",
                "last run \(lastRun.map { $0.formatted(.iso8601) } ?? "never")\(lastStopped ? " (stopped)" : ""): \(lastCounts)",
                "missing sources: \(missingSources)"]
        let spell = { (s: String) in "\"\(s)\" [\(s.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " "))]" }
        let groups = splits
        out += ["", "== split albums (\(groups.count)) =="]
        for g in groups {
            let dup = Planner.duplicates(g)
            out.append("collection \(g[0].collectionId ?? 0)" + (dup.map { ": same songs twice, \($0.own.count) own + \($0.appleMusic.count) Apple Music" } ?? ""))
            for r in g {
                let clouds = Dictionary(grouping: r.members ?? [], by: { $0.cloud ?? "unknown" }).mapValues(\.count)
                out.append("  album \(spell(r.key.album)) albumArtist \(spell(r.key.albumArtist)) \(r.status.rawValue) "
                           + "songs \(r.memberIDs.count) \(r.members == nil ? "(no iCloud status)" : "\(clouds)") ids \(r.memberIDs.prefix(3))")
            }
        }
        let log = (try? String(contentsOf: logFile, encoding: .utf8)) ?? ""
        out += ["", "== recent log =="] + log.split(separator: "\n", omittingEmptySubsequences: false).suffix(400).map(String.init)
        return out.joined(separator: "\n")
    }

    /// Starts the progress bar and returns what the write calls for each song it reaches.
    private func progressReporter(_ kind: WriteProgress.Kind, total: Int, labels: [String: AlbumRecord]) -> @Sendable (Int, String) async -> Void {
        progress = WriteProgress(kind: kind, done: 0, total: total, album: nil)
        return { [weak self] n, pid in
            await MainActor.run {
                guard let self, self.progress != nil else { return }
                self.progress?.done = n
                if let r = labels[pid] {
                    self.progress?.album = r
                    if !self.running { self.current = r }  // the Deck's record shows the album being written
                }
            }
        }
    }

    private func endProgress() {
        progress = nil
        if !running { current = nil }
    }

    func forgetSeen() {
        seen = []
        missed = []
        dismissed = []
        save(seen, "seen.json")
        save(missed, "missed.json")
        save(dismissed, "dismissed.json")
        pushShared()
    }

    func clearCache() async { await catalog.clearCache() }

    private func notify(title: String, body: String) {
        guard defaults.bool(forKey: Pref.notify) else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

/// Where a write to Music is: shown as a bar on every page and on the Deck.
struct WriteProgress: Equatable {
    enum Kind: String { case write, merge, restore, rename }
    var kind: Kind
    var done: Int
    var total: Int
    var album: AlbumRecord?

    var title: String {
        switch kind {
        case .write: String(localized: "Writing new names")
        case .merge: String(localized: "Giving the albums one name")
        case .restore: String(localized: "Restoring names")
        case .rename: String(localized: "Renaming artists")
        }
    }
}

extension LocalTrack {
    /// A song you added yourself: uploaded, matched or only on this Mac. Apple Music and iTunes Store songs aren't.
    /// Unknown (no iCloud Music Library) counts as not yours, so nothing is skipped by guesswork.
    var isOwnFile: Bool { cloud.map { !["subscription", "purchased"].contains($0) } ?? false }
}

extension Member {
    var isOwnFile: Bool { cloud.map { !["subscription", "purchased"].contains($0) } ?? false }
}

extension LocalTrack {
    mutating func set(_ field: Field, _ value: String) {
        switch field {
        case .name: name = value
        case .artist: artist = value
        case .album: album = value
        case .albumArtist: albumArtist = value
        }
    }
}
