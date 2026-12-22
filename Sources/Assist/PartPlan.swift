import Foundation
import simd

/// What the design assistant wants to build: the kind of part and its sizes in millimetres.
/// The language model only fills this in. Everything that has to be right (clamping, geometry, screw clearances)
/// is ordinary code below and in PartPlan+Build.swift, and the result is ordinary timeline steps.
struct PartPlan: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case box, plate, round, pot, tag, bracket, hook, stand, holder, comb, gear, wedge, table, turned, letters, custom
    }

    /// A basic shape of a `custom` part. x, y: its middle; z: its underside.
    struct Piece: Codable, Equatable, Sendable {
        var round = false
        var cut = false
        var x = 0.0, y = 0.0, z = 0.0
        var width = 10.0, depth = 10.0, height = 10.0
    }

    /// One ring of a `turned` part, from the ground up.
    struct Ring: Codable, Equatable, Sendable {
        var bottom = 20.0, top = 20.0, height = 10.0
    }

    var kind: Kind
    /// Short name in the person's own words ("Schraubenbox"); names the body.
    var name = ""
    /// Left to right; the outer diameter of round parts, the top diameter of a pot.
    var width = 0.0
    /// Front to back; the bottom diameter of a pot, the shelf leg of a bracket.
    var depth = 0.0
    /// Bottom to top; the thickness of a plate, the wall leg of a bracket.
    var height = 0.0
    /// Wall or material thickness; the space between the openings of a holder.
    var wall = 0.0
    /// Rounding of upright corners.
    var radius = 0.0
    /// Bore of a round part or gear, opening of a hook, stand, holder or comb.
    var inner = 0.0
    /// Compartments, openings, slots or teeth.
    var count = 0
    /// Screw or drain holes (per leg for a bracket).
    var holes = 0
    var holeDiameter = 0.0
    /// Lean of a stand's back in degrees from the table.
    var angle = 0.0
    var text = ""
    /// Lid of a box, saucer of a pot, gussets of a bracket.
    var extra = false
    var pieces: [Piece] = []
    var rings: [Ring] = []
    /// A `turned` part with a well-known outline and its extras (battlements, fins).
    var figure: Figure?

    init(kind: Kind) { self.kind = kind }

    /// The numbers a person could have asked for (to check the model against the request).
    var sizes: [Double] {
        var all = [width, depth, height, wall, radius, inner, holeDiameter, angle, Double(count), Double(holes)]
        for p in pieces { all += [p.width, p.depth, p.height] }
        for r in rings { all += [r.bottom, r.top, r.height] }
        if kind == .turned { all.append(rings.reduce(0) { $0 + $1.height }) }
        if kind == .custom { all += knobs.map { $0.get(self) } }
        return all
    }

    mutating func mapSizes(_ f: (Double) -> Double) {
        width = f(width); depth = f(depth); height = f(height); wall = f(wall)
        radius = f(radius); inner = f(inner); holeDiameter = f(holeDiameter)
    }

    // MARK: - Repair

    /// Fills gaps with everyday sizes and forces everything into a range that can be built and printed.
    func repaired() -> PartPlan {
        var p = self
        func fix(_ v: inout Double, _ fallback: Double, _ lo: Double, _ hi: Double) {
            if !v.isFinite || v <= 0 { v = fallback }
            v = min(max(v, lo), max(lo, hi))
            v = (v * 100).rounded() / 100
        }
        for size in [\PartPlan.width, \.depth, \.height, \.wall, \.radius, \.inner, \.holeDiameter, \.angle] where !p[keyPath: size].isFinite { p[keyPath: size] = 0 }
        p.name = PartPlan.clean(p.name, limit: 28)
        p.text = PartPlan.clean(p.text, limit: 24)
        p.count = max(p.count, 0)
        p.holes = min(max(p.holes, 0), 24)
        let screw = 4.5   // clearance hole for M4

        switch kind {
        case .box:
            fix(&p.width, 80, 8, 600); fix(&p.depth, 50, 8, 600); fix(&p.height, 30, 4, 600)
            fix(&p.wall, 2, 0.8, min(p.width, p.depth) * 0.3)
            p.wall = min(p.wall, p.height * 0.45)
            p.radius = min(max(p.radius, 0), min(p.width, p.depth) * 0.45)
            p.count = min(max(p.count, 1), 12)
            fix(&p.holeDiameter, screw, 1, min(p.width, p.depth) * 0.3)
        case .plate:
            fix(&p.width, 80, 4, 600); fix(&p.depth, 50, 4, 600); fix(&p.height, 4, 0.8, 100)
            p.radius = min(max(p.radius, 0), min(p.width, p.depth) * 0.49)
            fix(&p.holeDiameter, screw, 1, min(p.width, p.depth) * 0.6)
        case .round:
            fix(&p.width, 30, 3, 600); fix(&p.height, 10, 0.8, 600)
            p.inner = max(p.inner, 0)
            // Inner bigger than outer: they were swapped.
            if p.inner > p.width { swap(&p.inner, &p.width); p.width = min(p.width, 600) }
            if p.inner > 0 { p.inner = min(max(p.inner, 1), p.width - max(1.6, p.width * 0.01)) }
        case .pot:
            fix(&p.width, 90, 10, 500); fix(&p.height, 80, 8, 500)
            fix(&p.depth, p.width * 0.75, 8, p.width * 1.6)
            fix(&p.wall, 2.4, 0.8, min(p.width, p.depth) * 0.25)
            p.holes = min(p.holes, 9)
            fix(&p.holeDiameter, 6, 2, p.depth * 0.18)
        case .tag:
            fix(&p.width, 60, 10, 400); fix(&p.depth, 20, 6, 300); fix(&p.height, 3, 1, 20)
            p.radius = p.radius <= 0 ? p.depth * 0.3 : min(p.radius, p.depth * 0.49)
            p.holes = min(p.holes, 1)
            fix(&p.holeDiameter, 5, 2, p.depth * 0.45)
        case .bracket:
            fix(&p.depth, 50, 15, 400); fix(&p.height, p.depth, 15, 400); fix(&p.width, 30, 8, 400)
            fix(&p.wall, 5, 2, min(p.depth, p.height) * 0.3)
            p.holes = min(p.holes, 4)
            fix(&p.holeDiameter, screw, 1.5, p.width * 0.5)
        case .hook:
            fix(&p.inner, 24, 4, 200); fix(&p.width, 20, 6, 200); fix(&p.wall, 5, 2.4, 20)
            fix(&p.height, 70, p.inner * 0.6 + p.wall * 3 + (p.holes > 0 ? 26 : 8), 500)
            p.holes = min(p.holes, 4)
            fix(&p.holeDiameter, screw, 1.5, p.width * 0.5)
        case .stand:
            fix(&p.width, 70, 20, 300); fix(&p.inner, 12, 4, 40); fix(&p.height, 80, 40, 220)
            if !(40...85).contains(p.angle) { p.angle = 65 }
        case .holder:
            p.count = min(max(p.count == 0 ? 6 : p.count, 1), 48)
            fix(&p.inner, 10, 2, 120); fix(&p.wall, 4, 1.6, 40); fix(&p.height, 40, 8, 200)
        case .comb:
            p.count = min(max(p.count == 0 ? 3 : p.count, 1), 16)
            fix(&p.inner, 6, 2, 30); fix(&p.depth, 12, 6, 100)
        case .gear:
            p.count = min(max(p.count == 0 ? 20 : p.count, 8), 60)
            fix(&p.width, 50, 10, 300); fix(&p.height, 6, 1.5, 80)
            p.inner = p.inner <= 0 ? 0 : min(max(p.inner, 1), p.width * 0.6)
        case .wedge:
            fix(&p.width, 40, 6, 300); fix(&p.depth, 100, 10, 400); fix(&p.height, 25, 3, 300)
        case .table:
            fix(&p.width, 100, 10, 500); fix(&p.depth, p.width * 0.65, 10, 500); fix(&p.height, 60, 8, 500)
            fix(&p.wall, 4, 1.6, p.height * 0.4)
            fix(&p.inner, max(min(p.width, p.depth) * 0.1, 4), 2, min(p.width, p.depth) * 0.35)
            p.radius = min(max(p.radius, 0), p.height * 3)   // height of a back rest, 0 = none
        case .turned:
            p.rings = p.rings.prefix(24).filter { $0.height > 0 && ($0.bottom > 0 || $0.top > 0) }.map { r in
                func width(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 400) : 20 }
                return Ring(bottom: width(r.bottom), top: width(r.top), height: min(max(r.height, p.figure == nil ? 0.8 : 0.02), 400))
            }
            if p.rings.isEmpty { p.rings = [Ring(bottom: 30, top: 30, height: 5), Ring(bottom: 20, top: 16, height: 30)] }
            p.rings[0].bottom = max(p.rings[0].bottom, 5)
            // It has to stand: the foot is at least a third as wide as the widest place.
            let widest = p.rings.map { max($0.bottom, $0.top) }.max() ?? 20
            p.rings[0].bottom = max(p.rings[0].bottom, widest / 3)
            let total = p.rings.map(\.height).reduce(0, +)
            if p.height > 0 { for i in p.rings.indices { p.rings[i].height *= min(max(p.height, 3), 500) / total } }
            p.height = 0
            let upper = p.rings.last?.top ?? 0
            p.inner = p.inner <= 0 || upper < 6 ? 0 : min(p.inner, upper - 2.4)
        case .letters:
            fix(&p.height, 40, 6, 300); fix(&p.wall, 6, 1, 60)
            if p.text.isEmpty { p.text = p.name.isEmpty ? "A" : p.name }
        case .custom:
            p.pieces = PartPlan.repaired(pieces)
        }
        return p
    }

    /// Basic shapes: sane sizes, standing on the ground, and every added one touching the rest.
    private static func repaired(_ list: [Piece]) -> [Piece] {
        var out: [Piece] = []
        for var q in list.prefix(12) {
            func size(_ v: Double) -> Double { v.isFinite && v > 0 ? min(max(v, 0.8), 400) : 10 }
            func place(_ v: Double) -> Double { v.isFinite ? min(max(v, -400), 400) : 0 }
            q.width = size(q.width); q.height = size(q.height)
            q.depth = q.round ? q.width : size(q.depth)
            q.x = place(q.x); q.y = place(q.y); q.z = place(q.z)
            out.append(q)
        }
        guard let base = out.firstIndex(where: { !$0.cut }) else { return [] }
        out.insert(out.remove(at: base), at: 0)
        // Close gaps: a piece that floats next to the others moves until it sinks in a little, so they print as one.
        var solid = [out[0]]
        for i in out.indices.dropFirst() where !out[i].cut {
            if !solid.contains(where: { touches($0, out[i]) }) {
                let near = solid.min { gap($0, out[i]) < gap($1, out[i]) }!
                out[i] = moved(out[i], to: near)
            }
            solid.append(out[i])
        }
        let ground = solid.map(\.z).min() ?? 0
        let x0 = solid.map { $0.x - $0.width / 2 }.min()!, x1 = solid.map { $0.x + $0.width / 2 }.max()!
        let y0 = solid.map { $0.y - $0.depth / 2 }.min()!, y1 = solid.map { $0.y + $0.depth / 2 }.max()!
        for i in out.indices { out[i].z -= ground; out[i].x -= (x0 + x1) / 2; out[i].y -= (y0 + y1) / 2 }
        return out
    }

    private static func distances(_ a: Piece, _ b: Piece) -> Vec3 {
        Vec3(abs(a.x - b.x) - (a.width + b.width) / 2, abs(a.y - b.y) - (a.depth + b.depth) / 2,
             abs((a.z + a.height / 2) - (b.z + b.height / 2)) - (a.height + b.height) / 2)
    }
    private static func gap(_ a: Piece, _ b: Piece) -> Double { let d = distances(a, b); return max(d.x, d.y, d.z) }
    /// Sharing at least a face; just meeting at an edge or corner doesn't hold.
    private static func touches(_ a: Piece, _ b: Piece) -> Bool {
        let d = distances(a, b)
        return max(d.x, d.y, d.z) <= 0.001 && [d.x, d.y, d.z].filter { $0 > -0.2 }.count <= 1
    }
    private static func moved(_ q: Piece, to near: Piece) -> Piece {
        var p = q
        let d = distances(near, q), sink = 0.4
        if d.x > -0.2 { p.x += (near.x > q.x ? 1 : -1) * (d.x + sink) }
        if d.y > -0.2 { p.y += (near.y > q.y ? 1 : -1) * (d.y + sink) }
        if d.z > -0.001 { p.z += (near.z + near.height / 2 > q.z + q.height / 2 ? 1 : -1) * d.z }
        return p
    }

    static func clean(_ s: String, limit: Int) -> String {
        let flat = s.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”„«».:")))
        return flat.count <= limit ? flat : String(flat.prefix(limit)).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Parts made of layers

/// A `custom` part described the way people do: from the ground up, layer on layer ("four legs, a top, a back").
/// Coordinates are worked out here; a small language model gets them wrong.
struct PartLayer: Equatable, Sendable {
    enum Place: String, CaseIterable, Sendable {
        case middle, leftAndRight, backEdge
    }
    var round = false
    var place = Place.middle
    var width = 10.0, depth = 10.0, height = 10.0

    /// `total`: the wished overall height; the highest layer gives or takes the difference.
    static func pieces(_ layers: [PartLayer], total: Double, opening: Double) -> [PartPlan.Piece] {
        var list = layers.prefix(8).map { l -> PartLayer in
            var l = l
            func size(_ v: Double) -> Double { v.isFinite && v > 0 ? min(max(v, 1), 400) : 10 }
            l.width = size(l.width); l.depth = l.round ? l.width : size(l.depth); l.height = size(l.height)
            return l
        }
        guard !list.isEmpty else { return [] }
        let sum = list.map(\.height).reduce(0, +)
        if total > 0, total.isFinite, let i = list.indices.max(by: { list[$0].height < list[$1].height }) {
            let wanted = list[i].height + total - sum
            if wanted >= 1.5 { list[i].height = wanted } else { for k in list.indices { list[k].height *= total / sum } }
        }
        var out: [PartPlan.Piece] = [], z = 0.0
        for (i, l) in list.enumerated() {
            // Groups stand under (or on) the nearest single layer and stay inside its outline.
            let single = list[i...].dropFirst().first { $0.place == .middle } ?? list[..<i].last { $0.place == .middle }
            let areaW = single?.width ?? max(l.width * 4, 40), areaD = single?.depth ?? max(l.depth * 4, 40)
            var w = l.width, d = l.depth
            if l.place != .middle { w = min(w, areaW * 0.4) }
            if l.place == .leftAndRight { d = min(d, areaD) }
            if l.round { w = min(w, d); d = w }
            let x = (areaW - w) / 2
            let spots: [Vec2] = switch l.place {
            case .middle: [.zero]
            case .leftAndRight: [Vec2(-x, 0), Vec2(x, 0)]
            case .backEdge: [Vec2(0, (areaD - min(l.depth, areaD)) / 2)]
            }
            if l.place == .backEdge { w = min(l.width, areaW); d = min(l.depth, areaD) }
            for c in spots { out.append(.init(round: l.round, x: c.x, y: c.y, z: z, width: w, depth: d, height: l.height)) }
            z += l.height
        }
        // A round opening from the top, leaving a floor.
        if opening > 1, let top = list.last(where: { $0.place == .middle }) {
            let wide = min(opening, min(top.width, top.depth) - 2)
            if wide >= 2 { out.append(.init(round: true, cut: true, z: max(z - top.height * 0.7, 1.5), width: wide, depth: wide, height: z)) }
        }
        return out
    }
}

// MARK: - Changing a part

/// One thing that changes ("height, increase by, 10"). The model names it, the arithmetic happens here.
struct PartChange: Equatable, Sendable {
    enum How: String, CaseIterable, Sendable { case setTo, increaseBy, decreaseBy, multiplyBy }
    var field: String
    var how: How
    var amount: Double
}

extension PartPlan {
    /// A size the assistant can change, under the same name it was asked for.
    struct Knob {
        let name: String
        let note: String
        let get: (PartPlan) -> Double
        let set: (inout PartPlan, Double) -> Void

        init(_ name: String, _ path: WritableKeyPath<PartPlan, Double>, _ note: String = "") {
            self.init(name: name, note: note, get: { $0[keyPath: path] }, set: { $0[keyPath: path] = $1 })
        }
        init(count name: String, _ path: WritableKeyPath<PartPlan, Int>, _ note: String = "") {
            self.init(name: name, note: note, get: { Double($0[keyPath: path]) }, set: { $0[keyPath: path] = Int(min(max($1, 0), 1000).rounded()) })
        }
        init(yes name: String, _ path: WritableKeyPath<PartPlan, Bool>) {
            self.init(name: name, note: "1 = yes, 0 = no", get: { $0[keyPath: path] ? 1 : 0 }, set: { $0[keyPath: path] = $1 > 0.5 })
        }
        init(name: String, note: String, get: @escaping (PartPlan) -> Double, set: @escaping (inout PartPlan, Double) -> Void) {
            self.name = name; self.note = note; self.get = get; self.set = set
        }
    }

    var knobs: [Knob] {
        let hole = Knob("holeDiameter", \.holeDiameter)
        switch kind {
        case .box: return [Knob("width", \.width), Knob("depth", \.depth), Knob("height", \.height), Knob("wallThickness", \.wall), Knob("cornerRadius", \.radius),
                           Knob(count: "compartments", \.count), Knob(yes: "lid", \.extra), Knob(count: "floorHoles", \.holes), hole]
        case .plate: return [Knob("width", \.width), Knob("depth", \.depth), Knob("thickness", \.height), Knob("cornerRadius", \.radius), Knob(count: "holeCount", \.holes), hole]
        case .round: return [Knob("outerDiameter", \.width), Knob("innerDiameter", \.inner, "0 = solid"), Knob("height", \.height, "also its length")]
        case .pot: return [Knob("topDiameter", \.width), Knob("bottomDiameter", \.depth), Knob("height", \.height), Knob("wallThickness", \.wall),
                           Knob(count: "drainHoles", \.holes), Knob(yes: "saucer", \.extra)]
        case .tag: return [Knob("width", \.width), Knob("depth", \.depth), Knob("thickness", \.height), Knob(count: "ringHole", \.holes, "1 = yes, 0 = no")]
        case .bracket: return [Knob("shelfLeg", \.depth), Knob("wallLeg", \.height), Knob("width", \.width), Knob("thickness", \.wall),
                               Knob(count: "holesPerLeg", \.holes), hole, Knob(yes: "ribs", \.extra)]
        case .hook: return [Knob("opening", \.inner, "inside of the hook"), Knob("width", \.width), Knob("plateHeight", \.height), Knob("thickness", \.wall),
                            Knob(count: "screwHoles", \.holes), hole]
        case .stand: return [Knob("width", \.width), Knob("backLength", \.height, "height of the back"), Knob("deviceThickness", \.inner), Knob("angle", \.angle, "degrees, smaller = flatter")]
        case .holder: return [Knob(count: "count", \.count), Knob("holeDiameter", \.inner), Knob("height", \.height), Knob("spacing", \.wall)]
        case .comb: return [Knob(count: "cables", \.count), Knob("cableDiameter", \.inner), Knob("depth", \.depth)]
        case .gear: return [Knob(count: "teeth", \.count), Knob("outerDiameter", \.width), Knob("thickness", \.height), Knob("shaftDiameter", \.inner)]
        case .wedge: return [Knob("length", \.depth), Knob("width", \.width), Knob("height", \.height)]
        case .table: return [Knob("width", \.width), Knob("depth", \.depth), Knob("height", \.height), Knob("topThickness", \.wall), Knob("legThickness", \.inner),
                             Knob("backRest", \.radius, "height of the back rest, 0 = none")]
        case .letters: return [Knob("letterHeight", \.height), Knob("thickness", \.wall)]
        case .turned:
            func total(_ p: PartPlan) -> Double { p.rings.map(\.height).reduce(0, +) }
            func widest(_ p: PartPlan) -> Double { p.rings.map { max($0.bottom, $0.top) }.max() ?? 0 }
            return [Knob(name: "height", note: "", get: total, set: { p, v in
                let old = total(p)
                guard old > 0, v > 0 else { return }
                for i in p.rings.indices { p.rings[i].height *= v / old }
            }), Knob(name: "diameter", note: "at the widest place", get: widest, set: { p, v in
                let old = widest(p)
                guard old > 0, v > 0 else { return }
                for i in p.rings.indices { p.rings[i].bottom *= v / old; p.rings[i].top *= v / old }
            }), Knob("opening", \.inner, "round opening at the top, 0 = none")]
        case .custom:
            func span(_ name: String, _ at: WritableKeyPath<Piece, Double>, _ size: WritableKeyPath<Piece, Double>, centred: Bool) -> Knob {
                func total(_ p: PartPlan) -> Double {
                    let solid = p.pieces.filter { !$0.cut }
                    let lo = solid.map { $0[keyPath: at] - (centred ? $0[keyPath: size] / 2 : 0) }.min() ?? 0
                    let hi = solid.map { $0[keyPath: at] + $0[keyPath: size] * (centred ? 0.5 : 1) }.max() ?? 0
                    return ((hi - lo) * 100).rounded() / 100
                }
                return Knob(name: name, note: "", get: total, set: { p, v in
                    let old = total(p)
                    guard old > 0, v > 0 else { return }
                    for i in p.pieces.indices {
                        p.pieces[i][keyPath: at] *= v / old
                        if !(p.pieces[i].round && centred) { p.pieces[i][keyPath: size] *= v / old }
                    }
                })
            }
            return [span("width", \.x, \.width, centred: true), span("depth", \.y, \.depth, centred: true), span("height", \.z, \.height, centred: false)]
        }
    }

    /// Whether the part carries lettering that can be changed.
    var hasText: Bool { kind == .tag || kind == .plate || kind == .letters }

    func applying(_ changes: [PartChange]) -> PartPlan {
        var p = self
        for c in changes.prefix(6) {
            guard c.amount.isFinite, let knob = knobs.first(where: { $0.name == c.field }) else { continue }
            let old = knob.get(p)
            switch c.how {
            case .setTo: knob.set(&p, c.amount)
            case .increaseBy: knob.set(&p, old + c.amount)
            case .decreaseBy: knob.set(&p, max(old - c.amount, 0))
            case .multiplyBy: if c.amount > 0 { knob.set(&p, old * c.amount) }
            }
        }
        return p
    }
}

// MARK: - Reading sizes out of a request

/// Small language models are good at "what" and shaky at arithmetic. So units are converted before the model sees the
/// request, and afterwards its answer is checked against the numbers that were really asked for.
enum RequestReader {
    /// Turns digits of any script into 0–9 and every length into millimetres: `7 cm` → `70 mm`, `2"` → `50.8 mm`.
    static func normalized(_ request: String) -> String {
        var s = String(request.map { c -> Character in
            if let v = c.wholeNumberValue, v < 10, !c.isASCII { return Character(String(v)) }
            return c == "٫" ? "." : c == "×" || c == "✕" ? "x" : c
        })
        // A unit at the end of a chain counts for the whole chain: 12 x 8 x 3 cm.
        let number = #"\d+(?:[.,]\d+)?"#
        let units: [(String, Double)] = [
            (#"(?:cm|centimet(?:er|re)s?|zentimetern?|centim[eè]tres?|centimetri|cent[ií]metros?|センチ(?:メートル)?|厘米|公分|센티미터|센티|सेमी|سم)"#, 10),
            (#"(?:inch(?:es)?|zoll|pouces?|pollici|pulgadas?|polegadas?|インチ|英寸|英吋|인치|इंच|بوصة|″|”|\")"#, 25.4),
            (#"(?:mm|millimet(?:er|re)s?|millimetern?|ミリ(?:メートル)?|毫米|公釐|밀리미터|밀리|मिमी|मिलीमीटर|مم)"#, 1),
        ]
        for (unit, factor) in units {
            let pattern = "((?:\(number)\\s*(?:x|\\*|by|mal|auf|par|per|por|op|na)\\s*)*\(number))\\s*\(unit)(?![\\p{L}])"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
                guard let whole = Range(m.range, in: s), let chain = Range(m.range(at: 1), in: s) else { continue }
                let converted = replaceNumbers(String(s[chain])) { $0 * factor }
                s.replaceSubrange(whole, with: converted + " mm")
            }
        }
        return s
    }

    private static func replaceNumbers(_ s: String, _ f: (Double) -> Double) -> String {
        guard let re = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)?"#) else { return s }
        var out = s
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let r = Range(m.range, in: out), let v = Double(out[r].replacingOccurrences(of: ",", with: ".")) else { continue }
            out.replaceSubrange(r, with: plain(f(v)))
        }
        return out
    }

    static func plain(_ v: Double) -> String {
        let r = (v * 100).rounded() / 100
        return r == r.rounded() ? String(Int(r)) : String(r)
    }

    /// Every number in a normalised request, except screw names (M4), which stand for a clearance hole.
    static func numbers(in request: String) -> [Double] {
        guard let re = try? NSRegularExpression(pattern: #"(?<![\p{L}\d.,])\d+(?:[.,]\d+)?"#) else { return [] }
        return re.matches(in: request, range: NSRange(request.startIndex..., in: request)).compactMap {
            Range($0.range, in: request).flatMap { Double(request[$0].replacingOccurrences(of: ",", with: ".")) }
        }
    }

    /// "M4" → 4.5 mm: the hole a metric screw passes through.
    static func screwHole(in request: String) -> Double? {
        guard let re = try? NSRegularExpression(pattern: #"(?<![\p{L}\d])[Mm](\d+(?:[.,]5)?)(?![\p{L}\d])"#),
              let m = re.firstMatch(in: request, range: NSRange(request.startIndex..., in: request)),
              let r = Range(m.range(at: 1), in: request), let d = Double(request[r].replacingOccurrences(of: ",", with: ".")),
              (2...20).contains(d) else { return nil }
        return ((d + (d <= 3 ? 0.4 : d <= 5 ? 0.5 : d <= 8 ? 0.6 : 1)) * 10).rounded() / 10
    }

    /// "80 x 50 x 30": the sizes of a chain, in order. Only a request with exactly one chain is clear enough.
    static func chain(in request: String) -> [Double] {
        let number = #"\d+(?:[.,]\d+)?"#
        guard let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\d.,])\(number)(?:\\s*(?:mm)?\\s*(?:x|\\*|by|mal|par|per|por|op|na)\\s*\(number)){1,2}(?![\\d])", options: [.caseInsensitive]) else { return [] }
        let hits = re.matches(in: request, range: NSRange(request.startIndex..., in: request))
        guard hits.count == 1, let r = Range(hits[0].range, in: request) else { return [] }
        return numbers(in: String(request[r]).replacingOccurrences(of: "x", with: " ", options: .caseInsensitive))
    }

    /// What the request says beyond doubt wins over the model: a chain of sizes, and slips of the decimal point
    /// (a size that nobody asked for, while ten times more or less was asked for).
    static func corrected(_ plan: PartPlan, request: String) -> PartPlan {
        let asked = Set(numbers(in: request))
        var p = plan
        let sizes = chain(in: request)
        if sizes.count >= 2 {
            switch p.kind {
            case .box, .plate, .tag:
                p.width = sizes[0]; p.depth = sizes[1]
                if sizes.count > 2 { p.height = sizes[2] }
            case .bracket:
                p.depth = sizes[0]; p.height = sizes[1]
                if sizes.count > 2 { p.width = sizes[2] }
            default: break
            }
        }
        p.mapSizes { v in
            guard v > 0, !asked.contains(v) else { return v }
            for f in [0.1, 10, 0.01, 100] {
                if let hit = asked.first(where: { abs($0 - v * f) < 1e-6 }), !plan.sizes.contains(hit) { return hit }
            }
            return v
        }
        // Usual sizes for what the request leaves open, where the model tends to guess oddly.
        func open(_ v: Double) -> Bool { !asked.contains(v) }
        switch p.kind {
        case .stand:
            let large = request.range(of: "tablet|ipad|tableta|book|buch|livre|libro|livro|boek|kitap|książk|タブレット|本|平板|书|書|태블릿|책|टैबलेट|किताब|تابلت|كتاب|buku",
                                      options: [.regularExpression, .caseInsensitive]) != nil
            if open(p.width) { p.width = large ? 140 : 75 }
            if open(p.height) { p.height = large ? 130 : 85 }
        case .tag:
            if open(p.width), !(45...120).contains(p.width) { p.width = max(55, Double(p.text.count) * 7 + 22) }
            if open(p.depth), !(14...50).contains(p.depth) { p.depth = 20 }
        default: break
        }
        if let hole = screwHole(in: request) {
            switch p.kind {
            case .box, .plate, .bracket, .hook: p.holeDiameter = hole
            case .round, .gear: if p.inner == 0 || Set([hole - 0.5, hole.rounded(.down)]).contains(p.inner) { p.inner = hole }
            default: break
            }
        }
        return p
    }

    /// Drops changes the request can't have meant: new lettering without any number changes no size, and with numbers in
    /// the request a size may only change by one of them (switches like a lid, and factors, have no number of their own).
    static func believable(_ changes: [PartChange], request: String, onlyText: Bool) -> [PartChange] {
        let asked = numbers(in: request)
        if asked.isEmpty { return onlyText ? [] : changes }
        return changes.filter { c in
            c.how == .multiplyBy || (c.how == .setTo && (c.amount == 0 || c.amount == 1)) || asked.contains { abs($0 - c.amount) < 0.051 }
        }
    }

    /// Lengths that were asked for but appear nowhere in the plan (worth one more try).
    static func missing(_ plan: PartPlan, request: String) -> [Double] {
        let have = plan.sizes
        return numbers(in: request).filter { n in n > 0 && !have.contains { abs($0 - n) < 0.051 } && !plan.text.contains(plain(n)) }
    }
}
