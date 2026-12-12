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
    private let lens: NSView?
    private let bevel = CAShapeLayer()
    private let edge = CAGradientLayer()
    private let mask = CAShapeLayer()

    init(host: NSView, container: CALayer, scale: CGFloat) {
        if #available(macOS 26.0, *) {
            let view = NSGlassEffectView()
            view.style = .clear
            view.isHidden = true
            view.wantsLayer = true
            bevel.fillColor = nil
            bevel.strokeColor = NSColor.white.cgColor
            bevel.contentsScale = scale
            view.layer?.mask = bevel
            host.addSubview(view)
            lens = view
        } else {
            lens = nil
        }
        edge.colors = [NSColor.white.cgColor, NSColor.white.withAlphaComponent(0.08).cgColor,
                       NSColor.black.withAlphaComponent(0.2).cgColor, NSColor.white.withAlphaComponent(0.76).cgColor]
        edge.locations = [0, 0.33, 0.67, 1]
        mask.contentsScale = scale
        mask.fillColor = nil
        mask.strokeColor = NSColor.white.cgColor
        mask.lineWidth = 1.8
        edge.mask = mask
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
        container.shadowOpacity = Float(state.isSnapped ? state.liftShadowAlpha * 0.65 : 0.12)
        container.shadowOffset = CGSize(width: 0, height: -1.75)
        container.shadowRadius = state.isSnapped ? 4 : 2
        container.shadowPath = path
        edge.isHidden = state.rimSpecularAlpha < 0.001
        if !edge.isHidden {
            edge.frame = bounds
            mask.frame = bounds
            mask.path = path
            let d = state.rimLightDirection
            edge.startPoint = CGPoint(x: 0.5 + d.x * 0.5, y: 0.5 + d.y * 0.5)
            edge.endPoint = CGPoint(x: 1 - edge.startPoint.x, y: 1 - edge.startPoint.y)
            edge.opacity = Float(state.rimSpecularAlpha * strength)
        }
        guard #available(macOS 26.0, *), let glass = lens as? NSGlassEffectView,
              contour == nil, abs(state.perspectiveTiltY) < 0.001 else {
            lens?.isHidden = true
            return false
        }
        let width = bounds.width * state.totalScale * state.elasticScaleX
        let height = bounds.height * state.totalScale * state.elasticScaleY
        guard min(width, height) > 5 else {
            glass.isHidden = true
            return false
        }
        glass.frame = CGRect(x: container.position.x - width / 2, y: container.position.y - height / 2,
                             width: width, height: height)
        glass.cornerRadius = min(min(width, height) / 2, radius * state.totalScale)
        let thickness = min(7, min(width, height) * 0.15)
        bevel.frame = glass.bounds
        bevel.lineWidth = thickness * 2
        bevel.path = CGPath(roundedRect: glass.bounds, cornerWidth: glass.cornerRadius,
                            cornerHeight: glass.cornerRadius, transform: nil)
        glass.alphaValue = CGFloat(container.opacity) * strength * 0.78
        glass.isHidden = false
        return true
    }
}
