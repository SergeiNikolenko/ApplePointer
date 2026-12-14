import CoreGraphics
import Foundation

public struct MolecularSilhouette: Equatable, Sendable {
    let rings: [[CGPoint]]
    public let bounds: CGRect

    init?(payload: Substring, host: CGRect) {
        let parts = payload.split(separator: "_", omittingEmptySubsequences: false)
        guard (1...24).contains(parts.count) else { return nil }
        var rings: [[CGPoint]] = []
        var remaining = 384
        var bounds = CGRect.null
        for part in parts {
            let values = part.split(separator: "-", omittingEmptySubsequences: false)
            guard values.count >= 6, values.count.isMultiple(of: 2), values.count / 2 <= remaining else {
                return nil
            }
            remaining -= values.count / 2
            var points: [CGPoint] = []
            for i in stride(from: 0, to: values.count, by: 2) {
                guard let x = UInt16(values[i]), let y = UInt16(values[i + 1]),
                    x <= 10000, y <= 10000
                else { return nil }
                let point = CGPoint(
                    x: host.minX + CGFloat(x) * host.width / 10000,
                    y: host.minY + CGFloat(y) * host.height / 10000
                )
                bounds = bounds.union(CGRect(origin: point, size: .zero))
                points.append(point)
            }
            rings.append(points)
        }
        guard (1...640).contains(bounds.width), (1...640).contains(bounds.height) else { return nil }
        self.rings = rings
        self.bounds = bounds
    }

    public init?(polygon: [CGPoint]) {
        guard polygon.count >= 3 else { return nil }
        var bounds = CGRect.null
        for point in polygon {
            guard point.x.isFinite, point.y.isFinite else { return nil }
            bounds = bounds.union(CGRect(origin: point, size: .zero))
        }
        guard (1...640).contains(bounds.width), (1...640).contains(bounds.height) else { return nil }
        self.rings = [polygon]
        self.bounds = bounds
    }

    public init?(circleCenter: CGPoint, radius: CGFloat, segments: Int = 20) {
        guard circleCenter.x.isFinite, circleCenter.y.isFinite, radius >= 2.0, radius <= 320.0 else {
            return nil
        }
        let count = max(12, segments)
        var pts: [CGPoint] = []
        pts.reserveCapacity(count)
        for i in 0..<count {
            let angle = (CGFloat(i) / CGFloat(count)) * (.pi * 2.0)
            pts.append(CGPoint(
                x: circleCenter.x + cos(angle) * radius,
                y: circleCenter.y + sin(angle) * radius
            ))
        }
        self.init(polygon: pts)
    }

    public func layerPath() -> CGPath {
        let path = CGMutablePath()
        for ring in rings {
            path.addLines(between: ring.map { CGPoint(x: $0.x - bounds.minX, y: bounds.maxY - $0.y) })
            path.closeSubpath()
        }
        return path
    }

    public var span: CGFloat {
        max(bounds.width, bounds.height)
    }

    public func maxRadius(from point: CGPoint) -> CGFloat {
        let dx = max(abs(point.x - bounds.minX), abs(bounds.maxX - point.x))
        let dy = max(abs(point.y - bounds.minY), abs(bounds.maxY - point.y))
        return hypot(dx, dy)
    }

    public func smoothedLayerPath(iterations: Int = 2) -> CGPath {
        let path = CGMutablePath()
        let passes = max(0, min(3, iterations))
        for ring in rings {
            var pts = ring.map { CGPoint(x: $0.x - bounds.minX, y: bounds.maxY - $0.y) }
            guard pts.count >= 3 else {
                path.addLines(between: pts)
                path.closeSubpath()
                continue
            }
            for _ in 0..<passes {
                var next: [CGPoint] = []
                next.reserveCapacity(pts.count * 2)
                let count = pts.count
                for i in 0..<count {
                    let a = pts[i]
                    let b = pts[(i + 1) % count]
                    next.append(CGPoint(x: a.x * 0.75 + b.x * 0.25, y: a.y * 0.75 + b.y * 0.25))
                    next.append(CGPoint(x: a.x * 0.25 + b.x * 0.75, y: a.y * 0.25 + b.y * 0.75))
                }
                pts = next
            }
            let n = pts.count
            let lastMid = CGPoint(x: (pts[n - 1].x + pts[0].x) * 0.5, y: (pts[n - 1].y + pts[0].y) * 0.5)
            path.move(to: lastMid)
            for i in 0..<n {
                let next = pts[(i + 1) % n]
                let mid = CGPoint(x: (pts[i].x + next.x) * 0.5, y: (pts[i].y + next.y) * 0.5)
                path.addQuadCurve(to: mid, control: pts[i])
            }
            path.closeSubpath()
        }
        return path
    }

    func accepts(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        guard bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return false }
        let local = CGPoint(x: point.x - bounds.minX, y: bounds.maxY - point.y)
        let path = layerPath()
        if path.contains(local, using: .evenOdd) { return true }
        return path.copy(
            strokingWithWidth: tolerance * 2, lineCap: .round, lineJoin: .round, miterLimit: 1
        )
        .contains(local)
    }
}

extension Burette3DTargetParser {
    static let silhouettePrefix = "buret-pt-v3-"

    static func parseSilhouette(_ token: String, host: CGRect, point: CGPoint) -> HitTarget? {
        guard token.utf8.count <= 8192 else { return nil }
        let fields = token.dropFirst(silhouettePrefix.count).split(
            separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2, (1...16).contains(fields[0].utf8.count),
            let silhouette = MolecularSilhouette(payload: fields[1], host: host),
            silhouette.accepts(point, tolerance: 8)
        else { return nil }
        let minDim = min(silhouette.bounds.width, silhouette.bounds.height)
        let maxDim = max(silhouette.bounds.width, silhouette.bounds.height)
        let largeDamp: CGFloat = maxDim > 140 ? max(0.35, 140.0 / maxDim) : 1.0
        let maxSlip = min(4.2, max(1.6, minDim * 0.12)) * largeDamp
        return HitTarget(
            id: "burette-3d-\(fields[0])",
            rect: silhouette.bounds,
            regionRect: silhouette.bounds.insetBy(dx: -10, dy: -10),
            cornerRadius: min(minDim * 0.5, 14),
            kind: .highlight,
            slipX: 0.048 * largeDamp,
            slipY: 0.048 * largeDamp,
            maxSlipPoints: maxSlip,
            overlayEffectStyle: .none, silhouette: silhouette, suppressOutline: true
        )
    }
}
