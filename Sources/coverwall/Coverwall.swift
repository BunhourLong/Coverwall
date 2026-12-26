import AppKit
import ArgumentParser
import CoverwallKit
import CoverwallSpotify

@main
struct Coverwall: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "coverwall",
        abstract: "Control the Coverwall album-cover screen saver.",
        subcommands: [Add.self, Use.self, SetCommand.self, Sync.self, List.self, Remove.self,
                      Install.self, Uninstall.self, Doctor.self, Reload.self, Preview.self, Settings.self, Spotify.self])

    /// Every run first drops caches past their expiry, so they aren't kept indefinitely even if nobody syncs them
    /// (Spotify's terms). Never in the way of the command itself.
    static func main() async {
        _ = try? Store().purgeExpiredCaches()
        await main(nil)
    }
}

// MARK: - Profiles

struct Add: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Add a profile: cache the covers in <folder> and remember its settings.")
    @Argument(help: "Profile name (letters, digits, '-', '_').") var name: String
    @Argument(help: ArgumentHelp("Folder of cover images (jpg, png, heic, webp, tiff) or music (mp3, m4a, flac with embedded art),",
                                 discussion: "or spotify:saved-albums, spotify:top-artists, spotify:artist <name>, spotify:playlist <link>."))
    var folder: String
    @Argument(help: "The artist name or playlist link for spotify:artist / spotify:playlist.") var detail: String?
    @OptionGroup var options: ProfileOptions
    @Flag(help: "Print the sync report as JSON.") var json = false
    @Flag(help: "Print Spotify's raw error replies.") var verbose = false

    func validate() throws {
        if detail != nil, !folder.hasPrefix("spotify:") { throw ValidationError("a second argument is only for spotify:artist and spotify:playlist") }
    }

    func run() async throws {
        var source = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath).standardizedFileURL.path
        if folder.hasPrefix("spotify:") {
            try SpotifySources.checkKind(folder)  // a typo shouldn't send anyone through a browser login first
            try await Spotify.loginIfNeeded()
            let resolved = try await SpotifySources.resolve(folder, detail, api: SpotifyAccount().api(trace: trace(verbose)))
            if let match = resolved.match { json ? warn("artist: \(match)") : print("artist: \(match)") }  // --json: stdout stays pure JSON
            source = resolved.source
        }
        var profile = Profile(source: source)
        options.apply(to: &profile, fresh: true, displays: await ProfileOptions.displays)
        try await show(name, profile, store(verbose: verbose).add(name, profile), json: json)
    }
}

struct Use: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Make a profile the one the screen saver shows.")
    @Argument var name: String

    func run() throws {
        try Store().use(name)
        print("\(name) is active — it shows the next time the screen saver starts (if not: `coverwall reload`)")
    }
}

struct SetCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "set", abstract: "Change a profile's grid, timing or transition.")
    @Argument(help: "Profile (default: the active one).") var name: String?
    @OptionGroup var options: ProfileOptions
    @Flag(help: "Print Spotify's raw error replies.") var verbose = false

    func validate() throws {
        guard options.changesSomething else {
            throw ValidationError("nothing to change — pass --grid, --columns, --interval, --transition or --tile-max")
        }
    }

    func run() async throws {
        let store = store(verbose: verbose)
        let displays = await ProfileOptions.displays
        let report = try await store.update(name) { options.apply(to: &$0, fresh: false, displays: displays) }
        let (name, profile) = try store.resolve(name, in: store.load())
        print("\(name): \(gridText(profile)), every \(profile.intervalSeconds.formatted())s, \(profile.transition), tiles ≤ \(profile.tileMaxPixels) px")
        if let report { try show(name, profile, report, json: false) }
    }
}

struct Sync: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Re-scan a profile's folder or Spotify source (new, changed and deleted covers).")
    @Argument(help: "Profile (default: the active one).") var name: String?
    @Flag(help: "Print the sync report as JSON.") var json = false
    @Flag(help: "Print Spotify's raw error replies.") var verbose = false

    func run() async throws {
        let store = store(verbose: verbose)
        let (name, profile) = try store.resolve(name, in: store.load())
        try await show(name, profile, store.sync(name), json: json)
    }
}

struct List: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List profiles; * marks the active one.")
    @Flag(help: "Print as JSON.") var json = false

    struct Entry: Encodable {
        let name: String, active: Bool, images: Int, profile: Profile
    }

    func run() throws {
        let config = try Store().load()
        let entries = config.profiles.sorted { $0.key < $1.key }
            .map { Entry(name: $0.key, active: $0.key == config.activeProfile, images: tileCount($0.key), profile: $0.value) }
        if json { return try printJSON(entries) }
        if entries.isEmpty { return print("no profiles — add one with `coverwall add <name> <folder>`") }
        for e in entries {
            print("\(e.active ? "*" : " ") \(e.name)  \(gridText(e.profile))  \(e.images) images  \(e.profile.source)")
        }
    }
}

struct Remove: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Delete a profile and its cached tiles (your folder is untouched).")
    @Argument var name: String

    func run() throws {
        let store = Store()
        let wasActive = try store.load().activeProfile == name
        try store.remove(name)
        print("removed \(name)" + (wasActive ? " — no active profile now, pick one with `coverwall use <name>`" : ""))
    }
}

struct ProfileOptions: ParsableArguments {
    @Option(help: "Columns x rows, e.g. 7x5 (default for new profiles).") var grid: Grid?
    @Option(help: "Columns only; rows fit each screen.") var columns: Int?
    @Option(help: "Seconds between swaps (1 to 86400).") var interval: Double?
    @Option(help: "flip or fade.") var transition: Transition?
    @Option(help: "2x2 hero tiles placed where they fit (0 = none); caches tiles at hero size.") var heroes: Int?
    @Option(name: .customLong("tile-max"), help: "Cached tile size in pixels (default: sharp on your best display).") var tileMax: Int?

    func validate() throws {
        if grid != nil && columns != nil { throw ValidationError("use --grid or --columns, not both") }
        if let interval, !(1...86400).contains(interval) { throw ValidationError("--interval must be 1 to 86400 seconds") }
    }

    var changesSomething: Bool { grid != nil || columns != nil || interval != nil || transition != nil || tileMax != nil || heroes != nil }

    /// New profiles and grid changes get a tile size computed from the displays unless --tile-max is given.
    @MainActor static var displays: [(points: CGSize, scale: CGFloat)] {
        NSScreen.screens.map { (points: $0.frame.size, scale: $0.backingScaleFactor) }
    }

    func apply(to profile: inout Profile, fresh: Bool, displays: [(points: CGSize, scale: CGFloat)]) {
        let newGrid = grid ?? columns.map { Grid(columns: $0, rows: nil) }
        if let newGrid { profile.grid = newGrid }
        if let interval { profile.intervalSeconds = interval }
        if let transition { profile.transition = transition }
        if let heroes { profile.heroes = heroes }
        if let tileMax {
            profile.tileMaxPixels = tileMax
        } else if fresh || newGrid != nil || heroes != nil {
            profile.tileMaxPixels = GridLayout.defaultTileMax(columns: profile.grid.columns, rows: profile.grid.rows,
                                                               heroes: profile.heroes ?? 0, displays: displays)
        }
    }
}

extension Grid: ExpressibleByArgument {
    public init?(argument: String) { self.init(parsing: argument) }
}

extension Transition: ExpressibleByArgument {}

// MARK: - System

struct Install: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Copy Coverwall.saver into ~/Library/Screen Savers and reload the screen saver host.")

    func run() throws {
        guard let saver = Bundle.main.executableURL.flatMap(Installer.bundledSaver(executable:)) else {
            throw ValidationError("no built Coverwall.saver next to this coverwall — run `brew reinstall coverwall`, or `make install` in the source folder")
        }
        try Installer.install(saver)
        try reload()
        print("installed \(Paths.installedSaver.path) — pick Coverwall in System Settings (`coverwall settings`)")
    }
}

struct Uninstall: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Remove Coverwall.saver from ~/Library/Screen Savers (profiles and cache stay).")

    func run() throws {
        Spotify.unschedule()  // else the daily job keeps firing at a binary that's about to go
        guard try Installer.uninstall() else { return print("Coverwall.saver wasn't installed — nothing to remove") }
        try reload()
        print("uninstalled — your profiles and cache stay in \(Paths.dataDir.path); delete that folder to remove them too")
    }
}

struct Doctor: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check the install, data dir, config and caches.")
    @Flag(help: "Print as JSON.") var json = false

    struct Check: Encodable {
        let name: String, ok: Bool, detail: String
    }

    func run() throws {
        var checks: [Check] = []
        func check(_ name: String, _ ok: Bool, _ detail: String) { checks.append(Check(name: name, ok: ok, detail: detail)) }
        let fm = FileManager.default

        let os = ProcessInfo.processInfo.operatingSystemVersion
        check("macOS", ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 14, minorVersion: 6, patchVersion: 0)),
              "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion) (needs 14.6 or later)")
        let saver = Paths.installedSaver
        let installed = fm.fileExists(atPath: saver.path)
        check("saver installed", installed, installed ? saver.path : "not in ~/Library/Screen Savers — run `coverwall install`")
        let dir = Paths.dataDir
        let writable = (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil && fm.isWritableFile(atPath: dir.path)
        check("data dir writable", writable, dir.path)
        do {
            let config = try Store().load()
            check("config", config.active != nil,
                  config.activeProfile.map { "active profile: \($0)" } ?? "no active profile — run `coverwall add <name> <folder>` or `coverwall use <name>`")
            for (name, profile) in config.profiles.sorted(by: { $0.key < $1.key }) {
                var isFolder: ObjCBool = false
                let source = !profile.source.hasPrefix("/") || fm.fileExists(atPath: profile.source, isDirectory: &isFolder) && isFolder.boolValue
                let tiles = tileCount(name)
                let manifest = try? JSONDecoder().decode(CacheManifest.self, from: Data(contentsOf: Paths.manifest(name)))
                let when = { (seconds: Double) in Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .shortened) }
                check("profile \(name)", source && tiles > 0,
                      "\(tiles) tiles" + (source ? "" : ", folder missing: \(profile.source)") + (tiles > 0 ? "" : " — run `coverwall sync \(name)`")
                        + (manifest?.syncedAt.map { ", last sync \(when($0))" } ?? "") + (manifest?.expiresAt.map { ", covers expire \(when($0))" } ?? ""))
            }
            // Offline: what's stored and scheduled; `coverwall spotify status` checks the login live.
            let account = SpotifyAccount(), clientID = (try? account.clientID()) ?? nil
            let spotifyProfiles = config.profiles.values.contains { SpotifySource.Kind(source: $0.source) != nil }
            if clientID == nil, !spotifyProfiles {
                check("spotify", true, "not set up (optional)")
            } else {
                check("spotify client ID", clientID != nil, clientID != nil ? "set" : "not set — run `coverwall spotify setup`")
                let loggedIn = (try? account.isLoggedIn()) ?? false
                // Logged out with no Spotify profile is a choice, not a fault.
                check("spotify login", loggedIn || !spotifyProfiles, loggedIn ? "yes — `coverwall spotify status` checks it live" : "no — run `coverwall spotify login`")
                let scheduled = (try? shell("/bin/launchctl", "print", "gui/\(getuid())/\(LaunchAgent.label)"))?.status == 0
                check("spotify daily sync", true, scheduled ? "on — log: \(Paths.syncLog.path)" : "off — `coverwall spotify schedule on` keeps covers from expiring")
            }
        } catch {
            check("config", false, "\(error)")
        }
        let hosts = try shell("/usr/bin/pgrep", "-x", "legacyScreenSaver").output.split(separator: "\n").count
        check("legacyScreenSaver processes", hosts <= 1, "\(hosts) running" + (hosts > 1 ? " — run `coverwall reload`" : ""))

        if json {
            try printJSON(checks)
        } else {
            for c in checks { print("\(c.ok ? "✓" : "✗") \(c.name): \(c.detail)") }
        }
        if checks.contains(where: { !$0.ok }) { throw ExitCode.failure }
    }
}

struct Reload: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Quit the screen saver host so macOS loads the newest bundle next time.")

    func run() throws {
        print(try reload() ? "reloaded — macOS restarts the screen saver host when it's next needed" : "legacyScreenSaver wasn't running — nothing to reload")
    }
}

struct Preview: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Start the screen saver now.")

    func run() throws {
        guard try shell("/usr/bin/open", "-a", "ScreenSaverEngine").status == 0 else {
            throw ValidationError("couldn't start ScreenSaverEngine — try System Settings → Screen Saver → Preview")
        }
    }
}

struct Settings: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Open the screen saver settings (Wallpaper on macOS 26+, Screen Saver before).")

    func run() throws {
        // macOS 26 folded the Screen Saver pane into Wallpaper; the old id opens General there.
        let tahoe = ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 26, minorVersion: 0, patchVersion: 0))
        let pane = tahoe ? "com.apple.Wallpaper-Settings.extension" : "com.apple.ScreenSaver-Settings.extension"
        guard try shell("/usr/bin/open", "x-apple.systempreferences:\(pane)").status == 0 else {
            throw ValidationError("couldn't open System Settings — open it by hand: \(tahoe ? "Wallpaper → Screen Saver" : "Screen Saver"), then pick Coverwall")
        }
    }
}

// MARK: - Helpers

/// The CLI's store: folders plus Spotify sources (Kit itself has no networking).
func store(verbose: Bool = false) -> Store { Store(source: SpotifySources.factory(trace: trace(verbose))) }

func trace(_ verbose: Bool) -> SpotifyAPI.Trace? { verbose ? { @Sendable in warn($0) } : nil }

/// `add`/`sync` output, e.g. `mac: 100 images (3 skipped, 2 duplicates) → 7x5 grid, 35 visible`.
func show(_ name: String, _ profile: Profile, _ report: SyncReport, json: Bool) throws {
    if json { return try printJSON(report) }
    let notes = [report.skipped.isEmpty ? nil : "\(report.skipped.count) skipped",
                 report.duplicates == 0 ? nil : "\(report.duplicates) duplicates"].compactMap { $0 }
    let visible = profile.grid.rows.map { rows in
        "\(gridText(profile)) grid, \(Slot.layout(columns: profile.grid.columns, rows: rows, heroes: profile.heroes ?? 0, seed: 0).count) visible"
    } ?? "\(gridText(profile)), rows fit each screen"
    print("\(name): \(report.images) images" + (notes.isEmpty ? "" : " (\(notes.joined(separator: ", ")))") + " → \(visible)")
    for path in report.skipped { warn("  skipped (unreadable or not an image): \(path)") }
    if report.images == 0 { warn("  no covers found — supported: jpg, jpeg, png, heic, webp, tiff, and mp3/m4a/flac with embedded art") }
}

func gridText(_ profile: Profile) -> String {
    let grid = profile.grid
    return (grid.rows.map { "\(grid.columns)x\($0)" } ?? "\(grid.columns) columns") + (profile.heroes.map { $0 > 0 ? " + \($0) heroes" : "" } ?? "")
}

func tileCount(_ name: String) -> Int { (try? FileManager.default.contentsOfDirectory(atPath: Paths.tiles(name).path).count) ?? 0 }

func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

func warn(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

/// Quits the screen saver host so macOS loads the newest bundle; false if it wasn't running.
@discardableResult func reload() throws -> Bool { try shell("/usr/bin/killall", "legacyScreenSaver").status == 0 }

/// Runs a system tool; output is stdout only.
func shell(_ tool: String, _ arguments: String...) throws -> (status: Int32, output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, output)
}
