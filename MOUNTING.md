# Mounting an SC101 volume in Finder on macOS 26 (no kext)

An SC101 volume is a raw block device on the network. Finder needs either a real block device
(so APFS/HFS+/exFAT run on top), or a file system served by something macOS already mounts.

| Option | Read-write | Native FS on top | Extra approval | Effort |
|---|---|---|---|---|
| A. Local NFSv3 server exporting one file `volume.img` = SC101 sectors, then `hdiutil attach` it | yes | yes (APFS/HFS+/exFAT, Finder sees a normal disk) | none | medium (~1 kLOC: portmap/mount/NFS3 over TCP on 127.0.0.1) |
| B. DriverKit virtual SCSI controller (dext) backed by SC101Kit | yes | yes, real /dev/disk | Apple DriverKit entitlement + user approval in System Settings | high |
| C. FSKit module | yes | no: the module must implement the file system format itself (e.g. FAT) in user space | system extension enabled by the user | high, and the volume is then readable only through this module |
| D. WebDAV loopback | technically | via image only | none | low, but webdavfs caches whole files: unusable for a 1 GB+ image |
| E. `hdiutil attach http://…` image | no (read-only) | yes | none | low |

## Recommendation: A (local NFS server + disk image attach)

1. `sc101 serve VOL` runs an NFSv3 server on 127.0.0.1 exporting one file whose bytes are the
   volume's sectors (READ/WRITE map 1:1 onto pipelined SC101Kit reads/writes, with a small
   sector cache and write coalescing into 16 KB requests).
2. `mount -t nfs -o port=…,mountport=…,nolocks,tcp localhost:/ /tmp/sc101` (no kext: NFS client is built in).
3. `hdiutil attach -imagekey diskimage-class=CRawDiskImage /tmp/sc101/volume.img` gives a real
   /dev/diskN; format it once with Disk Utility (APFS or exFAT), then Finder mounts it read-write.

Why: no kernel code, no Apple entitlement, no user approval, and the data on the SC101 is a
standard disk image any Mac can read. Trade-offs: two mount layers; speed bounded by the SC101
link (about 4 MB/s read, 3 MB/s write over Wi-Fi; Ethernet should be faster); a dropped network
link looks like a disk I/O error to the file system, so the server must retry rather than fail.

B is the long-term "proper" option if this ever ships to others (one layer, real disk), but needs
Apple to grant the DriverKit entitlement. C (FSKit) fits poorly: FSKit is for writing a file system,
not for exposing a block device to the kernel's own file systems.

Status: implemented (`NFSBridge` + `SC101Mounter` in SC101Kit), tested on the `test` volume only.

- App: **Monta** / **Apri** / **Inizializza…** (erases, JHFS+) / **Espelli**; quitting the app ejects everything.
- CLI: `sc101 serve VOLUME [PORT]` (NFS server only), `sc101 mount VOLUME [--format LABEL]` (Ctrl-C ejects).
- No root needed. Mount time about 2 s.
- Measured over Wi-Fi: Finder copy-in 50 MB at about 3 MB/s, read back about 4.4 MB/s, md5 identical after eject/remount.
- Caveats: keep the app (or `sc101 mount`) running while the disk is mounted, always eject first,
  and never mount the same volume from two computers at once (HFS+ is not a shared file system).
