<p align="center">
  <img src="docs/images/icon.png" width="120" height="120" alt="Folio App Icon" />
</p>

<h1 align="center">Folio</h1>

<p align="center">
  <strong>Give every window a sense of touch.</strong><br/>
  100% offline, 120 Hz Metal window animations for macOS — 40 handcrafted GPU shaders, zero telemetry, built-in Shader Studio.
</p>

<p align="center">
  <a href="https://github.com/lw1912190101/folio/releases/latest"><strong>Download Latest Release (.dmg / .zip)</strong></a> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="docs/EFFECTS.md">Write Custom Shaders</a>
</p>

---

<p align="center">
  <img src="docs/images/overview-dark.png" width="820" alt="Folio Studio Overview (Dark Mode)" />
</p>

<p align="center">
  <img src="docs/images/effects-dark.png" width="405" alt="Folio Effects Gallery (Dark Mode)" />
  <img src="docs/images/effects-light.png" width="405" alt="Folio Effects Gallery (Light Mode)" />
</p>

## Highlights

- **40 Handcrafted Built-in Metal Effects** (all validated under 8 ms/frame at Retina 2560×1600):
  - **29 Closing / Quit / Minimize Effects**: Piano Fall, Petal Breeze, Selvedge, Bookfall, Drypoint, Plumb, Marquetry, Venetian, Ink Wash, Aperture, Folio Curl, Prism Split, Tile Flip, Sandfall, Origami Fold, Burn, Water Ripple, Warp Drive, Old TV, Pixel Dissolve, ASCII Matrix, Glitch, Black Hole, Dust, Shatter, Sticker Peel, Confetti, Melt, Vacuum.
  - **11 Opening Effects** (zero-sample, 0 ms capture latency): Fireflies, Gilded Edge, Register, Viewfinder, Morning Dew, Horizon, Soft Bloom, Neon Scan, Arrival Ripple, Glint, Sparkle.
- **Zero-Gap Seamless Handoff**: Pre-stages a pixel-identical, Display P3-matched Frame 0 atomically via `CATransaction` before releasing `⌘Q` / `⌘W` / traffic-light clicks, paired with an 8 ms non-blocking vanish watcher and hidden-on-close (`orderOut`) support for WeChat, Telegram, Mail, Music, and Electron apps.
- **Studio UI**: Modern 4-tab macOS interface (`Overview`, `Effects`, `Rules`, `System`) with interactive 2×2 live Retina event cards, one-click Style Presets (*Tactile Craft*, *Sci-Fi & Neon*, *Playful & Vivid*, *Full Shuffle*), speed presets, and full Light/Dark mode polish.
- **Built-in Metal Shader Studio**: Create, drag-and-drop import, edit, export, validate, and GPU-benchmark `.metal` shaders inside Folio — complete with a live Metal prelude cheatsheet, unsaved-change protection, and instant hot-reload (`⌘S` / `⌘R`).
- **Power-User Controls**:
  - Global toggle shortcut (`⌃⌥⌘F`) with subtle non-activating frosted HUD feedback
  - Temporary Pause (`30m / 1h / 3h`) & Launch at Login
  - Per-App Custom Effects & drag-and-drop Excluded Apps
  - Smart conditions: Reduce Motion, Skip Full-Screen Windows, Auto-Pause in Low Power Mode, Min Window Size
  - Multi-core parallel shader compilation, live Engine Diagnostics, Metal GPU Benchmark runner, Snapshot VRAM Cache inspector, and JSON Config Export/Import
- **Local-First & Private**: Zero telemetry, zero accounts, zero background network polling. Window snapshots stay strictly in memory, and network access is used only when you manually click **Check for Updates** (GitHub Releases).

### Effect Showcase

<p align="center">
  <img src="docs/images/showcase-closing.png" width="820" alt="Closing Effects Contact Sheet" />
</p>

<p align="center">
  <img src="docs/images/showcase-opening.png" width="820" alt="Opening Effects Contact Sheet" />
</p>

## Installation

### Download Pre-built App

1. Download **`Folio-*-macOS-universal.dmg`** (or `.zip`) from [GitHub Releases](https://github.com/lw1912190101/folio/releases/latest).
2. Drag **`Folio.app`** into **`/Applications`**.
3. On first launch (since the binary is not Apple-notarized), clear the quarantine attribute if macOS prompts:
   ```sh
   xattr -cr /Applications/Folio.app
   open /Applications/Folio.app
   ```

### Build from Source

Requires macOS 14+ and Swift 6 / Xcode Command Line Tools.

```sh
git clone https://github.com/lw1912190101/folio.git && cd folio
scripts/build-app.sh
open build/Folio.app
```

In-place update preserving permissions (when signed with a stable local certificate):

```sh
scripts/update-app.sh
```

Package distributable `.dmg`, `.zip`, and `SHA256SUMS.txt`:

```sh
scripts/package-release.sh
```

## Permissions

| Permission | Purpose |
| --- | --- |
| **Accessibility** (Required) | Detects windows opening, closing, and minimizing; briefly holds `⌘W` / `⌘Q` / `⌘M` and close-button clicks to grab the last frame and pre-stage seamless handoff. |
| **Screen Recording** (Optional) | Captures the real Display P3 window surface for animations. Without it, Folio animates a frosted card with the app icon. |

## Writing Custom Effects

Drop any `.metal` file into `~/Library/Application Support/Folio/Effects/` (or drag & drop directly onto the Effects gallery). See [docs/EFFECTS.md](docs/EFFECTS.md) for the shader contract and helpers. Existing custom `.metal` files from legacy `Exit/Effects` are automatically migrated on first launch; the `constant Exit& u` shader API remains 100% compatible.

Developer CLI tools:

```sh
build/Folio.app/Contents/MacOS/Folio --check                     # Compile all shaders in parallel
build/Folio.app/Contents/MacOS/Folio --validate                  # Validate start/end frames & GPU budget
build/Folio.app/Contents/MacOS/Folio --bench                     # Benchmark GPU ms/frame at Retina size
build/Folio.app/Contents/MacOS/Folio --render-sheet out.png      # Render contact sheet PNG
```

## License

MIT — see [LICENSE](LICENSE).
