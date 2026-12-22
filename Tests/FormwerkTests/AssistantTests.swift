import XCTest

/// The design assistant without its language model: reading sizes, repairing plans, changing them, and building every kind.
final class AssistantTests: XCTestCase {
    // MARK: Reading the request

    func testUnitsBecomeMillimetres() {
        XCTAssertEqual(RequestReader.normalized("Namensschild 7 cm breit"), "Namensschild 70 mm breit")
        XCTAssertEqual(RequestReader.normalized("box 12 x 8,5 x 3 cm"), "box 120 x 85 x 30 mm")
        XCTAssertEqual(RequestReader.normalized("2 inch pole"), "50.8 mm pole")
        XCTAssertEqual(RequestReader.normalized("コースター 直径９cm"), "コースター 直径90 mm")
        XCTAssertEqual(RequestReader.normalized("٢٠ مم"), "20 mm")
        XCTAssertEqual(RequestReader.normalized("80 x 50 x 30 mm, wall 2 mm"), "80 x 50 x 30 mm, wall 2 mm")
        XCTAssertEqual(RequestReader.normalized("comb for 3 cables"), "comb for 3 cables")
    }

    func testNumbersChainsAndScrews() {
        XCTAssertEqual(RequestReader.numbers(in: "outside 12, inside 5,5, screw M4"), [12, 5.5])
        XCTAssertEqual(RequestReader.chain(in: "Box 80 x 50 x 30 mm, 2 mm walls"), [80, 50, 30])
        XCTAssertEqual(RequestReader.chain(in: "Box 60x40x30"), [60, 40, 30])
        XCTAssertEqual(RequestReader.chain(in: "4 holes, 6 mm"), [])
        XCTAssertEqual(RequestReader.screwHole(in: "holes for M4 screws"), 4.5)
        XCTAssertEqual(RequestReader.screwHole(in: "vis M5"), 5.5)
        XCTAssertNil(RequestReader.screwHole(in: "40 mm"))
    }

    func testWhatWasAskedForWinsOverTheModel() {
        var p = PartPlan(kind: .box)
        p.width = 100; p.depth = 80; p.height = 60; p.wall = 2
        p = RequestReader.corrected(p, request: "Box 80 x 50 x 30 mm")
        XCTAssertEqual([p.width, p.depth, p.height], [80, 50, 30])
        // A slip of the decimal point.
        var r = PartPlan(kind: .round)
        r.width = 120; r.inner = 5.5; r.height = 20
        XCTAssertEqual(RequestReader.corrected(r, request: "spacer 20 high, outside 12, inside 5.5").width, 12)
        // A size nobody mentioned stays.
        XCTAssertEqual(RequestReader.corrected(r, request: "spacer").width, 120)
        XCTAssertEqual(RequestReader.missing(r, request: "spacer 20 high, inside 5.5, length 33"), [33])
    }

    // MARK: Changes

    func testChangesAreCalculatedHere() {
        var p = PartPlan(kind: .box)
        p.width = 80; p.depth = 50; p.height = 30; p.count = 1; p.extra = true
        let q = p.applying([.init(field: "height", how: .increaseBy, amount: 10), .init(field: "width", how: .multiplyBy, amount: 2),
                            .init(field: "lid", how: .setTo, amount: 0), .init(field: "compartments", how: .setTo, amount: 4), .init(field: "nonsense", how: .setTo, amount: 9)])
        XCTAssertEqual([q.width, q.depth, q.height], [160, 50, 40])
        XCTAssertFalse(q.extra)
        XCTAssertEqual(q.count, 4)
    }

    func testUnbelievableChangesAreDropped() {
        let ten = PartChange(field: "width", how: .increaseBy, amount: 10), lid = PartChange(field: "lid", how: .setTo, amount: 0)
        XCTAssertEqual(RequestReader.believable([ten], request: "write NOAH instead", onlyText: true), [])
        XCTAssertEqual(RequestReader.believable([ten, lid], request: "4 compartments, no lid", onlyText: false), [lid])
        XCTAssertEqual(RequestReader.believable([ten], request: "10 mm wider", onlyText: false), [ten])
        XCTAssertEqual(RequestReader.believable([ten], request: "a bit wider", onlyText: false), [ten])
    }

    // MARK: Building

    /// Every kind builds one sound body per part, without a warning, from nothing but defaults, and from odd values.
    func testEveryKindBuilds() throws {
        for kind in PartPlan.Kind.allCases {
            var plain = PartPlan(kind: kind)
            if kind == .custom { plain.pieces = [.init(width: 40, depth: 30, height: 5), .init(x: 100, y: 0, z: 80, width: 10, depth: 10, height: 20), .init(round: true, cut: true, width: 8, depth: 8, height: 50)] }
            var full = plain
            full.text = "Lea"; full.holes = 4; full.extra = true; full.count = 9; full.radius = 6; full.inner = 7
            var odd = full
            odd.width = 9_000; odd.depth = 0.01; odd.height = -5; odd.wall = 500; odd.radius = 700; odd.inner = .infinity; odd.holes = 99; odd.count = 500; odd.holeDiameter = 300
            var small = plain
            small.width = 6; small.depth = 6; small.height = 6
            for (name, p) in [("plain", plain), ("full", full), ("odd", odd), ("small", small)] {
                let checked = try XCTUnwrap(CheckedPart(p.design()), "\(kind) \(name) doesn't build")
                let bodies = kind == .box && p.extra || kind == .pot && p.extra ? 2 : 1
                XCTAssertEqual(checked.bodies.count, bodies, "\(kind) \(name)")
                XCTAssertEqual(checked.bounds.min.z, 0, accuracy: 0.01, "\(kind) \(name) must stand on the ground")
                if name == "plain" || name == "full" {
                    XCTAssertEqual(checked.design.features.count, p.design().features.count, "\(kind) \(name): a step was dropped")
                    let state = ModelBuilder().build(checked.design)
                    for f in checked.design.features { XCTAssertNil(state.statuses[f.id]?.message, "\(kind) \(name): \(f.name)") }
                }
            }
        }
    }

    /// The known shapes: right height, one sound body, no warning; small, large and after a change.
    func testFiguresBuild() throws {
        for figure in PartPlan.Figure.allCases {
            for height in [nil, 25, 300] as [Double?] {
                let plan = PartPlan(figure, height: height).repaired()
                let part = try XCTUnwrap(CheckedPart(plan.design()), "\(figure) \(height ?? 0)")
                XCTAssertEqual(part.bodies.count, 1, "\(figure)")
                XCTAssertEqual(part.design.features.count, plan.design().features.count, "\(figure) \(height ?? 0): a step was dropped")
                XCTAssertEqual(part.main.size.z, height ?? figure.height, accuracy: 0.05, "\(figure)")
                XCTAssertEqual(part.main.min.z, 0, accuracy: 0.01, "\(figure)")
            }
            let wider = PartPlan(figure).repaired().applying([.init(field: "diameter", how: .multiplyBy, amount: 1.5), .init(field: "height", how: .increaseBy, amount: 10)])
            let part = try XCTUnwrap(CheckedPart(wider.repaired().design()), "\(figure) changed")
            XCTAssertEqual(part.main.size.z, figure.height + 10, accuracy: 0.05, "\(figure)")
        }
    }

    func testFiguresAreRecognisedByName() {
        for (words, figure) in [("Leuchtturm 120 mm hoch", PartPlan.Figure.lighthouse), ("Schachturm, 60 mm hoch", .rook), ("Chess rook, 60 mm tall", .rook),
                                ("チェスのルーク 高さ60 mm", .rook), ("Une fusée", .rocket), ("قلعة شطرنج بارتفاع 60 mm", .rook), ("Kerzenständer für 22 mm Kerzen", .candlestick),
                                ("Wieża szachowa, wysokość 60 mm", .rook), ("奖杯", .trophy), ("Un phare de 120 mm", .lighthouse)] {
            XCTAssertEqual(PartPlan.Figure.named(in: words), figure, words)
        }
        // The app's own example, in every language.
        for words in ["Schachturm, 60 mm hoch", "Tour d'échecs, 60 mm de haut", "Torre degli scacchi, alta 60 mm", "Torre de ajedrez, 60 mm de alto", "Torre de xadrez, 60 mm de altura", "Schaaktoren, 60 mm hoog", "Satranç kalesi, 60 mm yüksek", "Wieża szachowa, wysokość 60 mm", "チェスのルーク 高さ60 mm", "체스 룩, 높이 60 mm", "国际象棋的车，高60 mm", "西洋棋的城堡，高60 mm", "शतरंज का रूक, 60 mm ऊँचा", "قلعة شطرنج بارتفاع 60 mm", "Benteng catur, tinggi 60 mm"] {
            XCTAssertEqual(PartPlan.Figure.named(in: RequestReader.normalized(words)), .rook, words)
        }
        for words in ["Halter für Raketen", "rocket keyring", "Turm", "Box 80 x 50 x 30 mm", "Schlüsselanhänger Leuchtturm", "pen holder"] {
            XCTAssertNil(PartPlan.Figure.named(in: words), words)
        }
    }

    func testFigureSizesFromTheRequest() throws {
        func height(_ p: PartPlan?) -> Double { (p?.rings.map(\.height).reduce(0, +) ?? -1).rounded() }
        XCTAssertEqual(height(.figure(.rook, request: "Schachturm")), 60)
        XCTAssertEqual(height(.figure(.rook, request: "Schachturm, 45 mm hoch")), 45)
        XCTAssertEqual(PartPlan.figure(.candlestick, request: "Kerzenständer für 22 mm Kerzen")?.inner, 22)
        let wide = try XCTUnwrap(PartPlan.figure(.rook, request: "rook, 30 mm diameter"))
        XCTAssertEqual(wide.rings.map { max($0.bottom, $0.top) }.max() ?? 0, 30, accuracy: 0.01)
        XCTAssertNil(PartPlan.figure(.trophy, request: "trophy 120 high, 60 wide"))
    }

    func testSizesComeOutAsAsked() throws {
        var p = PartPlan(kind: .box)
        p.width = 80; p.depth = 50; p.height = 30; p.wall = 2
        let box = try XCTUnwrap(CheckedPart(p.design()))
        XCTAssertEqual(box.main.size.x, 80, accuracy: 0.01)
        XCTAssertEqual(box.main.size.y, 50, accuracy: 0.01)
        XCTAssertEqual(box.main.size.z, 30, accuracy: 0.01)
        var t = PartPlan(kind: .turned)
        t.height = 60; t.rings = [.init(bottom: 30, top: 30, height: 10), .init(bottom: 20, top: 15, height: 100), .init(bottom: 26, top: 26, height: 10)]
        XCTAssertEqual(try XCTUnwrap(CheckedPart(t.design())).main.size.z, 60, accuracy: 0.05)
    }

    /// Nothing that floats: a custom part prints as one piece.
    func testLooseShapesAreJoined() throws {
        let layers = [PartLayer(place: .leftAndRight, width: 10, depth: 10, height: 30), PartLayer(width: 60, depth: 30, height: 20), PartLayer(round: true, width: 20, depth: 20, height: 15)]
        var p = PartPlan(kind: .custom)
        p.pieces = PartLayer.pieces(layers, total: 80, opening: 0)
        let part = try XCTUnwrap(CheckedPart(p.design()))
        XCTAssertEqual(part.bodies.count, 1)
        XCTAssertEqual(part.main.size.z, 80, accuracy: 0.5)
        XCTAssertEqual(ModelBuilder().build(part.design).bodies.first?.shape.solids().count, 1)
    }
}
