import CoreGraphics
import Testing
@testable import ApplePointerCore

struct GlassTests {
    @Test func refractionHasNeutralCenterAndOppositeEdges() throws {
        for snapped in [false, true] {
            let size = CGSize(width: snapped ? 124 : 19, height: snapped ? 52 : 19)
            let p = try #require(GlassProfile(size: size, radius: size.height / 2, snapped: snapped))
            let x = p.width / 2, y = p.height / 2
            #expect(p.sample(x: x, y: y).offset == .zero)
            #expect(p.sample(x: 0, y: y).offset.x > 0.9)
            #expect(p.sample(x: p.width - 1, y: y).offset.x < -0.9)
            #expect(p.sample(x: x, y: 0).offset.y < -0.9)
            #expect(p.sample(x: x, y: p.height - 1).offset.y > 0.9)
            let maps = try #require(p.makeMaps())
            for image in [maps.refraction, maps.reflection] {
                #expect(image.width == p.width && image.height == p.height)
            }
            let data = try #require(maps.reflection.dataProvider?.data)
            let bytes = try #require(CFDataGetBytePtr(data))
            let row = y * maps.reflection.bytesPerRow
            #expect(bytes[row + 1] > 190)
            #expect(bytes[row + 2 * x + 1] == 0)
        }
        #expect(GlassProfile(size: .zero, radius: 0, snapped: false) == nil)
    }

    @Test func bevelBendsAndReflectsOnlyNearTheRim() throws {
        for side in [14.25, 19, 38, 52] {
            let p = try #require(GlassProfile(size: CGSize(width: side, height: side), radius: side / 2, snapped: false))
            let y = p.height / 2
            let samples = (0...p.width / 2).map { p.sample(x: $0, y: y) }
            #expect(samples[0].reflection > 0.75)
            #expect(samples[y].reflection == 0)
            for (outer, inner) in zip(samples, samples.dropFirst()) {
                #expect(outer.offset.x >= inner.offset.x && inner.offset.x >= 0)
                #expect(outer.reflection >= inner.reflection && inner.reflection >= 0)
            }
            let shoulder = samples[Int(p.bevel / 2)]
            #expect(shoulder.offset.x > 0.1 && shoulder.offset.x < 0.43)
            #expect(shoulder.reflection < 0.2)
        }
    }

    @Test func avatarsAreNotOrdinarySquares() {
        let square = CGSize(width: 40, height: 40)
        for label in ["Google Account: User", "Аккаунт Google", "Фото профиля"] {
            #expect(ElementGeometryResolver.avatarRadius(size: square, label: label, identifiers: []) == 20)
        }
        #expect(ElementGeometryResolver.avatarRadius(size: square, label: "", identifiers: ["user-avatar"]) == 20)
        #expect(ElementGeometryResolver.avatarRadius(size: square, label: "Settings", identifiers: []) == nil)
        #expect(ElementGeometryResolver.avatarRadius(size: CGSize(width: 80, height: 40), label: "Google Account", identifiers: []) == nil)
    }

    @Test func dockFollowsSlotWithoutSecondPointer() {
        let target = ElementGeometryResolver.dockTarget(slot: CGRect(x: 0, y: 0, width: 144, height: 144), subrole: "AXApplicationDockItem")
        for style in [PointerShapeStyle.ipadDot, .appleMouse] {
            let engine = PointerEngine(initialPosition: CGPoint(x: 108, y: 90), timestamp: 0,
                                       configuration: PointerConfiguration(pointerShapeStyle: style))
            engine.updateHitTarget(target, at: 0)
            for i in 1...120 { _ = engine.step(dt: 1.0 / 120, timestamp: Double(i) / 120) }
            engine.setPressed(true, timestamp: 1)
            let state = engine.step(dt: 1.0 / 120, timestamp: 1.01)
            #expect(state.isSnapped)
            #expect(state.totalScale == 1)
            #expect(abs(state.size.width - 144 * 0.81) < 0.1)
            #expect(abs(state.center.x - 72) < 0.1)
            #expect(state.elasticScaleX == 1 && state.elasticScaleY == 1)
            #expect(state.arrowBlend < 0.01 && state.innerPointerAlpha < 0.01)
        }
    }
}
