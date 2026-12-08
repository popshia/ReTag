import RetagCore
import SwiftUI
import UniformTypeIdentifiers

enum Pane: String, Hashable { case overview, albums, artists, splits, history }

/// Inflected text ("1 track", "2 tracks") as a plain string. Dialog titles and buttons, menu items and alerts
/// show `^[…](inflect: true)` as typed, so they get this instead of the localized key.
func plain(_ text: AttributedString) -> String { String(text.characters) }

/// What the Deck's stat chips count.
enum AlbumFilter {
    case review, written

    /// What a chip counts, shown on hover.
    var detail: String {
        switch self {
        case .review: String(localized: "Albums with new names waiting for you to write them or keep the current names")
        case .written: String(localized: "Albums whose new names were written to Music")
        }
    }

    func matches(_ r: AlbumRecord, inReview: Set<AlbumKey>) -> Bool {
        switch self {
        case .review: inReview.contains(r.key)
        case .written: r.written
        }
    }
}

/// Review's language filter: an AlbumOrigin raw value, or "" for every language. The Deck's language bar sets it.
let albumsLanguageKey = "albumsLanguage"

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
    @AppStorage(TextSize.key) private var textSize = TextSize.standard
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
        .id("\(theme)-\(textSize)")  // views read the theme's colors and the text size directly, so a change redraws them all
        .font(.app(.body))  // text without a font of its own
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .task(id: onboarded) { if onboarded && checkUpdates { await updater.checkAtLaunch() } }  // not over setup
        .sheet(item: $updater.available) { UpdateSheet(release: $0).environmentObject(updater).environmentObject(engine) }
        .alert(plain(AttributedString(localized: "^[\(engine.writeIssue ?? 0) album](inflect: true) didn't get the new names")),
               isPresented: Binding(get: { engine.writeIssue != nil }, set: { if !$0 { engine.writeIssue = nil } })) {
            Button("Show in Review") { lastPane = .albums }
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
                SidebarRow(title: "Deck", icon: "opticaldisc").tag(Pane.overview)
                Section {
                    SidebarRow(title: "Review", icon: "square.stack", count: engine.reviewCount(hiding: hiddenOrigins)).tag(Pane.albums)
                    SidebarRow(title: "Duplicate artists", icon: "person.2", count: engine.openArtistGroups.count).tag(Pane.artists)
                    SidebarRow(title: "Split albums", icon: "square.split.2x1", count: engine.splits.count).tag(Pane.splits)
                    SidebarRow(title: "History", icon: "clock.arrow.circlepath").tag(Pane.history)
                } header: {
                    Text("Library").font(.app(.subheadline).weight(.semibold))
                }
            }
            .environment(\.sidebarRowSize, TextSize.current == .small ? .medium : .large)  // taller rows for bigger text
            .navigationSplitViewColumnWidth(min: TextSize.of(180), ideal: TextSize.of(200))
        } detail: {
            Group {
                switch lastPane {
                case .overview: OverviewView(pane: pane)
                case .albums: AlbumListView()
                case .artists: ArtistsView()
                case .splits: SplitsView()
                case .history: HistoryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // as a background it runs under the title bar while the content stays below it
            // a write moves through albums every moment: the background keeps the cover it had when the write began
            .background(AmbientBackground(artwork: lastPane == .overview ? backdrop : nil))  // the cover glows on the Deck only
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
                    .font(.app(size: 44)).foregroundStyle(busy ? Color.secondary : Theme.accent)
                Text(!busy ? "Drop to fix these songs" : writing ? "ReTag is writing to Music" : "ReTag is checking songs").font(.app(.title2).bold())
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
                    Text(progress.title).font(.app(.callout).weight(.semibold))
                    Spacer(minLength: 12)
                    Text("\(progress.done) of \(progress.total) songs").font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
                }
                Text(WriteBar.detail(progress)).font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1))).tint(Theme.accent)
            }
        }
        .padding(12)
        .frame(maxWidth: 560)
        .glassPanel(cornerRadius: 14)
        .accessibilityElement(children: .combine)
    }

    static func detail(_ p: WriteProgress) -> String {
        return p.album.map { "\($0.key.album) · \($0.displayArtist)" } ?? String(localized: "Getting ready…")
    }
}

/// A sidebar row whose text follows Settings → Text size: a List's own rows keep the system's size, so the
/// title and count are set here on the Text itself.
struct SidebarRow: View {
    var title: LocalizedStringKey
    var icon: String
    var count = 0
    var body: some View {
        Label { Text(title).font(.app(.body)) } icon: { Image(systemName: icon) }
            .badge(count > 0 ? Text("\(count)").font(.app(.callout)) : nil)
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
    @AppStorage(albumsLanguageKey) private var albumsLanguage = ""
    @AppStorage(Pref.hiddenOrigins) private var hiddenOrigins = ""
    @AppStorage(Pref.jp) private var jp = true
    @AppStorage(Pref.tw) private var tw = true
    @AppStorage(Pref.en) private var en = true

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
                .font(.app(.caption).weight(.bold)).tracking(1.5).foregroundStyle(engine.busy ? Theme.accent : .secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(done)").font(.app(size: 40, weight: .bold, design: .rounded))
                    .contentTransition(.numericText())
                Text("/ \(total)").font(.app(.title3).weight(.semibold)).foregroundStyle(.secondary)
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
                Text(subtitle).font(.app(.callout)).foregroundStyle(.secondary).lineLimit(2)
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
                    Label(engine.stopping ? "Stopping…" : "Stop", systemImage: "stop.fill").font(.app(.headline)).frame(maxWidth: .infinity)
                }
                .glassButton().controlSize(.extraLarge).disabled(engine.stopping)
                .keyboardShortcut(".", modifiers: .command)
            } else {
                Button { engine.runNow() } label: {
                    Label("Run", systemImage: "play.fill").font(.app(.headline)).frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true).controlSize(.extraLarge).disabled(engine.writing)
                .keyboardShortcut("r", modifiers: .command)
                .help(ignoreCache || engine.recheck ? "Check every song in your sources again (⌘R)" : "Check songs in your sources that ReTag hasn't seen yet (⌘R)")
                if engine.recheck && !ignoreCache {
                    Label("Settings or ReTag changed: the next run checks every song again", systemImage: "arrow.triangle.2.circlepath")
                        .font(.app(.caption)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                }
                Text("Or drag songs or albums from Music onto this window")
                    .font(.app(.caption)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: .infinity)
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
            .help("Auto write writes complete albums with clear evidence; everything else waits in Review → Pending review")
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
            OptionRow(icon: "arrow.clockwise", title: "Check every song again") {
                Toggle("Check every song again", isOn: $ignoreCache).toggleStyle(.switch).labelsHidden().controlSize(.small)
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
            Image(systemName: "chevron.right").font(.app(.caption).weight(.semibold)).foregroundStyle(.tertiary)
        }
    }

    /// A chip with a count of albums: Pending review opens Review, Auto written opens History, where auto writes are marked.
    func chip(_ filter: AlbumFilter, _ label: LocalizedStringKey, tint: Color = .primary) -> some View {
        let inReview = Set(engine.review.map(\.key))
        return StatChip(value: engine.albums(hiding: hiddenOrigins).filter { filter.matches($0, inReview: inReview) }.count, label: label, tint: tint) {
            if filter == .review { albumsLanguage = "" }  // so the list shows what the chip counted
            pane = filter == .review ? .albums : .history
        }
        .help(filter == .review ? "\(filter.detail). Click to see them in Review." : "\(filter.detail). Click to see them in History.")
    }

    var stats: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                chip(.review, "Pending review", tint: .orange)
                chip(.written, "Auto written", tint: .green)
            }
            LanguageBar(albums: engine.albums(hiding: hiddenOrigins),
                        languages: [jp ? .jp : nil, tw ? .tw : nil, en ? .en : nil].compactMap { $0 }) { origin in
                albumsLanguage = origin.rawValue
                pane = .albums
            }
            .padding(.horizontal, 10).padding(.bottom, 10).padding(.top, 2)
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
/// The albums of the last checks in the languages turned on under Songs to fix, as one bar split into parts
/// with a legend below it. Clicking a language opens Albums on it.
struct LanguageBar: View {
    var albums: [AlbumRecord]
    var languages: [AlbumOrigin]
    var open: (AlbumOrigin) -> Void

    static func color(_ o: AlbumOrigin) -> Color {
        switch o {
        case .jp: Theme.jp
        case .tw: Theme.tw
        case .en: Theme.en
        case .other: .white.opacity(0.28)
        case .notFound: .white.opacity(0.12)
        }
    }

    var body: some View {
        let counts = Dictionary(grouping: albums, by: \.origin).mapValues(\.count)
        let parts = languages.compactMap { o in counts[o].map { (o, $0) } }
        let total = parts.reduce(0) { $0 + $1.1 }
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(parts, id: \.0) { o, n in
                            Self.color(o).frame(width: max(3, (geo.size.width - CGFloat(parts.count - 1) * 2) * CGFloat(n) / CGFloat(total)))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 6)
                FlowLegend(parts: parts, open: open)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Albums by language")
        }
    }
}

/// The bar's legend: one clickable entry per language, wrapping onto more lines when needed.
struct FlowLegend: View {
    var parts: [(AlbumOrigin, Int)]
    var open: (AlbumOrigin) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 4) {
            ForEach(parts, id: \.0) { o, n in
                Button { open(o) } label: {
                    HStack(spacing: 5) {
                        Circle().fill(LanguageBar.color(o)).frame(width: 7, height: 7)
                        Text(o.label).lineLimit(1)
                        Text("\(n)").foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.app(.caption))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show these albums in Review")
            }
        }
    }
}

struct StatChip: View {
    var value: Int
    var label: LocalizedStringKey
    var tint: Color = .primary
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(value)").font(.app(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(tint).contentTransition(.numericText())
                Text(label).font(.app(.caption2)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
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
    @State private var query = ""
    @State private var confirm = false
    @AppStorage(Pref.hiddenOrigins) private var hiddenOrigins = ""
    @AppStorage(albumsLanguageKey) private var language = ""
    @State private var focused: AlbumKey?  // the row the arrow keys are on
    @State private var anchor: AlbumKey?   // where a Shift-click range starts
    @State private var collapsed = Set<String>()  // artists closed to hide their albums; every artist starts open
    @FocusState private var listFocused: Bool

    /// Only albums waiting in Pending review: written ones are in History.
    var records: [AlbumRecord] {
        let hidden = AlbumOrigin.set(hiddenOrigins)
        return engine.review.filter { !hidden.contains($0.origin) }
    }
    var hiddenCount: Int { engine.review.count - records.count }
    var inReview: Set<AlbumKey> { Set(engine.review.map(\.key)) }

    var shown: [AlbumRecord] {
        let origin = AlbumOrigin(rawValue: language)
        let byFilter = records.filter { origin == nil || $0.origin == origin }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return byFilter }
        return byFilter.filter { r in
            r.key.album.localizedCaseInsensitiveContains(q) || r.displayArtist.localizedCaseInsensitiveContains(q)
                || r.changes.contains { $0.after.values.contains { $0.localizedCaseInsensitiveContains(q) } }
        }
    }
    /// The list as it stands, worked out once per redraw: the header, the rows and the action bar all read it.
    struct Visible {
        var artists: [(name: String, records: [AlbumRecord])]
        var all: [AlbumRecord], selectable: [AlbumRecord], writable: [AlbumRecord]  // writable: only what's on screen
        var tracks: Int { writable.reduce(0) { $0 + $1.changes.count } }
        var allSelected: Bool { !selectable.isEmpty && selectable.count == writable.count }
    }

    /// Albums by artist, artists by name; the albums in the order of the list.
    func visible() -> Visible {
        let byArtist = Dictionary(grouping: shown, by: \.displayArtist)
        let artists = byArtist.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, byArtist[$0]!) }
        let all = artists.flatMap(\.1), selectable = all.filter { !$0.changes.isEmpty && !$0.written }
        return Visible(artists: artists, all: all, selectable: selectable, writable: selectable.filter { selection.contains($0.key) })
    }

    /// A search shows every match, so it opens every artist.
    func isOpen(_ artist: String) -> Bool { !collapsed.contains(artist) || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let v = visible()
        VStack(spacing: 0) {
            header(v)
            if v.all.isEmpty {
                Group {
                if !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    ContentUnavailableView {
                        Label("Nothing to review", systemImage: "opticaldisc")
                    } description: {
                        Text("Changes that need a look land here after a run.")
                    } actions: {
                        Button { engine.runNow() } label: { Label("Run", systemImage: "play.fill") }
                            .glassButton(prominent: true).disabled(engine.busy)
                    }
                }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)  // keeps the filter bar at the top
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(v.artists, id: \.name) { artist, records in
                                let open = isOpen(artist), mine = records.filter { r in v.selectable.contains { $0.key == r.key } }
                                let changes = records.flatMap(\.changes)
                                ArtistRow(name: artist, covers: records.map { $0.artworkURL(size: 120) },
                                          detail: changes.isEmpty ? plain(AttributedString(localized: "^[\(records.count) album](inflect: true)"))
                                              : plain(AttributedString(localized: "^[\(records.count) album](inflect: true) · ^[\(changes.count) track](inflect: true) with new names")),
                                          changes: changes, open: open,
                                          picked: mine.isEmpty ? nil : mine.allSatisfy { selection.contains($0.key) } ? true
                                                : mine.contains { selection.contains($0.key) } ? .some(nil) : false) {
                                    let keys = Set(mine.map(\.key))
                                    if keys.isSubset(of: selection) { selection.subtract(keys) } else { selection.formUnion(keys) }
                                } onOpen: {
                                    if collapsed.remove(artist) == nil { collapsed.insert(artist) }  // at once: animated, the rows below slid under the new ones
                                }
                                if open {
                                    ForEach(records) { r in
                                        AlbumRow(record: r, failure: engine.failures[r.key], selected: Binding(
                                            get: { selection.contains(r.key) },
                                            set: { if $0 { selection.insert(r.key) } else { selection.remove(r.key) } }),
                                                 focused: listFocused && focused == r.key) { click(r, among: v.selectable) }
                                        .padding(.leading, 28)
                                        .id(r.key)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 20).padding(.top, 4)
                        .frame(maxWidth: 1000)
                        .frame(maxWidth: .infinity)
                    }
                    // ↑ and ↓ move between albums, Space selects one, Shift-click selects a range
                    .focusable()
                    .focusEffectDisabled()
                    .focused($listFocused)
                    .onKeyPress(.downArrow) { move(1, proxy) }
                    .onKeyPress(.upArrow) { move(-1, proxy) }
                    .onKeyPress(.space) {
                        guard let k = focused, v.selectable.contains(where: { $0.key == k }) else { return .ignored }
                        if selection.remove(k) == nil { selection.insert(k) }
                        anchor = k
                        return .handled
                    }
                }
            }
        }
        .navigationTitle("Review")
        .searchable(text: $query, placement: .toolbar, prompt: "Album, artist or new name")
        // the actions sit with the selection, at the bottom; the window's top only has the search field
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !v.writable.isEmpty && engine.progress == nil {
                actionBar(v).padding(.horizontal, 20).padding(.bottom, 16).padding(.top, 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: v.writable.isEmpty)
        .confirmationDialog(plain(AttributedString(localized: "Write new names to ^[\(v.tracks) track](inflect: true) in ^[\(v.writable.count) album](inflect: true)?")), isPresented: $confirm) {
            Button("Write") { let w = v.writable; selection = []; Task { await engine.write(w) } }
        } message: {
            Text("A backup is saved first. You can restore it from History.")
        }
        .onChange(of: query) { pruneSelection() }
        .onChange(of: hiddenOrigins) { pruneSelection() }
        .onChange(of: language) { pruneSelection() }
    }

    func move(_ step: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let keys = visible().artists.filter { isOpen($0.name) }.flatMap(\.records).map(\.key)
        guard !keys.isEmpty else { return .ignored }
        let i = focused.flatMap { keys.firstIndex(of: $0) }.map { min(max($0 + step, 0), keys.count - 1) } ?? 0
        focused = keys[i]
        withAnimation(.snappy) { proxy.scrollTo(keys[i]) }
        return .handled
    }

    /// A click selects or unselects one album; with Shift, every album from the last click to this one.
    func click(_ r: AlbumRecord, among selectable: [AlbumRecord]) {
        listFocused = true
        focused = r.key
        let keys = selectable.map(\.key)
        guard keys.contains(r.key) else { return }
        if NSEvent.modifierFlags.contains(.shift), let a = anchor, let from = keys.firstIndex(of: a), let to = keys.firstIndex(of: r.key) {
            selection.formUnion(keys[min(from, to)...max(from, to)])
        } else if selection.remove(r.key) == nil {
            selection.insert(r.key)
        }
        anchor = r.key
    }

    /// Only albums on screen stay selected, so Write never touches one you can't see.
    func pruneSelection() {
        let keys = Set(shown.map(\.key))
        selection = selection.filter(keys.contains)
    }

    /// Shown while albums are selected: what will be written, and the two things to do with it.
    func actionBar(_ v: Visible) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(v.writable.count) album](inflect: true) selected").font(.app(.callout).weight(.semibold))
                Text("^[\(v.tracks) track](inflect: true) will get new names").font(.app(.caption)).foregroundStyle(.secondary)
            }
            .monospacedDigit().lineLimit(1)
            Spacer(minLength: 12)
            Button { engine.dismissFromReview(v.writable); selection = [] } label: {
                Label("Keep current names", systemImage: "xmark.circle")
            }
            .glassButton().foregroundStyle(Theme.alert)  // not a second filled button next to Write
            .disabled(!v.writable.contains { inReview.contains($0.key) })
            .help("Keep the current names for the selected albums and take them out of Pending review")
            Button { confirm = true } label: {
                Label("Write ^[\(v.tracks) track](inflect: true)", systemImage: "square.and.pencil")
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

    /// Language, counts and selection, above the list so they stay put while it scrolls.
    func header(_ v: Visible) -> some View {
        HStack(spacing: 12) {
            Picker("Language", selection: $language) {
                Text("All languages").tag("")
                Divider()
                ForEach([AlbumOrigin.jp, .tw, .en, .other], id: \.self) { Text($0.label).tag($0.rawValue) }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize().tint(.primary)
            .help("Show albums in one language only")
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {  // the count gives way first in narrow windows
                Text(selection.isEmpty ? "^[\(v.all.count) album](inflect: true)" : "\(v.writable.count) of \(v.all.count) selected")
                    .font(.app(.callout)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                    .help(hiddenCount > 0 ? String(localized: "\(hiddenCount) more hidden in Settings → Advanced") : "")
                Color.clear.frame(width: 0, height: 0)
            }
            Button(v.allSelected ? "Select none" : "Select all") {
                selection = v.allSelected ? [] : Set(v.selectable.map(\.key))
            }
            .glassButton().disabled(v.selectable.isEmpty).fixedSize()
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
    var focused = false
    var onTap: () -> Void = {}

    var accent: Color? { record.region?.color }
    /// Darker than system yellow, so the badge's white text stays readable.
    static let amber = Color(red: 0.66, green: 0.46, blue: 0.0)
    var selectable: Bool { !record.changes.isEmpty && !record.written }
    var weak: Bool { !record.changes.isEmpty && !record.isConfident && record.status != .partial }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if selectable {
                Toggle("Select \(record.key.album)", isOn: $selected).labelsHidden().toggleStyle(.checkbox).padding(.top, 24)
            }
            Sleeve(artwork: record.artworkURL(size: 200), size: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(record.key.album).font(.app(.headline)).lineLimit(2)
                    Spacer(minLength: 8)
                    badges
                }
                Text(record.displayArtist).font(.app(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                // what a badge means, on screen rather than only in a tooltip
                if record.status == .partial {
                    note("Some copies couldn't be matched, so album name and album artist stay as they are", "square.dashed", .gray)
                } else if weak {
                    note("Weak evidence for the language: look before writing", "eye", .yellow)
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.app(.callout)).foregroundStyle(Theme.alert).padding(.top, 6)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !record.changes.isEmpty {
                    ChangeList(set: ChangeSet(record.changes, songCount: record.memberIDs.count, members: record.members),
                               accent: { _ in accent }).padding(.top, 8)
                }
            }
        }
        .padding(14)
        .card(tint: selected ? Theme.accent : nil)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.accent, lineWidth: 2).opacity(focused ? 1 : 0))
        .opacity(record.written ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    func note(_ text: LocalizedStringKey, _ icon: String, _ color: Color) -> some View {
        Label(text, systemImage: icon).font(.app(.caption)).foregroundStyle(color).padding(.top, 2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder var badges: some View {
        HStack(spacing: 5) {
            if let region = record.region { Badge(text: "\(region.rawValue.uppercased())", color: region.color) }
            if record.status == .partial { Badge(text: "Partial", color: .gray) }
            if weak { Badge(text: "Check", color: Self.amber) }
            if failure != nil { Badge(text: "Not written", color: .red) }
            if record.written { Badge(text: "Auto written", color: .green) }
            if record.changes.isEmpty { Text(record.status.localizedLabel).font(.app(.caption)).foregroundStyle(.secondary) }
        }
        .fixedSize()
    }
}

/// One artist in Review or in a write in History: covers, counts, the artist name change when every album has
/// the same one, and in Review a box that picks all of the artist's albums. A click shows or hides the albums.
struct ArtistRow: View {
    var name: String
    var covers: [URL?]
    var detail: String
    var changes: [TrackChange]
    var open: Bool
    /// true: every album picked, false: none, .some(nil): some; nil for no box.
    var picked: Bool?? = nil
    var onPick: () -> Void = {}
    var onOpen: () -> Void

    var body: some View {
        let renames = Set(changes.compactMap { c in c.after[.artist].map { "\(c.before[.artist] ?? "") → \($0)" } })
        HStack(spacing: 14) {
            if let picked {
                Button(action: onPick) {
                    Image(systemName: picked == true ? "checkmark.square.fill" : picked == nil ? "minus.square.fill" : "square")
                        .font(.app(size: 17)).foregroundStyle(picked == false ? .secondary : Theme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Select every album by \(name)")
            }
            ZStack(alignment: .leading) {
                ForEach(Array(covers.prefix(3).enumerated().reversed()), id: \.offset) { i, url in
                    Sleeve(artwork: url, size: 44).offset(x: CGFloat(i) * 14)
                }
            }
            .padding(.trailing, CGFloat(min(covers.count, 3) - 1) * 14)  // offsets don't take room: the covers behind do
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.app(.headline)).lineLimit(1)
                Text(detail).font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
                if renames.count == 1, let rename = renames.first {
                    Text(rename).font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.app(.caption).weight(.semibold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(open ? 90 : 0))
        }
        .padding(12)
        .card(tint: picked == true ? Theme.accent : nil)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(open ? "Hides the albums" : "Shows the albums")
    }
}

/// An album's changes as they're shown: what changes on every song alike, once, then each song's own changes.
struct ChangeSet {
    var album: [(Field, String, String)]
    var songs: [(change: TrackChange, fields: [Field], number: Int?)]

    /// `songCount`: songs on the album; an artist change on all of them that's the same everywhere counts as the album's.
    init(_ changes: [TrackChange], songCount: Int, members: [Member]?) {
        let artist = changes.compactMap { c in c.after[.artist].map { [c.before[.artist] ?? "", $0] } }
        let albumWideArtist = artist.count == songCount && artist.count > 1 && Set(artist).count == 1
        album = [Field.album, .albumArtist, .artist].compactMap { f in
            guard f != .artist || albumWideArtist,
                  let c = changes.first(where: { $0.after[f] != nil }), let after = c.after[f] else { return nil }
            return (f, c.before[f] ?? "", after)
        }
        let at = Dictionary((members ?? []).map { ($0.id, ($0.disc, $0.track)) }, uniquingKeysWith: { a, _ in a })
        songs = changes
            .map { c in (c, [Field.name, .artist].filter { c.after[$0] != nil && ($0 != .artist || !albumWideArtist) }) }
            .filter { !$0.1.isEmpty }
            .sorted { (at[$0.0.persistentID] ?? (0, 0)) < (at[$1.0.persistentID] ?? (0, 0)) }
            .map { c, f in (c, f, at[c.persistentID].flatMap { $0.1 > 0 ? $0.1 : nil }) }
    }
}

/// The album's lines, then a table of songs with the old names in one column and the new in the next, so long
/// lists scan down each column. Long albums show their first few songs until expanded.
struct ChangeList: View {
    var set: ChangeSet
    var accent: (String?) -> Color?  // by song ID; nil asks for the album lines
    @State private var expanded = false
    static let collapsed = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(set.album, id: \.0) { f, before, after in
                ChangeLine(label: f.localizedLabel, before: before, after: after, accent: accent(nil))
            }
            if !set.album.isEmpty && !set.songs.isEmpty { Divider().opacity(0.4) }
            let shown = expanded ? set.songs : Array(set.songs.prefix(Self.collapsed))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach(shown, id: \.change.persistentID) { s in
                    let c = s.change, tint = accent(c.persistentID)
                    GridRow {
                        Text(s.number.map { String(format: "%02d", $0) } ?? "–").font(.app(.caption).monospacedDigit()).foregroundStyle(.tertiary)
                            .gridColumnAlignment(.trailing)
                        if let after = c.after[.name], s.fields.contains(.name) {
                            old(c.before[.name] ?? "")
                            arrow(tint)
                            Text(after).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(c.title ?? c.before[.name] ?? String(localized: "Untitled song")).fixedSize(horizontal: false, vertical: true)
                                .gridCellColumns(3)
                        }
                    }
                    if let after = c.after[.artist], s.fields.contains(.artist) {
                        GridRow {
                            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Field.artist.localizedLabel.uppercased()).font(.app(.caption2).weight(.semibold)).tracking(1).foregroundStyle(.tertiary)
                                old(c.before[.artist] ?? "")
                            }
                            arrow(tint)
                            Text(after).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.app(.callout))
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if set.songs.count > Self.collapsed {
                Button(expanded ? "Show fewer" : "Show all \(set.songs.count) tracks") {
                    withAnimation(.snappy) { expanded.toggle() }
                }
                .buttonStyle(.plain).font(.app(.caption).weight(.medium)).foregroundStyle(.secondary)  // link blue fades on the background
            }
        }
    }
    func old(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).strikethrough(color: .secondary).fixedSize(horizontal: false, vertical: true)
    }
    func arrow(_ tint: Color?) -> some View { Image(systemName: "arrow.right").font(.app(.caption2)).foregroundStyle(tint ?? .secondary) }
}

/// One field's old and new value; wraps onto two lines when the row is too narrow.
struct ChangeLine: View {
    var label: String
    var before: String
    var after: String
    var accent: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label.uppercased()).font(.app(.caption2).weight(.semibold)).tracking(1).foregroundStyle(.tertiary)
                .frame(width: TextSize.of(92), alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { old; arrow; new }
                VStack(alignment: .leading, spacing: 2) { old; HStack(alignment: .firstTextBaseline, spacing: 6) { arrow; new } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(before) becomes \(after)")
    }
    var old: some View { Text(before).foregroundStyle(.secondary).strikethrough(color: .secondary) }
    var arrow: some View { Image(systemName: "arrow.right").font(.app(.caption2)).foregroundStyle(accent ?? .secondary) }
    var new: some View { Text(after).fontWeight(.semibold) }
}

struct Badge: View {
    var text: LocalizedStringKey
    var color: Color
    var body: some View {
        Text(text).font(.app(.caption2).weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(.white).glassCapsule(tint: color)
    }
}

// MARK: - Split albums

struct SplitsView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        let groups = engine.splits
        Group {
            if groups.isEmpty {
                ContentUnavailableView {
                    Label(engine.splitsChecked == nil ? "Find split albums" : "No split albums", systemImage: "square.split.2x1")
                } description: {
                    Text(engine.splitsChecked == nil
                         ? "Check your library for albums that Music shows more than once: the same album under names that differ, or your own files next to Apple Music copies. You choose the one to merge into."
                         : "Music shows every album in your library once.")
                } actions: {
                    checkButton(prominent: true)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        header(groups.count)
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

    func header(_ count: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(count) album](inflect: true) shown more than once").font(.app(.headline))
                if let date = engine.splitsChecked {
                    Text("Checked \(date.formatted(.relative(presentation: .named))). Pick the album to merge into on each card.")
                        .font(.app(.caption)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            checkButton(prominent: false)
        }
        .padding(.horizontal, 4)
    }

    /// Reads the whole library, so it waits for a run or write to finish.
    func checkButton(prominent: Bool) -> some View {
        Button { Task { await engine.findSplits() } } label: {
            if engine.checkingSplits {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking Library…") }
            } else {
                Label(engine.splitsChecked == nil ? "Check Library" : "Check Again", systemImage: "magnifyingglass")
            }
        }
        .glassButton(prominent: prominent).disabled(engine.busy)
        .help(engine.busy && !engine.checkingSplits ? "Wait for the current run or write to finish"
                                                    : "Read your library and find albums that Music shows more than once")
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

/// Artists whose songs carry names in more than one language: one card each, to pick the name to keep.
struct ArtistsView: View {
    @EnvironmentObject var engine: Engine
    @AppStorage(SettingsView.tabKey) private var settingsTab = "general"
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let groups = engine.openArtistGroups
        Group {
            if groups.isEmpty {
                ContentUnavailableView {
                    Label(engine.artistsChecked == nil ? "Find artists with two names" : "Every artist has one name", systemImage: "person.2")
                } description: {
                    Text(engine.artistsChecked == nil
                         ? "Check your library for artists whose songs use names in different languages, like GorDoN and 國蛋. You choose the name to keep, and later runs keep it too."
                         : "No artist in your library goes by more than one name.")
                } actions: {
                    checkButton(prominent: true)
                    if !engine.artistChoices.isEmpty {
                        Button { settingsTab = "memory"; openSettings() } label: { Label("Show Kept Names", systemImage: "brain") }
                            .glassButton(prominent: false)
                            .help("Names you kept are listed in Settings → Memory")
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        header(groups.count)
                        ForEach(groups, id: \.self) { ArtistCard(group: $0) }
                    }
                    .padding(20)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Duplicate artists")
    }

    func header(_ count: Int) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("^[\(count) artist](inflect: true) with more than one name").font(.app(.headline))
                if let date = engine.artistsChecked {
                    Text("Checked \(date.formatted(.relative(presentation: .named))). Pick the name to keep on each card.")
                        .font(.app(.caption)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            checkButton(prominent: false)
        }
        .padding(.horizontal, 4)
    }

    func checkButton(prominent: Bool) -> some View {
        Button { Task { await engine.findArtists() } } label: {
            if engine.checkingArtists {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Checking Artists…") }
            } else {
                Label(engine.artistsChecked == nil ? "Check Artists" : "Check Again", systemImage: "magnifyingglass")
            }
        }
        .glassButton(prominent: prominent).disabled(engine.busy)
        .help(engine.busy && !engine.checkingArtists ? "Wait for the current run or write to finish"
                                                     : "Read your library and look up its artists in the Apple Music catalog")
    }
}

/// One artist's names with how many songs use each. The name you keep goes on every song, and runs keep it.
struct ArtistCard: View {
    @EnvironmentObject var engine: Engine
    var group: ArtistGroup
    @State private var picked: String?

    var chosen: String? { engine.artistChoices.first { group.names.contains($0.keep) }?.keep }
    var keep: String { picked ?? chosen ?? group.names[0] }
    var toRename: Int { group.names.filter { $0 != keep }.reduce(0) { $0 + (group.songs[$1] ?? 0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.names.joined(separator: " · ")).font(.app(.headline))
                Spacer(minLength: 8)
                if let chosen { Badge(text: "Keeping \(chosen)", color: .green) }
            }
            VStack(spacing: 0) {
                ForEach(Array(group.names.enumerated()), id: \.offset) { i, name in
                    if i > 0 { Divider().padding(.leading, 36) }
                    Button { picked = name } label: {
                        HStack(spacing: 12) {
                            Image(systemName: name == keep ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(name == keep ? Theme.accent : .secondary).frame(width: 18)
                            Text(name).fontWeight(name == keep ? .semibold : .regular)
                            Spacer(minLength: 8)
                            Text(plain(AttributedString(localized: "^[\(group.songs[name] ?? 0) song](inflect: true)")))
                                .font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(name == keep ? .isSelected : [])
                }
            }
            .glassPanel(cornerRadius: 12)
            HStack(spacing: 12) {
                Text(toRename > 0 ? plain(AttributedString(localized: "^[\(toRename) song](inflect: true) will be renamed to \(keep). Later runs keep this name."))
                                  : String(localized: "Every song already uses \(keep)."))
                    .font(.app(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Keep \(keep)") { Task { await engine.keepArtist(group, keep: keep) } }
                    .glassButton(prominent: true).disabled(engine.busy || (toRename == 0 && chosen == keep))
                    .help("A backup is saved in History first")
            }
        }
        .padding(16)
        .card()
    }
}

/// One split group: the names side by side with what differs between them marked, one name to pick and a
/// preview of the album after merging. When the split is the same songs twice (your own files and Apple Music
/// copies), a strip of the album's tracks shows which songs are doubled, and it offers to delete one of the two,
/// since giving them one name would list every song twice. When the names are the same and Music still files the
/// songs as two albums, it offers to rejoin them instead.
struct SplitGroupCard: View {
    @EnvironmentObject var engine: Engine
    var group: [AlbumRecord]
    @State private var confirmDelete = false
    @State private var picked: AlbumKey?

    /// The name with the most songs, unless you picked another.
    var keep: AlbumRecord { group.first { $0.key == picked } ?? group.max { $0.memberIDs.count < $1.memberIDs.count } ?? group[0] }

    /// Same names, filed by Music as more than one album.
    var filedTwice: Bool { Set(group.map(\.key)).count == 1 }

    var body: some View {
        if filedTwice { rejoinCard } else { mergeCard }
    }

    var rejoinCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Sleeve(artwork: group[0].artworkURL(size: 200), size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Same names, filed as \(group.count) albums").font(.app(.headline))
                    Text("Every song has the same album and album artist, but Music keeps them as separate albums. Rejoin renames the album for a moment and back, so Music files the songs as one album.")
                        .font(.app(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(group.enumerated()), id: \.offset) { i, r in
                    if i > 0 { Divider().padding(.leading, 12) }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(SplitsView.visible(r.key.album))
                            Text(SplitsView.albumArtist(r)).font(.app(.caption)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(Self.trackList(r)).font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                }
            }
            .glassPanel(cornerRadius: 12)
            HStack(spacing: 12) {
                Spacer()
                separateButton
                Button("Rejoin") { Task { await engine.rejoin(group) } }
                    .glassButton(prominent: true).disabled(engine.busy)
                    .help("The names stay as they are")
            }
        }
        .padding(16)
        .card()
    }

    var separateButton: some View {
        Button("Keep Separate") { engine.keepApart(group) }
            .glassButton(prominent: false).disabled(engine.busy)
            .help("These are different albums. Check Library won't list them together again.")
    }

    /// "Tracks 2, 3, 4, 7" ("1-2, 2-5" on more than one disc): which songs Music put in this copy.
    static func trackList(_ r: AlbumRecord) -> String {
        let ms = (r.members ?? []).filter { $0.track > 0 }, discs = Set(ms.map(\.disc)).count > 1
        let nums = ms.map { discs ? "\($0.disc)-\($0.track)" : String($0.track) }
        return nums.isEmpty ? plain(AttributedString(localized: "^[\(r.memberIDs.count) track](inflect: true)"))
                            : String(localized: "Tracks \(nums.joined(separator: ", "))")
    }

    var mergeCard: some View {
        let dup = Planner.duplicates(group)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Sleeve(artwork: (group.first { $0.artwork != nil } ?? group[0]).artworkURL(size: 200), size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text(dup == nil ? "One album, \(group.count) names" : "Same songs twice").font(.app(.headline))
                    Text(dup.map { "Your library has ^[\($0.own.count) song](inflect: true) both as your own files and as Apple Music copies, so Music shows two albums. Delete one of the copies to fix it." }
                         ?? "Music shows these as separate albums because their names differ. Pick the album to merge into; the differences are marked.")
                        .font(.app(.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(group.enumerated()), id: \.element.key) { i, r in
                    if i > 0 { Divider().padding(.leading, 36) }
                    nameRow(r)
                }
            }
            .glassPanel(cornerRadius: 12)
            if let dup { TrackStrip(group: group, doubled: Set(dup.own + dup.appleMusic)) }
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("After merging").font(.app(.caption2).weight(.semibold)).tracking(1).foregroundStyle(.tertiary).textCase(.uppercase)
                    Text(verbatim: "\(SplitsView.visible(keep.key.album)) · \(SplitsView.albumArtist(keep)) · \(plain(AttributedString(localized: "^[\(group.reduce(0) { $0 + $1.memberIDs.count }) track](inflect: true)")))")
                        .font(.app(.callout)).lineLimit(2)
                    if dup != nil {
                        Label("Every doubled song would then be listed twice in one album", systemImage: "exclamationmark.triangle.fill")
                            .font(.app(.caption)).foregroundStyle(.secondary).symbolRenderingMode(.multicolor)
                    }
                }
                Spacer(minLength: 8)
                if let dup {
                    Button("Delete Copies…", role: .destructive) { confirmDelete = true }
                        .glassButton(prominent: true).tint(.red).disabled(engine.busy)
                        .help("Delete \(dup.own.count) of the doubled songs")
                }
                separateButton
                Button("Merge") { Task { await engine.merge(group, keep: keep) } }
                    .glassButton(prominent: dup == nil).disabled(engine.busy)
                    .help("Give every song the picked name. A backup is saved in History first.")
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

    func nameRow(_ r: AlbumRecord) -> some View {
        let on = r.key == keep.key
        return Button { picked = r.key } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(on ? Theme.accent : .secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.marked(r.key.album, among: group.map(\.key.album))).fontWeight(on ? .semibold : .regular)
                    Text(r.key.albumArtist.isEmpty ? AttributedString(SplitsView.albumArtist(r))
                         : AttributedString(localized: "Album artist: ") + Self.marked(r.key.albumArtist, among: group.map(\.key.albumArtist)))
                        .font(.app(.caption)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let kind = Self.kind(r) { Badge(text: kind, color: .gray) }
                Text(plain(AttributedString(localized: "^[\(r.memberIDs.count) track](inflect: true)")))
                    .font(.app(.caption)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The part of `s` that differs from the other names, on a colored block; spaces at either end made visible.
    static func marked(_ s: String, among all: [String]) -> AttributedString {
        let v = SplitsView.visible(s), others = all.map(SplitsView.visible)
        guard Set(others).count > 1 else { return AttributedString(v) }
        let chars = Array(v), rest = others.map(Array.init)
        var pre = 0
        while pre < chars.count, rest.allSatisfy({ $0.count > pre && $0[pre] == chars[pre] }) { pre += 1 }
        var suf = 0
        while suf < chars.count - pre, rest.allSatisfy({ $0.count - suf > pre && $0[$0.count - 1 - suf] == chars[chars.count - 1 - suf] }) { suf += 1 }
        var out = AttributedString(String(chars[..<pre]))
        var mid = AttributedString(String(chars[pre..<(chars.count - suf)]))
        mid.backgroundColor = Theme.mark
        mid.foregroundColor = .black
        out += mid
        out += AttributedString(String(chars[(chars.count - suf)...]))
        return out
    }

    /// Whether a copy is all Apple Music or all your own files; nil when mixed or unknown.
    static func kind(_ r: AlbumRecord) -> LocalizedStringKey? {
        guard let m = r.members, !m.isEmpty, m.allSatisfy({ $0.cloud != nil }) else { return nil }
        if m.allSatisfy(\.isAppleMusic) { return "Apple Music" }
        if m.allSatisfy({ !$0.isAppleMusic }) { return "Your files" }
        return nil
    }
}

/// The album's tracks in order, each with a dot for your own file and one for the Apple Music copy, so the
/// songs that are in the library twice stand out from the ones in only one copy.
struct TrackStrip: View {
    var group: [AlbumRecord]
    var doubled: Set<String>

    struct Slot: Hashable { var disc: Int; var track: Int; var own: Bool; var appleMusic: Bool }

    var slots: [Slot] {
        let members = group.flatMap { $0.members ?? [] }.filter { $0.track > 0 && $0.cloud != nil }
        return Dictionary(grouping: members) { [$0.disc, $0.track] }.map { k, ms in
            Slot(disc: k[0], track: k[1], own: ms.contains { !$0.isAppleMusic }, appleMusic: ms.contains(where: \.isAppleMusic))
        }.sorted { ($0.disc, $0.track) < ($1.disc, $1.track) }
    }

    var body: some View {
        let slots = slots, discs = Set(slots.map(\.disc)).count
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 30, maximum: 36), spacing: 4)], alignment: .leading, spacing: 4) {
                ForEach(slots, id: \.self) { s in
                    VStack(spacing: 3) {
                        Text(discs > 1 ? "\(s.disc)-\(s.track)" : "\(s.track)").font(.app(.caption2).monospacedDigit()).foregroundStyle(.secondary)
                        HStack(spacing: 3) { dot(s.own, Self.own); dot(s.appleMusic, Self.appleMusic) }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.white.opacity(s.own && s.appleMusic ? 0.12 : 0.04)))
                    .help(s.own && s.appleMusic ? "In the library twice" : s.own ? "Only your own file" : "Only the Apple Music copy")
                }
            }
            HStack(spacing: 14) {
                legend(Self.own, "Your files")
                legend(Self.appleMusic, "Apple Music")
                Text("^[\(slots.filter { $0.own && $0.appleMusic }.count) song](inflect: true) twice").foregroundStyle(.secondary)
            }
            .font(.app(.caption))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("^[\(slots.filter { $0.own && $0.appleMusic }.count) song](inflect: true) twice"))
    }

    // neutral against pink: apart in both hue and brightness, and never the accent the selected name uses
    static let own = Color.primary, appleMusic = Color.pink

    func dot(_ on: Bool, _ color: Color) -> some View {
        Circle().fill(on ? color : .clear).overlay(Circle().stroke(color.opacity(0.6), lineWidth: 1)).frame(width: 7, height: 7)
    }
    func legend(_ color: Color, _ label: LocalizedStringKey) -> some View {
        HStack(spacing: 5) { dot(true, color); Text(label) }
    }
}

// MARK: - History

struct HistoryView: View {
    enum Layout: String { case writes, albums }

    /// A write's albums by artist, artists by name, as on the Review page.
    static func byArtist(_ albums: [HistoryAlbum]) -> [(name: String, albums: [HistoryAlbum])] {
        let groups = Dictionary(grouping: albums, by: \.artist)
        return groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { ($0, groups[$0]!) }
    }
    struct Target { var backup: Backup; var album: HistoryAlbum? }

    @EnvironmentObject var engine: Engine
    @AppStorage("historyLayout") private var layout = Layout.writes
    @State private var expanded: Set<String> = []
    @State private var openArtists: Set<String> = []  // "<backup file>|<artist>": every artist starts closed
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
                                    ForEach(Self.byArtist(engine.historyAlbums(b)), id: \.name) { artist, albums in
                                        let id = b.id + "|" + artist, open = openArtists.contains(id)
                                        let changes = albums.flatMap(\.changes)
                                        ArtistRow(name: artist.isEmpty ? String(localized: "Unknown artist") : artist, covers: albums.map(\.artwork),
                                                  detail: plain(AttributedString(localized: "^[\(albums.count) album](inflect: true) · ^[\(changes.count) track](inflect: true) changed")),
                                                  changes: changes, open: open) {
                                            if openArtists.remove(id) == nil { openArtists.insert(id) }
                                        }
                                        .padding(.leading, 24)
                                        if open {
                                            ForEach(albums) { a in
                                                HistoryAlbumRow(album: a, showDate: false, restoring: $restoring).padding(.leading, 52)
                                            }
                                        }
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
                HStack(spacing: 8) {
                    Text(title.isEmpty ? String(localized: "Changed names") : title).font(.app(.headline)).lineLimit(1)
                    if backup.auto == true {
                        Badge(text: "Auto write", color: .green)
                            .help("Written without a review: complete albums with clear evidence for the language")
                    }
                    switch backup.kind {
                    case "merge": Badge(text: "Merged albums", color: .gray).help("Split albums given one name")
                    case "rename": Badge(text: "Artist name", color: .gray).help("An artist name chosen on Duplicate artists")
                    case "restore": Badge(text: "Restored", color: .gray).help("Names put back from an earlier write")
                    default: EmptyView()
                    }
                }
                HStack(spacing: 0) {
                    Text("\(backup.date.formatted(date: .abbreviated, time: .shortened)) · ^[\(backup.albums.count) album](inflect: true) · ^[\(backup.after.count) track](inflect: true)")
                        .foregroundStyle(.secondary)
                    if let n = backup.failed?.count, n > 0 {
                        Text(verbatim: " · ").foregroundStyle(.secondary)
                        Text("^[\(n) track](inflect: true) didn't stick").foregroundStyle(Theme.alert)
                    }
                }
                .font(.app(.caption))
            }
            Spacer(minLength: 8)
            Button(expanded ? "Hide details" : "Show details", action: toggle).glassButton()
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
                .foregroundStyle(failed == 0 ? .green : .red).font(.app(.title3))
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
                        Text(album.title).font(.app(.headline)).lineLimit(1)
                        Text([album.artist.isEmpty ? nil : album.artist,
                              showDate ? album.backup.date.formatted(date: .abbreviated, time: .shortened) : nil,
                              String(AttributedString(localized: "^[\(album.ids.count) track](inflect: true)").characters)]
                                .compactMap { $0 }.joined(separator: " · "))
                            .font(.app(.caption)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Restore…") { restoring = .init(backup: album.backup, album: album) }.glassButton().disabled(engine.busy)
                        .help("Put back the names this album's tracks had before this write")
                }
                if let reason = Set(album.failed.values).sorted().first {
                    Label(album.failed.count == album.ids.count ? reason
                          : String(localized: "\(album.failed.count) of \(album.ids.count) tracks didn't stick. \(reason)"),  // fewer than all, so always tracks
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.app(.callout)).foregroundStyle(Theme.alert).fixedSize(horizontal: false, vertical: true)
                }
                ChangeList(set: ChangeSet(album.changes, songCount: album.ids.count, members: album.members)) { id in
                    id.map { album.failed[$0] != nil ? .red : nil } ?? (album.succeeded == false ? .red : nil)
                }
            }
        }
        .padding(14)
        .card(cornerRadius: 14, tint: WriteStatusIcon.tint(failed: album.succeeded.map { $0 ? 0 : album.failed.count }))
    }
}
