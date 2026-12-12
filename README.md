# ApplePointer

iPadOS-style magnetic pointer for macOS, GNOME Wayland, and Windows. It combines spring motion, adaptive light and dark materials, and magnetic highlights for desktop controls.

![ApplePointer Hero Showcase](docs/assets/hero-showcase.png)

## What It Does

On macOS, ApplePointer replaces or augments the system cursor with a native overlay that follows the same interaction model as iPadOS pointer services:

- **Magnetic Snap & Continuous Shape Morphing** — Uses macOS Accessibility hit-testing and geometry resolution to snap cleanly onto buttons, toolbar items, segmented controls, sidebar rows, tabs, sliders, and menu bar items while preserving their padding and corner radii.
- **Analytical Spring Physics** — Critically and underdamped analytical 1D springs drive position, shape morphing, slip damping, press compression, fast-flight inertia (skipping intermediate buttons during rapid pointer flights), and idle auto-hide wake-up.
- **Adaptive Backdrop Material** — Renders via native `CABackdropLayer` + `CAColorMatrix` luminance switching (light/dark thresholds `0.43 / 0.57`) with radial `plusL` specular highlight tracking cursor slip. Supports both **Liquid Glass** and **Classic iPadOS** material presets, plus **Dot** and **Arrow** pointer styles.
- **macOS Dock Lift** — Scales and softly slips over Dock application icons with damped magnetic resistance.
- **Constrained Vertical I-Beam & Smooth Typing Caret** — Morphs into a line-height-matched vertical I-beam over text fields and editors, includes a VS Code-style smooth gliding typing caret, and hides the pointer while typing with trackpad palm rejection.
- **Unified Translucent Cursor Set** — Renders resize arrows, SpringBoard curved window-corner arcs, split dividers, open/closed hand, zoom, eyedropper, crosshair, and `UIPointerAccessory` slider chevrons in one consistent translucent material language, while automatically yielding to screen capture overlays (macOS Screenshot, CleanShot X) and optional bespoke creative tool cursors.

![Light and Dark Adaptive Material](docs/assets/adaptive-modes.png)

## Unified Cursor Set

![Unified iPadOS and Liquid Glass Cursor Set](docs/assets/cursors-gallery.png)

## macOS Settings

ApplePointer lives quietly in the menu bar (`⌃⌥⌘P` toggles it on or off anytime) and includes a native SwiftUI Settings window for both Light and Dark Mode:

![ApplePointer Settings in Light and Dark Mode](docs/assets/settings-ui.png)

- **Pointer**: Dot or Arrow style, size slider, Liquid Glass / Classic material, specular highlight, highlight contrast slider, dot opacity, optional center dot, increase contrast, Shake to Find, and Accessibility Zoom scaling.
- **Behavior**: Magnetic Snap, Fast-Flight Inertia, Smooth Typing Caret, Hide Pointer While Typing, Auto-Hide When Idle, native resize cursor toggle, and custom app tool cursor passthrough.
- **Apps**: Launch at Login and per-app exclusion list (Remote Desktop / screen-sharing apps are excluded by default).

## Install

Download the package for your system from [GitHub Releases](https://github.com/SergeiNikolenko/ApplePointer/releases/latest).

### GNOME Wayland

The extension supports **GNOME Shell 50 on Wayland**, including Ubuntu 26.04. Install the ZIP as your desktop user. The accessibility helper uses the distribution's AT-SPI bindings.

```bash
sudo apt install gjs gir1.2-atspi-2.0
gnome-extensions install --force ApplePointer-1.2.2-gnome-shell.zip
gnome-extensions enable applepointer@nikolenko.com
```

If GNOME has yet to discover the newly installed extension, sign out and back in, then enable it. Open Preferences from the ApplePointer top-bar menu or the Extensions app. GNOME reloads enabled extensions when you sign in.

### Windows

Run **ApplePointer-1.2.2-windows-x64-setup.exe** on **Windows 11 x64**, or extract the portable **ApplePointer-1.2.2-windows-x64.zip** and launch **ApplePointer.exe**. The installer runs per user and the packages include the .NET runtime. The public installer is unsigned. Open Settings from the system tray and use **Launch at login** if desired.

### macOS

Download the Universal (`arm64` + `x86_64`) DMG or ZIP from [Releases](https://github.com/SergeiNikolenko/ApplePointer/releases/latest) (requires **macOS 14 Sonoma or later**):

1. Open `ApplePointer-1.2.2.dmg` and drag **ApplePointer.app** to `/Applications`.
2. Because this open-source build is ad-hoc signed rather than Apple notarized, clear the quarantine attribute if macOS blocks the first launch:

```bash
xattr -dr com.apple.quarantine /Applications/ApplePointer.app
```

3. Launch **ApplePointer** and grant **Accessibility** permission when prompted (`System Settings → Privacy & Security → Accessibility`) so the app can read UI control bounds for magnetic snapping.

## Platform behavior

Windows and GNOME Wayland use an arrow even if you previously selected Dot. On macOS you can still choose either style.

All three editions support Glass and Classic materials, magnetic control highlights, a text I-beam, idle and typing hide, shake to find, app exclusions and the **Ctrl+Alt+Super/Win+P** toggle (Command on macOS). The visual pointer animates independently of the native click position.

- **GNOME Wayland** uses Shell controls and AT-SPI geometry. Applications that expose usable text or control bounds can provide snap targets. Native Wayland editors can hide the pointer while typing when they report focused text edits through accessibility. Resize and other specialized cursors can fall back to the native cursor.
- **Windows** uses UI Automation for compatible native, browser, and desktop controls, including taskbar targets. Unknown custom cursors and secure or fullscreen surfaces keep their native behavior.
- **macOS** includes the native backdrop filter, smooth typing caret, Accessibility Zoom integration, and the full set of custom glyphs. Linux and Windows approximate the glass treatment with adaptive tint, translucency, and a specular highlight.

TwinDesk continues to handle inter-computer input. ApplePointer renders the local seat and leaves pointer motion, edge placement, and clicks to the operating system. On GNOME, a cursor parked at the edge remains subject to the configured idle timer. On Windows, ApplePointer pauses over TwinDesk's cursor parking window. Near a display edge, the arrow body extends inward to stay visible while preserving the native click position.

## Build From Source

On macOS, use Swift 6 (Xcode 16+):

```bash
# Run unit & physics contract tests
swift test

# Build a local .app bundle (outputs to build/ApplePointer.app)
./scripts/build-app.sh

# Build a Universal (arm64 + x86_64) .app bundle and DMG
APPLEPOINTER_UNIVERSAL=1 ./scripts/build-app.sh
./scripts/create-dmg.sh build/ApplePointer.app build/ApplePointer.dmg
```

On Ubuntu, build the extension archive with `./scripts/package-linux.sh` (requires GLib's schema compiler, Python 3 and ZIP). On Windows, run `./scripts/package-windows.ps1` with the .NET 10 SDK and Inno Setup 6.

## Architecture

- `Sources/ApplePointerCore/` — Pure Swift simulation and geometry engine (`PointerEngine`, `SpringPhysics`, `ColorMatrix`, `ElementGeometryResolver`, `PointerGlyphPaths`, `CursorHideSafetyPolicy`), decoupled from AppKit for fast unit testing.
- `Sources/ApplePointer/` — macOS AppKit / SwiftUI runtime: full-screen pass-through overlay panels (`OverlayWindowController`), Accessibility hit-testing (`AccessibilityHitTester`), global event tap (`EventTapManager`), system cursor visibility management (`SystemCursorHider`), menu bar status item, and Settings UI.
- `Platforms/Linux/` — GNOME Wayland extension, native preferences, and an isolated AT-SPI hit-testing process.
- `Platforms/Windows/` — WinForms tray application, click-through layered overlay, UI Automation hit-testing and cursor recovery.
- `Tests/ApplePointerCoreTests/` — Contract tests covering spring convergence, fast-flight inertia, Dock lift, constrained text I-beam, luminance hysteresis, color matrices, geometry resolution, and screen-capture safety policies.

## License

MIT — see [LICENSE](LICENSE).

