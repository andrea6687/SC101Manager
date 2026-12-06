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
    /// Each volume's pieces (spans) and mirror copies, by the id of its main partition.
    @Published var layouts: [String: SC101Volume] = [:]
    /// Progress (0…1) of a mirror copy being made, by volume id.
    @Published var mirrorProgress: [String: Double] = [:]
    @Published var isLoading = false
    @Published var statusMessage = "Cerca il dispositivo sulla rete locale…"
    @Published var isCreating = false

    /// The root's admin password (factory default "password"), saved in the Keychain once it works.
    @Published private(set) var adminPassword = Keychain.read("admin") ?? "password"
    /// nil = not checked yet; false = the device refused it, so the volume settings cannot be read.
    @Published var adminOK: Bool?
    /// Each volume's record (name, read/write passwords, flags) by volume id, read with the admin password.
    @Published var records: [String: SC101VolumeRecord] = [:]

    /// Volumes (by volume id) mounted on their own when the app finds the SC101. Saved across launches.
    @Published private(set) var autoMount: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "autoMountVolumeIDs") ?? [])
    /// Volumes already auto-mounted this launch, so a manual Espelli is not undone by the next Aggiorna.
    private var autoMountTried: Set<String> = []

    func setAutoMount(_ on: Bool, for v: SC101Client.VolumeInfo) {
        if on { autoMount.insert(v.volumeID) } else { autoMount.remove(v.volumeID) }
        UserDefaults.standard.set(Array(autoMount).sorted(), forKey: "autoMountVolumeIDs")
    }

    /// Mounted volumes that are ready to use.
    var mountedCount: Int { mounted.values.filter { !$0.isEmpty }.count }

    private var client: SC101Client { SC101Client(interfaceName: interfaceName) }

    func refresh() {
        guard !isLoading else { return }
        isLoading = true
        statusMessage = "Ricerca SC101 sulla rete locale…"
        var client = self.client
        let admin = adminPassword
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
                var parts: [(info: SC101Client.VolumeInfo, ip: String?)] = []
                if disk.volumeCount > 0 {
                    for i in 1...disk.volumeCount {
                        let v = try client.getVolumeInfo(rootIP: root.ip, index: i)
                        let ip = try? client.resolveVolume(volumeID: v.volumeID)
                        parts.append((v, ip))
                    }
                }
                // Spanned and mirrored volumes are several partitions: show each volume once, with its total size.
                let logical = SC101Volume.group(parts)
                let vols: [(SC101Client.VolumeInfo, String?)] = logical.map { ($0.info, $0.ip) }
                // The record of each volume holds its passwords: read it so protected volumes mount without asking.
                let ok = try? client.checkPassword(ip: root.ip, password: admin)
                var recs: [String: SC101VolumeRecord] = [:]
                if ok == true {
                    for (v, ip) in vols {
                        guard let ip else { continue }
                        recs[v.volumeID] = try? client.readVolumeRecord(rootIP: root.ip, volumeIP: ip, adminPassword: admin)
                    }
                }
                await self.apply(rootIP: root.ip, disk: disk, volumes: vols, interfaceName: client.interfaceName,
                                 adminOK: ok, records: recs,
                                 layouts: Dictionary(logical.map { ($0.info.volumeID, $0) }, uniquingKeysWith: { a, _ in a }))
            } catch {
                await self.handleError(error)
            }
        }
    }

    private func apply(rootIP: String, disk: SC101Client.DiskInfo, volumes: [(SC101Client.VolumeInfo, String?)], interfaceName: String,
                       adminOK: Bool?, records: [String: SC101VolumeRecord], layouts: [String: SC101Volume]) {
        self.interfaceName = interfaceName
        self.layouts = layouts
        self.adminOK = adminOK
        self.records = records
        self.rootIP = rootIP
        self.disk = disk
        self.volumes = volumes
        self.statusMessage = adminOK == false ? "Password amministratore errata: premi Accedi…" : "Aggiornato."
        self.isLoading = false
        for (v, ip) in volumes where autoMount.contains(v.volumeID) && !autoMountTried.contains(v.volumeID) {
            autoMountTried.insert(v.volumeID)
            if let ip, mounters[v.volumeID] == nil { mount(v, ip: ip) }
        }
    }

    private func handleNotFound() {
        statusMessage = "Nessun SC101 ha risposto su nessuna rete (\(SC101Client.lanInterfaces().joined(separator: ", ")))."
        isLoading = false
    }

    private func handleError(_ error: Error) {
        statusMessage = "Errore: \(error)"
        isLoading = false
    }

    func createVolume(name: String, sizeMB: Int, readPassword: String = "", writePassword: String = "") {
        guard let rootIP, !isCreating else { return }
        isCreating = true
        statusMessage = "Creazione volume '\(name)' (\(sizeMB) MB)…"
        let client = self.client
        Task.detached {
            do {
                _ = try client.createVolume(rootIP: rootIP, name: name, sizeMB: sizeMB,
                                            readPassword: readPassword, writePassword: writePassword)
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

    /// The pieces to mount: the volume's spans (and mirrors), or just its partition.
    private func segments(_ v: SC101Client.VolumeInfo, ip: String) throws -> [SC101Segment] {
        guard let layout = layouts[v.volumeID] else { return [SC101Segment(ip: ip, sizeBytes: v.sizeBytes)] }
        guard let segs = layout.segments else {
            throw SC101Error.notFound("alcune parti del volume non rispondono (\(layout.spans.count) trovate)")
        }
        return segs
    }

    /// `grow`: after "Aggiungi capacità", move the partition map to the new end and enlarge the file system.
    func mount(_ v: SC101Client.VolumeInfo, ip: String, grow: Bool = false) {
        guard mounters[v.volumeID] == nil, !busy.contains(v.volumeID) else { return }
        let segs: [SC101Segment]
        do { segs = try segments(v, ip: ip) } catch { statusMessage = "Montaggio non riuscito: \(error)"; return }
        busy.insert(v.volumeID)
        statusMessage = grow ? "Ingrandimento del disco di '\(v.label)'…" : "Montaggio di '\(v.label)'…"
        let r = records[v.volumeID]
        let m = SC101Mounter(client: client, segments: segs, name: v.label,
                             readPassword: r?.readPassword ?? "", writePassword: r?.writePassword ?? "")
        Task.detached {
            do {
                try m.mount(relocatingGPT: grow)
                var growError: Error?
                if grow && !m.mountPoints().isEmpty {
                    do { try m.growFileSystem() } catch { growError = error }
                }
                let points = m.mountPoints()
                await MainActor.run {
                    self.mounters[v.volumeID] = m
                    self.mounted[v.volumeID] = points
                    self.busy.remove(v.volumeID)
                    self.statusMessage = points.isEmpty
                        ? "'\(v.label)' è collegato ma vuoto: premi Inizializza."
                        : growError.map { "'\(v.label)' montato, ma il disco non si è ingrandito: \($0)" }
                        ?? "'\(v.label)' montato in \(points.joined(separator: ", "))."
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

    /// Renames the mounted file system (the name shown in Finder and in /Volumes).
    func rename(_ v: SC101Client.VolumeInfo, to newName: String) {
        guard let m = mounters[v.volumeID], let point = mounted[v.volumeID]?.first, !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        statusMessage = "Rinomina di '\(v.label)'…"
        Task.detached {
            do {
                try m.rename(mountPoint: point, to: newName)
                let points = m.mountPoints()
                await MainActor.run {
                    self.mounted[v.volumeID] = points
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "Disco rinominato: ora è \(points.first ?? newName)."
                }
            } catch {
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "Rinomina non riuscita: \(error)"
                }
            }
        }
    }

    func deleteVolume(_ v: SC101Client.VolumeInfo, ip: String) {
        guard mounters[v.volumeID] == nil, !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        statusMessage = "Eliminazione di '\(v.label)'…"
        let client = self.client
        let writePassword = records[v.volumeID]?.writePassword ?? ""
        let layout = layouts[v.volumeID]
        Task.detached {
            do {
                if let layout { try client.deleteVolume(layout, writePassword: writePassword) }
                else { try client.deleteVolume(volumeIP: ip, writePassword: writePassword) }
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

    // MARK: Administration (as Netgear's Storage Central Manager)

    /// Runs `work` off the main thread, then shows `done` or the error and reloads the device.
    /// `work` returns the admin password to use from now on, when it changed.
    private func runAdmin(_ start: String, done: String, failed: String, _ work: @escaping @Sendable (SC101Client) throws -> String?) {
        guard !isLoading else { return }
        isLoading = true
        statusMessage = start
        let client = self.client
        Task.detached {
            do {
                let newAdmin = try work(client)
                await MainActor.run {
                    if let newAdmin { self.saveAdminPassword(newAdmin) }
                    self.isLoading = false
                    self.statusMessage = done
                    self.refresh()
                }
            } catch {
                await MainActor.run { self.isLoading = false; self.statusMessage = "\(failed): \(error)" }
            }
        }
    }

    /// Checks an admin password on the device; when it is right it is kept (Keychain) and used from now on.
    func logIn(adminPassword pw: String) {
        guard let rootIP else { return }
        runAdmin("Verifica password amministratore…", done: "Accesso riuscito.", failed: "Accesso non riuscito") { client in
            guard try client.checkPassword(ip: rootIP, password: pw) else {
                throw SC101Error.invalidArgument("password amministratore errata")
            }
            return pw
        }
    }

    private func saveAdminPassword(_ pw: String) {
        adminPassword = pw
        Keychain.write(pw, for: "admin")
    }

    /// Disk name, standby time and (optionally) a new admin password, in one SetDiskInfo command.
    func saveDiskSettings(name: String, standbyMinutes: Int, newAdminPassword: String?) {
        guard let rootIP, let disk else { return }
        let admin = adminPassword
        let label = name == disk.label ? nil : name
        let standby = standbyMinutes == disk.standbyMinutes ? nil : standbyMinutes
        guard label != nil || standby != nil || newAdminPassword != nil else { return }
        runAdmin("Salvataggio impostazioni disco…", done: "Impostazioni disco salvate.", failed: "Salvataggio non riuscito") { client in
            try client.setDiskInfo(rootIP: rootIP, adminPassword: admin, label: label,
                                   newAdminPassword: newAdminPassword, standbyMinutes: standby)
            return newAdminPassword
        }
    }

    /// Changes a volume's name on the SC101, its read/write passwords and its Shared flag.
    func saveVolumeSettings(_ v: SC101Client.VolumeInfo, ip: String, name: String, readPassword: String, writePassword: String, shared: Bool) {
        guard let rootIP, mounters[v.volumeID] == nil else { return }
        let admin = adminPassword
        // A spanned or mirrored volume keeps the same name and passwords on every piece.
        let parts: [(ip: String, id: String)] = layouts[v.volumeID]?.allParts.compactMap { p in p.ip.map { (ip: $0, id: p.info.volumeID) } } ?? [(ip: ip, id: v.volumeID)]
        runAdmin("Salvataggio proprietà di '\(v.label)'…", done: "Proprietà di '\(name)' salvate.", failed: "Salvataggio non riuscito") { client in
            for part in parts {
                try client.updateVolumeRecord(rootIP: rootIP, volumeIP: part.ip, volumeID: part.id, adminPassword: admin) { r in
                    r.name = name
                    try r.setReadPassword(readPassword)
                    try r.setWritePassword(writePassword)
                    r.isShared = shared
                }
            }
            return nil
        }
    }

    // MARK: Add capacity and mirroring (as Netgear's Storage Central Manager)

    /// Adds a `sizeMB` piece at the end of the volume, then mounts it and enlarges its file system.
    func addCapacity(_ v: SC101Client.VolumeInfo, ip: String, sizeMB: Int) {
        guard let rootIP, let layout = layouts[v.volumeID], mounters[v.volumeID] == nil, !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        statusMessage = "Aggiunta di \(sizeMB) MB a '\(v.label)'…"
        let client = self.client, r = records[v.volumeID], admin = adminPassword
        Task.detached {
            do {
                try client.addCapacity(rootIP: rootIP, volume: layout, sizeMB: sizeMB, readPassword: r?.readPassword ?? "",
                                       writePassword: r?.writePassword ?? "", adminPassword: admin)
                let fresh = try client.listLogicalVolumes(rootIP: rootIP).first { $0.id == layout.id }
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    if let fresh {
                        self.layouts[v.volumeID] = fresh
                        self.mount(fresh.info, ip: ip, grow: true)
                    }
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.statusMessage = "Aggiunta capacità non riuscita: \(error)"
                }
            }
        }
    }

    /// Creates a mirror copy of the volume and copies its data onto it.
    func addMirror(_ v: SC101Client.VolumeInfo) {
        guard let rootIP, let layout = layouts[v.volumeID], mounters[v.volumeID] == nil, !busy.contains(v.volumeID) else { return }
        busy.insert(v.volumeID)
        mirrorProgress[v.volumeID] = 0
        statusMessage = "Creazione del mirror di '\(v.label)'…"
        let client = self.client, r = records[v.volumeID]
        Task.detached {
            do {
                var shown = -1
                try client.addMirror(rootIP: rootIP, volume: layout, readPassword: r?.readPassword ?? "",
                                     writePassword: r?.writePassword ?? "") { f in
                    let pct = Int(f * 100)
                    guard pct != shown else { return }
                    shown = pct
                    Task { @MainActor in self.mirrorProgress[v.volumeID] = f }
                }
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.mirrorProgress[v.volumeID] = nil
                    self.statusMessage = "Mirror di '\(v.label)' creato."
                    self.refresh()
                }
            } catch {
                await MainActor.run {
                    self.busy.remove(v.volumeID)
                    self.mirrorProgress[v.volumeID] = nil
                    self.statusMessage = "Mirror non riuscito: \(error)"
                    self.refresh()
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
