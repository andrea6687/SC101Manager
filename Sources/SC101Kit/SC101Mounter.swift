import Foundation

/// Mounts an SC101 volume as a real disk: NFSBridge on 127.0.0.1, macOS's own NFS client mounts it
/// (hidden from Finder), then `hdiutil` attaches `volume.img` as /dev/diskN. The file system on that
/// disk (HFS+/APFS/exFAT) is then mounted by macOS like any external drive.
public final class SC101Mounter: @unchecked Sendable {
    public let bridge: NFSBridge
    public let name: String
    public let nfsDir: URL
    public private(set) var disk: String?       // e.g. "disk7"
    /// Attach the disk read-only (the volume has a write password that was not given).
    public let readOnly: Bool

    public convenience init(client: SC101Client, volumeIP: String, sizeBytes: UInt64, name: String,
                            readPassword: String = "", writePassword: String = "", readOnly: Bool = false) {
        self.init(client: client, segments: [SC101Segment(ip: volumeIP, sizeBytes: sizeBytes)], name: name,
                  readPassword: readPassword, writePassword: writePassword, readOnly: readOnly)
    }

    /// Mounts a volume made of several pieces (spanned and/or mirrored).
    public init(client: SC101Client, segments: [SC101Segment], name: String,
                readPassword: String = "", writePassword: String = "", readOnly: Bool = false) {
        bridge = NFSBridge(client: client, segments: segments,
                           readPassword: readPassword, writePassword: writePassword)
        self.readOnly = readOnly
        self.name = name
        let safe = name.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        nfsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/SC101Manager/nfs-\(String(safe))")
    }

    /// Finds a volume by label or IP on the first root that answers, and builds a mounter for it.
    public static func find(_ nameOrIP: String, client: SC101Client, readPassword: String = "", writePassword: String = "",
                            readOnly: Bool = false) throws -> SC101Mounter {
        guard let root = try client.discover().first else { throw SC101Error.notFound("no SC101 on \(client.interfaceName)") }
        for v in try client.listLogicalVolumes(rootIP: root.ip) where v.label == nameOrIP || v.ip == nameOrIP {
            guard let segments = v.segments else { throw SC101Error.notFound("volume \(v.label): some pieces did not resolve") }
            return SC101Mounter(client: client, segments: segments, name: v.label,
                                readPassword: readPassword, writePassword: writePassword, readOnly: readOnly)
        }
        throw SC101Error.notFound("volume \(nameOrIP)")
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String], input: String? = nil) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        let inPipe = input.map { _ in Pipe() }
        if let inPipe { p.standardInput = inPipe }
        try p.run()
        if let inPipe, let input {
            inPipe.fileHandleForWriting.write(Data(input.utf8))
            try? inPipe.fileHandleForWriting.close()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard p.terminationStatus == 0 else {
            throw SC101Error.socketError("\((tool as NSString).lastPathComponent) failed (\(p.terminationStatus)): \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return text
    }

    /// Starts the bridge, mounts it and attaches the image. Returns the disk identifier (e.g. "disk7").
    @discardableResult
    public func mount(relocatingGPT: Bool = false) throws -> String {
        try bridge.start()
        do {
            if relocatingGPT && !readOnly {
                let b = bridge
                try SC101GPT.relocateBackup(totalSectors: b.sizeBytes / 512,
                                            read: { try b.readBytes(offset: $0 * 512, length: $1 * 512) },
                                            write: { try b.writeBytes(offset: $0 * 512, data: $1[...]) })
            }
            try FileManager.default.createDirectory(at: nfsDir, withIntermediateDirectories: true)
            _ = try? Self.run("/sbin/umount", ["-f", nfsDir.path]) // stale mount from a crash
            let p = bridge.port
            try Self.run("/sbin/mount_nfs", [
                "-o", "vers=3,tcp,port=\(p),mountport=\(p),nolocks,soft,intr,timeo=600,retrans=2,rsize=65536,wsize=65536,nobrowse",
                "localhost:/", nfsDir.path,
            ])
            let plist = try Self.run("/usr/bin/hdiutil", [
                "attach", "-imagekey", "diskimage-class=CRawDiskImage", "-nomount", "-plist",
            ] + (readOnly ? ["-readonly"] : []) + [nfsDir.appendingPathComponent(NFSBridge.fileName).path])
            guard let d = Self.wholeDisk(fromPlist: plist) else { throw SC101Error.malformedReply("hdiutil gave no disk") }
            disk = d
            _ = try? Self.run("/usr/sbin/diskutil", ["mountDisk", d]) // fine to fail on a blank volume
            unmountEFI()
            return d
        } catch {
            unmount()
            throw error
        }
    }

    /// Erases the attached disk and creates a Mac OS Extended (Journaled) file system. Destroys all data on the volume.
    public func format(label: String) throws {
        guard let disk else { throw SC101Error.invalidArgument("not attached") }
        try Self.run("/usr/sbin/diskutil", ["eraseDisk", "JHFS+", label, "GPT", disk])
        unmountEFI()
    }

    /// Renames the file system mounted at `mountPoint` (the name Finder shows). The SC101's own
    /// volume name is changed separately, with `SC101Client.updateVolumeRecord`.
    public func rename(mountPoint: String, to newName: String) throws {
        guard disk != nil else { throw SC101Error.invalidArgument("not attached") }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":") else {
            throw SC101Error.invalidArgument("invalid name '\(newName)'")
        }
        try Self.run("/usr/sbin/diskutil", ["rename", mountPoint, name])
    }

    /// After "add capacity": grows the last partition on the attached disk (and its file system) to
    /// fill the new space, with `diskutil resizeVolume … R`. Data is kept. Mount with
    /// `mount(relocatingGPT: true)` first, so the partition map already reaches the new end.
    public func growFileSystem() throws {
        guard let disk, let out = try? Self.run("/usr/sbin/diskutil", ["list", "-plist", disk]),
              let plist = try? PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil) as? [String: Any],
              let all = plist["AllDisksAndPartitions"] as? [[String: Any]],
              let parts = all.first?["Partitions"] as? [[String: Any]],
              let last = parts.last(where: { $0["Content"] as? String != "EFI" })?["DeviceIdentifier"] as? String,
              let info = try? Self.run("/usr/sbin/diskutil", ["info", "-plist", last]),
              let p = try? PropertyListSerialization.propertyList(from: Data(info.utf8), format: nil) as? [String: Any],
              let offset = (p["PartitionMapPartitionOffset"] as? NSNumber)?.uint64Value
        else { throw SC101Error.invalidArgument("no partition to grow on the volume (format it first)") }
        // "R" (fill) stops short on small disks, so ask for the exact size up to the backup GPT
        // (last 33 sectors), in whole MB as diskutil counts them (10^6 bytes).
        let room = bridge.sizeBytes - 33 * 512 - offset
        try Self.run("/usr/sbin/diskutil", ["resizeVolume", last, "\(room / 1_000_000)M"])
        unmountEFI()
    }

    /// `diskutil mountDisk` also mounts the empty GPT "EFI" system partition, which would show up in Finder.
    func unmountEFI() {
        guard let disk, let out = try? Self.run("/usr/sbin/diskutil", ["list", "-plist", disk]),
              let plist = try? PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil) as? [String: Any],
              let parts = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return }
        for d in parts {
            for p in (d["Partitions"] as? [[String: Any]]) ?? []
            where p["Content"] as? String == "EFI" && p["MountPoint"] != nil {
                if let id = p["DeviceIdentifier"] as? String { _ = try? Self.run("/usr/sbin/diskutil", ["unmount", id]) }
            }
        }
    }

    /// Mount points of the file systems on the attached disk.
    public func mountPoints() -> [String] {
        guard let disk, let out = try? Self.run("/usr/sbin/diskutil", ["list", "-plist", disk]),
              let plist = try? PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil) as? [String: Any],
              let parts = plist["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
        var points: [String] = []
        for d in parts {
            if let mp = d["MountPoint"] as? String { points.append(mp) }
            for p in (d["Partitions"] as? [[String: Any]]) ?? [] {
                // Skip the GPT "EFI" system partition that diskutil adds when it formats the disk.
                if p["Content"] as? String == "EFI" { continue }
                if let mp = p["MountPoint"] as? String { points.append(mp) }
            }
            for p in (d["APFSVolumes"] as? [[String: Any]]) ?? [] { if let mp = p["MountPoint"] as? String { points.append(mp) } }
        }
        return points
    }

    public func unmount() {
        if let disk {
            if (try? Self.run("/usr/bin/hdiutil", ["detach", disk])) == nil {
                _ = try? Self.run("/usr/bin/hdiutil", ["detach", "-force", disk])
            }
        }
        disk = nil
        if (try? Self.run("/sbin/umount", [nfsDir.path])) == nil {
            _ = try? Self.run("/sbin/umount", ["-f", nfsDir.path])
        }
        bridge.stop()
    }

    static func wholeDisk(fromPlist text: String) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil) as? [String: Any],
              let ents = plist["system-entities"] as? [[String: Any]] else { return nil }
        let devs = ents.compactMap { $0["dev-entry"] as? String }.map { ($0 as NSString).lastPathComponent }
        return devs.min(by: { $0.count < $1.count })
    }
}
