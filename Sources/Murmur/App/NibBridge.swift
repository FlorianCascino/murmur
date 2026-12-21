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

    /// Set by the library window when it appears, as a fallback for opening windows when
    /// the menu route below finds nothing.
    @ObservationIgnored var openWindow: OpenWindowAction?
    @ObservationIgnored var openSettings: OpenSettingsAction?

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
        case "set":
            apply(key: info["key"] ?? "", value: info["value"] ?? "")
        case "models":
            Task { await state.refreshModels(); post(force: true) }
        case "upload":
            // An accessory app's open panel can end up behind other windows.
            NSApp.setActivationPolicy(.regular)
            UploadPicker.choose(into: state)
            if !state.pendingImports.isEmpty {
                openLibrary()
            } else if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
                NSApp.setActivationPolicy(.accessory)
            }
        case "live":
            open("live", menu: ["Live transcript"])
        case "search":
            open("search", menu: ["Search meetings"])
        case "settings":
            openSettingsWindow()
        case "quit":
            NSApp.terminate(nil)
        default:
            break
        }
        post(force: true)
    }

    /// The same choices as the menu bar panel; they are stored in Prefs, so both stay in step.
    private func apply(key: String, value: String) {
        switch key {
        case "mode":
            if let mode = RecordingMode(rawValue: value) { Prefs.recordingMode = mode }
        case "accurate":
            Prefs.defaultAccuratePass = value == "1"
        case "template":
            if let id = UUID(uuidString: value) { Prefs.defaultTemplateID = id }
        case "summaryModel":
            Prefs.summaryChoice = value
        case "audioModel":
            Prefs.transcriptionModel = value
        default:
            break
        }
    }

    private func openLibrary() {
        open("main", menu: ["Murmur Library"])
    }

    /// Opens one of Murmur's windows the way you would by hand: through its own menu
    /// (every window is listed in the Window menu). That works whether or not a SwiftUI
    /// view has handed over its `openWindow`; that action is the fallback.
    private func open(_ id: String, menu titles: [String]) {
        MurmurWindows.bringToFront {
            if !Self.performMenuItem(titles) { openWindow?(id: id) }
        } match: { $0.contains(id) }
    }

    private func openSettingsWindow() {
        MurmurWindows.bringToFront {
            if Self.performMenuItem(["Settings"]) { return }
            if let openSettings {
                openSettings()
            } else {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        } match: { $0.localizedCaseInsensitiveContains("settings") }
    }

    /// Clicks the first enabled menu item with one of these titles (ignoring case and a
    /// trailing "…").
    static func performMenuItem(_ titles: [String]) -> Bool {
        guard let menu = NSApp.mainMenu else { return false }
        return perform(in: menu, titles: Set(titles.map(menuKey)))
    }

    nonisolated static func menuKey(_ title: String) -> String {
        title.trimmingCharacters(in: CharacterSet(charactersIn: "….").union(.whitespaces)).lowercased()
    }

    private static func perform(in menu: NSMenu, titles: Set<String>) -> Bool {
        menu.update()
        for (index, item) in menu.items.enumerated() {
            if let submenu = item.submenu {
                if perform(in: submenu, titles: titles) { return true }
            } else if item.isEnabled, titles.contains(menuKey(item.title)) {
                menu.performActionForItem(at: index)
                return true
            }
        }
        return false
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
        // The panel's choices, so Nib can show the same controls.
        let mode = Prefs.recordingMode
        info["mode"] = mode.rawValue
        info["modeDetail"] = mode.detail
        info["accurate"] = Prefs.defaultAccuratePass ? "1" : "0"
        info["template"] = Prefs.defaultTemplateID.uuidString
        info["templates"] = state.templates.map { "\($0.id.uuidString)\t\(clean($0.name))" }.joined(separator: "\n")
        info["summaryModel"] = Prefs.summaryChoice
        info["audioModel"] = Prefs.transcriptionModel
        info["models"] = state.availableModels.map {
            "\(clean($0.id))\t\(clean(ModelLabel.short($0.id)))\t\($0.status == "loaded" ? "1" : "0")\t\($0.acceptsAudio ? "1" : "0")"
        }.joined(separator: "\n")
        info["recent"] = recent.map { "\($0.id.uuidString)\t\(clean($0.title))\t\(Recording.clock($0.duration))" }
            .joined(separator: "\n")
        return info
    }

    private func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}
