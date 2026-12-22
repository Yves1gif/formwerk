import Foundation

/// Rebuilds bodies from a design's feature list.
/// Keeps the state after every feature, so editing a late feature only rebuilds from there.
/// Not thread-safe: use it from one queue.
final class ModelBuilder {
    struct Body {
        let id: String
        let shape: Shape
    }

    enum Status: Equatable {
        case ok
        case warning(String)
        case error(String)

        var message: String? {
            switch self { case .ok: nil; case .warning(let m), .error(let m): m }
        }
    }

    struct SketchInfo {
        var plane: Plane
        var regions: [SketchRegion]
    }

    struct State {
        var bodies: [Body] = []
        var sketches: [UUID: SketchInfo] = [:]
        var statuses: [UUID: Status] = [:]

        func body(_ id: String) -> Body? { bodies.first { $0.id == id } }
        func bodyIndex(_ id: String) -> Int? { bodies.firstIndex { $0.id == id } }

        mutating func replace(_ id: String, with shape: Shape) {
            if let i = bodyIndex(id) { bodies[i] = Body(id: id, shape: shape) }
        }

        mutating func remove(_ id: String) { bodies.removeAll { $0.id == id } }
    }

    private var snapshots: [(hash: Int, state: State)] = []
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()

    /// Builds features [0, end). `end` = nil builds everything.
    func build(_ design: Design, upTo end: Int? = nil) -> State {
        let features = design.features
        let count = min(end ?? features.count, features.count)
        // Cumulative hash of the feature list: equal prefixes give equal states.
        var hashes: [Int] = []
        var h = Hasher()
        for f in features.prefix(count) {
            // Data's own hash only reads the first bytes, so hash every byte.
            ((try? encoder.encode(f)) ?? Data()).withUnsafeBytes { h.combine(bytes: $0) }
            if case .importBody(let imp) = f.operation {
                (design.importedShapes[imp.shapeKey] ?? Data()).withUnsafeBytes { h.combine(bytes: $0) }
            }
            hashes.append(h.finalize())
            var next = Hasher(); next.combine(hashes.last!); h = next
        }
        var start = 0
        while start < count, start < snapshots.count, snapshots[start].hash == hashes[start] { start += 1 }
        var state = start > 0 ? snapshots[start - 1].state : State()
        if snapshots.count > start { snapshots.removeSubrange(start...) }
        for i in start..<count {
            let f = features[i]
            if !f.suppressed {
                do {
                    // A step that fails halfway must not leave half of its changes behind.
                    var next = state
                    try apply(f, to: &next, design: design)
                    state = next
                    if state.statuses[f.id] == nil { state.statuses[f.id] = .ok }
                } catch {
                    state.statuses[f.id] = .error(error.localizedDescription)
                }
            } else {
                state.statuses[f.id] = .ok
            }
            snapshots.append((hashes[i], state))
        }
        return state
    }

    func invalidate() { snapshots.removeAll() }

    // MARK: - Features

    private func apply(_ f: Feature, to s: inout State, design: Design) throws {
        let fid = f.id.uuidString
        switch f.operation {
        case .sketch(let sk):
            let (basePlane, warning) = try resolve(sk.plane, in: s)
            let plane = basePlane.offset(by: sk.planeOffset ?? 0)
            s.sketches[f.id] = SketchInfo(plane: plane, regions: SketchRegions.find(in: sk.sketch))
            if let warning { s.statuses[f.id] = .warning(warning) }

        case .extrude(let e):
            guard let info = s.sketches[e.sketch] else { throw KernelError(message: Msg.sketchMissing) }
            let profile = try profileShape(info, seeds: e.regionSeeds)
            let solid = try Kernel.extrude(profile, direction: info.plane.normal, distance: e.distance,
                                           symmetric: e.symmetric, draftAngle: e.draftAngle ?? 0)
            try combine(solid, mode: e.mode, target: e.target, newID: fid, into: &s)

        case .revolve(let r):
            guard let info = s.sketches[r.sketch], let sketchFeature = design.feature(r.sketch)?.sketch else {
                throw KernelError(message: Msg.sketchMissing)
            }
            let profile = try profileShape(info, seeds: r.regionSeeds)
            var axisOrigin = info.plane.origin, axisDir = info.plane.yDir
            if let cid = r.axisCurve, let c = sketchFeature.sketch.curve(cid), c.kind == .line {
                let (a, b) = sketchFeature.sketch.lineEnds(c)
                axisOrigin = info.plane.world(a)
                axisDir = (info.plane.world(b) - axisOrigin).normalized
            }
            let solid = try Kernel.revolve(profile, axisOrigin: axisOrigin, axis: axisDir, angle: r.angle)
            try combine(solid, mode: r.mode, target: r.target, newID: fid, into: &s)

        case .pushPull(let p):
            let (body, face, warn) = try resolveFace(p.face, in: s)
            s.replace(body.id, with: try Kernel.pushPull(body.shape, face: face, distance: p.distance))
            if warn { s.statuses[f.id] = .warning(Msg.referenceMoved) }

        case .fillet(let e), .chamfer(let e):
            let isFillet = f.kind == .fillet
            var warned = false
            for (bodyID, refs) in Dictionary(grouping: e.edges, by: \.body) {
                guard let body = s.body(bodyID) else { throw KernelError(message: Msg.bodyMissing) }
                var indices: [Int] = []
                for r in refs {
                    let (idx, warn) = try resolveEdge(r, in: body.shape)
                    indices.append(idx); warned = warned || warn
                }
                let result = isFillet
                    ? try Kernel.fillet(body.shape, edges: indices, radius: e.value)
                    : try Kernel.chamfer(body.shape, edges: indices, distance: e.value)
                s.replace(bodyID, with: result)
            }
            if warned { s.statuses[f.id] = .warning(Msg.referenceMoved) }

        case .shell(let sh):
            guard let body = s.body(sh.body) else { throw KernelError(message: Msg.bodyMissing) }
            var faces: [Int] = [], warned = false
            for r in sh.openFaces {
                let (idx, warn) = try resolveFace(r, in: body.shape)
                faces.append(idx); warned = warned || warn
            }
            s.replace(sh.body, with: try Kernel.shell(body.shape, openFaces: faces, thickness: sh.thickness))
            if warned { s.statuses[f.id] = .warning(Msg.referenceMoved) }

        case .boolean(let b):
            guard var result = s.body(b.target)?.shape else { throw KernelError(message: Msg.bodyMissing) }
            for t in b.tools where t != b.target {
                guard let tool = s.body(t) else { continue }
                let op: Kernel.BoolOp = switch b.op { case .union: .union; case .subtract: .cut; case .intersect: .intersect }
                result = try Kernel.boolean(result, tool.shape, op)
            }
            s.replace(b.target, with: result)
            if !b.keepTools { for t in b.tools where t != b.target { s.remove(t) } }

        case .transform(let t):
            for (i, id) in t.bodies.enumerated() {
                guard let body = s.body(id) else { continue }
                let moved = try Kernel.transform(body.shape, translation: t.translation, axis: t.axis,
                                                 angle: t.angle, pivot: t.pivot, scale: t.uniformScale)
                if t.copy { s.bodies.append(Body(id: "\(fid)-\(i)", shape: moved)) } else { s.replace(id, with: moved) }
            }

        case .mirror(let m):
            let (plane, _) = try resolve(m.plane, in: s)
            for (i, id) in m.bodies.enumerated() {
                guard let body = s.body(id) else { continue }
                let mirrored = try Kernel.mirror(body.shape, plane: plane)
                if !m.keepOriginal {
                    s.replace(id, with: mirrored)
                } else if m.merge {
                    s.replace(id, with: try Kernel.boolean(body.shape, mirrored, .union))
                } else {
                    s.bodies.append(Body(id: "\(fid)-\(i)", shape: mirrored))
                }
            }

        case .pattern(let p):
            guard p.count > 1 else { return }
            for id in p.bodies {
                guard let body = s.body(id) else { continue }
                var merged = body.shape
                for k in 1..<p.count {
                    let copy: Shape
                    switch p.kind {
                    case .linear:
                        copy = try Kernel.transform(body.shape, translation: p.direction.normalized * (p.spacing * Double(k)))
                    case .circular:
                        let full = abs(abs(p.totalAngle) - 2 * .pi) < 1e-6
                        let step = p.totalAngle / Double(full ? p.count : p.count - 1)
                        copy = try Kernel.transform(body.shape, translation: .zero, axis: p.axis,
                                                    angle: step * Double(k), pivot: p.axisOrigin)
                    }
                    if p.merge { merged = try Kernel.boolean(merged, copy, .union) }
                    else { s.bodies.append(Body(id: "\(fid)-\(id)-\(k)", shape: copy)) }
                }
                if p.merge { s.replace(id, with: merged) }
            }

        case .hole(let hole):
            let (body, faceIndex, warn) = try resolveFace(hole.face, in: s)
            guard let info = body.shape.face(faceIndex), info.isPlanar else { throw KernelError(message: Msg.needsFlatFace) }
            let plane = Plane.onFace(normal: info.normal, through: info.centroid)
            var result = body.shape
            for p in hole.positions {
                let tool = try Kernel.holeTool(
                    at: plane.world(p), direction: -plane.normal, diameter: hole.diameter, depth: hole.depth,
                    counterbore: hole.kind == .counterbore ? (hole.headDiameter, hole.headDepth) : nil,
                    countersink: hole.kind == .countersink ? hole.headDiameter : nil)
                result = try Kernel.boolean(result, tool, .cut)
            }
            s.replace(body.id, with: result)
            if warn { s.statuses[f.id] = .warning(Msg.referenceMoved) }

        case .primitive(let p):
            let shape: Shape
            switch p.kind {
            case .box: shape = try Kernel.box(corner: p.origin, size: p.size)
            case .cylinder: shape = try Kernel.cylinder(base: p.origin, axis: Vec3(0, 0, 1), radius: p.size.x / 2, height: p.size.z)
            }
            s.bodies.append(Body(id: fid, shape: shape))

        case .text(let t):
            let (plane, _) = try resolve(t.plane, in: s)
            let loops = TextOutline.regions(for: t.text, fontName: t.fontName, size: t.size, at: t.position)
            guard !loops.isEmpty else { throw KernelError(message: Msg.textEmpty) }
            let faces = try loops.map { try Kernel.face(on: plane, loops: $0) }
            let profile = Kernel.compound(faces)
            switch t.mode {
            case .cut:
                // Engrave: from just above the face down into the body.
                let tool = try Kernel.extrude(profile, direction: -plane.normal, distance: t.depth)
                try combine(tool, mode: .cut, target: t.target, newID: fid, into: &s)
            default:
                let solid = try Kernel.extrude(profile, direction: plane.normal, distance: t.depth)
                try combine(solid, mode: t.mode, target: t.target, newID: fid, into: &s)
            }

        case .importBody(let imp):
            guard let data = design.importedShapes[imp.shapeKey] else { throw KernelError(message: Msg.importMissing) }
            let shape = try Kernel.shape(fromBREP: data)
            let solids = shape.solids()
            if solids.count <= 1 {
                s.bodies.append(Body(id: fid, shape: shape))
            } else {
                for (i, solid) in solids.enumerated() { s.bodies.append(Body(id: i == 0 ? fid : "\(fid)-\(i)", shape: solid)) }
            }

        case .deleteBody(let d):
            for id in d.bodies { s.remove(id) }

        case .split(let sp):
            guard let body = s.body(sp.body) else { throw KernelError(message: Msg.bodyMissing) }
            let (plane, _) = try resolve(sp.plane, in: s)
            let pieces = try Kernel.split(body.shape, plane: plane).solids()
            guard pieces.count > 1 else { throw KernelError(message: Msg.splitMissed) }
            s.replace(sp.body, with: pieces[0])
            for (i, piece) in pieces.dropFirst().enumerated() { s.bodies.append(Body(id: "\(fid)-\(i + 1)", shape: piece)) }

        case .sweep(let sw):
            guard let info = s.sketches[sw.sketch] else { throw KernelError(message: Msg.sketchMissing) }
            guard !sw.pathCurves.isEmpty else { throw KernelError(message: Msg.sweepNeedsPath) }
            guard let pathInfo = s.sketches[sw.pathSketch], let pathSketch = design.feature(sw.pathSketch)?.sketch?.sketch else {
                throw KernelError(message: Msg.pathMissing)
            }
            var profile = try profileShape(info, seeds: sw.regionSeeds)
            var path = try SweepPath.chain(sw.pathCurves, in: pathSketch)
            // The shape has to sit at the start of the path: begin the path at the end (or, on a closed
            // path, at the crossing) that is closest to the shape's plane.
            let near = info.plane.world(sw.regionSeeds.first ?? .zero)
            path.start(at: info.plane, pathPlane: pathInfo.plane, near: near)
            guard let first = path.segments.first else { throw KernelError(message: Msg.pathMissing) }
            let t2 = first.startTangent
            let tangent = pathInfo.plane.xDir * t2.x + pathInfo.plane.yDir * t2.y
            // A shape lying in the direction of travel would sweep out nothing.
            guard abs(tangent.dot(info.plane.normal)) > 0.05 else { throw KernelError(message: Msg.sweepFlat) }
            // If the shape's plane misses the start of the path, slide the shape straight onto it.
            let gap = info.plane.signedDistance(pathInfo.plane.world(first.startPoint))
            if abs(gap) > 1e-6 { profile = try Kernel.transform(profile, translation: info.plane.normal * gap) }
            let solid: Shape
            do { solid = try Kernel.sweep(profile, along: path.segments, on: pathInfo.plane) }
            catch { throw KernelError(message: Msg.sweepFailed) }
            guard solid.properties.volume > 1e-9 else { throw KernelError(message: Msg.sweepFailed) }
            try combine(solid, mode: sw.mode, target: sw.target, newID: fid, into: &s)

        case .loft(let l):
            guard l.sections.count >= 2 else { throw KernelError(message: Msg.loftNeedsTwo) }
            var parts: [(plane: Plane, region: SketchRegion)] = []
            for sec in l.sections {
                guard let info = s.sketches[sec.sketch] else { throw KernelError(message: Msg.sketchMissing) }
                guard let r = info.regions.filter({ $0.contains(sec.seed) }).min(by: { $0.area < $1.area }) else {
                    throw KernelError(message: Msg.regionMissing)
                }
                parts.append((info.plane, r))
            }
            // Stacked (parallel) planes are blended bottom to top, whatever order they were tapped in.
            let n0 = parts[0].plane.normal
            if parts.allSatisfy({ abs(abs($0.plane.normal.dot(n0)) - 1) < 1e-9 }) {
                parts.sort { $0.plane.origin.dot(n0) < $1.plane.origin.dot(n0) }
            }
            for (a, b) in zip(parts, parts.dropFirst()) {
                let parallel = abs(abs(a.plane.normal.dot(b.plane.normal)) - 1) < 1e-9
                if parallel, abs(a.plane.signedDistance(b.plane.origin)) < 1e-6 { throw KernelError(message: Msg.loftSamePlane) }
            }
            var solid: Shape
            do {
                let outlines = try parts.map { try Kernel.face(on: $0.plane, loops: [$0.region.loops[0]]) }
                solid = try Kernel.loft(outlines, ruled: l.ruled)
            } catch { throw KernelError(message: Msg.loftFailed) }
            guard solid.properties.volume > 1e-9 else { throw KernelError(message: Msg.loftFailed) }
            // Holes: when every shape has exactly one, the holes are blended too and cut out (a tube or vase wall).
            // Anything else keeps the outlines only and says so.
            var holesIgnored = false
            if parts.contains(where: { $0.region.loops.count > 1 }) {
                holesIgnored = true
                if parts.allSatisfy({ $0.region.loops.count == 2 }),
                   let inner = try? Kernel.loft(parts.map { p in
                       try Kernel.face(on: p.plane, loops: [p.region.loops[1].reversed().map(\.reversed)])
                   }, ruled: l.ruled),
                   let hollow = try? Kernel.boolean(solid, inner, .cut), hollow.solidCount > 0 {
                    solid = hollow
                    holesIgnored = false
                }
            }
            try combine(solid, mode: l.mode, target: l.target, newID: fid, into: &s)
            if holesIgnored { s.statuses[f.id] = .warning(Msg.loftHolesIgnored) }
        }
    }

    /// The faces of the chosen sketch regions, combined.
    private func profileShape(_ info: SketchInfo, seeds: [Vec2]) throws -> Shape {
        var chosen: [SketchRegion] = []
        for seed in seeds {
            // The smallest region around the seed (regions don't overlap, but be safe).
            if let r = info.regions.filter({ $0.contains(seed) }).min(by: { $0.area < $1.area }), !chosen.contains(r) {
                chosen.append(r)
            }
        }
        guard !chosen.isEmpty else { throw KernelError(message: Msg.regionMissing) }
        let faces = try chosen.map { try Kernel.face(on: info.plane, loops: $0.loops) }
        return faces.count == 1 ? faces[0] : Kernel.compound(faces)
    }

    private func combine(_ solid: Shape, mode: BodyMode, target: String?, newID: String, into s: inout State) throws {
        if mode == .newBody || s.bodies.isEmpty {
            if mode == .newBody || mode == .join { s.bodies.append(Body(id: newID, shape: solid)) }
            else if s.bodies.isEmpty { throw KernelError(message: Msg.nothingToCut) }
            return
        }
        let targets: [Body]
        if let target, let body = s.body(target) {
            targets = [body]
        } else {
            // Every body the new solid touches.
            let box = solid.properties.bounds
            targets = s.bodies.filter { overlaps($0.shape.properties.bounds, box) }
        }
        if targets.isEmpty {
            if mode == .join { s.bodies.append(Body(id: newID, shape: solid)); return }
            throw KernelError(message: Msg.nothingToCut)
        }
        for body in targets {
            let op: Kernel.BoolOp = switch mode { case .cut: .cut; case .intersect: .intersect; default: .union }
            s.replace(body.id, with: try Kernel.boolean(body.shape, solid, op))
            if mode == .join { break } // join into one body only
        }
    }

    private func overlaps(_ a: Box3, _ b: Box3) -> Bool {
        let eps = 1e-6
        return a.min.x <= b.max.x + eps && b.min.x <= a.max.x + eps &&
            a.min.y <= b.max.y + eps && b.min.y <= a.max.y + eps &&
            a.min.z <= b.max.z + eps && b.min.z <= a.max.z + eps
    }

    // MARK: - Reference resolution

    func resolve(_ ref: PlaneRef, in s: State) throws -> (Plane, String?) {
        switch ref {
        case .origin(let p, let offset):
            return (p.plane.offset(by: offset), nil)
        case .face(let fr):
            let (body, index, warn) = try resolveFace(fr, in: s)
            guard let info = body.shape.face(index), info.isPlanar else { throw KernelError(message: Msg.needsFlatFace) }
            return (Plane.onFace(normal: info.normal, through: info.centroid), warn ? Msg.referenceMoved : nil)
        }
    }

    func resolveFace(_ ref: FaceRef, in s: State) throws -> (Body, Int, Bool) {
        guard let body = s.body(ref.body) else { throw KernelError(message: Msg.bodyMissing) }
        let (index, warn) = try resolveFace(ref, in: body.shape)
        return (body, index, warn)
    }

    /// Finds the face that looks most like the reference. Returns its index and whether the match is doubtful
    /// (another face fits almost as well).
    func resolveFace(_ ref: FaceRef, in shape: Shape) throws -> (Int, Bool) {
        let scale = max(shape.properties.bounds.diagonal, 1)
        let scored = shape.faces.map { f -> (Int, Double) in
            var score = (f.centroid - ref.centroid).length / scale * 10
            score += (1 - f.normal.dot(ref.normal)) * 5
            score += min(abs(f.area - ref.area) / max(ref.area, 1e-6), 2)
            score += abs(f.radius - ref.radius) / max(ref.radius, 1)
            if f.kind.rawValue != ref.kind { score += 100 }
            return (f.index, score)
        }
        return try pick(scored, missing: Msg.faceMissing)
    }

    func resolveEdge(_ ref: EdgeRef, in shape: Shape) throws -> (Int, Bool) {
        let scale = max(shape.properties.bounds.diagonal, 1)
        let scored = shape.edges.map { e -> (Int, Double) in
            let ends = min((e.start - ref.start).length + (e.end - ref.end).length,
                           (e.start - ref.end).length + (e.end - ref.start).length)
            var score = (e.midpoint - ref.midpoint).length / scale * 10 + ends / scale * 5
            score += min(abs(e.length - ref.length) / max(ref.length, 1e-6), 2)
            score += abs(e.radius - ref.radius) / max(ref.radius, 1)
            if e.kind.rawValue != ref.kind { score += 100 }
            if !ref.faceKinds.isEmpty {
                // The faces on both sides say a lot about which edge this is.
                let n = shape.neighbours(ofEdge: e.index)
                if n.map(\.kind).sorted() != ref.faceKinds.sorted() { score += 20 }
                for rn in ref.faceNormals {
                    let best = n.map { $0.normal.dot(rn) }.max() ?? -1
                    score += (1 - best) * 3
                }
            }
            return (e.index, score)
        }
        return try pick(scored, missing: Msg.edgeMissing)
    }

    private func pick(_ scored: [(Int, Double)], missing: String) throws -> (Int, Bool) {
        let sorted = scored.sorted { $0.1 < $1.1 }
        guard let best = sorted.first, best.1 < 100 else { throw KernelError(message: missing) }
        let second = sorted.count > 1 ? sorted[1].1 : .infinity
        let doubtful = best.1 > 8 || second - best.1 < max(0.5, best.1 * 0.25)
        return (best.0, doubtful && best.1 > 0.05)
    }
}

extension FaceRef {
    init(body: String, info f: FaceInfo) {
        self.init(body: body, kind: f.kind.rawValue, centroid: f.centroid, normal: f.normal, area: f.area, radius: f.radius)
    }
}

extension EdgeRef {
    init(body: String, shape: Shape, info e: EdgeInfo) {
        let n = shape.neighbours(ofEdge: e.index)
        self.init(body: body, kind: e.kind.rawValue, midpoint: e.midpoint, start: e.start, end: e.end,
                  length: e.length, radius: e.radius, faceKinds: n.map(\.kind), faceNormals: n.map(\.normal))
    }
}

/// The path of a sweep: lines and arcs of one sketch that join end to end, in order.
struct SweepPath: Equatable {
    /// In sketch coordinates; each piece starts where the one before ends.
    var segments: [RegionSegment]
    /// The last piece ends where the first one starts.
    var closed: Bool

    private static let joinTolerance = 1e-5

    /// Both ends of a curve (nil for a full circle, which has none).
    private static func ends(_ c: SketchCurve, in sketch: Sketch) -> (Vec2, Vec2)? {
        switch c.kind {
        case .line: return (sketch.position(c.a), sketch.position(c.b))
        case .arc: return (sketch.position(c.b), sketch.position(c.c))
        case .circle: return nil
        }
    }

    private static func segment(_ c: SketchCurve, in sketch: Sketch) -> RegionSegment {
        switch c.kind {
        case .line:
            return .line(sketch.position(c.a), sketch.position(c.b))
        case .arc:
            let (start, sweep) = sketch.arcAngles(c)
            return .arc(center: sketch.position(c.a), radius: sketch.radius(of: c), start: start, sweep: sweep)
        case .circle:
            return .arc(center: sketch.position(c.a), radius: c.radius, start: 0, sweep: 2 * .pi)
        }
    }

    /// The whole run of curves that hangs together with `start`: followed in both directions until the
    /// path ends, closes or forks. This is what one tap on a curve picks.
    static func connected(to start: Int, in sketch: Sketch) -> [Int] {
        guard let first = sketch.curve(start) else { return [] }
        guard let (a, b) = ends(first, in: sketch) else { return [start] }
        var used: Set<Int> = [start]
        func walk(from point: Vec2) -> [Int] {
            var out: [Int] = []
            var p = point
            while true {
                let next = sketch.curves.filter { c in
                    guard !used.contains(c.id), let (s, e) = ends(c, in: sketch) else { return false }
                    return (s - p).length < joinTolerance || (e - p).length < joinTolerance
                }
                // A dead end stops the path; so does a fork, because it is not clear which way to go.
                guard next.count == 1, let c = next.first, let (s, e) = ends(c, in: sketch) else { break }
                used.insert(c.id)
                out.append(c.id)
                p = (s - p).length < joinTolerance ? e : s
                if (p - point).length < joinTolerance { break }
            }
            return out
        }
        let forward = walk(from: b)
        // A closed loop is complete after one direction.
        let backward = walk(from: a)
        return backward.reversed() + [start] + forward
    }

    /// Puts the chosen curves in order, end to end. Throws when one is gone or they don't form one line.
    static func chain(_ ids: [Int], in sketch: Sketch) throws -> SweepPath {
        var seen = Set<Int>()
        let unique = ids.filter { seen.insert($0).inserted }
        let curves = unique.compactMap { sketch.curve($0) }
        guard !curves.isEmpty, curves.count == unique.count else { throw KernelError(message: Msg.pathMissing) }
        if curves.count == 1, curves[0].kind == .circle {
            return SweepPath(segments: [segment(curves[0], in: sketch)], closed: true)
        }
        guard !curves.contains(where: { $0.kind == .circle }) else { throw KernelError(message: Msg.pathBroken) }
        var pieces = curves.map { segment($0, in: sketch) }.filter { $0.length > 1e-7 }
        guard !pieces.isEmpty else { throw KernelError(message: Msg.pathMissing) }
        func touching(_ p: Vec2, _ list: [RegionSegment]) -> Int {
            list.reduce(0) { $0 + ((($1.startPoint - p).length < joinTolerance) ? 1 : 0) + ((($1.endPoint - p).length < joinTolerance) ? 1 : 0) }
        }
        // Start at a loose end if there is one (an open path), otherwise anywhere (a closed one).
        var startIndex = 0
        for (i, s) in pieces.enumerated() {
            if touching(s.startPoint, pieces) == 1 { startIndex = i; break }
            if touching(s.endPoint, pieces) == 1 { startIndex = i; pieces[i] = s.reversed; break }
        }
        var ordered = [pieces.remove(at: startIndex)]
        while !pieces.isEmpty {
            let end = ordered[ordered.count - 1].endPoint
            if let i = pieces.firstIndex(where: { ($0.startPoint - end).length < joinTolerance }) {
                ordered.append(pieces.remove(at: i))
            } else if let i = pieces.firstIndex(where: { ($0.endPoint - end).length < joinTolerance }) {
                ordered.append(pieces.remove(at: i).reversed)
            } else {
                throw KernelError(message: Msg.pathBroken)
            }
        }
        // Close tiny gaps the solver leaves at the joints, so the kernel gets an exactly connected path.
        for i in 1..<max(ordered.count, 1) {
            if case .line(let a, _) = ordered[i - 1] {
                ordered[i - 1] = .line(a, ordered[i].startPoint)
            } else if case .line(_, let b) = ordered[i] {
                ordered[i] = .line(ordered[i - 1].endPoint, b)
            }
        }
        let closed = ordered.count > 1 && (ordered[ordered.count - 1].endPoint - ordered[0].startPoint).length < joinTolerance
        if closed {
            let last = ordered.count - 1
            if case .line(let a, _) = ordered[last] {
                ordered[last] = .line(a, ordered[0].startPoint)
            } else if case .line(_, let b) = ordered[0] {
                ordered[0] = .line(ordered[last].endPoint, b)
            }
        }
        return SweepPath(segments: ordered, closed: closed)
    }

    var reversed: SweepPath { SweepPath(segments: segments.reversed().map(\.reversed), closed: closed) }

    /// Makes the path begin at the shape. An open path starts at the end nearer to the shape's plane.
    /// A closed path starts where it passes through that plane (the crossing closest to `near`).
    mutating func start(at profilePlane: Plane, pathPlane: Plane, near: Vec3) {
        guard let first = segments.first, let last = segments.last else { return }
        func height(_ p: Vec2) -> Double { profilePlane.signedDistance(pathPlane.world(p)) }
        if !closed {
            if abs(height(last.endPoint)) < abs(height(first.startPoint)) - 1e-9 { self = reversed }
            return
        }
        // Every place where the closed path goes through the shape's plane: (piece, position along it).
        var crossings: [(index: Int, t: Double)] = []
        let steps = 48
        for (i, seg) in segments.enumerated() {
            var t0 = 0.0, h0 = height(seg.point(at: 0))
            if abs(h0) < 1e-7 { crossings.append((i, 0)) }
            for k in 1...steps {
                let t1 = Double(k) / Double(steps), h1 = height(seg.point(at: t1))
                if h0 * h1 < 0 {
                    var lo = t0, hi = t1, hLo = h0
                    for _ in 0..<50 {
                        let mid = (lo + hi) / 2, hm = height(seg.point(at: mid))
                        if hLo * hm <= 0 { hi = mid } else { lo = mid; hLo = hm }
                    }
                    crossings.append((i, (lo + hi) / 2))
                } else if abs(h1) < 1e-7, k < steps {
                    crossings.append((i, t1))
                }
                t0 = t1; h0 = h1
            }
        }
        guard let best = crossings.min(by: {
            (pathPlane.world(segments[$0.index].point(at: $0.t)) - near).length <
                (pathPlane.world(segments[$1.index].point(at: $1.t)) - near).length
        }) else { return }
        let i = best.index, seg = segments[i]
        if best.t < 1e-9 {
            segments = Array(segments[i...] + segments[..<i])
        } else if best.t > 1 - 1e-9 {
            segments = Array(segments[(i + 1)...] + segments[...i])
        } else {
            let (head, tail) = seg.split(at: best.t)
            segments = [tail] + Array(segments[(i + 1)...]) + Array(segments[..<i]) + [head]
        }
    }
}

extension RegionSegment {
    /// Direction of travel at the start (unit length, sketch coordinates).
    var startTangent: Vec2 {
        switch self {
        case .line(let a, let b): (b - a).normalized
        case .arc(_, _, let s, let w): Vec2(-sin(s), cos(s)) * (w < 0 ? -1 : 1)
        }
    }

    /// The two pieces before and after position `t` (0…1).
    func split(at t: Double) -> (RegionSegment, RegionSegment) {
        switch self {
        case .line(let a, let b):
            let m = a + (b - a) * t
            return (.line(a, m), .line(m, b))
        case .arc(let c, let r, let s, let w):
            return (.arc(center: c, radius: r, start: s, sweep: w * t),
                    .arc(center: c, radius: r, start: s + w * t, sweep: w * (1 - t)))
        }
    }
}

/// Error texts from the builder, localised.
enum Msg {
    static var sketchMissing: String { String(localized: "The sketch for this step is missing.") }
    static var bodyMissing: String { String(localized: "The body for this step no longer exists.") }
    static var regionMissing: String { String(localized: "The chosen sketch area no longer exists. Edit the step and pick it again.") }
    static var referenceMoved: String { String(localized: "The model changed a lot here. Check that this step still uses the right face or edge.") }
    static var needsFlatFace: String { String(localized: "This needs a flat face.") }
    static var faceMissing: String { String(localized: "The face for this step can't be found any more.") }
    static var edgeMissing: String { String(localized: "The edge for this step can't be found any more.") }
    static var nothingToCut: String { String(localized: "There is no body here to cut from.") }
    static var textEmpty: String { String(localized: "Enter some text.") }
    static var importMissing: String { String(localized: "The imported file is missing from this design.") }
    static var splitMissed: String { String(localized: "The plane doesn't cut through this body.") }
    static var sweepNeedsPath: String { String(localized: "Tap the path: a line or curve in another sketch.") }
    static var pathMissing: String { String(localized: "The path for this step no longer exists. Edit the step and pick it again.") }
    static var pathBroken: String { String(localized: "The path has a gap or a fork. Pick lines and curves that join end to end.") }
    static var sweepFlat: String { String(localized: "The shape must start where the path starts. Draw it on a plane that the path passes through, not along.") }
    static var sweepFailed: String { String(localized: "This shape can't follow this path. Try gentler bends or a smaller shape.") }
    static var loftNeedsTwo: String { String(localized: "Tap a second shape on another plane.") }
    static var loftSamePlane: String { String(localized: "Each shape needs its own plane. Draw the next shape in a sketch with an offset.") }
    static var loftFailed: String { String(localized: "These shapes can't be blended. Try shapes that are more alike, or straight sides.") }
    static var tooBigForEdge: String { String(localized: "This is too big for the edge. Try a smaller value.") }
    static var cantHollow: String { String(localized: "This part can't be hollowed like this. Try a thinner wall, or hollow it before adding text and small details.") }
    static var tooMuchTaper: String { String(localized: "This shape can't be tapered this much. Try a smaller angle.") }
    static var notClosed: String { String(localized: "The shape isn't closed. Check that its corners meet.") }
    static var nothingLeft: String { String(localized: "This would remove the whole body.") }
    static var crossesAxis: String { String(localized: "The shape crosses the axis. Draw it on one side of the axis.") }
    static var unreadableSTEP: String { String(localized: "This STEP file can't be read or has no solid parts.") }
    static var stepFailed: String { String(localized: "This step didn't work. Try other values.") }

    /// The kernel speaks short technical English; people get a sentence in their language that says what to do.
    static func kernel(_ raw: String) -> String {
        switch raw {
        case "fillet too large for this edge", "chamfer too large for this edge": tooBigForEdge
        case "hollow failed": cantHollow
        case "this shape can't be tapered this much", "taper angle is too steep": tooMuchTaper
        case "loop is not closed", "could not make face", "no loops", "empty profile", "invalid arc", "zero-length line": notClosed
        case "nothing left": nothingLeft
        case "shape crosses the axis": crossesAxis
        case "only flat faces can be pushed or pulled": needsFlatFace
        case "face not found": faceMissing
        case "split failed": splitMissed
        case "sweep failed": sweepFailed
        case "path is not connected": pathBroken
        case "loft failed": loftFailed
        case "loft needs two shapes": loftNeedsTwo
        case "not a readable STEP file", "the file has no solids": unreadableSTEP
        default: stepFailed
        }
    }
    static var loftHolesIgnored: String { String(localized: "Only the outlines were blended. Holes inside the shapes were left out.") }
}
