import Foundation
import simd

/// Turns a plan into timeline steps. Same rules as the templates: real sketches with dimensions, printable without
/// supports where possible, sharp edges on the bed, every step can be tapped and changed.
extension PartPlan {
    /// The steps of the (repaired) part, standing on the ground around the origin.
    func design() -> Design {
        let p = repaired()
        var b = StepBuilder()
        switch p.kind {
        case .box: b.box(p)
        case .plate: b.plate(p)
        case .round: b.round(p)
        case .pot: b.pot(p)
        case .tag: b.tag(p)
        case .bracket: b.bracket(p)
        case .hook: b.hook(p)
        case .stand: b.stand(p)
        case .holder: b.holder(p)
        case .comb: b.comb(p)
        case .gear: b.gear(p)
        case .wedge: b.wedge(p)
        case .table: b.table(p)
        case .turned: b.turned(p)
        case .letters: b.letters(p)
        case .custom: b.custom(p)
        }
        if !p.name.isEmpty, let main = b.main {
            var style = b.design.style(main)
            style.name = p.name
            b.design.bodyStyles[main] = style
        }
        return b.design
    }
}

/// Writes ordinary features; the names count up like in the editor.
private struct StepBuilder {
    var design = Design()
    /// The first body, the one the part is about.
    var main: String?

    @discardableResult
    mutating func add(_ operation: Operation) -> UUID {
        var f = Feature(name: "", operation: operation)
        f.name = design.nextName(for: f.kind)
        design.features.append(f)
        return f.id
    }

    @discardableResult
    mutating func sketch(_ plane: PlaneRef, _ draw: (inout Sketch) -> Void) -> UUID {
        var sk = Sketch()
        draw(&sk)
        return add(.sketch(SketchFeature(plane: plane, sketch: sk)))
    }

    mutating func extrude(_ sketch: UUID, seed: Vec2, _ distance: Double, symmetric: Bool = false, mode: BodyMode = .newBody, target: String? = nil) -> String {
        let id = add(.extrude(ExtrudeFeature(sketch: sketch, regionSeeds: [seed], distance: distance, symmetric: symmetric, mode: mode, target: target)))
        if main == nil { main = id.uuidString }
        return id.uuidString
    }

    /// A rectangle with its width and height as dimensions.
    static func rectangle(_ sk: inout Sketch, _ c: Vec2, _ w: Double, _ h: Double) {
        let (_, l) = Templates.polygon(&sk, [c + Vec2(-w / 2, -h / 2), c + Vec2(w / 2, -h / 2), c + Vec2(w / 2, h / 2), c + Vec2(-w / 2, h / 2)])
        sk.addConstraint(.horizontal, [l[0]]); sk.addConstraint(.horizontal, [l[2]])
        sk.addConstraint(.vertical, [l[1]]); sk.addConstraint(.vertical, [l[3]])
        sk.addConstraint(.length, [l[0]], value: w); sk.addConstraint(.length, [l[1]], value: h)
    }

    static func circle(_ sk: inout Sketch, _ c: Vec2, _ diameter: Double) {
        let id = sk.addCircle(center: c == .zero ? Sketch.originID : sk.addPoint(c), radius: diameter / 2)
        sk.addConstraint(.diameter, [id], value: diameter)
    }

    /// An outline of upright and level lines, all sizes given.
    static func steps(_ sk: inout Sketch, _ points: [Vec2]) {
        let (_, l) = Templates.polygon(&sk, points)
        for (i, line) in l.enumerated() {
            let d = points[(i + 1) % points.count] - points[i]
            if abs(d.y) < 1e-9 { sk.addConstraint(.horizontal, [line]) } else if abs(d.x) < 1e-9 { sk.addConstraint(.vertical, [line]) }
        }
    }

    /// Rounds the four upright corners of a block standing on `z`.
    mutating func roundCorners(_ body: String, _ c: Vec2, _ w: Double, _ d: Double, _ z: Double, _ h: Double, _ r: Double) {
        guard r >= 0.3 else { return }
        let edges = [(1.0, 1.0), (-1, 1), (-1, -1), (1, -1)].map { sx, sy in
            let x = c.x + sx * w / 2, y = c.y + sy * d / 2
            return Templates.edge(body, Vec3(x, y, z), Vec3(x, y, z + h), Vec3(sx, 0, 0), Vec3(0, sy, 0))
        }
        add(.fillet(EdgeFeature(edges: edges, value: r)))
    }

    /// A soft top edge. With rounded corners one side is enough: the round follows the whole outline.
    mutating func softTop(_ body: String, _ w: Double, _ d: Double, _ z: Double, corner r: Double, _ value: Double) {
        guard value >= 0.3 else { return }
        let up = Vec3(0, 0, 1)
        var edges = [Templates.edge(body, Vec3(-w / 2 + r, -d / 2, z), Vec3(w / 2 - r, -d / 2, z), up, Vec3(0, -1, 0))]
        if r < 0.3 {
            edges.append(Templates.edge(body, Vec3(-w / 2, d / 2, z), Vec3(w / 2, d / 2, z), up, Vec3(0, 1, 0)))
            edges.append(Templates.edge(body, Vec3(-w / 2, -d / 2, z), Vec3(-w / 2, d / 2, z), up, Vec3(-1, 0, 0)))
            edges.append(Templates.edge(body, Vec3(w / 2, -d / 2, z), Vec3(w / 2, d / 2, z), up, Vec3(1, 0, 0)))
        }
        add(.fillet(EdgeFeature(edges: edges, value: value)))
    }

    static func area(_ w: Double, _ d: Double, _ r: Double) -> Double { w * d - (4 - .pi) * r * r }

    static func top(_ body: String, _ z: Double, _ area: Double, at c: Vec2 = .zero) -> FaceRef {
        FaceRef(body: body, kind: 0, centroid: Vec3(c.x, c.y, z), normal: Vec3(0, 0, 1), area: area)
    }

    /// Spreads `n` holes: one in the middle, two along the longer side, four in the corners, more in even rows.
    static func spread(_ n: Int, _ w: Double, _ d: Double, inset: Double) -> [Vec2] {
        let x = max(w / 2 - inset, 0), y = max(d / 2 - inset, 0)
        switch n {
        case ...0: return []
        case 1: return [.zero]
        case 2: return w >= d ? [Vec2(-x, 0), Vec2(x, 0)] : [Vec2(0, -y), Vec2(0, y)]
        case 4: return [Vec2(-x, -y), Vec2(x, -y), Vec2(x, y), Vec2(-x, y)]
        default:
            // The most even grid: rows × columns that fit the shape of the area.
            var best = (rows: 1, cols: n, waste: Double.infinity)
            for rows in 1...n {
                let cols = Int((Double(n) / Double(rows)).rounded(.up))
                let dx = w / Double(cols), dy = d / Double(rows)
                let waste = abs(log(dx / dy)) + Double(rows * cols - n) * 0.6
                if waste < best.waste { best = (rows, cols, waste) }
            }
            var out: [Vec2] = []
            for r in 0..<best.rows {
                let left = n - out.count, inRow = min(best.cols, left)
                guard inRow > 0 else { break }
                let v = -d / 2 + d * (Double(r) + 0.5) / Double(best.rows)
                for c in 0..<inRow { out.append(Vec2(-w / 2 + w * (Double(c) + 0.5) / Double(inRow), v)) }
            }
            return out
        }
    }

    /// Capital height so the text fills the space without touching its border.
    static func textSize(_ text: String, width: Double, height: Double) -> Double {
        let probe = TextOutline.outlines(for: text, fontName: "Helvetica-Bold", size: 10).flatMap { $0 }
        guard let x0 = probe.map(\.x).min(), let x1 = probe.map(\.x).max(), let y0 = probe.map(\.y).min(), let y1 = probe.map(\.y).max(),
              x1 > x0, y1 > y0 else { return 0 }
        return (min(width / (x1 - x0), height / (y1 - y0)) * 10 * 10).rounded(.down) / 10
    }

    mutating func raisedText(_ text: String, on z: Double, at c: Vec2, width: Double, height: Double, target: String) {
        guard !text.isEmpty else { return }
        let size = Self.textSize(text, width: width, height: height)
        guard size >= 2 else { return }
        add(.text(TextFeature(plane: .origin(.xy, offset: z), position: c, text: text, size: min(size, 60), depth: 1, mode: .join, target: target)))
    }

    // MARK: - Parts

    mutating func box(_ p: PartPlan) {
        let w = p.width, d = p.depth, h = p.height, t = p.wall, r = p.radius
        let body = extrude(sketch(.origin(.xy, offset: 0)) { Self.rectangle(&$0, .zero, w, d) }, seed: .zero, h)
        roundCorners(body, .zero, w, d, 0, h, r)
        add(.shell(ShellFeature(body: body, openFaces: [Self.top(body, h, Self.area(w, d, r))], thickness: t)))

        // Compartments: walls that reach into the outer ones, a little lower than the rim.
        if p.count > 1 {
            let n = p.count, long = w >= d
            var cols = n, rows = 1
            if n >= 4 && n % 2 == 0 && max(w, d) / min(w, d) < Double(n) / 2 { cols = n / 2; rows = 2 }
            let across = long ? (cols, rows) : (rows, cols)
            let wallHeight = max(h - t - 1, 2)
            for i in 1..<max(across.0, 1) {
                let x = -w / 2 + t / 2 + (w - t) * Double(i) / Double(across.0)
                let s = sketch(.origin(.xy, offset: t / 2)) { Self.rectangle(&$0, Vec2(x, 0), max(t * 0.8, 1.2), d - t) }
                _ = extrude(s, seed: Vec2(x, 0), wallHeight + t / 2, mode: .join, target: body)
            }
            for i in 1..<max(across.1, 1) {
                let y = -d / 2 + t / 2 + (d - t) * Double(i) / Double(across.1)
                let s = sketch(.origin(.xy, offset: t / 2)) { Self.rectangle(&$0, Vec2(0, y), w - t, max(t * 0.8, 1.2)) }
                _ = extrude(s, seed: Vec2(0.37, y), wallHeight + t / 2, mode: .join, target: body)
            }
        }
        if p.holes > 0 && p.count <= 1 {
            let iw = w - 2 * t, id = d - 2 * t
            let floor = Self.top(body, t, Self.area(iw, id, max(r - t, 0)))
            add(.hole(HoleFeature(face: floor, positions: Self.spread(p.holes, iw, id, inset: max(p.holeDiameter, r * 0.6 + p.holeDiameter / 2, 6)),
                                  diameter: p.holeDiameter)))
        }
        // The lid lies next to the box, upside down, as it prints: a plate with a rim that fits inside (0.25 mm play).
        if p.extra {
            let c = Vec2(0, d + 10), plate = max(t, 1.6), play = 0.25
            let lid = extrude(sketch(.origin(.xy, offset: 0)) { Self.rectangle(&$0, c, w, d) }, seed: c, plate)
            roundCorners(lid, c, w, d, 0, plate, r)
            let ow = w - 2 * (t + play), od = d - 2 * (t + play), or = max(r - t - play, 0)
            let rim = min(max(t, 1.6), min(ow, od) * 0.2)
            if ow > 8 && od > 8 {
                let s = sketch(.origin(.xy, offset: plate)) {
                    Self.roundedRectangle(&$0, c, ow, od, or)
                    Self.roundedRectangle(&$0, c, ow - 2 * rim, od - 2 * rim, max(or - rim, 0))
                }
                _ = extrude(s, seed: c + Vec2(0, -od / 2 + rim / 2), min(4, h * 0.3), mode: .join, target: lid)
            }
        }
    }

    /// Lines and arcs without dimensions (for shapes that follow another one).
    static func roundedRectangle(_ sk: inout Sketch, _ c: Vec2, _ w: Double, _ h: Double, _ r: Double) {
        guard r >= 0.3 else {
            Templates.polygon(&sk, [c + Vec2(-w / 2, -h / 2), c + Vec2(w / 2, -h / 2), c + Vec2(w / 2, h / 2), c + Vec2(-w / 2, h / 2)])
            return
        }
        let r = min(r, min(w, h) / 2 - 0.01), x = w / 2, y = h / 2
        let p = [Vec2(-x + r, -y), Vec2(x - r, -y), Vec2(x, -y + r), Vec2(x, y - r), Vec2(x - r, y), Vec2(-x + r, y), Vec2(-x, y - r), Vec2(-x, -y + r)]
            .map { sk.addPoint(c + $0) }
        let m = [Vec2(x - r, -y + r), Vec2(x - r, y - r), Vec2(-x + r, y - r), Vec2(-x + r, -y + r)].map { sk.addPoint(c + $0) }
        for k in 0..<4 {
            sk.addLine(p[2 * k], p[2 * k + 1])
            sk.addArc(center: m[k], start: p[2 * k + 1], end: p[(2 * k + 2) % 8])
        }
    }

    mutating func plate(_ p: PartPlan) {
        let w = p.width, d = p.depth, h = p.height, r = p.radius
        let body = extrude(sketch(.origin(.xy, offset: 0)) { Self.rectangle(&$0, .zero, w, d) }, seed: .zero, h)
        roundCorners(body, .zero, w, d, 0, h, r)
        let soft = h >= 2 ? min(1, h * 0.25) : 0
        softTop(body, w, d, h, corner: r, soft)
        if p.holes > 0 {
            let inset = max(p.holeDiameter * 1.1, p.holeDiameter / 2 + 4, r * 0.7)
            add(.hole(HoleFeature(face: Self.top(body, h, Self.area(w - 2 * soft, d - 2 * soft, max(r - soft, 0))),
                                  positions: Self.spread(p.holes, w, d, inset: min(inset, min(w, d) / 2)), diameter: p.holeDiameter)))
        }
        let free = p.holes >= 2 ? w - 4 * max(p.holeDiameter, 4) : w * 0.86
        raisedText(p.text, on: h, at: .zero, width: free, height: d * 0.5, target: body)
    }

    mutating func round(_ p: PartPlan) {
        let ring = p.inner > 0
        let s = sketch(.origin(.xy, offset: 0)) {
            Self.circle(&$0, .zero, p.width)
            if ring { Self.circle(&$0, .zero, p.inner) }
        }
        let body = extrude(s, seed: Vec2(ring ? (p.width + p.inner) / 4 : 0, 0), p.height)
        let band = (p.width - p.inner) / 2
        let soft = min(1, p.height * 0.2, band * 0.3)
        if soft >= 0.3 {
            // Half of the top rim (the kernel splits circles in two); the round follows the whole circle.
            let r = p.width / 2
            let rim = EdgeRef(body: body, kind: 1, midpoint: Vec3(0, r, p.height), start: Vec3(r, 0, p.height),
                              end: Vec3(-r, 0, p.height), length: .pi * r, radius: r, faceKinds: [1, 0],
                              faceNormals: [Vec3(0, 1, 0), Vec3(0, 0, 1)])
            add(.fillet(EdgeFeature(edges: [rim], value: soft)))
        }
        raisedText(ring ? "" : p.text, on: p.height, at: .zero, width: p.width * 0.7, height: p.width * 0.35, target: body)
    }

    mutating func pot(_ p: PartPlan) {
        let top = p.width / 2, bottom = p.depth / 2, h = p.height, t = p.wall
        func inner(_ z: Double) -> Double { bottom + (top - bottom) * z / h - t }
        let s = sketch(.origin(.xz, offset: 0)) {
            Templates.polygon(&$0, [Vec2(0, 0), Vec2(bottom, 0), Vec2(top, h), Vec2(top - t, h), Vec2(max(inner(t), 1), t), Vec2(0, t)])
        }
        let id = add(.revolve(RevolveFeature(sketch: s, regionSeeds: [Vec2(bottom * 0.4, t / 2)], axisCurve: nil)))
        main = id.uuidString
        if p.holes > 0 {
            let r = max(inner(t), 1), ring = r * 0.55
            let around = p.holes == 1 ? [Vec2.zero] : (0..<p.holes).map { k -> Vec2 in
                let a = Double(k) / Double(p.holes) * 2 * .pi
                return Vec2(cos(a), sin(a)) * ring
            }
            add(.hole(HoleFeature(face: Self.top(id.uuidString, t, .pi * r * r), positions: around, diameter: p.holeDiameter)))
        }
        if p.extra {
            // Saucer next to the pot, turned around its own axis.
            let r = bottom + 8, x = max(top, bottom) + r + 14
            let edge = min(12, h * 0.2)
            var axis = 0
            let ss = sketch(.origin(.xz, offset: 0)) {
                axis = $0.addLine($0.addPoint(Vec2(x, -5)), $0.addPoint(Vec2(x, edge + 8)), construction: true)
                Templates.polygon(&$0, [Vec2(x, 0), Vec2(x + r, 0), Vec2(x + r + 3, edge), Vec2(x + r + 1, edge), Vec2(x + r - 1.5, 2), Vec2(x, 2)])
            }
            add(.revolve(RevolveFeature(sketch: ss, regionSeeds: [Vec2(x + r / 2, 1)], axisCurve: axis)))
        }
    }

    mutating func tag(_ p: PartPlan) {
        let w = p.width, d = p.depth, h = p.height, r = p.radius
        let body = extrude(sketch(.origin(.xy, offset: 0)) { Self.rectangle(&$0, .zero, w, d) }, seed: .zero, h)
        roundCorners(body, .zero, w, d, 0, h, r)
        let soft = min(0.8, h * 0.25)
        softTop(body, w, d, h, corner: r, soft)
        let ring = p.holes > 0 ? p.holeDiameter : 0
        let holeX = -w / 2 + ring / 2 + max(3, d * 0.14)
        if ring > 0 {
            add(.hole(HoleFeature(face: Self.top(body, h, Self.area(w - 2 * soft, d - 2 * soft, max(r - soft, 0))),
                                  positions: [Vec2(holeX, 0)], diameter: ring)))
        }
        let left = ring > 0 ? holeX + ring / 2 + 2.5 : -w / 2 + max(d * 0.16, 3), right = w / 2 - max(d * 0.16, 3)
        raisedText(p.text, on: h, at: Vec2((left + right) / 2, 0), width: right - left, height: d * 0.52, target: body)
    }

    mutating func bracket(_ p: PartPlan) {
        let a = p.depth, b = p.height, t = p.wall, w = p.width
        let s = sketch(.origin(.xz, offset: 0)) {
            let (pts, l) = Templates.polygon(&$0, [Vec2(0, 0), Vec2(a, 0), Vec2(a, t), Vec2(t, t), Vec2(t, b), Vec2(0, b)])
            for (i, line) in l.enumerated() { $0.addConstraint(i % 2 == 0 ? .horizontal : .vertical, [line]) }
            $0.addConstraint(.coincident, [pts[0], Sketch.originID])
            $0.addConstraint(.length, [l[0]], value: a); $0.addConstraint(.length, [l[5]], value: b)
            $0.addConstraint(.length, [l[1]], value: t); $0.addConstraint(.length, [l[4]], value: t)
        }
        let body = extrude(s, seed: Vec2(t / 2, t / 2), w, symmetric: true)
        let r = min(4, min(a, b) * 0.12)
        add(.fillet(EdgeFeature(edges: [Templates.edgeY(body, x: t, z: t, halfWidth: w / 2, Vec3(1, 0, 0), Vec3(0, 0, 1))], value: r)))
        let hole = p.holeDiameter, rib = min(max(t * 0.6, 2), 4)
        let head = min(hole * 1.95, w - 2)
        // Gussets run along both sides, if a screw still fits between them.
        let ribs = p.extra && w >= 2 * rib + (p.holes > 0 ? head + 2 : 6)
        if ribs {
            let legs = min(a, b) * 0.72
            for offset in [-w / 2, w / 2 - rib] {
                let g = sketch(.origin(.xz, offset: offset)) {
                    let (_, l) = Templates.polygon(&$0, [Vec2(t * 0.4, t * 0.4), Vec2(legs, t * 0.4), Vec2(t * 0.4, legs)])
                    $0.addConstraint(.horizontal, [l[0]]); $0.addConstraint(.vertical, [l[2]])
                }
                _ = extrude(g, seed: Vec2(t * 0.4 + legs * 0.2, t * 0.4 + legs * 0.2), rib, mode: .join, target: body)
            }
        }
        guard p.holes > 0 else { return }
        func places(_ leg: Double) -> [Double] {
            let far = leg - max(head * 0.75, 6), near = t + r + head * 0.6
            guard p.holes > 1, far - near > head else { return [far] }
            return (0..<p.holes).map { near + (far - near) * Double($0) / Double(p.holes - 1) }
        }
        let sunk = t >= 3.5
        func drill(_ face: FaceRef, _ at: [Vec2]) {
            add(.hole(HoleFeature(face: face, positions: at, kind: sunk ? .countersink : .simple, diameter: hole, depth: 0, headDiameter: head, headDepth: head / 2)))
        }
        drill(FaceRef(body: body, kind: 0, centroid: Vec3(t, 0, (t + r + b) / 2), normal: Vec3(1, 0, 0), area: (b - t - r) * w * (ribs ? 0.8 : 1)),
              places(b).map { Vec2(0, $0) })
        drill(FaceRef(body: body, kind: 0, centroid: Vec3((t + r + a) / 2, 0, t), normal: Vec3(0, 0, 1), area: (a - t - r) * w * (ribs ? 0.8 : 1)),
              places(a).map { Vec2($0, 0) })
    }

    mutating func hook(_ p: PartPlan) {
        let t = p.wall, gap = p.inner, h = p.height, w = p.width, lip = min(max(t, 4), 8)
        let reach = t + gap + lip, floor = t + 1, tip = floor + max(gap * 0.55, 8)
        let pts = [Vec2(0, 0), Vec2(reach, 0), Vec2(reach, tip), Vec2(reach - lip, tip), Vec2(reach - lip, floor), Vec2(t, floor), Vec2(t, h), Vec2(0, h)]
        let s = sketch(.origin(.xz, offset: 0)) {
            let (ids, l) = Templates.polygon(&$0, pts)
            for (i, line) in l.enumerated() { $0.addConstraint(i % 2 == 0 ? .horizontal : .vertical, [line]) }
            $0.addConstraint(.coincident, [ids[0], Sketch.originID])
            $0.addConstraint(.length, [l[0]], value: reach); $0.addConstraint(.length, [l[1]], value: tip)
            $0.addConstraint(.length, [l[2]], value: lip); $0.addConstraint(.length, [l[3]], value: tip - floor)
            $0.addConstraint(.length, [l[6]], value: t); $0.addConstraint(.length, [l[7]], value: h)
        }
        let body = extrude(s, seed: Vec2(t / 2, h / 2), w, symmetric: true)
        let left = Vec3(-1, 0, 0), right = Vec3(1, 0, 0), up = Vec3(0, 0, 1), down = Vec3(0, 0, -1), half = w / 2
        let bend = (min(gap * 0.42, tip - floor - 0.5) * 10).rounded(.down) / 10
        if bend >= 0.5 {
            add(.fillet(EdgeFeature(edges: [Templates.edgeY(body, x: t, z: floor, halfWidth: half, right, up),
                                            Templates.edgeY(body, x: reach - lip, z: floor, halfWidth: half, left, up)], value: bend)))
        }
        let outer = (min(bend + t * 0.8, tip * 0.7, reach * 0.45) * 10).rounded(.down) / 10
        if outer >= 0.5 {
            add(.fillet(EdgeFeature(edges: [Templates.edgeY(body, x: 0, z: 0, halfWidth: half, left, down),
                                            Templates.edgeY(body, x: reach, z: 0, halfWidth: half, right, down)], value: outer)))
        }
        let soft = min(1.5, t * 0.3, lip * 0.3)
        add(.fillet(EdgeFeature(edges: [Templates.edgeY(body, x: 0, z: h, halfWidth: half, left, up), Templates.edgeY(body, x: t, z: h, halfWidth: half, right, up),
                                        Templates.edgeY(body, x: reach - lip, z: tip, halfWidth: half, left, up), Templates.edgeY(body, x: reach, z: tip, halfWidth: half, right, up)], value: soft)))
        guard p.holes > 0 else { return }
        let head = min(p.holeDiameter * 1.95, w - 2)
        let low = max(tip, floor + bend) + head * 0.6, high = h - soft - head * 0.75
        let n = high - low < head ? 1 : p.holes
        let z = n == 1 ? [max(low, high)] : (0..<n).map { low + (high - low) * Double($0) / Double(n - 1) }
        let bottom = floor + bend
        let face = FaceRef(body: body, kind: 0, centroid: Vec3(t, 0, (bottom + h - soft) / 2), normal: right, area: (h - soft - bottom) * w)
        add(.hole(HoleFeature(face: face, positions: z.map { Vec2(0, $0) }, kind: t >= 3.5 ? .countersink : .simple, diameter: p.holeDiameter,
                              depth: 0, headDiameter: head, headDepth: head / 2)))
    }

    mutating func stand(_ p: PartPlan) {
        let a = p.angle * .pi / 180, cs = cos(a), sn = sin(a), t = 5.0
        let slot = p.inner + 3, back = p.height
        let x = max(back * cs + t * sn + 6, back * 0.5)   // the foot reaches behind the top edge, so nothing tips over
        let ledge = Vec2(x, 18), topFront = ledge + Vec2(-cs, sn) * back, topBack = topFront + Vec2(-sn, -cs) * t
        let foot = Vec2(topBack.x + (topBack.y - t) * cs / sn, t), end = x + slot + t
        let s = sketch(.origin(.xz, offset: 0)) {
            Templates.polygon(&$0, [Vec2(0, 0), Vec2(end, 0), Vec2(end, 26), Vec2(end - t, 26), Vec2(end - t, 18), ledge, topFront, topBack, foot, Vec2(0, t)])
        }
        let body = extrude(s, seed: Vec2(x * 0.5, 2), p.width, symmetric: true)
        let half = p.width / 2, front = Vec3(sn, 0, cs), up = Vec3(-cs, 0, sn), rear = Vec3(-sn, 0, -cs)
        add(.fillet(EdgeFeature(edges: [
            Templates.edgeY(body, x: topFront.x, z: topFront.y, halfWidth: half, front, up),
            Templates.edgeY(body, x: topBack.x, z: topBack.y, halfWidth: half, up, rear),
            Templates.edgeY(body, x: end, z: 26, halfWidth: half, Vec3(1, 0, 0), Vec3(0, 0, 1)),
            Templates.edgeY(body, x: end - t, z: 26, halfWidth: half, Vec3(0, 0, 1), Vec3(-1, 0, 0)),
        ], value: 2)))
        // Gap for the charging cable.
        if p.width >= 40 {
            let c = sketch(.origin(.xz, offset: 0)) { Self.rectangle(&$0, Vec2((x - 1 + end + 4) / 2, 14), end + 4 - (x - 1), 32) }
            _ = extrude(c, seed: Vec2(x + slot / 2, 12), 14, symmetric: true, mode: .cut, target: body)
        }
    }

    mutating func holder(_ p: PartPlan) {
        let n = p.count, dia = p.inner, gap = p.wall
        let rows = n <= 5 ? 1 : n <= 14 ? 2 : Int(Double(n).squareRoot().rounded(.down))
        let cols = Int((Double(n) / Double(rows)).rounded(.up))
        let w = Double(cols) * (dia + gap) + gap, d = Double(rows) * (dia + gap) + gap, h = p.height
        let body = extrude(sketch(.origin(.xy, offset: 0)) { Self.rectangle(&$0, .zero, w, d) }, seed: .zero, h)
        let r = (min(gap + dia * 0.3, min(w, d) * 0.3, 10) * 10).rounded() / 10, soft = min(1, gap * 0.25)
        roundCorners(body, .zero, w, d, 0, h, r)
        softTop(body, w, d, h, corner: r, soft)
        var at: [Vec2] = []
        for row in 0..<rows {
            let inRow = min(cols, n - at.count)
            for c in 0..<inRow {
                at.append(Vec2((Double(c) - Double(inRow - 1) / 2) * (dia + gap), (Double(rows - 1) / 2 - Double(row)) * (dia + gap)))
            }
        }
        // Closed at the bottom so nothing falls through.
        add(.hole(HoleFeature(face: Self.top(body, h, Self.area(w - 2 * soft, d - 2 * soft, max(r - soft, 0))), positions: at, diameter: dia, depth: max(h - 3, 3))))
    }

    mutating func comb(_ p: PartPlan) {
        let slot = p.inner + 0.6, tooth = max(6, slot * 0.8), base = 4.0, top = base + max(slot * 1.4, 7), n = p.count
        let w = Double(n) * slot + Double(n + 1) * tooth, x0 = -w / 2
        var out = [Vec2(x0, 0), Vec2(-x0, 0)]
        for i in stride(from: n, through: 0, by: -1) {
            let left = x0 + Double(i) * (slot + tooth)
            out.append(Vec2(left + tooth, top)); out.append(Vec2(left, top))
            if i > 0 { out.append(Vec2(left, base)); out.append(Vec2(left - slot, base)) }
        }
        let body = extrude(sketch(.origin(.xz, offset: 0)) { Self.steps(&$0, out) }, seed: Vec2(0, base / 2), p.depth, symmetric: true)
        let half = p.depth / 2, up = Vec3(0, 0, 1)
        var cradle: [EdgeRef] = [], tips: [EdgeRef] = []
        for i in 0...n {
            let left = x0 + Double(i) * (slot + tooth)
            tips.append(Templates.edgeY(body, x: left, z: top, halfWidth: half, Vec3(-1, 0, 0), up))
            tips.append(Templates.edgeY(body, x: left + tooth, z: top, halfWidth: half, Vec3(1, 0, 0), up))
            guard i < n else { continue }
            cradle.append(Templates.edgeY(body, x: left + tooth, z: base, halfWidth: half, Vec3(1, 0, 0), up))
            cradle.append(Templates.edgeY(body, x: left + tooth + slot, z: base, halfWidth: half, Vec3(-1, 0, 0), up))
        }
        add(.fillet(EdgeFeature(edges: cradle, value: (slot * 0.42 * 10).rounded(.down) / 10)))
        add(.fillet(EdgeFeature(edges: tips, value: 1)))
    }

    mutating func gear(_ p: PartPlan) {
        let z = p.count, module = p.width / Double(z + 2)
        let tip = p.width / 2, root = tip - 2.25 * module, pitch = tip - module
        let step = 2 * Double.pi / Double(z)
        // Straight flanks at 20°, half a pitch wide on the pitch circle (0.05 mm play each side).
        let half = (Double.pi * module / 4 - 0.05) / pitch, lean = tan(20 * Double.pi / 180)
        let atRoot = min(half + (pitch - root) * lean / pitch, step * 0.48), atTip = max(half - (tip - pitch) * lean / pitch, step * 0.06)
        var outline: [Vec2] = []
        for i in 0..<z {
            let a = Double(i) * step
            for (angle, r) in [(-atRoot, root), (-atTip, tip), (atTip, tip), (atRoot, root)] {
                outline.append(Vec2(cos(a + angle), sin(a + angle)) * r)
            }
        }
        let s = sketch(.origin(.xy, offset: 0)) {
            Templates.polygon(&$0, outline)
            if p.inner > 0 { Self.circle(&$0, .zero, min(p.inner, root * 1.5)) }
        }
        _ = extrude(s, seed: Vec2(p.inner > 0 ? (min(p.inner, root * 1.5) / 2 + root) / 2 : 0, 0), p.height)
    }

    mutating func wedge(_ p: PartPlan) {
        let l = p.depth, h = p.height, tip = min(2, h * 0.3)
        let s = sketch(.origin(.xz, offset: 0)) {
            Templates.polygon(&$0, [Vec2(-l / 2, 0), Vec2(l / 2, 0), Vec2(l / 2, h), Vec2(-l / 2, tip)])
        }
        let body = extrude(s, seed: Vec2(l / 4, tip / 2), p.width, symmetric: true)
        let slope = Vec3(-(h - tip), 0, l).normalized
        add(.fillet(EdgeFeature(edges: [Templates.edgeY(body, x: l / 2, z: h, halfWidth: p.width / 2, Vec3(1, 0, 0), slope)], value: min(2, h * 0.15))))
    }

    /// Table, stool, bench or (with a back rest) a chair. Modelled standing on its legs.
    mutating func table(_ p: PartPlan) {
        let w = p.width, d = p.depth, t = p.wall, leg = p.inner, under = p.height - t
        let body = extrude(sketch(.origin(.xy, offset: under)) { Self.rectangle(&$0, .zero, w, d) }, seed: .zero, t)
        roundCorners(body, .zero, w, d, under, t, min(leg * 0.5, min(w, d) * 0.2))
        let inset = min(leg * 0.25, 4), x = w / 2 - leg / 2 - inset, y = d / 2 - leg / 2 - inset
        // Four legs in one sketch, a little way into the top so they fuse.
        let at = [Vec2(-x, -y), Vec2(x, -y), Vec2(x, y), Vec2(-x, y)]
        let s = sketch(.origin(.xy, offset: 0)) { for c in at { Self.circle(&$0, c, leg) } }
        add(.extrude(ExtrudeFeature(sketch: s, regionSeeds: at, distance: under + min(t * 0.5, 1), mode: .join, target: body)))
        if p.radius > 2 {
            let thick = max(t, 2.4), c = Vec2(0, d / 2 - thick / 2)
            let r = min(leg * 0.5, min(w, d) * 0.2)
            let back = sketch(.origin(.xy, offset: under + t * 0.5)) { Self.rectangle(&$0, c, w - 2 * r, thick) }
            _ = extrude(back, seed: c, p.radius + t * 0.5, mode: .join, target: body)
        }
    }

    /// A shape as if made on a lathe: one profile, turned around the upright axis.
    mutating func turned(_ p: PartPlan) {
        var outline = [Vec2(0, 0)], z = 0.0
        func add2(_ v: Vec2) { if (outline[outline.count - 1] - v).length > 0.05 { outline.append(v) } }
        let head = p.figure == .pawn ? p.rings.last : nil
        for r in p.rings.dropLast(head == nil ? 0 : 1) {
            add2(Vec2(max(r.bottom / 2, 0.4), z))
            z += r.height
            add2(Vec2(max(r.top / 2, 0.4), z))
        }
        var ball: Vec2?
        if let head {
            // A ball on its neck: through the neck's edge and the top on the axis.
            let neck = max(head.bottom / 2, 0.8), r = (neck * neck + head.height * head.height) / (2 * head.height)
            add2(Vec2(neck, z))
            z += head.height
            outline.append(Vec2(0, z))
            ball = Vec2(0, z - r)
        } else if p.inner > 0 {
            let floor = max(z - (p.rings.last?.height ?? z) * (p.rings.count > 1 ? 0.8 : 0.9), 1.6)
            add2(Vec2(p.inner / 2, z)); add2(Vec2(p.inner / 2, floor)); add2(Vec2(0, floor))
        } else {
            add2(Vec2(0, z))
        }
        let s = sketch(.origin(.xz, offset: 0)) { sk in
            guard let ball else { _ = Templates.polygon(&sk, outline); return }
            let ids = outline.map { sk.addPoint($0) }, last = ids.count - 1
            for i in 0..<(last - 1) { sk.addLine(ids[i], ids[i + 1]) }
            sk.addArc(center: sk.addPoint(ball), start: ids[last - 1], end: ids[last])
            sk.addLine(ids[last], ids[0])
        }
        let foot = p.rings[0]
        let id = add(.revolve(RevolveFeature(sketch: s, regionSeeds: [Vec2(min(foot.bottom, max(foot.top, 1)) * 0.2, min(foot.height * 0.3, 1))], axisCurve: nil)))
        main = id.uuidString
        let top = p.rings[p.rings.count - 1], widest = p.rings.map { max($0.bottom, $0.top) }.max() ?? top.top
        switch p.figure {
        case .rook where p.inner > 0:
            // Battlements: a cross cut down into the rim.
            let half = top.top * 0.11, long = top.top, deep = top.height * 0.42
            let cross = [Vec2(half, half), Vec2(long, half), Vec2(long, -half), Vec2(half, -half), Vec2(half, -long), Vec2(-half, -long),
                         Vec2(-half, -half), Vec2(-long, -half), Vec2(-long, half), Vec2(-half, half), Vec2(-half, long), Vec2(half, long)]
            _ = extrude(sketch(.origin(.xy, offset: z - deep)) { _ = Templates.polygon(&$0, cross) }, seed: .zero, deep + 1, mode: .cut, target: main)
        case .rocket:
            // Four fins that also make it stand safely.
            let out = widest * 0.95, up = z * 0.34, thick = max(z * 0.035, 1.6)
            let fin = [Vec2(-out, 0), Vec2(out, 0), Vec2(out, z * 0.07), Vec2(widest * 0.4, up), Vec2(-widest * 0.4, up), Vec2(-out, z * 0.07)]
            for plane in [OriginPlane.xz, .yz] {
                let s = sketch(.origin(plane, offset: 0)) { _ = Templates.polygon(&$0, fin) }
                add(.extrude(ExtrudeFeature(sketch: s, regionSeeds: [Vec2(0, z * 0.05)], distance: thick, symmetric: true, mode: .join, target: main)))
            }
        default: break
        }
    }

    /// Free letters. Words get a bar along the bottom, so they come off the printer in one piece.
    mutating func letters(_ p: PartPlan) {
        let probe = TextOutline.outlines(for: p.text, fontName: "Helvetica-Bold", size: p.height).flatMap { $0 }
        guard let x0 = probe.map(\.x).min(), let x1 = probe.map(\.x).max(), let y0 = probe.map(\.y).min(), let y1 = probe.map(\.y).max() else { return }
        let w = x1 - x0, h = y1 - y0
        var target: String?
        if p.text.filter({ !$0.isWhitespace }).count > 1 {
            // Text is centred on its outline; the bar covers the lowest part of it.
            let bar = max(p.height * 0.16, 3), c = Vec2(0, -h / 2 + bar / 2 - bar * 0.35)
            target = extrude(sketch(.origin(.xy, offset: 0)) { Self.rectangle(&$0, c, w + bar, bar) }, seed: c, p.wall)
        }
        let id = add(.text(TextFeature(plane: .origin(.xy, offset: 0), position: .zero, text: p.text, size: p.height, depth: p.wall,
                                       mode: target == nil ? .newBody : .join, target: target)))
        if main == nil { main = id.uuidString }
    }

    /// Basic shapes joined and cut: every shape stays its own step.
    mutating func custom(_ p: PartPlan) {
        var added: [String] = [], cuts: [String] = []
        for q in p.pieces {
            let origin = q.round ? Vec3(q.x, q.y, q.z) : Vec3(q.x - q.width / 2, q.y - q.depth / 2, q.z)
            let id = add(.primitive(PrimitiveFeature(kind: q.round ? .cylinder : .box, origin: origin, size: Vec3(q.width, q.depth, q.height)))).uuidString
            if q.cut { cuts.append(id) } else { added.append(id) }
        }
        guard let first = added.first else { return }
        main = first
        if added.count > 1 { add(.boolean(BooleanFeature(target: first, tools: Array(added.dropFirst()), op: .union))) }
        if !cuts.isEmpty { add(.boolean(BooleanFeature(target: first, tools: cuts, op: .subtract))) }
    }
}
