import XCTest

/// Bugs found on 22 December 2026, when the app was checked end to end after the crash on a real iPad.
final class DeviceFixTests: XCTestCase {
    private func design(_ build: (inout Sketch) -> Void) -> (Design, UUID) {
        var sk = Sketch(); build(&sk)
        let f = Feature(name: "Sketch 1", operation: .sketch(SketchFeature(plane: .origin(.xy, offset: 0), sketch: sk)))
        var d = Design(); d.features = [f]
        return (d, f.id)
    }

    private func rectangle(_ sk: inout Sketch, _ lo: Vec2, _ hi: Vec2) {
        let p = [sk.addPoint(lo), sk.addPoint(Vec2(hi.x, lo.y)), sk.addPoint(hi), sk.addPoint(Vec2(lo.x, hi.y))]
        for i in 0..<4 { sk.addLine(p[i], p[(i + 1) % 4]) }
    }

    // MARK: Number fields

    func testUnitsInCalculations() throws {
        func mm(_ s: String, _ u: LengthUnit = .mm) -> Double? { Expression.parseLength(s, defaultUnit: u) }
        XCTAssertEqual(try XCTUnwrap(mm("1/2in")), 12.7, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(mm("1/2in", .inch)), 12.7, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(mm("3*(1+1)", .cm)), 60, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(mm("2*3cm", .cm)), 60, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(mm("6/(1+1)", .inch)), 76.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(mm("20mm+5", .cm)), 70, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(mm("-5")), -5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(mm("٢٥")), 25, accuracy: 1e-9)
        XCTAssertNil(mm("20 mm60"))
        XCTAssertNil(mm("2cm*3cm"))
        XCTAssertNil(mm(""))
    }

    func testHugeAngleDoesNotHang() {
        var sk = Sketch()
        let a = sk.addPoint(Vec2(0, 0)), b = sk.addPoint(Vec2(20, 0)), c = sk.addPoint(Vec2(10, 20))
        let l1 = sk.addLine(a, b), l2 = sk.addLine(a, c)
        sk.addConstraint(.angle, [l1, l2], value: 1e18)
        let start = Date()
        _ = SketchSolver.solve(sk)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    // MARK: Areas

    /// Crossing curves on big sketches: the pieces used to miss each other by about 1e-7 mm.
    func testBigCrossingShapesExtrude() throws {
        var failed = 0
        for i in 0..<40 {
            let r = 20.0 + Double(i) * 4.7, y = r * (Double(i % 13) - 6) / 8
            let (d0, sid) = design { sk in
                sk.addCircle(center: sk.addPoint(Vec2(0, 0)), radius: r)
                sk.addLine(sk.addPoint(Vec2(-r * 1.3, y)), sk.addPoint(Vec2(r * 1.3, y + 0.37)))
            }
            var d = d0
            let regions = SketchRegions.find(in: d.features[0].sketch!.sketch)
            XCTAssertEqual(regions.count, 2, "r \(r)")
            let e = Feature(name: "Extrude 1", operation: .extrude(ExtrudeFeature(sketch: sid, regionSeeds: regions.prefix(1).map(\.samplePoint), distance: 5)))
            d.features.append(e)
            let state = ModelBuilder().build(d)
            if state.statuses[e.id] != .ok || state.bodies.first?.shape.isValidSolid != true { failed += 1; continue }
            XCTAssertEqual(state.bodies[0].shape.properties.volume, regions[0].area * 5, accuracy: regions[0].area * 1e-4)
        }
        XCTAssertEqual(failed, 0)
    }

    func testHoleTouchingTheOutlineStaysAHole() {
        for k in 0..<24 {
            let a = Double(k) / 24 * 2 * .pi + 0.013
            var sk = Sketch()
            sk.addCircle(center: sk.addPoint(Vec2(0, 0)), radius: 20)
            // A square standing with one corner on the circle, the rest inside.
            let tip = Vec2(cos(a), sin(a)) * 20, inward = tip * (-1 / 20.0), side = Vec2(-inward.y, inward.x)
            let p = [tip, tip + (inward + side) * 4, tip + inward * 8, tip + (inward - side) * 4].map { sk.addPoint($0) }
            for i in 0..<4 { sk.addLine(p[i], p[(i + 1) % 4]) }
            let biggest = SketchRegions.find(in: sk).map(\.area).max() ?? 0
            XCTAssertEqual(biggest, .pi * 400 - 32, accuracy: 0.5, "angle \(a)")
        }
    }

    // MARK: Steps that used to "work" with a wrong result

    func testRemovingTheWholeBodyIsAnError() throws {
        let box = try Kernel.box(corner: .zero, size: Vec3(20, 20, 20))
        let top = try XCTUnwrap(box.faces.first { $0.isPlanar && $0.normal.z > 0.9 })
        XCTAssertThrowsError(try Kernel.pushPull(box, face: top.index, distance: -20)) { XCTAssertEqual($0.localizedDescription, Msg.nothingLeft) }
        XCTAssertNoThrow(try Kernel.pushPull(box, face: top.index, distance: -19))
        let bigger = try Kernel.box(corner: Vec3(-1, -1, -1), size: Vec3(30, 30, 30))
        XCTAssertThrowsError(try Kernel.boolean(box, bigger, .cut))
    }

    func testRevolveChecksTheAxis() throws {
        func build(centre: Double) -> (ModelBuilder.State, UUID) {
            var (d, sid) = design { sk in sk.addCircle(center: sk.addPoint(Vec2(centre, 0)), radius: 5) }
            let r = Feature(name: "Revolve 1", operation: .revolve(RevolveFeature(sketch: sid, regionSeeds: [Vec2(centre, 0)])))
            d.features.append(r)
            return (ModelBuilder().build(d), r.id)
        }
        let (crossing, a) = build(centre: 0)
        XCTAssertEqual(crossing.statuses[a], .error(Msg.crossesAxis))
        XCTAssertTrue(crossing.bodies.isEmpty)
        let (ring, b) = build(centre: 20)
        XCTAssertEqual(ring.statuses[b], .ok)
        XCTAssertEqual(try XCTUnwrap(ring.bodies.first).shape.properties.volume, 2 * .pi * 20 * .pi * 25, accuracy: 0.5)
    }

    /// Raised text on the lid used to give a damaged solid that was reported as fine.
    func testHollowIsValidOrAnError() throws {
        let box = try Kernel.box(corner: .zero, size: Vec3(60, 30, 12))
        let bottom = try XCTUnwrap(box.faces.first { $0.isPlanar && $0.normal.z < -0.9 })
        for wall in [0.8, 1.2, 2, 5] { XCTAssertTrue(try Kernel.shell(box, openFaces: [bottom.index], thickness: wall).isValidSolid) }
        XCTAssertTrue(try Kernel.shell(box, openFaces: [], thickness: 1.2).isValidSolid)
        // Thicker than the part: 6 and more in 12 mm height is fine only while a cavity remains.
        for wall in [12.5, 16, 20, 40.0] { XCTAssertThrowsError(try Kernel.shell(box, openFaces: [bottom.index], thickness: wall), "wall \(wall)") }
        for wall in [6.5, 16.0] { XCTAssertThrowsError(try Kernel.shell(box, openFaces: [], thickness: wall), "closed, wall \(wall)") }
        for d in [Templates.keychain(), Templates.box()] {
            for b in ModelBuilder().build(d).bodies {
                guard let f = b.shape.faces.first(where: { $0.isPlanar && $0.normal.z < -0.9 }) else { continue }
                do {
                    let r = try Kernel.shell(b.shape, openFaces: [f.index], thickness: 1)
                    XCTAssertTrue(r.isValidSolid)
                    XCTAssertLessThan(r.properties.volume, b.shape.properties.volume)
                } catch { XCTAssertEqual(error.localizedDescription, Msg.cantHollow) }
            }
        }
    }

    func testKernelMessagesAreFriendly() throws {
        let box = try Kernel.box(corner: .zero, size: Vec3(10, 10, 10))
        XCTAssertThrowsError(try Kernel.fillet(box, edges: [1], radius: 50)) {
            XCTAssertFalse($0.localizedDescription.hasPrefix("fillet"), $0.localizedDescription)
        }
    }

    // MARK: Print check

    private func check(_ s: Shape) -> PrintCheckResult {
        let p = s.properties
        return PrintChecker.check([.init(id: "a", mesh: s.mesh(), volume: p.volume, area: p.area, bounds: p.bounds, validSolid: s.isValidSolid)],
                                  .init(printer: Printer.find("bambu-a1mini"), material: .pla))
    }

    func testWallOfExactlyTheMinimumIsFine() throws {
        for i in 0..<20 {
            let x = Double(i) * 3.17 - 30
            XCTAssertFalse(check(try Kernel.box(corner: Vec3(x, 0, 0), size: Vec3(0.8, 20, 20))).issues.contains { $0.kind == .thinWalls }, "x \(x)")
        }
        XCTAssertTrue(check(try Kernel.box(corner: .zero, size: Vec3(0.6, 20, 20))).issues.contains { $0.kind == .thinWalls })
    }

    func testChamferOf45DegreesIsNoOverhang() throws {
        for i in 0..<10 {
            let box = try Kernel.box(corner: Vec3(Double(i) * 1.3 - 7, 0, 0), size: Vec3(40, 40, 20))
            let bottom = box.edges.filter { $0.kind == .line && $0.start.z < 0.01 && $0.end.z < 0.01 }.map(\.index)
            let c = try Kernel.chamfer(box, edges: bottom, distance: 3)
            XCTAssertFalse(check(c).issues.contains { $0.kind == .overhangs })
        }
    }
}
