<p align="center"><img src="docs/icon.png" width="180" alt="LiquidNFS app icon: a glass folder filled with blue liquid"></p>

<h1 align="center">LiquidNFS</h1>

<p align="center">
  <strong>The NFS client for Mac, iPhone and iPad.</strong><br>
  Mount NFSv3 and NFSv4 shares from your NAS in the Finder and the Files app, with one switch.<br>
  Native SwiftUI, Liquid Glass, free and open source.
</p>

<p align="center">
  <a href="https://github.com/NicoNex/LiquidNFS/releases/download/latest/LiquidNFS.dmg"><img alt="Download for Mac" src="https://img.shields.io/badge/Download-Mac%20(.dmg)-0A78D6?style=for-the-badge&logo=apple&logoColor=white"></a>
  <a href="https://github.com/NicoNex/LiquidNFS/releases/download/latest/LiquidNFS.ipa"><img alt="Download for iPhone and iPad" src="https://img.shields.io/badge/Download-iPhone%20%2F%20iPad%20(.ipa)-7B2FBE?style=for-the-badge&logo=apple&logoColor=white"></a>
</p>

<p align="center">
  <a href="https://github.com/NicoNex/LiquidNFS/actions/workflows/release.yml"><img alt="Build status" src="https://github.com/NicoNex/LiquidNFS/actions/workflows/release.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-blue"></a>
  <img alt="macOS 26 or later" src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple">
  <img alt="iOS and iPadOS 26 or later" src="https://img.shields.io/badge/iOS%20%2F%20iPadOS-26%2B-black?logo=apple">
  <img alt="NFS v3 and v4" src="https://img.shields.io/badge/NFS-v3%20%7C%20v4-2ea44f">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white">
</p>

<p align="center"><img src="docs/screenshots/liquid.webp" width="900" alt="LiquidNFS on the Mac: switching an NFS share off and on while the liquid glass reacts, then browsing photos and music with previews"></p>

Your NAS already shares its folders over NFS. Getting to them is the annoying part: on the Mac it takes a server address typed into a dialog or a line in Terminal, and the iPhone and iPad Files app doesn't speak NFS at all.

**LiquidNFS is a free, open source NFS client for macOS, iOS and iPadOS that turns each share into a switch.** Flip it and the folder is in the Finder, or in Files, ready for every app you have. Browse it right in LiquidNFS and you see your photos and films, not just their names. And because each share is a vessel filled to its real level, one look tells you how much room is left.

## See it

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/mac-dark.png">
    <img src="docs/screenshots/mac-light.png" width="900" alt="An NFS share open in LiquidNFS on macOS: file previews below, and the space used shown as a liquid level">
  </picture>
</p>

| Every share has its colour | Set up in seconds |
|:---:|:---:|
| <img src="docs/screenshots/mac-music.png" width="520" alt="A music share on an NFSv3 server, shown as green liquid glass"> | <img src="docs/screenshots/mac-editor.png" width="290" alt="Editing an NFS share: server address, shared path, previews, protocol and connection test"> |

<sub>The shares pictured are made up. Try them yourself, without a server: <code>make demo</code>.</sub>

The liquid isn't a video. It's a Metal shader that bends light through the rim the way Liquid Glass does, splits it into colours, and lets drops break away and melt back in. It leans toward your pointer, stays level when you tilt your iPhone, and holds still if you use Reduce Motion.

## What you get

**On every device**

- **NFSv4 first, NFSv3 when needed.** Automatic mode tries v4, which needs only port 2049, and falls back on its own.
- **It finds your shares.** Type the server's address and tick the folders it offers. NFSv4-only servers don't publish a list, so there you type the path.
- **See the photo, not just its name.** Photos, videos, album covers and PDFs show a preview. LiquidNFS reads the small one cameras hide inside each photo, so a 13 MB picture takes 128 KB of network. On a slow link, switch previews off for that share.
- **It survives network changes.** Move between networks or wake from sleep, and what was mounted reconnects.
- **Errors you can act on.** "Access denied by the server", and what to change on the server, instead of `MNT3ERR_ACCES`.
- **Private.** No account, no analytics, no server of ours. English and Italian.

**On the Mac**

- **A real disk in the Finder.** macOS's own NFS client does the work, so every app sees a normal volume. No root password, no kernel extension.
- **In the menu bar.** Mount, unmount and open shares without opening a window.

**On iPhone and iPad**

- **Inside the Files app.** Open, save, rename and delete from any app that uses Files.
- **Streaming with no download.** Play MP4, MOV, MP3 and other formats iOS supports, and skip anywhere. Read-ahead doubles as you watch, up to 4 MB in flight.
- **Safe saving.** Uploads go to a temporary file and are renamed at the end, so a lost connection never leaves you half a document. If a file changed on both sides, you keep both. Delete a folder and the links inside it go, never what they point to.
- **A widget and a Control Center button.**

## LiquidNFS compared with what's built in

| | LiquidNFS | Finder (⌘K) | Files app |
|---|:---:|:---:|:---:|
| NFS on the Mac | ✅ | ✅ | n/a |
| NFS on iPhone and iPad | ✅ | n/a | ❌ SMB only |
| Lists the server's shares | ✅ | ❌ | ❌ |
| Remounts after a restart or network change | ✅ while the app is running | ❌ | n/a |
| Free space at a glance | ✅ | In Get Info | ❌ |
| Says why a connection failed | ✅ | ❌ | n/a |

## How to mount an NFS share

### 1. Let your devices in

Apps connect from ports above 1023, which many NFS servers refuse until told otherwise.

- **Linux:** add `insecure` to the line in `/etc/exports`, then run `sudo exportfs -ra`.
  ```
  /srv/media  192.168.1.0/24(rw,insecure,no_subtree_check)
  ```
- **Synology:** in the shared folder's NFS permissions, turn on *Allow connections from non-privileged ports*.
- **TrueNAS, Unraid, QNAP and others:** look for "insecure", "non-root mount" or "non-privileged ports".

### 2. Install LiquidNFS

**Mac:** open [LiquidNFS.dmg](https://github.com/NicoNex/LiquidNFS/releases/download/latest/LiquidNFS.dmg) and drag the app to Applications. It isn't notarized by Apple, so the first time, open it, then choose **System Settings → Privacy & Security → Open Anyway**.

**iPhone and iPad:** install [LiquidNFS.ipa](https://github.com/NicoNex/LiquidNFS/releases/download/latest/LiquidNFS.ipa) with [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io). The file is unsigned, and they sign it with your Apple Account.

### 3. Add a folder

Choose **Add Network Folder**, type your server's address, pick a share and save. That's all: it mounts straight away.

## FAQ

### How do I mount an NFS share on a Mac?
Install LiquidNFS, choose *Add Network Folder* and enter the server's address. Pick one of the shares it finds and save. It appears in the Finder, under the *LiquidNFS* folder in your home, and mounts again whenever the app starts.

### Can an iPhone or iPad open NFS shares?
Not by itself: the Files app connects to SMB servers only. LiquidNFS brings its own NFS client and adds each share to Files as a location.

### Does it need root, Terminal or a kernel extension?
No. On the Mac it mounts on a folder you own, which macOS allows without a password. On iOS everything runs inside the app.

### "Operation not permitted" or "Access denied by the server"?
The server is refusing your device. Allow non-privileged ports (step 1) and check that the export includes your device's address. On a VPN such as Tailscale that's usually `100.64.0.0/10`.

### Does it work with an NFSv4-only server?
Yes, on port 2049 alone: no portmapper, no MOUNT service. These servers often publish `/srv/nfs4/media` simply as `/media`. Type either one, and LiquidNFS finds the path the server really uses.

### Which files show a preview?
Photos, PDFs, and the video and audio formats Apple devices can play, such as MP4, MOV, MP3 and FLAC. MKV and WebM show an icon. So do PDFs over 25 MB, and photos over 25 MB that carry no preview of their own. In the Files app, previews cover photos. To turn them off, edit the share and switch off *Show previews*.

### Is LiquidNFS free?
Yes: no price, no subscription, no ads. The code is open under the GPL-3.0.

### Can I choose the user ID?
On iPhone and iPad, set UID and GID under *Advanced*. On the Mac, the server sees your own account's.

### Is Kerberos supported?
Not yet. LiquidNFS uses `AUTH_SYS`, which is what nearly every home NAS uses. It isn't encrypted, so away from home use a VPN.

### Will it run on older systems?
It needs macOS 26, iOS 26 or iPadOS 26, the first with Liquid Glass. The Mac app runs on Apple silicon and Intel.

### What has been tested?
As of December 2026: the Mac app and the NFS engine, with NFSv3 and NFSv4.1 against real servers. The iPhone and iPad app builds on every commit but hasn't been tried on a device yet, and neither have commercial NAS boxes. If you try one, [tell us how it went](https://github.com/NicoNex/LiquidNFS/issues).

## Build from source

The Mac app needs only Apple's Command Line Tools. The iOS app needs Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone --recursive https://github.com/NicoNex/LiquidNFS.git
cd LiquidNFS
make run
```

| Command | What it does |
|---|---|
| `make macos-app` | Mac app → `build/LiquidNFS.app` |
| `make dmg` | Mac disk image → `dist/LiquidNFS.dmg` |
| `make ipa` | iPhone and iPad app, unsigned → `dist/LiquidNFS.ipa` |
| `make run` / `make install` | Build, then open it or copy it to Applications |
| `make demo` | Open the Mac app with made-up shares |
| `make ios-sim` | Run in the iOS simulator with made-up shares |
| `make test` / `make test-nfs` | Unit tests / the same, against a local NFS server (needs Go) |
| `make screenshots` | Retake the pictures above |

To sign with your own Developer ID: `make dmg SIGN_ID="Developer ID Application: …"`.

Built on macOS 27, the app takes on its newest Liquid Glass. The download above is built with the macOS 26 SDK.

## How it works

```
Mac      LiquidNFS ──▶ mount_nfs ──▶ macOS kernel NFS client ──TCP──▶ your server
iOS      Files app ──▶ File Provider extension ──▶ NFSKit ──▶ libnfs ──TCP──▶ your server
         LiquidNFS ──▶ streaming player ─────────────┘
```

- **`Sources/NFSKit`**: the NFS engine over [libnfs](https://github.com/sahlberg/libnfs). Transfers run in parallel over one connection, so bandwidth sets the speed rather than latency.
- **`Sources/App`**: the SwiftUI app for all three platforms, with the Metal liquid.
- **`Sources/FileProvider`**: the Files app extension. SQLite gives every file a lasting identity, which NFS paths don't have.
- **`Sources/Widgets`**: the widget and the Control Center button.

On Android? Meet its sibling, [VibeNFS](https://github.com/NicoNex/VibeNFS).

## Contributing

Issues and pull requests are welcome, above all reports from real NAS hardware: say which server, which NFS version and what you saw. Run `make test` first.

## License

[GNU General Public License v3.0](LICENSE). Built on [libnfs](https://github.com/sahlberg/libnfs) by Ronnie Sahlberg, LGPL-2.1-or-later.
