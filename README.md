<p align="center">
  <img src="docs/images/icon.png" width="120" height="120" alt="Folio App Icon" />
</p>

<h1 align="center">Folio</h1>

<p align="center">
  <strong>Give every window a sense of touch.</strong><br/>
  Local Metal window animations for macOS with 40 effects, 50 adjustable parameters and a built-in shader editor.
</p>

<p align="center">
  <a href="#installation"><strong>Install or update the local build</strong></a> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="docs/EFFECTS.md">Write Custom Shaders</a>
</p>

---

<p align="center">
  <img src="docs/images/overview-dark-en.png" width="820" alt="Folio Studio Overview (Dark Mode)" />
</p>

<p align="center">
  <img src="docs/images/effects-dark.png" width="405" alt="Folio Effects Gallery (Dark Mode)" />
  <img src="docs/images/effects-light.png" width="405" alt="Folio Effects Gallery (Light Mode)" />
</p>

## Highlights

- **40 Handcrafted Built-in Metal Effects** (all validated under 8 ms/frame at Retina 2560×1600):
  - **29 Closing / Quit / Minimize Effects**: Piano Fall, Petal Breeze, Selvedge, Bookfall, Drypoint, Plumb, Marquetry, Venetian, Ink Wash, Aperture, Folio Curl, Prism Split, Tile Flip, Sandfall, Origami Fold, Burn, Water Ripple, Warp Drive, Old TV, Pixel Dissolve, ASCII Matrix, Glitch, Black Hole, Dust, Shatter, Sticker Peel, Confetti, Melt, Vacuum.
  - **11 Opening Effects** (zero-sample, 0 ms capture latency): Fireflies, Gilded Edge, Register, Viewfinder, Morning Dew, Horizon, Soft Bloom, Neon Scan, Arrival Ripple, Glint, Sparkle.
- **Window handoff** checks effect availability, exclusions, size and full-screen rules before capture. An 8 ms visibility watcher and accessibility notifications can both start playback. When focus changes, only a still-visible window loses its staged frame.
- **Tabbed apps** receive plain `⌘W` immediately. Folio recognizes common browsers, editors, Finder, terminals and windows reporting multiple accessibility tabs. Add other apps under Rules → Snapshot Capture → Pass ⌘W through immediately. The close button, `⇧⌘W` and `⌘Q` keep their normal rules.
- **Minimizing** always passes through. Presets leave extra minimize animations off. Existing manual selections are preserved. If enabled, Folio uses a cached image and skips delayed notifications matched to a recent minimize input.
- **Gallery previews** use cached images until you hover. The shared preview clock stops when no live preview is visible.
- **Studio** lets you choose an effect for each window event and preview it against an illustrated landscape. Hover over a print to preview the animation or click to play it on screen. Four illustrated presets set effects and shuffle pools while keeping your playback speed by default.
- **Built-in Metal Shader Studio**: Create, drag-and-drop import, edit, export, validate, and GPU-benchmark `.metal` shaders inside Folio — complete with a live Metal prelude cheatsheet, unsaved-change protection, and instant hot-reload (`⌘S` / `⌘R`).
- **Power-User Controls**:
  - Global toggle shortcut (`⌃⌥⌘F`) with subtle non-activating frosted HUD feedback
  - Temporary Pause (`30m / 1h / 3h`) & Launch at Login
  - Per-App Custom Effects & drag-and-drop Excluded Apps
  - Smart conditions: Reduce Motion, Skip Full-Screen Windows, Auto-Pause in Low Power Mode, Min Window Size
  - Multi-core parallel shader compilation, live Engine Diagnostics, Metal GPU Benchmark runner, Snapshot VRAM Cache inspector, and JSON Config Export/Import
- **Local processing**. Folio drops stored snapshots and pending captures when it detects loss of screen recording access. Quitting a multi-window app waits for the frontmost window and reuses fresh matching background captures.
- **Multiple displays** use one animation timeline and canvas with native scaling per display.
- **Controls** in the gallery let you scrub an effect, replay it at the current speed and reset its parameters. Parameters and per-app choices for each event travel with settings exports.
- **Matching effect files** in the System pane lets you choose the bundled or user source. Automatic selection recognizes 1.2.1 originals by ID and content and preserves edits.


### Effect Showcase

<p align="center">
  <img src="docs/images/showcase-closing.png" width="820" alt="Closing Effects Contact Sheet" />
</p>

<p align="center">
  <img src="docs/images/showcase-opening.png" width="820" alt="Opening Effects Contact Sheet" />
</p>

## Installation

### Locally signed release

The local 1.7.2 release supports Apple silicon and Intel on macOS 14 and later. It has not been published on GitHub. Use packages built on the original signing Mac.

1. Verify the package source and SHA-256 checksum. Open the DMG or extract the ZIP. Quit any previous version, then drag Folio into Applications.
2. This self-signed build has no Apple notarization. If macOS cannot verify the developer, confirm the source and checksum before following [Apple’s instructions](https://support.apple.com/guide/mac-help/mh40617/mac) for Open Anyway.
3. Review Accessibility and Screen Recording in the System pane on each Mac. First use, a signing migration or changes in system policy may require consent. Installation requires no certificate or private key import.

### Updating several Macs

Place one signed `Folio-X.Y.Z-macOS-universal.zip` in a shared folder. Keep its filename. Each Mac running a matching signed build of Folio 1.3.0 or later can select that folder in System → Software Updates, then check manually or opt in to checking at launch. You can also choose a local ZIP or Folio.app on a mounted disk image. The GitHub check is a separate manual action.

Folio stages and checks both architectures, the original certificate, identifier, designated requirement and increasing version and build numbers. After confirmation it backs up the app, restores and checks a copy, then atomically swaps bundles. Folio 1.6.0 requires a responsive main loop and all 40 bundled Metal effects within 45 seconds. Its updater observes the new app for 15 more seconds and retries an early crash once. Updates initiated by 1.3.0 use its original 3-second observation window. Otherwise Folio attempts to restore the original. The Applications folder must be writable and on the same volume as Application Support.

Success dates persist per folder across launches and wake. An incomplete latest ZIP is retried after 30 seconds, 2 minutes and 10 minutes when automatic checks are enabled. In 1.6.0, optional checks every 24 hours still require confirmation to install. Version History lists managed backups and can restore a verified previous local release starting at 1.3.0. This keeps current preferences. Settings.json can be imported separately. The latest three managed backups are kept. Older intact managed folders go to the Trash. Keep separate backups of user shaders.

### Profiles, scenes and multiple Macs

Save up to 50 profiles with speed, effects, shuffle, parameters and app rules. Switch from the menu bar. Settings v4 includes profiles and older backups preserve them. The shader editor saves local recovery drafts and checks for pending edits before leaving, quitting or installing updates.

In Profiles & Sync choose a single sender and a shared folder you trust. Select Receive on each other Mac. Transfer manually once before enabling automatic sync. The plain-text Folio-Motion-v1.json contains selected fields only. Profiles include their own app rules. Permissions, keys, images, performance mode and scene preferences stay local. A changed sender, local edits and incoming shader changes require review. Changed shaders are compiled before installation. Local-only files are preserved. SyncBackups keeps manual backups and the last ten unchanged automatic settings snapshots.

Enable individual scenes in Rules. Gaming and sharing can pause effects. Battery takes priority over a fast external display. Player detection uses the foreground app and output activity without recording audio. Sharing uses mirroring and app activity. Pause manually for browser meetings. Scenes and sync default to off.

Normal launches compile assigned and shuffle effects on demand. Updates verify all bundled effects. Closing Studio releases idle resources. Balanced evaluates at least eight frames and recent similar workloads, prioritizing foreground effects in bursts. Diagnostics include first-frame presentation and observed handoff latency plus a 60-second history.

### Exits and previews in 1.7.2

- Enable both precise capture and on-demand refresh in Rules & Scenes to prepare eligible surface effects near the close controls or after a burst of edits. Hints stop for particle-only configurations, pressure and pauses. Pointer paths are never stored.
- Unstaged surface closes can reuse quiet frames up to 4 seconds old, or 5.5 seconds with matching sparse samples at least 250 ms apart. Detected edits, scrolling and changed samples keep the 1-second limit. Geometry mismatches and delays of 45 ms or more still trigger fallback. Sparse samples can miss local changes. Close History distinguishes played and skipped effects and shows available capture timing, frame age and reasons.

- Built-in Confetti and Petal Breeze render at the former window position without holding input for a screenshot. Burn, Dust and Water Ripple use a window image only for a staged handoff, otherwise they draw their own sparks, dust or ripples.
- Folds and other surface transformations can use a timely, valid frame. Missing, stale or late frames fall back to particles. Turn on Lightweight Exits in the menu bar or Settings → Preferences to skip all close, quit and minimize captures. Opening effects and explicit self-checks are separate.
- Select an event to scrub its preview or adjust its speed. Existing installations keep their previous rate. Changing the default resets individual rates. Search or favorite effects in the library. Close History shows recent activity in memory without storing window images.
- Settings backup version 5 still imports versions 1–4. Per-event rates travel with Speed. Favorites and Lightweight Exits stay local. Older receivers may use only the default rate.

### Performance

Window handoff prepares the first frame asynchronously. Recent capture and scheduling delays can shorten the input hold. Background animations adapt their resolution to aggregate load. Studio compiles visible previews on demand. Idle tracking backs off and validates stale window records before removing them. Snapshots, render surfaces, stand-ins and thumbnails share a soft budget. It does not limit total process memory.

Set a local performance mode per foreground app in Rules. Pause rules and the battery-saving scene take priority. Diagnostics offers a self-check, cache cleanup, presentation samples and live GPU costs by effect. Hourly and daily charts use minute buckets in memory and reset at launch. The optional sync receiver checks merged limits and backups before committing. Per-app performance modes remain local.

Run \`Folio --stress-windows 1000 --effects-dir /path/to/empty-directory\` to exercise hidden AppKit windows and two offscreen Metal frames per cycle. This test uses synthetic images and does not measure display latency.

Balanced mode adapts to battery, temperature, memory pressure and recent GPU load. It normally allows four animations, 64 MB for snapshots, and capture waits of up to 38 ms for close and 48 ms for quit. Smooth prioritizes native refresh with six animations and 96 MB. Economy caps the rate at 60 fps, limits concurrency to two, and targets 32 MB. Later input releases held events in order. Diagnostics samples CPU and physical memory while visible and shows recent GPU times and estimated missed submission slots for real window animations. These estimates cannot measure compositor drops.

### Build and update

Run these commands from the extracted local source directory with a Swift 6 toolchain. Keep the original signing certificate and private key in the signing Mac’s login keychain. Make an encrypted backup of both before retiring that Mac.

```sh
scripts/test.sh                            # Test and build without installing
scripts/package-release.sh                 # Create signed releases on the signing Mac
scripts/update-app.sh build/Folio.app      # Install the build just packaged
```

Update `VERSION` for a new release. Running `scripts/update-app.sh` without an argument rebuilds and signs the app. Other Macs with developer tools and an existing pinned release can pass the path to an already signed Folio.app. The updater verifies the certificate, both architectures, identifier and designated requirement before quitting Folio. It backs up the previous bundle under `~/Library/Application Support/Folio/Backups/` and attempts rollback on launch failure.

Releases require the `app.folio.mac` identifier and the identity pinned in `SIGNING_CERT.sha1`. Builds stop if the key is missing. For independent development, run `BUNDLE_ID=local.folio.dev scripts/build-app.sh` and keep the result separate from the installed release.

When Metal is available, tests compile, validate and benchmark the bundled shaders with an empty user effects directory. Packages use precompiled `.metallib` resources when possible and fall back to runtime compilation. Custom pipeline archives are keyed by device, OS and source.

## Permissions

| Permission | Purpose |
| --- | --- |
| **Accessibility** (Required) | Detects window events and briefly holds eligible close and quit actions to capture and stage the last frame. |
| **Screen Recording** (Optional) | Captures the real Display P3 window surface for animations. Without it, exits use particles and some opening effects use a preview card. |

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
