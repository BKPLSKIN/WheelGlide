# WheelGlide

English | [简体中文](README.zh-CN.md)

**Zero-trackpad-conflict, narrow-event-tap (8KHz-safe), phase-verified discrete mouse wheel smoothing & independent direction inversion for macOS 14+ — powered by a reusable `WheelGlideCore` SwiftPM library.**

`WheelGlide` solves the classic daily friction on macOS when alternating between an Apple built-in trackpad (or Magic Mouse) and an external discrete-wheel USB/2.4GHz/Bluetooth mouse:

- **Zero-Conflict Independent Direction Inversion**: Keep macOS **Natural Scrolling** enabled for your built-in trackpad and Magic Mouse while flipping only discrete external mouse wheels (`pull wheel down = page scrolls down`). Switching hands mid-coast immediately seals active synthetic scroll phases so momentum never bleeds across devices.
- **8000Hz Polling-Safe Narrow `CGEventTap`**: Subscribes strictly to `.scrollWheel` and optional mouse side buttons (`otherMouseDown` / `otherMouseUp`) — **never** `mouseMoved` or `leftMouseDragged`. High-polling wireless gaming mice (1000Hz–8000Hz) incur zero pointer/drag callback overhead, and the dedicated interactive RunLoop frame timer sleeps completely whenever no scroll animation is active.
- **Verifiable Phase Protocol & Dual-Axis Sub-Pixel Conservation**: Pure value-type state machine (`ScrollStateMachine`) with injected monotonic clocks, verified by deterministic unit tests guarding exact pixel conservation (`SubPixelAccumulator`) and balanced `CGScrollPhase` / `CGMomentumScrollPhase` lifecycles across mode switches, app exclusions, sleep/wake, and tap recovery.
- **First-Principles Kinematics ([`docs/PHYSICS_MODEL.md`](docs/PHYSICS_MODEL.md))**: Uses hardware `CGEvent.timestamp` EWMA tick-rate estimation (with BLE burst interval clamping), a Michaelis-Menten saturating step curve, and analytical viscous exponential decay ($x(t) = D \frac{1 - e^{-t/\tau}}{1 - e^{-T/\tau}}$) with a `2.5×` viewport travel ceiling to prevent free-spinning wheel runaway.
- **Reusable `WheelGlideCore` Library + Built-In CLI Diagnostics**: Clean separation between the `WheelGlideCore` SwiftPM library and the lightweight AppKit/SwiftUI menu bar app (`WheelGlideApp`), complete with bilingual UI (`en` / `zh-Hans`), live rate-limited telemetry, conflict detection, and privacy-redacted CLI diagnostics (`--diagnose`, `--json`).

---

## Hardware & Environment Compatibility Matrix

| Device / Scenario | Support Status | Behavior & Notes |
| :--- | :--- | :--- |
| **USB / 2.4GHz External Mice (125Hz – 8000Hz)** | **Full Support** | Discrete wheel ticks are smoothed and/or inverted; pointer motion is never tapped. |
| **Bluetooth LE Mice (90Hz – 125Hz)** | **Full Support** | Uses hardware event timestamps with an `8ms` burst floor so queued BLE packets do not falsely trigger high-speed acceleration. |
| **Built-in Trackpad & Apple Magic Mouse** | **Native Pass-Through** | Continuous phase-bearing events pass through untouched with native macOS gestures, rubber-banding, and pinch-to-zoom intact. |
| **Logitech MX Master Series (Free-Spin + Thumb Wheel)** | **Supported (See Note)** | Independent X/Y dual-axis channels + `2.5×` viewport cap (`Rapid-Spin Momentum Boost` defaults to off). **If Logi Options+ is installed, disable “Smooth Scrolling” in Options+** (see [Third-Party Coexistence](#third-party-tool-coexistence)). |
| **Multi-Button Trackballs (Diagonal Discrete Ticks)** | **Full Support** | Dual-axis `isContinuous == 0` line/point/fixed-point events are classified as discrete mouse input rather than trackpad gestures. |
| **Per-Device VID/PID Profiles & Arbitrary Key Remapping** | **Out of Scope** | `WheelGlide` focuses strictly on global external wheel physics, modifiers, and verified app back/forward side buttons. |

---

## Scroll Modes & Modifier Enhancements

| Mode | Identifier | Kinematics | Best For |
| :--- | :--- | :--- | :--- |
| **Crisp Steps** | `linear` | Instant discrete steps scaled smoothly by wheel velocity; zero coasting tail | Terminal paging, spreadsheets, classic stepped feel without macOS acceleration jumps |
| **Smooth** | `smoothRegular` | Short viscous exponential decay ($\tau = 45\text{ms}, T = 160\text{ms}$) | Snappy code editing and everyday desktop productivity |
| **Damped Inertia** *(Default)* | `smoothHigh` | Extended damped curve ($\tau = 85\text{ms}, T = 320\text{ms}$) with momentum blending and instant single-notch reverse stop | High-refresh (120Hz ProMotion) long-form reading and web browsing |

**Optional Modifier & Side-Button Features**:
- `Shift + Vertical Wheel`: Horizontal scrolling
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
- `WHEELGLIDE_VERSION=1.0.0` (override `CFBundleShortVersionString`)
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

## CLI Diagnostics

`WheelGlide` includes a read-only CLI mode that inspects hardware polling rates, resident service status, login item health, conflicts, and active physics settings, then exits immediately:

```bash
# Human-readable summary (home directory paths & sensitive tokens redacted by default)
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --diagnose

# Structured JSON diagnostics (redacted by default)
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --json

# Unredacted full paths for local debugging
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --diagnose --full

# Show all CLI flags
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --help
```

Configuration is stored atomically at `~/Library/Application Support/WheelGlide/config.json` (corrupted JSON files are backed up before overwriting).

---

## Using `WheelGlideCore` as a Swift Package

You can embed the pure scroll kinematics & state machine library directly in your own macOS 14+ Swift tools:

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/BKPLSKIN/WheelGlide.git", from: "1.0.0")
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

See [`docs/PHYSICS_MODEL.md`](docs/PHYSICS_MODEL.md) for the mathematical derivation of the velocity estimator, saturating step curve, and viscous exponential decay kinematics.

---

## License

Released under the [MIT License](LICENSE).
