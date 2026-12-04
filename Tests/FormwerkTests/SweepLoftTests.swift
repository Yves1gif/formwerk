import XCTest

/// Sweep ("along a path") and Loft ("blend between shapes"): model, builder and kernel.
final class SweepLoftTests: XCTestCase {
    // MARK: - Helpers

    private func sketchFeature(_ name: String, _ plane: OriginPlane, offset: Double = 0, _ build: (inout Sketch) -> Void) -> Feature {
        var sk = Sketch()
        build(&sk)
        return Feature(name: name, operation: .sketch(SketchFeature(plane: .origin(plane, offset: offset), sketch: sk)))
    }

    /// A closed outline of straight lines.
    @discardableResult
    private func polygon(_ sk: inout Sketch, _ points: [Vec2]) -> [Int] {
        let ids = points.map { sk.addPoint($0) }
        return ids.indices.map { sk.addLine(ids[$0], ids[($0 + 1) % ids.count]) }
    }

    /// An open run of straight lines through the points.
    @discardableResult
    private func polyline(_ sk: inout Sketch, _ points: [Vec2]) -> [Int] {
        let ids = points.map { sk.addPoint($0) }
        return (0..<(ids.count - 1)).map { sk.addLine(ids[$0], ids[$0 + 1]) }
    }

    private func square(_ sk: inout Sketch, half: Double) {
        polygon(&sk, [Vec2(-half, -half), Vec2(half, -half), Vec2(half, half), Vec2(-half, half)])
    }

    /// A 2 × 2 mm square on the ground plane swept along a path drawn on the front plane (sketch Y = up).
    private func sweepDesign(path points: [Vec2]) -> (Design, Feature) {
        var d = Design()
        let shape = sketchFeature("Sketch 1", .xy) { square(&$0, half: 1) }
        var curves: [Int] = []
        let path = sketchFeature("Sketch 2", .xz) { curves = polyline(&$0, points) }
        let sweep = Feature(name: "Sweep 1", operation: .sweep(SweepFeature(
            sketch: shape.id, regionSeeds: [Vec2(0, 0)], pathSketch: path.id, pathCurves: curves)))
        d.features = [shape, path, sweep]
        return (d, sweep)
    }

    private func loftDesign(heights: [Double], ruled: Bool = false, _ outlines: [(inout Sketch) -> Void]) -> (Design, Feature) {
        var d = Design()
        var sections: [LoftFeature.Section] = []
        for (i, outline) in outlines.enumerated() {
            let f = sketchFeature("Sketch \(i + 1)", .xy, offset: heights[i], outline)
            d.features.append(f)
            sections.append(LoftFeature.Section(sketch: f.id, seed: Vec2(0, 0)))
        }
        let loft = Feature(name: "Loft 1", operation: .loft(LoftFeature(sections: sections, ruled: ruled)))
        d.features.append(loft)
        return (d, loft)
    }

    // MARK: - Sweep

    func testSweepAlongStraightLineHasExactVolume() throws {
        let (d, sweep) = sweepDesign(path: [Vec2(0, 0), Vec2(0, 50)])
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[sweep.id], .ok)
        XCTAssertEqual(state.bodies.count, 1)
        let shape = try XCTUnwrap(state.bodies.first?.shape)
        XCTAssertEqual(shape.properties.volume, 200, accuracy: 0.01)
        XCTAssertTrue(shape.isValidSolid)
        XCTAssertEqual(shape.properties.bounds.max.z, 50, accuracy: 1e-6)
        XCTAssertEqual(state.bodies[0].id, sweep.id.uuidString)
    }

    func testSweepAlongLPathIsAValidSolid() throws {
        // 30 mm up, then 20 mm sideways: a sharp corner, which gets a mitre.
        let (d, sweep) = sweepDesign(path: [Vec2(0, 0), Vec2(0, 30), Vec2(20, 30)])
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[sweep.id], .ok)
        let shape = try XCTUnwrap(state.bodies.first?.shape)
        XCTAssertTrue(shape.isValidSolid)
        // A mitred corner keeps cross-section × path length; a rounded one is a little less.
        XCTAssertEqual(shape.properties.volume, 200, accuracy: 10)
        XCTAssertEqual(shape.properties.bounds.max.x, 20, accuracy: 1e-3)
        XCTAssertEqual(shape.properties.bounds.max.z, 31, accuracy: 1e-3)
    }

    func testSweepAlongSmoothBendKeepsItsCrossSection() throws {
        // Line up, quarter circle (radius 10), line across: no corner, so the plain pipe is used.
        var d = Design()
        let shape = sketchFeature("Sketch 1", .xy) { square(&$0, half: 1) }
        var curves: [Int] = []
        let path = sketchFeature("Sketch 2", .xz) { sk in
            let p0 = sk.addPoint(Vec2(0, 0)), p1 = sk.addPoint(Vec2(0, 20)), c = sk.addPoint(Vec2(10, 20))
            let p2 = sk.addPoint(Vec2(10, 30)), p3 = sk.addPoint(Vec2(40, 30))
            curves = [sk.addLine(p2, p3), sk.addArc(center: c, start: p2, end: p1), sk.addLine(p0, p1)]  // any order
        }
        let sweep = Feature(name: "Sweep 1", operation: .sweep(SweepFeature(
            sketch: shape.id, regionSeeds: [Vec2(0, 0)], pathSketch: path.id, pathCurves: curves)))
        d.features = [shape, path, sweep]
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[sweep.id], .ok)
        let solid = try XCTUnwrap(state.bodies.first?.shape)
        XCTAssertTrue(solid.isValidSolid)
        // Pappus: a centred cross-section swept along a path = area × path length.
        XCTAssertEqual(solid.properties.volume, 4 * (20 + 5 * .pi + 30), accuracy: 0.05)
    }

    func testSweepMovesTheShapeToThePathStart() throws {
        // The path starts 5 mm above the shape's plane: the shape slides up to it.
        let (d, sweep) = sweepDesign(path: [Vec2(0, 5), Vec2(0, 25)])
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[sweep.id], .ok)
        let b = try XCTUnwrap(state.bodies.first?.shape.properties)
        XCTAssertEqual(b.volume, 80, accuracy: 0.01)
        XCTAssertEqual(b.bounds.min.z, 5, accuracy: 1e-6)
        XCTAssertEqual(b.bounds.max.z, 25, accuracy: 1e-6)
    }

    func testSweepStartsAtThePathEndNearestTheShape() throws {
        // The path was drawn top-down; the result is the same body.
        let (d, sweep) = sweepDesign(path: [Vec2(0, 50), Vec2(0, 0)])
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[sweep.id], .ok)
        XCTAssertEqual(state.bodies.first?.shape.properties.volume ?? 0, 200, accuracy: 0.01)
    }

    func testSweepProblemsAreReportedInPlainWords() {
        // No path yet.
        var (d, sweep) = sweepDesign(path: [Vec2(0, 0), Vec2(0, 50)])
        guard case .sweep(var sw) = sweep.operation else { return XCTFail() }
        let goodPath = sw.pathCurves
        sw.pathCurves = []
        d.features[2].operation = .sweep(sw)
        XCTAssertEqual(ModelBuilder().build(d).statuses[sweep.id], .error(Msg.sweepNeedsPath))
        // A path curve that no longer exists.
        sw.pathCurves = [9999]
        d.features[2].operation = .sweep(sw)
        XCTAssertEqual(ModelBuilder().build(d).statuses[sweep.id], .error(Msg.pathMissing))
        // A path lying in the shape's own plane (here: an edge of the square itself).
        guard case .sketch(let shapeSketch) = d.features[0].operation else { return XCTFail() }
        sw.pathSketch = d.features[0].id
        sw.pathCurves = [shapeSketch.sketch.curves[0].id]
        d.features[2].operation = .sweep(sw)
        let flat = ModelBuilder().build(d)
        XCTAssertEqual(flat.statuses[sweep.id], .error(Msg.sweepFlat))
        XCTAssertTrue(flat.bodies.isEmpty)
        // Two separate lines are not one path.
        var (gap, gapSweep) = sweepDesign(path: [Vec2(0, 0), Vec2(0, 10)])
        guard case .sketch(var pathSketch) = gap.features[1].operation, case .sweep(var gs) = gapSweep.operation else { return XCTFail() }
        let far = pathSketch.sketch.addLine(pathSketch.sketch.addPoint(Vec2(5, 20)), pathSketch.sketch.addPoint(Vec2(5, 40)))
        gap.features[1].operation = .sketch(pathSketch)
        gs.pathCurves.append(far)
        gap.features[2].operation = .sweep(gs)
        XCTAssertEqual(ModelBuilder().build(gap).statuses[gapSweep.id], .error(Msg.pathBroken))
        XCTAssertFalse(goodPath.isEmpty)
    }

    func testSweepCutsFromABody() throws {
        // A 2 × 2 channel through a 20 mm block.
        var (d, sweep) = sweepDesign(path: [Vec2(0, 0), Vec2(0, 20)])
        let block = Feature(name: "Primitive 1", operation: .primitive(PrimitiveFeature(kind: .box, origin: Vec3(-10, -10, 0), size: Vec3(20, 20, 20))))
        d.features.insert(block, at: 0)
        guard case .sweep(var sw) = sweep.operation else { return XCTFail() }
        sw.mode = .cut
        sw.target = block.id.uuidString
        d.features[3].operation = .sweep(sw)
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[sweep.id], .ok)
        XCTAssertEqual(state.bodies.count, 1)
        XCTAssertEqual(state.bodies[0].shape.properties.volume, 8000 - 80, accuracy: 0.01)
    }

    func testOneTapTakesTheWholeConnectedPath() throws {
        var sk = Sketch()
        let run = polyline(&sk, [Vec2(0, 0), Vec2(0, 10), Vec2(10, 10), Vec2(10, 30)])
        let apart = sk.addLine(sk.addPoint(Vec2(50, 0)), sk.addPoint(Vec2(60, 0)))
        XCTAssertEqual(Set(SweepPath.connected(to: run[1], in: sk)), Set(run))
        XCTAssertEqual(SweepPath.connected(to: apart, in: sk), [apart])
        let chain = try SweepPath.chain(SweepPath.connected(to: run[2], in: sk), in: sk)
        XCTAssertEqual(chain.segments.count, 3)
        XCTAssertFalse(chain.closed)
        for (a, b) in zip(chain.segments, chain.segments.dropFirst()) {
            XCTAssertEqual((a.endPoint - b.startPoint).length, 0, accuracy: 1e-9)
        }
        // A closed outline is a closed path; a circle too.
        var loop = Sketch()
        let sides = polygon(&loop, [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)])
        XCTAssertEqual(SweepPath.connected(to: sides[0], in: loop).count, 4)
        XCTAssertTrue(try SweepPath.chain(sides, in: loop).closed)
        let circle = loop.addCircle(center: loop.addPoint(Vec2(40, 0)), radius: 5)
        XCTAssertTrue(try SweepPath.chain([circle], in: loop).closed)
    }

    func testSweepAroundACircleMakesARing() throws {
        // A 2 × 2 square on the front plane, 20 mm from the middle, taken once round a circle on the ground.
        var d = Design()
        let shape = sketchFeature("Sketch 1", .xz) { sk in
            polygon(&sk, [Vec2(19, -1), Vec2(21, -1), Vec2(21, 1), Vec2(19, 1)])
        }
        var circle = 0
        let path = sketchFeature("Sketch 2", .xy) { sk in circle = sk.addCircle(center: Sketch.originID, radius: 20) }
        let sweep = Feature(name: "Sweep 1", operation: .sweep(SweepFeature(
            sketch: shape.id, regionSeeds: [Vec2(20, 0)], pathSketch: path.id, pathCurves: [circle])))
        d.features = [shape, path, sweep]
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[sweep.id], .ok)
        let solid = try XCTUnwrap(state.bodies.first?.shape)
        XCTAssertEqual(solid.properties.volume, 4 * 2 * .pi * 20, accuracy: 0.5)
        XCTAssertTrue(solid.isValidSolid)
    }

    // MARK: - Loft

    func testLoftSquareToCircleLiesBetweenTheTwoPrisms() throws {
        // A 20 mm square at the bottom, a 10 mm circle 30 mm above it.
        let (d, loft) = loftDesign(heights: [0, 30], [
            { self.square(&$0, half: 10) },
            { $0.addCircle(center: Sketch.originID, radius: 5) },
        ])
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[loft.id], .ok)
        XCTAssertEqual(state.bodies.count, 1)
        let solid = try XCTUnwrap(state.bodies.first?.shape)
        XCTAssertTrue(solid.isValidSolid)
        let v = solid.properties.volume
        XCTAssertGreaterThan(v, .pi * 25 * 30)
        XCTAssertLessThan(v, 400 * 30)
        XCTAssertEqual(solid.properties.bounds.min.z, 0, accuracy: 1e-6)
        XCTAssertEqual(solid.properties.bounds.max.z, 30, accuracy: 1e-6)
    }

    func testLoftBetweenEqualSquaresIsAPrism() throws {
        let (d, loft) = loftDesign(heights: [0, 25], [{ self.square(&$0, half: 5) }, { self.square(&$0, half: 5) }])
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[loft.id], .ok)
        XCTAssertEqual(state.bodies.first?.shape.properties.volume ?? 0, 2500, accuracy: 0.01)
    }

    func testLoftThroughThreeShapesSmoothAndStraight() throws {
        let outlines: [(inout Sketch) -> Void] = [
            { $0.addCircle(center: Sketch.originID, radius: 10) },
            { $0.addCircle(center: Sketch.originID, radius: 20) },
            { $0.addCircle(center: Sketch.originID, radius: 10) },
        ]
        let (straight, straightLoft) = loftDesign(heights: [0, 20, 40], ruled: true, outlines)
        let (smooth, smoothLoft) = loftDesign(heights: [0, 20, 40], ruled: false, outlines)
        let a = ModelBuilder().build(straight), b = ModelBuilder().build(smooth)
        XCTAssertEqual(a.statuses[straightLoft.id], .ok)
        XCTAssertEqual(b.statuses[smoothLoft.id], .ok)
        let va = try XCTUnwrap(a.bodies.first?.shape.properties.volume)
        let vb = try XCTUnwrap(b.bodies.first?.shape.properties.volume)
        // Straight: two cone frustums, exactly.
        XCTAssertEqual(va, 2 * .pi * 20 / 3 * (100 + 200 + 400), accuracy: 1)
        // Smooth bulges out between the shapes, so it holds more.
        XCTAssertGreaterThan(vb, va)
        XCTAssertLessThan(vb, .pi * 400 * 40 * 1.2)
        XCTAssertTrue(try XCTUnwrap(b.bodies.first?.shape).isValidSolid)
    }

    func testLoftSortsStackedShapesByHeight() throws {
        // Tapped bottom, top, middle: the result is the same as bottom, middle, top.
        let outlines: [(inout Sketch) -> Void] = [
            { self.square(&$0, half: 10) }, { self.square(&$0, half: 4) }, { self.square(&$0, half: 8) },
        ]
        let (tapped, tappedLoft) = loftDesign(heights: [0, 40, 20], ruled: true, outlines)
        let state = ModelBuilder().build(tapped)
        XCTAssertEqual(state.statuses[tappedLoft.id], .ok)
        func frustum(_ a: Double, _ b: Double, _ h: Double) -> Double { h / 3 * (a * a + a * b + b * b) }
        XCTAssertEqual(state.bodies.first?.shape.properties.volume ?? 0, frustum(20, 16, 20) + frustum(16, 8, 20), accuracy: 1)
    }

    func testLoftProblemsAreReportedInPlainWords() {
        // Only one shape.
        let (one, oneLoft) = loftDesign(heights: [0], [{ self.square(&$0, half: 5) }])
        XCTAssertEqual(ModelBuilder().build(one).statuses[oneLoft.id], .error(Msg.loftNeedsTwo))
        // Two shapes on the same plane.
        let (flat, flatLoft) = loftDesign(heights: [0, 0], [{ self.square(&$0, half: 5) }, { self.square(&$0, half: 3) }])
        XCTAssertEqual(ModelBuilder().build(flat).statuses[flatLoft.id], .error(Msg.loftSamePlane))
        // A shape that is gone.
        var (gone, goneLoft) = loftDesign(heights: [0, 10], [{ self.square(&$0, half: 5) }, { self.square(&$0, half: 3) }])
        guard case .loft(var l) = goneLoft.operation else { return XCTFail() }
        l.sections[1].seed = Vec2(100, 100)
        gone.features[2].operation = .loft(l)
        XCTAssertEqual(ModelBuilder().build(gone).statuses[goneLoft.id], .error(Msg.regionMissing))
    }

    func testLoftOfRingsComesOutHollow() throws {
        // Each shape is a ring (outline + one hole): the holes are blended too and cut out.
        func ring(_ r: Double) -> (inout Sketch) -> Void {
            { sk in sk.addCircle(center: Sketch.originID, radius: r); sk.addCircle(center: Sketch.originID, radius: r - 2) }
        }
        var (d, loft) = loftDesign(heights: [0, 30], [ring(10), ring(10)])
        guard case .loft(var l) = loft.operation else { return XCTFail() }
        l.sections = l.sections.map { LoftFeature.Section(sketch: $0.sketch, seed: Vec2(9, 0)) }
        d.features[2].operation = .loft(l)
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.statuses[loft.id], .ok)
        XCTAssertEqual(state.bodies.first?.shape.properties.volume ?? 0, .pi * (100 - 64) * 30, accuracy: 0.5)
    }

    // MARK: - Templates

    func testDrawerHandleTemplateBuilds() throws {
        let d = Templates.drawerHandle()
        let state = ModelBuilder().build(d)
        for f in d.features { XCTAssertEqual(state.statuses[f.id], .ok, f.name) }
        XCTAssertEqual(state.bodies.count, 1)
        let solid = try XCTUnwrap(state.bodies.first?.shape)
        XCTAssertTrue(solid.isValidSolid)
        // 160 mm² bar along 25 + 5π + 76 + 5π + 25 mm, minus two 3.3 mm holes 10 mm deep.
        let bar = 160 * (126 + 10 * Double.pi)
        let holes = 2 * Double.pi * 1.65 * 1.65 * 10
        XCTAssertEqual(solid.properties.volume, bar - holes, accuracy: 5)
        XCTAssertEqual(solid.properties.bounds.size.x, 108, accuracy: 0.01)
        // On the top run the profile's 12 mm side stands upright: 35 mm rise + 6 mm half-width.
        XCTAssertEqual(solid.properties.bounds.max.z, 41, accuracy: 0.01)
    }

    /// The vase is not offered as a template yet. This test says whether it could be.
    func testVaseBuildsHollow() throws {
        let d = Templates.vase()
        let state = ModelBuilder().build(d)
        for f in d.features { XCTAssertEqual(state.statuses[f.id], .ok, f.name) }
        XCTAssertEqual(state.bodies.count, 1)
        let solid = try XCTUnwrap(state.bodies.first?.shape)
        XCTAssertTrue(solid.isValidSolid)
        XCTAssertEqual(solid.properties.bounds.max.z, 130, accuracy: 0.01)
        // Thin walls: far less material than the solid shape would have.
        XCTAssertLessThan(solid.properties.volume, 120_000)
        XCTAssertGreaterThan(solid.properties.volume, 20_000)
    }

    // MARK: - Files

    func testOldDocumentsStillDecode() throws {
        // A design saved before Sweep and Loft existed.
        let sketchID = UUID(), extrudeID = UUID()
        let json = """
        {"formatVersion":1,"unit":"mm","bodyStyles":{"\(extrudeID.uuidString)":{"colorIndex":2,"hidden":false}},"features":[
         {"id":"\(sketchID.uuidString)","name":"Sketch 1","suppressed":false,"operation":{"sketch":{"_0":{"plane":{"origin":{"_0":"xy","offset":0}},
           "sketch":{"points":[{"id":0,"x":0,"y":0,"fixed":true}],"curves":[{"id":1,"kind":"circle","a":0,"b":-1,"c":-1,"radius":5,"construction":false}],"constraints":[],"nextID":2}}}}},
         {"id":"\(extrudeID.uuidString)","name":"Extrude 1","suppressed":false,"operation":{"extrude":{"_0":{"sketch":"\(sketchID.uuidString)","regionSeeds":[[0,0]],"distance":10,"symmetric":false,"mode":"newBody"}}}},
         {"id":"\(UUID().uuidString)","name":"Revolve 1","suppressed":true,"operation":{"revolve":{"_0":{"sketch":"\(sketchID.uuidString)","regionSeeds":[[0,0]],"angle":3.14,"mode":"join"}}}}
        ]}
        """
        let d = try JSONDecoder().decode(Design.self, from: Data(json.utf8))
        XCTAssertEqual(d.features.map(\.kind), [.sketch, .extrude, .revolve])
        let state = ModelBuilder().build(d)
        XCTAssertEqual(state.bodies.first?.shape.properties.volume ?? 0, .pi * 25 * 10, accuracy: 1e-3)
        // The names of the old steps are untouched by the two new kinds.
        XCTAssertEqual(Feature.Kind(rawValue: "Extrude"), .extrude)
        XCTAssertEqual(Feature.Kind(rawValue: "Split"), .split)
    }

    func testSweepAndLoftRoundTripThroughJSON() throws {
        for d in [Templates.drawerHandle(), Templates.vase()] {
            let back = try JSONDecoder().decode(Design.self, from: JSONEncoder().encode(d))
            XCTAssertEqual(back.features, d.features)
        }
        var d = Design()
        XCTAssertEqual(d.nextName(for: .sweep), "Sweep 1")
        d.features.append(Feature(name: "Loft 1", operation: .loft(LoftFeature(sections: []))))
        XCTAssertEqual(d.nextName(for: .loft), "Loft 2")
        // The stored shape: the case name as key, like every other step.
        let text = String(decoding: try JSONEncoder().encode(d.features[0].operation), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix(#"{"loft":{"_0":"#), text)
    }

    func testEditingAnEarlySketchRebuildsTheSweep() throws {
        // Prefix cache: same builder, the path gets longer, the sweep follows.
        var (d, sweep) = sweepDesign(path: [Vec2(0, 0), Vec2(0, 50)])
        let builder = ModelBuilder()
        XCTAssertEqual(builder.build(d).bodies.first?.shape.properties.volume ?? 0, 200, accuracy: 0.01)
        guard case .sketch(var path) = d.features[1].operation else { return XCTFail() }
        let top = try XCTUnwrap(path.sketch.points.first { $0.y == 50 })
        path.sketch.setPosition(top.id, Vec2(0, 80))
        d.features[1].operation = .sketch(path)
        let rebuilt = builder.build(d)
        XCTAssertEqual(rebuilt.statuses[sweep.id], .ok)
        XCTAssertEqual(rebuilt.bodies.first?.shape.properties.volume ?? 0, 320, accuracy: 0.01)
    }
}
