import CoreGraphics
import Foundation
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
        let firstFrame = engine.step(dt: 1.0 / 120, timestamp: 1 + 1.0 / 120)
        let firstMol = try #require(firstFrame.molecular)
        #expect(firstMol.silhouette == target.silhouette)
        #expect(firstMol.progress > 0 && firstMol.progress < 0.5)
        #expect(firstMol.dotMeltAlpha > 0 || firstFrame.pointerShapeStyle == .appleMouse)

        var settled = firstFrame
        for i in 2...60 {
            let now = 1 + Double(i) / 120
            engine.updatePointerPosition(CGPoint(x: -650 + min(i, 10) * 3, y: 110), timestamp: now)
            settled = engine.step(dt: 1.0 / 120, timestamp: now)
            #expect(settled.silhouette == target.silhouette)
        }
        #expect((settled.molecular?.progress ?? 0) > 0.95)

        let gap = CGPoint(x: -630, y: 170)
        engine.updatePointerPosition(gap, timestamp: 1.6)
        engine.updateHitTarget(nil, at: 1.61)
        let draining = engine.step(dt: 1.0 / 120, timestamp: 1.62)
        #expect(!draining.isSnapped)
        #expect(draining.molecular != nil && (draining.molecular?.progress ?? 1) < (settled.molecular?.progress ?? 1))

        var free = draining
        for i in 1...90 {
            free = engine.step(dt: 1.0 / 120, timestamp: 1.62 + Double(i) / 120)
        }
        #expect(!free.isSnapped && free.molecular == nil && free.silhouette == nil)
    }

    @Test func smoothCrossflowAndLargeSurfaceMiniDot() throws {
        let smallPoint = CGPoint(x: -650, y: 110)
        let smallTarget = try #require(Burette3DTargetParser.parse(token: shape, hostFrame: host, point: smallPoint))
        let largeToken = "buret-pt-v3-surf-1000-1000-3500-1000-3500-5000-1000-5000"
        let largePoint = CGPoint(x: -550, y: 180)
        let largeTarget = try #require(Burette3DTargetParser.parse(token: largeToken, hostFrame: host, point: largePoint))
        #expect((largeTarget.silhouette?.span ?? 0) >= 200)

        var config = PointerConfiguration(
            pointerShapeStyle: .ipadDot,
            molecularSnapStyle: .localDrop,
            molecularFlowDuration: 0.22,
            molecularMiniDotEnabled: true,
            molecularMiniDotThreshold: 120
        )
        let engine = PointerEngine(initialPosition: smallPoint, timestamp: 1, configuration: config)
        engine.updateHitTarget(smallTarget, at: 1)
        var state = engine.step(dt: 1.0 / 60, timestamp: 1.02)
        for i in 2...30 {
            state = engine.step(dt: 1.0 / 60, timestamp: 1 + Double(i) / 60)
        }
        #expect(state.molecular?.isLargeSurface == false)
        #expect(state.innerPointerAlpha < 0.05)

        engine.updatePointerPosition(largePoint, timestamp: 2.0)
        engine.updateHitTarget(largeTarget, at: 2.0)
        let switching = engine.step(dt: 1.0 / 60, timestamp: 2.02)
        #expect(switching.molecular?.outgoingSilhouette == smallTarget.silhouette)
        #expect((switching.molecular?.outgoingOpacity ?? 0) > 0.1)

        for i in 2...45 {
            state = engine.step(dt: 1.0 / 60, timestamp: 2 + Double(i) / 60)
        }
        #expect(state.molecular?.isLargeSurface == true)
        #expect(state.innerPointerAlpha > 0.85)

        config.molecularMiniDotEnabled = false
        engine.configuration = config
        for i in 1...45 {
            state = engine.step(dt: 1.0 / 60, timestamp: 3 + Double(i) / 60)
        }
        #expect(state.innerPointerAlpha < 0.05)
    }

    @Test func smoothedPathAndConfigurationDefaults() throws {
        let point = CGPoint(x: -650, y: 110)
        let target = try #require(Burette3DTargetParser.parse(token: shape, hostFrame: host, point: point))
        let smooth = try #require(target.silhouette?.smoothedLayerPath(iterations: 2))
        #expect(!smooth.isEmpty)
        #expect(smooth.contains(CGPoint(x: 50, y: 90), using: .evenOdd))
        #expect(!smooth.contains(CGPoint(x: 20, y: 80), using: .evenOdd))

        let legacyJSON = Data("{\"enabled\":true,\"pointerShapeStyle\":\"ipadDot\"}".utf8)
        let decoded = try JSONDecoder().decode(PointerConfiguration.self, from: legacyJSON)
        #expect(decoded.molecularSnapStyle == .softContour)
        #expect(decoded.molecularConformity == PointerConfiguration.defaultMolecularConformity)
        #expect(decoded.molecularMiniDotEnabled == true)
        #expect(decoded.molecularMiniDotThreshold == PointerConfiguration.defaultMolecularMiniDotThreshold)
    }

    @Test func relaxedLiquidGlassMapAndAntiFlickerGrace() throws {
        let point = CGPoint(x: -650, y: 110)
        let target = try #require(Burette3DTargetParser.parse(token: shape, hostFrame: host, point: point))
        let sil = try #require(target.silhouette)
        #expect(target.slipX > 0 && target.slipY > 0 && target.maxSlipPoints > 0)

        let relaxed = try #require(MolecularGlassMap.make(for: sil, conformity: 0.55))
        let tight = try #require(MolecularGlassMap.make(for: sil, conformity: 1.00))
        #expect(relaxed.expandedBounds.width > tight.expandedBounds.width)
        #expect(relaxed.mask.width == relaxed.refraction.width && relaxed.mask.height == relaxed.refraction.height)
        #expect(relaxed.reflection.width == relaxed.mask.width && relaxed.reflection.height == relaxed.mask.height)
        #expect(relaxed.depth > 0 && relaxed.bevel > 0)

        let engine = PointerEngine(initialPosition: point, timestamp: 1.0)
        engine.updateHitTarget(target, at: 1.0)
        for i in 1...15 {
            _ = engine.step(dt: 1.0 / 60, timestamp: 1.0 + Double(i) / 60)
        }
        engine.updatePointerPosition(CGPoint(x: -644, y: 112), timestamp: 1.30)
        let slipped = engine.step(dt: 1.0 / 60, timestamp: 1.32)
        #expect(hypot(slipped.molecular?.slipOffset.x ?? 0, slipped.molecular?.slipOffset.y ?? 0) > 0.05)

        engine.updateHitTarget(nil, at: 1.33)
        let held = engine.step(dt: 1.0 / 60, timestamp: 1.36)
        #expect(held.isSnapped && held.silhouette == sil)

        let released = engine.step(dt: 1.0 / 60, timestamp: 1.46)
        #expect(!released.isSnapped)
    }

    @Test func v2FallbackProducesMolecularSilhouette() throws {
        let polygonClass = Burette3DTargetParser.tokenPrefix + "lig1-p-1000-1000-2000-1000-2000-2000-1000-2000"
        let point = CGPoint(x: -650, y: 125)
        let target = try #require(Burette3DTargetParser.parse(token: polygonClass, hostFrame: host, point: point))
        #expect(target.silhouette != nil)
        let circleClass = Burette3DTargetParser.tokenPrefix + "atom1-c-1000-1000-1200-1200"
        let atomTarget = try #require(Burette3DTargetParser.parse(token: circleClass, hostFrame: host, point: CGPoint(x: -690, y: 105)))
        #expect(atomTarget.silhouette != nil)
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
