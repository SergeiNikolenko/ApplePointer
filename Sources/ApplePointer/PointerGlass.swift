import AppKit
import ApplePointerCore
import QuartzCore

@MainActor
enum PadArrow {
    static let size = CGSize(width: 19, height: 22)
    static let tip = CGPoint(x: 1.5, y: 20.5)
    static let outline: CGPath = {
        let p = CGMutablePath()
        p.move(to: tip)
        p.addQuadCurve(to: CGPoint(x: 3.3, y: 20.35), control: CGPoint(x: 2.1, y: 21.1))
        p.addLine(to: CGPoint(x: 17.25, y: 9.25))
        p.addCurve(to: CGPoint(x: 16.55, y: 6.75), control1: CGPoint(x: 18.55, y: 8.2), control2: CGPoint(x: 18, y: 6.95))
        p.addLine(to: CGPoint(x: 9.9, y: 5.95))
        p.addQuadCurve(to: CGPoint(x: 8.15, y: 5.15), control: CGPoint(x: 8.9, y: 5.85))
        p.addLine(to: CGPoint(x: 3.9, y: 0.95))
        p.addCurve(to: CGPoint(x: 1.45, y: 2.0), control1: CGPoint(x: 2.9, y: -0.05), control2: CGPoint(x: 1.5, y: 0.5))
        p.addLine(to: CGPoint(x: 1.1, y: 18.8))
        p.addQuadCurve(to: tip, control: CGPoint(x: 1.05, y: 20.05))
        p.closeSubpath()
        return p
    }()

    static func makeLayer() -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.bounds = CGRect(origin: .zero, size: size)
        layer.anchorPoint = CGPoint(x: tip.x / size.width, y: tip.y / size.height)
        layer.path = outline
        layer.contentsScale = 4
        layer.lineJoin = .round
        layer.shadowPath = outline
        layer.shadowColor = NSColor.black.cgColor
        layer.shadowOpacity = 0.32
        layer.shadowRadius = 1.6
        layer.shadowOffset = CGSize(width: 0, height: -1)
        layer.zPosition = 110
        layer.isHidden = true
        return layer
    }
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
