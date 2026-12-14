import CoreGraphics
import Testing

@testable import ApplePointerCore

struct MolecularSilhouetteTests {
    let host = CGRect(x: -800, y: 50, width: 1000, height: 500)
    let shape =
        "buret-pt-v3-bend-1000-1000-2000-1000-2000-1800-1400-1800-1400-3000-1000-3000_1100-1200-1300-1200-1300-1600-1100-1600"

    @Test func curvedRibbonAndOpenRing() throws {
        let point = CGPoint(x: -650, y: 110)
        let target = try #require(Burette3DTargetParser.parse(token: shape, hostFrame: host, point: point))
        #expect(target.rect == CGRect(x: -700, y: 100, width: 100, height: 100))
        let path = try #require(target.silhouette?.layerPath())
        #expect(path.contains(CGPoint(x: 50, y: 90), using: .evenOdd))
        #expect(!path.contains(CGPoint(x: 50, y: 10), using: .evenOdd))
        #expect(!path.contains(CGPoint(x: 20, y: 80), using: .evenOdd))
        for outside in [CGPoint(x: -680, y: 120), CGPoint(x: -630, y: 170)] {
            #expect(Burette3DTargetParser.parse(token: shape, hostFrame: host, point: outside) == nil)
        }
        let engine = PointerEngine(initialPosition: point, timestamp: 1)
        engine.updateHitTarget(target, at: 1)
        for i in 1...10 {
            let now = 1 + Double(i) / 120
            engine.updatePointerPosition(CGPoint(x: -650 + i * 3, y: 110), timestamp: now)
            let state = engine.step(dt: 1.0 / 120, timestamp: now)
            #expect(state.center == CGPoint(x: -650, y: 150))
            #expect(state.size == target.rect.size)
            #expect(state.silhouette == target.silhouette)
            #expect(state.elasticScaleX == 1 && state.elasticScaleY == 1 && state.totalScale == 1)
        }
        let gap = CGPoint(x: -630, y: 170)
        engine.updatePointerPosition(gap, timestamp: 1.1)
        engine.updateHitTarget(target, at: 1.11)
        let free = engine.step(dt: 1.0 / 120, timestamp: 1.12)
        #expect(!free.isSnapped && free.silhouette == nil && free.center == gap)
    }

    @Test func renderedProteinFragmentAndDrag() throws {
        let frame = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let point = CGPoint(x: 611, y: 364)
        let vertices = [4734, 5063, 4758, 4924, 4957, 5035, 4918, 5257, 4719, 5153, 4715, 5139]
        let contourClass =
            Burette3DTargetParser.silhouettePrefix + "ribbon-" + vertices.map(String.init).joined(separator: "-")
        let target = try #require(Burette3DTargetParser.parse(token: contourClass, hostFrame: frame, point: point))
        let engine = PointerEngine(initialPosition: point, timestamp: 1)
        engine.updateHitTarget(target, at: 1)
        #expect(engine.step(dt: 1.0 / 60, timestamp: 1.02).silhouette != nil)
        engine.setPressed(true, timestamp: 1.03)
        engine.updatePointerPosition(CGPoint(x: 615, y: 365), timestamp: 1.04)
        #expect(engine.currentTarget == nil)
    }

    @Test func malformedTokens() {
        for suffix in [
            "x-1-1-2-2", "x-1000-1000-2000-1000-2000-10001", "x-1-1-2-2-3-3_", String(repeating: "1-", count: 2500),
        ] {
            #expect(Burette3DTargetParser.parse(token: "buret-pt-v3-" + suffix, hostFrame: host, point: .zero) == nil)
        }
    }
}
