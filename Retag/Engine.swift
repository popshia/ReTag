import AppKit
import CoreServices
import Foundation
import RetagCore
import ServiceManagement
@preconcurrency import UserNotifications

/// Settings keys shared by the engine and @AppStorage in the views.
enum Pref {
    static let sources = "sources"                 // JSON array of playlist/folder names
    static let wholeLibrary = "wholeLibrary"
    static let jp = "regionJP", tw = "regionTW"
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
    static let hiddenOrigins = "hiddenOrigins"     // AlbumOrigin raw values, comma-separated: left out of lists and counts
    static let recheck = "recheckAll"              // languages or name source changed: the next Run checks every song again

    static let defaultSources = ["Favourite Songs", "中", "日", "書單", "anime"]

    static func register() {
        UserDefaults.standard.register(defaults: [
            sources: (try? String(decoding: JSONEncoder().encode(defaultSources), as: UTF8.self)) ?? "[]",
            jp: true, tw: true, autoWrite: false, scheduleOn: false, scheduleHours: 6.0,
            watchLibrary: false, backgroundAutoWrite: true, hideDock: false, keepAwake: true,
            names: NameSource.taiwan.rawValue, checkUpdates: true, notify: true,
        ])
    }

    static var sourceList: [String] {
        get { (try? JSONDecoder().decode([String].self, from: Data((UserDefaults.standard.string(forKey: sources) ?? "[]").utf8))) ?? [] }
        set { UserDefaults.standard.set(String(decoding: (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8), as: UTF8.self), forKey: sources) }
    }
}

struct Backup: Codable, Identifiable, Hashable {
    var id: String { file }
    var file: String
    var date: Date
    var playlists: [String]
    var albums: [String]
    var before: [String: [Field: String]]
    var after: [String: [Field: String]]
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
    @Published var results: [AlbumRecord] = []     // last run
    @Published var error: String?
    @Published var accessDenied = false             // the error is missing Music access; the alert offers System Settings
    @Published var writing = false                  // a write, merge or restore is changing Music
    /// One thing at a time touches Music: no run during a write, no write during a run or another write.
    var busy: Bool { running || writing }
    // persisted
    @Published var review: [AlbumRecord] = []      // changes waiting for a human
    @Published var history: [Backup] = []
    @Published var lastRun: Date?
    @Published var lastCounts: [Int] = []  // albums checked, with changes, songs written; formatted when shown so it follows the language
    @Published var lastStopped = false             // the last run was stopped before the end
    @Published var kept: [AlbumRecord] = []        // "Keep current names": not suggested again, but can still be written
    @Published var missingSources: [String] = []   // sources Music no longer has, as of the last run
    @Published var recheck = false                 // settings changed since songs were checked: Run looks at every song

    var lastSummary: String {
        guard lastCounts.count == 3 else { return "" }
        return String(AttributedString(localized: "^[\(lastCounts[0]) album](inflect: true) checked · \(lastCounts[1]) with changes · ^[\(lastCounts[2]) song](inflect: true) written").characters)
    }

    private var task: Task<Void, Never>?
    private var tracksByID: [String: LocalTrack] = [:]
    private var seen: Set<String> = []
    private var schedule: Timer?
    private var watcher: FSEventStreamRef?
    private var lastWatchRun = Date.distantPast
    private var rules = ""
    private let defaults = UserDefaults.standard

    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Retag")
    lazy var catalog = Catalog(cacheDir: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Retag"))
    var historyDir: URL { support.appendingPathComponent("History") }

    init() {
        Pref.register()
        try? FileManager.default.createDirectory(at: historyDir, withIntermediateDirectories: true)
        seen = load("seen.json") ?? []
        review = load("review.json") ?? []
        results = load("results.json") ?? []
        kept = load("kept.json") ?? []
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
        rules = currentRules
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rulesMayHaveChanged() }
        }
        applySettings()
    }

    /// What decides an album's new names. Songs already checked under other rules need another look.
    private var currentRules: String {
        "\(defaults.bool(forKey: Pref.jp)) \(defaults.bool(forKey: Pref.tw)) \(defaults.string(forKey: Pref.names) ?? "")"
    }

    private func rulesMayHaveChanged() {
        guard currentRules != rules else { return }
        rules = currentRules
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
        Task {
            // Music also saves its library for play counts: read only the IDs first and stop if no song is new
            let wholeLibrary = defaults.bool(forKey: Pref.wholeLibrary)
            if let ids = try? await MusicBridge.ids(wholeLibrary ? nil : sources), ids.allSatisfy(seen.contains) { return }
            start(.newOnly, autoWrite: defaults.bool(forKey: Pref.backgroundAutoWrite), background: true, reason: reason)
        }
    }

    // MARK: runs

    var sources: [String] { Pref.sourceList }

    func start(_ mode: Mode, autoWrite: Bool? = nil, background: Bool = false, reason: String? = nil) {
        guard !busy else { return }
        let autoWrite = autoWrite ?? defaults.bool(forKey: Pref.autoWrite)
        task = Task { await run(mode, autoWrite: autoWrite, background: background, reason: reason) }
    }

    /// The Run button: songs Retag hasn't checked yet, or every song in the sources when Ignore cache is on.
    func runNow() { start(defaults.bool(forKey: Pref.ignoreCache) || recheck ? .full : .newOnly) }

    /// Songs or albums dragged from Music onto the window. The drag only carries Music's own IDs, but Music
    /// selects what you drag, so the selection says which songs they are.
    func fixDropped() {
        guard !busy else { return }
        Task {
            do {
                let ids = Set(try await MusicBridge.selection())
                guard !ids.isEmpty else {
                    error = String(localized: "Retag couldn't tell which songs you dragged. Select them in Music, then drag them here again.")
                    return
                }
                start(.songs(ids))
            } catch {
                report(error)
            }
        }
    }

    /// Shows the error; missing Music access also gets the alert's Open System Settings button.
    private func report(_ error: Error) {
        self.error = switch (error as? URLError)?.code {
        case nil: error.localizedDescription
        case .notConnectedToInternet?, .networkConnectionLost?: String(localized: "Retag can't reach Apple's store. Check the internet connection and try again.")
        default: String(localized: "Apple's store didn't answer. It limits how often apps can search, so try again in a few minutes.")
        }
        accessDenied = (error as? MusicBridge.BridgeError).map { if case .notAuthorized = $0 { true } else { false } } ?? false
    }

    func stop() {
        stopping = true
        task?.cancel()
    }

    private func run(_ mode: Mode, autoWrite: Bool, background: Bool, reason: String?) async {
        running = true; stopping = false; error = nil; done = 0; total = 0; current = nil
        startedAt = Date()
        lastStopped = false
        defaults.set(false, forKey: "lastStopped")
        var toWrite: [AlbumRecord] = []  // confident albums, written at the end; kept for review if the run doesn't get there
        let activity = defaults.bool(forKey: Pref.keepAwake)
            ? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Retag run") : nil
        defer {
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            running = false; stopping = false; current = nil
            phase = String(localized: "Ready")
        }
        do {
            phase = String(localized: "Reading Music library…")
            let wholeLibrary = defaults.bool(forKey: Pref.wholeLibrary)
            let library = try await MusicBridge.tracks(nil)
            let source: [LocalTrack]
            if case .songs(let ids) = mode {
                source = library.filter { ids.contains($0.persistentID) }
                guard !source.isEmpty else {
                    error = String(localized: "The songs you dragged aren't in your library. Add them to your library in Music first.")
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
            if mode == .full || (mode == .newOnly && !background) { results = [] }  // a drop or background check adds to the list
            tracksByID = Dictionary((library + source).map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
            let only = mode == .newOnly ? Set(source.map(\.persistentID)).subtracting(seen) : nil
            let groups = Planner.groups(sourceTracks: source, libraryTracks: library, only: only)
            total = groups.count
            var regions = Set<Region>()
            if defaults.bool(forKey: Pref.jp) { regions.insert(.jp) }
            if defaults.bool(forKey: Pref.tw) { regions.insert(.tw) }
            var planner = Planner(catalog: catalog, lookupStores: Store.lookupCandidates, regions: regions,
                                  names: NameSource(rawValue: defaults.string(forKey: Pref.names) ?? "") ?? .taiwan)
            defer { defaults.set(planner.lookupStores.first, forKey: Pref.sourceStore) }  // next run tries it first

            for start in stride(from: 0, to: groups.count, by: 10) {
                try Task.checkCancellation()
                let batch = Array(groups[start..<min(start + 10, groups.count)])
                let recs = try await planner.resolve(batch) { key, artwork in
                    await MainActor.run {
                        self.phase = String(localized: "Checking \(key.album)")
                        var cur = AlbumRecord(key: key, displayArtist: key.albumArtist, status: .notFound)
                        cur.artwork = artwork ?? self.current?.artwork  // keep the last label until the new one is known
                        self.current = cur
                    }
                }
                for (g, rec) in zip(batch, recs) {
                    results.removeAll { $0.key == rec.key }  // a background check revisits an album when it gains a song
                    results.append(rec)
                    if !rec.changes.isEmpty {
                        if autoWrite && rec.isConfident { toWrite.append(rec) } else { addToReview(rec) }
                    } else if rec.status != .notFound {  // nothing to change any more: drop old suggestions
                        review.removeAll { $0.key == rec.key }
                        kept.removeAll { $0.key == rec.key }
                    }
                    seen.formUnion(g.members.map(\.persistentID))
                    done += 1
                }
                save(seen, "seen.json")
                save(results, "results.json")
            }
            seen.formUnion(source.map(\.persistentID))  // songs without an album are not revisited either
            if mode == .full && recheck { recheck = false; defaults.set(false, forKey: Pref.recheck) }
            finish(toWrite: toWrite, background: background, reason: reason)
        } catch is CancellationError {
            lastStopped = true
            defaults.set(true, forKey: "lastStopped")
            toWrite.forEach(addToReview)  // their songs count as checked, so they'd never come back otherwise
            finish(toWrite: [], background: background, reason: reason)
        } catch {
            report(error)
            toWrite.forEach(addToReview)
            finish(toWrite: [], background: background, reason: reason)  // still records the run and saves what was checked
        }
    }

    private func finish(toWrite: [AlbumRecord], background: Bool, reason: String?) {
        save(seen, "seen.json")
        save(results, "results.json")
        Task {
            var written = 0
            if !toWrite.isEmpty { written = await write(toWrite) }
            let changes = results.filter { !$0.changes.isEmpty }.count
            lastRun = Date()
            lastCounts = [results.count, changes, written]  // Review's count is live on the Deck
            defaults.set(lastRun, forKey: "lastRun")
            defaults.set(lastCounts, forKey: "lastCounts")
            if background && (written > 0 || changes > 0) { notify(title: reason ?? "Retag", body: lastSummary) }
        }
    }

    private func addToReview(_ rec: AlbumRecord) {
        if let i = kept.firstIndex(where: { $0.key == rec.key }) {
            // kept by you: stays kept unless the suggestion itself changed
            if kept[i].changes.map(\.after) == rec.changes.map(\.after) { kept[i] = rec; save(kept, "kept.json"); return }
            kept.remove(at: i)
            save(kept, "kept.json")
        }
        review.removeAll { $0.key == rec.key }
        review.append(rec)
        save(review, "review.json")
    }

    // MARK: writing

    /// Writes whole albums, after saving a backup. Returns the number of tracks that kept the new values.
    @discardableResult
    func write(_ records: [AlbumRecord]) async -> Int {
        var after: [String: [Field: String]] = [:], before: [String: [Field: String]] = [:]
        for r in records { for c in r.changes { after[c.persistentID] = c.after; before[c.persistentID] = c.before } }
        guard !after.isEmpty, !writing else { return 0 }
        writing = true
        defer { writing = false }
        let ok = await apply(after: after, before: before, albums: records.map(\.key.album))
        let failed = Set(after.keys).subtracting(ok)
        for r in records {
            if r.changes.contains(where: { failed.contains($0.persistentID) }) {
                if !review.contains(where: { $0.key == r.key }) { addToReview(r) }  // an auto-write that didn't stick
                continue
            }
            if let i = results.firstIndex(where: { $0.key == r.key }) { results[i].written = true }
            else { var w = r; w.written = true; results.append(w) }  // from an earlier run: keep it listed under Written
            review.removeAll { $0.key == r.key }
            kept.removeAll { $0.key == r.key }
        }
        save(review, "review.json")
        save(kept, "kept.json")
        save(results, "results.json")
        if !failed.isEmpty && error == nil { error = String(localized: "\(failed.count) tracks did not keep the new names. Restore the latest backup in History if an album looks split.") }
        return ok.count
    }

    /// Deletes one copy of songs that are in the library twice. Can't be undone from History.
    func deleteCopies(_ ids: [String]) async {
        guard !writing, !running else { return }
        writing = true
        defer { writing = false }
        do {
            let gone = try await MusicBridge.delete(ids)
            if gone.count < ids.count {
                error = String(localized: "\(ids.count - gone.count) songs couldn't be deleted. Music may have changed them since the last run: run again and retry.")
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
            review.removeAll { $0.changes.isEmpty }
            gone.forEach { tracksByID[$0] = nil }
            save(results, "results.json"); save(review, "review.json"); save(kept, "kept.json")
        } catch {
            report(error)
        }
    }

    /// Give every album in a split group the names of `keep`, so Music shows one album again.
    func merge(_ group: [AlbumRecord], keep: AlbumRecord) async {
        guard !writing else { return }
        writing = true
        defer { writing = false }
        if tracksByID.isEmpty, let lib = try? await MusicBridge.tracks(nil) {
            tracksByID = Dictionary(lib.map { ($0.persistentID, $0) }, uniquingKeysWith: { a, _ in a })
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
        _ = await apply(after: after, before: before, albums: group.map(\.key.album))
        let merged = { (r: AlbumRecord) in group.contains { $0.key == r.key } && r.key != keep.key }
        results.removeAll(where: merged)
        review.removeAll(where: merged)  // split copies from earlier runs are listed from Review too
        save(results, "results.json")
        save(review, "review.json")
    }

    /// Backup, write, read back. Returns IDs whose values stuck.
    private func apply(after: [String: [Field: String]], before: [String: [Field: String]], albums: [String]) async -> Set<String> {
        let backup = Backup(file: "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).json", date: Date(), playlists: sources,
                            albums: albums, before: before, after: after)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = .prettyPrinted
        defer { loadHistory(); phase = String(localized: "Ready") }
        do {
            try enc.encode(backup).write(to: historyDir.appendingPathComponent(backup.file), options: .atomic)  // before any write
            phase = String(localized: "Writing \(after.count) tracks…")
            _ = try await MusicBridge.write(after, playlists: sources)
            let now = Dictionary((try await MusicBridge.tracks(nil) + MusicBridge.tracks(sources)).map { ($0.persistentID, $0) },
                                 uniquingKeysWith: { a, _ in a })
            for (pid, t) in now { tracksByID[pid] = t }
            return Set(after.filter { pid, w in now[pid].map { t in w.allSatisfy { t.value($0.key) == $0.value } } ?? false }.keys)
        } catch {
            report(error)
            return []
        }
    }

    func restore(_ backup: Backup) async {
        guard !writing else { return }
        writing = true
        defer { writing = false; phase = String(localized: "Ready") }
        do {
            phase = String(localized: "Restoring \(backup.before.count) tracks…")
            let res = try await MusicBridge.write(backup.before, playlists: backup.playlists)
            let bad = res.values.filter { $0 != "ok" }.count
            if bad > 0 { error = String(localized: "\(bad) tracks could not be restored") }
            let restoredAlbums = Set(backup.albums)
            for i in results.indices where restoredAlbums.contains(results[i].key.album) { results[i].written = false }
            save(results, "results.json")  // or the albums show as Written again after a relaunch
        } catch {
            report(error)
        }
    }

    /// What the Albums page lists: the last run, plus albums from earlier runs still waiting in Review.
    var albums: [AlbumRecord] {
        var listed = Set(results.map(\.key))
        let waiting = review.filter { listed.insert($0.key).inserted }
        return results + waiting + kept.filter { listed.insert($0.key).inserted }
    }

    /// "Keep current names": out of To review, listed under Kept, where they can still be written.
    func dismissFromReview(_ records: [AlbumRecord]) {
        let keys = Set(records.map(\.key))
        kept.removeAll { keys.contains($0.key) }
        kept += review.filter { keys.contains($0.key) }
        review.removeAll { keys.contains($0.key) }
        save(review, "review.json")
        save(kept, "kept.json")
    }

    func forgetSeen() {
        seen = []
        save(seen, "seen.json")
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
