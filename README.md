# SC101 Manager

> ⚠️ **Alpha software.** Experimental and in early development: it may contain bugs and cause data loss. Use it at your own risk and always back up first. Provided "as is", without warranty of any kind (see [LICENSE](LICENSE)).

🇮🇹 [Versione italiana](README.it.md)

**Use your old Netgear SC101 on a modern Mac, as a normal disk in Finder.**

![SC101 Manager window showing the SC101 device, its disk space and a mounted volume](assets/hero.png)

The Netgear SC101 (Zetera Z-SAN) is a network storage box whose official software stopped working years ago. SC101 Manager talks to it directly over the local network and mounts its volumes in Finder on current macOS, **without a kernel extension** and without administrator rights.

- Find the SC101 on your network and see its disk space and volumes.
- **Mount** a volume: it shows up in Finder like an external drive, read and write.
- **Create**, **initialize** (format as Mac OS Extended) and **delete** volumes.
- **Menu bar icon** to mount, open and eject without opening the window.
- **Mount on launch**: chosen volumes are mounted as soon as the app opens.
- **Rename** the disk as it appears in Finder, and rename the volume on the SC101.
- **Passwords** like Netgear's Storage Central Manager: read and write passwords per volume, the admin password, protected volumes mounted without retyping.
- **Disk settings**: disk name, standby time, admin password. **Shared** flag per volume.
- **Add capacity** to a volume from free space, and **mirroring** (see the note below).
- `sc101` command-line tool for the same operations, plus read and speed tests.

> [!WARNING]
> **Not fully tested.** **Mirroring** has never been tried on an SC101 with two disks: it was tried only with one disk, where it gives no protection. **Aggiungi capacità…** and **Mirroring…** were tested from the command line on a scratch volume; their buttons in the app have not been tried yet. Back up the volume before using them.

## Screenshots

| Main window | Rename |
|---|---|
| ![Main window: device with Impostazioni disco, a mounted volume, and a volume made of 2 pieces with a mirror and the … menu](assets/main-window.png) | ![Rename sheet with the new disk name](assets/rename-sheet.png) |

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
- **Rinomina…** changes the name shown in Finder. **Proprietà…** (on an ejected volume) changes the volume's name on the SC101, its read and write passwords and the **Condiviso** (shared) flag.
- **Impostazioni disco…** changes the disk name, the standby time (never, or 10 to 480 minutes) and the admin password. The factory admin password is `password`; holding the SC101's reset button for more than 8 seconds restores it. If the admin password was changed elsewhere, the app shows **Accedi…**.
- Password-protected volumes show a lock. The app reads their passwords from the SC101 with the admin password, so they mount like any other volume.
- **Elimina…** (only on volumes that aren't mounted) deletes the volume and its data, after a confirmation.
- The **…** menu of an ejected volume has **Aggiungi capacità…** (add capacity) and **Mirroring…**, as in Netgear's software:
  - **Aggiungi capacità…** adds a piece of free space at the end of the volume. The app then mounts it and enlarges the Mac disk on it; the data stays. Tested on a scratch volume.
  - **Mirroring…** makes a second copy of the volume, copies the data onto it and keeps both copies the same from then on; if one copy fails, reads come from the other. It only protects you on an SC101 with **two disks**: with one disk the copy sits on the same disk. Tested only on a one-disk SC101 (both copies were identical after writing); **not tested on a two-disk SC101**.

## How it works

The app speaks the Z-SAN protocol (UDP port 20001) to find the SC101, read its volume list and read and write sectors. To give Finder a real disk without kernel code, it runs a small NFS server on `127.0.0.1` that exposes the volume as one image file, mounts it with the NFS client built into macOS and attaches the image with `hdiutil`. Details and measurements: [MOUNTING.md](MOUNTING.md).

Speed is limited by the SC101: about 4 MB/s read and 3 MB/s write over Wi-Fi.

## Command line

```text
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
sc101 mirror ROOT_IP VOLUME          add a mirror copy (not tested on a two-disk SC101)
SC101_ALLOW_DELETE=1 sc101 delete VOLUME_IP
```

The network interface is detected automatically; pass e.g. `en0` to force one. `SC101_ADMIN_PW` is the admin password (default `password`); `SC101_READ_PW` and `SC101_WRITE_PW` are a protected volume's passwords for `read`, `bench`, `delete`, `serve` and `mount`.

## Limitations and safety

- **Keep the app running** while a disk is mounted, and always eject before unplugging the SC101 or turning off the Mac.
- **Never mount the same volume from two computers at once**: Mac OS Extended is not a shared file system and the data would be damaged.
- **Inizializza…** and **Elimina…** destroy the data on that volume. Back up first.
- Volumes created by the old Windows software with NTFS or FAT can be mounted only if macOS can read that format; NTFS is read-only on macOS.
- Not done: firmware upload (4.23.0 is the last release, and a failed upload can brick the device). **Mirroring** has not been tried on an SC101 with two disks, and the **Aggiungi capacità…** and **Mirroring…** buttons in the app have not been tried yet (the same operations were tested from the command line).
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

- `Sources/SC101Kit`: protocol client (discovery, volume list, resolve, create, delete, pipelined sector I/O, passwords and administration in `SC101Admin.swift`), NFS bridge and mounter.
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

### Passwords and administration (verified 2026-11-28, firmware 4.23.0)

- **Token:** a password travels as its plain bytes, zero-padded to a multiple of 4, right after the 28-byte header; byte 27 low 5 bits = its length in 4-byte words. Replies echo the token, so their payload starts at `28 + (reply[27] & 0x1f) * 4`. A volume with passwords answers GET only with its read token and PUT/delete only with its write token; a wrong token gets no reply.
- **`0x26` authenticate:** to a root, checks the admin password; to a volume, its write password. `0x04` = right, `0x05` = wrong.
- **`0x14` / `0x17` read volume record** (`0x17` also locks it): sent to the root, header IP = volume IP, admin token. Reply `0x18` with a 512-byte record: name (UTF-8) at 0, volume id at `0x80`, read-token length in words at `0xc3` (low 5 bits) and token at `0xc4`, write token the same at `0x143`/`0x144`, attribute flags at `0x1de` (owned 1, shared 2, more spans 4, written 8, more stripes `0x10`).
- **`0x15` write volume record:** after a `0x17`, same header, len_power 9, the 512-byte record. Name and passwords change at once.
- **`0x28` SetDiskInfo:** to the root, admin token, 512 bytes: `u32` 1 at 0 + UTF-16LE label at 4; `u16` 1 at `0x84` + new admin token (length in words at `0x87`, token at `0x88`); `u32` 1 at `0x104` + standby minutes (`u16`) at `0x10a`. GET of root sector 0 shows the standby minutes at payload `0xc0`.
- **Create volume** accepts passwords: read-token length in words at `0x5c`, token at `0x5d`; write token at `0xdd`/`0xde`.

### Add capacity and mirroring (from ZSANAPI.dll; span verified 2026-11-28 on a scratch volume)

- The SC101 only knows partitions. A plain volume is one partition named with a UUID. **Add capacity** creates more partitions with the same label and passwords, named `<uuid>.s1`, `<uuid>.s2`, …; the client joins them end to end. A **mirror** is `<uuid>.m1` (and `<uuid>.m1.s1`, … for each piece); the client writes to both copies. Name parts are `.`-separated in any order: `.m<N>` mirror, `.s<N>` span, `.r<a>,<b>` stripe. Partitions with an explicit name are created with the usual create-volume PUT (name at payload 0).
- **`0x12` SetAttributes:** sent to the partition's own IP with its write token, followed by the 16-byte attribute block (record bytes `0x1d0`–`0x1df`); ack `0x04`. Every piece but the last gets the MORE_SPANS flag (byte `0xe` of the block, value 4).
- After adding a piece, the GPT's backup header is still at the old end of the disk. The app moves it to the new end before attaching the disk, then grows the last partition with `diskutil resizeVolume` to an exact size (`R` stops short on small disks).

**Rinomina…** renames the file system (`diskutil rename`); **Proprietà…** renames the volume on the SC101 (record write).

## Notes

Unofficial tool, not affiliated with or endorsed by Netgear or Zetera. Netgear and SC101 are trademarks of their owners. The protocol was independently reimplemented by observing network traffic and analyzing the original Zetera tools for interoperability; no code was copied from those tools or from other projects. Use it at your own risk and keep backups: the SC101 is old hardware.

## License

[MIT](LICENSE) © Andrea Sportello

---

If this brought your SC101 back to life, a ⭐ on the repository helps other people find it. Bugs and ideas are welcome in the [issues](https://github.com/andrea6687/SC101Manager/issues).
