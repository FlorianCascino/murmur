import AppKit
import Observation
import SwiftUI

/// Lets Nib (the notch assistant) show Murmur: Murmur tells Nib what it's doing and takes
/// commands from it, as distributed notifications on this Mac. While Nib runs and
/// "Show Murmur in Nib" is on there, Murmur hides its own menu bar item.
/// Nib keeps the same names in `MurmurBridge.swift`; change both together.
@MainActor
@Observable
final class NibBridge {
    static let shared = NibBridge()

    static let nibBundleID = "com.fcascino.nib"
    static let stateName = Notification.Name("com.fcascino.murmur.state")
    static let commandName = Notification.Name("com.fcascino.murmur.command")
    static let hostedKey = "hostedInNib"

    /// Bound to the MenuBarExtra.
    var showMenuBarIcon = true

    /// Set by the library window when it first appears, so Nib can open it later.
    @ObservationIgnored var openWindow: OpenWindowAction?

    @ObservationIgnored private weak var state: AppState?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var lastSignature = ""
    @ObservationIgnored private var lastPost = Date.distantPast

    private var hosted: Bool {
        get { UserDefaults.standard.object(forKey: Self.hostedKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.hostedKey) }
    }

    private var nibIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.nibBundleID).isEmpty
    }

    func attach(_ state: AppState) {
        guard self.state == nil else { return }
        self.state = state
        updateIcon()
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Self.commandName, object: nil, queue: .main
        ) { [weak self] note in
            let info = note.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated { self?.handle(info) }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard id == Self.nibBundleID else { return }
                MainActor.assumeIsolated {
                    self?.updateIcon()
                    self?.post(force: true)
                }
            })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 0.1
    }

    private func updateIcon() {
        let show = !(hosted && nibIsRunning)
        if show != showMenuBarIcon { showMenuBarIcon = show }
    }

    private func handle(_ info: [String: String]) {
        guard let state else { return }
        switch info["action"] {
        case "start":
            if let m = info["mode"].flatMap(RecordingMode.init(rawValue:)) { Prefs.recordingMode = m }
            if !state.isRecording { Task { await state.startRecording() } }
        case "stop":
            if state.isRecording { Task { await state.stopRecording() } }
        case "library":
            openLibrary()
        case "open":
            if let id = info["id"].flatMap(UUID.init(uuidString:)) { state.selectedID = id }
            openLibrary()
        case "hosted":
            hosted = info["value"] != "0"
            updateIcon()
        default:
            break
        }
        post(force: true)
    }

    private func openLibrary() {
        MurmurWindows.bringToFront {
            openWindow?(id: "main")
        } match: { $0.contains("main") }
    }

    /// While recording: twice a second (level and live lines). Otherwise only on changes.
    private func tick() {
        guard let state, nibIsRunning else { return }
        if state.isRecording {
            post(force: true)
        } else {
            post(force: Date().timeIntervalSince(lastPost) > 30)
        }
    }

    private func post(force: Bool) {
        guard let state else { return }
        let info = message(for: state)
        let signature = info.filter { $0.key != "level" }.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "|")
        guard force || signature != lastSignature else { return }
        lastSignature = signature
        lastPost = Date()
        DistributedNotificationCenter.default().postNotificationName(
            Self.stateName, object: nil, userInfo: info, deliverImmediately: true)
    }

    private func message(for state: AppState) -> [String: String] {
        var info: [String: String] = [
            "recording": state.isRecording ? "1" : "0",
            "level": String(format: "%.2f", Double(state.liveLevel)),
            "status": state.liveStatus,
        ]
        if let start = state.recordingStart { info["start"] = String(start.timeIntervalSince1970) }
        info["live"] = state.liveLines.suffix(3)
            .map { "\(state.liveName($0.speaker)): \($0.text)" }
            .joined(separator: "\n")
        let busy = state.recordings.filter { [.transcribing, .refining, .summarizing].contains($0.status) }
        info["busy"] = busy.map { "\(clean($0.title))\t\(clean(state.progress[$0.id] ?? $0.status.rawValue.capitalized))" }
            .joined(separator: "\n")
        let recent = state.recordings
            .filter { $0.status == .ready || $0.status == .failed }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(4)
        info["recent"] = recent.map { "\($0.id.uuidString)\t\(clean($0.title))\t\(Recording.clock($0.duration))" }
            .joined(separator: "\n")
        return info
    }

    private func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}
