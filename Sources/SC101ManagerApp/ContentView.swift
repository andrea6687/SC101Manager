import SwiftUI
import AppKit
import SC101Kit

struct ContentView: View {
    @ObservedObject private var store = DeviceStore.shared
    @State private var formatTarget: SC101Client.VolumeInfo?
    @State private var deleteTarget: (info: SC101Client.VolumeInfo, ip: String)?
    @State private var showCreateSheet = false
    @State private var renameTarget: SC101Client.VolumeInfo?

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
                        Text("Root \(rootIP) — firmware \(disk.firmwareVersion)")
                        let total = Double(disk.totalBytes) / 1e9
                        let free = Double(disk.freeBytes) / 1e9
                        let used = max(total - free, 0)
                        ProgressView(value: used, total: total)
                        Text(String(format: "%.1f GB usati di %.1f GB", used, total))
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                                        Text("\(entry.info.label.isEmpty ? "(senza nome)" : entry.info.label)")
                                            .bold()
                                        Text(String(format: "%.2f GiB — %@", Double(entry.info.sizeBytes) / pow(2, 30), entry.ip ?? "non risolto"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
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
            CreateVolumeSheet(isPresented: $showCreateSheet, freeMB: Int((store.disk?.freeBytes ?? 0) / 1_048_576)) { name, sizeMB in
                store.createVolume(name: name, sizeMB: sizeMB)
            }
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
                Button("Elimina…", role: .destructive) { if let ip { deleteTarget = (v, ip) } }
                    .disabled(ip == nil)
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
            Text("Cambia il nome che vedi nel Finder. Il nome del volume sull'SC101 resta uguale.")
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
    var onCreate: (String, Int) -> Void

    @State private var name = ""
    @State private var sizeMB = 1024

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
            HStack {
                Spacer()
                Button("Annulla") { isPresented = false }
                Button("Crea") {
                    onCreate(name, sizeMB)
                    isPresented = false
                }
                .disabled(name.isEmpty)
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
