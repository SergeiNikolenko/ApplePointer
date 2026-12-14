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

    static func optics(at t: Double) -> (shift: Double, reflection: Double) {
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

public struct MolecularGlassMap: @unchecked Sendable {
    public let expandedBounds: CGRect
    public let mask: CGImage
    public let refraction: CGImage
    public let reflection: CGImage
    public let depth: Double
    public let bevel: Double

    public static func make(for silhouette: MolecularSilhouette, conformity: CGFloat) -> MolecularGlassMap? {
        let clampedConformity = max(0.20, min(1.00, conformity))
        let relax = (1.0 - clampedConformity) / 0.80
        let closeRadiusPt = relax * 18.0
        let padRadiusPt = 1.2 + relax * 4.6
        let smoothSigmaPt = 0.8 + relax * 3.8
        let canvasPadPt = ceil(padRadiusPt + smoothSigmaPt * 2.2 + 5.0)

        let expanded = silhouette.bounds.insetBy(dx: -canvasPadPt, dy: -canvasPadPt)
        let maxDim = max(expanded.width, expanded.height)
        let minDim = min(expanded.width, expanded.height)
        guard minDim > 4.0, maxDim <= 1024.0, expanded.width.isFinite, expanded.height.isFinite else {
            return nil
        }

        let sampleScale = min(1.5, 128.0 / maxDim)
        let outW = max(4, Int((expanded.width * sampleScale).rounded()))
        let outH = max(4, Int((expanded.height * sampleScale).rounded()))
        let closePx = Int(ceil(closeRadiusPt * sampleScale)) + 2
        let workW = outW + closePx * 2
        let workH = outH + closePx * 2

        guard let rasterCtx = CGContext(
            data: nil,
            width: workW,
            height: workH,
            bitsPerComponent: 8,
            bytesPerRow: workW,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let rawPtr = rasterCtx.data?.assumingMemoryBound(to: UInt8.self) else {
            return nil
        }

        rasterCtx.setFillColor(gray: 0, alpha: 1)
        rasterCtx.fill(CGRect(x: 0, y: 0, width: workW, height: workH))
        rasterCtx.saveGState()
        let offsetX = CGFloat(closePx) + canvasPadPt * sampleScale
        let offsetY = CGFloat(closePx) + canvasPadPt * sampleScale
        rasterCtx.translateBy(x: offsetX, y: offsetY)
        rasterCtx.scaleBy(x: sampleScale, y: sampleScale)
        rasterCtx.addPath(silhouette.layerPath())
        rasterCtx.setFillColor(gray: 1, alpha: 1)
        rasterCtx.fillPath(using: .evenOdd)
        rasterCtx.restoreGState()

        let workCount = workW * workH
        var inside = [Bool](repeating: false, count: workCount)
        var anyInside = false
        for i in 0..<workCount {
            if rawPtr[i] >= 96 {
                inside[i] = true
                anyInside = true
            }
        }
        guard anyInside else { return nil }

        let outside = inside.map { !$0 }
        let dOut = edt2D(mask: outside, width: workW, height: workH)
        let closePxFloat = Float(closeRadiusPt * sampleScale)
        let padPxFloat = Float(padRadiusPt * sampleScale)

        var workSdf = [Float](repeating: 0, count: workCount)
        if closePxFloat > 0.5 {
            var dilated = [Bool](repeating: false, count: workCount)
            for i in 0..<workCount {
                dilated[i] = dOut[i] <= closePxFloat
            }
            let dInDilated = edt2D(mask: dilated, width: workW, height: workH)
            let dOutDilated = edt2D(mask: dilated.map { !$0 }, width: workW, height: workH)
            let erode = closePxFloat - padPxFloat
            for i in 0..<workCount {
                let signed = dilated[i] ? dInDilated[i] : -dOutDilated[i]
                workSdf[i] = signed - erode
            }
        } else {
            let dIn = edt2D(mask: inside, width: workW, height: workH)
            for i in 0..<workCount {
                let signed = inside[i] ? dIn[i] : -dOut[i]
                workSdf[i] = signed + padPxFloat
            }
        }

        let outCount = outW * outH
        var sdf = [Float](repeating: 0, count: outCount)
        for y in 0..<outH {
            let srcRow = (y + closePx) * workW + closePx
            let dstRow = y * outW
            for x in 0..<outW {
                sdf[dstRow + x] = workSdf[srcRow + x]
            }
        }

        let blurRadius = max(1, min(14, Int((smoothSigmaPt * sampleScale * 0.65).rounded())))
        boxBlur2D(&sdf, width: outW, height: outH, radius: blurRadius)
        boxBlur2D(&sdf, width: outW, height: outH, radius: max(1, blurRadius / 2))

        let effectiveSide = min(expanded.width, expanded.height)
        let bandPt = min(10.5, max(4.5, effectiveSide * 0.22))
        let bevelPx = max(1.5, Double(bandPt * sampleScale))
        let depth = (min(6.5, Double(bandPt) * 0.68) * 4.0).rounded() / 4.0
        let peakShift = max(0.001, GlassProfile.optics(at: max(0.0, 1.0 - 0.5 / bevelPx)).shift)

        guard let refrCtx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let refrPixels = refrCtx.data?.assumingMemoryBound(to: UInt8.self),
              let reflCtx = CGContext(
                  data: nil,
                  width: outW,
                  height: outH,
                  bitsPerComponent: 8,
                  bytesPerRow: outW * 2,
                  space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ), let reflPixels = reflCtx.data?.assumingMemoryBound(to: UInt8.self),
              let maskCtx = CGContext(
                  data: nil,
                  width: outW,
                  height: outH,
                  bitsPerComponent: 8,
                  bytesPerRow: outW * 2,
                  space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ), let maskPixels = maskCtx.data?.assumingMemoryBound(to: UInt8.self)
        else {
            return nil
        }

        for y in 0..<outH {
            let yUp = max(0, y - 1)
            let yDn = min(outH - 1, y + 1)
            for x in 0..<outW {
                let idx = y * outW + x
                let s = Double(sdf[idx])
                let alpha = max(0.0, min(1.0, (s + 0.75) / 1.5))
                let maskByte = UInt8((alpha * 255.0).rounded())
                maskPixels[idx * 2] = maskByte
                maskPixels[idx * 2 + 1] = maskByte

                let refrOffset = idx * 4
                if s > -1.2 && s < bevelPx {
                    let xL = max(0, x - 1)
                    let xR = min(outW - 1, x + 1)
                    let gx = Double(sdf[y * outW + xR] - sdf[y * outW + xL])
                    let gy = Double(sdf[yDn * outW + x] - sdf[yUp * outW + x])
                    let gLen = hypot(gx, gy)
                    let nx = gLen > 1e-5 ? gx / gLen : 0.0
                    let ny = gLen > 1e-5 ? gy / gLen : 0.0
                    let inset = max(0.0, s)
                    let t = max(0.0, min(1.0, 1.0 - inset / bevelPx))
                    let optics = GlassProfile.optics(at: t)
                    let edgeFade = s >= 0.0 ? 1.0 : max(0.0, 1.0 + s / 1.2)
                    let bend = min(1.0, optics.shift / peakShift) * edgeFade
                    let dx = nx * bend
                    let dy = -ny * bend
                    refrPixels[refrOffset] = UInt8(clamping: 128 + Int((127.0 * dx).rounded()))
                    refrPixels[refrOffset + 1] = UInt8(clamping: 128 + Int((127.0 * dy).rounded()))
                    refrPixels[refrOffset + 2] = 255
                    refrPixels[refrOffset + 3] = 255

                    let reflVal = UInt8((optics.reflection * alpha * 255.0).rounded())
                    reflPixels[idx * 2] = reflVal
                    reflPixels[idx * 2 + 1] = reflVal
                } else {
                    refrPixels[refrOffset] = 128
                    refrPixels[refrOffset + 1] = 128
                    refrPixels[refrOffset + 2] = 255
                    refrPixels[refrOffset + 3] = 255
                    reflPixels[idx * 2] = 0
                    reflPixels[idx * 2 + 1] = 0
                }
            }
        }

        guard let mask = maskCtx.makeImage(),
              let refraction = refrCtx.makeImage(),
              let reflection = reflCtx.makeImage() else {
            return nil
        }

        return MolecularGlassMap(
            expandedBounds: expanded,
            mask: mask,
            refraction: refraction,
            reflection: reflection,
            depth: depth,
            bevel: bevelPx
        )
    }

    private static func edt1D(
        _ f: [Float],
        n: Int,
        d: inout [Float],
        v: inout [Int],
        z: inout [Float]
    ) {
        var k = 0
        v[0] = 0
        z[0] = -1e20
        z[1] = 1e20
        for q in 1..<n {
            let fq = f[q]
            let qq = Float(q * q)
            var s: Float = 0
            while true {
                let vk = v[k]
                s = ((fq + qq) - (f[vk] + Float(vk * vk))) / Float(2 * (q - vk))
                if s <= z[k] && k > 0 {
                    k -= 1
                } else {
                    break
                }
            }
            k += 1
            v[k] = q
            z[k] = s
            z[k + 1] = 1e20
        }
        k = 0
        for q in 0..<n {
            while z[k + 1] < Float(q) {
                k += 1
            }
            let diff = Float(q - v[k])
            d[q] = diff * diff + f[v[k]]
        }
    }

    private static func edt2D(mask: [Bool], width: Int, height: Int) -> [Float] {
        let inf: Float = 1e6
        let count = width * height
        var grid = [Float](repeating: inf, count: count)
        for i in 0..<count where !mask[i] {
            grid[i] = 0
        }

        let maxDim = max(width, height)
        var f = [Float](repeating: 0, count: maxDim)
        var d = [Float](repeating: 0, count: maxDim)
        var v = [Int](repeating: 0, count: maxDim)
        var z = [Float](repeating: 0, count: maxDim + 1)

        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                f[x] = grid[row + x]
            }
            edt1D(f, n: width, d: &d, v: &v, z: &z)
            for x in 0..<width {
                grid[row + x] = d[x]
            }
        }

        for x in 0..<width {
            for y in 0..<height {
                f[y] = grid[y * width + x]
            }
            edt1D(f, n: height, d: &d, v: &v, z: &z)
            for y in 0..<height {
                grid[y * width + x] = d[y].squareRoot()
            }
        }

        return grid
    }

    private static func boxBlur2D(_ data: inout [Float], width: Int, height: Int, radius: Int) {
        guard radius >= 1, width > 1, height > 1 else { return }
        var temp = [Float](repeating: 0, count: width * height)
        let invWindow = 1.0 / Float(radius * 2 + 1)

        for y in 0..<height {
            let row = y * width
            var sum: Float = 0
            for dx in -radius...radius {
                let sx = max(0, min(width - 1, dx))
                sum += data[row + sx]
            }
            for x in 0..<width {
                temp[row + x] = sum * invWindow
                let removeX = max(0, min(width - 1, x - radius))
                let addX = max(0, min(width - 1, x + radius + 1))
                sum += data[row + addX] - data[row + removeX]
            }
        }

        for x in 0..<width {
            var sum: Float = 0
            for dy in -radius...radius {
                let sy = max(0, min(height - 1, dy))
                sum += temp[sy * width + x]
            }
            for y in 0..<height {
                data[y * width + x] = sum * invWindow
                let removeY = max(0, min(height - 1, y - radius))
                let addY = max(0, min(height - 1, y + radius + 1))
                sum += temp[addY * width + x] - temp[removeY * width + x]
            }
        }
    }
}
