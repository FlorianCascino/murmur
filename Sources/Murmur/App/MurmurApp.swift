import SwiftUI

@main
struct MurmurApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state: AppState

    init() {
        let state = AppState()
        _state = State(initialValue: state)
        NibBridge.shared.attach(state)
    }

    var body: some Scene {
        // Hidden while Nib shows Murmur at the notch (see NibBridge).
        MenuBarExtra(isInserted: Binding(get: { NibBridge.shared.showMenuBarIcon },
                                         set: { NibBridge.shared.showMenuBarIcon = $0 })) {
            MenuBarView().environment(state)
        } label: {
            Image(systemName: state.isRecording ? "record.circle.fill" : "waveform")
                .symbolRenderingMode(state.isRecording ? .multicolor : .monochrome)
        }
        .menuBarExtraStyle(.window)

        Window("Murmur Library", id: "main") {
            MainView()
                .environment(state)
                .tint(Theme.accent)
                .frame(minWidth: 1000, minHeight: 600)
                .task { await state.refreshModels() }
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button(state.isRecording ? "Stop Recording" : "New Recording") {
                    Task { state.isRecording ? await state.stopRecording() : await state.startRecording() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                Button("New Folder") { state.createFolder() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                OpenWindowButton(title: "Live Transcript", id: "live")
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                OpenWindowButton(title: "Search Meetings", id: "search")
                    .keyboardShortcut("f", modifiers: [.command, .shift])
            }
        }

        Window("Live transcript", id: "live") {
            LiveWindowView().environment(state)
        }
        .defaultSize(width: 420, height: 560)
        .windowResizability(.contentMinSize)

        Window("Search meetings", id: "search") {
            SearchView().environment(state)
        }
        .defaultSize(width: 680, height: 560)

        Settings {
            SettingsView().environment(state).tint(Theme.accent)
        }
    }
}

/// Murmur is a menu bar app: no Dock icon unless the library window is open.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(Prefs.openLibraryAtLaunch ? .regular : .accessory)
        Task { @MainActor in Updater.shared.start() }
        if !Prefs.openLibraryAtLaunch {
            // SwiftUI opens the library window at launch; close it so only the menu bar item remains.
            DispatchQueue.main.async {
                for w in NSApp.windows where w.identifier?.rawValue.contains("main") == true { w.close() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let isAppWindow: (NSWindow) -> Bool = { win in
                let id = win.identifier?.rawValue ?? ""
                return id.contains("main") || id.contains("live") || id.contains("search")
                    || id.localizedCaseInsensitiveContains("settings")
            }
            guard let w = note.object as? NSWindow, isAppWindow(w) else { return }
            DispatchQueue.main.async {
                let otherOpen = NSApp.windows.contains { $0 !== w && $0.isVisible && isAppWindow($0) }
                if !otherOpen { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

/// A menu command that opens one of Murmur's windows in front.
struct OpenWindowButton: View {
    let title: String
    let id: String
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button(title) { MurmurWindows.bringToFront { openWindow(id: id) } match: { $0.contains(id) } }
    }
}
