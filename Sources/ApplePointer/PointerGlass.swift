import AppKit
import ApplePointerCore
import QuartzCore

@MainActor
enum PadArrow {
    static let size = IPadArrowPath.boundingSize
    static let tip = IPadArrowPath.appKitTip
    static let anchorPoint = IPadArrowPath.appKitAnchorPoint
    static let outline: CGPath = IPadArrowPath.makeAppKitPath()
}

@MainActor
final class PointerGlass {
    private let lens: CALayer?
    private let filter: NSObject?
    private var profile: GlassProfile?
    private let sheen = CAGradientLayer()
    private let edge = CAGradientLayer()
    private let stroke = CAShapeLayer()
    private let reflection = CALayer()

    init(container: CALayer, scale: CGFloat) {
        let factory = NSClassFromString("CAFilter") as? NSObject.Type
        let selector = NSSelectorFromString("filterWithType:")
        if let factory, factory.responds(to: selector), factory.responds(to: NSSelectorFromString("filterTypes")),
           let types = factory.perform(NSSelectorFromString("filterTypes"))?.takeUnretainedValue() as? [String],
           types.contains("displacementMap"),
           let effect = factory.perform(selector, with: "displacementMap")?.takeUnretainedValue() as? NSObject,
           let keys = effect.value(forKey: "inputKeys") as? [String],
           Set(["inputAmount", "inputOffset", "inputMaskImage"]).isSubset(of: keys),
           let backdrop = NSClassFromString("CABackdropLayer") as? CALayer.Type {
            let layer = backdrop.init()
            layer.setValue(true, forKey: "windowServerAware")
            layer.setValue(true, forKey: "enabled")
            layer.setValue(1.0, forKey: "scale")
            layer.setValue("ApplePointerRefraction", forKey: "groupName")
            layer.setValue(false, forKey: "allowsInPlaceFiltering")
            layer.contentsScale = scale
            layer.masksToBounds = true
            layer.isHidden = true
            let neutral = CGFloat(128) / 255
            effect.setValue(NSValue(point: CGPoint(x: neutral, y: neutral)), forKey: "inputOffset")
            lens = layer
            filter = effect
            container.insertSublayer(layer, at: 0)
            layer.addSublayer(sheen)
        } else {
            lens = nil
            filter = nil
        }
        sheen.colors = [NSColor.white.withAlphaComponent(0.32).cgColor,
                        NSColor.clear.cgColor, NSColor.clear.cgColor,
                        NSColor.white.withAlphaComponent(0.17).cgColor]
        sheen.locations = [0, 0.24, 0.8, 1]
        edge.type = .conic
        edge.startPoint = CGPoint(x: 0.5, y: 0.5)
        edge.colors = [1.0, 0.80, 0.30, 0.09, 0.20, 0.62, 0.20, 0.09, 0.30, 0.80, 1.0].map {
            NSColor.white.withAlphaComponent($0).cgColor
        }
        edge.locations = [0, 0.065, 0.15, 0.25, 0.36, 0.5, 0.64, 0.75, 0.85, 0.935, 1]
        stroke.contentsScale = scale
        stroke.fillColor = nil
        stroke.strokeColor = NSColor.white.cgColor
        stroke.lineWidth = 1.5
        reflection.contentsScale = scale
        reflection.masksToBounds = true
        lens?.borderColor = NSColor.black.withAlphaComponent(0.13).cgColor
        edge.isHidden = true
        container.addSublayer(edge)
    }

    func hide() {
        lens?.isHidden = true
        edge.isHidden = true
    }

    func update(_ state: PointerRenderState, container: CALayer, radius: CGFloat,
                contour: CGPath?, protected: Bool) -> Bool {
        guard state.usesGlass, !protected, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else {
            hide()
            return false
        }
        let bounds = container.bounds
        let strength = min(1, state.intensity * 2)
        let path = contour ?? CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        container.shadowColor = NSColor.black.cgColor
        container.shadowOpacity = Float(state.isSnapped ? state.liftShadowAlpha * 0.5 : 0.23)
        container.shadowOffset = CGSize(width: 0, height: -1.75)
        container.shadowRadius = state.isSnapped ? 4 : 2
        container.shadowPath = path
        let d = state.rimLightDirection
        let light = CGPoint(x: 0.5 + d.x * 0.5, y: 0.5 + d.y * 0.5)
        let opposite = CGPoint(x: 1 - light.x, y: 1 - light.y)
        edge.isHidden = state.rimSpecularAlpha < 0.001
        if !edge.isHidden {
            edge.frame = bounds
            edge.endPoint = light
            edge.opacity = Float(min(1, state.rimSpecularAlpha * strength * (state.isSnapped ? 1 : 1.85)))
        }
        guard let lens, let filter, contour == nil,
              let next = GlassProfile(size: bounds.size, radius: radius, snapped: state.isSnapped) else {
            lens?.isHidden = true
            stroke.frame = bounds
            stroke.path = path
            edge.mask = stroke
            return false
        }
        if profile != next {
            guard let maps = next.makeMaps() else {
                hide()
                return false
            }
            reflection.contents = maps.reflection
            filter.setValue(maps.refraction, forKey: "inputMaskImage")
            filter.setValue(next.depth * 2, forKey: "inputAmount")
            lens.filters = [filter]
            profile = next
        }
        reflection.frame = bounds
        reflection.cornerRadius = radius
        if edge.mask !== reflection { edge.mask = reflection }
        lens.frame = bounds
        lens.cornerRadius = radius
        lens.isHidden = false
        lens.borderWidth = state.isDarkBackground || edge.isHidden ? 0 : 0.75
        let contrast = NSColor(white: state.isDarkBackground ? 1 : 0, alpha: 0.16 * strength)
        lens.backgroundColor = state.isSnapped ? nil : contrast.cgColor
        sheen.frame = bounds
        sheen.startPoint = light
        sheen.endPoint = opposite
        let lightAlpha = Float(state.rimSpecularAlpha * (state.isSnapped ? 0.55 : 1.6) * strength)
        sheen.opacity = min(1, lightAlpha)
        return true
    }
}
