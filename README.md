# SC101 Manager

🇮🇹 [Versione italiana](README.it.md)

**Use your old Netgear SC101 on a modern Mac, as a normal disk in Finder.**

![SC101 Manager window showing the SC101 device, its disk space and a mounted volume](assets/hero.png)

The Netgear SC101 (Zetera Z-SAN) is a network storage box whose official software stopped working years ago. SC101 Manager talks to it directly over the local network and mounts its volumes in Finder on current macOS, **without a kernel extension** and without administrator rights.

- Find the SC101 on your network and see its disk space and volumes.
- **Mount** a volume: it shows up in Finder like an external drive, read and write.
- **Create**, **initialize** (format as Mac OS Extended) and **delete** volumes.
- **Menu bar icon** to mount, open and eject without opening the window.
- **Mount on launch**: chosen volumes are mounted as soon as the app opens.
- **Rename** the disk as it appears in Finder.
- `sc101` command-line tool for the same operations, plus read and speed tests.

## Screenshots

| Main window | Rename |
|---|---|
| ![Main window: device, disk space, a mounted volume with Apri, Rinomina and Espelli](assets/main-window.png) | ![Rename sheet with the new disk name](assets/rename-sheet.png) |

The interface is in Italian.

## Requirements

- A Mac with **macOS 14** or later (tested on macOS 26, Apple Silicon).
- **Xcode** or the Command Line Tools (Swift 6), to build it.
- The SC101 on the same local network as the Mac.

## Install

```bash
git clone https://github.com/andrea6687/SC101Manager.git
cd SC101Manager
./install.sh          # add --cli to also copy the sc101 tool to ~/.local/bin
```

The script builds the app and installs it as `~/Applications/SC101 Manager.app` (signed locally, not notarized). If the app is running it stops and changes nothing: quit it first, because quitting ejects its disks.

**First launch:** macOS asks to allow access to devices on the **local network**. Allow it, or the SC101 can't be found (System Settings → Privacy & Security → Local Network).

## Using it

1. Open the app: it looks for the SC101 and lists its volumes.
2. Press **Monta** on a volume. A blank volume shows **Inizializza…**, which **erases it** and creates a Mac OS Extended disk.
3. Use the disk in Finder. Press **Espelli** when done.

- Closing the window keeps the app in the menu bar and the disks mounted. **Esci** (Cmd-Q) ejects every disk and quits.
- **Monta all'apertura** (checkbox under each volume): that volume is mounted every time the app opens.
- **Rinomina…** changes the name shown in Finder. The volume's name on the SC101 stays the same.
- **Elimina…** (only on volumes that aren't mounted) deletes the volume and its data, after a confirmation.

## How it works

The app speaks the Z-SAN protocol (UDP port 20001) to find the SC101, read its volume list and read and write sectors. To give Finder a real disk without kernel code, it runs a small NFS server on `127.0.0.1` that exposes the volume as one image file, mounts it with the NFS client built into macOS and attaches the image with `hdiutil`. Details and measurements: [MOUNTING.md](MOUNTING.md).

Speed is limited by the SC101: about 4 MB/s read and 3 MB/s write over Wi-Fi.

## Command line

```text
sc101 list [INTERFACE]
sc101 info [ROOT_IP] [INTERFACE]
sc101 create ROOT_IP NAME SIZE_MB [INTERFACE]
sc101 read VOLUME_IP SECTOR COUNT [INTERFACE]
sc101 bench VOLUME_IP [SIZE_MB] [INTERFACE]
sc101 serve VOLUME [PORT]            NFS bridge only (VOLUME = label or IP)
sc101 mount VOLUME [--format LABEL]  mount as a disk until Ctrl-C (--format ERASES the volume)
SC101_ALLOW_DELETE=1 sc101 delete VOLUME_IP
```

The network interface is detected automatically; pass e.g. `en0` to force one.

## Limitations and safety

- **Keep the app running** while a disk is mounted, and always eject before unplugging the SC101 or turning off the Mac.
- **Never mount the same volume from two computers at once**: Mac OS Extended is not a shared file system and the data would be damaged.
- **Inizializza…** and **Elimina…** destroy the data on that volume. Back up first.
- Volumes created by the old Windows software with NTFS or FAT can be mounted only if macOS can read that format; NTFS is read-only on macOS.
- Tested on one SC101 with firmware 4.23.0. Other Z-SAN devices (e.g. SC101T) may work but haven't been tested.
- The app is signed locally, not notarized: it runs on the Mac that built it.

## Privacy

SC101 Manager collects nothing and sends nothing over the internet. It only talks to the SC101 on your local network and to its own NFS server on `127.0.0.1`. See [PRIVACY.md](PRIVACY.md).

## For developers

```bash
swift build -c release
swift test                       # offline tests only
SC101_LIVE=1 swift test          # + device tests (they write ONLY to a volume labelled "test")
```

- `Sources/SC101Kit`: protocol client (discovery, volume list, resolve, create, delete, pipelined sector I/O), NFS bridge and mounter.
- `Sources/sc101`: command-line tool.
- `Sources/SC101ManagerApp`: SwiftUI app. `App/Info.plist` is its bundle Info.plist.
- `Icon/make_icon.swift` draws the icon; `assets/make_hero.swift` builds `assets/hero.png`.

Live tests write only to a 1 GiB volume labelled `test` (`SC101_TEST_VOL_LABEL`), found by name; without one they are skipped. The create-volume test also needs `SC101_ALLOW_CREATE=1`.

### Facts measured on the real device (2026-11-27, Wi-Fi)

- Max data per request: 16 KB (len_power 14). 32 KB requests time out.
- The macOS default UDP send buffer (9216 B) is too small for 16 KB writes: SO_SNDBUF is raised to 2 MB.
- Read, 64 MB, 16 KB chunks, window 16: 4.15 MB/s (16 MB runs: 4.4 to 5.1 MB/s). Stop-and-wait: 0.6 MB/s.
- Write, 4 MB: 3.1 MB/s with 16 KB chunks, 2.1 MB/s with 4 KB chunks; read-back verified.
- Volume labels written by z-scan are ASCII (not UTF-16).

### Delete volume (reverse-engineered, verified on a test volume)

From Zetera `z-scan.exe` `removePartition`: a bare 28-byte header, command `0x0c`, all other bytes zero (byte 27 low 5 bits = token length / 4, token appended; empty without a password), sent to the **volume's own IP**, UDP 20001. Success: reply `0x04` whose IP at offset 16 is the volume IP; `0x05` = error. z-scan retries 5 times, 1 s apart.

### Rename

No command is known to rename a volume on the SC101, and rewriting its volume table blind could damage other volumes. **Rinomina…** therefore renames the file system (`diskutil rename`), i.e. the name in Finder and `/Volumes`.

## Notes

Unofficial tool, not affiliated with or endorsed by Netgear or Zetera. Netgear and SC101 are trademarks of their owners. The protocol was reimplemented from scratch from observed behavior; no code from other SC101 projects is used. Use it at your own risk and keep backups: the SC101 is old hardware.

## License

[MIT](LICENSE) © Andrea Sportello

---

If this brought your SC101 back to life, a ⭐ on the repository helps other people find it. Bugs and ideas are welcome in the [issues](https://github.com/andrea6687/SC101Manager/issues).
