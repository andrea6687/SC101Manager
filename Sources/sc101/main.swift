import Foundation
import SC101Kit

func printUsage() {
    print("""
    Usage:
      sc101 list [INTERFACE]
      sc101 info [ROOT_IP] [INTERFACE]
      sc101 create ROOT_IP NAME SIZE_MB [INTERFACE] [--read-password P] [--write-password P]
      sc101 disk ROOT_IP [--name NAME] [--standby MINUTES] [--new-admin-password P]
      sc101 volume ROOT_IP VOLUME_IP       show a volume's record (name, id, passwords, flags)
      sc101 volset ROOT_IP VOLUME_IP [--name NAME] [--read-password P] [--write-password P] [--shared on|off]
      sc101 checkpw IP PASSWORD            admin password on a root IP, write password on a volume IP
      sc101 read VOLUME_IP SECTOR COUNT [INTERFACE]
      sc101 bench VOLUME_IP [SIZE_MB] [INTERFACE]
      sc101 serve VOLUME [PORT]            NFS bridge only (VOLUME = label or IP)
      sc101 mount VOLUME [--format LABEL] [--grow]
                                           mount as a disk until Ctrl-C (--format ERASES the volume,
                                           --grow enlarges its file system after 'expand')
      sc101 volumes [ROOT_IP]              volumes with their pieces (spans) and mirrors
      sc101 expand ROOT_IP VOLUME SIZE_MB  add capacity: a new SIZE_MB piece at the end of VOLUME
      sc101 mirror ROOT_IP VOLUME          add a mirror copy (untested: needs an SC101 with two disks)

    Passwords: SC101_ADMIN_PW is the admin password (default "password"); SC101_READ_PW and
    SC101_WRITE_PW are a protected volume's passwords for read, bench, delete, serve and mount.
    An empty value ("") removes a volume password. --standby 0 = never, otherwise 10-480 minutes.

    INTERFACE defaults to auto (the one an SC101 answers on). VOLUME_IP is a volume's own resolved IP (see 'sc101 info').
    """)
}

func looksLikeIPv4(_ s: String) -> Bool {
    let parts = s.split(separator: ".")
    return parts.count == 4 && parts.allSatisfy { UInt16($0) != nil }
}

/// Value of `--name VALUE` options; they are removed from `args` so positional parsing is unchanged.
var options: [String: String] = [:]
var args: [String] = []
do {
    var it = CommandLine.arguments.makeIterator()
    while let a = it.next() {
        if a.hasPrefix("--"), a != "--format", a != "--grow", let v = it.next() { options[String(a.dropFirst(2))] = v } else { args.append(a) }
    }
}
let env = ProcessInfo.processInfo.environment
let adminPassword = env["SC101_ADMIN_PW"] ?? "password"
let readPassword = env["SC101_READ_PW"] ?? ""
let writePassword = env["SC101_WRITE_PW"] ?? ""

setlinebuf(stdout)
guard args.count >= 2 else { printUsage(); exit(1) }
let cmd = args[1]

do {
    switch cmd {
    case "list":
        let iface = SC101Client.interface(for: args.count > 2 ? args[2] : nil)
        let client = SC101Client(interfaceName: iface)
        let roots = try client.discover()
        if roots.isEmpty {
            print("no SC101 device answered the discovery broadcast on \(iface)")
            exit(1)
        }
        for r in roots {
            if let info = try? client.getDiskInfo(rootIP: r.ip) {
                print(String(format: "%@  firmware %@  %.1f GB total, %.1f GB free, %d volume(s)",
                             r.ip, info.firmwareVersion, Double(info.totalBytes) / 1e9, Double(info.freeBytes) / 1e9, info.volumeCount))
            } else {
                print("\(r.ip)  (no disk info reply)")
            }
        }

    case "info":
        var rest = Array(args.dropFirst(2))
        var rootIP: String?
        if let maybe = rest.first, looksLikeIPv4(maybe) {
            rootIP = maybe
            rest.removeFirst()
        }
        let iface = SC101Client.interface(for: rest.first)
        let client = SC101Client(interfaceName: iface)
        let ip: String
        if let r = rootIP {
            ip = r
        } else {
            guard let first = try client.discover().first else {
                print("no SC101 device found")
                exit(1)
            }
            ip = first.ip
        }
        let disk = try client.getDiskInfo(rootIP: ip)
        print("root \(ip)  firmware \(disk.firmwareVersion)")
        print(String(format: "  total %.2f GB   free %.2f GB   volumes %d", Double(disk.totalBytes) / 1e9, Double(disk.freeBytes) / 1e9, disk.volumeCount))
        if disk.volumeCount > 0 {
            for i in 1...disk.volumeCount {
                let v = try client.getVolumeInfo(rootIP: ip, index: i)
                let resolved = try? client.resolveVolume(volumeID: v.volumeID)
                print(String(format: "  vol %d: '%@'  %.2f GiB  id %@  -> %@",
                             i, v.label, Double(v.sizeBytes) / pow(2, 30), v.volumeID, resolved ?? "not resolved"))
            }
        }

    case "create":
        guard args.count >= 5 else { printUsage(); exit(1) }
        let rootIP = args[2]
        let name = args[3]
        guard let sizeMB = Int(args[4]) else { printUsage(); exit(1) }
        let iface = SC101Client.interface(for: args.count > 5 ? args[5] : nil)
        let client = SC101Client(interfaceName: iface)
        print("creating volume '\(name)' (\(sizeMB) MB requested, rounded to a power of two) on \(rootIP) ...")
        let id = try client.createVolume(rootIP: rootIP, name: name, sizeMB: sizeMB,
                                         readPassword: options["read-password"] ?? "", writePassword: options["write-password"] ?? "")
        print("sent (device does not ack this command). volume id \(id).")
        print("waited ~4s for it to settle; check with: sc101 info \(rootIP) \(iface)")

    case "volumes":
        let client = SC101Client(interfaceName: SC101Client.interface(for: env["SC101_IF"]))
        guard let root = args.count > 2 ? args[2] : try client.discover().first?.ip else { print("no SC101 device found"); exit(1) }
        for v in try client.listLogicalVolumes(rootIP: root) {
            print(String(format: "'%@'  %.2f GiB  id %@%@%@", v.label, Double(v.sizeBytes) / pow(2, 30), v.id,
                         v.isComplete ? "" : "  INCOMPLETE", v.isMirrored ? "  mirrored x\(v.mirrors.count)" : ""))
            for p in v.allParts {
                print(String(format: "    %@  %.2f GiB  -> %@", p.info.volumeID, Double(p.info.sizeBytes) / pow(2, 30), p.ip ?? "not resolved"))
            }
        }

    case "expand", "mirror":
        guard args.count >= (cmd == "expand" ? 5 : 4) else { printUsage(); exit(1) }
        let client = SC101Client(interfaceName: SC101Client.interface(for: env["SC101_IF"]))
        guard let v = try client.listLogicalVolumes(rootIP: args[2]).first(where: { $0.label == args[3] || $0.ip == args[3] || $0.id == args[3] })
        else { print("volume \(args[3]) not found"); exit(1) }
        if cmd == "expand" {
            guard let mb = Int(args[4]) else { printUsage(); exit(1) }
            let name = try client.addCapacity(rootIP: args[2], volume: v, sizeMB: mb, readPassword: readPassword,
                                              writePassword: writePassword, adminPassword: adminPassword)
            print("added piece \(name) to '\(v.label)'. To use the space: sc101 mount '\(v.label)' --grow")
        } else {
            var shown = -1
            try client.addMirror(rootIP: args[2], volume: v, readPassword: readPassword, writePassword: writePassword) { f in
                let pct = Int(f * 100)
                if pct != shown { shown = pct; FileHandle.standardError.write("\rcopying \(pct)%".data(using: .utf8)!) }
            }
            print("\nmirror of '\(v.label)' created")
        }

    case "mkpart":
        // Low-level: creates one partition with an explicit unique name (e.g. "<uuid>.s1").
        guard args.count >= 6 else { print("usage: sc101 mkpart ROOT_IP UNIQUE_NAME LABEL SIZE_MB"); exit(1) }
        let client = SC101Client(interfaceName: SC101Client.interface(for: env["SC101_IF"]))
        guard let sizeMB = Int(args[5]) else { exit(1) }
        try client.createPartition(rootIP: args[2], uniqueName: args[3], name: args[4], sizeMB: sizeMB,
                                   readPassword: options["read-password"] ?? "", writePassword: options["write-password"] ?? "")
        print("partition \(args[3]) sent")

    case "delete":
        // Deletes a volume and all its data. Requires SC101_ALLOW_DELETE=1.
        guard args.count >= 3, ProcessInfo.processInfo.environment["SC101_ALLOW_DELETE"] == "1" else {
            print("usage: SC101_ALLOW_DELETE=1 sc101 delete VOLUME_IP [iface]"); exit(1)
        }
        let client = SC101Client(interfaceName: SC101Client.interface(for: args.count > 3 ? args[3] : nil))
        try client.deleteVolume(volumeIP: args[2], writePassword: writePassword)
        print("volume \(args[2]) deleted")

    case "disk":
        guard args.count >= 3 else { printUsage(); exit(1) }
        let client = SC101Client(interfaceName: SC101Client.interface(for: env["SC101_IF"]))
        let standby = try options["standby"].map { v -> Int in
            guard let m = Int(v) else { throw SC101Error.invalidArgument("--standby \(v)") }
            return m
        }
        if options["name"] != nil || standby != nil || options["new-admin-password"] != nil {
            try client.setDiskInfo(rootIP: args[2], adminPassword: adminPassword, label: options["name"],
                                   newAdminPassword: options["new-admin-password"], standbyMinutes: standby)
            print("disk settings changed")
        }
        let d = try client.getDiskInfo(rootIP: args[2])
        print("name '\(d.label)'  standby \(d.standbyMinutes.map { $0 == 0 ? "never" : "\($0) min" } ?? "?")")

    case "volume", "volset":
        guard args.count >= 4 else { printUsage(); exit(1) }
        let client = SC101Client(interfaceName: SC101Client.interface(for: env["SC101_IF"]))
        var r = try client.readVolumeRecord(rootIP: args[2], volumeIP: args[3], adminPassword: adminPassword)
        if cmd == "volset" {
            r = try client.updateVolumeRecord(rootIP: args[2], volumeIP: args[3], volumeID: r.volumeID, adminPassword: adminPassword) { rec in
                if let n = options["name"] { rec.name = n }
                if let p = options["read-password"] { try rec.setReadPassword(p) }
                if let p = options["write-password"] { try rec.setWritePassword(p) }
                if let sh = options["shared"] { rec.isShared = sh == "on" }
            }
            print("volume settings changed")
        }
        print("name '\(r.name)'  id \(r.volumeID)")
        print("read password \(r.readPassword.isEmpty ? "none" : "set")  write password \(r.writePassword.isEmpty ? "none" : "set")  shared \(r.isShared ? "on" : "off")  flags 0x\(String(r.flags, radix: 16))")

    case "checkpw":
        guard args.count >= 4 else { printUsage(); exit(1) }
        let client = SC101Client(interfaceName: SC101Client.interface(for: env["SC101_IF"]))
        let ok = try client.checkPassword(ip: args[2], password: args[3])
        print(ok ? "password correct" : "password wrong")
        exit(ok ? 0 : 2)

    case "read":
        guard args.count >= 5 else { printUsage(); exit(1) }
        let volIP = args[2]
        guard let sector = UInt64(args[3]), let count = UInt64(args[4]) else { printUsage(); exit(1) }
        let iface = SC101Client.interface(for: args.count > 5 ? args[5] : nil)
        let client = SC101Client(interfaceName: iface)
        let data = try client.readSectors(volumeIP: volIP, startSector: sector, sectorCount: count, password: readPassword)
        FileHandle.standardOutput.write(data)

    case "bench":
        guard args.count >= 3 else { printUsage(); exit(1) }
        let volIP = args[2]
        let sizeMB = args.count > 3 ? (Int(args[3]) ?? 16) : 16
        let iface = SC101Client.interface(for: args.count > 4 ? args[4] : nil)
        let client = SC101Client(interfaceName: iface)
        let sectors = UInt64(sizeMB) * 1024 * 1024 / 512
        FileHandle.standardError.write("reading \(sizeMB) MB (\(sectors) sectors) from \(volIP) ...\n".data(using: .utf8)!)
        let start = Date()
        let window = Int(env["SC101_WINDOW"] ?? "") ?? 16
        let chunk = UInt64(env["SC101_CHUNK"] ?? "") ?? 32
        let data = try client.readSectors(volumeIP: volIP, startSector: 0, sectorCount: sectors, password: readPassword, maxChunkSectors: chunk, window: window)
        let elapsed = Date().timeIntervalSince(start)
        let mbps = Double(data.count) / 1_000_000 / elapsed
        print(String(format: "read %d bytes in %.2fs = %.2f MB/s (window %d, chunk %d KB)", data.count, elapsed, mbps, window, Int(chunk) / 2))

    case "serve", "mount":
        guard args.count >= 3 else { printUsage(); exit(1) }
        let client = SC101Client(interfaceName: SC101Client.interface(for: ProcessInfo.processInfo.environment["SC101_IF"]))
        let m = try SC101Mounter.find(args[2], client: client, readPassword: readPassword, writePassword: writePassword)
        m.bridge.onError = { FileHandle.standardError.write("I/O error: \($0)\n".data(using: .utf8)!) }
        if cmd == "serve" {
            try m.bridge.start(port: args.count > 3 ? UInt16(args[3]) ?? 0 : 0)
            print("serving '\(m.name)' (\(m.bridge.sizeBytes) bytes) as NFSv3 on 127.0.0.1:\(m.bridge.port)")
        } else {
            let disk = try m.mount(relocatingGPT: args.contains("--grow"))
            print("attached '\(m.name)' as /dev/\(disk)")
            if let i = args.firstIndex(of: "--format"), i + 1 < args.count {
                print("formatting /dev/\(disk) as Mac OS Extended (Journaled) '\(args[i + 1])' ...")
                do { try m.format(label: args[i + 1]) } catch { m.unmount(); throw error }
            }
            if args.contains("--grow") {
                print("growing the file system to \(m.bridge.sizeBytes) bytes ...")
                do { try m.growFileSystem() } catch { m.unmount(); throw error }
            }
            print("mounted at: \(m.mountPoints().joined(separator: ", "))")
            print("Ctrl-C to eject")
        }
        signal(SIGINT, SIG_IGN); signal(SIGTERM, SIG_IGN)
        let stop = { (_: Int32) in
            if cmd == "mount" { print("\nejecting ..."); m.unmount() } else { m.bridge.stop() }
            exit(0)
        }
        let s1 = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main); s1.setEventHandler { stop(SIGINT) }; s1.resume()
        let s2 = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); s2.setEventHandler { stop(SIGTERM) }; s2.resume()
        while true { RunLoop.main.run() } // keeps the main queue on the main thread

    default:
        printUsage()
        exit(1)
    }
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
