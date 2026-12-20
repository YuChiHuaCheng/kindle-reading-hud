<p align="center">
  <img src="assets/cover-hero-en.jpg" alt="Kindle Reading HUD Cover" width="100%" />
</p>

<h1 align="center">Kindle Reading HUD</h1>

<p align="center">
  <strong>A lightweight, 100% offline real-time reading timer overlay for the stock Kindle reader</strong><br/>
  Keep Amazon's native reader while displaying "Today · Session" reading time centered in the footer using crisp GL16 e-ink rendering
</p>

<p align="center">
  <img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-black.svg" />
  <img alt="Kindle Tested" src="https://img.shields.io/badge/Tested-KPW4%20%2F%20FW%205.18.1%20(armhf)-333333.svg" />
  <img alt="Zero Network" src="https://img.shields.io/badge/Offline-100%25%20Local-555555.svg" />
  <a href="#sponsor"><img alt="Buy Me a Coffee" src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Sponsor-FFDD00?style=flat&logo=buymeacoffee&logoColor=FFDD00&labelColor=222222" /></a>
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

---

## Preview

<p align="center">
  <img src="assets/kindle-preview-en.jpg" alt="Kindle Reading HUD Preview" width="460" />
</p>

- **Native-Grade Footer Placement**: Centered in the bottom footer line aligned with the native reading progress on the left and percentage on the right. Background masking dynamically fits the exact text width (`padding=VERTICAL`), never overlapping book body text or wide progress strings on KPW5/KPW6.
- **Crisp E-Ink Rendering**: Drawn via `FBInk` with the **`GL16`** 16-level grayscale waveform (zero full-screen black flash). Automatically selects **`Amazon-Ember-Bold.ttf`** (`27px`) on English Kindles and **`STHeitiBold.ttf`** (`23px`) on Chinese Kindles, calibrated to match native footer baselines.
- **Zero Overlay Bleed**: Checks the top `MapState=IsViewable` X11 window Z-order so menus, `Aa` font settings, dictionary popups, library view, and lock screen never get painted over.

---

## Key Features

| Feature | Description |
|---|---|
| **Automatic EN / ZH Localization** | Defaults to `HUD_LANG="auto"` (reads `/var/local/system/locale` → LIPC → framework prefs). Renders `Today 1h 26m · Session 32m` with `Amazon-Ember-Bold` (`27px`) on English systems and `今日 1h 26m · 本次 32m` with `STHeitiBold` (`23px`) on Chinese systems. Language, font, size, labels, and baseline can all be customized in `config.conf`. |
| **Tap Footer to Hide / Show** | Tap directly on the bottom-center HUD text while reading to hide or restore the overlay in place (works in both portrait and landscape, avoids the bottom-left native progress tap zone; background timing stays ON while hidden). |
| **Portrait / Landscape & Dark Mode** | Automatically recalculates footer coordinates and redraws after Kindle finishes landscape/portrait reflow — no need to re-open the book. Native Dark Mode automatically renders white-on-black via EPDC hardware inversion. |
| **Cross-Firmware & Multi-Device Ready** | Pure POSIX Shell with zero ABI lock-in (works on both `armel` and `5.16.3+ kindlehf`). Multi-path `fbink` discovery, accurate touchscreen detection (excluding i2c power buttons), DPI-tier auto-scaling (`167 / 212 / 300 PPI`), and `hud-ctl.sh diag` diagnostic reports. |
| **Dual Data Sources (Auto Fallback)** | ① **Companion Mode**: Automatically detects `/mnt/us/reading-time/reading-time.tsv` from [kindle-reading-records-enhanced](https://github.com/L-1116/kindle-reading-records-enhanced) in read-only mode, adds real-time in-memory increments, and reconciles on every upstream flush via `stat` change detection.<br>② **Standalone Mode**: Works out of the box without any other plugin, saving daily totals to `/mnt/us/reading-hud/daily.tsv`. |
| **Session Timer & Idle Auto-Pause** | Short dictionary lookups or menu checks do not reset your session; leaving the reader or sleeping for **10 minutes** (configurable) resets the session timer. **5 minutes** without a touch pauses timing automatically (safely disabled if no touchscreen device is found). |
| **Fast Touch-Driven Redraw** | Keeps a persistent read descriptor on the touchscreen device (`/dev/input/event*` or `/dev/input/touch`) for ~0.35s post-turn redraws without dropped events; while idle on a page, refreshes only on minute changes. |
| **Sleep-Friendly & Flash-Safe** | Suspends at 0% CPU via `lipc-wait-event` during screensaver/suspend. High-frequency runtime state lives in RAM (`/tmp/reading-hud/`) to protect eMMC flash; includes USB remount guards, same-day monotonic guards, write-failure retry, and midnight rollover retry. |
| **Upstart AutoStart** | One-tap library script installs `/etc/upstart/reading-hud.conf` (`start on framework_ready`) with strict write / `mntroot ro` / `initctl status` verification. |

---

## Requirements

1. **Jailbroken Kindle** with root shell access (`mntroot` and `/sbin/initctl`).
2. **Script Launcher** (either one):
   - **SH Integration (recommended)** — run `/mnt/us/documents/*.sh` directly from the Kindle library (bundled with WinterBreak / AdBreak / Monolithic `jb.sh`);
   - or **KUAL** (`extensions/reading-hud/menu.json` is included).
3. **FBInk installed on device** — auto-discovered from `PATH`, `/mnt/us/libkh/bin/fbink`, `/mnt/us/linkss/bin/fbink`, `/mnt/us/extensions/MRInstaller/bin/*/fbink`, `/mnt/us/koreader/fbink`, or set manually via `FBINK_PATH`.
4. **Stock Kindle CLI tools**: `lipc-get-prop`, `lipc-wait-event`, `xwininfo`, `awk`, `hexdump` (pre-installed on Kindle firmware).
5. **(Optional)** [L-1116/kindle-reading-records-enhanced](https://github.com/L-1116/kindle-reading-records-enhanced) if you also want monthly heatmaps and per-book reading history.

### Device Verification

| Device | Firmware | ABI | Jailbreak / Launcher | Status |
|---|---|---|---|---|
| **Kindle Paperwhite 4 (10th Gen)** | `5.18.1` | `kindlehf` (`armv7l`) | `Monolithic jb.sh` + `sh_integration` | ✅ Fully verified (EN & ZH, portrait & landscape, dark mode, tap-to-hide, Upstart autostart) |

---

## Installation

### Option 1: Manual Install from GitHub Releases

1. Download the latest archive (e.g., `kindle-reading-hud-v1.3.0.zip`) from **Releases** and unzip it.
2. Connect your Kindle via USB and copy the extracted folders to your Kindle root (`/mnt/us/`):
   - `extensions/reading-hud/` → `Kindle/extensions/reading-hud/`
   - `reading-hud/config.conf` → `Kindle/reading-hud/config.conf` *(skip if upgrading to keep your existing settings)*
   - `documents/reading-hud-start.sh`, `reading-hud-stop.sh`, `reading-hud-install-autostart.sh` → `Kindle/documents/`
3. **Safely eject** your Kindle and wait a few seconds for the scripts to appear in your library.

### Option 2: macOS One-Command Deploy Script

With your Kindle mounted at `/Volumes/Kindle`, run from the repository root:

```sh
# First-time install (includes AutoStart installer script)
INSTALL_AUTOSTART_ENTRY=1 sh deploy.sh /Volumes/Kindle

# Routine upgrade (preserves existing config.conf and daily.tsv)
sh deploy.sh /Volumes/Kindle
```

---

## Usage & AutoStart

1. **Enable AutoStart (one-time, recommended)**:  
   Tap **`Reading HUD - AutoStart`** in your Kindle library. A footer toast `HUD AutoStart: OK & RUNNING` confirms `/etc/upstart/reading-hud.conf` is installed and running.  
   > You may delete `documents/reading-hud-install-autostart.sh` afterward; the HUD will start automatically after every reboot.
2. **Start / Stop & Quick Hide**:
   - Tap **`Reading HUD - Start`** or **`Reading HUD - Stop`** in your library anytime (integrated with `initctl` so manual stop stays stopped).
   - While reading, **tap the bottom-center HUD text** to hide or show the overlay without interrupting time tracking.
3. **Diagnostics (optional)**:  
   Run `/bin/sh /mnt/us/extensions/reading-hud/bin/hud-ctl.sh diag` over SSH/terminal to print runtime diagnostics and save a copy to `/mnt/us/reading-hud/diag.txt`.

---

## Configuration

Edit `/mnt/us/reading-hud/config.conf` over USB, safely eject, and tap **`Reading HUD - Start`** to reload:

```sh
# Display language: "auto" (follow Kindle locale) | "zh" | "en"
HUD_LANG="auto"
# Tap bottom-center HUD text to hide/show while reading (1=ON, 0=OFF)
TAP_FOOTER_HIDE=1

# Fonts & sizes (leave empty for automatic DPI-tier & language scaling)
FONT_PATH=""
FONT_PATH_ZH="/usr/java/lib/fonts/STHeitiBold.ttf"
FONT_PATH_EN="/usr/java/lib/fonts/Amazon-Ember-Bold.ttf"
FONT_PX=""
FONT_PX_ZH=""
FONT_PX_EN=""

# Customizable labels (shorten e.g. "Session" -> "Now" if desired)
LABEL_TODAY_ZH="今日"
LABEL_SESSION_ZH="本次"
LABEL_TODAY_EN="Today"
LABEL_SESSION_EN="Session"

# Footer geometry (leave empty for auto-scaling: 300 PPI default ZH bm=8, EN bm=6)
BOT_H=""
BOT_BOTTOM_MARGIN=""
BOT_BOTTOM_MARGIN_ZH=""
BOT_BOTTOM_MARGIN_EN=""

# Background mask: VERTICAL (dynamic text width, recommended) | BOTH | NONE
HUD_PADDING="VERTICAL"
SIDE_MARGIN=120
WAVEFORM="GL16"
PAGE_TURN_DELAY_US=260000

# Timing & data source
UPSTREAM_TSV="/mnt/us/reading-time/reading-time.tsv"
IDLE_PAUSE_SEC=300
SESSION_RESET_SEC=600
```

---

## FAQ

### Bluetooth page turner (e.g. `kindle-hid-passthrough` + `kindle-button-mapper-rs`) stops responding after installation?

The two plugins do not conflict. This typically happens because mounting the Kindle over USB to copy files temporarily unmounts `/mnt/us` (or installing Upstart AutoStart reloads jobs), which can drop the Bluetooth page turner's background service:

- **Fix**: After installing/updating Reading HUD or enabling AutoStart, **reboot your Kindle once** (you can tap `Reading HUD - Stop` first, then reboot). Both plugins will work together normally afterward.
- **Tip**: If your Bluetooth page turner does not inject events through the physical touchscreen node, reading for 5+ minutes without touching the screen may trigger idle auto-pause. If you notice the timer pausing, set `IDLE_PAUSE_SEC=0` in `config.conf`.

---

## Uninstall

1. Tap **`Reading HUD - Stop`** in your library.
2. If AutoStart was installed, run `Reading HUD -> Remove AutoStart (Upstart)` in KUAL or execute `/bin/sh /mnt/us/extensions/reading-hud/bin/hud-ctl.sh uninstall-autostart`.
3. Connect via USB and delete:
   - `extensions/reading-hud/`
   - `reading-hud/`
   - `documents/reading-hud-*.sh`

---

## Project Structure

```text
kindle-reading-hud/
├── assets/                                # README cover, preview & sponsor QR images
├── deploy.sh                              # macOS validation & deployment script
├── package-release.sh                     # Release ZIP builder
├── tests/
│   └── run-tests.sh                       # Local POSIX sh automated regression test suite
├── LICENSE                                # MIT License
├── README.md                              # Chinese documentation
├── README_EN.md                           # English documentation
└── src/
    ├── documents/
    │   ├── reading-hud-start.sh           # Library entry: Start HUD
    │   ├── reading-hud-stop.sh            # Library entry: Stop HUD
    │   └── reading-hud-install-autostart.sh # Library entry: Install Upstart AutoStart
    ├── extensions/reading-hud/
    │   ├── config.xml                     # KUAL extension manifest
    │   ├── menu.json                      # KUAL menu definition
    │   └── bin/
    │       ├── hud-lib.sh                 # Config, dual data source, Z-order/orientation & FBInk drawing
    │       ├── hud-daemon.sh              # Touch-driven daemon, monotonic timer, tap-to-hide & sleep suspend
    │       └── hud-ctl.sh                 # Start/stop, hide/show, diagnostics & Upstart manager
    └── reading-hud/
        └── config.conf                    # User configuration file
```

---

## License & Acknowledgments

- All code in this repository is **100% independently written** and released under the [MIT License](LICENSE).
- **External Dependencies & Credits**:
  - Screen rendering invokes [NiLuJe/FBInk](https://github.com/NiLuJe/FBInk) (GPL-3.0) already installed on your Kindle; this repository does not bundle or redistribute FBInk binaries.
  - Companion mode performs **one-way read-only** reads of `/mnt/us/reading-time/reading-time.tsv` generated by [L-1116/kindle-reading-records-enhanced](https://github.com/L-1116/kindle-reading-records-enhanced), without copying or modifying any of its source code.

---

<a id="sponsor"></a>

## Buy Me a Coffee ☕

This project is free, open-source, and 100% local. If it makes your Kindle reading experience better, a **Star** is always appreciated — and if you'd like to treat me to a cup of coffee, feel free to scan below!

<p align="center">
  <img src="assets/sponsor-wechat.jpg" alt="WeChat Reward QR" height="220" />
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="assets/sponsor-alipay.jpg" alt="Alipay QR" height="220" />
</p>
<p align="center">
  <sub>WeChat Pay (Left) · Alipay (Right)</sub>
</p>
