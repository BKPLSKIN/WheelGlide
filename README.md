# WheelGlide

English | [简体中文](README.zh-CN.md)

**Zero-trackpad-conflict, narrow-event-tap (8KHz-safe), phase-verified dual-axis mouse wheel smoothing, independent X/Y inversion & per-device presets for macOS 14+ — powered by a reusable `WheelGlideCore` SwiftPM library.**

`WheelGlide` solves the classic daily friction on macOS when alternating between an Apple built-in trackpad (or Magic Mouse) and external discrete-wheel USB/2.4GHz/Bluetooth mice:

- **Independent X / Y Dual-Axis Inversion (Zero Trackpad Conflict)**: Keep macOS **Natural Scrolling** enabled for your built-in trackpad and Magic Mouse while independently configuring **Vertical Wheel Inversion** (`Shift + Vertical Wheel` horizontal pan follows your vertical wheel sense) and **Horizontal Thumbwheel Inversion** (off by default for Logitech MX Master thumbwheels). Switching hands mid-coast immediately seals active synthetic scroll phases so momentum never bleeds across devices.
- **Zero-Privilege Per-Device (`VID:PID`) Profiles & Vendor Presets (`v1.1`)**: Customize scroll mode, speed, step multiplier, and physics per external mouse (`vvvv:pppp`) or apply built-in presets for **Logitech MX Master / MX Anywhere / Logitech G**, **Razer**, **Keychron**, and **Trackballs** — all without invasive Input Monitoring permissions or `IOHIDDeviceOpen`. When multiple mice with differing profiles are connected simultaneously, `WheelGlide` safely falls back to Global Default and offers one-click profile pinning.
- **MagSpeed Free-Spin Adaptive Damping (`v1.1`)**: Cluster-debounced tick-rate detection distinguishes 3–6 notch ratchet flicks from sustained high-speed free-spinning wheels (such as Logitech MagSpeed), dynamically tightening viscous tails and catching finger stops in `<50ms` to eliminate double-inertia overshoot.
- **8000Hz Polling-Safe Narrow `CGEventTap` + Frame Gate Coalescing**: Subscribes strictly to `.scrollWheel` and optional mouse side buttons (`otherMouseDown` / `otherMouseUp`) — **never** `mouseMoved` or `leftMouseDragged`. High-polling wireless gaming mice (1000Hz–8000Hz) incur zero pointer/drag callback overhead, sub-half-frame wheel bursts coalesce cleanly into display-rate 2D frames, and the frame timer sleeps completely whenever idle.
- **Zero-PII 3-Second Diagnostic Trace Recorder & Deterministic Replay (`v1.1`)**: Capture a 3-second scroll/phase trace from the Live Monitor UI (one-click copy for GitHub Issues or `.json` export) or via `--record-trace` in CLI using a preallocated zero-allocation ring buffer — guaranteed free of file paths, usernames, app names, cursor coordinates, or serial numbers, and verifiable with `ScrollTraceReplayer`.

---

## What's New in `v1.1.0`

1. **True Dual-Axis State Machine & Independent Polarity**: Dedicated vertical (`Axis1`) and horizontal (`Axis2`) animation channels, velocity analyzers, and sub-pixel accumulators; single-axis reverse notch stop without killing orthogonal motion; `catchOtherAxis` cross-axis momentum re-entry (preventing Chromium Mac scroll-rail lockups).
2. **Per-Device Profiles & Vendor Preset Catalog**: Seamless **Profile Target** switcher (`Global Default` vs connected `vvvv:pppp` mice) in Preferences and the menu bar, automatic preset recommendations, receiver guidance for Logi Bolt / Unifying dongles, and multi-mouse pinning.
3. **Free-Spin Adaptive Short Damping**: Smooth geometric curve compression for MagSpeed / free-spinning wheels with finger-catch rapid settling (`<50ms`), while keeping everyday 3–6 notch flicks on full fluid damping curves.
4. **3s Redacted Diagnostic Trace Export**: UI & IPC-backed CLI trace recording (`--record-trace`) plus `ScrollTraceReplayer` invariant verification.

---

## Hardware & Environment Compatibility Matrix

| Device / Scenario | Support Status | Behavior & Notes |
| :--- | :--- | :--- |
| **USB / 2.4GHz External Mice (125Hz – 8000Hz)** | **Full Support** | Discrete wheel ticks are smoothed and/or inverted; pointer motion is never tapped. |
| **Bluetooth LE Mice (90Hz – 125Hz)** | **Full Support** | Cluster-debounced hardware event timestamps prevent queued BLE packets from falsely triggering high-speed acceleration or free-spin mode. |
| **Built-in Trackpad & Apple Magic Mouse** | **Native Pass-Through** | Continuous phase-bearing events pass through untouched with native macOS gestures, rubber-banding, and pinch-to-zoom intact. |
| **Logitech MX Master / Anywhere Series (MagSpeed + Thumbwheel)** | **Full Support (See Note)** | Independent thumbwheel inversion + **Free-Spin Adaptive Damping** + one-click MX presets. For USB Bolt/Unifying receivers, pick the MX preset manually from the Presets menu. **If Logi Options+ is installed, disable “Smooth Scrolling” in Options+** (see [Third-Party Coexistence](#third-party-tool-coexistence)). |
| **Multi-Button Trackballs (Diagonal Discrete Ticks)** | **Full Support** | Dual-axis `isContinuous == 0` events use independent X/Y channels; trackball presets disable free-spin adaptive damping to avoid scroll-ring false positives. |
| **Per-Device (`VID:PID`) Scroll Profiles** | **Supported (`v1.1+`)** | Zero-Input-Monitoring per-device overrides (`vvvv:pppp`), automatic single-mouse matching, and manual pinning when multiple differing mice are connected. Arbitrary keyboard macro remapping remains out of scope. |

---

## Scroll Modes & Modifier Enhancements

| Mode | Identifier | Kinematics | Best For |
| :--- | :--- | :--- | :--- |
| **Crisp Steps** | `linear` | Instant discrete steps scaled smoothly by wheel velocity; zero coasting tail | Terminal paging, spreadsheets, competitive gaming mice |
| **Smooth** | `smoothRegular` | Short viscous exponential decay ($\tau = 45\text{ms}, T = 160\text{ms}$) | Snappy code editing, trackballs, everyday desktop productivity |
| **Damped Inertia** *(Default)* | `smoothHigh` | Extended damped curve ($\tau = 85\text{ms}, T = 320\text{ms}$) with momentum blending, adaptive free-spin tightening, and instant reverse stop | High-refresh (120Hz ProMotion) reading, browsing, and MX Master wheels |

**Optional Modifier & Side-Button Features**:
- `Shift + Vertical Wheel`: Horizontal scrolling (follows your vertical wheel inversion direction)
- `Option + Wheel`: Pixel-level fine stepping
- `Control + Wheel`: Half-page fast jump scaled to the cursor's active display height
- `Command + Vertical Wheel`: Application zoom (`⌘+` / `⌘-`)
- **Mouse Side Buttons (Button 4 / 5)**: Stateful press/release pairing for explicit verified native apps (`⌘[` / `⌘]` in Finder, Safari, System Settings, App Store, Preview; `⌥⌘[` / `⌥⌘]` in Notes & Freeform; navigation back/forward `⌃⌘←` / `⌃⌘→` in Xcode). All other apps (e.g., Chrome, Firefox, VS Code) receive unmodified Button 4/5 events.

---

## Requirements & Building from Source

- **macOS 14.0 Sonoma** or later (Apple Silicon & Intel Macs)
- **Xcode 16+** / **Swift 6.0+** toolchain

### 1. Run Unit Tests
```bash
swift test -Xswiftc -warnings-as-errors
```

### 2. Build `.app` Bundle (Zero-Certificate Ad-Hoc Default)
Anyone cloning the repository can build a ready-to-run bundle out of the box with no Apple Developer account required:
```bash
# Fast native architecture build -> dist/WheelGlide.app
./scripts/build_app.sh

# Universal Binary (arm64 + x86_64) release build -> dist/WheelGlide.app
./scripts/build_app.sh --universal
```

`scripts/build_app.sh` automatically remaps build/source paths (`-file-prefix-map`), strips local debug symbols (`strip -x`), and enforces an automated pre-sign gate ensuring zero `/Users/` host paths leak into the Mach-O binary.

**Advanced Packaging & Runtime Environment Variables**:
- `SIGN_MODE=adhoc|development|distribution` (default: `adhoc`)
- `WHEELGLIDE_VERSION=1.1.0` (override `CFBundleShortVersionString`)
- `WHEELGLIDE_BUILD_NUMBER=2` (override `CFBundleVersion`)
- `WHEELGLIDE_BUNDLE_ID=io.github.wheelglide.app` (override if signing with your own provisioning namespace)
- `WHEELGLIDE_SCRATCH_PATH=/path/to/scratch` (custom SwiftPM build directory)
- `WHEELGLIDE_LANG=en|zh-Hans` (explicit runtime UI/CLI locale override)
- `SIGN_IDENTITY="..."` (explicit certificate name override for `development` or `distribution`)

---

## First Launch, Gatekeeper & Accessibility (TCC) Guide

### 1. Move to `/Applications` & Gatekeeper (macOS 14 / 15+)
Community source builds and unsigned/unnotarized archives do not carry a paid Apple Notary ticket:
1. Move `WheelGlide.app` into `/Applications` **before** launching it. Launching an unnotarized downloaded app directly from `Downloads` triggers macOS Gatekeeper **AppTranslocation** (a randomized temporary path), which breaks Accessibility permissions and Launch at Login across restarts (`WheelGlide` will display an in-app warning banner if translocated).
2. On **macOS 15 Sequoia and later**, Apple removed the legacy Control-click → *Open* bypass for unnotarized apps. If Gatekeeper blocks first launch:
   - Attempt to open the app once, then go to **System Settings → Privacy & Security**, scroll down to the Security section, and click **Open Anyway**; *or*
   - For a build you compiled or verified yourself, clear the quarantine attribute in Terminal:
     ```bash
     xattr -dr com.apple.quarantine /Applications/WheelGlide.app
     open -a /Applications/WheelGlide.app
     ```

### 2. Accessibility Permission & Rebuilding Notes
Intercepting discrete scroll ticks via a session `CGEventTap` requires **System Settings → Privacy & Security → Accessibility**:
- Once enabled in Accessibility settings, `WheelGlide` detects authorization automatically and activates the tap without requiring an app restart.
- **Important note on upgrades & ad-hoc builds**: macOS `tccd` binds Accessibility trust to the app's Designated Requirement / code hash. Rebuilding with `SIGN_MODE=adhoc` (`-`) produces a new code hash each time, so macOS may treat the updated binary as untrusted even if the toggle appears enabled.
  - Open **Preferences → Permission & Upgrade Troubleshooting** and click **Reset Accessibility Entry for This App Only** (which scopes `tccutil` strictly to the current app's Bundle ID without touching any other apps on your Mac), *or*
  - Sign local rebuilds consistently using `SIGN_MODE=development` (with a local Apple Development or self-signed code-signing certificate) so `tccd` preserves trust across updates.

---

## Third-Party Tool Coexistence

`WheelGlide` automatically checks for overlapping scroll utilities (`LinearMouse`, `Mos`, `Scroll Reverser`, `Logi Options+`, etc.) and displays a non-intrusive coexistence banner in Preferences when detected:

- **Logi Options+**: Turn **off** *Smooth Scrolling* inside Logi Options+. When Logi Options+ Smooth Scrolling is active, it emits synthetic continuous events (`isContinuous != 0`), which `WheelGlide` intentionally treats as continuous trackpad-like streams and passes through without inverting or smoothing.
- **LinearMouse / Mos / Scroll Reverser**: Disable overlapping mouse wheel smoothing or direction reversal for the same mouse so two event taps do not double-invert or multiply wheel deltas.

---

## CLI Diagnostics & Zero-PII Trace Recording

`WheelGlide` includes a CLI mode for inspecting hardware polling rates, active per-device profiles, conflicts, and capturing 3-second zero-PII scroll event traces (delegated via IPC to the resident instance when running so a duplicate `CGEventTap` is never created):

```bash
# Human-readable summary (home directory paths & sensitive tokens redacted by default)
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --diagnose

# Structured JSON diagnostics (redacted by default)
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --json

# Record a 3-second zero-PII scroll trace for GitHub Issues (prints JSON to stdout or saves to file)
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --record-trace --output ~/Desktop/wheelglide-trace.json

# Unredacted full paths for local debugging
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --diagnose --full

# Show all CLI flags
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --help
```

Configuration is stored atomically at `~/Library/Application Support/WheelGlide/config.json` (backward-compatible with `v1.0.0` configs; corrupted JSON files are backed up before overwriting).

---

## Using `WheelGlideCore` as a Swift Package

You can embed the pure scroll kinematics, per-device resolver, and trace replay library directly in your own macOS 14+ Swift tools:

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/BKPLSKIN/WheelGlide.git", from: "1.1.0")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            .product(name: "WheelGlideCore", package: "WheelGlide")
        ]
    )
]
```

See [`docs/PHYSICS_MODEL.md`](docs/PHYSICS_MODEL.md) for the mathematical derivation of the velocity estimator, saturating step curve, viscous exponential decay kinematics, and MagSpeed free-spin adaptive damping.

---

## License

Released under the [MIT License](LICENSE).
