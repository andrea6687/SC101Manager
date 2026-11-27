# SC101 Manager

Native macOS (Swift 6, macOS 26, Apple Silicon) client for the Netgear SC101 / Zetera PSAN storage,
re-implemented from the protocol notes (SC101_PROTOCOL.md); no sc101-nbd code is used.

- `SC101Kit`: discovery (broadcast bound to an interface with IP_BOUND_IF), disk info, volume list,
  RESOLVE, create volume, pipelined sector read/write with retries.
- `sc101` CLI: `list`, `info`, `create ROOT NAME SIZE_MB`, `read VOL_IP SECTOR COUNT`, `bench VOL_IP [MB]`.
- `SC101ManagerApp`: SwiftUI window with device, disk space, volumes and a "Crea volume" sheet.

```sh
swift build -c release
.build/release/sc101 info                 # interface: auto (the one an SC101 answers on); pass e.g. en0 to force one
.build/release/sc101 bench 192.0.2.174 64
swift run -c release SC101ManagerApp
swift test                                # offline tests only
SC101_LIVE=1 swift test                   # + device tests (writes ONLY to the test volume IP)
```

Live tests (`SC101_LIVE=1`) write only to a 1 GiB volume labelled `test` (`SC101_TEST_VOL_LABEL`), found by name; without one they are skipped. The create-volume test also
needs `SC101_ALLOW_CREATE=1`. Delete: see below.

## Facts measured on the real device (2026-11-27, Wi-Fi, en1)
- Max data per request: 16 KB (len_power 14). 32 KB requests time out.
- macOS default UDP send buffer (9216 B) is too small for 16 KB PUTs: SO_SNDBUF is raised to 2 MB.
- Read, 64 MB, 16 KB chunks, window 16: 4.15 MB/s (16 MB runs: 4.4 to 5.1 MB/s).
  4 KB chunks: 1.6 MB/s (window 4) to 3.4 MB/s (window 64). Stop-and-wait reference: 0.6 MB/s.
- Write, 4 MB: 3.1 MB/s with 16 KB chunks, 2.1 MB/s with 4 KB chunks; read-back verified.
- Volume labels written by z-scan are ASCII (not UTF-16).

See MOUNTING.md for how to get a Finder-mountable read-write disk.

## Using a volume in Finder

Open the app, press **Monta** on a volume. A blank volume shows **Inizializza…** (erases it and creates a
Mac OS Extended disk); after that it appears in Finder like an external drive. Press **Espelli** when done.
Details and measurements: MOUNTING.md.

## Delete volume (reverse-engineered, VERIFIED 2026-11-27 on the test volume)

From Zetera `z-scan.exe` `removePartition` (functions 0x40ae30 and 0x404080): a bare 28-byte header, cmd `0x0c`,
all other bytes zero (byte 27 low 5 bits = token length / 4, token appended; empty without a password),
sent to the **volume's own IP**, UDP 20001. Success: reply `0x04` whose IP at offset 16 is the volume IP;
`0x05` = error ack. z-scan retries 5 times, 1 s apart. Implemented as `SC101Client.deleteVolume(volumeIP:)`;
CLI: `SC101_ALLOW_DELETE=1 sc101 delete VOLUME_IP`. The device acked at once and the space was freed.
App: an **Elimina…** button (with confirmation) appears next to each volume that is not mounted.

## App: menu bar, auto-mount, rename

- **Menu bar icon** (drive; with a check mark when a disk is mounted): lists the volumes with Monta / Apri nel Finder / Espelli, plus Aggiorna, Apri SC101 Manager and Esci. Closing the window no longer quits the app, so mounted disks stay mounted; only Esci (or Cmd-Q) ejects them.
- **Monta all'apertura**: a checkbox per volume, saved in `UserDefaults` (`autoMountVolumeIDs`, volume ids). On launch the app finds the SC101 and mounts those volumes, once per launch (a manual Espelli is not undone by Aggiorna).
- **Rinomina…** (mounted volumes): renames the file system with `diskutil rename`, i.e. the name in Finder and `/Volumes`. The SC101's own volume label is unchanged: no rename command is known for the device, and rewriting the volume table blind could damage the other volumes.

## App icon
`Icon/make_icon.swift` draws `Icon/icon_1024.png`; `Icon/AppIcon.icns` is built from it with `sips` + `iconutil`
and copied to `SC101 Manager.app/Contents/Resources/` (Info.plist: `CFBundleIconFile = AppIcon`).
