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
        guard (1...420).contains(bounds.width), (1...420).contains(bounds.height) else { return nil }
        self.rings = rings
        self.bounds = bounds
    }

    public func layerPath() -> CGPath {
        let path = CGMutablePath()
        for ring in rings {
            path.addLines(between: ring.map { CGPoint(x: $0.x - bounds.minX, y: bounds.maxY - $0.y) })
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
        guard token.utf8.count <= 4700 else { return nil }
        let fields = token.dropFirst(silhouettePrefix.count).split(
            separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2, (1...16).contains(fields[0].utf8.count),
            let silhouette = MolecularSilhouette(payload: fields[1], host: host),
            silhouette.accepts(point, tolerance: 2)
        else { return nil }
        return HitTarget(
            id: "burette-3d-\(fields[0])", rect: silhouette.bounds, cornerRadius: 0,
            kind: .highlight, slipX: 0, slipY: 0, maxSlipPoints: 0,
            overlayEffectStyle: .none, silhouette: silhouette, suppressOutline: true
        )
    }
}
