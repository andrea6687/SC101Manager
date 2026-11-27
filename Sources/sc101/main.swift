import Foundation
import SC101Kit

func printUsage() {
    print("""
    Usage:
      sc101 list [INTERFACE]
      sc101 info [ROOT_IP] [INTERFACE]
      sc101 create ROOT_IP NAME SIZE_MB [INTERFACE]
      sc101 read VOLUME_IP SECTOR COUNT [INTERFACE]
      sc101 bench VOLUME_IP [SIZE_MB] [INTERFACE]
      sc101 serve VOLUME [PORT]            NFS bridge only (VOLUME = label or IP)
      sc101 mount VOLUME [--format LABEL]  mount as a disk until Ctrl-C (--format ERASES the volume)

    INTERFACE defaults to auto (the one an SC101 answers on). VOLUME_IP is a volume's own resolved IP (see 'sc101 info').
    """)
}

func looksLikeIPv4(_ s: String) -> Bool {
    let parts = s.split(separator: ".")
    return parts.count == 4 && parts.allSatisfy { UInt16($0) != nil }
}

setlinebuf(stdout)
let args = CommandLine.arguments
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
        let id = try client.createVolume(rootIP: rootIP, name: name, sizeMB: sizeMB)
        print("sent (device does not ack this command). volume id \(id).")
        print("waited ~4s for it to settle; check with: sc101 info \(rootIP) \(iface)")

    case "delete":
        // Deletes a volume and all its data. Requires SC101_ALLOW_DELETE=1.
        guard args.count >= 3, ProcessInfo.processInfo.environment["SC101_ALLOW_DELETE"] == "1" else {
            print("usage: SC101_ALLOW_DELETE=1 sc101 delete VOLUME_IP [iface]"); exit(1)
        }
        let client = SC101Client(interfaceName: SC101Client.interface(for: args.count > 3 ? args[3] : nil))
        try client.deleteVolume(volumeIP: args[2])
        print("volume \(args[2]) deleted")

    case "read":
        guard args.count >= 5 else { printUsage(); exit(1) }
        let volIP = args[2]
        guard let sector = UInt64(args[3]), let count = UInt64(args[4]) else { printUsage(); exit(1) }
        let iface = SC101Client.interface(for: args.count > 5 ? args[5] : nil)
        let client = SC101Client(interfaceName: iface)
        let data = try client.readSectors(volumeIP: volIP, startSector: sector, sectorCount: count)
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
        let env = ProcessInfo.processInfo.environment
        let window = Int(env["SC101_WINDOW"] ?? "") ?? 16
        let chunk = UInt64(env["SC101_CHUNK"] ?? "") ?? 32
        let data = try client.readSectors(volumeIP: volIP, startSector: 0, sectorCount: sectors, maxChunkSectors: chunk, window: window)
        let elapsed = Date().timeIntervalSince(start)
        let mbps = Double(data.count) / 1_000_000 / elapsed
        print(String(format: "read %d bytes in %.2fs = %.2f MB/s (window %d, chunk %d KB)", data.count, elapsed, mbps, window, Int(chunk) / 2))

    case "serve", "mount":
        guard args.count >= 3 else { printUsage(); exit(1) }
        let client = SC101Client(interfaceName: SC101Client.interface(for: ProcessInfo.processInfo.environment["SC101_IF"]))
        let m = try SC101Mounter.find(args[2], client: client)
        m.bridge.onError = { FileHandle.standardError.write("I/O error: \($0)\n".data(using: .utf8)!) }
        if cmd == "serve" {
            try m.bridge.start(port: args.count > 3 ? UInt16(args[3]) ?? 0 : 0)
            print("serving '\(m.name)' (\(m.bridge.sizeBytes) bytes) as NFSv3 on 127.0.0.1:\(m.bridge.port)")
        } else {
            let disk = try m.mount()
            print("attached '\(m.name)' as /dev/\(disk)")
            if let i = args.firstIndex(of: "--format"), i + 1 < args.count {
                print("formatting /dev/\(disk) as Mac OS Extended (Journaled) '\(args[i + 1])' ...")
                try m.format(label: args[i + 1])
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
