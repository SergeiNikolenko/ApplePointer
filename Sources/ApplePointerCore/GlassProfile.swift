import CoreGraphics

public struct GlassProfile: Equatable {
    public let width: Int
    public let height: Int
    public let radius: Double
    public let depth: Double
    public let bevel: Double
    private let peakShift: Double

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
        depth = (min(snapped ? 6.5 : 10, band * (snapped ? 0.68 : 0.60)) * 4).rounded() / 4
        peakShift = Self.optics(at: 1 - 0.5 / bevel).shift
    }

    private static func optics(at t: Double) -> (shift: Double, reflection: Double) {
        let refractiveIndex = 1.5
        let baseThickness = 0.9
        let height = sqrt(max(0, 1 - t * t * t))
        let scaledSlope = 1.5 * t * t
        let inverseLength = 1 / sqrt(height * height + scaledSlope * scaledSlope)
        let sinI = scaledSlope * inverseLength
        let cosI = height * inverseLength
        let sinT = sinI / refractiveIndex
        let cosT = sqrt(1 - sinT * sinT)
        let tangent = (sinI * cosT - cosI * sinT) / (cosI * cosT + sinI * sinT)
        let grazing = 1 - cosI
        let fresnel = grazing * grazing * grazing * grazing * grazing
        let reflection = min(1, 0.72 * t * t * t + 0.55 * grazing + fresnel)
        return ((baseThickness + height) * tangent, reflection)
    }

    func sample(x: Int, y: Int) -> (offset: CGPoint, reflection: Double) {
        let dx = Double(x) + 0.5 - Double(width) / 2
        let dy = Double(y) + 0.5 - Double(height) / 2
        let u = abs(dx) - Double(width) / 2 + radius
        let v = abs(dy) - Double(height) / 2 + radius
        let length = hypot(max(0, u), max(0, v))
        let inset = radius - length - min(0, max(u, v))
        guard inset < bevel else { return (.zero, 0) }
        let surface = Self.optics(at: 1 - max(0, inset) / bevel)
        let bend = min(1, surface.shift / peakShift)
        let nx = length > 0 ? max(0, u) / length : (u > v ? 1.0 : 0.0)
        let ny = length > 0 ? max(0, v) / length : (v >= u ? 1.0 : 0.0)
        let offset = CGPoint(x: (dx < 0 ? 1 : -1) * nx * bend, y: (dy < 0 ? -1 : 1) * ny * bend)
        return (offset, surface.reflection)
    }

    public func makeMaps() -> (refraction: CGImage, reflection: CGImage)? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self),
              let mask = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                   bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let values = mask.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<height {
            for x in 0..<width {
                let (p, reflection) = sample(x: x, y: y)
                values[(y * width + x) * 2] = 0
                values[(y * width + x) * 2 + 1] = UInt8((reflection * 255).rounded())
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(clamping: 128 + Int((127 * p.x).rounded()))
                pixels[offset + 1] = UInt8(clamping: 128 + Int((127 * p.y).rounded()))
                pixels[offset + 2] = 255
                pixels[offset + 3] = 255
            }
        }
        guard let refraction = context.makeImage(), let reflection = mask.makeImage() else { return nil }
        return (refraction, reflection)
    }
}
