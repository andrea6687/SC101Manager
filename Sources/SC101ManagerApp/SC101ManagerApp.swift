import SwiftUI
import AppKit
import SC101Kit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Look for the SC101 (and auto-mount) even before the window shows, or if it is closed.
        MainActor.assumeIsolated { DeviceStore.shared.refresh() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { DeviceStore.shared.ejectAllBlocking() }
    }
    /// Dock click or `open` with the window closed: bring the main window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { _ = MainActor.assumeIsolated { Self.showMainWindow() } }
        return true
    }
    @discardableResult
    @MainActor static func showMainWindow() -> Bool {
        guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) else { return false }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }
    // The menu bar icon keeps the app (and the mounted disks) alive when the window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct SC101ManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @ObservedObject private var store = DeviceStore.shared

    var body: some Scene {
        Window("SC101 Manager", id: "main") {
            ContentView()
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarContent()
        } label: {
            Image(systemName: store.mountedCount > 0 ? "externaldrive.fill.badge.checkmark" : "externaldrive")
        }
    }
}

struct MenuBarContent: View {
    @ObservedObject private var store = DeviceStore.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let root = store.rootIP {
            Text("SC101 \(root)")
        } else {
            Text(store.isLoading ? "Ricerca SC101…" : "SC101 non trovato")
        }
        Divider()
        ForEach(store.volumes, id: \.info.volumeID) { entry in
            let v = entry.info
            let name = v.label.isEmpty ? "(senza nome)" : v.label
            if store.busy.contains(v.volumeID) {
                Text("\(name): in corso…")
            } else if let points = store.mounted[v.volumeID] {
                Menu("✓ \(name)") {
                    if let p = points.first {
                        Button("Apri nel Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
                    }
                    Button("Espelli") { store.eject(v) }
                }
            } else {
                Button("Monta \(name)") { if let ip = entry.ip { store.mount(v, ip: ip) } }
                    .disabled(entry.ip == nil)
            }
        }
        Divider()
        Button("Aggiorna") { store.refresh() }.disabled(store.isLoading)
        Button("Apri SC101 Manager") {
            if !AppDelegate.showMainWindow() { openWindow(id: "main") }
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Esci (espelle i dischi)") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
