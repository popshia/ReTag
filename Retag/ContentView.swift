import RetagCore
import SwiftUI

enum Pane: Hashable { case overview, review, results, splits, history }

struct ContentView: View {
    @EnvironmentObject var engine: Engine
    @State private var pane: Pane? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Label("Deck", systemImage: "opticaldisc").tag(Pane.overview)
                Section("Library") {
                    Label("Review", systemImage: "checklist").badge(engine.review.count).tag(Pane.review)
                    Label("Last run", systemImage: "list.bullet.rectangle").tag(Pane.results)
                    Label("Split albums", systemImage: "square.split.2x1").badge(Planner.splitAlbums(engine.results).count).tag(Pane.splits)
                    Label("History", systemImage: "clock.arrow.circlepath").tag(Pane.history)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            Group {
                switch pane ?? .overview {
                case .overview: OverviewView()
                case .review: AlbumListView(title: "Review", records: engine.review, reviewMode: true)
                case .results: AlbumListView(title: "Last run", records: engine.results, reviewMode: false)
                case .splits: SplitsView()
                case .history: HistoryView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // as a background it runs under the title bar while the content stays below it
            .background(AmbientBackground(artwork: (engine.current ?? engine.results.last(where: { $0.artwork != nil }))?.artworkURL(size: 300)))
            .transparentToolbar()
        }
        .tint(Theme.accent)
        .preferredColorScheme(.dark)
        .alert("Something went wrong", isPresented: Binding(get: { engine.error != nil }, set: { if !$0 { engine.error = nil } })) {
            Button("OK") { engine.error = nil }
        } message: {
            Text(engine.error ?? "")
        }
    }
}

// MARK: - Deck (overview)

struct OverviewView: View {
    @EnvironmentObject var engine: Engine
    @AppStorage(Pref.autoWrite) private var autoWrite = false
    @State private var limit = 0  // 0 = all albums

    var shown: AlbumRecord? { engine.current ?? engine.results.last(where: { $0.artwork != nil }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .center, spacing: 36) {
                    Turntable(artwork: shown?.artworkURL(size: 600), playing: engine.running, size: 290)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(engine.running ? "NOW CHECKING" : "READY")
                            .font(.caption.weight(.bold)).tracking(2).foregroundStyle(Theme.accent)
                        Text(engine.running ? (engine.current?.key.album ?? "Reading your library…") : "Every song, in its own words")
                            .font(.system(size: 28, weight: .bold, design: .rounded)).lineLimit(2)
                            .contentTransition(.opacity)
                        Text(engine.running ? (engine.current?.displayArtist ?? engine.phase)
                                            : "Japanese and Taiwanese songs get their titles, artists and albums back in their own language.")
                            .foregroundStyle(.secondary).lineLimit(2)
                        if engine.running { progress }
                        controls.padding(.top, 6)
                        Toggle("Write confident changes automatically", isOn: $autoWrite)
                            .toggleStyle(.switch).controlSize(.small)
                            .help("Complete albums with clear evidence are written; everything else goes to Review")
                    }
                    .frame(maxWidth: 460, alignment: .leading)
                }
                .frame(maxWidth: .infinity)

                HStack(spacing: 12) {
                    Stat(label: "Checked", value: engine.results.count, icon: "opticaldisc")
                    Stat(label: "Japanese", value: engine.results.filter { $0.region == .jp && !$0.changes.isEmpty }.count, icon: "character.ja", tint: Theme.jp)
                    Stat(label: "Taiwanese", value: engine.results.filter { $0.region == .tw && !$0.changes.isEmpty }.count, icon: "character.zh", tint: Theme.tw)
                    Stat(label: "Written", value: engine.results.filter(\.written).count, icon: "checkmark.seal", tint: .green)
                    Stat(label: "To review", value: engine.review.count, icon: "eye", tint: .orange)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Label(engine.sources.isEmpty ? "No playlists chosen. Pick some in Settings." :
                            engine.sources.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "  ·  "),
                          systemImage: "music.note.list")
                    if let last = engine.lastRun {
                        Label("Last run \(last.formatted(.relative(presentation: .named))) · \(engine.lastSummary)", systemImage: "clock")
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel()
                Spacer(minLength: 0)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .navigationTitle("Deck")
    }

    var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.12))
                    Capsule().fill(Theme.accent)
                        .frame(width: geo.size.width * CGFloat(engine.done) / CGFloat(max(engine.total, 1)))
                        .animation(.easeOut, value: engine.done)
                }
            }
            .frame(height: 6)
            Text(progressText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    @ViewBuilder var controls: some View {
        HStack(spacing: 10) {
            if engine.running {
                Button { engine.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                    .glassButton().controlSize(.large).disabled(engine.stopping)
            } else {
                Button { engine.start(.newOnly, limit: limit == 0 ? nil : limit) } label: { Label("Check new songs", systemImage: "play.fill") }
                    .glassButton(prominent: true).controlSize(.large)
                    .help("Only albums with songs Retag has not looked at yet")
                Button { engine.start(.full, limit: limit == 0 ? nil : limit) } label: { Label("Full run", systemImage: "arrow.clockwise") }
                    .glassButton().controlSize(.large)
                    .help("Look at every album in your sources again")
                Menu {
                    Picker("Albums per run", selection: $limit) {
                        Text("All albums").tag(0)
                        ForEach([10, 50, 100, 500], id: \.self) { Text("First \($0) albums").tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(limit == 0 ? "All albums" : "\(limit) albums", systemImage: "square.stack")
                }
                .glassButton().controlSize(.large)
                .help("How many albums the next run checks. Smaller runs are handy for trying things out.")
            }
        }
        .fixedSize()
    }

    var progressText: String {
        guard let started = engine.startedAt, engine.done > 0 else { return "\(engine.done) of \(engine.total) albums" }
        let left = Date().timeIntervalSince(started) / Double(engine.done) * Double(engine.total - engine.done)
        let f = DateComponentsFormatter(); f.unitsStyle = .abbreviated; f.allowedUnits = [.hour, .minute]
        return "\(engine.done) of \(engine.total) albums · about \(f.string(from: max(left, 60)) ?? "") left"
    }
}

struct Stat: View {
    var label: String
    var value: Int
    var icon: String
    var tint: Color? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(.callout).foregroundStyle(tint ?? .secondary)
            Text("\(value)").font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassPanel(cornerRadius: 14, tint: tint)
    }
}

// MARK: - Album list (review sheet)

struct AlbumListView: View {
    @EnvironmentObject var engine: Engine
    var title: String
    var records: [AlbumRecord]
    var reviewMode: Bool
    @State private var selection = Set<AlbumKey>()
    @State private var filter = "changes"
    @State private var confirm = false

    var shown: [AlbumRecord] {
        switch filter {
        case "changes": records.filter { !$0.changes.isEmpty }
        case "partial": records.filter { $0.status == .partial }
        case "fine": records.filter { $0.status == .noChange || $0.status == .notJPTW }
        case "notfound": records.filter { $0.status == .notFound }
        default: records
        }
    }
    var writable: [AlbumRecord] { records.filter { selection.contains($0.key) && !$0.changes.isEmpty && !$0.written } }
    var trackCount: Int { writable.reduce(0) { $0 + $1.changes.count } }

    var body: some View {
        VStack(spacing: 0) {
            if !reviewMode {
                Picker("Show", selection: $filter) {
                    Text("Changes").tag("changes"); Text("Partial").tag("partial")
                    Text("Already fine").tag("fine"); Text("Not found").tag("notfound"); Text("All").tag("all")
                }
                .pickerStyle(.segmented).labelsHidden().padding([.horizontal, .top], 20).padding(.bottom, 8)
            }
            if shown.isEmpty {
                ContentUnavailableView(reviewMode ? "Nothing to review" : "No albums", systemImage: "opticaldisc",
                                       description: Text(reviewMode ? "Changes that need a look land here after a run." : "Start a run from the Deck."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(shown) { r in
                            AlbumRow(record: r, selected: Binding(
                                get: { selection.contains(r.key) },
                                set: { if $0 { selection.insert(r.key) } else { selection.remove(r.key) } }))
                        }
                    }
                    .padding(20)
                }
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItemGroup {
                Button("Select all") { selection = Set(shown.filter { !$0.changes.isEmpty && !$0.written }.map(\.key)) }
                Button("Select none") { selection = [] }
                if reviewMode {
                    Button("Dismiss") { engine.dismissFromReview(records.filter { selection.contains($0.key) }); selection = [] }
                        .disabled(selection.isEmpty).help("Keep the current names and remove from Review")
                }
                Button { confirm = true } label: { Label("Write \(trackCount) tracks", systemImage: "square.and.pencil") }
                    .glassButton(prominent: true).disabled(writable.isEmpty || engine.running)
            }
        }
        .confirmationDialog("Write new names to \(trackCount) tracks in \(writable.count) albums?", isPresented: $confirm) {
            Button("Write") { let w = writable; selection = []; Task { await engine.write(w) } }
        } message: {
            Text("A backup is saved first. You can restore it from History.")
        }
    }
}

struct AlbumRow: View {
    var record: AlbumRecord
    @Binding var selected: Bool

    var accent: Color? { record.region == .jp ? Theme.jp : record.region == .tw ? Theme.tw : nil }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if !record.changes.isEmpty && !record.written {
                Toggle("Select \(record.key.album)", isOn: $selected).labelsHidden().toggleStyle(.checkbox).padding(.top, 24)
            }
            Sleeve(artwork: record.artworkURL(size: 200), size: 64)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(record.key.album).font(.headline)
                    Spacer()
                    badges
                }
                Text(record.displayArtist).font(.subheadline).foregroundStyle(.secondary)
                if !record.changes.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(record.changes.enumerated()), id: \.offset) { i, c in
                            if i > 0 { Divider().opacity(0.4).padding(.vertical, 2) }
                            ForEach(Field.allCases.filter { c.after[$0] != nil }, id: \.self) { f in
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(f.label.uppercased()).font(.caption2.weight(.semibold)).tracking(1).foregroundStyle(.tertiary)
                                        .frame(width: 96, alignment: .leading)
                                    Text(c.before[f] ?? "").foregroundStyle(.secondary).strikethrough(color: .secondary)
                                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(accent ?? .secondary)
                                    Text(c.after[f] ?? "").fontWeight(.semibold)
                                }
                            }
                        }
                    }
                    .padding(.top, 6)
                }
            }
        }
        .padding(14)
        .card(tint: selected ? Theme.accent : nil)
        .opacity(record.written ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if !record.changes.isEmpty && !record.written { selected.toggle() } }
    }

    @ViewBuilder var badges: some View {
        HStack(spacing: 5) {
            if let region = record.region { Badge(text: region.rawValue.uppercased(), color: region == .jp ? Theme.jp : Theme.tw) }
            if record.status == .partial { Badge(text: "Partial", color: .orange).help("Some copies could not be matched, so album name and album artist stay as they are") }
            if !record.changes.isEmpty && !record.isConfident && record.status != .partial {
                Badge(text: "Check", color: .yellow).help("Weak evidence for the language; look before writing")
            }
            if record.written { Badge(text: "Written", color: .green) }
            if record.changes.isEmpty { Text(record.status.label).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

struct Badge: View {
    var text: String
    var color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(.white).glassCapsule(tint: color)
    }
}

// MARK: - Split albums

struct SplitsView: View {
    @EnvironmentObject var engine: Engine
    var body: some View {
        let groups = Planner.splitAlbums(engine.results)
        Group {
            if groups.isEmpty {
                ContentUnavailableView("No split albums found", systemImage: "square.split.2x1",
                                       description: Text("Albums that Music shows twice under different names appear here after a run. Turn on “Whole library” in Settings to check everything."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(groups, id: \.first!.key) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                Text("One album, \(group.count) names").font(.headline)
                                ForEach(group) { r in
                                    HStack(spacing: 12) {
                                        Sleeve(artwork: r.artworkURL(size: 120), size: 40)
                                        VStack(alignment: .leading) {
                                            Text(r.key.album)
                                            Text("\(r.displayArtist) · \(r.memberIDs.count) tracks").font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Use this name for all") { Task { await engine.merge(group, keep: r) } }
                                            .glassButton().disabled(engine.running)
                                    }
                                }
                            }
                            .padding(16)
                            .card()
                        }
                    }
                    .padding(20)
                }
            }
        }
        .navigationTitle("Split albums")
    }
}

// MARK: - History

struct HistoryView: View {
    @EnvironmentObject var engine: Engine
    @State private var restoring: Backup?

    var body: some View {
        Group {
            if engine.history.isEmpty {
                ContentUnavailableView("No changes yet", systemImage: "clock", description: Text("Every write saves the old names here first."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(engine.history) { b in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(b.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                                    Text("\(b.after.count) tracks · \(b.albums.prefix(3).joined(separator: ", "))\(b.albums.count > 3 ? " +\(b.albums.count - 3)" : "")")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button("Restore…") { restoring = b }.glassButton().disabled(engine.running)
                            }
                            .padding(14)
                            .card(cornerRadius: 14)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .navigationTitle("History")
        .confirmationDialog("Put back the names saved before this change?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button("Restore \(restoring?.before.count ?? 0) tracks") { if let b = restoring { Task { await engine.restore(b) } } }
        }
    }
}
