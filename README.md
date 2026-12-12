# ApplePointer

iPadOS-style magnetic pointer for macOS. It combines spring motion, adaptive light and dark materials, and magnetic highlights for desktop controls.

![iPad Arrow and Liquid Glass in light and dark appearances](docs/assets/ipad-arrow.png)

## What It Does

ApplePointer draws a native overlay inspired by the [iPadOS pointer](https://developer.apple.com/videos/play/wwdc2025/208/?time=520). Choose iPad Arrow for precise pointing or Dot for the original magnetic cursor.

- **Magnetic Snap & Continuous Shape Morphing** — Uses macOS Accessibility hit-testing and geometry resolution to snap cleanly onto buttons, toolbar items, segmented controls, sidebar rows, tabs, sliders, and menu bar items while preserving their padding and corner radii.
- **Analytical Spring Physics** — Critically and underdamped analytical 1D springs drive position, shape morphing, slip damping, press compression, fast-flight inertia (skipping intermediate buttons during rapid pointer flights), and idle auto-hide wake-up.
- **iPad Arrow** — A rounded, adaptive arrow follows the click position directly while the highlight moves independently underneath. Dot keeps the original morphing behavior.
- **Liquid Glass** — A native lens bends the background near the edges of compatible highlights, leaving the center clear for text. Turn on Glass Dot for a stronger lens on the free pointer, and Glass Sheen & Rim for directional reflections. The native implementation takes inspiration from [Archis Vaze’s refraction profile](https://liquidglass.archisvaze.com/) and [YinChao’s directional glare and edge reflections](https://liquid-glass.yinchao.dev/). It runs locally without web content. Classic, protected surfaces, increased contrast, reduced transparency and systems without the required filters use the adaptive material instead.
- **Dock** — Follows the magnified icon without a second scale animation or a separate pointer inside the highlight.
- **Constrained Vertical I-Beam & Smooth Typing Caret** — Morphs into a line-height-matched vertical I-beam over text fields and editors, includes a VS Code-style smooth gliding typing caret, and hides the pointer while typing with trackpad palm rejection.
- **Unified Translucent Cursor Set** — Renders resize arrows, SpringBoard curved window-corner arcs, split dividers, open/closed hand, zoom, eyedropper, crosshair, and `UIPointerAccessory` slider chevrons in one consistent translucent material language, while automatically yielding to screen capture overlays (macOS Screenshot, CleanShot X) and optional bespoke creative tool cursors.

![Light and Dark Adaptive Material](docs/assets/adaptive-modes.png)

## Unified Cursor Set

![Unified iPadOS and Liquid Glass Cursor Set](docs/assets/cursors-gallery.png)

## macOS Settings

ApplePointer lives quietly in the menu bar (`⌃⌥⌘P` toggles it on or off anytime) and includes a native SwiftUI Settings window for both Light and Dark Mode:

![ApplePointer Settings in Light and Dark Mode](docs/assets/settings-ui.png)

- **Pointer**: Dot or iPad Arrow style, size slider, Liquid Glass / Classic material, specular highlight, highlight contrast slider, dot opacity, optional center dot, increase contrast, Shake to Find, and Accessibility Zoom scaling.
- **Behavior**: Magnetic Snap, Fast-Flight Inertia, Smooth Typing Caret, Hide Pointer While Typing, Auto-Hide When Idle, native resize cursor toggle, and custom app tool cursor passthrough.
- **Apps**: Launch at Login and per-app exclusion list (Remote Desktop / screen-sharing apps are excluded by default).

## Install

Download the Universal (`arm64` + `x86_64`) DMG or ZIP from [Releases](https://github.com/SergeiNikolenko/ApplePointer/releases/latest) (requires **macOS 14 Sonoma or later**):

1. Open `ApplePointer-1.3.2.dmg` and drag **ApplePointer.app** to `/Applications`.
2. Because this open-source build is ad-hoc signed rather than Apple notarized, clear the quarantine attribute if macOS blocks the first launch:

```bash
xattr -dr com.apple.quarantine /Applications/ApplePointer.app
```

3. Launch **ApplePointer** and grant **Accessibility** permission when prompted (`System Settings → Privacy & Security → Accessibility`) so the app can read UI control bounds for magnetic snapping.

## Build From Source

On macOS, use Swift 6 (Xcode 26+):

```bash
# Run unit & physics contract tests
swift test

# Build a local .app bundle (outputs to build/ApplePointer.app)
./scripts/build-app.sh

# Build a Universal (arm64 + x86_64) .app bundle and DMG
APPLEPOINTER_UNIVERSAL=1 ./scripts/build-app.sh
./scripts/create-dmg.sh build/ApplePointer.app build/ApplePointer.dmg
```

## Architecture

- `Sources/ApplePointerCore/` — Pure Swift simulation and geometry engine (`PointerEngine`, `SpringPhysics`, `ColorMatrix`, `ElementGeometryResolver`, `PointerGlyphPaths`, `CursorHideSafetyPolicy`), decoupled from AppKit for fast unit testing.
- `Sources/ApplePointer/` — macOS AppKit / SwiftUI runtime: full-screen pass-through overlay panels (`OverlayWindowController`), Accessibility hit-testing (`AccessibilityHitTester`), global event tap (`EventTapManager`), system cursor visibility management (`SystemCursorHider`), menu bar status item, and Settings UI.
- `Tests/ApplePointerCoreTests/` — Contract tests covering spring convergence, fast-flight inertia, Dock lift, constrained text I-beam, luminance hysteresis, color matrices, geometry resolution, and screen-capture safety policies.

## License

MIT — see [LICENSE](LICENSE).

