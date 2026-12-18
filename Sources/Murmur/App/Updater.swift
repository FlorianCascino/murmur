import AppKit
import Foundation

/// Installs new Murmur builds in place of the old one.
///
/// A new build arrives as a zip (`Murmur-build-N.zip`) in the updates folder.
/// Murmur notices it, and on "Install" it quits, swaps the app at the install
/// location for the new one, deletes the zip and any older copies of Murmur
/// lying around (`Murmur.app`, `Murmur versie N`), and opens the new build.
@Observable @MainActor
final class Updater {
    static let shared = Updater()

    struct Available: Equatable {
        let zip: URL
        let build: Int
    }

    private(set) var available: Available?
    private(set) var oldCopies: [URL] = []
    private(set) var status = ""
    private(set) var isInstalling = false
    private var checkedZips: [String: Int] = [:]   // "path|mtime" -> build
    private var timer: Timer?

    static let bundleID = Bundle.main.bundleIdentifier ?? "local.murmur.app"

    /// The build this copy of Murmur is (CFBundleVersion, stamped by CI).
    static var currentBuild: Int {
        Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
    }

    var runningURL: URL { Bundle.main.bundleURL.standardizedFileURL }
    var installURL: URL { URL(fileURLWithPath: Prefs.installPath).standardizedFileURL }
    /// Running from somewhere other than the install location (e.g. an unzipped folder).
    var isOutsideInstallLocation: Bool {
        runningURL.path != installURL.path && !runningURL.path.contains("/AppTranslocation/")
    }

    func start() {
        check()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            Task { @MainActor in Updater.shared.check() }
        }
    }

    // MARK: Finding builds

    func check() {
        let folder = URL(fileURLWithPath: Prefs.updatesFolder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var best: Available?
        for zip in zips(in: folder) {
            guard let build = buildNumber(of: zip), build > Self.currentBuild else { continue }
            if build > (best?.build ?? 0) { best = Available(zip: zip, build: build) }
        }
        available = best
        oldCopies = findOldCopies()
        status = best.map { "Build \($0.build) is ready to install." } ?? "Murmur is up to date (build \(Self.currentBuild))."
    }

    private func zips(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return items.filter { $0.pathExtension.lowercased() == "zip" && $0.lastPathComponent.lowercased().hasPrefix("murmur") }
    }

    /// The build number from the file name (`…build-12…`), or else from the app inside.
    private func buildNumber(of zip: URL) -> Int? {
        let name = zip.deletingPathExtension().lastPathComponent
        if let r = name.range(of: #"build[-_ ]?(\d+)"#, options: [.regularExpression, .caseInsensitive]) {
            return Int(name[r].filter(\.isNumber))
        }
        let mtime = (try? zip.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        let key = "\(zip.path)|\(mtime)"
        if let known = checkedZips[key] { return known }
        guard let app = try? unpack(zip) else { return nil }
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let build = Self.info(of: app)?.build
        checkedZips[key] = build ?? 0
        return build
    }

    private static func info(of app: URL) -> (id: String, build: Int)? {
        guard let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let id = plist["CFBundleIdentifier"] as? String else { return nil }
        return (id, Int(plist["CFBundleVersion"] as? String ?? "") ?? 0)
    }

    /// Unzips into a fresh temporary folder and returns the Murmur.app inside.
    private func unpack(_ zip: URL) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
        let apps = (try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)).filter { $0.pathExtension == "app" }
        guard let app = apps.first else { throw UpdateError("The zip has no app inside.") }
        return app
    }

    /// Other copies of Murmur in the updates folder and the folder around it:
    /// loose `Murmur*.app` bundles, and folders that hold nothing but one.
    func findOldCopies() -> [URL] {
        let updates = URL(fileURLWithPath: Prefs.updatesFolder).standardizedFileURL
        let places = [updates, updates.deletingLastPathComponent()]
        let keep = Set([installURL.path, runningURL.path])
        var found: [URL] = []
        for place in places {
            let items = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for item in items {
                let url = item.standardizedFileURL
                if keep.contains(url.path) { continue }
                if url.pathExtension == "app", isMurmur(url) {
                    found.append(url)
                } else if url.lastPathComponent.lowercased().hasPrefix("murmur"), url.pathExtension.isEmpty,
                          url.path != updates.path,
                          let inner = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                            .filter({ $0.lastPathComponent != ".DS_Store" }) {
                    if inner.isEmpty {
                        found.append(url)   // left behind by an earlier update
                    } else if inner.count == 1, let only = inner.first, only.pathExtension == "app", isMurmur(only),
                              only.standardizedFileURL.path != installURL.path {
                        found.append(url)   // e.g. "Murmur versie 5/Murmur.app", also the one running now
                    }
                }
            }
        }
        let runningFolder = runningURL.deletingLastPathComponent().standardizedFileURL
        if isOutsideInstallLocation, !found.contains(runningURL), !found.contains(runningFolder) { found.append(runningURL) }
        return found
    }

    private func isMurmur(_ app: URL) -> Bool { Self.info(of: app)?.id == Self.bundleID }

    // MARK: Installing

    /// Installs the newest build, or (with no update) moves this copy to the install location.
    func install() {
        guard !isInstalling else { return }
        isInstalling = true
        status = "Preparing…"
        Task {
            do {
                let newApp: URL
                var zip: URL?
                if let available {
                    newApp = try unpack(available.zip)
                    zip = available.zip
                    guard isMurmur(newApp) else { throw UpdateError("That zip is not a Murmur build.") }
                } else {
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-update-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    newApp = dir.appendingPathComponent("Murmur.app")
                    try Self.run("/usr/bin/ditto", [runningURL.path, newApp.path])
                }
                // Every Murmur zip at or below this build goes too.
                let newBuild = Self.info(of: newApp)?.build ?? 0
                let oldZips = zips(in: URL(fileURLWithPath: Prefs.updatesFolder)).filter { (buildNumber(of: $0) ?? 0) <= newBuild }
                let remove = Array(Set((findOldCopies() + oldZips + [zip].compactMap { $0 }).map(\.path))).sorted()
                try launchSwap(newApp: newApp, remove: remove)
                status = "Restarting…"
                NSApp.terminate(nil)
            } catch {
                status = "Update failed: \(error.localizedDescription)"
                isInstalling = false
            }
        }
    }

    /// Removes old copies without installing anything.
    func removeOldCopies() {
        var failed = 0
        let runningFolder = runningURL.deletingLastPathComponent().standardizedFileURL
        for url in findOldCopies() where url != runningURL && url != runningFolder {
            do { try FileManager.default.removeItem(at: url) } catch { failed += 1 }
        }
        oldCopies = findOldCopies()
        status = failed == 0 ? "Old copies removed." : "\(failed) old copies could not be removed."
    }

    /// A small script that waits for Murmur to quit, swaps the app, cleans up and relaunches.
    private func launchSwap(newApp: URL, remove: [String]) throws {
        let script = """
        #!/bin/bash
        PID="$1"; NEW="$2"; TARGET="$3"; shift 3
        for _ in $(seq 1 150); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
        mkdir -p "$(dirname "$TARGET")"
        rm -rf "$TARGET.previous"
        [ -e "$TARGET" ] && mv "$TARGET" "$TARGET.previous"
        if ditto "$NEW" "$TARGET"; then
          rm -rf "$TARGET.previous" "$(dirname "$NEW")"
          for p in "$@"; do [ "$p" != "$TARGET" ] && rm -rf "$p"; done
          xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null
        else
          rm -rf "$TARGET"; [ -e "$TARGET.previous" ] && mv "$TARGET.previous" "$TARGET"
        fi
        open "$TARGET"
        """
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-swap-\(UUID().uuidString).sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [url.path, String(ProcessInfo.processInfo.processIdentifier), newApp.path, installURL.path] + remove
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }

    private static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError("\(tool) failed (\(p.terminationStatus)).") }
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
