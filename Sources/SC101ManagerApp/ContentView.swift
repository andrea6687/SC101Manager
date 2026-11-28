import SwiftUI
import AppKit
import SC101Kit

struct ContentView: View {
    @ObservedObject private var store = DeviceStore.shared
    @State private var formatTarget: SC101Client.VolumeInfo?
    @State private var deleteTarget: (info: SC101Client.VolumeInfo, ip: String)?
    @State private var showCreateSheet = false
    @State private var renameTarget: SC101Client.VolumeInfo?
    @State private var propertiesTarget: VolumeItem?
    @State private var showDiskSettings = false
    @State private var showLogin = false
    @State private var capacityTarget: VolumeItem?
    @State private var mirrorTarget: SC101Client.VolumeInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("SC101 Manager").font(.title2).bold()
                Spacer()
                Button {
                    store.refresh()
                } label: {
                    if store.isLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Aggiorna", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(store.isLoading)
            }

            if let rootIP = store.rootIP, let disk = store.disk {
                GroupBox("Dispositivo") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(disk.label.isEmpty ? "SC101 (senza nome)" : disk.label).bold()
                        Text("Root \(rootIP) — firmware \(disk.firmwareVersion)")
                            .font(.caption)
                        if let m = disk.standbyMinutes {
                            Text(m == 0 ? "Standby disco: mai" : "Standby disco dopo \(m) minuti")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        let total = Double(disk.totalBytes) / 1e9
                        let free = Double(disk.freeBytes) / 1e9
                        let used = max(total - free, 0)
                        ProgressView(value: used, total: total)
                        Text(String(format: "%.1f GB usati di %.1f GB", used, total))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            if store.adminOK == false {
                                Label("Password amministratore errata", systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.orange)
                                Spacer()
                                Button("Accedi…") { showLogin = true }
                            } else {
                                Spacer()
                                Button("Impostazioni disco…") { showDiskSettings = true }
                                    .disabled(store.adminOK != true || store.isLoading)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                GroupBox("Volumi (\(store.volumes.count))") {
                    if store.volumes.isEmpty {
                        Text("Nessun volume.").foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(store.volumes, id: \.info.volumeID) { entry in
                                HStack(alignment: .center) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text("\(entry.info.label.isEmpty ? "(senza nome)" : entry.info.label)")
                                                .bold()
                                            if let r = store.records[entry.info.volumeID] {
                                                if !r.readPassword.isEmpty || !r.writePassword.isEmpty {
                                                    Image(systemName: "lock.fill").font(.caption).help("Protetto da password")
                                                }
                                                if r.isShared {
                                                    Image(systemName: "person.2.fill").font(.caption).help("Condiviso")
                                                }
                                            }
                                        }
                                        Text(String(format: "%.2f GiB — %@", Double(entry.info.sizeBytes) / pow(2, 30), entry.ip ?? "non risolto"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if let layout = store.layouts[entry.info.volumeID], layout.isSpanned || layout.isMirrored {
                                            Text([layout.isSpanned ? "\(layout.spans.count) parti" : nil,
                                                  layout.isMirrored ? "con mirror" : nil,
                                                  layout.isComplete ? nil : "incompleto"].compactMap { $0 }.joined(separator: ", "))
                                                .font(.caption)
                                                .foregroundStyle(layout.isComplete ? Color.secondary : Color.red)
                                        }
                                        if let f = store.mirrorProgress[entry.info.volumeID] {
                                            ProgressView("Copia sul mirror…", value: f).font(.caption)
                                        }
                                        if let points = store.mounted[entry.info.volumeID], let p = points.first {
                                            Text("Montato in \(p)").font(.caption).foregroundStyle(.green)
                                        }
                                        Toggle("Monta all'apertura", isOn: Binding(
                                            get: { store.autoMount.contains(entry.info.volumeID) },
                                            set: { store.setAutoMount($0, for: entry.info) }
                                        ))
                                        .toggleStyle(.checkbox)
                                        .font(.caption)
                                    }
                                    Spacer()
                                    volumeButtons(entry.info, ip: entry.ip)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            } else {
                GroupBox {
                    Text("Nessun dispositivo. Premi Aggiorna.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            HStack {
                Text(store.statusMessage).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Crea volume…") { showCreateSheet = true }
                    .disabled(store.rootIP == nil || store.isCreating)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { store.refresh() }
        .confirmationDialog(
            "Inizializzare '\(formatTarget?.label ?? "")'?",
            isPresented: Binding(get: { formatTarget != nil }, set: { if !$0 { formatTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Inizializza e cancella tutto", role: .destructive) {
                if let v = formatTarget { store.format(v) }
                formatTarget = nil
            }
            Button("Annulla", role: .cancel) { formatTarget = nil }
        } message: {
            Text("Tutti i dati sul volume verranno cancellati. Verrà creato un disco Mac OS esteso (journaled).")
        }
        .confirmationDialog(
            "Eliminare il volume '\(deleteTarget?.info.label ?? "")'?",
            isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Elimina volume e tutti i dati", role: .destructive) {
                if let t = deleteTarget { store.deleteVolume(t.info, ip: t.ip) }
                deleteTarget = nil
            }
            Button("Annulla", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("Il volume viene rimosso dall'SC101 e tutti i suoi dati vanno persi. Non si può annullare.")
        }
        .sheet(item: Binding(get: { renameTarget.map(RenameItem.init) }, set: { renameTarget = $0?.info })) { item in
            let current = store.mounted[item.info.volumeID]?.first.map { ($0 as NSString).lastPathComponent } ?? item.info.label
            RenameSheet(currentName: current) { newName in
                store.rename(item.info, to: newName)
            }
        }
        .sheet(isPresented: $showCreateSheet) {
            CreateVolumeSheet(isPresented: $showCreateSheet, freeMB: Int((store.disk?.freeBytes ?? 0) / 1_048_576)) { name, sizeMB, rp, wp in
                store.createVolume(name: name, sizeMB: sizeMB, readPassword: rp, writePassword: wp)
            }
        }
        .sheet(item: $propertiesTarget) { item in
            if let r = store.records[item.info.volumeID] {
                VolumePropertiesSheet(record: r) { name, rp, wp, shared in
                    store.saveVolumeSettings(item.info, ip: item.ip, name: name, readPassword: rp, writePassword: wp, shared: shared)
                }
            }
        }
        .sheet(isPresented: $showDiskSettings) {
            if let disk = store.disk {
                DiskSettingsSheet(disk: disk, currentAdminPassword: store.adminPassword) { name, standby, newAdmin in
                    store.saveDiskSettings(name: name, standbyMinutes: standby, newAdminPassword: newAdmin)
                }
            }
        }
        .sheet(item: $capacityTarget) { item in
            AddCapacitySheet(volume: item.info, freeMB: Int((store.disk?.freeBytes ?? 0) / 1_048_576)) { mb in
                store.addCapacity(item.info, ip: item.ip, sizeMB: mb)
            }
        }
        .confirmationDialog(
            "Creare un mirror di '\(mirrorTarget?.label ?? "")'?",
            isPresented: Binding(get: { mirrorTarget != nil }, set: { if !$0 { mirrorTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("Crea mirror") {
                if let v = mirrorTarget { store.addMirror(v) }
                mirrorTarget = nil
            }
            Button("Annulla", role: .cancel) { mirrorTarget = nil }
        } message: {
            Text("Serve altrettanto spazio libero (\(String(format: "%.2f GiB", Double(mirrorTarget?.sizeBytes ?? 0) / pow(2, 30)))): tutti i dati vengono copiati sulla seconda copia, che poi resta sempre allineata. Protegge davvero solo se l'SC101 ha due dischi: con un disco solo la copia sta sullo stesso disco. Funzione non provata su un SC101 con due dischi.")
        }
        .sheet(isPresented: $showLogin) {
            LoginSheet { store.logIn(adminPassword: $0) }
        }
    }
}

extension ContentView {
    @ViewBuilder
    func volumeButtons(_ v: SC101Client.VolumeInfo, ip: String?) -> some View {
        if store.busy.contains(v.volumeID) {
            ProgressView().controlSize(.small)
        } else if let points = store.mounted[v.volumeID] {
            HStack(spacing: 6) {
                if let p = points.first {
                    Button("Apri") { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
                    Button("Rinomina…") { renameTarget = v }
                } else {
                    Button("Inizializza…") { formatTarget = v }
                }
                Button("Espelli") { store.eject(v) }
            }
        } else {
            HStack(spacing: 6) {
                Button("Monta") { if let ip { store.mount(v, ip: ip) } }
                    .disabled(ip == nil)
                Button("Proprietà…") { if let ip { propertiesTarget = VolumeItem(info: v, ip: ip) } }
                    .disabled(ip == nil || store.records[v.volumeID] == nil || store.isLoading)
                Menu {
                    Button("Aggiungi capacità…") { if let ip { capacityTarget = VolumeItem(info: v, ip: ip) } }
                        .disabled(ip == nil || store.layouts[v.volumeID]?.isComplete != true || store.layouts[v.volumeID]?.isMirrored == true)
                    Button("Mirroring…") { mirrorTarget = v }
                        .disabled(ip == nil || store.layouts[v.volumeID]?.isComplete != true)
                    Divider()
                    Button("Elimina…", role: .destructive) { if let ip { deleteTarget = (v, ip) } }
                        .disabled(ip == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Altre azioni")
            }
        }
    }
}

struct RenameItem: Identifiable {
    let info: SC101Client.VolumeInfo
    var id: String { info.volumeID }
}

struct RenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    let currentName: String
    var onRename: (String) -> Void
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rinomina disco").font(.headline)
            TextField("Nuovo nome", text: $name)
            Text("Cambia il nome che vedi nel Finder. Il nome del volume sull'SC101 si cambia da Proprietà, a disco espulso.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Rinomina") {
                    onRename(name.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .disabled(!isValid)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { name = currentName }
    }

    private var isValid: Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !n.isEmpty && n != currentName && !n.contains("/") && !n.contains(":")
    }
}

struct CreateVolumeSheet: View {
    @Binding var isPresented: Bool
    var freeMB: Int
    var onCreate: (String, Int, String, String) -> Void

    @State private var name = ""
    @State private var sizeMB = 1024
    @State private var readPassword = ""
    @State private var writePassword = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Crea volume").font(.headline)
            TextField("Nome", text: $name)
            // The SC101 only creates power-of-two sizes (as Netgear's own tool does).
            let sizes = (6...20).map { 1 << $0 }.filter { $0 <= freeMB }
            Picker("Dimensione", selection: $sizeMB) {
                ForEach(sizes, id: \.self) { mb in
                    Text(mb >= 1024 ? "\(mb / 1024) GiB (\(mb) MB)" : "\(mb) MB").tag(mb)
                }
            }
            Text("Spazio libero: \(freeMB / 1024) GiB. Si possono creare solo potenze di due.")
                .font(.caption).foregroundStyle(.secondary)
            PasswordFields(readPassword: $readPassword, writePassword: $writePassword)
            HStack {
                Spacer()
                Button("Annulla") { isPresented = false }
                Button("Crea") {
                    onCreate(name, sizeMB, readPassword, writePassword)
                    isPresented = false
                }
                .disabled(name.isEmpty || Array(name.utf8).count > SC101VolumeRecord.maxNameBytes
                          || !PasswordFields.valid(readPassword) || !PasswordFields.valid(writePassword))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

/// "Aggiungi capacità": a new piece at the end of the volume, then the disk is enlarged.
struct AddCapacitySheet: View {
    @Environment(\.dismiss) private var dismiss
    let volume: SC101Client.VolumeInfo
    var freeMB: Int
    var onAdd: (Int) -> Void
    @State private var sizeMB = 1024

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Aggiungi capacità a '\(volume.label)'").font(.headline)
            let sizes = (6...20).map { 1 << $0 }.filter { $0 <= freeMB }
            Picker("Spazio da aggiungere", selection: $sizeMB) {
                ForEach(sizes, id: \.self) { mb in
                    Text(mb >= 1024 ? "\(mb / 1024) GiB (\(mb) MB)" : "\(mb) MB").tag(mb)
                }
            }
            Text("Spazio libero: \(freeMB / 1024) GiB. Il volume viene allungato e poi montato; il disco Mac si ingrandisce da solo e i dati restano.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Aggiungi") { onAdd(sizeMB); dismiss() }
                    .disabled(sizes.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { sizeMB = min(1024, (6...20).map { 1 << $0 }.filter { $0 <= freeMB }.last ?? 64) }
    }
}

struct VolumeItem: Identifiable {
    let info: SC101Client.VolumeInfo
    let ip: String
    var id: String { info.volumeID }
}

/// Read and write passwords of a volume, as in Netgear's Storage Central Manager.
struct PasswordFields: View {
    @Binding var readPassword: String
    @Binding var writePassword: String

    static func valid(_ p: String) -> Bool { Array(p.utf8).count <= 124 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Password di lettura (vuota = nessuna)", text: $readPassword)
            TextField("Password di scrittura (vuota = nessuna)", text: $writePassword)
            Text("Chi non ha la password di lettura non può leggere il volume; senza quella di scrittura non può modificarlo né eliminarlo. Questa app le legge dall'SC101 con la password amministratore, quindi qui non serve digitarle per montare.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct VolumePropertiesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let record: SC101VolumeRecord
    var onSave: (String, String, String, Bool) -> Void
    @State private var name = ""
    @State private var readPassword = ""
    @State private var writePassword = ""
    @State private var shared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Proprietà volume").font(.headline)
            TextField("Nome sull'SC101", text: $name)
            PasswordFields(readPassword: $readPassword, writePassword: $writePassword)
            Toggle("Condiviso con altri computer", isOn: $shared)
            Text("Un volume condiviso può essere montato da più computer. Mac OS esteso non regge scritture contemporanee: monta in scrittura da un solo Mac alla volta.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("ID \(record.volumeID)").font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Salva") {
                    onSave(name.trimmingCharacters(in: .whitespacesAndNewlines), readPassword, writePassword, shared)
                    dismiss()
                }
                .disabled(!isValid || !changed)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            name = record.name
            readPassword = record.readPassword
            writePassword = record.writePassword
            shared = record.isShared
        }
    }

    private var isValid: Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !n.isEmpty && Array(n.utf8).count <= SC101VolumeRecord.maxNameBytes
            && PasswordFields.valid(readPassword) && PasswordFields.valid(writePassword)
    }

    private var changed: Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines) != record.name || readPassword != record.readPassword
            || writePassword != record.writePassword || shared != record.isShared
    }
}

struct DiskSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let disk: SC101Client.DiskInfo
    let currentAdminPassword: String
    var onSave: (String, Int, String?) -> Void
    @State private var name = ""
    @State private var standby = 15
    @State private var changePassword = false
    @State private var newPassword = ""
    @State private var confirmPassword = ""

    private let standbyChoices = [0, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 360, 480]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Impostazioni disco").font(.headline)
            TextField("Nome del disco", text: $name)
            Picker("Standby disco", selection: $standby) {
                ForEach(Array(Set(standbyChoices + [standby])).sorted(), id: \.self) { m in
                    Text(m == 0 ? "Mai" : "Dopo \(m) minuti").tag(m)
                }
            }
            Toggle("Cambia password amministratore", isOn: $changePassword)
            if changePassword {
                SecureField("Nuova password", text: $newPassword)
                SecureField("Ripeti la nuova password", text: $confirmPassword)
                Text("Se la dimentichi, tieni premuto il pulsante di reset dell'SC101 per più di 8 secondi: torna a \"password\".")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Salva") {
                    onSave(name, standby, changePassword ? newPassword : nil)
                    dismiss()
                }
                .disabled(!isValid)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear {
            name = disk.label
            standby = disk.standbyMinutes ?? 15
        }
    }

    private var isValid: Bool {
        guard name.count <= 32 else { return false }
        if changePassword {
            return !newPassword.isEmpty && newPassword == confirmPassword && PasswordFields.valid(newPassword)
                && newPassword != currentAdminPassword
        }
        return name != disk.label || standby != disk.standbyMinutes
    }
}

struct LoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onLogin: (String) -> Void
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Password amministratore").font(.headline)
            SecureField("Password", text: $password)
            Text("Serve per le impostazioni del disco e dei volumi. Quella di fabbrica è \"password\".")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Annulla") { dismiss() }
                Button("Accedi") { onLogin(password); dismiss() }
                    .disabled(password.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

#Preview {
    ContentView()
}
