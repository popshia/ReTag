import RetagCore
import SwiftUI
import UniformTypeIdentifiers

enum Pane: String, Hashable { case overview, albums, splits, history }

/// Inflected text ("1 track", "2 tracks") as a plain string. Dialog titles and buttons, menu items and alerts
/// show `^[…](inflect: true)` as typed, so they get this instead of the localized key.
func plain(_ text: AttributedString) -> String { String(text.characters) }

/// The Albums page's filters. The Deck's stat chips count with the same rules, so each number matches its list.
enum AlbumFilter: String, CaseIterable {
    case review, failed, jp, tw, en, written, fine, notFound, kept, all
    static let key = "albumsFilter"

    var label: String {
        switch self {
        case .review: String(localized: "Pending review")
        case .failed: String(localized: "Not written")
        case .jp: String(localized: "Japanese")
        case .tw: String(localized: "Taiwanese")
        case .en: String(localized: "English")
        case .written: String(localized: "Auto written")
        case .fine: String(localized: "No change")
        case .notFound: String(localized: "Not found")
        case .kept: String(localized: "Kept")
        case .all: String(localized: "All")
        }
    }

    /// What a Deck stat chip counts, shown on hover.
    var detail: String {
        switch self {
        case .review: String(localized: "Albums with new names waiting for you to write them or keep the current names")
        case .jp: String(localized: "Japanese albums getting their original names back")
        case .tw: String(localized: "Taiwanese albums getting their original names back")
        case .en: String(localized: "English albums getting their original names back")
        case .written: String(localized: "Albums whose new names were written to Music")
        case .fine: String(localized: "Albums that keep their names: already right, in a language ReTag doesn't know, not sold in the store the names come from, or in a language turned off in Sources")
        case .notFound: String(localized: "Albums ReTag couldn't find in the Apple Music catalog")
        case .kept: String(localized: "Albums you chose to keep the current names for. You can still write them.")
        case .failed: String(localized: "Albums whose last write didn't stick. Each one says why.")
        case .all: String(localized: "Every album from the last run, plus albums from earlier runs still waiting for review or kept")
        }
    }

    func matches(_ r: AlbumRecord, inReview: Set<AlbumKey>, kept: Set<AlbumKey> = [], failed: Set<AlbumKey> = []) -> Bool {
        switch self {
        case .review: inReview.contains(r.key)
        case .failed: failed.contains(r.key)
        case .kept: kept.contains(r.key)
        case .jp: r.region == .jp && !r.changes.isEmpty
        case .tw: r.region == .tw && !r.changes.isEmpty
        case .en: r.region == .en && !r.changes.isEmpty
        case .written: r.written
        case .fine: [.noChange, .notJPTW, .disabledRegion, .notInStore].contains(r.status)
        case .notFound: r.status == .notFound
        case .all: true
        }
    }
}

/// Which store an album's names come from, so groups of albums can be hidden from the lists and counts
/// (Settings → Advanced). Hidden albums are still checked and written.
enum AlbumOrigin: String, CaseIterable, Identifiable {
    case jp, tw, en, other, notFound
    var id: Self { self }

    var label: String {
        switch self {
        case .jp: String(localized: "Japanese")
        case .tw: String(localized: "Taiwanese")
        case .en: String(localized: "English")
        case .other: String(localized: "Other languages")
        case .notFound: String(localized: "Not found in Apple Music")
        }
    }

    static func set(_ raw: String) -> Set<AlbumOrigin> { Set(raw.split(separator: ",").compactMap { AlbumOrigin(rawValue: String($0)) }) }
    static func raw(_ set: Set<AlbumOrigin>) -> String { allCases.filter(set.contains).map(\.rawValue).joined(separator: ",") }
}

extension Region {
    var color: Color {
        switch self {
        case .jp: Theme.jp
        case .tw: Theme.tw
        case .en: Theme.en
        }
    }
}

extension AlbumRecord {
    var origin: AlbumOrigin {
        if status == .notFound { return .notFound }
        if status == .notJPTW { return .other }
        if let region { return switch region { case .jp: .jp; case .tw: .tw; case .en: .en } }
        // names already in Japanese or Chinese are skipped before the region is worked out: kana means Japanese
        let text = key.album + key.albumArtist + displayArtist
        if Matcher.has(text, Matcher.kana) { return .jp }
        if Matcher.has(text, [0x3400...0x4DBF, 0x4E00...0x9FFF]) { return .tw }
        return .other
    }
}

extension Engine {
    /// The albums and review waiting list without the origins hidden in Settings.
    func albums(hiding raw: String) -> [AlbumRecord] {
        let hidden = AlbumOrigin.set(raw)
        return hidden.isEmpty ? albums : albums.filter { !hidden.contains($0.origin) }
    }
    func reviewCount(hiding raw: String) -> Int {
        let hidden = AlbumOrigin.set(raw)
        return review.filter { !hidden.contains($0.origin) }.count
    }
}

struct ContentView: View {
    @EnvironmentObject var engine: Engine
    @EnvironmentObject var updater: Updater
    @AppStorage("lastPane") private var lastPane = Pane.overview  // reopens where you left off
    @AppStorage(AppTheme.key) private var theme = AppTheme.classic
    @AppStorage(AlbumFilter.key) private var albumsFilter = AlbumFilter.review
    @AppStorage(Pref.onboarded) private var onboarded = false
    @AppStorage(Pref.checkUpdates) private var checkUpdates = true
    @State private var dropping = false
    @State private var backdrop: URL?  // the cover the background is tinted from
    @AppStorage(Pref.hiddenOrigins) private var hiddenOrigins = ""
    var pane: Binding<Pane?> { Binding(get: { lastPane }, set: { if let p = $0 { lastPane = p } }) }

    var body: some View {
        Group {
            if onboarded { main } else { OnboardingView() }
        }
        .id(theme)  // views read the theme's colors directly, so a new theme redraws them all
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .task(id: onboarded) { if onboarded && checkUpdates { await updater.checkAtLaunch() } }  // not over setup
        .sheet(item: $updater.available) { UpdateSheet(release: $0).environmentObject(updater).environmentObject(engine) }
        .alert(plain(AttributedString(localized: "^[\(engine.writeIssue ?? 0) album](inflect: true) didn't get the new names")),
               isPresented: Binding(get: { engine.writeIssue != nil }, set: { if !$0 { engine.writeIssue = nil } })) {
            Button("Show Albums") { albumsFilter = .failed; lastPane = .albums }
            Button("OK", role: .cancel) { }
        } message: {
            Text("They're still in Pending review, marked Not written with the reason. Your backup is in History.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { engine.error != nil }, set: { if !$0 { engine.error = nil; engine.accessDenied = false } })) {
            if engine.accessDenied {
                Button("Open System Settings") { MusicAccess.openSettings() }
            }
            Button("OK", role: .cancel) { }
        } message: {
            Text(engine.error ?? "")
        }
    }

    var main: some View {
        NavigationSplitView {
            List(selection: pane) {
                Label("Deck", systemImage: "opticaldisc").tag(Pane.overview)
                Section("Library") {
                    Label("Albums", systemImage: "square.stack").badge(engine.reviewCount(hiding: hiddenOrigins)).tag(Pane.albums)
                    Label("Split albums", systemImage: "square.split.2x1").badge(Planner.splitAlbums(engine.albums).count).tag(Pane.splits)
                    Label("History", systemImage: "clock.arrow.circlepath").tag(Pane.history)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            Group {
                switch lastPane {
                case .overview: OverviewView(pane: pane)
                case .albums: AlbumListView()
                case .splits: SplitsView()
                case .history: HistoryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // as a background it runs under the title bar while the content stays below it
            // a write moves through albums every moment: the background keeps the cover it had when the write began
            .background(AmbientBackground(artwork: backdrop))
            .onChange(of: (engine.current ?? engine.results.last(where: { $0.artwork != nil }))?.artworkURL(size: 300), initial: true) { _, url in
                if !engine.writing || backdrop == nil { backdrop = url }
            }
            .onChange(of: engine.writing) { _, on in
                if !on { backdrop = (engine.current ?? engine.results.last(where: { $0.artwork != nil }))?.artworkURL(size: 300) }
            }
            .transparentToolbar()
            // the Deck has its own progress; every other page gets this bar while Music is being changed
            .overlay(alignment: .bottom) {
                if let p = engine.progress, lastPane != .overview {
                    WriteBar(progress: p).padding(20).transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.2), value: engine.progress == nil)
        }
        // songs and albums dragged from Music: Retag checks just their albums
        .onDrop(of: [.musicItems, .musicPlaylistItems], isTargeted: $dropping) { _ in
            guard !engine.busy else { return false }
            lastPane = .overview  // the Deck shows the check
            engine.fixDropped()
            return true
        }
        .overlay { if dropping { DropOverlay(busy: engine.busy, writing: engine.writing).allowsHitTesting(false) } }
        .animation(.easeOut(duration: 0.15), value: dropping)
    }
}

extension UTType {
    /// What Music puts on the pasteboard when you drag songs, albums or playlists (declared in Info.plist).
    static let musicItems = UTType(importedAs: "com.apple.Music.Oidl")
    /// The same from inside a playlist, such as Favourite Songs.
    static let musicPlaylistItems = UTType(importedAs: "com.apple.Music.Ospc")
}

/// Covers the window while songs from Music are dragged over it.
struct DropOverlay: View {
    var busy: Bool
    var writing = false

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).overlay(.black.opacity(0.35)).ignoresSafeArea()  // blurs the Deck so the message reads
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(busy ? Color.secondary : Theme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                .padding(16)
            VStack(spacing: 10) {
                Image(systemName: busy ? "hourglass" : "arrow.down.circle.fill")
                    .font(.system(size: 44)).foregroundStyle(busy ? Color.secondary : Theme.accent)
                Text(!busy ? "Drop to fix these songs" : writing ? "ReTag is writing to Music" : "ReTag is checking songs").font(.title2.bold())
                Text(busy ? "Drop them again when it's done." : "ReTag checks the album each song is on, using your Mode and Sources language settings.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(28)
            .frame(maxWidth: 400)
            .glassPanel(cornerRadius: 18)
            .padding(40)
        }
        .transition(.opacity)
    }
}

// Status and field names as the app shows them.
extension Field {
    var localizedLabel: String {
        switch self {
        case .name: String(localized: "Title")
        case .artist: String(localized: "Artist")
        case .album: String(localized: "Album")
        case .albumArtist: String(localized: "Album artist")
        }
    }
}

extension AlbumStatus {
    var localizedLabel: String {
        switch self {
        case .change: String(localized: "Change")
        case .partial: String(localized: "Partial")
        case .noChange: String(localized: "Already fine")
        case .notJPTW: String(localized: "Other language")
        case .notFound: String(localized: "Not found")
        case .disabledRegion: String(localized: "Region off")
        case .notInStore: String(localized: "Not in store")
        }
    }
}

/// What a write, merge or restore is doing: the album it has reached and how many songs are done.
struct WriteBar: View {
    var progress: WriteProgress

    var body: some View {
        HStack(spacing: 12) {
            Sleeve(artwork: progress.album?.artworkURL(size: 120), size: 40)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    ProgressView().controlSize(.mini)
                    Text(progress.title).font(.callout.weight(.semibold))
                    Spacer(minLength: 12)
                    Text("\(progress.done) of \(progress.total) songs").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(WriteBar.detail(progress)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).tint(Theme.accent)
            }
        }
        .padding(12)
        .frame(maxWidth: 560)
        .glassPanel(cornerRadius: 14)
        .accessibilityElement(children: .combine)
    }

    static func detail(_ p: WriteProgress) -> String {
        if p.kind == .verify { return String(localized: "Reading the songs back to see that the new names stuck") }
        return p.album.map { "\($0.key.album) · \($0.displayArtist)" } ?? String(localized: "Getting ready…")
    }
}

// MARK: - Deck (overview)

struct OverviewView: View {
    @EnvironmentObject var engine: Engine
    @Binding var pane: Pane?
    @AppStorage(Pref.autoWrite) private var autoWrite = false
    @AppStorage(Pref.ignoreCache) private var ignoreCache = false
    @AppStorage(Pref.watchLibrary) private var watchLibrary = false
    @AppStorage(Pref.scheduleOn) private var scheduleOn = false
    @AppStorage(Pref.wholeLibrary) private var wholeLibrary = false
    @AppStorage(Pref.sources) private var sourcesJSON = "[]"  // redraws when the sources change
    @AppStorage(SettingsView.tabKey) private var settingsTab = "automation"
    @Environment(\.openSettings) private var openSettings
    @State private var showSources = false
    @AppStorage(AlbumFilter.key) private var albumsFilter = AlbumFilter.review
    @AppStorage(Pref.hiddenOrigins) private var hiddenOrigins = ""

    var shown: AlbumRecord? { engine.current ?? engine.results.last(where: { $0.artwork != nil }) }

    var body: some View {
        GeometryReader { geo in
            // record and sleeve fill the left and grow with the window; controls sit in a column on the right.
            // Narrow windows stack the two and scroll.
            let wide = geo.size.width >= 760
            let pad: CGFloat = wide ? 48 : 24
            let column = min(max(geo.size.width * 0.3, 320), 400)
            // capped so the record stays a comfortable size in a full-screen window
            let disc = wide ? min(max((geo.size.width - column - pad * 3.5) / DeckRecord.widthRatio, 130),
                                  (geo.size.height - pad * 2) / DeckRecord.heightRatio, 480)
                            : min(max((geo.size.width - pad * 2) / DeckRecord.widthRatio, 120), geo.size.height * 0.45 / DeckRecord.heightRatio, 260)
            ScrollView {
                Group {
                    if wide {
                        HStack(spacing: pad * 1.5) {  // kept together in the middle, not pushed to the edges
                            hero(disc)
                            panel.frame(width: column)
                        }
                    } else {
                        VStack(spacing: 28) {
                            hero(disc)
                            panel.frame(maxWidth: 440)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(pad)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)  // only scrolls when the window is too short
        }
        .navigationTitle("Deck")
        .toolbar {
            // an icon-only toolbar item, which macOS 26 draws as a round glass button
            ToolbarItem(placement: .primaryAction) {
                Button { openSettings() } label: { Label("Settings", systemImage: "gearshape") }
                    .labelStyle(.iconOnly)
                    .help("Settings (⌘,)")
            }
        }
    }

    func hero(_ disc: CGFloat) -> some View {
        let next = OnDeck(artwork: shown?.artworkURL(size: 800), label: label)
        return DeckRecord(artwork: (onDeck ?? next).artwork, label: (onDeck ?? next).label, playing: engine.busy, size: disc)
            // the label changes with the cover: only once the new cover has loaded
            .task(id: next) {
                if let url = next.artwork { _ = await ImageCache.load(url) }
                guard !Task.isCancelled else { return }
                onDeck = next
            }
    }

    /// What the record shows: a cover and the label that goes with it.
    struct OnDeck: Equatable { var artwork: URL?; var label: PaperLabel.Lines }
    @State private var onDeck: OnDeck?

    var label: PaperLabel.Lines {
        guard let r = shown else { return .init(title: "ReTag", subtitle: String(localized: "Every song, in its own words"), top: "RETAG RECORDS", bottom: "33⅓ RPM") }
        return .init(title: r.key.album, subtitle: r.displayArtist,
                     top: engine.running ? String(localized: "NOW CHECKING") : engine.progress != nil ? String(localized: "NOW WRITING") : String(localized: "LAST CHECKED"),
                     bottom: [r.region?.rawValue.uppercased(), "33⅓"].compactMap { $0 }.joined(separator: " · "))
    }

    var panel: some View {
        VStack(alignment: .leading, spacing: 24) {
            status
            controls
            options
            stats
        }
    }

    var status: some View {
        let (done, total) = engine.progress.map { ($0.done, $0.total) } ?? (engine.done, engine.total)
        return VStack(alignment: .leading, spacing: 8) {
            Text(engine.running ? (engine.stopping ? "STOPPING" : "CHECKING") : engine.writing ? "WRITING" : engine.lastStopped ? "STOPPED" : "READY")
                .font(.caption.weight(.bold)).tracking(1.5).foregroundStyle(engine.busy ? Theme.accent : .secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(done)").font(.system(size: 40, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("/ \(total)").font(.title3.weight(.semibold)).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(Theme.accent)
                        .frame(width: geo.size.width * CGFloat(done) / CGFloat(max(total, 1)))
                        .animation(.easeOut, value: done)
                }
            }
            .frame(height: 5)
            TimelineView(.periodic(from: .now, by: 30)) { _ in  // keeps "Last run 5 minutes ago" current
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(engine.running ? "Checking" : engine.writing ? "Writing" : "Ready")
        .accessibilityValue(engine.progress != nil ? "\(done) of \(total) songs. \(subtitle)" : "\(done) of \(total) albums. \(subtitle)")
    }

    var subtitle: String {
        if let p = engine.progress, !engine.running { return p.title + "\n" + WriteBar.detail(p) }
        if engine.running {
            let now = engine.current.map { "\($0.key.album) · \($0.displayArtist)\n" } ?? ""  // the label spins, so say it here too
            guard let started = engine.startedAt, engine.done > 0 else { return now + engine.phase }
            let left = Date().timeIntervalSince(started) / Double(engine.done) * Double(engine.total - engine.done)
            let f = DateComponentsFormatter(); f.unitsStyle = .abbreviated; f.allowedUnits = [.hour, .minute]
            return now + String(localized: "About \(f.string(from: max(left, 60)) ?? "") left")
        }
        if let checked = engine.upToDate {
            let when = checked.formatted(.relative(presentation: .named))
            return wholeLibrary ? String(localized: "No new songs in your library · checked \(when)")
                                : String(localized: "No new songs in your sources · checked \(when)")
        }
        if let last = engine.lastRun {
            let when = last.formatted(.relative(presentation: .named))
            return engine.lastStopped ? String(localized: "Stopped \(when) · \(engine.lastSummary)")
                                      : String(localized: "Last run \(when) · \(engine.lastSummary)")
        }
        return String(localized: "Songs from any region get their titles, artists and albums back in their own language.")
    }

    @ViewBuilder var controls: some View {
        VStack(spacing: 10) {
            if engine.running {
                Button { engine.stop() } label: {
                    Label(engine.stopping ? "Stopping…" : "Stop", systemImage: "stop.fill").font(.headline).frame(maxWidth: .infinity)
                }
                .glassButton().controlSize(.extraLarge).disabled(engine.stopping)
                .keyboardShortcut(".", modifiers: .command)
            } else {
                Button { engine.runNow() } label: {
                    Label("Run", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true).controlSize(.extraLarge).disabled(engine.writing)
                .keyboardShortcut("r", modifiers: .command)
                .help(ignoreCache || engine.recheck ? "Check every song in your sources again (⌘R)" : "Check songs in your sources that ReTag hasn't seen yet (⌘R)")
                if engine.recheck && !ignoreCache {
                    Label("Settings or ReTag changed: the next run checks every song again", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption).foregroundStyle(.orange).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
                Text("Or drag songs or albums from Music onto this window")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
            }
        }
    }

    var options: some View {
        VStack(spacing: 0) {
            OptionRow(icon: "square.and.pencil", title: "Mode") {
                Picker("Mode", selection: $autoWrite) {
                    Text("Review first").tag(false)
                    Text("Auto write").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .help("Auto write writes complete albums with clear evidence; everything else waits in Albums → Pending review")
            Divider().padding(.leading, 44)
            Button { showSources.toggle() } label: {
                OptionRow(icon: "music.note.list", title: "Sources") {
                    HStack(spacing: 6) {
                        if !wholeLibrary && !engine.missingSources.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        disclosure(sourcesText)
                    }
                }
            }
                .buttonStyle(.plain)
                .help(!wholeLibrary && !engine.missingSources.isEmpty
                      ? String(localized: "Music has no playlist named \(engine.missingSources.formatted(.list(type: .and))). Choose your sources again.")
                      : String(localized: "Choose languages, playlists and folders"))
                .popover(isPresented: $showSources, arrowEdge: .leading) {
                    // as tall as its rows, so it grows and shrinks with them
                    SourcesPanel().environmentObject(engine).frame(width: 420).fixedSize(horizontal: false, vertical: true)
                }
            Divider().padding(.leading, 44)
            OptionRow(icon: "clock", title: "Auto run") {
                HStack(spacing: 10) {
                    if autoRun.wrappedValue {
                        Button { settingsTab = "automation"; openSettings() } label: { Image(systemName: "gearshape") }
                            .buttonStyle(.borderless).help("Auto run settings")
                    }
                    Toggle("Auto run", isOn: autoRun).toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
            .help("Check new songs in the background when the library changes or on a schedule")
            Divider().padding(.leading, 44)
            OptionRow(icon: "arrow.clockwise", title: "Ignore cache") {
                Toggle("Ignore cache", isOn: $ignoreCache).toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            .help("Run checks every song in your sources again, not only songs ReTag hasn't seen")
        }
        .glassPanel(cornerRadius: 14)
    }

    /// On when either background trigger is on; turning it on with neither set starts watching the library.
    var autoRun: Binding<Bool> {
        Binding(get: { watchLibrary || scheduleOn }, set: { on in
            if on { if !watchLibrary && !scheduleOn { watchLibrary = true } } else { watchLibrary = false; scheduleOn = false }
            engine.applySettings()
        })
    }

    var sourcesText: String {
        if wholeLibrary { return String(localized: "Whole library") }
        let names = engine.sources.map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = names.first else { return String(localized: "None") }
        return names.count == 1 ? first : "\(first) +\(names.count - 1)"
    }

    func disclosure(_ value: String) -> some View {
        HStack(spacing: 6) {
            Text(value).foregroundStyle(.secondary).lineLimit(1)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    /// A chip with the number of albums a filter shows; clicking it opens Albums on that filter.
    func chip(_ filter: AlbumFilter, _ label: LocalizedStringKey, tint: Color = .primary) -> some View {
        let inReview = Set(engine.review.map(\.key))
        return StatChip(value: engine.albums(hiding: hiddenOrigins).filter { filter.matches($0, inReview: inReview) }.count, label: label, tint: tint) {
            albumsFilter = filter
            pane = .albums
        }
        .help("\(filter.detail). Click to see them in Albums.")
    }

    var stats: some View {
        HStack(spacing: 0) {
            chip(.review, "Pending review", tint: .orange)
            chip(.written, "Auto written", tint: .green)
        }
        .padding(4)
        .glassPanel(cornerRadius: 14)
    }
}

/// A row of the deck's options card: icon, title, and a control or value on the right.
struct OptionRow<Trailing: View>: View {
    var icon: String
    var title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 20)
            Text(title)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .contentShape(Rectangle())
    }
}

/// A count in the deck's stats strip; clicking it opens the pane with the details.
struct StatChip: View {
    var value: Int
    var label: LocalizedStringKey
    var tint: Color = .primary
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(value)").font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(tint).contentTransition(.numericText())
                Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(.white.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(Text(label))
        .accessibilityValue("\(value)")
    }
}

// MARK: - Albums: the last run plus everything still waiting in Review

struct AlbumListView: View {
    @EnvironmentObject var engine: Engine
    @State private var selection = Set<AlbumKey>()
    @AppStorage(AlbumFilter.key) private var filter = AlbumFilter.review  // the Deck's stat chips set it
    @State private var query = ""
    @State private var confirm = false
    @State private var confirmClear = false
    @AppStorage(Pref.hiddenOrigins) private var hiddenOrigins = ""

    var records: [AlbumRecord] { engine.albums(hiding: hiddenOrigins) }
    var hiddenCount: Int { engine.albums.count - records.count }
    var inReview: Set<AlbumKey> { Set(engine.review.map(\.key)) }

    var shown: [AlbumRecord] {
        let inReview = inReview, kept = Set(engine.kept.map(\.key)), failed = Set(engine.failures.keys)
        let byFilter = records.filter { filter.matches($0, inReview: inReview, kept: kept, failed: failed) }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return byFilter }
        return byFilter.filter { r in
            r.key.album.localizedCaseInsensitiveContains(q) || r.displayArtist.localizedCaseInsensitiveContains(q)
                || r.changes.contains { $0.after.values.contains { $0.localizedCaseInsensitiveContains(q) } }
        }
    }
    var selectable: [AlbumRecord] { shown.filter { !$0.changes.isEmpty && !$0.written } }
    var writable: [AlbumRecord] { selectable.filter { selection.contains($0.key) } }  // only what's on screen
    var trackCount: Int { writable.reduce(0) { $0 + $1.changes.count } }
    var allSelected: Bool { !selectable.isEmpty && selectable.allSatisfy { selection.contains($0.key) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            if shown.isEmpty {
                Group {
                if !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView {
                        Label(filter == .review ? "Nothing to review" : filter == .kept ? "Nothing kept" : "No albums here", systemImage: "opticaldisc")
                    } description: {
                        Text(filter == .review ? "Changes that need a look land here after a run."
                             : filter == .kept ? "Albums you keep the current names for land here, so you can still write them later."
                             : "Albums from the last run show up here.")
                    } actions: {
                        if filter == .review || filter == .all {
                            Button { engine.runNow() } label: { Label("Run", systemImage: "play.fill") }
                                .glassButton(prominent: true).disabled(engine.busy)
                        }
                    }
                }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)  // keeps the filter bar at the top
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(shown) { r in
                            AlbumRow(record: r, failure: engine.failures[r.key], selected: Binding(
                                get: { selection.contains(r.key) },
                                set: { if $0 { selection.insert(r.key) } else { selection.remove(r.key) } }))
                        }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 20).padding(.top, 4)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Albums")
        .searchable(text: $query, placement: .toolbar, prompt: "Album, artist or new name")
        // the actions sit with the selection, at the bottom; the window's top only has the search field
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !writable.isEmpty && engine.progress == nil {
                actionBar.padding(.horizontal, 20).padding(.bottom, 16).padding(.top, 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: writable.isEmpty)
        .confirmationDialog(plain(AttributedString(localized: "Write new names to ^[\(trackCount) track](inflect: true) in ^[\(writable.count) album](inflect: true)?")), isPresented: $confirm) {
            Button("Write") { let w = writable; selection = []; Task { await engine.write(w) } }
        } message: {
            Text("A backup is saved first. You can restore it from History.")
        }
        .confirmationDialog(plain(AttributedString(localized: "Clear ^[\(engine.finished.count) finished album](inflect: true) from the list?")), isPresented: $confirmClear) {
            Button("Clear") { selection = []; engine.clearFinished() }
        } message: {
            Text("Songs in Music don't change, and History keeps every backup. Albums in Pending review and Kept stay.")
        }
        .onChange(of: filter) { pruneSelection() }
        .onChange(of: query) { pruneSelection() }
        .onChange(of: hiddenOrigins) { pruneSelection() }
    }

    /// Only albums on screen stay selected, so Write never touches one you can't see.
    func pruneSelection() {
        let keys = Set(shown.map(\.key))
        selection = selection.filter(keys.contains)
    }

    /// Shown while albums are selected: what will be written, and the two things to do with it.
    var actionBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(writable.count) album](inflect: true) selected").font(.callout.weight(.semibold))
                Text("^[\(trackCount) track](inflect: true) will get new names").font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit().lineLimit(1)
            Spacer(minLength: 12)
            Button { engine.dismissFromReview(writable); selection = [] } label: {
                Label("Keep current names", systemImage: "xmark.circle")
            }
            .glassButton().foregroundStyle(.red)  // not a second filled button next to Write
            .disabled(!writable.contains { inReview.contains($0.key) })
            .help("Keep the current names for the selected albums and take them out of Pending review")
            Button { confirm = true } label: {
                Label("Write ^[\(trackCount) track](inflect: true)", systemImage: "square.and.pencil")
            }
            .glassButton(prominent: true).disabled(engine.busy)
            .keyboardShortcut(.return, modifiers: .command)
            .help(engine.busy ? "Wait for the current run or write to finish" : "Write the selected albums to Music (⌘↩)")
        }
        .labelStyle(.titleAndIcon).fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 960)
        .glassPanel(cornerRadius: 14)
        .frame(maxWidth: .infinity)
    }

    var filterPicker: some View {
        Picker("Show", selection: $filter) {
            // Not written is only offered while a write has left albums behind
            ForEach(AlbumFilter.allCases.filter { $0 != .failed || !engine.failures.isEmpty || filter == .failed }, id: \.self) { Text($0.label).tag($0) }
        }
        .labelsHidden()
    }

    /// Filter, counts and selection, above the list so they stay put while it scrolls.
    var header: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {  // a menu when the segments don't fit
                filterPicker.pickerStyle(.segmented).fixedSize()
                filterPicker.pickerStyle(.menu).fixedSize()
            }
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {  // the count gives way first in narrow windows
                Text(selection.isEmpty ? "^[\(shown.count) album](inflect: true)" : "\(writable.count) of \(shown.count) selected")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                    .help(hiddenCount > 0 ? String(localized: "\(hiddenCount) more hidden in Settings → Advanced") : "")
                Color.clear.frame(width: 0, height: 0)
            }
            Button(allSelected ? "Select none" : "Select all") {
                selection = allSelected ? [] : Set(selectable.map(\.key))
            }
            .glassButton().disabled(selectable.isEmpty).fixedSize()
            Button("Clear Finished") { confirmClear = true }
                .glassButton().disabled(engine.finished.isEmpty || engine.busy).fixedSize()
                .help("Take written, unchanged and not-found albums off this list. Albums in Pending review and Kept stay.")
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
    }
}

struct AlbumRow: View {
    var record: AlbumRecord
    var failure: String? = nil
    @Binding var selected: Bool
    @State private var expanded = false
    static let collapsedTracks = 4

    var accent: Color? { record.region?.color }
    var selectable: Bool { !record.changes.isEmpty && !record.written }

    /// Album-level fields are the same on every track, so they show once instead of once per track.
    var albumChanges: [(Field, String, String)] {
        [Field.album, .albumArtist].compactMap { f in
            guard let c = record.changes.first(where: { $0.after[f] != nil }), let after = c.after[f] else { return nil }
            return (f, c.before[f] ?? "", after)
        }
    }
    var trackChanges: [TrackChange] { record.changes.filter { c in c.after.keys.contains { !$0.isAlbumLevel } } }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if selectable {
                Toggle("Select \(record.key.album)", isOn: $selected).labelsHidden().toggleStyle(.checkbox).padding(.top, 24)
            }
            Sleeve(artwork: record.artworkURL(size: 200), size: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(record.key.album).font(.headline).lineLimit(2)
                    Spacer(minLength: 8)
                    badges
                }
                Text(record.displayArtist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.red).padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !record.changes.isEmpty { changes.padding(.top, 8) }
            }
        }
        .padding(14)
        .card(tint: selected ? Theme.accent : nil)
        .opacity(record.written ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if selectable { selected.toggle() } }
    }

    @ViewBuilder var changes: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(albumChanges, id: \.0) { f, before, after in
                ChangeLine(label: f.localizedLabel, before: before, after: after, accent: accent)
            }
            if !albumChanges.isEmpty && !trackChanges.isEmpty { Divider().opacity(0.4) }
            let tracks = expanded ? trackChanges : Array(trackChanges.prefix(Self.collapsedTracks))
            ForEach(Array(tracks.enumerated()), id: \.offset) { _, c in
                ForEach(Field.allCases.filter { !$0.isAlbumLevel && c.after[$0] != nil }, id: \.self) { f in
                    ChangeLine(label: f.localizedLabel, before: c.before[f] ?? "", after: c.after[f] ?? "", accent: accent)
                }
            }
            if trackChanges.count > Self.collapsedTracks {
                Button(expanded ? "Show fewer" : "Show all \(trackChanges.count) tracks") {
                    withAnimation(.snappy) { expanded.toggle() }
                }
                .buttonStyle(.link).font(.caption)
            }
        }
    }

    @ViewBuilder var badges: some View {
        HStack(spacing: 5) {
            if let region = record.region { Badge(text: "\(region.rawValue.uppercased())", color: region.color) }
            if record.status == .partial { Badge(text: "Partial", color: .orange).help("Some copies could not be matched, so album name and album artist stay as they are") }
            if !record.changes.isEmpty && !record.isConfident && record.status != .partial {
                Badge(text: "Check", color: .yellow).help("Weak evidence for the language; look before writing")
            }
            if failure != nil { Badge(text: "Not written", color: .red) }
            if record.written { Badge(text: "Auto written", color: .green) }
            if record.changes.isEmpty { Text(record.status.localizedLabel).font(.caption).foregroundStyle(.secondary) }
        }
        .fixedSize()
    }
}

/// One field's old and new value; wraps onto two lines when the row is too narrow.
struct ChangeLine: View {
    var label: String
    var before: String
    var after: String
    var accent: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label.uppercased()).font(.caption2.weight(.semibold)).tracking(1).foregroundStyle(.tertiary)
                .frame(width: 92, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { old; arrow; new }
                VStack(alignment: .leading, spacing: 2) { old; HStack(alignment: .firstTextBaseline, spacing: 6) { arrow; new } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(before) becomes \(after)")
    }
    var old: some View { Text(before).foregroundStyle(.secondary).strikethrough(color: .secondary) }
    var arrow: some View { Image(systemName: "arrow.right").font(.caption2).foregroundStyle(accent ?? .secondary) }
    var new: some View { Text(after).fontWeight(.semibold) }
}

struct Badge: View {
    var text: LocalizedStringKey
    var color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(.white).glassCapsule(tint: color)
    }
}

// MARK: - Split albums

struct SplitsView: View {
    @EnvironmentObject var engine: Engine
    @AppStorage("lastPane") private var lastPane = Pane.overview
    var body: some View {
        let groups = Planner.splitAlbums(engine.albums)
        Group {
            if groups.isEmpty {
                ContentUnavailableView {
                    Label("No split albums found", systemImage: "square.split.2x1")
                } description: {
                    Text("Albums that Music shows twice under different names appear here after a run. Turn on “Whole library” under Sources on the Deck to check everything.")
                } actions: {
                    Button("Go to Deck") { lastPane = .overview }.glassButton()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(groups, id: \.first!.key) { group in SplitGroupCard(group: group) }
                    }
                    .padding(20)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Split albums")
    }

    /// Names that look the same can differ by spaces at either end: show those spaces.
    static func visible(_ s: String) -> String {
        let core = s.trimmingCharacters(in: .whitespaces)
        guard core != s, let start = s.range(of: core) else { return s }
        let mark = { (part: Substring) in String(repeating: "␣", count: part.count) }
        return mark(s[..<start.lowerBound]) + core + mark(s[start.upperBound...])
    }

    /// The album artist is half of what makes Music see an album, so it's shown even when empty.
    static func albumArtist(_ r: AlbumRecord) -> String {
        r.key.albumArtist.isEmpty ? String(localized: "No album artist (\(r.displayArtist))")
                                  : String(localized: "Album artist: \(visible(r.key.albumArtist))")
    }
}

/// One split group. When the split is the same songs twice (your own files and Apple Music copies),
/// it offers to delete one of the two, since giving them one name would list every song twice.
struct SplitGroupCard: View {
    @EnvironmentObject var engine: Engine
    var group: [AlbumRecord]
    @State private var confirmDelete = false

    var body: some View {
        let dup = Planner.duplicates(group)
        VStack(alignment: .leading, spacing: 10) {
            if let dup {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Same songs twice").font(.headline)
                        Text("Your library has ^[\(dup.own.count) song](inflect: true) both as your own files and as Apple Music copies, so Music shows two albums. Delete one of the copies to fix it.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Delete Copies…", role: .destructive) { confirmDelete = true }
                        .glassButton(prominent: true).tint(.red).disabled(engine.busy)
                }
            } else {
                Text("One album, \(group.count) names").font(.headline)
            }
            ForEach(group) { r in
                HStack(spacing: 12) {
                    Sleeve(artwork: r.artworkURL(size: 120), size: 40)
                    VStack(alignment: .leading) {
                        HStack(spacing: 6) {
                            Text(SplitsView.visible(r.key.album))
                            if let kind = Self.kind(r) { Badge(text: kind, color: .gray) }
                        }
                        Text(SplitsView.albumArtist(r) + " · " + String(AttributedString(localized: "^[\(r.memberIDs.count) track](inflect: true)").characters))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Use this name for all") { Task { await engine.merge(group, keep: r) } }
                        .glassButton().disabled(engine.busy)
                        .help(dup == nil ? "" : "Every song would then be listed twice in one album")
                }
            }
        }
        .padding(16)
        .card()
        .confirmationDialog("Which copies should ReTag delete?", isPresented: $confirmDelete) {
            if let dup {
                Button(plain(AttributedString(localized: "Delete ^[\(dup.own.count) song](inflect: true) from your own files")), role: .destructive) {
                    Task { await engine.deleteCopies(dup.own) }
                }
                Button(plain(AttributedString(localized: "Delete ^[\(dup.appleMusic.count) Apple Music copy](inflect: true)")), role: .destructive) {
                    Task { await engine.deleteCopies(dup.appleMusic) }
                }
            }
        } message: {
            Text("Deleted songs leave your library and every playlist, with their play counts and ratings. Your own files are also removed from iCloud Music Library on your other devices. This can't be undone from History.")
        }
    }

    /// Whether a copy is all Apple Music or all your own files; nil when mixed or unknown.
    static func kind(_ r: AlbumRecord) -> LocalizedStringKey? {
        guard let m = r.members, !m.isEmpty, m.allSatisfy({ $0.cloud != nil }) else { return nil }
        if m.allSatisfy(\.isAppleMusic) { return "Apple Music" }
        if m.allSatisfy({ !$0.isAppleMusic }) { return "Your files" }
        return nil
    }
}

// MARK: - History

struct HistoryView: View {
    enum Layout: String { case writes, albums }
    struct Target { var backup: Backup; var album: HistoryAlbum? }

    @EnvironmentObject var engine: Engine
    @AppStorage("historyLayout") private var layout = Layout.writes
    @State private var expanded: Set<String> = []
    @State private var restoring: Target?

    var body: some View {
        Group {
            if engine.history.isEmpty {
                ContentUnavailableView("No changes yet", systemImage: "clock", description: Text("Every write saves the old names here first."))
            } else {
                ScrollView {
                    // every album is its own row of the lazy stack, so a big write only lays out what's on screen
                    LazyVStack(spacing: 10) {
                        switch layout {
                        case .writes:
                            ForEach(engine.history) { b in
                                BackupRow(backup: b, expanded: expanded.contains(b.id), restoring: $restoring) {
                                    if expanded.remove(b.id) == nil { expanded.insert(b.id) }
                                }
                                if expanded.contains(b.id) {
                                    ForEach(engine.historyAlbums(b)) { a in
                                        HistoryAlbumRow(album: a, showDate: false, restoring: $restoring).padding(.leading, 24)
                                    }
                                }
                            }
                        case .albums:
                            ForEach(engine.history) { b in
                                ForEach(engine.historyAlbums(b)) { a in HistoryAlbumRow(album: a, showDate: true, restoring: $restoring) }
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("History")
        .toolbar {
            ToolbarItem {
                Picker("Show", selection: $layout) {
                    Text("By write").tag(Layout.writes)
                    Text("By album").tag(Layout.albums)
                }
                .pickerStyle(.segmented)
                .help("List each write as a whole, or every album on its own to restore one at a time")
            }
        }
        .confirmationDialog(restoring?.album.map { String(localized: "Put back the names \($0.title) had before this change?") }
                                ?? String(localized: "Put back the names saved before this change?"),
                            isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            let count = restoring.map { $0.album?.ids.count ?? $0.backup.before.count } ?? 0
            Button(plain(AttributedString(localized: "Restore ^[\(count) track](inflect: true)"))) {
                if let t = restoring { Task { await engine.restore(t.backup, album: t.album) } }
            }
        }
    }
}

/// One write in History: when, how much, and a way to put all of its old names back.
struct BackupRow: View {
    @EnvironmentObject var engine: Engine
    var backup: Backup
    var expanded: Bool
    @Binding var restoring: HistoryView.Target?
    var toggle: () -> Void

    var title: String {
        backup.albums.prefix(2).joined(separator: ", ") + (backup.albums.count > 2 ? " +\(backup.albums.count - 2)" : "")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            WriteStatusIcon(failed: backup.failed?.count)
            VStack(alignment: .leading, spacing: 3) {
                Text(title.isEmpty ? String(localized: "Changed names") : title).font(.headline).lineLimit(1)
                HStack(spacing: 0) {
                    Text("\(backup.date.formatted(date: .abbreviated, time: .shortened)) · ^[\(backup.albums.count) album](inflect: true) · ^[\(backup.after.count) track](inflect: true)")
                        .foregroundStyle(.secondary)
                    if let n = backup.failed?.count, n > 0 {
                        Text(verbatim: " · ").foregroundStyle(.secondary)
                        Text("^[\(n) track](inflect: true) didn't stick").foregroundStyle(.red)
                    }
                }
                .font(.caption)
            }
            Spacer(minLength: 8)
            Button(expanded ? "Hide albums" : "Show albums", action: toggle).buttonStyle(.link).font(.callout)
            Button("Restore All…") { restoring = .init(backup: backup) }.glassButton().disabled(engine.busy)
                .help("Put back the names these tracks had before this write")
        }
        .padding(14)
        .card(cornerRadius: 14, tint: WriteStatusIcon.tint(failed: backup.failed?.count))
    }
}

/// Green when every song of a write kept its new names, red when some didn't; nothing for backups from before
/// ReTag saved that.
struct WriteStatusIcon: View {
    var failed: Int?
    static func tint(failed: Int?) -> Color? { failed.map { $0 == 0 ? .green : .red } }
    var body: some View {
        if let failed {
            Image(systemName: failed == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(failed == 0 ? .green : .red).font(.title3)
                .help(failed == 0 ? Text("Every song kept its new names") : Text("^[\(failed) song](inflect: true) didn't keep the new names"))
        }
    }
}

/// One album of a write: its name changes, its songs on request, and a restore for just this album.
struct HistoryAlbumRow: View {
    @EnvironmentObject var engine: Engine
    var album: HistoryAlbum
    var showDate: Bool
    @Binding var restoring: HistoryView.Target?
    @State private var showTracks = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Sleeve(artwork: album.artwork, size: 44)
                .overlay(alignment: .bottomTrailing) {
                    WriteStatusIcon(failed: album.succeeded.map { $0 ? 0 : album.failed.count })
                        .background(Circle().fill(.black).padding(2)).offset(x: 6, y: 6)
                }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(album.title).font(.headline).lineLimit(1)
                        Text([album.artist.isEmpty ? nil : album.artist,
                              showDate ? album.backup.date.formatted(date: .abbreviated, time: .shortened) : nil,
                              String(AttributedString(localized: "^[\(album.ids.count) track](inflect: true)").characters)]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Restore…") { restoring = .init(backup: album.backup, album: album) }.glassButton().disabled(engine.busy)
                        .help("Put back the names this album's tracks had before this write")
                }
                if let reason = Set(album.failed.values).sorted().first {
                    Label(album.failed.count == album.ids.count ? reason
                          : String(localized: "\(album.failed.count) of \(album.ids.count) tracks didn't stick. \(reason)"),  // fewer than all, so always tracks
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(album.albumChanges, id: \.0) { f, before, after in
                    ChangeLine(label: f.localizedLabel, before: before, after: after, accent: album.succeeded == false ? .red : nil)
                }
                if !album.trackChanges.isEmpty {
                    if showTracks {
                        ForEach(album.trackChanges, id: \.id) { t in
                            ForEach(t.fields, id: \.0) { f, before, after in
                                ChangeLine(label: f.localizedLabel, before: before, after: after, accent: album.failed[t.id] != nil ? .red : nil)
                            }
                        }
                    }
                    Button { showTracks.toggle() } label: {
                        Text(showTracks ? "Hide track changes" : "Show changes to ^[\(album.trackChanges.count) track](inflect: true)")
                    }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
        .padding(14)
        .card(cornerRadius: 14, tint: WriteStatusIcon.tint(failed: album.succeeded.map { $0 ? 0 : album.failed.count }))
    }
}
