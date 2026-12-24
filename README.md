# Classic Mac Disc Extractor (CMDE)

A native, Universal (`arm64` + `x86_64`) macOS application written in **100% pure Swift** (**zero (0)** third-party dependencies) for browsing and extracting files from Classic Mac HFS (Mac OS Standard) **and** Hybrid ISO 9660 + HFS CD-ROMs and disc images.

Runs on **macOS 12 Monterey** and newer.

*Human Planned; AI Executed*

I am working on my AI portfolio and wanted to try a few static recomps. I have several Mac educational games from the PowerPC era that I couldn't access on my Macs. After trying established methods, I put my thinking cap on, and worked in Antigravity until this app was built. I have personally tested this on a 2012 MacBook Pro (i7 w/GT650), a 2013 Mac Pro D700, a 2020 MacBook Air M1, and a M4 Mac mini. 

## Features

- **Pure-Swift HFS Filesystem Engine**:

- **Faithful Classic Mac Extraction**:

- **Physical Optical Drive Support**:
  - Live CD/DVD detection.
  - Automatically unmounts auto-mounted ISO 9660 volumes *without ejecting* the disc so the HFS side can be read.
- **Emulator Disc Imaging**:
  - Export clean Classic HFS partition images (`.dsk`) or full logical disc images (`.iso`) .
- **Companion CLI (`cmde-cli`)**:
  - Scriptable `drives`, `inspect`, `list`, `extract`, and `image` commands.


### Opening Prebuilt GitHub Releases on macOS

Prebuilt releases from GitHub are ad-hoc signed rather than notarized with a paid Apple Developer ID. If macOS Gatekeeper warns when opening a downloaded `CMDE.app`, allow it under **System Settings → Privacy & Security**.

### CLI Usage

```bash
build/CMDE.app/Contents/MacOS/cmde-cli inspect /path/to/disc.iso
build/CMDE.app/Contents/MacOS/cmde-cli list /path/to/disc.iso
build/CMDE.app/Contents/MacOS/cmde-cli extract /path/to/disc.iso -o ./Extracted --format native
build/CMDE.app/Contents/MacOS/cmde-cli image /path/to/disc.iso -o ./ClassicMac.dsk
```

## License

Classic Mac Disc Extractor (CMDE) is licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.
