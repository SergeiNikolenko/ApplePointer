import CoreGraphics

public struct GlassProfile: Equatable {
    public let width: Int
    public let height: Int
    public let radius: Double
    public let depth: Double
    public let bevel: Double

    public init?(size: CGSize, radius: CGFloat, snapped: Bool) {
        let side = min(size.width, size.height)
        guard side > 5, max(size.width, size.height) <= 4096,
              size.width.isFinite, size.height.isFinite, radius.isFinite else { return nil }
        let sampleScale = min(2, 320 / max(size.width, size.height))
        width = max(2, Int((size.width * sampleScale).rounded()))
        height = max(2, Int((size.height * sampleScale).rounded()))
        let short = Double(min(width, height))
        self.radius = min(short / 2, max(0, (radius * sampleScale).rounded()))
        let band = snapped ? min(10, side * 0.205) : side * 0.46
        bevel = max(1, (band * sampleScale).rounded())
        depth = (min(snapped ? 6.5 : 10, band * (snapped ? 0.68 : 0.54)) * 4).rounded() / 4
    }

    public func displacement(x: Int, y: Int) -> CGPoint {
        let dx = Double(x) + 0.5 - Double(width) / 2
        let dy = Double(y) + 0.5 - Double(height) / 2
        let u = abs(dx) - Double(width) / 2 + radius
        let v = abs(dy) - Double(height) / 2 + radius
        let length = hypot(max(0, u), max(0, v))
        let inset = radius - length - min(0, max(u, v))
        guard inset < bevel else { return .zero }
        let t = min(1, 1 - inset / bevel)
        let bend = t * t * (3 - 2 * t)
        let nx = length > 0 ? max(0, u) / length : (u > v ? 1.0 : 0.0)
        let ny = length > 0 ? max(0, v) / length : (v >= u ? 1.0 : 0.0)
        return CGPoint(x: (dx < 0 ? 1 : -1) * nx * bend, y: (dy < 0 ? -1 : 1) * ny * bend)
    }

    public func makeMap() -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<height {
            for x in 0..<width {
                let p = displacement(x: x, y: y)
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(clamping: 128 + Int((127 * p.x).rounded()))
                pixels[offset + 1] = UInt8(clamping: 128 + Int((127 * p.y).rounded()))
                pixels[offset + 2] = 255
                pixels[offset + 3] = 255
            }
        }
        return context.makeImage()
    }
}
