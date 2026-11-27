import Foundation
import SC101Kit

@MainActor
final class DeviceStore: ObservableObject {
    static let shared = DeviceStore()

    /// Mounted volumes by volume id, with the mount points of their file systems.
    @Published var mounted: [String: [String]] = [:]
    @Published var busy: Set<String> = []
    private var mounters: [String: SC101Mounter] = [:]
    @Published var interfaceName = ProcessInfo.processInfo.environment["SC101_IF"] ?? SC101Client.primaryInterface() ?? "en0"
    @Published var rootIP: String?
    @Published var disk: SC101Client.DiskInfo?
    @Published var volumes: [(info: SC101Client.VolumeInfo, ip: String?)] = []
    @Published var isLoading = false
    @Published var statusMessage = "Cerca il dispositivo sulla rete locale…"
    @Published var isCreating = false

    private var client: SC101Client { SC101Client(interfaceName: interfaceName) }

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        statusMessage = "Ricerca SC101 sulla rete locale…"
        var client = self.client
        Task.detached {
            do {
                // Right after launch macOS may still be checking the Local Network permission and the
                // first send fails with "No route to host": retry a few times before giving up.
                var roots: [SC101Client.RootDevice] = []
                for attempt in 1...4 {
                    do { roots = try client.discover(); break }
                    catch where attempt < 4 && "\(error)".contains("No route to host") {
                        try await Task.sleep(nanoseconds: 1_500_000_000)
                    } catch {
                        break // e.g. "Network is unreachable": this interface is down, try the others below
                    }
                }
                // Nothing on the usual interface (another Mac, Ethernet vs Wi-Fi): try every LAN interface.
                if roots.isEmpty, let found = SC101Client.detect() {
                    client = found.client
                    roots = found.roots
                }
                guard let root = roots.first else {
                    await self.handleNotFound()
                    return
                }
                let disk = try client.getDiskInfo(rootIP: root.ip)
                var vols: [(SC101Client.VolumeInfo, String?)] = []
                if disk.volumeCount > 0 {
                    for i in 1...disk.volumeCount {
                        let v = try client.getVolumeInfo(rootIP: root.ip, index: i)
                        let ip = try? client.resolveVolume(volumeID: v.volumeID)
                        vols.append((v, ip))
                    }
                }
                await self.apply(rootIP: root.ip, disk: disk, volumes: vols, interfaceName: client.interfaceName)
            } catch {
                await self.handleError(error)
            }
        }
    }

    private func apply(rootIP: String, disk: SC101Client.DiskInfo, volumes: [(SC101Client.VolumeInfo, String?)], interfaceName: String) {
        self.interfaceName = interfaceName
        self.rootIP = rootIP
        self.disk = disk
        self.volumes = volumes
        self.statusMessage = "Aggiornato."
        self.isLoading = false
    }

    private func handleNotFound() {
        statusMessage = "Nessun SC101 ha risposto su nessuna rete (\(SC101Client.lanInterfaces().joined(separator: ", ")))."
        isLoading = false
    }

    private func handleError(_ error: Error) {
        statusMessage = "Errore: \(error)"
        isLoading = false
    }

    func createVolume(name: String, sizeMB: Int) {
        guard let rootIP, !isCreating else { return }
        isCreating = true
        statusMessage = "Creazione volume '\(name)' (\(sizeMB) MB)…"
        let client = self.client
        Task.detached {
            do {
                _ = try client.createVolume(rootIP: rootIP, name: name, sizeMB: sizeMB)
                await MainActor.run {
                    self.statusMessage = "Volume '\(name)' creato."
                    self.isCreating = false
                }
                await MainActor.run { self.refresh() }
            } catch {
                await MainActor.run {
                    self.statusMessage = "Creazione non riuscita: \(error)"
                    self.isCreating = false
                }
            }
        }
    }

    // MARK: Mount / eject

    func mount(_ v: SC101Client.VolumeInfo, ip: String) {
        guard mounters[v.volumeID] == nil, !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        statusMessage = "Montaggio di '\(v.label)'…"
        let m = SC101Mounter(client: client, volumeIP: ip, sizeBytes: v.sizeBytes, name: v.label)
        Task.detached {
            do {
                try m.mount()
                let points = m.mountPoints()
                await MainActor.run {
                    self.mounters[v.volumeID] = m
                    self.mounted[v.volumeID] = points
                    self.busy.remove(v.volumeID)
                    self.statusMessage = points.isEmpty
                        ? "'\(v.label)' è collegato ma vuoto: premi Inizializza."
                        : "'\(v.label)' montato in \(points.joined(separator: ", "))."
                }
            } catch {
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "Montaggio non riuscito: \(error)"
                }
            }
        }
    }

    func format(_ v: SC101Client.VolumeInfo) {
        guard let m = mounters[v.volumeID], !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        statusMessage = "Inizializzazione di '\(v.label)'…"
        let label = "SC101-\(v.label)"
        Task.detached {
            do {
                try m.format(label: label)
                let points = m.mountPoints()
                await MainActor.run {
                    self.mounted[v.volumeID] = points
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "'\(v.label)' inizializzato e montato."
                }
            } catch {
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "Inizializzazione non riuscita: \(error)"
                }
            }
        }
    }

    func eject(_ v: SC101Client.VolumeInfo) {
        guard let m = mounters[v.volumeID], !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        statusMessage = "Espulsione di '\(v.label)'…"
        Task.detached {
            m.unmount()
            await MainActor.run {
                self.mounters[v.volumeID] = nil
                self.mounted[v.volumeID] = nil
                self.busy.remove(v.volumeID)
                self.statusMessage = "'\(v.label)' espulso."
            }
        }
    }

    func deleteVolume(_ v: SC101Client.VolumeInfo, ip: String) {
        guard mounters[v.volumeID] == nil, !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        statusMessage = "Eliminazione di '\(v.label)'…"
        let client = self.client
        Task.detached {
            do {
                try client.deleteVolume(volumeIP: ip)
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "'\(v.label)' eliminato."
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "Eliminazione non riuscita: \(error)"
                }
            }
        }
    }

    /// Called when the app quits: the NFS bridge lives in this process, so every disk must go first.
    func ejectAllBlocking() {
        for m in mounters.values { m.unmount() }
        mounters.removeAll()
    }
}
