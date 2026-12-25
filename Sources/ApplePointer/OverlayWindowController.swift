import AppKit
import ApplePointerCore
import CoreGraphics
import Foundation
import QuartzCore

final class LumaBridge: NSObject, CALayerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (Double) -> Void)?
    private var protectedBackdrop: Bool = false

    var isProtectedBackdrop: Bool {
        lock.lock()
        let v = protectedBackdrop
        lock.unlock()
        return v
    }

    init(handler: (@Sendable (Double) -> Void)? = nil) {
        self.handler = handler
    }

    func setHandler(_ newHandler: (@Sendable (Double) -> Void)?) {
        lock.lock()
        handler = newHandler
        lock.unlock()
    }

    @objc(backdropLayer:didChangeLuma:)
    func backdropLayer(_ layer: AnyObject, didChangeLuma luma: Double) {
        lock.lock()
        protectedBackdrop = false
        let cb = handler
        lock.unlock()
        cb?(luma)
    }

    @objc(backdropLayer:didSampleProtectedLuma:)
    func backdropLayer(_ layer: AnyObject, didSampleProtectedLuma isProtected: Bool) {
        lock.lock()
        protectedBackdrop = isProtected
        lock.unlock()
    }
}

@MainActor
final class OverlayWindowController {
    @MainActor
    private final class MolecularGlassCache {
        private struct Key: Equatable {
            let silhouette: MolecularSilhouette
            let conformityStep: Int
        }
        private var entries: [(key: Key, map: MolecularGlassMap)] = []

        func map(for silhouette: MolecularSilhouette, conformity: CGFloat) -> MolecularGlassMap? {
            let step = Int((PointerConfiguration.clampMolecularConformity(conformity) * 100.0).rounded())
            let key = Key(silhouette: silhouette, conformityStep: step)
            if let idx = entries.firstIndex(where: { $0.key == key }) {
                let found = entries.remove(at: idx)
                entries.append(found)
                return found.map
            }
            guard let created = MolecularGlassMap.make(for: silhouette, conformity: CGFloat(step) / 100.0) else {
                return nil
            }
            entries.append((key, created))
            if entries.count > 16 {
                entries.removeFirst()
            }
            return created
        }
    }

    @MainActor
    private final class MolecularGlassGroup {
        let container = CALayer()
        private let localVeilLayer = CALayer()
        private let localVeilMaskLayer = CALayer()
        private let lens: CALayer?
        private let displacementFilter: NSObject?
        private let lensMaskLayer = CALayer()
        private let sheenLayer = CAGradientLayer()
        private let focusSheenLayer = CAGradientLayer()
        private let classicBackdropLayer: CALayer?
        private let classicMaskLayer = CALayer()
        private let fallbackTintLayer = CALayer()
        private let fallbackMaskLayer = CALayer()
        private let edgeLayer = CAGradientLayer()
        private let edgeReflectionLayer = CALayer()

        private var lensEnabled = false
        private var classicEnabled = false
        private var lastMatrix: PointerColorMatrix?
        private var lastMapKey: (MolecularSilhouette, Int)?
        private var lastMap: MolecularGlassMap?
        private var lastDropProfile: GlassProfile?
        private var lastDropMaps: (refraction: CGImage, reflection: CGImage)?
        private var lastWasDropMode = false

        private static let actions: [String: CAAction] = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "transform": NSNull(),
            "opacity": NSNull(),
            "cornerRadius": NSNull(),
            "hidden": NSNull(),
            "path": NSNull(),
            "contents": NSNull(),
            "colors": NSNull(),
            "locations": NSNull(),
            "startPoint": NSNull(),
            "endPoint": NSNull(),
            "backgroundColor": NSNull(),
            "borderWidth": NSNull(),
            "borderColor": NSNull(),
            "strokeColor": NSNull(),
            "lineWidth": NSNull(),
            "shadowOpacity": NSNull(),
            "shadowPath": NSNull()
        ]

        init(parent: CALayer, scale: CGFloat, zPosition: CGFloat, groupSuffix: String) {
            container.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            container.zPosition = zPosition
            container.isHidden = true
            container.actions = Self.actions

            localVeilLayer.isHidden = true
            localVeilLayer.actions = Self.actions
            localVeilMaskLayer.contentsScale = scale
            localVeilMaskLayer.actions = Self.actions
            localVeilLayer.mask = localVeilMaskLayer
            container.addSublayer(localVeilLayer)

            lensMaskLayer.contentsScale = scale
            lensMaskLayer.actions = Self.actions
            classicMaskLayer.contentsScale = scale
            classicMaskLayer.actions = Self.actions
            fallbackMaskLayer.contentsScale = scale
            fallbackMaskLayer.actions = Self.actions

            let filterCls = NSClassFromString("CAFilter") as? NSObject.Type
            let filterSel = NSSelectorFromString("filterWithType:")

            if let filterCls,
               filterCls.responds(to: filterSel),
               filterCls.responds(to: NSSelectorFromString("filterTypes")),
               let types = filterCls.perform(NSSelectorFromString("filterTypes"))?.takeUnretainedValue() as? [String],
               types.contains("displacementMap"),
               let effect = filterCls.perform(filterSel, with: "displacementMap")?.takeUnretainedValue() as? NSObject,
               let keys = effect.value(forKey: "inputKeys") as? [String],
               Set(["inputAmount", "inputOffset", "inputMaskImage"]).isSubset(of: keys),
               let backdropCls = NSClassFromString("CABackdropLayer") as? CALayer.Type {
                let layer = backdropCls.init()
                layer.setValue(true, forKey: "windowServerAware")
                layer.setValue(false, forKey: "enabled")
                layer.setValue(1.0, forKey: "scale")
                layer.setValue("ApplePointerMolLens_\(groupSuffix)", forKey: "groupName")
                layer.setValue(false, forKey: "allowsInPlaceFiltering")
                layer.contentsScale = scale
                layer.masksToBounds = true
                layer.isHidden = true
                layer.actions = Self.actions
                let neutral = CGFloat(128) / 255.0
                effect.setValue(NSValue(point: CGPoint(x: neutral, y: neutral)), forKey: "inputOffset")
                lens = layer
                displacementFilter = effect
                container.addSublayer(layer)
            } else {
                lens = nil
                displacementFilter = nil
            }

            sheenLayer.colors = [
                NSColor.white.withAlphaComponent(0.32).cgColor,
                NSColor.clear.cgColor,
                NSColor.clear.cgColor,
                NSColor.white.withAlphaComponent(0.16).cgColor
            ]
            sheenLayer.locations = [0, 0.24, 0.80, 1]
            sheenLayer.actions = Self.actions

            focusSheenLayer.type = .radial
            focusSheenLayer.colors = [
                NSColor.white.withAlphaComponent(0.30).cgColor,
                NSColor.white.withAlphaComponent(0.12).cgColor,
                NSColor.clear.cgColor
            ]
            focusSheenLayer.locations = [0.0, 0.55, 1.0]
            focusSheenLayer.isHidden = true
            focusSheenLayer.actions = Self.actions
            if let plusL = filterCls?.perform(filterSel, with: "plusL")?.takeUnretainedValue() {
                focusSheenLayer.compositingFilter = plusL
            }

            lens?.addSublayer(sheenLayer)
            lens?.addSublayer(focusSheenLayer)

            let cmFilter = filterCls?.perform(filterSel, with: "colorMatrix")?.takeUnretainedValue() as? NSObject
            cmFilter?.setValue("colorMatrix", forKey: "name")
            if let backdropCls = NSClassFromString("CABackdropLayer") as? CALayer.Type {
                let bLayer = backdropCls.init()
                bLayer.setValue(true, forKey: "windowServerAware")
                bLayer.setValue(true, forKey: "allowsInPlaceFiltering")
                bLayer.setValue(true, forKey: "disableFilterCache")
                bLayer.setValue(false, forKey: "enabled")
                bLayer.setValue(1.0, forKey: "scale")
                bLayer.setValue("ApplePointerMolClassic_\(groupSuffix)", forKey: "groupName")
                bLayer.setValue("hostingNamespacedContext", forKey: "groupNamespace")
                bLayer.setValue(false, forKey: "usesGlobalGroupNamespace")
                bLayer.setValue(false, forKey: "tracksLuma")
                bLayer.contentsScale = scale
                bLayer.isHidden = true
                bLayer.actions = Self.actions
                if let cmFilter {
                    bLayer.setValue([cmFilter], forKey: "filters")
                }
                bLayer.mask = classicMaskLayer
                container.addSublayer(bLayer)
                classicBackdropLayer = bLayer
            } else {
                classicBackdropLayer = nil
            }

            fallbackTintLayer.isHidden = true
            fallbackTintLayer.actions = Self.actions
            fallbackTintLayer.mask = fallbackMaskLayer
            container.addSublayer(fallbackTintLayer)

            edgeLayer.type = .conic
            edgeLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
            edgeLayer.colors = [1.0, 0.80, 0.30, 0.09, 0.20, 0.62, 0.20, 0.09, 0.30, 0.80, 1.0].map {
                NSColor.white.withAlphaComponent($0).cgColor
            }
            edgeLayer.locations = [0, 0.065, 0.15, 0.25, 0.36, 0.5, 0.64, 0.75, 0.85, 0.935, 1]
            edgeLayer.contentsScale = scale
            edgeLayer.isHidden = true
            edgeLayer.actions = Self.actions
            edgeReflectionLayer.contentsScale = scale
            edgeReflectionLayer.masksToBounds = true
            edgeReflectionLayer.actions = Self.actions
            edgeLayer.mask = edgeReflectionLayer
            container.addSublayer(edgeLayer)

            parent.addSublayer(container)
        }

        func hide() {
            if !container.isHidden {
                container.isHidden = true
            }
            if lensEnabled {
                lens?.setValue(false, forKey: "enabled")
                lens?.isHidden = true
                lensEnabled = false
            }
            if classicEnabled {
                classicBackdropLayer?.setValue(false, forKey: "enabled")
                classicBackdropLayer?.isHidden = true
                classicEnabled = false
            }
            if !localVeilLayer.isHidden {
                localVeilLayer.isHidden = true
            }
            if !fallbackTintLayer.isHidden {
                fallbackTintLayer.isHidden = true
            }
            if !edgeLayer.isHidden {
                edgeLayer.isHidden = true
            }
        }

        func update(
            silhouette: MolecularSilhouette,
            style: MolecularSnapStyle,
            conformity: CGFloat,
            progress: CGFloat,
            alphaMultiplier: CGFloat,
            focusPoint: CGPoint,
            slipOffset: CGPoint,
            isLargeSurface: Bool,
            dotDiameter: CGFloat,
            state: PointerRenderState,
            intensity: CGFloat,
            rimOpacity: CGFloat,
            screenFrame: CGRect,
            primaryHeight: CGFloat,
            isProtectedBackdrop: Bool,
            cache: MolecularGlassCache
        ) {
            let effectiveAlpha = state.opacity * alphaMultiplier
            guard effectiveAlpha > 0.005, progress > 0.005 else {
                hide()
                return
            }
            guard let map = cache.map(for: silhouette, conformity: conformity) else {
                hide()
                return
            }

            if container.isHidden {
                container.isHidden = false
            }

            let expanded = map.expandedBounds
            let bounds = CGRect(origin: .zero, size: expanded.size)
            let m = max(0.0, min(1.0, progress))
            let smoothM = m * m * (3.0 - 2.0 * m)
            let morphFade = min(1.0, smoothM * 1.35)

            let targetMidX = expanded.midX + slipOffset.x
            let targetMidY = expanded.midY + slipOffset.y
            let posT = pow(smoothM, 0.72)
            let quartzCenterX = focusPoint.x + (targetMidX - focusPoint.x) * posT
            let quartzCenterY = focusPoint.y + (targetMidY - focusPoint.y) * posT
            let localCenter = CGPoint(
                x: quartzCenterX - screenFrame.origin.x,
                y: (primaryHeight - quartzCenterY) - screenFrame.origin.y
            )

            let minMorphScale = max(0.32, min(0.78, dotDiameter / max(1.0, max(expanded.width, expanded.height))))
            let morphScale = minMorphScale + (1.0 - minMorphScale) * smoothM
            let scaleX = morphScale * state.totalScale * state.elasticScaleX
            let scaleY = morphScale * state.totalScale * state.elasticScaleY

            container.bounds = bounds
            container.position = localCenter
            container.transform = CATransform3DMakeScale(scaleX, scaleY, 1.0)
            container.opacity = Float(effectiveAlpha * morphFade)

            let useLiquidLens = state.materialPreset == .liquidGlass
                && !state.highContrast
                && !isProtectedBackdrop
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                && lens != nil
                && displacementFilter != nil

            let d = state.rimLightDirection
            let light = CGPoint(x: 0.5 + d.x * 0.5, y: 0.5 + d.y * 0.5)
            let opposite = CGPoint(x: 1.0 - light.x, y: 1.0 - light.y)
            let strength = min(1.0, intensity * 1.9)
            let stepKey = Int((PointerConfiguration.clampMolecularConformity(conformity) * 100.0).rounded())
            let mapChanged = lastMapKey?.0 != silhouette || lastMapKey?.1 != stepKey
            if mapChanged {
                lastMapKey = (silhouette, stepKey)
                lastMap = map
            }

            if useLiquidLens, let lens, let displacementFilter {
                if classicEnabled {
                    classicBackdropLayer?.setValue(false, forKey: "enabled")
                    classicBackdropLayer?.isHidden = true
                    classicEnabled = false
                }
                if !fallbackTintLayer.isHidden {
                    fallbackTintLayer.isHidden = true
                }

                if style == .localDrop {
                    let veilWhite: CGFloat = state.isDarkBackground ? 0.96 : 0.14
                    let veilAlpha: CGFloat = (isLargeSurface ? 0.08 : 0.12) * smoothM
                    localVeilLayer.isHidden = false
                    localVeilLayer.frame = bounds
                    localVeilLayer.backgroundColor = NSColor(white: veilWhite, alpha: veilAlpha).cgColor
                    localVeilMaskLayer.frame = bounds
                    if localVeilMaskLayer.contents == nil || mapChanged || !lastWasDropMode {
                        localVeilMaskLayer.contents = map.mask
                    }

                    let dropSide = max(34.0, min(isLargeSurface ? 58.0 : 48.0, silhouette.span * 0.72))
                    let dropR = dropSide * 0.5
                    let dropSize = CGSize(width: dropSide, height: dropSide)
                    let localFocusX = max(dropR, min(bounds.width - dropR, focusPoint.x - expanded.minX))
                    let localFocusY = max(dropR, min(bounds.height - dropR, expanded.maxY - focusPoint.y))
                    let dropFrame = CGRect(
                        x: localFocusX - dropR,
                        y: localFocusY - dropR,
                        width: dropSide,
                        height: dropSide
                    )
                    let dropBounds = CGRect(origin: .zero, size: dropSize)
                    if let nextProfile = GlassProfile(size: dropSize, radius: dropR, snapped: true) {
                        let dropChanged = (lastDropProfile != nextProfile || lastDropMaps == nil)
                        if dropChanged {
                            lastDropMaps = nextProfile.makeMaps()
                            lastDropProfile = nextProfile
                        }
                        if let dropMaps = lastDropMaps {
                            if !lastWasDropMode || dropChanged || lens.filters == nil {
                                displacementFilter.setValue(dropMaps.refraction, forKey: "inputMaskImage")
                                displacementFilter.setValue(nextProfile.depth * 2.0, forKey: "inputAmount")
                                lens.filters = [displacementFilter]
                            }
                            if lens.mask != nil {
                                lens.mask = nil
                            }
                            lens.frame = dropFrame
                            lens.cornerRadius = dropR
                            lens.backgroundColor = NSColor(
                                white: state.isDarkBackground ? 1.0 : 0.0,
                                alpha: 0.06 * strength
                            ).cgColor
                            if !lensEnabled {
                                lens.setValue(true, forKey: "enabled")
                                lens.isHidden = false
                                lensEnabled = true
                            }

                            sheenLayer.frame = dropBounds
                            sheenLayer.startPoint = light
                            sheenLayer.endPoint = opposite
                            sheenLayer.opacity = Float(min(0.85, rimOpacity * 0.85 * strength))
                            focusSheenLayer.isHidden = true

                            let showEdge = rimOpacity > 0.01
                            edgeLayer.isHidden = !showEdge
                            if showEdge {
                                edgeLayer.frame = dropFrame
                                edgeLayer.endPoint = light
                                edgeLayer.opacity = Float(min(1.0, rimOpacity * strength))
                                edgeReflectionLayer.frame = dropBounds
                                edgeReflectionLayer.cornerRadius = dropR
                                edgeReflectionLayer.contents = dropMaps.reflection
                            }
                            lastWasDropMode = true
                            return
                        }
                    }
                }

                if !localVeilLayer.isHidden {
                    localVeilLayer.isHidden = true
                }
                if mapChanged || lastWasDropMode || lens.filters == nil {
                    displacementFilter.setValue(map.refraction, forKey: "inputMaskImage")
                    displacementFilter.setValue(map.depth * 2.0, forKey: "inputAmount")
                    lens.filters = [displacementFilter]
                    lensMaskLayer.contents = map.mask
                    edgeReflectionLayer.contents = map.reflection
                }
                if lens.mask !== lensMaskLayer {
                    lens.mask = lensMaskLayer
                }
                lens.cornerRadius = 0.0
                lens.frame = bounds
                lensMaskLayer.frame = bounds
                let tintWhite: CGFloat = state.isDarkBackground ? 1.0 : 0.0
                let tintBase: CGFloat = (style == .focusVeil) ? 0.028 : 0.042
                lens.backgroundColor = NSColor(white: tintWhite, alpha: tintBase * strength).cgColor
                lens.opacity = Float(style == .focusVeil ? (isLargeSurface ? 0.84 : 0.92) : 1.0)
                if !lensEnabled {
                    lens.setValue(true, forKey: "enabled")
                    lens.isHidden = false
                    lensEnabled = true
                }

                sheenLayer.frame = bounds
                sheenLayer.startPoint = light
                sheenLayer.endPoint = opposite
                sheenLayer.opacity = Float(min(0.82, rimOpacity * 0.65 * strength))

                let showFocusGlow = (style == .focusVeil || style == .softContour) && rimOpacity > 0.01
                focusSheenLayer.isHidden = !showFocusGlow
                if showFocusGlow {
                    let w = max(1.0, bounds.width)
                    let h = max(1.0, bounds.height)
                    let fx = (focusPoint.x - expanded.minX) / w
                    let fy = (expanded.maxY - focusPoint.y) / h
                    let glowR: CGFloat = style == .focusVeil ? 54.0 : 42.0
                    focusSheenLayer.frame = bounds
                    focusSheenLayer.startPoint = CGPoint(x: fx, y: fy)
                    focusSheenLayer.endPoint = CGPoint(x: fx + glowR / w, y: fy + glowR / h)
                    focusSheenLayer.opacity = Float((style == .focusVeil ? 0.88 : 0.44) * smoothM)
                }

                let showEdge = rimOpacity > 0.01
                edgeLayer.isHidden = !showEdge
                if showEdge {
                    edgeLayer.frame = bounds
                    edgeLayer.endPoint = light
                    edgeLayer.opacity = Float(min(1.0, rimOpacity * strength))
                    edgeReflectionLayer.frame = bounds
                    edgeReflectionLayer.cornerRadius = 0.0
                }
                lastWasDropMode = false
            } else {
                if lensEnabled {
                    lens?.setValue(false, forKey: "enabled")
                    lens?.isHidden = true
                    lensEnabled = false
                }
                if !localVeilLayer.isHidden {
                    localVeilLayer.isHidden = true
                }
                if !edgeLayer.isHidden {
                    edgeLayer.isHidden = true
                }
                lastWasDropMode = false

                if let classicBackdropLayer, !isProtectedBackdrop {
                    if !fallbackTintLayer.isHidden {
                        fallbackTintLayer.isHidden = true
                    }
                    classicBackdropLayer.frame = bounds
                    classicMaskLayer.frame = bounds
                    if classicMaskLayer.contents == nil || mapChanged {
                        classicMaskLayer.contents = map.mask
                    }
                    classicBackdropLayer.opacity = Float(intensity)
                    if state.colorMatrix != lastMatrix {
                        classicBackdropLayer.setValue(state.colorMatrix.asNSValue(), forKeyPath: "filters.colorMatrix.inputColorMatrix")
                        lastMatrix = state.colorMatrix
                    }
                    if !classicEnabled {
                        classicBackdropLayer.setValue(true, forKey: "enabled")
                        classicBackdropLayer.isHidden = false
                        classicEnabled = true
                    }
                } else {
                    if classicEnabled {
                        classicBackdropLayer?.setValue(false, forKey: "enabled")
                        classicBackdropLayer?.isHidden = true
                        classicEnabled = false
                    }
                    fallbackTintLayer.isHidden = false
                    fallbackTintLayer.frame = bounds
                    fallbackMaskLayer.frame = bounds
                    if fallbackMaskLayer.contents == nil || mapChanged {
                        fallbackMaskLayer.contents = map.mask
                    }
                    let tintWhite: CGFloat = 0.16 + (0.94 - 0.16) * state.lumaMix
                    fallbackTintLayer.backgroundColor = NSColor(white: tintWhite, alpha: 0.34).cgColor
                }
            }
        }
    }

    @MainActor
    private final class ScreenOverlay {
        let screen: NSScreen
        let panel: NSPanel
        let rootLayer: CALayer

        // 1. iPadOS Dot / Button Highlight / Dock Lift / Text I-beam material layer
        let pointerContainerLayer: CALayer
        let materialContainerLayer: CALayer
        let organicContourMaskLayer: CAShapeLayer
        let backdropLayer: CALayer?
        let lumaBackdropLayer: CALayer?
        let fallbackTintLayer: CALayer?
        let dotVividTintLayer: CALayer
        let beamContrastLayer: CALayer
        let colorMatrixFilter: NSObject?
        let gaussianBlurFilter: NSObject?
        let specularMaskLayer: CALayer
        let specularImageLayer: CALayer
        let axCenterDotLayer: CAShapeLayer
        let lumaBridge: LumaBridge

        // 7. VS Code-style Smooth Typing Caret layer
        let smoothCaretLayer: CALayer

        // 8. Inner pointer dot shown inside large snapped cards/widgets/Stage Manager tiles
        let innerPointerLayer: CALayer

        let glass: PointerGlass
        private let molecularGlassCache = MolecularGlassCache()
        private let activeMolecularGroup: MolecularGlassGroup
        private let outgoingMolecularGroup: MolecularGlassGroup
        let arrowContainerLayer: CALayer
        let arrowBackdropClipLayer: CALayer
        let arrowBackdropLayer: CALayer?
        let arrowFallbackLayer: CALayer
        let arrowRimLayer: CAShapeLayer

        // 3. Authentic iPadOS Translucent Resize Cursor (CABackdropLayer + UIPointerAccessory) used in both Dot & Mouse modes
        let ipadResizeContainerLayer: CALayer
        let ipadResizeBackdropClipLayer: CALayer
        let ipadResizeBackdropLayer: CALayer?
        let ipadResizeMaskLayer: CAShapeLayer
        let ipadResizeRimLayer: CAShapeLayer

        // 4. Authentic iPadOS Translucent Screenshot Crosshair Reticle used in both Dot & Mouse modes
        let ipadCrosshairContainerLayer: CALayer
        let ipadCrosshairBackdropClipLayer: CALayer
        let ipadCrosshairBackdropLayer: CALayer?
        let ipadCrosshairContrastLayer: CALayer
        let ipadCrosshairRimLayer: CAShapeLayer

        // 5. Unified iPadOS Translucent Special Cursors (hand, dragCopy, dragLink, notAllowed, zoom, move, eyedropper, etc.)
        let ipadSpecialContainerLayer: CALayer
        let ipadSpecialBackdropClipLayer: CALayer
        let ipadSpecialBackdropLayer: CALayer?
        let ipadSpecialMaskLayer: CAShapeLayer
        let ipadSpecialRimLayer: CAShapeLayer

        // 6. Authentic Apple UIPointerAccessory directional arrows around snapped sliders & steppers
        let accessoryContainerLayer: CALayer
        let accessoryBackdropClipLayer: CALayer
        let accessoryBackdropLayer: CALayer?
        let accessoryMaskLayer: CAShapeLayer
        let accessoryRimLayer: CAShapeLayer

        private var lastAppliedMatrix: PointerColorMatrix?
        private var lastArrowMatrix: PointerColorMatrix?
        private var isArrowBackdropEnabled = false
        private var lastIPadResizeMatrix: PointerColorMatrix?
        private var lastIPadCrosshairMatrix: PointerColorMatrix?
        private var lastIPadSpecialMatrix: PointerColorMatrix?
        private var lastAccessoryMatrix: PointerColorMatrix?
        private var lastIPadResizeKind: ResizeCursorKind = .none
        private var lastIPadSpecialKind: SpecialCursorKind = .none
        private var lastAccessoryKind: PointerAccessoryKind = .none
        private var lastAccessoryTargetSize: CGSize = .zero
        private var isBlurFilterActive = false
        private var lastBlurRadius: CGFloat = 0
        private var isOrganicMaskActive = false
        private var isLumaLayerEnabled = false
        private var lastRenderedState: PointerRenderState?
        private var lastRenderedLocalCenter: CGPoint = .zero
        private var lastRenderedProtectedBackdrop = false

        private static let disabledLayerActions: [String: CAAction] = [
            "position": NSNull(),
            "bounds": NSNull(),
            "frame": NSNull(),
            "transform": NSNull(),
            "opacity": NSNull(),
            "cornerRadius": NSNull(),
            "hidden": NSNull(),
            "path": NSNull(),
            "fillColor": NSNull(),
            "strokeColor": NSNull(),
            "backgroundColor": NSNull(),
            "borderColor": NSNull(),
            "borderWidth": NSNull()
        ]

        init(
            screen: NSScreen,
            specularCGImage: CGImage?,
            onLumaChange: @escaping @Sendable (Double) -> Void
        ) {
            self.screen = screen

            let panel = NSPanel(
                contentRect: screen.frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.setFrame(screen.frame, display: false)
            // Use Apple's AssistiveTechHigh window level (1500): sits cleanly above fullscreen apps,
            // Dock, Notification Center, Menu Bar, context menus, popovers, Control Center, and ScreenSaver,
            // while staying below CGShieldingWindowLevel so macOS 26/27 fullscreen Spaces composite
            // and sample CABackdropLayer reliably.
            panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.assistiveTechHighWindow)))
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.hidesOnDeactivate = false
            panel.canHide = false
            // Keep .readOnly so screen recordings (Cmd+Shift+5 / CleanShot X video recording) capture
            // ApplePointer cleanly instead of the native cursor; still-screenshot selection overlays
            // suspend and orderOut these panels via setCaptureSuspended(true).
            panel.sharingType = .readOnly
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

            let contentView = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            contentView.wantsLayer = true
            guard let rootLayer = contentView.layer else { preconditionFailure("Missing layer-backed content view") }
            rootLayer.frame = NSRect(origin: .zero, size: screen.frame.size)
            rootLayer.backgroundColor = NSColor.clear.cgColor
            panel.contentView = contentView

            let container = CALayer()
            container.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            container.isHidden = true
            container.zPosition = 100
            container.actions = Self.disabledLayerActions

            let material = CALayer()
            material.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            material.masksToBounds = true
            material.cornerCurve = .continuous
            material.actions = Self.disabledLayerActions

            let organicMask = CAShapeLayer()
            organicMask.fillRule = .evenOdd
            organicMask.fillColor = NSColor.white.cgColor
            organicMask.contentsScale = screen.backingScaleFactor
            organicMask.actions = Self.disabledLayerActions

            let bridge = LumaBridge(handler: onLumaChange)
            self.lumaBridge = bridge

            let filterCls = NSClassFromString("CAFilter") as? NSObject.Type
            let filterSel = NSSelectorFromString("filterWithType:")

            let cmFilter = filterCls?.perform(filterSel, with: "colorMatrix")?.takeUnretainedValue() as? NSObject
            cmFilter?.setValue("colorMatrix", forKey: "name")
            self.colorMatrixFilter = cmFilter

            let gbFilter = filterCls?.perform(filterSel, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject
            gbFilter?.setValue("gaussianBlur", forKey: "name")
            gbFilter?.setValue(0.0, forKey: "inputRadius")
            self.gaussianBlurFilter = gbFilter

            var createdBackdrop: CALayer?
            var createdLumaBackdrop: CALayer?
            var createdFallback: CALayer?
            var createdArrowBackdrop: CALayer?
            var createdIPadResizeBackdrop: CALayer?
            var createdIPadCrosshairBackdrop: CALayer?
            var createdIPadSpecialBackdrop: CALayer?
            var createdAccessoryBackdrop: CALayer?

            if let backdropCls = NSClassFromString("CABackdropLayer") as? CALayer.Type {
                let bLayer = backdropCls.init()
                bLayer.setValue(true, forKey: "windowServerAware")
                bLayer.setValue(true, forKey: "allowsInPlaceFiltering")
                bLayer.setValue(true, forKey: "disableFilterCache")
                bLayer.setValue(true, forKey: "enabled")
                bLayer.setValue(1.0, forKey: "scale")
                bLayer.setValue("ApplePointerMaterialBackdrop", forKey: "groupName")
                bLayer.setValue("hostingNamespacedContext", forKey: "groupNamespace")
                bLayer.setValue(false, forKey: "usesGlobalGroupNamespace")
                bLayer.setValue(false, forKey: "tracksLuma")
                bLayer.actions = Self.disabledLayerActions
                if let cmFilter {
                    bLayer.setValue([cmFilter], forKey: "filters")
                }
                bLayer.contentsScale = screen.backingScaleFactor
                material.addSublayer(bLayer)
                createdBackdrop = bLayer

                let lumaLayer = backdropCls.init()
                lumaLayer.setValue(true, forKey: "windowServerAware")
                lumaLayer.setValue(false, forKey: "allowsInPlaceFiltering")
                lumaLayer.setValue(false, forKey: "enabled")
                lumaLayer.setValue(true, forKey: "captureOnly")
                lumaLayer.setValue(1.0, forKey: "scale")
                lumaLayer.setValue("ApplePointerLumaBackdrop", forKey: "groupName")
                lumaLayer.setValue("hostingNamespacedContext", forKey: "groupNamespace")
                lumaLayer.setValue(false, forKey: "usesGlobalGroupNamespace")
                lumaLayer.setValue(true, forKey: "tracksLuma")
                lumaLayer.setValue(0.14, forKey: "lumaUpdateRate")
                lumaLayer.delegate = bridge
                lumaLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                lumaLayer.zPosition = 50
                lumaLayer.isHidden = true
                lumaLayer.contentsScale = screen.backingScaleFactor
                lumaLayer.actions = Self.disabledLayerActions
                rootLayer.addSublayer(lumaLayer)
                createdLumaBackdrop = lumaLayer

                let rbLayer = backdropCls.init()
                rbLayer.setValue(true, forKey: "windowServerAware")
                rbLayer.setValue(true, forKey: "allowsInPlaceFiltering")
                rbLayer.setValue(true, forKey: "disableFilterCache")
                rbLayer.setValue(true, forKey: "enabled")
                rbLayer.setValue(1.0, forKey: "scale")
                rbLayer.setValue("ApplePointerResizeBackdrop", forKey: "groupName")
                rbLayer.setValue("hostingNamespacedContext", forKey: "groupNamespace")
                rbLayer.setValue(false, forKey: "usesGlobalGroupNamespace")
                rbLayer.setValue(false, forKey: "tracksLuma")
                rbLayer.actions = Self.disabledLayerActions
                if let resizeCM = filterCls?.perform(filterSel, with: "colorMatrix")?.takeUnretainedValue() as? NSObject {
                    resizeCM.setValue("colorMatrix", forKey: "name")
                    rbLayer.setValue([resizeCM], forKey: "filters")
                }
                rbLayer.contentsScale = screen.backingScaleFactor
                createdIPadResizeBackdrop = rbLayer

                let cbLayer = backdropCls.init()
                cbLayer.setValue(true, forKey: "windowServerAware")
                cbLayer.setValue(true, forKey: "allowsInPlaceFiltering")
                cbLayer.setValue(true, forKey: "disableFilterCache")
                cbLayer.setValue(true, forKey: "enabled")
                cbLayer.setValue(1.0, forKey: "scale")
                cbLayer.setValue("ApplePointerCrosshairBackdrop", forKey: "groupName")
                cbLayer.setValue("hostingNamespacedContext", forKey: "groupNamespace")
                cbLayer.setValue(false, forKey: "usesGlobalGroupNamespace")
                cbLayer.setValue(false, forKey: "tracksLuma")
                cbLayer.actions = Self.disabledLayerActions
                if let crossCM = filterCls?.perform(filterSel, with: "colorMatrix")?.takeUnretainedValue() as? NSObject {
                    crossCM.setValue("colorMatrix", forKey: "name")
                    cbLayer.setValue([crossCM], forKey: "filters")
                }
                cbLayer.contentsScale = screen.backingScaleFactor
                createdIPadCrosshairBackdrop = cbLayer

                func makeGlyphBackdrop(groupName: String) -> CALayer {
                    let gl = backdropCls.init()
                    gl.setValue(true, forKey: "windowServerAware")
                    gl.setValue(true, forKey: "allowsInPlaceFiltering")
                    gl.setValue(true, forKey: "disableFilterCache")
                    gl.setValue(true, forKey: "enabled")
                    gl.setValue(1.0, forKey: "scale")
                    gl.setValue(groupName, forKey: "groupName")
                    gl.setValue("hostingNamespacedContext", forKey: "groupNamespace")
                    gl.setValue(false, forKey: "usesGlobalGroupNamespace")
                    gl.setValue(false, forKey: "tracksLuma")
                    gl.actions = Self.disabledLayerActions
                    if let cm = filterCls?.perform(filterSel, with: "colorMatrix")?.takeUnretainedValue() as? NSObject {
                        cm.setValue("colorMatrix", forKey: "name")
                        gl.setValue([cm], forKey: "filters")
                    }
                    gl.contentsScale = screen.backingScaleFactor
                    return gl
                }
                createdIPadSpecialBackdrop = makeGlyphBackdrop(groupName: "ApplePointerSpecialBackdrop")
                createdAccessoryBackdrop = makeGlyphBackdrop(groupName: "ApplePointerAccessoryBackdrop")
                let arrowBackdrop = makeGlyphBackdrop(groupName: "ApplePointerArrowBackdrop")
                arrowBackdrop.setValue(false, forKey: "enabled")
                createdArrowBackdrop = arrowBackdrop

                fputs("[ApplePointer] Overlay screen=\(screen.frame) level=\(panel.level.rawValue) CABackdropLayer+CAFilter(colorMatrix=\(cmFilter != nil)) + lumaBackdrop initialized\n", stderr)
                fflush(stderr)
            } else {
                let fallback = CALayer()
                fallback.backgroundColor = NSColor(white: 0.45, alpha: 0.65).cgColor
                material.addSublayer(fallback)
                createdFallback = fallback
                fputs("[ApplePointer] Overlay screen=\(screen.frame) using fallbackTintLayer (CABackdropLayer unavailable)\n", stderr)
                fflush(stderr)
            }

            let dotVividTint = CALayer()
            dotVividTint.isHidden = true
            dotVividTint.actions = Self.disabledLayerActions
            material.addSublayer(dotVividTint)

            let beamContrast = CALayer()
            beamContrast.isHidden = true
            beamContrast.actions = Self.disabledLayerActions
            material.addSublayer(beamContrast)

            self.backdropLayer = createdBackdrop
            self.lumaBackdropLayer = createdLumaBackdrop
            self.fallbackTintLayer = createdFallback
            self.dotVividTintLayer = dotVividTint
            self.beamContrastLayer = beamContrast
            self.arrowBackdropLayer = createdArrowBackdrop
            self.ipadResizeBackdropLayer = createdIPadResizeBackdrop
            self.ipadCrosshairBackdropLayer = createdIPadCrosshairBackdrop
            self.ipadSpecialBackdropLayer = createdIPadSpecialBackdrop
            self.accessoryBackdropLayer = createdAccessoryBackdrop

            let specMask = CALayer()
            specMask.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            specMask.masksToBounds = true
            specMask.cornerCurve = .continuous

            let specImg = CALayer()
            specImg.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            specImg.contents = specularCGImage
            specImg.contentsGravity = .resizeAspect
            specImg.bounds = CGRect(x: 0, y: 0, width: 150, height: 150)
            specImg.opacity = 0.0
            if let plusL = filterCls?.perform(filterSel, with: "plusL")?.takeUnretainedValue() {
                specImg.compositingFilter = plusL
            }
            specMask.addSublayer(specImg)

            let centerDot = CAShapeLayer()
            centerDot.strokeColor = nil
            centerDot.isHidden = true
            centerDot.actions = Self.disabledLayerActions

            container.addSublayer(material)
            container.addSublayer(specMask)
            container.addSublayer(centerDot)
            rootLayer.addSublayer(container)

            self.glass = PointerGlass(container: container, scale: screen.backingScaleFactor)
            let arrowSize = PadArrow.size
            let arrowScale = max(4.0, screen.backingScaleFactor)
            let arrowContainer = CALayer()
            arrowContainer.bounds = CGRect(origin: .zero, size: arrowSize)
            arrowContainer.anchorPoint = PadArrow.anchorPoint
            arrowContainer.zPosition = 110
            arrowContainer.isHidden = true
            arrowContainer.actions = Self.disabledLayerActions

            let arrowClip = CALayer()
            arrowClip.frame = CGRect(origin: .zero, size: arrowSize)
            arrowClip.actions = Self.disabledLayerActions
            let arrowMask = CAShapeLayer()
            arrowMask.frame = CGRect(origin: .zero, size: arrowSize)
            arrowMask.fillColor = NSColor.white.cgColor
            arrowMask.path = PadArrow.outline
            arrowMask.contentsScale = arrowScale
            arrowMask.actions = Self.disabledLayerActions
            arrowClip.mask = arrowMask

            if let createdArrowBackdrop {
                createdArrowBackdrop.frame = CGRect(origin: .zero, size: arrowSize)
                createdArrowBackdrop.contentsScale = arrowScale
                arrowClip.addSublayer(createdArrowBackdrop)
            }

            let arrowFallback = CALayer()
            arrowFallback.frame = CGRect(origin: .zero, size: arrowSize)
            arrowFallback.isHidden = createdArrowBackdrop != nil
            arrowFallback.actions = Self.disabledLayerActions
            arrowClip.addSublayer(arrowFallback)
            arrowContainer.addSublayer(arrowClip)

            let arrowRim = CAShapeLayer()
            arrowRim.frame = CGRect(origin: .zero, size: arrowSize)
            arrowRim.path = PadArrow.outline
            arrowRim.fillColor = nil
            arrowRim.lineJoin = .round
            arrowRim.contentsScale = arrowScale
            arrowRim.actions = Self.disabledLayerActions
            arrowContainer.addSublayer(arrowRim)
            rootLayer.addSublayer(arrowContainer)

            // 3. Authentic iPadOS Translucent Resize Cursor layer (CABackdropLayer + UIPointerAccessory)
            let ipadResizeSize = IPadResizePaths.canvasSize
            let ipadResizeContainer = CALayer()
            ipadResizeContainer.bounds = CGRect(origin: .zero, size: ipadResizeSize)
            ipadResizeContainer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            ipadResizeContainer.zPosition = 115
            ipadResizeContainer.isHidden = true

            let ipadResizeClip = CALayer()
            ipadResizeClip.frame = CGRect(origin: .zero, size: ipadResizeSize)
            let ipadResizeMask = CAShapeLayer()
            ipadResizeMask.frame = CGRect(origin: .zero, size: ipadResizeSize)
            ipadResizeMask.fillColor = NSColor.white.cgColor
            ipadResizeMask.contentsScale = screen.backingScaleFactor
            ipadResizeClip.mask = ipadResizeMask
            if let createdIPadResizeBackdrop {
                createdIPadResizeBackdrop.frame = CGRect(origin: .zero, size: ipadResizeSize)
                ipadResizeClip.addSublayer(createdIPadResizeBackdrop)
            } else {
                ipadResizeClip.backgroundColor = NSColor(white: 0.5, alpha: 0.8).cgColor
            }
            ipadResizeContainer.addSublayer(ipadResizeClip)

            let ipadResizeRim = CAShapeLayer()
            ipadResizeRim.frame = CGRect(origin: .zero, size: ipadResizeSize)
            ipadResizeRim.fillColor = nil
            ipadResizeRim.lineWidth = 0.85
            ipadResizeRim.lineJoin = .round
            ipadResizeRim.contentsScale = screen.backingScaleFactor
            ipadResizeRim.shadowColor = NSColor.black.cgColor
            ipadResizeRim.shadowOpacity = 0.24
            ipadResizeRim.shadowRadius = 1.8
            ipadResizeRim.shadowOffset = CGSize(width: 0, height: -0.6)
            ipadResizeContainer.addSublayer(ipadResizeRim)

            rootLayer.addSublayer(ipadResizeContainer)

            // 4. Authentic iPadOS Translucent Screenshot Crosshair Reticle
            let crosshairPath = IPadResizePaths.makeCrosshairPath()
            let ipadCrosshairContainer = CALayer()
            ipadCrosshairContainer.bounds = CGRect(origin: .zero, size: ipadResizeSize)
            ipadCrosshairContainer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            ipadCrosshairContainer.zPosition = 118
            ipadCrosshairContainer.isHidden = true

            let ipadCrosshairClip = CALayer()
            ipadCrosshairClip.frame = CGRect(origin: .zero, size: ipadResizeSize)
            let ipadCrosshairMask = CAShapeLayer()
            ipadCrosshairMask.frame = CGRect(origin: .zero, size: ipadResizeSize)
            ipadCrosshairMask.fillColor = NSColor.white.cgColor
            ipadCrosshairMask.path = crosshairPath
            ipadCrosshairMask.contentsScale = screen.backingScaleFactor
            ipadCrosshairClip.mask = ipadCrosshairMask
            let ipadCrosshairContrast = CALayer()
            ipadCrosshairContrast.frame = CGRect(origin: .zero, size: ipadResizeSize)
            ipadCrosshairContrast.actions = Self.disabledLayerActions
            if let createdIPadCrosshairBackdrop {
                createdIPadCrosshairBackdrop.frame = CGRect(origin: .zero, size: ipadResizeSize)
                ipadCrosshairClip.addSublayer(createdIPadCrosshairBackdrop)
            } else {
                ipadCrosshairClip.backgroundColor = NSColor(white: 0.5, alpha: 0.85).cgColor
            }
            ipadCrosshairClip.addSublayer(ipadCrosshairContrast)
            ipadCrosshairContainer.addSublayer(ipadCrosshairClip)

            let ipadCrosshairRim = CAShapeLayer()
            ipadCrosshairRim.frame = CGRect(origin: .zero, size: ipadResizeSize)
            ipadCrosshairRim.path = crosshairPath
            ipadCrosshairRim.fillColor = nil
            ipadCrosshairRim.lineWidth = 0.85
            ipadCrosshairRim.lineJoin = .round
            ipadCrosshairRim.contentsScale = screen.backingScaleFactor
            ipadCrosshairRim.shadowColor = NSColor.black.cgColor
            ipadCrosshairRim.shadowOpacity = 0.28
            ipadCrosshairRim.shadowRadius = 1.6
            ipadCrosshairRim.shadowOffset = .zero
            ipadCrosshairContainer.addSublayer(ipadCrosshairRim)
            rootLayer.addSublayer(ipadCrosshairContainer)

            // 5. Unified iPadOS Translucent Special Cursors layer
            let specialSize = IPadSpecialCursorPaths.canvasSize
            let ipadSpecialContainer = CALayer()
            ipadSpecialContainer.bounds = CGRect(origin: .zero, size: specialSize)
            ipadSpecialContainer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            ipadSpecialContainer.zPosition = 117
            ipadSpecialContainer.isHidden = true
            ipadSpecialContainer.actions = Self.disabledLayerActions

            let ipadSpecialClip = CALayer()
            ipadSpecialClip.frame = CGRect(origin: .zero, size: specialSize)
            ipadSpecialClip.actions = Self.disabledLayerActions
            let ipadSpecialMask = CAShapeLayer()
            ipadSpecialMask.frame = CGRect(origin: .zero, size: specialSize)
            ipadSpecialMask.fillColor = NSColor.white.cgColor
            ipadSpecialMask.fillRule = .evenOdd
            ipadSpecialMask.contentsScale = screen.backingScaleFactor
            ipadSpecialMask.actions = Self.disabledLayerActions
            ipadSpecialClip.mask = ipadSpecialMask
            if let createdIPadSpecialBackdrop {
                createdIPadSpecialBackdrop.frame = CGRect(origin: .zero, size: specialSize)
                ipadSpecialClip.addSublayer(createdIPadSpecialBackdrop)
            } else {
                ipadSpecialClip.backgroundColor = NSColor(white: 0.5, alpha: 0.85).cgColor
            }
            ipadSpecialContainer.addSublayer(ipadSpecialClip)

            let ipadSpecialRim = CAShapeLayer()
            ipadSpecialRim.frame = CGRect(origin: .zero, size: specialSize)
            ipadSpecialRim.fillColor = nil
            ipadSpecialRim.lineWidth = 0.85
            ipadSpecialRim.lineJoin = .round
            ipadSpecialRim.lineCap = .round
            ipadSpecialRim.contentsScale = screen.backingScaleFactor
            ipadSpecialRim.shadowColor = NSColor.black.cgColor
            ipadSpecialRim.shadowOpacity = 0.25
            ipadSpecialRim.shadowRadius = 1.8
            ipadSpecialRim.shadowOffset = CGSize(width: 0, height: -0.6)
            ipadSpecialRim.actions = Self.disabledLayerActions
            ipadSpecialContainer.addSublayer(ipadSpecialRim)
            rootLayer.addSublayer(ipadSpecialContainer)

            // 6. Authentic Apple UIPointerAccessory directional arrows layer
            let accContainer = CALayer()
            accContainer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            accContainer.zPosition = 104
            accContainer.isHidden = true
            accContainer.actions = Self.disabledLayerActions

            let accClip = CALayer()
            accClip.actions = Self.disabledLayerActions
            let accMask = CAShapeLayer()
            accMask.fillColor = NSColor.white.cgColor
            accMask.contentsScale = screen.backingScaleFactor
            accMask.actions = Self.disabledLayerActions
            accClip.mask = accMask
            if let createdAccessoryBackdrop {
                accClip.addSublayer(createdAccessoryBackdrop)
            } else {
                accClip.backgroundColor = NSColor(white: 0.5, alpha: 0.8).cgColor
            }
            accContainer.addSublayer(accClip)

            let accRim = CAShapeLayer()
            accRim.fillColor = nil
            accRim.lineWidth = 0.75
            accRim.lineJoin = .round
            accRim.contentsScale = screen.backingScaleFactor
            accRim.actions = Self.disabledLayerActions
            accContainer.addSublayer(accRim)
            rootLayer.addSublayer(accContainer)

            // 7. VS Code-style Smooth Typing Caret
            let caretLayer = CALayer()
            caretLayer.zPosition = 108
            caretLayer.isHidden = true
            caretLayer.cornerRadius = 1.0
            caretLayer.cornerCurve = .continuous
            caretLayer.shadowOpacity = 0.0
            caretLayer.actions = Self.disabledLayerActions
            rootLayer.addSublayer(caretLayer)

            // 8. Translucent inner pointer dot when snapped to large cards/widgets/Stage Manager tiles
            let innerDot = CALayer()
            innerDot.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            innerDot.zPosition = 109
            innerDot.isHidden = true
            innerDot.borderWidth = 0.9
            innerDot.shadowColor = NSColor.black.cgColor
            innerDot.shadowRadius = 2.2
            innerDot.shadowOffset = CGSize(width: 0, height: -0.6)
            innerDot.actions = Self.disabledLayerActions
            rootLayer.addSublayer(innerDot)

            self.panel = panel
            self.rootLayer = rootLayer
            self.activeMolecularGroup = MolecularGlassGroup(parent: rootLayer, scale: screen.backingScaleFactor, zPosition: 99, groupSuffix: "Active")
            self.outgoingMolecularGroup = MolecularGlassGroup(parent: rootLayer, scale: screen.backingScaleFactor, zPosition: 98, groupSuffix: "Outgoing")
            self.pointerContainerLayer = container
            self.materialContainerLayer = material
            self.organicContourMaskLayer = organicMask
            self.specularMaskLayer = specMask
            self.specularImageLayer = specImg
            self.axCenterDotLayer = centerDot
            self.smoothCaretLayer = caretLayer
            self.innerPointerLayer = innerDot
            self.arrowContainerLayer = arrowContainer
            self.arrowBackdropClipLayer = arrowClip
            self.arrowFallbackLayer = arrowFallback
            self.arrowRimLayer = arrowRim
            self.ipadResizeContainerLayer = ipadResizeContainer
            self.ipadResizeBackdropClipLayer = ipadResizeClip
            self.ipadResizeMaskLayer = ipadResizeMask
            self.ipadResizeRimLayer = ipadResizeRim
            self.ipadCrosshairContainerLayer = ipadCrosshairContainer
            self.ipadCrosshairBackdropClipLayer = ipadCrosshairClip
            self.ipadCrosshairContrastLayer = ipadCrosshairContrast
            self.ipadCrosshairRimLayer = ipadCrosshairRim
            self.ipadSpecialContainerLayer = ipadSpecialContainer
            self.ipadSpecialBackdropClipLayer = ipadSpecialClip
            self.ipadSpecialMaskLayer = ipadSpecialMask
            self.ipadSpecialRimLayer = ipadSpecialRim
            self.accessoryContainerLayer = accContainer
            self.accessoryBackdropClipLayer = accClip
            self.accessoryMaskLayer = accMask
            self.accessoryRimLayer = accRim

            panel.orderFrontRegardless()
        }

        func hide() {
            glass.hide()
            activeMolecularGroup.hide()
            outgoingMolecularGroup.hide()
            lastRenderedState = nil
            if !pointerContainerLayer.isHidden {
                pointerContainerLayer.isHidden = true
            }
            if !arrowContainerLayer.isHidden {
                arrowContainerLayer.isHidden = true
            }
            if isArrowBackdropEnabled {
                arrowBackdropLayer?.setValue(false, forKey: "enabled")
                isArrowBackdropEnabled = false
            }
            if !ipadResizeContainerLayer.isHidden {
                ipadResizeContainerLayer.isHidden = true
            }
            if !ipadCrosshairContainerLayer.isHidden {
                ipadCrosshairContainerLayer.isHidden = true
            }
            if !ipadSpecialContainerLayer.isHidden {
                ipadSpecialContainerLayer.isHidden = true
            }
            if !accessoryContainerLayer.isHidden {
                accessoryContainerLayer.isHidden = true
            }
            if !innerPointerLayer.isHidden {
                innerPointerLayer.isHidden = true
            }
            if let lumaBackdropLayer, !lumaBackdropLayer.isHidden {
                lumaBackdropLayer.isHidden = true
            }
            if let lumaBackdropLayer, isLumaLayerEnabled {
                lumaBackdropLayer.setValue(false, forKey: "enabled")
                isLumaLayerEnabled = false
            }
        }

        func renderSmoothCaret(_ caret: SmoothCaretRenderState, primaryHeight: CGFloat, visible: Bool) {
            guard visible && caret.isVisible && caret.opacity > 0.01 else {
                if !smoothCaretLayer.isHidden {
                    smoothCaretLayer.isHidden = true
                }
                return
            }
            let appKitCenter = CGPoint(x: caret.rect.midX, y: primaryHeight - caret.rect.midY)
            guard screen.frame.contains(appKitCenter) else {
                if !smoothCaretLayer.isHidden {
                    smoothCaretLayer.isHidden = true
                }
                return
            }
            let localCenter = CGPoint(
                x: appKitCenter.x - screen.frame.origin.x,
                y: appKitCenter.y - screen.frame.origin.y
            )
            if smoothCaretLayer.isHidden {
                smoothCaretLayer.isHidden = false
            }
            smoothCaretLayer.bounds = CGRect(origin: .zero, size: caret.rect.size)
            smoothCaretLayer.position = localCenter
            smoothCaretLayer.cornerRadius = caret.rect.width * 0.5
            // Use Apple's system accent caret color with a gentle luminous halo so the gliding typing caret
            // stays crisp on both light and dark editors regardless of where the mouse pointer is parked.
            let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.systemBlue
            let caretColor = accent.blended(withFraction: 0.18, of: .white) ?? accent
            smoothCaretLayer.backgroundColor = caretColor.cgColor
            smoothCaretLayer.shadowColor = accent.cgColor
            smoothCaretLayer.shadowRadius = 2.6
            smoothCaretLayer.shadowOffset = .zero
            smoothCaretLayer.shadowOpacity = 0.42
            smoothCaretLayer.opacity = Float(caret.opacity)
        }

        func render(
            state: PointerRenderState,
            localCenter: CGPoint,
            primaryHeight: CGFloat,
            visible: Bool
        ) {
            guard visible else {
                hide()
                return
            }
            let isProtectedBackdrop = lumaBridge.isProtectedBackdrop
            if let prev = lastRenderedState,
               prev == state,
               isProtectedBackdrop == lastRenderedProtectedBackdrop,
               abs(localCenter.x - lastRenderedLocalCenter.x) < 0.01,
               abs(localCenter.y - lastRenderedLocalCenter.y) < 0.01 {
                return
            }
            lastRenderedState = state
            lastRenderedLocalCenter = localCenter
            lastRenderedProtectedBackdrop = isProtectedBackdrop

            let tip = CGPoint(x: localCenter.x + state.specularOffset.x, y: localCenter.y - state.specularOffset.y)
            let organicRadii = state.organicContourRadii
            let hasOrganicContour = (organicRadii?.count == OrganicContour.sampleCount)
            let bounds: CGRect
            if let organicRadii, hasOrganicContour {
                let maxR = max(organicRadii.max() ?? 10.0, 8.0)
                let side = ceil(maxR * 2.0 + 4.0)
                bounds = CGRect(x: 0.0, y: 0.0, width: side, height: side)
            } else {
                bounds = CGRect(origin: .zero, size: state.size)
            }
            let mid = CGPoint(x: bounds.midX, y: bounds.midY)
            let maxCornerRadius = min(bounds.width, bounds.height) * 0.5
            let clampedCornerRadius = max(0.0, min(state.cornerRadius, maxCornerRadius))

            // 1. Neutral captureOnly luma sensor positioned under the active pointer
            if let lumaBackdropLayer {
                let shouldTrackLuma = state.opacity > 0.02
                if shouldTrackLuma != isLumaLayerEnabled {
                    lumaBackdropLayer.setValue(shouldTrackLuma, forKey: "enabled")
                    isLumaLayerEnabled = shouldTrackLuma
                }
                if shouldTrackLuma {
                    if lumaBackdropLayer.isHidden {
                        lumaBackdropLayer.isHidden = false
                    }
                    if state.arrowBlend > 0.5 {
                        let probeSide = max(20.0, 22.0 * state.pointerSizeMultiplier)
                        lumaBackdropLayer.bounds = CGRect(x: 0, y: 0, width: probeSide, height: probeSide)
                        lumaBackdropLayer.position = CGPoint(
                            x: tip.x + 6.0 * state.pointerSizeMultiplier,
                            y: tip.y - 8.5 * state.pointerSizeMultiplier
                        )
                        lumaBackdropLayer.transform = CATransform3DIdentity
                    } else {
                        lumaBackdropLayer.bounds = bounds
                        lumaBackdropLayer.position = localCenter
                        lumaBackdropLayer.transform = CATransform3DMakeScale(state.totalScale, state.totalScale, 1.0)
                    }
                } else if !lumaBackdropLayer.isHidden {
                    lumaBackdropLayer.isHidden = true
                }
            }

            // 2. Material rounded-rect / Text I-beam / iPadOS Dot layer
            let isLiquidGlass = state.materialPreset == .liquidGlass
            let shapeMaskOpacity = state.shapeOpacity
            let molecular = state.molecular
            if let molecular {
                activeMolecularGroup.update(
                    silhouette: molecular.silhouette,
                    style: molecular.style,
                    conformity: molecular.conformity,
                    progress: molecular.progress,
                    alphaMultiplier: shapeMaskOpacity,
                    focusPoint: molecular.focusPoint,
                    slipOffset: molecular.slipOffset,
                    isLargeSurface: molecular.isLargeSurface,
                    dotDiameter: state.size.width,
                    state: state,
                    intensity: molecular.intensity,
                    rimOpacity: molecular.rimOpacity,
                    screenFrame: screen.frame,
                    primaryHeight: primaryHeight,
                    isProtectedBackdrop: isProtectedBackdrop,
                    cache: molecularGlassCache
                )
                if let outSil = molecular.outgoingSilhouette, molecular.outgoingOpacity > 0.01 {
                    outgoingMolecularGroup.update(
                        silhouette: outSil,
                        style: molecular.style,
                        conformity: molecular.conformity,
                        progress: 1.0,
                        alphaMultiplier: shapeMaskOpacity * molecular.outgoingOpacity,
                        focusPoint: molecular.focusPoint,
                        slipOffset: .zero,
                        isLargeSurface: outSil.span >= molecular.silhouette.span ? molecular.isLargeSurface : false,
                        dotDiameter: state.size.width,
                        state: state,
                        intensity: molecular.intensity,
                        rimOpacity: molecular.rimOpacity * 0.7,
                        screenFrame: screen.frame,
                        primaryHeight: primaryHeight,
                        isProtectedBackdrop: isProtectedBackdrop,
                        cache: molecularGlassCache
                    )
                } else {
                    outgoingMolecularGroup.hide()
                }
            } else {
                activeMolecularGroup.hide()
                outgoingMolecularGroup.hide()
            }
            let dotMeltAlpha = molecular?.dotMeltAlpha ?? 1.0
            let dotMeltScale: CGFloat = molecular != nil ? (1.0 + 0.25 * (1.0 - dotMeltAlpha)) : 1.0
            let rectEffectiveOpacity = state.opacity * shapeMaskOpacity * dotMeltAlpha
            if rectEffectiveOpacity > 0.005 {
                if pointerContainerLayer.isHidden {
                    pointerContainerLayer.isHidden = false
                }
                pointerContainerLayer.bounds = bounds
                pointerContainerLayer.position = localCenter
                if abs(state.perspectiveTiltY) > 0.001 {
                    // True 3D perspective tilt matching macOS Stage Manager cards
                    var transform = CATransform3DIdentity
                    transform.m34 = -1.0 / 650.0
                    transform = CATransform3DRotate(transform, state.perspectiveTiltY, 0.0, 1.0, 0.0)
                    transform = CATransform3DScale(
                        transform,
                        state.totalScale * state.elasticScaleX,
                        state.totalScale * state.elasticScaleY,
                        1.0
                    )
                    pointerContainerLayer.transform = transform
                } else {
                    pointerContainerLayer.transform = CATransform3DMakeScale(
                        state.totalScale * state.elasticScaleX * dotMeltScale,
                        state.totalScale * state.elasticScaleY * dotMeltScale,
                        1.0
                    )
                }
                pointerContainerLayer.opacity = Float(rectEffectiveOpacity)

                if state.isBeam {
                    pointerContainerLayer.shadowColor = (state.isDarkBackground ? NSColor.black : NSColor.white).cgColor
                    pointerContainerLayer.shadowOpacity = 0.45
                    pointerContainerLayer.shadowRadius = 1.4
                    pointerContainerLayer.shadowOffset = .zero
                    pointerContainerLayer.shadowPath = nil
                } else if pointerContainerLayer.shadowOpacity != 0 {
                    pointerContainerLayer.shadowOpacity = 0
                    pointerContainerLayer.shadowPath = nil
                }

                applyBlur(state.blurRadius, to: pointerContainerLayer, filter: gaussianBlurFilter, activeFlag: &isBlurFilterActive, lastRadius: &lastBlurRadius)

                materialContainerLayer.bounds = bounds
                materialContainerLayer.position = mid
                let contour = organicRadii.map { Self.makeSmoothOrganicPath(radii: $0, center: mid) }
                let hasLens = glass.update(state, container: pointerContainerLayer, radius: clampedCornerRadius,
                                           contour: contour,
                                           protected: isProtectedBackdrop)
                materialContainerLayer.isHidden = hasLens
                materialContainerLayer.opacity = Float(state.intensity)
                specularMaskLayer.cornerCurve = hasLens ? .circular : .continuous
                if materialContainerLayer.borderWidth != 0 {
                    materialContainerLayer.borderWidth = 0
                    materialContainerLayer.borderColor = nil
                }
                if let contour {
                    organicContourMaskLayer.frame = bounds
                    organicContourMaskLayer.path = contour
                    if !isOrganicMaskActive {
                        materialContainerLayer.cornerRadius = 0.0
                        materialContainerLayer.mask = organicContourMaskLayer
                        isOrganicMaskActive = true
                    }
                } else {
                    if isOrganicMaskActive {
                        materialContainerLayer.mask = nil
                        isOrganicMaskActive = false
                    }
                    materialContainerLayer.cornerRadius = clampedCornerRadius
                }

                if let backdropLayer {
                    backdropLayer.frame = bounds
                    if state.colorMatrix != lastAppliedMatrix {
                        backdropLayer.setValue(state.colorMatrix.asNSValue(), forKeyPath: "filters.colorMatrix.inputColorMatrix")
                        lastAppliedMatrix = state.colorMatrix
                    }
                } else if let fallbackTintLayer {
                    fallbackTintLayer.frame = bounds
                    let white: CGFloat = state.isDarkBackground ? 0.92 : 0.22
                    fallbackTintLayer.backgroundColor = NSColor(white: white, alpha: 0.72).cgColor
                }

                // Only apply non-backdrop fallback tint when WindowServer explicitly reports a protected
                // DRM/unsamplable fullscreen surface so the pointer never disappears; on all normal surfaces,
                // let Apple's pure CABackdropLayer + CAColorMatrix render cleanly with zero extra tint layers.
                if isProtectedBackdrop && !state.isBeam {
                    dotVividTintLayer.isHidden = false
                    dotVividTintLayer.frame = bounds
                    let t = state.lumaMix
                    let tintWhite: CGFloat = 0.16 + (0.94 - 0.16) * t
                    let tintAlpha: CGFloat = state.isSnapped ? 0.28 : 0.58
                    dotVividTintLayer.backgroundColor = NSColor(white: tintWhite, alpha: tintAlpha).cgColor
                } else if !dotVividTintLayer.isHidden {
                    dotVividTintLayer.isHidden = true
                }

                if state.isBeam {
                    beamContrastLayer.isHidden = false
                    beamContrastLayer.frame = bounds
                    let t = state.lumaMix
                    let coreWhite: CGFloat = 0.14 + (0.96 - 0.14) * t
                    let coreAlpha: CGFloat = state.highContrast ? 0.65 : 0.42
                    beamContrastLayer.backgroundColor = NSColor(white: coreWhite, alpha: coreAlpha).cgColor
                } else if !beamContrastLayer.isHidden {
                    beamContrastLayer.isHidden = true
                }

                specularMaskLayer.bounds = bounds
                specularMaskLayer.position = mid
                specularMaskLayer.cornerRadius = clampedCornerRadius
                specularImageLayer.position = CGPoint(
                    x: mid.x + state.specularOffset.x,
                    y: mid.y - state.specularOffset.y
                )
                specularImageLayer.transform = CATransform3DMakeScale(state.specularScale, state.specularScale, 1.0)
                let visualSpecular = state.isSnapped && !state.isBeam && !state.highContrast
                    ? min(hasLens ? 0.11 : 0.24, state.specularAlpha * (isLiquidGlass ? 2.2 : 1.6))
                    : 0.0
                specularImageLayer.opacity = Float(visualSpecular)

                if state.showCenterDot {
                    axCenterDotLayer.isHidden = false
                    let dotR: CGFloat = max(1.8, min(3.8, min(bounds.width, bounds.height) * 0.19))
                    let dotRect = CGRect(x: mid.x - dotR, y: mid.y - dotR, width: dotR * 2, height: dotR * 2)
                    axCenterDotLayer.frame = bounds
                    axCenterDotLayer.path = CGPath(ellipseIn: dotRect, transform: nil)
                    axCenterDotLayer.fillColor = (state.isDarkBackground ? NSColor.white : NSColor.black).withAlphaComponent(0.85).cgColor
                } else {
                    axCenterDotLayer.isHidden = true
                }
            } else if !pointerContainerLayer.isHidden {
                glass.hide()
                pointerContainerLayer.isHidden = true
            }

            // 2b. Inner pointer dot inside large snapped cards, widgets, notifications & Stage Manager tiles
            let innerOpacity = state.opacity * state.innerPointerAlpha * shapeMaskOpacity
            if innerOpacity > 0.01 {
                if innerPointerLayer.isHidden {
                    innerPointerLayer.isHidden = false
                }
                let isMolecularDot = state.molecular != nil
                let baseInnerSide: CGFloat = isMolecularDot ? 9.5 : 11.5
                let side = max(8.5, min(16.0, baseInnerSide * state.pointerSizeMultiplier))
                innerPointerLayer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
                innerPointerLayer.cornerRadius = side * 0.5
                innerPointerLayer.position = CGPoint(
                    x: localCenter.x + state.innerPointerOffset.x,
                    y: localCenter.y - state.innerPointerOffset.y
                )
                let innerPopScale: CGFloat = isMolecularDot ? (0.55 + 0.45 * state.innerPointerAlpha) : 1.0
                innerPointerLayer.transform = CATransform3DMakeScale(state.totalScale * innerPopScale, state.totalScale * innerPopScale, 1.0)
                let t = state.lumaMix
                let fillWhite: CGFloat = isMolecularDot ? (0.14 + (0.98 - 0.14) * t) : (0.18 + (0.96 - 0.18) * t)
                let fillAlpha: CGFloat = state.highContrast ? 0.90 : (isMolecularDot ? (0.82 + 0.10 * t) : (0.58 + 0.12 * t))
                innerPointerLayer.backgroundColor = NSColor(white: fillWhite, alpha: fillAlpha).cgColor
                let rimWhite: CGFloat = isMolecularDot ? (state.isDarkBackground ? 0.12 : 0.98) : (state.isDarkBackground ? 1.0 : 0.96)
                innerPointerLayer.borderColor = NSColor(white: rimWhite, alpha: isMolecularDot ? 0.72 : (state.isDarkBackground ? 0.52 : 0.44)).cgColor
                innerPointerLayer.shadowOpacity = state.isDarkBackground ? 0.30 : 0.18
                innerPointerLayer.opacity = Float(innerOpacity)
            } else if !innerPointerLayer.isHidden {
                innerPointerLayer.isHidden = true
            }

            let arrowOpacity = state.opacity * state.arrowBlend
            let showArrow = arrowOpacity > 0.005
            arrowContainerLayer.isHidden = !showArrow
            if showArrow {
                let scale = state.pointerSizeMultiplier * state.totalScale * (0.84 + 0.16 * state.arrowBlend)
                arrowContainerLayer.position = tip
                arrowContainerLayer.transform = CATransform3DMakeScale(scale, scale, 1)
                arrowContainerLayer.opacity = Float(arrowOpacity)

                let t = state.lumaMix
                let useFallback = arrowBackdropLayer == nil
                    || isProtectedBackdrop
                    || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                let materialAlpha: CGFloat = state.highContrast
                    ? 1.0
                    : ApplePointerConstants.Material.materialAlphaDot
                arrowBackdropClipLayer.opacity = Float(materialAlpha)

                if useFallback {
                    if isArrowBackdropEnabled {
                        arrowBackdropLayer?.setValue(false, forKey: "enabled")
                        isArrowBackdropEnabled = false
                    }
                    arrowBackdropLayer?.isHidden = true
                    arrowFallbackLayer.isHidden = false
                    let grayWhite: CGFloat = 0.44 + (0.88 - 0.44) * t
                    let grayAlpha: CGFloat = state.highContrast ? 0.96 : 0.85
                    arrowFallbackLayer.backgroundColor = NSColor(white: grayWhite, alpha: grayAlpha).cgColor
                } else {
                    arrowFallbackLayer.isHidden = true
                    arrowBackdropLayer?.isHidden = false
                    if !isArrowBackdropEnabled {
                        arrowBackdropLayer?.setValue(true, forKey: "enabled")
                        isArrowBackdropEnabled = true
                    }
                    if let arrowBackdropLayer, state.arrowColorMatrix != lastArrowMatrix {
                        arrowBackdropLayer.setValue(
                            state.arrowColorMatrix.asNSValue(),
                            forKeyPath: "filters.colorMatrix.inputColorMatrix"
                        )
                        lastArrowMatrix = state.arrowColorMatrix
                    }
                }

                arrowRimLayer.isHidden = !state.highContrast
                if state.highContrast {
                    arrowRimLayer.strokeColor = NSColor(
                        white: state.isDarkBackground ? 0.0 : 1.0,
                        alpha: 0.72
                    ).cgColor
                    arrowRimLayer.lineWidth = 1.0
                }
            } else if isArrowBackdropEnabled {
                arrowBackdropLayer?.setValue(false, forKey: "enabled")
                isArrowBackdropEnabled = false
            }

            let resizeOpacity = state.opacity * state.resizeBlend
            if resizeOpacity > 0.005 && state.resizeKind != .none {
                let morphScale = 0.84 + 0.16 * state.resizeBlend
                let totalResizeScale = state.pointerSizeMultiplier * state.totalScale * morphScale

                if ipadResizeContainerLayer.isHidden {
                    ipadResizeContainerLayer.isHidden = false
                }
                if state.resizeKind != lastIPadResizeKind {
                    let path = IPadResizePaths.makeCenteredPath(kind: state.resizeKind)
                    ipadResizeMaskLayer.path = path
                    ipadResizeRimLayer.path = path
                    lastIPadResizeKind = state.resizeKind
                }
                ipadResizeContainerLayer.position = localCenter
                ipadResizeContainerLayer.transform = CATransform3DMakeScale(totalResizeScale, totalResizeScale, 1.0)
                ipadResizeContainerLayer.opacity = Float(resizeOpacity)

                let materialAlpha = state.highContrast ? 1.0 : ApplePointerConstants.Material.materialAlphaDot
                ipadResizeBackdropClipLayer.opacity = Float(materialAlpha)
                if let ipadResizeBackdropLayer, state.colorMatrix != lastIPadResizeMatrix {
                    ipadResizeBackdropLayer.setValue(state.colorMatrix.asNSValue(), forKeyPath: "filters.colorMatrix.inputColorMatrix")
                    lastIPadResizeMatrix = state.colorMatrix
                }

                let t = state.lumaMix
                let rimWhite: CGFloat = 0.15 + (0.95 - 0.15) * t
                ipadResizeRimLayer.strokeColor = NSColor(white: rimWhite, alpha: state.highContrast ? 0.55 : 0.30).cgColor
            } else if !ipadResizeContainerLayer.isHidden {
                ipadResizeContainerLayer.isHidden = true
            }

            // 5. Custom iPadOS Translucent Screenshot Crosshair Reticle (used in both Dot and Mouse modes)
            let crosshairOpacity = state.opacity * state.crosshairBlend
            if crosshairOpacity > 0.005 {
                let morphScale = 0.84 + 0.16 * state.crosshairBlend
                let totalCrossScale = state.pointerSizeMultiplier * state.totalScale * morphScale

                if ipadCrosshairContainerLayer.isHidden {
                    ipadCrosshairContainerLayer.isHidden = false
                }
                ipadCrosshairContainerLayer.position = localCenter
                ipadCrosshairContainerLayer.transform = CATransform3DMakeScale(totalCrossScale, totalCrossScale, 1.0)
                ipadCrosshairContainerLayer.opacity = Float(crosshairOpacity)

                let materialAlpha = state.highContrast ? 1.0 : ApplePointerConstants.Material.materialAlphaDot
                ipadCrosshairBackdropClipLayer.opacity = Float(materialAlpha)
                if let ipadCrosshairBackdropLayer, state.colorMatrix != lastIPadCrosshairMatrix {
                    ipadCrosshairBackdropLayer.setValue(state.colorMatrix.asNSValue(), forKeyPath: "filters.colorMatrix.inputColorMatrix")
                    lastIPadCrosshairMatrix = state.colorMatrix
                }

                let t = state.lumaMix
                let rimWhite: CGFloat = 0.12 + (0.96 - 0.12) * t
                let contrastWhite: CGFloat = 0.16 + (0.95 - 0.16) * t
                let contrastAlpha: CGFloat = isProtectedBackdrop ? 0.58 : (state.highContrast ? 0.46 : 0.32)
                ipadCrosshairContrastLayer.backgroundColor = NSColor(white: contrastWhite, alpha: contrastAlpha).cgColor
                ipadCrosshairRimLayer.strokeColor = NSColor(white: rimWhite, alpha: state.highContrast ? 0.78 : 0.52).cgColor
            } else if !ipadCrosshairContainerLayer.isHidden {
                ipadCrosshairContainerLayer.isHidden = true
            }

            // 6. Unified iPadOS Translucent Special Cursors
            let specialOpacity = state.opacity * state.specialCursorBlend
            if specialOpacity > 0.005 && state.specialCursorKind != .none {
                let morphScale = 0.84 + 0.16 * state.specialCursorBlend
                let totalSpecialScale = state.pointerSizeMultiplier * state.totalScale * morphScale

                if ipadSpecialContainerLayer.isHidden {
                    ipadSpecialContainerLayer.isHidden = false
                }
                if state.specialCursorKind != lastIPadSpecialKind {
                    let path = IPadSpecialCursorPaths.makePath(kind: state.specialCursorKind)
                    ipadSpecialMaskLayer.fillRule = IPadSpecialCursorPaths.usesEvenOddFill(for: state.specialCursorKind) ? .evenOdd : .nonZero
                    ipadSpecialMaskLayer.path = path
                    ipadSpecialRimLayer.path = path
                    ipadSpecialContainerLayer.anchorPoint = IPadSpecialCursorPaths.anchorPoint(for: state.specialCursorKind)
                    lastIPadSpecialKind = state.specialCursorKind
                }
                ipadSpecialContainerLayer.position = localCenter
                ipadSpecialContainerLayer.transform = CATransform3DMakeScale(totalSpecialScale, totalSpecialScale, 1.0)
                ipadSpecialContainerLayer.opacity = Float(specialOpacity)

                let materialAlpha = state.highContrast ? 1.0 : ApplePointerConstants.Material.materialAlphaDot
                ipadSpecialBackdropClipLayer.opacity = Float(materialAlpha)
                if let ipadSpecialBackdropLayer, state.colorMatrix != lastIPadSpecialMatrix {
                    ipadSpecialBackdropLayer.setValue(state.colorMatrix.asNSValue(), forKeyPath: "filters.colorMatrix.inputColorMatrix")
                    lastIPadSpecialMatrix = state.colorMatrix
                }

                let t = state.lumaMix
                let rimWhite: CGFloat = 0.14 + (0.96 - 0.14) * t
                ipadSpecialRimLayer.strokeColor = NSColor(white: rimWhite, alpha: state.highContrast ? 0.62 : 0.34).cgColor
            } else if !ipadSpecialContainerLayer.isHidden {
                ipadSpecialContainerLayer.isHidden = true
            }

            // 7. Authentic Apple UIPointerAccessory directional arrows around snapped sliders & steppers
            let accOpacity = state.opacity * state.accessoryBlend * shapeMaskOpacity
            if accOpacity > 0.005 && state.accessoryKind != .none {
                if accessoryContainerLayer.isHidden {
                    accessoryContainerLayer.isHidden = false
                }
                let sizeChanged = abs(state.size.width - lastAccessoryTargetSize.width) > 0.4
                    || abs(state.size.height - lastAccessoryTargetSize.height) > 0.4
                if state.accessoryKind != lastAccessoryKind || sizeChanged {
                    let built = IPadAccessoryPaths.makeAccessoriesPath(kind: state.accessoryKind, targetSize: state.size)
                    let accBounds = CGRect(origin: .zero, size: built.canvasSize)
                    accessoryContainerLayer.bounds = accBounds
                    accessoryBackdropClipLayer.frame = accBounds
                    accessoryBackdropLayer?.frame = accBounds
                    accessoryMaskLayer.frame = accBounds
                    accessoryMaskLayer.path = built.path
                    accessoryRimLayer.frame = accBounds
                    accessoryRimLayer.path = built.path
                    lastAccessoryKind = state.accessoryKind
                    lastAccessoryTargetSize = state.size
                }
                let accScale = state.totalScale * (0.86 + 0.14 * state.accessoryBlend)
                accessoryContainerLayer.position = localCenter
                accessoryContainerLayer.transform = CATransform3DMakeScale(accScale, accScale, 1.0)
                accessoryContainerLayer.opacity = Float(accOpacity)
                accessoryBackdropClipLayer.opacity = Float(state.highContrast ? 1.0 : ApplePointerConstants.Material.materialAlphaDot)
                if let accessoryBackdropLayer, state.colorMatrix != lastAccessoryMatrix {
                    accessoryBackdropLayer.setValue(state.colorMatrix.asNSValue(), forKeyPath: "filters.colorMatrix.inputColorMatrix")
                    lastAccessoryMatrix = state.colorMatrix
                }
                let t = state.lumaMix
                let rimWhite: CGFloat = 0.14 + (0.96 - 0.14) * t
                accessoryRimLayer.strokeColor = NSColor(white: rimWhite, alpha: state.highContrast ? 0.55 : 0.28).cgColor
            } else if !accessoryContainerLayer.isHidden {
                accessoryContainerLayer.isHidden = true
            }
        }

        private static func makeSmoothOrganicPath(radii: [CGFloat], center: CGPoint) -> CGPath {
            let n = radii.count
            guard n >= 3 else {
                return CGPath(ellipseIn: CGRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16), transform: nil)
            }
            var pts: [CGPoint] = []
            pts.reserveCapacity(n)
            for k in 0..<n {
                let angle = (CGFloat(k) / CGFloat(n)) * (.pi * 2.0)
                let r = radii[k]
                // Convert Quartz Y-down angle into AppKit Y-up layer coordinates
                pts.append(CGPoint(x: center.x + cos(angle) * r, y: center.y - sin(angle) * r))
            }
            let path = CGMutablePath()
            let lastMid = CGPoint(x: (pts[n - 1].x + pts[0].x) * 0.5, y: (pts[n - 1].y + pts[0].y) * 0.5)
            path.move(to: lastMid)
            for k in 0..<n {
                let next = pts[(k + 1) % n]
                let midPt = CGPoint(x: (pts[k].x + next.x) * 0.5, y: (pts[k].y + next.y) * 0.5)
                path.addQuadCurve(to: midPt, control: pts[k])
            }
            path.closeSubpath()
            return path
        }

        private func applyBlur(
            _ radius: CGFloat,
            to layer: CALayer,
            filter: NSObject?,
            activeFlag: inout Bool,
            lastRadius: inout CGFloat
        ) {
            if radius > 0.01, let gbFilter = filter {
                if !activeFlag {
                    gbFilter.setValue(radius, forKey: "inputRadius")
                    layer.filters = [gbFilter]
                    activeFlag = true
                    lastRadius = radius
                } else if abs(radius - lastRadius) > 0.01 {
                    layer.setValue(radius, forKeyPath: "filters.gaussianBlur.inputRadius")
                    lastRadius = radius
                }
            } else if activeFlag {
                layer.filters = nil
                activeFlag = false
                lastRadius = 0
            }
        }

    }

    private var overlays: [ScreenOverlay] = []
    private var displayLink: CADisplayLink?
    private nonisolated(unsafe) var screenObserver: NSObjectProtocol?
    private nonisolated(unsafe) var spaceObserver: NSObjectProtocol?
    private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?
    private var spaceMembershipTimer: Timer?
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var isVisible = true
    private var isCaptureSuspended = false
    private var isElevatedAboveCaptureOverlays = false
    private var cachedPrimaryDisplayHeight: CGFloat = CGDisplayBounds(CGMainDisplayID()).height
    private let specularImage: CGImage?

    var hasActiveOverlay: Bool {
        !overlays.isEmpty && displayLink != nil && isVisible
    }

    var isDisplayLinkPaused: Bool {
        displayLink?.isPaused ?? true
    }

    var onFrame: ((TimeInterval, TimeInterval) -> PointerRenderState?)?
    var onSmoothCaretFrame: ((TimeInterval, TimeInterval) -> SmoothCaretRenderState)?
    var onAfterFrame: ((TimeInterval) -> Void)?
    var onSpaceChanged: (() -> Void)?
    var onLumaChange: (@Sendable (Double) -> Void)?

    init() {
        self.specularImage = Self.makeSpecularCGImage()
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
    }

    func start() {
        rebuildScreens()
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.rebuildScreens()
                }
            }
        }
        if spaceObserver == nil {
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.ensureOverlaysOnAllSpaces()
                    self?.bringOverlaysToFront()
                    self?.onSpaceChanged?()
                }
                for delay in [0.35, 0.75] as [TimeInterval] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.ensureOverlaysOnAllSpaces()
                        self?.bringOverlaysToFront()
                    }
                }
            }
        }
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.ensureOverlaysOnAllSpaces()
                }
            }
        }
        if spaceMembershipTimer == nil {
            // Spaces restored by Dock after login (or recreated after sleep / display reconfiguration) can
            // come up without our sticky overlay panels, leaving those desktops with no pointer at all.
            let timer = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.ensureOverlaysOnAllSpaces()
                }
            }
            timer.tolerance = 1.0
            RunLoop.main.add(timer, forMode: .common)
            spaceMembershipTimer = timer
        }
    }

    /// Recreates the overlay panels when WindowServer no longer shows them on every Space.
    ///
    /// `.canJoinAllSpaces` membership is resolved against the Spaces that exist when the panel is ordered in.
    /// When ApplePointer launches at login before Dock has restored all desktops, the panels stay pinned to the
    /// first desktop only, so the pointer silently disappears on the other desktops. Fresh panels join every
    /// existing Space, so rebuilding is the reliable repair.
    func ensureOverlaysOnAllSpaces() {
        guard !overlays.isEmpty, !isCaptureSuspended else { return }
        let missingOnActiveSpace = overlays.contains { !$0.panel.isOnActiveSpace }
        let missingOnOtherSpaces = !missingOnActiveSpace
            && SpaceMembershipProbe.hasMissingSpaces(windowNumbers: overlays.map(\.panel.windowNumber))
        guard missingOnActiveSpace || missingOnOtherSpaces else { return }
        let wasPaused = isDisplayLinkPaused
        rebuildScreens()
        if isElevatedAboveCaptureOverlays {
            bringOverlaysToFront()
        }
        if wasPaused && !isVisible {
            setDisplayLinkPaused(true)
        }
    }

    func setElevatedAboveCaptureOverlays(_ elevated: Bool) {
        guard elevated != isElevatedAboveCaptureOverlays else { return }
        isElevatedAboveCaptureOverlays = elevated
        bringOverlaysToFront()
    }

    func bringOverlaysToFront() {
        guard isVisible && !isCaptureSuspended else { return }
        let targetKey: CGWindowLevelKey = isElevatedAboveCaptureOverlays
            ? .cursorWindow
            : .assistiveTechHighWindow
        let targetLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(targetKey)))
        for overlay in overlays {
            if overlay.panel.level != targetLevel {
                overlay.panel.level = targetLevel
            }
            overlay.panel.orderFrontRegardless()
        }
    }

    /// Temporarily orders overlay panels completely off-screen during active screenshot capture overlays
    /// (CleanShot X / macOS screencaptureui) so capture window-pickers and crosshairs never collide with them.
    func setCaptureSuspended(_ suspended: Bool) {
        guard suspended != isCaptureSuspended else { return }
        isCaptureSuspended = suspended
        if suspended {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for overlay in overlays {
                overlay.hide()
                overlay.panel.orderOut(nil)
            }
            CATransaction.commit()
        } else if isVisible {
            bringOverlaysToFront()
            wakeDisplayLink()
        }
    }

    func startDisplayLink() {
        guard displayLink == nil else { return }
        lastFrameTimestamp = CACurrentMediaTime()
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let link = screen.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    func setDisplayLinkPaused(_ paused: Bool) {
        guard let link = displayLink else { return }
        if link.isPaused != paused {
            if !paused {
                lastFrameTimestamp = CACurrentMediaTime()
            }
            link.isPaused = paused
        }
    }

    func wakeDisplayLink() {
        setDisplayLinkPaused(false)
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        spaceMembershipTimer?.invalidate()
        spaceMembershipTimer = nil
        for overlay in overlays {
            overlay.panel.orderOut(nil)
            overlay.panel.close()
        }
        overlays.removeAll()
    }

    func setVisible(_ visible: Bool) {
        isVisible = visible
        if !visible {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for overlay in overlays {
                overlay.hide()
            }
            CATransaction.commit()
            setDisplayLinkPaused(true)
        } else {
            wakeDisplayLink()
        }
    }

    func setScreensLumaCallback(_ callback: @escaping @Sendable (Double) -> Void) {
        onLumaChange = callback
        for overlay in overlays {
            overlay.lumaBridge.setHandler(callback)
        }
    }

    func rebuildScreens() {
        displayLink?.invalidate()
        displayLink = nil
        cachedPrimaryDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height
        EventTapManager.updatePrimaryDisplayHeight(cachedPrimaryDisplayHeight)

        for overlay in overlays {
            overlay.panel.orderOut(nil)
            overlay.panel.close()
        }
        let currentCallback = onLumaChange
        overlays = NSScreen.screens.map { screen in
            ScreenOverlay(screen: screen, specularCGImage: specularImage) { luma in
                currentCallback?(luma)
            }
        }
        startDisplayLink()
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastFrameTimestamp > 0 ? max(1.0 / 240.0, min(0.05, now - lastFrameTimestamp)) : (1.0 / 120.0)
        lastFrameTimestamp = now
        let uptime = ProcessInfo.processInfo.systemUptime
        let primaryHeight = cachedPrimaryDisplayHeight

        guard isVisible, let state = onFrame?(dt, uptime) else {
            let caret = isVisible ? (onSmoothCaretFrame?(dt, uptime) ?? .hidden) : .hidden
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for overlay in overlays {
                overlay.hide()
                overlay.renderSmoothCaret(caret, primaryHeight: primaryHeight, visible: isVisible)
            }
            CATransaction.commit()
            onAfterFrame?(uptime)
            return
        }

        let caret = onSmoothCaretFrame?(dt, uptime) ?? .hidden
        let appKitCenter = CGPoint(x: state.center.x, y: primaryHeight - state.center.y)

        let focus = state.arrowBlend > 0.5 ? CGPoint(x: state.arrowTip.x, y: primaryHeight - state.arrowTip.y) : appKitCenter
        let matchedIndex = overlays.firstIndex { $0.screen.frame.contains(focus) }
            ?? overlays.indices.min { a, b in
                distanceSquared(from: focus, to: overlays[a].screen.frame) < distanceSquared(from: focus, to: overlays[b].screen.frame)
            }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (idx, overlay) in overlays.enumerated() {
            if idx == matchedIndex {
                let frame = overlay.screen.frame
                let local = CGPoint(x: appKitCenter.x - frame.origin.x, y: appKitCenter.y - frame.origin.y)
                overlay.render(state: state, localCenter: local, primaryHeight: primaryHeight, visible: true)
            } else {
                overlay.hide()
            }
            overlay.renderSmoothCaret(caret, primaryHeight: primaryHeight, visible: true)
        }
        CATransaction.commit()
        onAfterFrame?(uptime)
    }

    private func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let cx = max(rect.minX, min(point.x, rect.maxX))
        let cy = max(rect.minY, min(point.y, rect.maxY))
        let dx = point.x - cx
        let dy = point.y - cy
        return dx * dx + dy * dy
    }

    private static func makeSpecularCGImage() -> CGImage? {
        let size = 300
        let rgbaSpace = CGColorSpaceCreateDeviceRGB()
        guard let rgbaCtx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: rgbaSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        let stops = ApplePointerConstants.Specular.radialStops
        let locations = stops.map { $0.location }
        let rgbaColors = stops.map {
            CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: $0.alpha)
        } as CFArray
        guard let rgbaGradient = CGGradient(colorsSpace: rgbaSpace, colors: rgbaColors, locations: locations) else {
            return nil
        }
        let center = CGPoint(x: CGFloat(size) * 0.5, y: CGFloat(size) * 0.5)
        rgbaCtx.drawRadialGradient(
            rgbaGradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: CGFloat(size) * 0.5,
            options: [.drawsBeforeStartLocation]
        )
        return rgbaCtx.makeImage()
    }
}

/// Read-only WindowServer query that reports whether sticky overlay windows are missing from any user Space
/// (regular desktops and fullscreen app Spaces). Falls back to "nothing missing" if SkyLight symbols are absent.
private enum SpaceMembershipProbe {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private struct Bindings: @unchecked Sendable {
        let mainConnection: MainConnectionFn
        let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn
        let copySpacesForWindows: CopySpacesForWindowsFn
    }

    private static let bindings: Bindings? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
              let main = dlsym(handle, "SLSMainConnectionID"),
              let managed = dlsym(handle, "SLSCopyManagedDisplaySpaces"),
              let spaces = dlsym(handle, "SLSCopySpacesForWindows") else {
            return nil
        }
        return Bindings(
            mainConnection: unsafeBitCast(main, to: MainConnectionFn.self),
            copyManagedDisplaySpaces: unsafeBitCast(managed, to: CopyManagedDisplaySpacesFn.self),
            copySpacesForWindows: unsafeBitCast(spaces, to: CopySpacesForWindowsFn.self)
        )
    }()

    /// Space types: 0 = user desktop, 4 = fullscreen app Space.
    private static let userSpaceTypes: Set<Int> = [0, 4]
    /// kCGSAllSpacesMask (current | other | user Spaces).
    private static let allSpacesMask: Int32 = 0x7

    static func hasMissingSpaces(windowNumbers: [Int]) -> Bool {
        guard let bindings, !windowNumbers.isEmpty else { return false }
        let cid = bindings.mainConnection()
        guard cid != 0,
              let displays = bindings.copyManagedDisplaySpaces(cid)?.takeRetainedValue() as? [[String: Any]] else {
            return false
        }
        // With "Displays have separate Spaces", each display owns its own Space list, and a panel only ever
        // joins the Spaces of the display it sits on. Require every user Space of the display group the
        // window currently belongs to.
        var spaceGroups: [Set<Int>] = []
        for display in displays {
            var group = Set<Int>()
            for space in (display["Spaces"] as? [[String: Any]]) ?? [] {
                guard let type = space["type"] as? Int, userSpaceTypes.contains(type),
                      let id = space["ManagedSpaceID"] as? Int else { continue }
                group.insert(id)
            }
            if !group.isEmpty {
                spaceGroups.append(group)
            }
        }
        guard !spaceGroups.isEmpty else { return false }
        for windowNumber in windowNumbers where windowNumber > 0 {
            guard let raw = bindings.copySpacesForWindows(cid, allSpacesMask, [windowNumber] as CFArray)?
                .takeRetainedValue() as? [Int] else { continue }
            let member = Set(raw)
            for group in spaceGroups where !group.isDisjoint(with: member) && !group.isSubset(of: member) {
                return true
            }
        }
        return false
    }
}
