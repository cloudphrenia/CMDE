# Classic Mac Disc Extractor (CMDE)

### *Human Planned; AI Executed*

I am working on my AI portfolio and wanted to try a few static recomps. I have several Mac educational games from the PowerPC era that I couldn't access on my Macs. After trying established methods, I worked in Antigravity until this app was built. 

A native, Universal (`Apple Silicon` + `Intel`) macOS application written in **100% pure Swift**  with **zero (0)** third-party dependencies, for browsing and extracting files from Classic Mac HFS (Mac OS Standard) **and** Hybrid ISO 9660 + HFS CD-ROMs and disc images.

Runs on **macOS 12 Monterey** and newer. I have personally tested this on a 2012 MacBook Pro (i7 w/GT650), a 2013 Mac Pro D700, a 2020 MacBook Air M1, and a M4 Mac mini. 

## Features

- **Pure-Swift HFS Filesystem Engine**

- **Faithful Classic Mac Extraction**

- **Physical Optical Drive Support**:
  - Live CD/DVD detection.
  - Automatically unmounts auto-mounted ISO 9660 volumes *without ejecting* the disc so the HFS side can be read.
- **Emulator Disc Imaging**:
  - Export clean Classic HFS partition images (`.dsk`) or full logical disc images (`.iso`) .
- **Companion CLI (`cmde-cli`)**:
  - Scriptable `drives`, `inspect`, `list`, `extract`, and `image` commands.

## Screenshots
<img width="1802" height="962" alt="Screenshot 2026-12-24 at 6 27 39 PM" src="https://github.com/user-attachments/assets/984ca802-7387-411c-b60d-160235d47b6c" />
<img width="1802" height="962" alt="Screenshot 2026-12-24 at 6 27 52 PM" src="https://github.com/user-attachments/assets/f9aeef6d-6930-4453-8ac2-029905b1bd02" />
<img width="1802" height="962" alt="Screenshot 2026-12-24 at 6 28 02 PM" src="https://github.com/user-attachments/assets/dbe2ad57-4dac-4a3b-8c80-2289056d9479" />
<img width="1802" height="962" alt="Screenshot 2026-12-24 at 6 28 12 PM" src="https://github.com/user-attachments/assets/a8092efd-aca7-4d08-b3bf-44948eb6f7e3" />
<img width="1413" height="988" alt="Screenshot 2026-12-26 at 12 45 45 AM" src="https://github.com/user-attachments/assets/717cb1db-8289-4a90-93a5-3ac1c369ed51" />

## Opening Prebuilt GitHub Releases on macOS

Prebuilt releases from GitHub are ad-hoc signed rather than notarized with a paid Apple Developer ID. If macOS Gatekeeper warns when opening a downloaded `CMDE.app`, allow it under **System Settings → Privacy & Security**.

## CLI Usage

```bash
build/CMDE.app/Contents/MacOS/cmde-cli inspect /path/to/disc.iso
build/CMDE.app/Contents/MacOS/cmde-cli list /path/to/disc.iso
build/CMDE.app/Contents/MacOS/cmde-cli extract /path/to/disc.iso -o ./Extracted --format native
build/CMDE.app/Contents/MacOS/cmde-cli image /path/to/disc.iso -o ./ClassicMac.dsk
```

## License

Classic Mac Disc Extractor (CMDE) is licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.
