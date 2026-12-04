import AppKit
import SwiftUI

/// Checks GitHub for a newer release and installs its dmg in place of the running app.
/// Reads the public releases Atom feed rather than the REST API, which allows only 60 anonymous calls an hour per IP.
@MainActor
final class Updater: ObservableObject {
    nonisolated static let repo = "popshia/ReTag"
    static let skipKey = "skippedVersion"
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    struct Release: Identifiable {
        var version: String
        var notes: AttributedString
        var id: String { version }
        var page: URL { URL(string: "https://github.com/\(Updater.repo)/releases/tag/v\(version)")! }
        var dmg: URL { URL(string: "https://github.com/\(Updater.repo)/releases/download/v\(version)/ReTag-\(version).dmg")! }
    }

    @Published var available: Release?  // presents the update sheet
    @Published var status: String?      // last check's result, for Settings
    @Published var checking = false
    @Published var installing: String?  // progress text while updating
    private var checkedAtLaunch = false

    /// Once per launch, not every time the main window reopens.
    func checkAtLaunch() async {
        guard !checkedAtLaunch else { return }
        checkedAtLaunch = true
        await check(userInitiated: false)
    }

    /// At launch a skipped version stays quiet and errors are silent; a check from Settings always reports.
    func check(userInitiated: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        do {
            let (data, _) = try await URLSession.shared.data(from: URL(string: "https://github.com/\(Self.repo)/releases.atom")!)
            guard let latest = LatestEntry.parse(data) else { status = String(localized: "No releases found."); return }
            let newer = Self.current.compare(latest.version, options: .numeric) == .orderedAscending
            if !newer {
                status = String(localized: "ReTag \(Self.current) is the latest version.")
            } else if userInitiated || UserDefaults.standard.string(forKey: Self.skipKey) != latest.version {
                status = String(localized: "ReTag \(latest.version) is available.")
                available = Release(version: latest.version, notes: Self.render(latest.html))
            }
        } catch {
            status = String(localized: "Couldn't check for updates: \(error.localizedDescription)")
        }
    }

    func skip(_ r: Release) {
        UserDefaults.standard.set(r.version, forKey: Self.skipKey)
        available = nil
    }

    /// Downloads and mounts the dmg, stages the new app, then quits; a helper swaps it in and reopens it.
    func install(_ r: Release) async {
        let app = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            NSWorkspace.shared.open(r.page)  // can't replace it ourselves: let the user download it
            return
        }
        do {
            installing = String(localized: "Downloading ReTag \(r.version)…")
            let (file, response) = try await URLSession.shared.download(from: r.dmg)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError(String(localized: "The download for \(r.version) isn't there.")) }
            installing = String(localized: "Installing…")
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("RetagUpdate-\(UUID().uuidString)")
            let mount = work.appendingPathComponent("mount"), staged = work.appendingPathComponent("ReTag.app")
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            try await run("/usr/bin/hdiutil", "attach", file.path, "-nobrowse", "-readonly", "-mountpoint", mount.path)
            defer { Task { try? await run("/usr/bin/hdiutil", "detach", mount.path, "-quiet") } }
            try await run("/usr/bin/ditto", mount.appendingPathComponent("ReTag.app").path, staged.path)
            let version = Bundle(url: staged)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            guard version == r.version else { throw UpdateError(String(localized: "The downloaded app is version \(version ?? "?"), not \(r.version).")) }
            try? await run("/usr/bin/hdiutil", "detach", mount.path, "-quiet")

            // waits for this process to quit, swaps the bundle, reopens it
            let swap = Process()
            swap.executableURL = URL(fileURLWithPath: "/bin/sh")
            // installed under the new name, so an older Retag.app becomes ReTag.app
            let target = app.deletingLastPathComponent().appendingPathComponent("ReTag.app")
            swap.arguments = ["-c", #"while kill -0 "$0" 2>/dev/null; do sleep 0.2; done; rm -rf "$1" && mv "$2" "$3" && open "$3""#,
                              "\(ProcessInfo.processInfo.processIdentifier)", app.path, staged.path, target.path]
            try swap.run()
            available = nil  // AppKit won't quit while the sheet is up
            try? await Task.sleep(for: .milliseconds(400))
            NSApp.terminate(nil)
        } catch {
            installing = nil
            status = String(localized: "Update failed: \(error.localizedDescription)")
            available = nil
        }
    }

    private func run(_ tool: String, _ args: String...) async throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        await withCheckedContinuation { c in DispatchQueue.global().async { p.waitUntilExit(); c.resume() } }
        guard p.terminationStatus == 0 else { throw UpdateError(String(localized: "\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus)).")) }
    }

    /// GitHub's release notes come as HTML; this keeps their bold, links and lists.
    static func render(_ html: String) -> AttributedString {
        let css = "body { font: 13px -apple-system; color: #E6E6EA } a { color: #FF8A6B } tt, code { font-family: -apple-system } h1, h2, h3 { font-size: 14px; margin: 0 0 4px }"
        let styled = "<style>\(css)</style>\(html)"
        guard let ns = try? NSAttributedString(data: Data(styled.utf8), options: [.documentType: NSAttributedString.DocumentType.html,
                                                                                .characterEncoding: String.Encoding.utf8.rawValue],
                                               documentAttributes: nil),
              let s = try? AttributedString(ns, including: \.appKit) else { return AttributedString(html) }
        return s
    }
}

struct UpdateError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// The newest <entry> of a GitHub releases Atom feed: its tag's version and its notes.
private final class LatestEntry: NSObject, XMLParserDelegate {
    var version: String?, html = ""
    private var inEntry = false, inContent = false

    static func parse(_ data: Data) -> (version: String, html: String)? {
        let entry = LatestEntry()
        let parser = XMLParser(data: data)
        parser.delegate = entry
        parser.parse()
        return entry.version.map { ($0, entry.html) }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        if name == "entry" { inEntry = true }
        if inEntry, name == "link", let href = attributes["href"], let r = href.range(of: "/releases/tag/v") {
            version = String(href[r.upperBound...])
        }
        if inEntry, name == "content" { inContent = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inContent { html += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "content" { inContent = false }
        if name == "entry" { parser.abortParsing() }  // only the newest release matters
    }
}

/// Shown when a newer release is out: its notes, and the choice to update, wait, or skip that version.
struct UpdateSheet: View {
    @EnvironmentObject var updater: Updater
    @EnvironmentObject var engine: Engine
    var release: Updater.Release

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ReTag \(release.version) is available").font(.title3.bold())
                    Text("You have \(Updater.current). Your settings and review list are kept.").foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text(release.notes).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .frame(minHeight: 140, maxHeight: 280)
            .card(cornerRadius: 10)
            if let installing = updater.installing {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(installing).foregroundStyle(.secondary) }
            } else if engine.busy {
                Text(engine.running ? "Stop the current run to update." : "Wait for the write to Music to finish to update.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Skip This Version") { updater.skip(release) }
                Spacer()
                Button("Later") { updater.available = nil }.keyboardShortcut(.cancelAction)
                Button("Update") { Task { await updater.install(release) } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(engine.busy || updater.installing != nil)
            }
            .disabled(updater.installing != nil)
        }
        .padding(20)
        .frame(width: 460)
    }
}
